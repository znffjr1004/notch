#!/usr/bin/env python3
"""Run the real Codex limit read cut out of CodexManager against fake `codex` executables (one that hangs, one that
exits without answering, one that answers), the snapshot merge that clears a failed read, and the now-playing retry
wait. Upstream 83daa44.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import time

root = Path(__file__).resolve().parents[1]


def read(path):
    return (root / path).read_text()


def method(source, head):
    start = source.index(head)
    end = source.index('\n    }\n', start) + len('\n    }\n')
    return source[start:end].replace('private func', 'func', 1).replace('private static func', 'static func', 1)


def fail(message):
    print('FAIL: ' + message)
    sys.exit(1)


codex = read('ClangNotch/Core/Codex/CodexManager.swift')
models = read('ClangNotch/Models/CodexModels.swift')
# 한도 모델만: 파일의 나머지는 다른 모델 파일을 끌어온다.
limits = models[models.index('struct CodexRateLimitWindow'):models.index('// MARK: - 전체 상태')]
playing = read('ClangNotch/Core/Media/NowPlayingMonitor.swift')

fixture = f'''import Foundation
func debugLog(_ message: @autoclosure () -> String) {{}}
{limits}
@MainActor
final class Fixture {{
    var rateLimitProcess: Process?
    var isRefreshingRateLimits = false
    var rateLimitReadFailedAt: Date?
    var rateLimitAnswered = false
    var rateLimitOutputBuffer = Data()
    var rateLimits = CodexRateLimits()
    var primaryRateLimitUpdatedAt = Date.distantPast
    var secondaryRateLimitUpdatedAt = Date.distantPast
    var executable: URL?
    static let rateLimitReadLimit: TimeInterval = 0.6
    static let rateLimitKillGrace: TimeInterval = 0.6
    func codexExecutableURL() -> URL? {{ executable }}
{method(codex, '    private func applyDirectRateLimits(')}
{method(codex, '    private func parseDirectRateLimitWindow(')}
{method(codex, '    private func refreshRateLimitsDirectly(')}
{method(codex, '    private func rateLimitReadEnded(')}
{method(codex, '    private func handleRateLimitOutput(')}
{method(codex, '    private func sendAppServerMessage(')}
{method(codex, '    private func mergeRateLimits(')}
}}

func spin(_ seconds: TimeInterval) {{ RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }}
func check(_ ok: Bool, _ message: String) {{ if !ok {{ print(message); exit(1) }} }}

@main struct Main {{
    @MainActor static func main() {{
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let f = Fixture()

        // Missing executable: nothing starts, nothing fails.
        f.executable = nil
        f.refreshRateLimitsDirectly()
        check(f.rateLimitProcess == nil && !f.isRefreshingRateLimits && f.rateLimitReadFailedAt == nil, "missing codex changed state")

        // Can't launch (not executable): failed at once, slot free.
        f.executable = folder.appendingPathComponent("nonexistent")
        f.refreshRateLimitsDirectly()
        check(f.rateLimitProcess == nil && !f.isRefreshingRateLimits && f.rateLimitReadFailedAt != nil, "unlaunchable codex not marked failed")
        f.rateLimitReadFailedAt = nil

        // Hangs: killed after the limit, slot freed, failure noted, the next read starts.
        f.executable = folder.appendingPathComponent("hang")
        f.refreshRateLimitsDirectly()
        let hung = f.rateLimitProcess
        check(hung != nil && f.isRefreshingRateLimits, "hang read didn't start")
        spin(0.85)
        check(hung?.isRunning == false, "hung app-server not sent SIGTERM at the limit (still running before the SIGKILL grace)")
        spin(1)
        check(f.rateLimitProcess == nil && !f.isRefreshingRateLimits, "hung app-server still holds the slot")
        check(hung?.isRunning == false, "hung app-server not killed")
        check(f.rateLimitReadFailedAt != nil, "hung read not marked failed")
        f.refreshRateLimitsDirectly()
        check(f.rateLimitProcess != nil, "next read couldn't start after a hang")
        f.rateLimitProcess?.terminate()
        spin(1)

        // Exits without answering: failed at once, the later limit timer leaves it alone.
        f.rateLimitReadFailedAt = nil
        f.executable = folder.appendingPathComponent("silent")
        f.refreshRateLimitsDirectly()
        spin(0.4)
        let failedAt = f.rateLimitReadFailedAt
        check(failedAt != nil && f.rateLimitProcess == nil, "silent exit not marked failed")
        spin(1)
        check(f.rateLimitReadFailedAt == failedAt, "limit timer touched a finished read")

        // Ignores SIGTERM: the slot frees at the limit, SIGKILL ends it after the grace.
        f.executable = folder.appendingPathComponent("stubborn")
        f.refreshRateLimitsDirectly()
        let stubborn = f.rateLimitProcess
        spin(0.85)
        check(f.rateLimitProcess == nil && stubborn?.isRunning == true, "SIGTERM-proof app-server: slot not freed at the limit, or killed before the grace")
        spin(1.2)
        check(stubborn?.isRunning == false, "SIGTERM-proof app-server not killed after the grace")

        // Answers with real limits: applied, and the earlier failure is cleared by the read itself.
        f.rateLimitReadFailedAt = Date()
        f.executable = folder.appendingPathComponent("answers")
        f.refreshRateLimitsDirectly()
        // Another process ending while this read holds the slot changes nothing.
        let holder = f.rateLimitProcess
        let failedBefore = f.rateLimitReadFailedAt
        f.rateLimitReadEnded(Process())
        check(f.rateLimitProcess === holder && f.isRefreshingRateLimits && f.rateLimitReadFailedAt == failedBefore,
              "a stranger process ending freed the slot or touched the failure")
        spin(1.5)
        check(f.rateLimits.primary?.usedPercent == 40, "answer not applied (\\(String(describing: f.rateLimits.primary)))")
        check(f.rateLimitReadFailedAt == nil, "a good app-server read left the failure up")
        check(f.rateLimitProcess == nil && !f.isRefreshingRateLimits, "answered read still holds the slot")

        // A timed-out app-server still talks during the SIGKILL grace: its late answer must not land in the new read,
        // nor stop it.
        f.rateLimits = CodexRateLimits()
        f.executable = folder.appendingPathComponent("late")
        f.refreshRateLimitsDirectly()
        spin(0.65)
        check(f.rateLimitProcess == nil, "late read didn't time out")
        f.executable = folder.appendingPathComponent("slowanswers")
        f.refreshRateLimitsDirectly()
        spin(1.5)
        let used = f.rateLimits.primary?.usedPercent
        check(used != 77, "a timed-out app-server's late answer reached the new read")
        check(used == 40, "the new read gave no answer within its own limit (\\(String(describing: used))) — test timing")
        check(f.rateLimitReadFailedAt == nil && f.rateLimitProcess == nil,
              "the new read didn't finish on its own answer (failed \\(String(describing: f.rateLimitReadFailedAt)), holder \\(String(describing: f.rateLimitProcess)))")
        // With no newer read in its place, a late answer still counts (and clears the timeout's failure).
        f.rateLimits = CodexRateLimits()
        f.executable = folder.appendingPathComponent("late")
        f.refreshRateLimitsDirectly()
        spin(0.65)
        check(f.rateLimitReadFailedAt != nil, "late read wasn't marked failed at its limit")
        spin(0.6)
        check(f.rateLimits.primary?.usedPercent == 77 && f.rateLimitReadFailedAt == nil,
              "a late answer with no newer read was dropped (\\(String(describing: f.rateLimits.primary)))")
        spin(0.6)

        // ...nor count as the new read's answer when the new read then fails.
        f.executable = folder.appendingPathComponent("late")
        f.refreshRateLimitsDirectly()
        spin(0.65)
        let lateFailed = f.rateLimitReadFailedAt ?? .distantFuture
        f.executable = folder.appendingPathComponent("slowfail")
        f.refreshRateLimitsDirectly()
        spin(1.5)
        check((f.rateLimitReadFailedAt ?? .distantPast) > lateFailed, "a timed-out app-server's late answer hid the new read's failure")

        // The next read starts unanswered: a silent one after a good one is a failure again.
        f.executable = folder.appendingPathComponent("silent")
        f.refreshRateLimitsDirectly()
        spin(0.4)
        check(f.rateLimitReadFailedAt != nil, "a failed read after a good one not marked failed (answered not reset)")

        // A newer snapshot clears the failure; an older one doesn't.
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let window = CodexRateLimitWindow(usedPercent: 40, windowMinutes: 300, resetsAt: nil)
        f.rateLimitReadFailedAt = t0
        f.mergeRateLimits(CodexRateLimits(primary: window), at: t0.addingTimeInterval(-1))
        check(f.rateLimitReadFailedAt == t0, "older snapshot cleared the failure")
        f.mergeRateLimits(CodexRateLimits(primary: window), at: t0.addingTimeInterval(1))
        check(f.rateLimitReadFailedAt == nil, "newer snapshot kept the failure")
        print("ok")
    }}
}}
'''

scripts = {
    'hang': '#!/bin/sh\nexec sleep 30\n',
    'silent': '#!/bin/sh\nexit 1\n',
    'stubborn': "#!/bin/sh\ntrap '' TERM\nexec sleep 30\n",
    # Reads initialize, answers id 1, reads initialized + the limits read, answers id 2.
    # Ignores SIGTERM, answers id 1, then the limits only after the 0.6 s limit (77 %).
    'late': "#!/bin/sh\ntrap '' TERM\nread a\necho '{\"id\":1,\"result\":{}}'\nread b\nread c\nsleep 0.8\n"
            "echo '{\"id\":2,\"result\":{\"rateLimits\":{\"limitId\":\"codex\",\"primary\":{\"usedPercent\":77,\"windowDurationMins\":300}}}}'\nsleep 5\n",
    # Answers id 1, then gives up 0.3 s in without the limits.
    'slowfail': '#!/bin/sh\nread a\necho \'{"id":1,"result":{}}\'\nread b\nread c\nsleep 0.3\nexit 1\n',
    # Answers the limits 0.3 s in (40 %), inside the limit.
    'slowanswers': '#!/bin/sh\nread a\necho \'{"id":1,"result":{}}\'\nread b\nread c\nsleep 0.3\n'
                   'echo \'{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":40,"windowDurationMins":300}}}}\'\nread d\n',
    'answers': '#!/bin/sh\nread a\necho \'{"id":1,"result":{}}\'\nread b\nread c\n'
               'echo \'{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":40,"windowDurationMins":300}}}}\'\nread d\n',
}

with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    for name, body in scripts.items():
        (tmp / name).write_text(body)
        (tmp / name).chmod(0o755)
    (tmp / 'main.swift').write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    str(tmp / 'main.swift'), '-o', str(tmp / 'codex')], check=True)
    # A freshly written executable's first launch costs up to ~0.3 s (measured): run each fake once so the timed
    # scenarios measure the app-server, not that.
    warm = [subprocess.Popen([str(tmp / name)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL) for name in scripts]
    time.sleep(0.5)
    for p in warm:
        p.kill()
        p.wait()
    result = subprocess.run([str(tmp / 'codex'), str(tmp)], capture_output=True, text=True, timeout=60)
    if result.returncode != 0 or result.stdout.strip() != 'ok':
        fail(f'codex limit read: {result.stdout.strip()} {result.stderr.strip()}')

    # Now playing: three quick exits rest for five minutes and count again, not off until relaunch.
    (tmp / 'np.swift').write_text(f'''import Foundation
enum NowPlayingMonitor {{
    static let restLimit: TimeInterval = 300
{method(playing, '    static func nextTry(')}
}}
@main struct Main {{
    static func main() {{
        for (exits, wait, after) in [(0, 5.0, 0), (2, 5.0, 2), (3, 300.0, 0), (4, 300.0, 0)] {{
            let next = NowPlayingMonitor.nextTry(quickExits: exits)
            if next.wait != wait || next.quickExits != after {{ print("nextTry(\\(exits)) = \\(next)"); exit(1) }}
        }}
    }}
}}
''')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', str(tmp / 'np.swift'),
                    '-o', str(tmp / 'np')], check=True)
    result = subprocess.run([str(tmp / 'np')], capture_output=True, text=True)
    if result.returncode != 0:
        fail(f'now playing retry: {result.stdout.strip()}')

# Stopping the watch clears the failure; the cards show it only after their own busy states.
stop = method(codex, '    func stopWatching(')
if 'rateLimitReadFailedAt = nil' not in stop:
    fail('CodexManager.stopWatching clears a failed limit read')
usage = read('ClangNotch/Views/ClaudeCode/UsageViews.swift')
countdown = usage[usage.index('    private var nextPollCountdown: some View {'):usage.index('    static func formatCountdown(')]
order = [countdown.index(k) for k in ('if needsReauth', 'usageManager.isLoading', 'usageManager.lastError != nil', 'usageManager.nextRefreshAt')]
if order != sorted(order) or 'UsageStalePill()' not in countdown[order[2]:order[3]]:
    fail('Claude card header: sign-in, refreshing, 갱신 실패, then the countdown')
if '.opacity(usageManager.lastError != nil ? UsageStalePill.dim : 1)' not in usage:
    fail('Claude card dims its figures after a failed read')
codex_card = usage[usage.index('struct CodexUsageNotchSection'):]
order = [codex_card.index(k) for k in ('codexManager.isRefreshingRateLimits {', 'codexManager.rateLimitReadFailedAt != nil {', 'codexManager.nextRateLimitRefreshAt')]
if order != sorted(order) or 'UsageStalePill()' not in codex_card[order[1]:order[2]]:
    fail('Codex card header: refreshing, 갱신 실패, then the countdown')
if '.opacity(codexManager.rateLimitReadFailedAt != nil ? UsageStalePill.dim : 1)' not in codex_card:
    fail('Codex card dims its figures after a failed read')

start = method(playing, '    private func start(')
if 'quickExits < 3' in start or '!bridgeMissing' not in start:
    fail('NowPlayingMonitor.start stops only for a missing bridge, not after quick exits')
if start.count('bridgeMissing = true') != 2:
    fail('NowPlayingMonitor.start latches a missing or unlaunchable bridge (bridgeMissing = true, both places)')
if 'quickExits = 3' in playing:
    fail('NowPlayingMonitor still turns itself off with quickExits = 3')
exited = method(playing, '    private func exited(')
if 'quickExits < 3' in exited:
    fail('NowPlayingMonitor.exited gives up after three quick exits instead of resting and retrying')
for needle, why in [('Self.nextTry(quickExits: quickExits)', 'exited asks nextTry when to retry'),
                    ('quickExits = next.quickExits', 'exited resets the quick-exit count after a rest'),
                    ('.now() + next.wait', 'exited waits the rest nextTry gives')]:
    if needle not in exited:
        fail('NowPlayingMonitor.' + why)

print('PASS: failed reads (codex limit read, snapshot merge, now playing retry)')
