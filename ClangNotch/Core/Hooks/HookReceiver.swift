import Foundation

/// 127.0.0.1(별도 변경이 없으면 포트 4318)에서 에이전트가 보내는 것을 수신한다: Claude Code의
/// `Notification` 및 AskUserQuestion 훅, 상태 줄 브리지, 권한 및 다음 단계 훅(노치가 답할
/// 때까지 열어 둠), SSH 호스트에서 전달된 훅.
@MainActor
final class HookReceiver {
    static let shared = HookReceiver()

    private let server = HookHTTPServer()

    private init() {
        server.onRequest = { [weak self] request in
            Task { @MainActor in self?.handle(request) }
        }
        server.onError = { message in
            debugLog("[Hooks] server error: \(message)")
        }
    }

    func start() {
        guard let port = UInt16(exactly: AppSettings.shared.hookPort) else { return }
        do {
            try server.start(port: port)
        } catch {
            debugLog("[Hooks] could not listen on \(port): \(error)")
        }
    }

    func stop() {
        server.stop()
    }

    private func handle(_ request: HookHTTPServer.Request) {
        switch request.route {
        case .claudeHook:
            handleClaudeHook(request.body)
        case .permissionHook:
            if let reply = request.reply {
                PermissionRequestCenter.shared.receive(request.body, reply: reply)
            }
        case .nextStepHook:
            if let reply = request.reply {
                PermissionRequestCenter.shared.receiveNextStep(request.body, reply: reply)
            }
        case .other:
            break
        }
    }

    /// Claude Code가 보낸 `Notification` 훅 POST(`~/.claude/settings.json`에 설정됨)를
    /// 처리한다. JSONL의 tool_use/tool_result 타이밍으로 추정하는 대신, Claude가 사용자를
    /// 기다린다는(권한 프롬프트 또는 막힌 백그라운드 에이전트) 결정적 신호다.
    private func handleClaudeHook(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        // SSH 호스트에서 전달된 이벤트는 훅 스크립트가 설치될 때 쓰인 호스트 별칭을 갖는다.
        if let host = json["clangnotch_host"] as? String {
            ClaudeCodeManager.shared.handleRemoteHook(host: host, json: json)
            return
        }
        if let sessionId = json["session_id"] as? String,
           let size = (json["context_window"] as? [String: Any])?["context_window_size"] as? Int {
            ClaudeCodeManager.shared.receiveStatusline(sessionId: sessionId, contextWindowSize: size,
                                                       model: (json["model"] as? [String: Any])?["id"] as? String)
            return
        }
        if json["tool_name"] as? String == "AskUserQuestion" {
            ClaudeCodeManager.shared.handleLocalQuestionHook(json: json)
            return
        }
        guard let transcriptPath = json["transcript_path"] as? String,
              let notificationType = json["notification_type"] as? String else { return }
        ClaudeCodeManager.shared.handleNotificationHook(transcriptPath: transcriptPath, notificationType: notificationType)
    }
}
