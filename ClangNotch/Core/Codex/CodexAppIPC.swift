import Foundation

/// Codex 앱 자체의 IPC 소켓(`~/.codex/ipc/ipc.sock`): 앱 창들이 다른 창이 소유한 스레드에서
/// 동작할 때 쓰는 채널이다. 문서화되지 않았으며, 앱의 `app.asar`에서 읽어 2026-11-11에 실제로
/// 시험했다. 프레임은 4바이트 길이(호스트 바이트 순서)와 JSON 객체로 이루어진다. 각 메서드는
/// 앱이 확인하는 버전을 담고 있어, 앱 업데이트로 그 버전이 바뀌면 `.refused`로 끝난다.
enum CodexAppIPC {
    enum Outcome {
        /// 앱이 요청을 받았다.
        case accepted
        /// 아무것도 시작되지 않았다: 앱이 실행 중이 아니거나, 스레드를 갖고 있지 않거나, 거절했다.
        case refused
        /// 요청은 나갔지만 응답이 오지 않았다. 턴이 시작됐을 수도 있다.
        case unknown
    }

    /// 답변된 `request_user_input_async` 질문에 대해 앱이 직접 보내는 메시지.
    /// `questionItemId`는 앱의 `JSON.stringify(["request_user_input_async", callId, index])`이다.
    static func questionReply(callId: String, answers: [(index: Int, question: String, answer: String)]) -> String? {
        let items: [[String: String]] = answers.compactMap { answer in
            guard let id = json(["request_user_input_async", callId, answer.index] as [Any]) else { return nil }
            return ["questionItemId": id, "question": answer.question, "answer": answer.answer]
        }
        guard !items.isEmpty, items.count == answers.count, let body = json(items) else { return nil }
        return "<send_user_message_question_reply>\n\(body)\n</send_user_message_question_reply>"
    }

    /// 앱이 보유한 스레드에 `text`를 사용자 메시지로 보낸다: 진행 중인 턴에 넣고,
    /// 진행 중인 턴이 없으면 새 턴으로 보낸다. 블로킹이므로 메인 스레드 밖에서 호출한다.
    ///
    /// 진행 중인 턴을 먼저 시도한다. Codex는 질문을 하면서 계속 작업할 수 있는데, 작업 중에
    /// 새 턴으로 보낸 메시지는 app-server가 그 턴에 합쳐 버리지만, 앱 창은 이미 그 메시지를 위한
    /// 별도 턴을 그려 놓은 상태라 그 턴이 끝나지 않는다: 답변이 Codex의 응답 아래에 한 번 더
    /// 나타나고 그 밑에 "생각 중"이 뜨며 입력창이 Stop에 걸린 채 남는다
    /// (GitHub issue #1; 2026-11-15 앱 26.1106에서 재현). 턴이 이미 오류로 끝난 스레드에 대한
    /// steer는 창이 즉시 오류로 응답하며 아무것도 보내지 않는다.
    static func sendMessage(threadId: String, text: String,
                            socketPath: String = NSHomeDirectory() + "/.codex/ipc/ipc.sock") -> Outcome {
        let fd = connect(to: socketPath)
        guard fd >= 0 else { return .refused }
        defer { close(fd) }

        let hello = UUID().uuidString
        guard send(["type": "request", "requestId": hello, "method": "initialize",
                    "params": ["clientType": "clangnotch"]], to: fd),
              let welcome = response(to: hello, from: fd),
              let clientId = (welcome["result"] as? [String: Any])?["clientId"] as? String else { return .refused }

        let messageId = UUID().uuidString.lowercased()
        let input: [[String: Any]] = [["type": "text", "text": text, "text_elements": [Any]()]]
        func request(_ method: String, version: Int, _ params: [String: Any]) -> (sent: Bool, answer: [String: Any]?) {
            let id = UUID().uuidString
            guard send(["type": "request", "requestId": id, "sourceClientId": clientId, "version": version,
                        "method": method, "params": params], to: fd) else { return (false, nil) }
            return (true, response(to: id, from: fd))
        }

        // `restoreMessage`는 steer가 실패하면 창이 입력창에 되돌려 놓을 내용이다.
        // 창은 거기서 `context`를 읽으므로 반드시 있어야 한다.
        let steer = request("thread-follower-steer-turn", version: 1, [
            "conversationId": threadId, "clientUserMessageId": messageId, "input": input,
            "attachments": [Any](),
            "restoreMessage": ["id": messageId, "text": text, "context": [String: Any]()],
        ])
        guard steer.sent else { return .refused }
        guard let steered = steer.answer else { return .unknown }
        if steered["resultType"] as? String == "success" { return .accepted }
        // 스레드를 가진 창이 없다: 새 턴도 같은 식으로, 10초 뒤에 거절된다.
        if (steered["error"] as? String)?.contains("no-client-found") == true { return .refused }

        // 진행 중인 턴이 없다(또는 앱이 더 이상 이 steer를 받지 않는다): 별도의 새 턴으로 보낸다.
        let start = request("thread-follower-start-turn", version: 2, [
            "conversationId": threadId,
            "turnStart": ["request": ["threadId": threadId, "input": input, "clientUserMessageId": messageId],
                          "context": [String: Any]()],
        ])
        guard start.sent else { return .refused }
        guard let started = start.answer else { return .unknown }
        return started["resultType"] as? String == "success" ? .accepted : .refused
    }

    private static func json(_ object: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 연결된 Unix 소켓, 또는 -1. `timeout`은 각 읽기·쓰기를 초 단위로 제한한다.
    static func connect(to path: String, timeout seconds: Int = 12) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        // 기본값은 앱 소켓에 맞춘 것이다: 앱은 자신이 가진 스레드에는 1초도 안 되어 응답하지만,
        // 라우터는 어떤 창도 그 스레드를 갖고 있지 않다고 알려 주기까지 10초를 기다린다
        // ("no-client-found").
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { close(fd); return -1 }
        return fd
    }

    private static func send(_ message: [String: Any], to fd: Int32) -> Bool {
        guard let body = try? JSONSerialization.data(withJSONObject: message) else { return false }
        var frame = withUnsafeBytes(of: UInt32(body.count)) { Data($0) }
        frame.append(body)
        return write(frame, to: fd)
    }

    static func write(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress! + sent, buffer.count - sent)
                guard n > 0 else { return false }
                sent += n
            }
            return true
        }
    }

    /// `requestId`에 대한 응답이 올 때까지 프레임을 읽는다. 앱의 라우터는 다른 클라이언트의 요청을
    /// 처리할 수 있는지 모든 클라이언트에게도 묻는데, 이 클라이언트는 절대 처리할 수 없다.
    private static func response(to requestId: String, from fd: Int32) -> [String: Any]? {
        // 다른 클라이언트용 브로드캐스트는 여기서 지나간다. 몇 개면 바쁜 소켓과 죽은 소켓을 구분하기에 충분하다.
        for _ in 0..<64 {
            guard let header = read(4, from: fd) else { return nil }
            let length = header.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
            guard length <= 64 << 20, let body = read(length, from: fd) else { return nil }
            guard let message = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { continue }
            switch message["type"] as? String {
            case "response" where message["requestId"] as? String == requestId:
                return message
            case "client-discovery-request":
                if let id = message["requestId"] as? String {
                    _ = send(["type": "client-discovery-response", "requestId": id, "response": ["canHandle": false]], to: fd)
                }
            default:
                break
            }
        }
        return nil
    }

    static func read(_ count: Int, from fd: Int32) -> Data? {
        var data = Data(count: count)
        var filled = 0
        let complete = data.withUnsafeMutableBytes { buffer -> Bool in
            while filled < count {
                let n = Darwin.read(fd, buffer.baseAddress! + filled, count - filled)
                guard n > 0 else { return false }
                filled += n
            }
            return true
        }
        return complete ? data : nil
    }
}
