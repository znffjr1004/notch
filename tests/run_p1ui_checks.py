"""Run ClaudeAutoCompact (upstream 7304741) against a settings.json in a temporary home, the context bar's limit from
ClaudeCodeManager.contextUse cut out of its source, and check the <synthetic> model guard (upstream b76fb09).
"""
from pathlib import Path
import json
import os
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]


def method(source, head):
    start = source.index(head)
    end = source.index('\n    }\n', start) + len('\n    }\n')
    return source[start:end]


def fail(message):
    print('FAIL: ' + message)
    sys.exit(1)


manager = (root / 'ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift').read_text()

with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    home = tmp / 'home'
    (home / '.claude').mkdir(parents=True)
    settings = home / '.claude/settings.json'
    (tmp / 'main.swift').write_text(f'''import Foundation
struct TokenUsage {{ var inputTokens = 0; var cacheCreationInputTokens = 0; var cacheReadInputTokens = 0 }}
struct State {{ var tokenUsage: TokenUsage?; var model = "" }}
@MainActor final class Manager {{
    var sessionStates: [String: State] = [:]
    var windows: [String: Int] = [:]
    func contextWindow(for sessionId: String, used: Int) -> Int {{ windows[sessionId] ?? 200_000 }}
{method(manager, '    func contextUse(for sessionId: String)')}
}}
@main struct Main {{
    @MainActor static func main() {{
        let step = CommandLine.arguments[1]
        switch step {{
        case "use":
            let m = Manager()
            m.windows = ["a": 1_000_000, "b": 1_000_000]
            m.sessionStates["a"] = State(tokenUsage: TokenUsage(cacheReadInputTokens: 300_000), model: "claude-opus-5-5")
            m.sessionStates["b"] = State(tokenUsage: TokenUsage(cacheReadInputTokens: 450_000), model: "claude-opus-5-5")
            print(m.contextUse(for: "a")!.limit, m.contextUse(for: "b")!.limit)
        default:
            let window = Int(CommandLine.arguments[2])!
            print(ClaudeAutoCompact.window(model: step == "-" ? nil : step, contextWindow: window))
        }}
    }}
}}
''')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    str(root / 'ClangNotch/Core/ClaudeCode/ClaudeAutoCompact.swift'), str(tmp / 'main.swift'),
                    '-o', str(tmp / 'autocompact')], check=True)
    # NSHomeDirectory() follows CFFIXED_USER_HOME, not HOME: the real ~/.claude/settings.json is never read.
    env = dict(os.environ, CFFIXED_USER_HOME=str(home))

    def window(model, size):
        return subprocess.run([str(tmp / 'autocompact'), model, str(size)], env=env, capture_output=True,
                              text=True, check=True).stdout.strip()

    def write(body, mtime):
        settings.write_text(json.dumps(body))
        os.utime(settings, (mtime, mtime))

    cases = [
        (None, '-', 1_000_000, '400000', 'no setting on a 1M model is "auto", 400k'),
        (None, '-', 200_000, '200000', 'no setting on a 200k model is its window'),
        ({'autoCompactWindow': 250_000}, '-', 1_000_000, '250000', 'a top-level window is used'),
        ({'autoCompactWindow': 50_000}, '-', 1_000_000, '400000', 'a window under 100k is no setting'),
        ({'autoCompactWindow': 'auto'}, '-', 1_000_000, '400000', '"auto" at the top is no setting'),
        ({'autoCompactWindow': 250_000, 'models': {'claude-opus-5-5': {'autoCompactWindow': 300_000}}},
         'claude-opus-5-5[1m]', 1_000_000, '300000', "a model's own window replaces the top-level one"),
        ({'autoCompactWindow': 250_000, 'models': {'claude-opus-5-5': {'autoCompactWindow': 'auto'}}},
         'claude-opus-5-5', 1_000_000, '400000', "a model set to auto ignores the top-level window"),
        ({'autoCompactWindow': 250_000, 'models': {'claude-opus-5-5': {'autoCompactWindow': 50_000}}},
         'claude-opus-5-5', 1_000_000, '250000', 'a per-model window under 100k is no setting'),
        ({'autoCompactWindow': 900_000}, '-', 200_000, '200000', 'never past the model window'),
    ]
    for i, (body, model, size, expected, rule) in enumerate(cases):
        if body is None:
            settings.unlink(missing_ok=True)
        else:
            write(body, 1_000_000 + i)
        got = window(model, size)
        if got != expected:
            fail(f'{rule}: got {got}, expected {expected}')

    # The settings are read again only when the file's modification date changes (one process: cache in memory).
    (tmp / 'reread.swift').write_text('''import Foundation
@main struct Main {
    @MainActor static func main() {
        let path = NSHomeDirectory() + "/.claude/settings.json"
        let first = ClaudeAutoCompact.window(model: nil, contextWindow: 1_000_000)
        try! #"{"autoCompactWindow": 300000}"#.write(toFile: path, atomically: false, encoding: .utf8)
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: path)
        let same = ClaudeAutoCompact.window(model: nil, contextWindow: 1_000_000)
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000_000)], ofItemAtPath: path)
        let changed = ClaudeAutoCompact.window(model: nil, contextWindow: 1_000_000)
        print(first, same, changed)
    }
}
''')
    write({'autoCompactWindow': 250_000}, 1_000_000)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    str(root / 'ClangNotch/Core/ClaudeCode/ClaudeAutoCompact.swift'), str(tmp / 'reread.swift'),
                    '-o', str(tmp / 'reread')], check=True)
    got = subprocess.run([str(tmp / 'reread')], env=env, capture_output=True, text=True, check=True).stdout.strip()
    if got != '250000 250000 300000':
        fail(f'settings are cached until the file changes, then read again: got {got}')

    settings.unlink()
    got = window('use', 0)
    if got != '400000 1000000':
        fail(f'the context bar fills to the auto-compact window, and the whole window once past it: got {got}')

if not re.search(r'if let model = message\["model"\] as\? String, !model\.hasPrefix\("<"\)', manager):
    fail('Claude Code\'s own <synthetic> messages leave the session\'s model alone')

# 닫힌 날개의 서브에이전트 아이콘(업스트림 d72352e)과 드롭다운 머리의 세션 이름(fa65540·0d3be00).
view = (root / 'ClangNotch/Views/Notch/ClangNotchContentView.swift').read_text()
dropdowns = (root / 'ClangNotch/Views/Notch/AgentDropdownViews.swift').read_text()
label_start = dropdowns.index('struct SessionLabel: Equatable {')
label = dropdowns[label_start:dropdowns.index('\n}\n', label_start) + 3]
hats_start = view.index('    private var claudeWingHats:')
hats = view[hats_start:view.index('\n    }\n', hats_start) + 7].replace('private var', 'var', 1)
with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    (tmp / 'main.swift').write_text(f'''import SwiftUI
func L(_ korean: String, _ english: String) -> String {{ korean }}
enum ClosedAgentIconStack {{ static let maxIcons = 9 }}
struct Session {{ let id: String }}
@MainActor final class Manager {{
    var availableSessions: [Session] = []
    var sessionStates: [String: ClaudeCodeState] = [:]
    var hidden: Set<String> = []
    var selectedSession: Session?
    func isHidden(_ id: String) -> Bool {{ hidden.contains(id) }}
}}
struct Settings {{ var experimentalClaudeIconHats = true }}
{label}
@MainActor final class Wing {{
    let claudeCodeManager = Manager()
    var settings = Settings()
    var hatClock = 0
{hats}
}}
func subagent(_ id: String) -> ClaudeSubagent {{ ClaudeSubagent(id: id, description: "", agentType: "Explore", awaitedToolUseId: nil) }}
@main struct Main {{
    @MainActor static func main() {{
        let wing = Wing()
        var a = ClaudeCodeState(); a.turnStartTime = Date(); a.subagents = [subagent("x"), subagent("y")]
        var hidden = ClaudeCodeState(); hidden.turnStartTime = Date(); hidden.subagents = [subagent("z")]
        wing.claudeCodeManager.availableSessions = [Session(id: "a"), Session(id: "h")]
        wing.claudeCodeManager.sessionStates = ["a": a, "h": hidden]
        wing.claudeCodeManager.hidden = ["h"]
        guard wing.claudeWingHats == [.tophat, .propeller, .propeller] else {{
            print("one session with two subagents wears its own hat then a propeller per subagent, hidden sessions left out: \\(wing.claudeWingHats)"); exit(1)
        }}
        a.subagents = (0..<12).map {{ subagent("s\\($0)") }}
        wing.claudeCodeManager.sessionStates["a"] = a
        guard wing.claudeWingHats.count == ClosedAgentIconStack.maxIcons, wing.claudeWingHats.first == .wizard else {{
            print("copies stop at the icon stack's limit: \\(wing.claudeWingHats.count)"); exit(1)
        }}
        wing.settings.experimentalClaudeIconHats = false
        guard wing.claudeWingHats.isEmpty else {{ print("no hats unless the experiment is on"); exit(1) }}
        guard SessionLabel(title: "Fix login", folder: "notch").joined == "Fix login · notch",
              SessionLabel(title: nil, folder: "notch").joined == "notch",
              SessionLabel(title: "", folder: "notch").joined == "notch",
              SessionLabel(title: nil, folder: "").joined.isEmpty else {{ print("a session label joins its name and folder"); exit(1) }}
    }}
}}
''')
    sources = [str(root / f) for f in ['ClangNotch/Views/Notch/ClaudeIconHat.swift', 'ClangNotch/Models/ClaudeCodeModels.swift',
                                         'ClangNotch/Models/AgentInputModels.swift']]
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', *sources, str(tmp / 'main.swift'),
                    '-o', str(tmp / 'wing')], check=True)
    result = subprocess.run([str(tmp / 'wing')], capture_output=True, text=True)
    if result.returncode != 0:
        fail('wing: ' + (result.stdout + result.stderr).strip())

count = re.search(r'let claudeIconCount = claudeWorkingCount \+ claudeCodeManager\.availableSessions\s*'
                  r'\.filter \{ !claudeCodeManager\.isHidden\(\$0\.id\) \}\s*\.reduce\(0\) \{ \$0 \+ '
                  r'\(claudeCodeManager\.sessionStates\[\$1\.id\]\.map \{ \$0\.isActive \? \$0\.subagents\.count : 0 \}', view)
if not count:
    fail('the wing counts working subagents of the sessions it shows')
if view.count('claudeWingIcons(count: claudeIconCount') != 2 or 'claudeWorking: claudeIconCount,' not in view \
        or 'claudeWingIcons(count: claudeWorkingCount' in view:
    fail('both wing icon stacks and the wing width use the count with subagents')

print('PASS: subagent copies in the closed wing (propeller after session hats, hidden left out, capped), session labels, auto-compact window (auto 400k on 1M, top-level and per-model settings, <100k ignored, re-read on change), context bar limit, <synthetic> model kept out')
