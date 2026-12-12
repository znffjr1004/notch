import Combine
import Foundation

/// 마지막 답이 채팅으로 묻는 질문이나 결정 요청으로 끝난 턴을 기억한다. 훅 질문이나 다음 단계 상자가 없을 때만
/// (업스트림 5526678). 그 세션이 다시 일하거나 목록에서 사라지거나 훅 질문이 생기면 `sync` 가 지운다.
@MainActor
final class ChatQuestionCenter: ObservableObject {
    static let shared = ChatQuestionCenter()

    struct Item: Identifiable, Equatable {
        let id: String
        let agent: PermissionRequestItem.Agent
        let sessionId: String
        let question: String
        let choices: [String]
        let detectedAt: Date
    }

    @Published private(set) var items: [Item] = []
    /// 지운 질문은 같은 답(같은 id)으로 다시 뜨지 않는다.
    private var dismissedIDs: Set<String> = []

    @discardableResult
    func evaluate(turn: CompletedTurn, agent: PermissionRequestItem.Agent, hasExistingHookQuestion: Bool) -> Item? {
        items.removeAll { $0.agent == agent && $0.sessionId == turn.sessionId }
        guard AppSettings.shared.detectChatQuestions,
              !hasExistingHookQuestion,
              let detected = ChatQuestionDetector.detect(in: turn.answer, sessionId: turn.sessionId),
              !dismissedIDs.contains(detected.id) else {
            return nil
        }
        let item = Item(id: detected.id, agent: agent, sessionId: turn.sessionId,
                        question: detected.question, choices: detected.choices, detectedAt: Date())
        items.insert(item, at: 0)
        return item
    }

    func dismiss(id: String) {
        dismissedIDs.insert(id)
        items.removeAll { $0.id == id }
    }

    func clearAll() {
        guard !items.isEmpty else { return }
        items.removeAll()
    }

    func sync(claudeActive: Set<String>, claudeListed: Set<String>, claudeHookSessions: Set<String>,
              codexActive: Set<String>, codexListed: Set<String>, codexHookSessions: Set<String>) {
        let kept = items.filter { item in
            switch item.agent {
            case .claude:
                return claudeListed.contains(item.sessionId)
                    && !claudeActive.contains(item.sessionId)
                    && !claudeHookSessions.contains(item.sessionId)
            case .codex:
                return codexListed.contains(item.sessionId)
                    && !codexActive.contains(item.sessionId)
                    && !codexHookSessions.contains(item.sessionId)
            }
        }
        if kept != items { items = kept }
    }
}
