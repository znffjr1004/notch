#!/usr/bin/env python3
"""채팅 질문 센터(`ChatQuestionCenter`)를 실제 소스와 실제 감지기로 컴파일해 돌린다.

질문으로 끝난 턴은 항목이 되고, 훅 질문이 있거나 설정이 꺼져 있으면 안 되며, 지운 질문은 같은 답으로 다시 뜨지
않고, `sync` 는 다시 일하는·목록에서 사라진·훅 질문이 생긴 세션의 항목을 지운다.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
center = (root / "ClangNotch/Core/Permission/ChatQuestionCenter.swift").read_text()
detector = (root / "ClangNotch/Models/ChatQuestionDetector.swift").read_text()

main = r'''
import Foundation

final class AppSettings { static let shared = AppSettings(); var detectChatQuestions = true }
struct PermissionRequestItem { enum Agent: Equatable { case claude, codex } }
struct CompletedTurn { let sessionId: String; let answer: String; let elapsed: TimeInterval? }

func expect(_ ok: Bool, _ message: String) {
    if !ok { print("FAIL: chat questions: " + message); exit(1) }
}

@main struct Checks {
    @MainActor static func main() {
        let c = ChatQuestionCenter()
        let ask = "끝났습니다.\n어느 쪽으로 할까요?\n1. 지금 커밋\n2. 나중에"
        let first = c.evaluate(turn: CompletedTurn(sessionId: "a", answer: ask, elapsed: 3), agent: .claude, hasExistingHookQuestion: false)
        expect(first?.question == "어느 쪽으로 할까요?" && first?.choices.count == 2 && c.items.count == 1,
               "a reply ending in a question became an item (\(String(describing: first)))")
        expect(c.evaluate(turn: CompletedTurn(sessionId: "b", answer: "다 했습니다.", elapsed: 1), agent: .claude,
                          hasExistingHookQuestion: false) == nil, "a plain reply is no question")
        expect(c.evaluate(turn: CompletedTurn(sessionId: "c", answer: ask, elapsed: 1), agent: .claude,
                          hasExistingHookQuestion: true) == nil && !c.items.contains { $0.sessionId == "c" },
               "a turn with a hook question leaves it to the question dropdown")

        // The same session's next turn replaces its item.
        _ = c.evaluate(turn: CompletedTurn(sessionId: "a", answer: "됐습니다.", elapsed: 1), agent: .claude, hasExistingHookQuestion: false)
        expect(!c.items.contains { $0.sessionId == "a" }, "a session's newer plain reply drops its question")

        // Dismissed: the same answer doesn't come back; another one does.
        let again = c.evaluate(turn: CompletedTurn(sessionId: "a", answer: ask, elapsed: 1), agent: .claude, hasExistingHookQuestion: false)!
        c.dismiss(id: again.id)
        expect(c.items.isEmpty, "dismiss removes the item")
        expect(c.evaluate(turn: CompletedTurn(sessionId: "a", answer: ask, elapsed: 1), agent: .claude,
                          hasExistingHookQuestion: false) == nil, "a dismissed question doesn't come back with the same answer")
        expect(c.evaluate(turn: CompletedTurn(sessionId: "a", answer: ask + "\n진행할까요?", elapsed: 1), agent: .claude,
                          hasExistingHookQuestion: false) != nil, "a different answer asks again")

        // sync keeps only listed, idle sessions without a hook question, per agent.
        c.clearAll()
        for (id, agent) in [("k", PermissionRequestItem.Agent.claude), ("w", .claude), ("g", .claude), ("h", .claude), ("x", .codex), ("y", .codex)] {
            _ = c.evaluate(turn: CompletedTurn(sessionId: id, answer: ask, elapsed: 1), agent: agent, hasExistingHookQuestion: false)
        }
        c.sync(claudeActive: ["w"], claudeListed: ["k", "w", "h"], claudeHookSessions: ["h"],
               codexActive: ["y"], codexListed: ["x", "y"], codexHookSessions: [])
        let left = Set(c.items.map(\.sessionId))
        expect(left == ["k", "x"], "sync keeps idle listed sessions only (kept \(left.sorted()))")
        c.sync(claudeActive: [], claudeListed: ["k"], claudeHookSessions: [], codexActive: [], codexListed: ["x"], codexHookSessions: ["x"])
        expect(Set(c.items.map(\.sessionId)) == ["k"], "a Codex hook question takes over its chat question")

        AppSettings.shared.detectChatQuestions = false
        expect(c.evaluate(turn: CompletedTurn(sessionId: "z", answer: ask, elapsed: 1), agent: .codex,
                          hasExistingHookQuestion: false) == nil, "detection off asks nothing")
        c.clearAll()
        expect(c.items.isEmpty, "clearAll empties the list")
        print("ok")
    }
}
'''

with tempfile.TemporaryDirectory() as folder:
    tmp = Path(folder)
    (tmp / "main.swift").write_text(main)
    (tmp / "Center.swift").write_text(center)
    (tmp / "Detector.swift").write_text(detector)
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', str(tmp / 'main.swift'),
                            str(tmp / 'Center.swift'), str(tmp / 'Detector.swift'), '-o', str(tmp / 'chat')],
                           capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stderr[-3000:])
        print("FAIL: chat question fixture does not compile")
        sys.exit(1)
    result = subprocess.run([str(tmp / 'chat')], capture_output=True, text=True, timeout=60)
    if result.returncode != 0 or result.stdout.strip() != "ok":
        print((result.stdout + result.stderr).strip())
        sys.exit(1)
# ContentView wiring: the source shapes the dropdown model (NotchDropdownModelChecks) mirrors.
view = (root / "ClangNotch/Views/Notch/ClangNotchContentView.swift").read_text()
shapes = [
    ("a question Done holds a newer Done back",
     "tetherPlaceName != nil || doneNotice?.question != nil {"),
    ("a plain Done doesn't push a waiting question out",
     "if pendingDoneNotice?.question == nil || question != nil { pendingDoneNotice = notice }"),
    ("a question Done has no fold timer",
     "if notice.question == nil {\n            scheduleDoneNoticeDismiss("),
    ("a question Done isn't dropped while the notch is open",
     "if notice.question != nil, notchVM.notchState == .open { return }"),
    ("the notch stays lit while a chat question waits", "|| hasChatQuestions\n"),
    ("sync runs when sessions change", ".onChange(of: chatQuestionSyncKey)"),
    ("turning detection off clears questions", "if !on { chatQuestionCenter.clearAll() }"),
]
shapes += [
    ("the Claude wing shows a chat question", "(!claudeCodeManager.pendingInputRequests.isEmpty || claudeHasChatQuestion)"),
    ("the Codex wing shows a chat question", "(!codexManager.pendingInputRequests.isEmpty || codexHasChatQuestion)"),
    ("NEEDS YOU counts chat questions", "            + chatQuestions.count\n"),
    ("a waiting question comes down after a minute while it's alive",
     "|| pending.question.map({ q in chatQuestionCenter.items.contains { $0.id == q.id } }) == true {"),
    ("sync: a working Claude session drops its question", "claudeActive: Set(claude.filter { $0.value.isActive }.map(\\.key)),"),
    ("sync: Claude hook questions and next-step boxes take over",
     "claudeHookSessions: Set(claude.filter { !$0.value.pendingInputRequests.isEmpty || $0.value.stagedWrapUp != nil }.map(\\.key)),"),
    ("sync: Codex hook questions take over", "codexHookSessions: Set(codex.filter { $0.value.pendingInputRequest != nil }.map(\\.key)))"),
    ("a turn with a Claude hook question or next-step box isn't a chat question",
     "claudeCodeManager.sessionStates[turn.sessionId].map { !$0.pendingInputRequests.isEmpty || $0.stagedWrapUp != nil } ?? false"),
    ("a turn with a Codex hook question isn't a chat question",
     "codexManager.sessionStates[turn.sessionId]?.pendingInputRequest != nil"),
    ("a question sounds for attention", "if question != nil { NotchSounds.playAttention(for: turn.sessionId) } else { NotchSounds.playDone(for: turn.sessionId) }"),
    ("the list honours the detection switch", "guard settings.detectChatQuestions else { return [] }"),
    ("지우기 forgets the question in the center", "onClear: { chatQuestionCenter.dismiss(id: item.id) })"),
]
for name, needle in shapes:
    if needle not in view:
        print("FAIL: chat questions: " + name)
        sys.exit(1)


def block(start, end):
    i = view.index(start)
    return view[i:view.index(end, i)]


turn = block("    private func handleCompletedTurn(", "    private func showDoneNotice(")
if turn.index("chatQuestionCenter.evaluate(") > turn.index("guard notchVM.notchState != .open else { return }"):
    print("FAIL: chat questions: a question asked while the notch is open is recorded (evaluate before the open guard)")
    sys.exit(1)
items = block(".onChange(of: chatQuestionCenter.items)", ".onChange(of: notchVM.notchState)")
if "pendingDoneNotice = nil" not in items:
    print("FAIL: chat questions: an answered question drops its waiting dropdown")
    sys.exit(1)
if "dismissDoneNotice()" not in items:
    print("FAIL: chat questions: an answered question folds its dropdown")
    sys.exit(1)
print("PASS: chat questions (center: detect, hook guard, dismiss memory, sync, off; ContentView wiring)")
