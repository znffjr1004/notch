import Foundation

/// 공유 `codex app-server` 데몬의 제어 소켓: 터미널 Codex 클라이언트가 여기에 붙으며,
/// 스레드에 합류한 두 번째 클라이언트는 대기 중인 요청을 다시 받아 답할 수 있다
/// (2026-11-11 실제 시험, 데몬 0.163에 CLI 0.167). Unix 소켓 위의 WebSocket 텍스트 프레임에
/// 담긴 JSON-RPC이며 인증은 없다. Codex는 이 API를 실험적이라고 표시한다. Codex 앱 자체의
/// 스레드는 여기에 없고, 그쪽은 `CodexAppIPC`를 거친다.
enum CodexDaemonIPC {
    /// 터미널 스레드의 대기 중인 `request_user_input`에 답한다. `labels`는 선택한 옵션
    /// 레이블을 질문 순서대로 나열한 것이다. 블로킹이므로 메인 스레드 밖에서 호출한다.
    static func answerQuestion(threadId: String, callId: String, labels: [String],
                               socketPath: String = NSHomeDirectory() + "/.codex/app-server-control/app-server-control.sock") -> CodexAppIPC.Outcome {
        let fd = CodexAppIPC.connect(to: socketPath, timeout: 5)
        guard fd >= 0 else { return .refused }
        defer { close(fd) }
        var socket = Socket(fd: fd)
        guard socket.upgrade(),
              socket.call("initialize", ["clientInfo": ["name": "clangnotch", "title": "ClangNotch", "version": "1"],
                                         "capabilities": ["experimentalApi": true]]) != nil,
              socket.send(["method": "initialized"]) else { return .refused }

        // 데몬이 갖고 있지 않은 스레드에 합류하면 디스크에서 두 번째 사본을 로드하게 된다.
        guard socket.holds(threadId),
              socket.call("thread/resume", ["threadId": threadId, "excludeTurns": true]) != nil,
              let request = socket.next(where: {
                  $0["method"] as? String == "item/tool/requestUserInput"
                      && ($0["params"] as? [String: Any])?["itemId"] as? String == callId
              }),
              let requestId = request["id"],
              let questions = (request["params"] as? [String: Any])?["questions"] as? [[String: Any]],
              questions.count == labels.count else { return .refused }

        var answers: [String: Any] = [:]
        for (question, label) in zip(questions, labels) {
            guard let id = question["id"] as? String else { return .refused }
            answers[id] = ["answers": [label]]
        }
        guard socket.send(["id": requestId, "result": ["answers": answers]]) else { return .refused }
        // 질문이 정리되면 데몬이 그 스레드의 모든 클라이언트에게 알린다.
        let settled = socket.next(where: {
            $0["method"] as? String == "serverRequest/resolved"
                && (($0["params"] as? [String: Any])?["requestId"]).map { "\($0)" } == "\(requestId)"
        })
        return settled == nil ? .unknown : .accepted
    }

    private struct Socket {
        let fd: Int32
        /// 다른 것을 기다리는 동안 읽은 메시지.
        private var inbox: [[String: Any]] = []
        private var nextId = 0

        init(fd: Int32) { self.fd = fd }

        mutating func upgrade() -> Bool {
            let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
            let hello = "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n"
            guard CodexAppIPC.write(Data(hello.utf8), to: fd) else { return false }
            // 첫 프레임의 어느 부분도 헤더와 함께 소비되지 않도록 한 바이트씩 읽는다.
            var header = Data()
            while !header.suffix(4).elementsEqual(Data("\r\n\r\n".utf8)) {
                guard header.count < 4096, let byte = CodexAppIPC.read(1, from: fd) else { return false }
                header.append(byte)
            }
            return String(decoding: header, as: UTF8.self).hasPrefix("HTTP/1.1 101")
        }

        mutating func send(_ message: [String: Any]) -> Bool {
            guard let body = try? JSONSerialization.data(withJSONObject: message) else { return false }
            // 클라이언트의 프레임은 마스킹된다: FIN + 텍스트, 길이, 마스크 4바이트, 마스킹된 본문.
            var frame = Data([0x81])
            switch body.count {
            case ..<126: frame.append(0x80 | UInt8(body.count))
            case ..<65536: frame.append(0x80 | 126); frame.append(contentsOf: withUnsafeBytes(of: UInt16(body.count).bigEndian, Array.init))
            default: frame.append(0x80 | 127); frame.append(contentsOf: withUnsafeBytes(of: UInt64(body.count).bigEndian, Array.init))
            }
            let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
            frame.append(contentsOf: mask)
            frame.append(contentsOf: body.enumerated().map { $1 ^ mask[$0 % 4] })
            return CodexAppIPC.write(frame, to: fd)
        }

        /// 요청을 보내고 그 결과를 반환한다. 오류 응답이나 끊긴 소켓은 nil이다.
        mutating func call(_ method: String, _ params: [String: Any]) -> [String: Any]? {
            nextId += 1
            let id = nextId
            guard send(["id": id, "method": method, "params": params]) else { return nil }
            let response = next(where: { $0["method"] == nil && $0["id"] as? Int == id })
            return response?["result"] as? [String: Any]
        }

        mutating func holds(_ threadId: String) -> Bool {
            var cursor: String?
            for _ in 0..<8 {
                guard let page = call("thread/loaded/list", cursor.map { ["cursor": $0] } ?? [:]) else { return false }
                if (page["data"] as? [String] ?? []).contains(threadId) { return true }
                cursor = page["nextCursor"] as? String
                if cursor == nil { return false }
            }
            return false
        }

        /// 이미 읽은 메시지 또는 곧 도착할 메시지 중 조건에 맞는 첫 번째 메시지.
        mutating func next(where matches: ([String: Any]) -> Bool) -> [String: Any]? {
            if let index = inbox.firstIndex(where: matches) { return inbox.remove(at: index) }
            // 턴 도중의 스레드는 델타를 스트리밍한다. 대기도 횟수로 제한한다.
            for _ in 0..<2000 {
                guard let message = receive() else { return nil }
                if matches(message) { return message }
                inbox.append(message)
            }
            return nil
        }

        private func receive() -> [String: Any]? {
            var text = Data()
            while true {
                guard let head = CodexAppIPC.read(2, from: fd) else { return nil }
                var length = Int(head[1] & 0x7f)
                if length == 126 {
                    guard let more = CodexAppIPC.read(2, from: fd) else { return nil }
                    length = more.reduce(0) { $0 << 8 | Int($1) }
                } else if length == 127 {
                    guard let more = CodexAppIPC.read(8, from: fd) else { return nil }
                    length = more.reduce(0) { $0 << 8 | Int($1) }
                }
                guard length <= 64 << 20 else { return nil }
                let mask = head[1] & 0x80 != 0 ? CodexAppIPC.read(4, from: fd) : nil
                guard var payload = CodexAppIPC.read(length, from: fd) else { return nil }
                if let mask = mask.map(Array.init) {
                    payload = Data(payload.enumerated().map { $1 ^ mask[$0 % 4] })
                }
                switch head[0] & 0x0f {
                case 0x8:
                    return nil
                case 0x9:
                    // Ping: 같은 페이로드로 답하되 0으로 마스킹한다.
                    guard payload.count < 126,
                          CodexAppIPC.write(Data([0x8a, 0x80 | UInt8(payload.count), 0, 0, 0, 0]) + payload, to: fd) else { return nil }
                case 0x0, 0x1, 0x2:
                    text.append(payload)
                    guard head[0] & 0x80 != 0 else { continue }
                    if let message = try? JSONSerialization.jsonObject(with: text) as? [String: Any] { return message }
                    text = Data()
                default:
                    break
                }
            }
        }
    }
}
