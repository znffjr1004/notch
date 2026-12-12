"""ClaudeCodeManager.appDestination(for:) cut out of its source, with the real SessionAppDestination (upstream aa4d901):
a session whose process sits in an editor opens that editor, unless it is the desktop app's.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
claude = (root / 'ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift').read_text()
start = claude.index('    func appDestination(for session: ClaudeSession)')
method = claude[start:claude.index('\n    }\n', start) + len('\n    }\n')]

swift = '''import Foundation
func L(_ korean: String, _ english: String) -> String { korean }
func debugLog(_ message: @autoclosure () -> String) {}
struct Live { var terminalPid: Int }
@MainActor final class Manager {
    var sessionStates: [String: ClaudeCodeState] = [:]
    var lastLiveRecords: [String: Live]? = [:]
    var editorsByPid: [Int: SessionAppDestination] = [:]
    func conversationId(for session: ClaudeSession) -> String? { "conv-" + session.ideName }
''' + method + '''
}
func session(_ ide: String) -> ClaudeSession { ClaudeSession(pid: 1, workspaceFolders: ["/w"], ideName: ide) }
@main struct Main {
    @MainActor static func main() {
        let m = Manager()
        let ext = session("Terminal")
        var state = ClaudeCodeState(); state.entrypoint = .vscode
        m.sessionStates[ext.id] = state
        guard m.appDestination(for: ext) == .vscode else { print("FAIL: an extension session with no process found is VS Code"); exit(1) }
        m.lastLiveRecords = ["conv-Terminal": Live(terminalPid: 42)]
        m.editorsByPid = [42: .cursor]
        guard m.appDestination(for: ext) == .cursor else { print("FAIL: an extension in Cursor opens Cursor"); exit(1) }

        let cli = session("cli")
        var cliState = ClaudeCodeState(); cliState.entrypoint = .terminal
        m.sessionStates[cli.id] = cliState
        m.lastLiveRecords?["conv-cli"] = Live(terminalPid: 7)
        guard m.appDestination(for: cli) == .terminal else { print("FAIL: a CLI outside editors stays the terminal"); exit(1) }
        m.editorsByPid[7] = .vscode
        guard m.appDestination(for: cli) == .vscode else { print("FAIL: a CLI in VS Code's terminal opens VS Code"); exit(1) }

        let desktop = session("Claude")
        var desktopState = ClaudeCodeState(); desktopState.entrypoint = .desktop
        m.sessionStates[desktop.id] = desktopState
        m.lastLiveRecords?["conv-Claude"] = Live(terminalPid: 9)
        m.editorsByPid[9] = .vscode
        guard m.appDestination(for: desktop) == .claude else { print("FAIL: the desktop app's session stays the desktop app"); exit(1) }
        print("PASS: session destination (an editor holding the process wins over the line's entrypoint, except the desktop app)")
    }
}
'''

with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    (tmp / 'main.swift').write_text(swift)
    sources = [str(root / f) for f in ['ClangNotch/Core/Coordinators/SessionAppLauncher.swift',
                                         'ClangNotch/Core/Coordinators/SessionAppResolver.swift',
                                         'ClangNotch/Core/ClaudeCode/SessionLifecycle.swift',
                                         'ClangNotch/Models/ClaudeCodeModels.swift',
                                         'ClangNotch/Models/AgentInputModels.swift']]
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', *sources, str(tmp / 'main.swift'),
                    '-o', str(tmp / 'dest')], check=True)
    result = subprocess.run([str(tmp / 'dest')], capture_output=True, text=True)
    print((result.stdout + result.stderr).strip())
    sys.exit(result.returncode)
