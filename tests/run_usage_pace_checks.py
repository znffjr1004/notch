"""Run UsagePace's history pruning and window key cut out of UsageViews.swift (upstream baeac87, fba1652's series),
and ClaudeOAuthToken.newerInKeychain cut out of ClaudeUsageManager.swift (upstream 61bf29a, 47a4382) against a stub
Keychain.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]


def method(source, head):
    start = source.index(head)
    end = source.index('\n    }\n', start) + len('\n    }\n')
    return source[start:end].replace('private static func', 'static func', 1)


def fail(message):
    print('FAIL: ' + message)
    sys.exit(1)


def run_swift(name, code):
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        (tmp / 'main.swift').write_text(code)
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', str(tmp / 'main.swift'),
                        '-o', str(tmp / name)], check=True)
        result = subprocess.run([str(tmp / name)], capture_output=True, text=True)
        if result.returncode != 0:
            fail(f'{name}: {(result.stdout + result.stderr).strip()}')


views = (root / 'ClangNotch/Views/ClaudeCode/UsageViews.swift').read_text()
key_line = next(l for l in views.splitlines() if l.strip().startswith('let key = "'))

# 1. 창 기록 정리와 series 키.
run_swift('pace', f'''import Foundation
enum UsagePace {{
    struct Reading {{ let at: Date; let percent: Double }}
    static var history: [String: [Reading]] = [:]
    static let historyLimit = 16
{method(views, '    private static func prune(')}
    static func key(series: String, window: TimeInterval, resetsAt: Date) -> String {{
{key_line}
        return key
    }}
}}
@main struct Main {{
    static func main() {{
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let later = now.addingTimeInterval(86_400)
        let week = UsagePace.key(series: "claude.10080", window: 604_800, resetsAt: later)
        let opus = UsagePace.key(series: "claude.Opus", window: 604_800, resetsAt: later)
        guard week != opus else {{ print("weekly and Opus share a window and reset but must not share readings"); exit(1) }}

        let past = UsagePace.key(series: "claude.300", window: 18_000, resetsAt: now.addingTimeInterval(-600))
        UsagePace.history = [week: [.init(at: now, percent: 10)], past: [.init(at: now, percent: 50)]]
        UsagePace.prune(keeping: week, now: now)
        guard UsagePace.history[past] == nil, UsagePace.history[week] != nil else {{ print("a window whose reset is behind goes"); exit(1) }}

        // 17 live windows: the one read longest ago goes, the one being written stays even if it is the oldest.
        UsagePace.history = [:]
        for i in 0..<17 {{
            let k = UsagePace.key(series: "s\\(i)", window: 604_800, resetsAt: later)
            UsagePace.history[k] = [.init(at: now.addingTimeInterval(Double(i) * 60), percent: 1)]
        }}
        let keep = UsagePace.key(series: "s0", window: 604_800, resetsAt: later)
        let oldestOther = UsagePace.key(series: "s1", window: 604_800, resetsAt: later)
        UsagePace.prune(keeping: keep, now: now)
        guard UsagePace.history.count == 16 else {{ print("history keeps 16 windows, got \\(UsagePace.history.count)"); exit(1) }}
        guard UsagePace.history[keep] != nil else {{ print("the window being written stays"); exit(1) }}
        guard UsagePace.history[oldestOther] == nil else {{ print("the window read longest ago goes first"); exit(1) }}
    }}
}}
''')

if not re.search(r'guard !DemoMode\.isActive, let data = UserDefaults', views) \
        or not re.search(r'if !DemoMode\.isActive, let data = try\? JSONEncoder\(\)\.encode\(history\)', views):
    fail('a demo neither reads nor saves the pace history')
if 'UserDefaults.standard.removeObject(forKey: oldStorageKey)' not in views:
    fail('the mixed pre-series history is dropped')
for call in re.findall(r'UsagePace\.(?:projectedFraction|summary)\(([^)]*)\)', views) + re.findall(r'UsagePaceLine\(([^)]*)\)', views):
    if not call.startswith('series:'):
        fail('every pace call names its series: ' + call)

# 2. 토큰 갱신 경쟁: Claude Code 가 그사이 갱신한 토큰을 쓴다.
usage = (root / 'ClangNotch/Core/ClaudeCode/ClaudeUsageManager.swift').read_text()
run_swift('newer', f'''import Foundation
struct Creds {{
    let token: String
    let expiresAt: Double
    var isExpired: Bool {{ expiresAt > 0 && expiresAt < Date().timeIntervalSince1970 * 1000 }}
}}
nonisolated(unsafe) var keychain: Creds?
enum ClaudeOAuthToken {{
    static func readFromKeychain() -> Creds? {{ keychain }}
{method(usage, '    private static func newerInKeychain(')}
}}
@main struct Main {{
    static func main() async {{
        let future = (Date().timeIntervalSince1970 + 3_600) * 1000
        let ours = Creds(token: "a", expiresAt: future)
        keychain = Creds(token: "a", expiresAt: future)
        if await ClaudeOAuthToken.newerInKeychain(than: ours) != nil {{ print("the same token is not newer"); exit(1) }}
        keychain = Creds(token: "b", expiresAt: 1)
        if await ClaudeOAuthToken.newerInKeychain(than: ours) != nil {{ print("an expired token is not taken"); exit(1) }}
        keychain = nil
        if await ClaudeOAuthToken.newerInKeychain(than: ours) != nil {{ print("no Keychain item, nothing taken"); exit(1) }}
        keychain = Creds(token: "b", expiresAt: future)
        guard await ClaudeOAuthToken.newerInKeychain(than: ours)?.token == "b" else {{ print("Claude Code's fresh token is taken"); exit(1) }}
    }}
}}
''')

start = usage.index('    fileprivate static func refresh(_ creds: Creds)')
refresh = usage[start:usage.index('\n    }\n', start)]
first = refresh.index('if let newer = await newerInKeychain(than: creds) { return newer }')
post = refresh.index('URLSession.shared.data(for: request)')
failed = refresh.index('return await newerInKeychain(than: creds)')
before_write = refresh.index('Claude Code refreshed the token meanwhile')
write = refresh.index('writeToKeychain(updated)')
if not (first < post < failed < before_write < write):
    fail('refresh looks for Claude Code\'s token before asking, when the request fails and before writing back')

print('PASS: usage pace history (reset windows go, 16 kept, oldest read goes, per-series keys, demo kept out) and token refresh race (newer Keychain token taken before asking, on failure, before writing)')
