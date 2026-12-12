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

print('PASS: auto-compact window (auto 400k on 1M, top-level and per-model settings, <100k ignored, re-read on change), context bar limit, <synthetic> model kept out')
