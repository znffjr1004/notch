import Foundation
import Combine

/// 권한 드롭다운에서 기다리는 도구 승인.
struct PermissionRequestItem: Identifiable, Equatable {
    enum Agent { case claude, codex }

    let id = UUID()
    let agent: Agent
    /// 감시 중인 세션의 매니저 내 id, 트랜스크립트가 우리가 보는 것일 때.
    let sessionId: String?
    let projectName: String
    let toolName: String
    /// 묻고 있는 명령, 파일 또는 URL. 권한 드롭다운이 보여 주는 모양 그대로.
    let text: PermissionText
    /// 위험 신호. 하나라도 있으면 노치에서 허용할 수 없다(설정 › 보안 스위치가 켜져 있지 않으면).
    let risks: [PermissionRisk]
    let receivedAt: Date
    /// Claude가 저장하라고 제안한 규칙, "항상 허용"이 그것을 제시할 수 있도록.
    var canAlwaysAllow = false
}

/// Claude Code와 Codex의 `PermissionRequest` 훅을 노치가 답할 때까지 붙들어 둔다.
///
/// 2026-10-22 측정 (Claude Code 2.1.308, Codex 0.163): Claude는 훅이 기다리는 동안 자체 터미널
/// 대화상자를 띄우고 사용자가 거기서 답한 뒤에도 훅을 계속 실행하므로,
/// Claude 요청은 그 도구가 트랜스크립트에 나타날 때도 끝난다. Codex는 훅이 반환될 때까지
/// 아무것도 표시하지 않으므로, 모든 요청은 `waitLimit` 뒤에 "결정 없음"으로 답하고
/// Codex는 자체 대화상자로 돌아간다.
@MainActor
final class PermissionRequestCenter: ObservableObject {
    static let shared = PermissionRequestCenter()

    enum Decision { case allow, allowAlways, deny, terminal }

    static let waitLimit: TimeInterval = 30
    private static let maxQueued = 6
    private static let questionTool = "AskUserQuestion"
    /// 플랜 승인은 자체 선택지가 있어, 에이전트 자신의 프롬프트에 남는다.
    private static let passThroughTools: Set<String> = ["ExitPlanMode"]
    /// Claude 훅의 600초 curl 한도 미만.
    private static let questionWaitLimit: TimeInterval = 590

    @Published private(set) var queue: [PermissionRequestItem] = []
    private var replies: [UUID: HookReply] = [:]
    /// "항상 허용"의 요청별 규칙: Claude `permission_suggestions` 중 허용 규칙.
    private var alwaysRules: [UUID: [Any]] = [:]
    private var timeouts: [UUID: Task<Void, Never>] = [:]
    private var transcriptWatch: AnyCancellable?

    /// 지금 질문 드롭다운이 답할 수 있는 AskUserQuestion이 있는 Claude 세션.
    @Published private(set) var answerableQuestionSessions: Set<String> = []
    private struct HeldQuestion {
        let input: [String: Any]
        let reply: HookReply
        let timeout: Task<Void, Never>
        /// 질문이 세션에 표시되면 설정; 그 뒤 사라지면 답한 것이다.
        var seenPending = false
    }
    private var heldQuestions: [String: HeldQuestion] = [:]

    /// 지금 다음 단계 드롭다운이 답할 수 있는 다음 단계 상자가 있는 Claude 세션.
    @Published private(set) var answerableNextStepSessions: Set<String> = []
    private struct HeldNextStep {
        let reply: HookReply
        let timeout: Task<Void, Never>
    }
    private var heldNextSteps: [String: HeldNextStep] = [:]
    /// 다음 단계 훅의 600초 curl 한도 미만.
    private static let nextStepWaitLimit: TimeInterval = 590

    private init() {}

    func receive(_ body: Data, reply: HookReply) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let toolName = json["tool_name"] as? String,
              !Self.passThroughTools.contains(toolName),
              // 전체 화면이나 Mission Control에서는 숨김: 아무도 드롭다운을 보지 못한다.
              UICoordinator.shared.isVisible,
              queue.count < Self.maxQueued else {
            reply.send(nil)
            return
        }
        let transcript = json["transcript_path"] as? String ?? ""
        let agent: PermissionRequestItem.Agent = transcript.contains("/.codex/") ? .codex : .claude
        // 훅보다 먼저 쓰인 줄을 먼저 적용한다: 세션 상태(활성 도구)가 한 박자 늦지 않게(업스트림 a3d51a4).
        if agent == .claude { ClaudeCodeManager.shared.catchUp(transcript: transcript) }
        if toolName == Self.questionTool {
            // SSH 호스트의 질문, 그곳 훅 스크립트가 붙들고 있다 (`RemoteClaudeManager`).
            // 그 세션은 PreToolUse 이벤트로 만들어지는데, 이 이벤트는 백그라운드로 전송되므로
            // 잠시 늦게 도착할 수 있다.
            if let conversation = json["session_id"] as? String, json["clangnotch_host"] is String {
                let input = json["tool_input"] as? [String: Any] ?? [:]
                Task { [weak self] in
                    for _ in 0..<8 {
                        if let sessionId = ClaudeCodeManager.shared.remoteSessionId(conversation: conversation) {
                            self?.holdQuestion(sessionId: sessionId, input: input, reply: reply)
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    reply.send(nil)
                }
                return
            }
            // Claude는 질문도 여기를 통해 하며, 답은 입력으로 돌아간다.
            if agent == .claude, let sessionId = ClaudeCodeManager.shared.sessionId(forTranscript: transcript) {
                holdQuestion(sessionId: sessionId, input: json["tool_input"] as? [String: Any] ?? [:], reply: reply)
            } else {
                reply.send(nil)
            }
            return
        }
        guard agent == .claude ? AppSettings.shared.showSourceClaudeCode : AppSettings.shared.showSourceCodex else {
            reply.send(nil)
            return
        }
        let sessionId: String? = switch agent {
        case .claude: ClaudeCodeManager.shared.sessionId(forTranscript: transcript)
        case .codex: CodexManager.shared.availableSessions.first { $0.jsonlFile.path == transcript }?.id
        }
        let cwd = json["cwd"] as? String ?? ""
        let rules = PermissionHooks.alwaysAllowRules(in: json, fromClaude: agent == .claude)
        let detail = Self.detail(of: json["tool_input"] as? [String: Any] ?? [:], toolName: toolName)
        let item = PermissionRequestItem(
            agent: agent,
            sessionId: sessionId,
            projectName: cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent,
            toolName: toolName,
            text: PermissionText(detail),
            risks: PermissionRisk.found(in: detail, toolName: toolName),
            receivedAt: Date(),
            canAlwaysAllow: !rules.isEmpty
        )
        queue.append(item)
        replies[item.id] = reply
        if !rules.isEmpty { alwaysRules[item.id] = rules }
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.remove(item.id) }
        }
        timeouts[item.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.waitLimit))
            guard !Task.isCancelled else { return }
            self?.decide(item.id, .terminal)
        }
        if agent == .claude { watchTranscripts() }
    }

    func decide(_ id: UUID, _ decision: Decision) {
        let body: String? = switch decision {
        case .allow: PermissionHooks.allowBody()
        case .allowAlways: PermissionHooks.allowBody(updatedPermissions: alwaysRules[id])
        case .deny: #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied from ClangNotch"}}}"#
        case .terminal: nil
        }
        replies[id]?.send(body.map { Data($0.utf8) })
        remove(id)
    }

    private func remove(_ id: UUID) {
        timeouts.removeValue(forKey: id)?.cancel()
        replies.removeValue(forKey: id)
        alwaysRules.removeValue(forKey: id)
        queue.removeAll { $0.id == id }
        stopWatchingIfIdle()
    }

    // MARK: 질문

    private func holdQuestion(sessionId: String, input: [String: Any], reply: HookReply) {
        releaseQuestion(sessionId)
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.questionWaitLimit))
            guard !Task.isCancelled else { return }
            self?.releaseQuestion(sessionId)
        }
        let pending = ClaudeCodeManager.shared.sessionStates[sessionId]?.pendingInputRequests.isEmpty == false
        heldQuestions[sessionId] = HeldQuestion(input: input, reply: reply, timeout: timeout, seenPending: pending)
        answerableQuestionSessions.insert(sessionId)
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.dropQuestion(sessionId, ifReply: reply) }
        }
        watchTranscripts()
    }

    /// `answers`는 각 질문 텍스트를 선택지 라벨에, 다중 선택 질문은 라벨 목록에
    /// 대응시킨다 — Claude Code는 이를 도구 자체의 입력으로 받는다.
    func answerQuestion(sessionId: String, answers: [String: Any]) {
        if DemoMode.isActive {
            answerableQuestionSessions.remove(sessionId)
            DemoDriver.shared.answer(sessionId: sessionId)
            return
        }
        guard let held = heldQuestions[sessionId] else { return }
        var input = held.input
        input["answers"] = answers
        let body: [String: Any] = ["hookSpecificOutput": [
            "hookEventName": "PermissionRequest",
            "decision": ["behavior": "allow", "updatedInput": input],
        ]]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        held.reply.send(data)
        dropQuestion(sessionId, ifReply: held.reply)
    }

    /// 답 없이 질문을 Claude 자체 선택기로 되돌린다.
    private func releaseQuestion(_ sessionId: String) {
        guard let held = heldQuestions[sessionId] else { return }
        held.reply.send(nil)
        dropQuestion(sessionId, ifReply: held.reply)
    }

    private func dropQuestion(_ sessionId: String, ifReply reply: HookReply) {
        guard let held = heldQuestions[sessionId], held.reply === reply else { return }
        held.timeout.cancel()
        heldQuestions.removeValue(forKey: sessionId)
        answerableQuestionSessions.remove(sessionId)
        stopWatchingIfIdle()
    }

    // MARK: 다음 단계

    /// 턴이 끝난 뒤에도 남아 있는 `Stop` 훅 (`NextStepHooks`). 세션이 버튼이 있는
    /// 다음 단계 상자를 보여 주는 동안에만 붙들며, 답은
    /// 훅의 출력으로 돌아가 세션을 깨운다.
    func receiveNextStep(_ body: Data, reply: HookReply) {
        guard AppSettings.shared.experimentalClaudeNextStepAnswers,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let transcript = json["transcript_path"] as? String,
              let sessionId = ClaudeCodeManager.shared.sessionId(forTranscript: transcript) else {
            reply.send(nil)
            return
        }
        Task { [weak self] in
            // 상자는 턴의 마지막 메시지보다 먼저 쓰이지만, 트랜스크립트 감시자는
            // 훅보다 한 박자 늦을 수 있다. 상자는 이 훅이 표시해 주기를 기다리고 있었다.
            for _ in 0..<10 {
                ClaudeCodeManager.shared.catchUp(transcript: transcript)
                ClaudeCodeManager.shared.showStagedWrapUp(for: sessionId)
                if Self.nextStepBox(in: sessionId) != nil {
                    self?.holdNextStep(sessionId: sessionId, reply: reply)
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            reply.send(nil)
        }
    }

    private static func nextStepBox(in sessionId: String) -> ClaudeInputRequest? {
        ClaudeCodeManager.shared.sessionStates[sessionId]?.pendingInputRequests.first {
            $0.isWrapUp && $0.questions.first?.options.isEmpty == false
        }
    }

    private func holdNextStep(sessionId: String, reply: HookReply) {
        releaseNextStep(sessionId)
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.nextStepWaitLimit))
            guard !Task.isCancelled else { return }
            self?.releaseNextStep(sessionId)
        }
        heldNextSteps[sessionId] = HeldNextStep(reply: reply, timeout: timeout)
        answerableNextStepSessions.insert(sessionId)
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.dropNextStep(sessionId, ifReply: reply) }
        }
        watchTranscripts()
    }

    /// 선택은 훅의 출력으로 Claude에 전달된다. Claude Code는 이를 Stop 훅
    /// "blocking error"로 넘기므로, 텍스트가 실제로 무엇인지 말해 준다.
    func answerNextStep(sessionId: String, requestId: String, label: String, message: String) {
        // `--demo`: 붙들린 훅이 없다; 스크립트가 선택을 받고 상자를 지운다.
        if DemoMode.isActive {
            answerableNextStepSessions.remove(sessionId)
            DemoDriver.shared.answerNextStep(sessionId: sessionId)
            return
        }
        guard let held = heldNextSteps[sessionId] else { return }
        // 새 상자가 없으면 앱은 답한 상자를 버튼째 계속 그린다 (2026-11-11 작업으로
        // 이어지지 않은 "no"에서 확인), 그래서 Claude에게 상자로 마무리하라고 요청한다.
        let text = "This is not an error. The user answered your next-step question from ClangNotch, "
            + "the notch app they use to reply without opening this window. "
            + "They picked \"\(label)\"\(message.isEmpty || message == label ? "." : ": \(message)") "
            + "The box they answered is still on screen in the app, so close this turn with "
            + "mcp__ccd_turn__wrap_up as you normally do (the recap alone when nothing is pending) to replace it."
        held.reply.send(Data(text.utf8))
        dropNextStep(sessionId, ifReply: held.reply)
        // 깨우는 것은 트랜스크립트의 사용자 메시지가 아니므로 상자는 여기서 지운다.
        ClaudeCodeManager.shared.dismissInputRequest(id: requestId)
    }

    /// 세션을 깨우지 않고 훅을 끝내게 한다.
    private func releaseNextStep(_ sessionId: String) {
        guard let held = heldNextSteps[sessionId] else { return }
        held.reply.send(nil)
        dropNextStep(sessionId, ifReply: held.reply)
    }

    private func dropNextStep(_ sessionId: String, ifReply reply: HookReply) {
        guard let held = heldNextSteps[sessionId], held.reply === reply else { return }
        held.timeout.cancel()
        heldNextSteps.removeValue(forKey: sessionId)
        answerableNextStepSessions.remove(sessionId)
        stopWatchingIfIdle()
    }

    private func stopWatchingIfIdle() {
        if !queue.contains(where: { $0.agent == .claude }) && heldQuestions.isEmpty && heldNextSteps.isEmpty {
            transcriptWatch = nil
        }
    }

    /// Claude는 자체 대화상자에 답한 뒤에도 훅을 계속 실행한다; 트랜스크립트의 도구 결과가
    /// 터미널이 이겼다는 신호다.
    private func watchTranscripts() {
        guard transcriptWatch == nil else { return }
        transcriptWatch = ClaudeCodeManager.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.dropAnsweredInTerminal() }
            }
    }

    private func dropAnsweredInTerminal() {
        let states = ClaudeCodeManager.shared.sessionStates
        // Claude 자체 선택기에서 답한 질문은 세션의 대기 목록에서 빠진다.
        for (sessionId, held) in heldQuestions {
            let pending = states[sessionId]?.pendingInputRequests.isEmpty == false
            if pending, !held.seenPending {
                heldQuestions[sessionId]?.seenPending = true
            } else if !pending, held.seenPending {
                releaseQuestion(sessionId)
            }
        }
        // 앱에서 답했거나 지워진 상자는 세션에서 사라진다.
        for sessionId in heldNextSteps.keys where Self.nextStepBox(in: sessionId) == nil {
            releaseNextStep(sessionId)
        }
        for item in queue where item.agent == .claude {
            guard let sessionId = item.sessionId,
                  let recent = states[sessionId]?.recentTools else { continue }
            let landed = recent.contains {
                $0.toolName == item.toolName && ($0.endTime ?? .distantPast) >= item.receivedAt
            }
            if landed { decide(item.id, .terminal) }
        }
    }

    private static func detail(of input: [String: Any], toolName: String) -> String {
        // MCP 도구의 필드는 그 서버가 정한 뜻이다: 전부 보여 준다(아래).
        let builtIn = !toolName.hasPrefix("mcp__")
        if builtIn, let command = input["command"] as? String {
            // Codex는 apply_patch를 패치 자체로 보낸다; 그 파일 줄이 무엇이 바뀌는지 알려 준다.
            // apply_patch 일 때만: 같은 줄을 heredoc 에 담은 Bash 명령이 파일 이름으로 보여 실제로 돌아갈
            // 것을 숨기지 않게. 전체 경로와 옮길 곳까지 적어 짧은 파일 이름이 다른 경로를 가리지 못하게 한다.
            var files: [String] = []
            if toolName == "apply_patch" {
                for line in command.split(separator: "\n") {
                    if line.hasPrefix("*** Move to: "), let last = files.popLast() {
                        files.append("\(last) -> \(line.dropFirst("*** Move to: ".count))")
                    }
                    for prefix in ["*** Add File: ", "*** Update File: ", "*** Delete File: "] where line.hasPrefix(prefix) {
                        files.append(String(line.dropFirst(prefix.count)))
                    }
                }
            }
            if !files.isEmpty { return files.joined(separator: "\n") }
            return command
        }
        if builtIn {
            for key in ["file_path", "notebook_path", "path", "url", "query", "pattern"] {
                if let value = input[key] as? String { return value }
            }
        }
        // 그 밖의 도구: 문자열 하나뿐이면 그것, 아니면 입력 전체. 어떤 필드도 안 보인 채 지나가지 않게.
        if input.count == 1, let only = input.values.first as? String { return only }
        guard !input.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - 데모

extension PermissionRequestCenter {
    /// `--demo`: 데모의 Claude 질문과 다음 단계 상자는 노치에서 답할 수 있다,
    /// 훅이 붙들려 있는 것처럼 (다음 단계 쪽은 실험 기능을 켠 것처럼).
    func demoSetAnswerable(_ sessionIds: Set<String>, nextSteps: Set<String> = []) {
        if answerableQuestionSessions != sessionIds { answerableQuestionSessions = sessionIds }
        if answerableNextStepSessions != nextSteps { answerableNextStepSessions = nextSteps }
    }
}
