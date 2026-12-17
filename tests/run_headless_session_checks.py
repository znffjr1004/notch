#!/usr/bin/env python3
"""헤드리스 Claude 실행(`claude -p`·Agent SDK: 줄의 entrypoint 가 sdk-cli·sdk-ts, Orca 봇: entrypoint "orca" + 봇 폴더)은 노치에서 숨는다.

`ClaudeCodeManager.isHidden` 과 `ClaudeEntrypoint` 를 원문에서 잘라 컴파일한다. 숨김은 목록(`ClaudeSessionListView`),
날개의 작업 표시, 완료 알림(`handleCompletedTurn` 앞의 가드)이 모두 같은 `isHidden` 으로 거른다.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
manager = (root / "ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift").read_text()
models = (root / "ClangNotch/Models/ClaudeCodeModels.swift").read_text()
view = (root / "ClangNotch/Views/Notch/ClangNotchContentView.swift").read_text()
session_list = (root / "ClangNotch/Views/ClaudeCode/ClaudeSessionListView.swift").read_text()


def fail(message):
    print("FAIL: headless sessions: " + message)
    sys.exit(1)


start = manager.index("    func isHidden(_ sessionId: String) -> Bool {")
is_hidden = manager[start:manager.index("\n    }\n", start) + 7]
entry = models[models.index("enum ClaudeEntrypoint: Equatable {"):models.index("// MARK: - 대화 메시지")]

# The places that read isHidden: the session list, the Done notice and the wing's working state.
for name, text, needle in [
    ("the session list skips hidden sessions", session_list, "&& !manager.isHidden(session.id)"),
    ("a hidden session's Done doesn't drop down", view, "!claudeCodeManager.isHidden(turn.sessionId) else { return }"),
    ("a hidden session's work doesn't light the wing", manager, "(sessionState.isActive && !isHidden(id))"),
    # A turn left unseen keeps its row forever (SessionRowRetention) and a hidden row can't be acknowledged.
    ("a headless run's turn end isn't marked unseen",
     manager, "if !DemoMode.isActive, sessionStates[id]?.entrypoint != .sdk { unseenTurns.turnEnded(id) }"),
    ("a headless run's missed turn end isn't marked unseen", manager, "                  sessionStates[session.id]?.entrypoint != .sdk,\n"),
    ("a headless run's old unseen mark is cleared once its lines are read",
     manager, "if sessionState.entrypoint == .sdk, unseenTurns.contains(sessionId) { unseenTurns.seen(sessionId) }"),
    ("an Orca bot run is told apart by the folder it runs in",
     manager, "sessionState.entrypoint = ClaudeEntrypoint(raw: entrypoint, cwd: json[\"cwd\"] as? String)"),
]:
    if needle not in text:
        fail(name)

main = '''
import Foundation
''' + entry + '''
struct State { var entrypoint: ClaudeEntrypoint = .unknown }

final class Manager {
    var hiddenSessions: [String: Date] = [:]
    var sessionStates: [String: State] = [:]
''' + is_hidden + '''
}

func expect(_ ok: Bool, _ message: String) {
    if !ok { print("FAIL: headless sessions: " + message); exit(1) }
}

let m = Manager()
m.sessionStates = ["term": State(entrypoint: ClaudeEntrypoint(raw: "cli")),
                   "print": State(entrypoint: ClaudeEntrypoint(raw: "sdk-cli")),
                   "ts": State(entrypoint: ClaudeEntrypoint(raw: "sdk-ts")),
                   "desk": State(entrypoint: ClaudeEntrypoint(raw: "claude-desktop")),
                   "vs": State(entrypoint: ClaudeEntrypoint(raw: "claude-vscode")),
                   "orca": State(entrypoint: ClaudeEntrypoint(raw: "orca", cwd: "/Users/me/orca/workspaces/notch/notch")),
                   "bot": State(entrypoint: ClaudeEntrypoint(raw: "orca", cwd: "/Users/me/.orca/bots/planner")),
                   "cliInBots": State(entrypoint: ClaudeEntrypoint(raw: "cli", cwd: "/Users/me/.orca/bots/planner")),
                   "new": State()]
expect(!m.isHidden("term"), "a terminal session shows")
expect(m.isHidden("print"), "a claude -p run hides")
expect(m.isHidden("ts"), "an Agent SDK run hides")
expect(!m.isHidden("desk") && !m.isHidden("vs"), "desktop and editor sessions show")
expect(!m.isHidden("orca"), "an Orca terminal session shows")
expect(m.isHidden("bot"), "an Orca bot's own run (Look around) hides")
expect(!m.isHidden("cliInBots"), "a terminal session opened in a bot folder shows")
expect(!m.isHidden("new") && !m.isHidden("unseen"), "a session whose lines aren't read yet shows")
m.hiddenSessions["term"] = Date()
expect(m.isHidden("term"), "hide-until-next-prompt still hides")
print("ok")
'''

with tempfile.TemporaryDirectory() as folder:
    tmp = Path(folder)
    (tmp / "main.swift").write_text(main)
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(tmp / 'main.swift'), '-o', str(tmp / 'h')],
                           capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stderr[-3000:])
        fail("fixture does not compile")
    result = subprocess.run([str(tmp / 'h')], capture_output=True, text=True, timeout=30)
    if result.returncode != 0 or result.stdout.strip() != "ok":
        print((result.stdout + result.stderr).strip())
        sys.exit(1)
print("PASS: headless sessions hide (claude -p, Agent SDK, Orca bots)")
