#!/usr/bin/env python3
"""ClaudeCodeManager.openBackgroundJob을 소스에서 잘라 가짜 조회와 런처로 돌린다.

이미 `claude attach`로 붙은 터미널이 있으면 그 탭으로 가고, 없을 때만 새 탭을 하나 여는지, 잠금이 풀리는지 본다.
"""
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
claude = (root / "ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift").read_text()
start = claude.index("    private func openBackgroundJob(")
method = claude[start:claude.index("\n    }\n", start) + len("\n    }\n")].replace("private func", "func", 1)

swift = '''import Foundation

struct TerminalLocation: Equatable, Sendable { var bundleIdentifier: String? }
enum SessionAppDestination { case terminal }
enum BackgroundSessionApp: String { case orca, herdr }
@MainActor final class AppSettings { static let shared = AppSettings(); var backgroundSessionApp = "herdr" }

/// 가짜 조회: 붙은 프로세스와 그 터미널을 정해 둔다.
enum SessionAppResolver {
    nonisolated(unsafe) static var attached: pid_t?
    nonisolated(unsafe) static var location: TerminalLocation?
    nonisolated(unsafe) static var onMainThread = false

    static func attachedProcess(job: String) -> pid_t? {
        if Thread.isMainThread { onMainThread = true }
        usleep(50_000)
        return attached
    }
    static func terminal(pid: pid_t) -> TerminalLocation? { location }
}

/// 가짜 런처: 포커스한 터미널과 새로 연 탭을 적는다.
@MainActor enum SessionAppLauncher {
    static var focused: [TerminalLocation?] = []
    static var newTabs: [String] = []
    static var hasApp = true

    static func open(_ destination: SessionAppDestination, in terminal: TerminalLocation?) { focused.append(terminal) }
    static func attach(job: String, folder: String, in app: BackgroundSessionApp) -> Bool {
        newTabs.append("\\(job)|\\(folder)|\\(app.rawValue)")
        return hasApp
    }
}

@MainActor final class Fixture {
    var openingJobs: Set<String> = []
''' + method + '''
}

@main struct BackgroundJobOpenChecks {
    @MainActor static func main() async {
        let fixture = Fixture()

        // 붙은 터미널이 없다: 동시에 두 번 클릭해도 새 탭은 하나, 다른 작업은 막지 않는다.
        async let first = fixture.openBackgroundJob("j", folder: "/p")
        async let second = fixture.openBackgroundJob("j", folder: "/p")
        async let other = fixture.openBackgroundJob("k", folder: "/q")
        let handled = await [first, second, other]
        precondition(handled == [true, true, true], "openBackgroundJob_notAttached_handled")
        precondition(SessionAppLauncher.newTabs.sorted() == ["j|/p|herdr", "k|/q|herdr"], "openBackgroundJob_clickedTwice_oneNewTab")
        precondition(SessionAppLauncher.focused.isEmpty, "openBackgroundJob_notAttached_noFocus")
        precondition(!SessionAppResolver.onMainThread, "openBackgroundJob_lookup_offMainThread")
        _ = await fixture.openBackgroundJob("j", folder: "/p")
        precondition(SessionAppLauncher.newTabs.count == 2, "openBackgroundJob_clickedAgainWhileOpening_noNewTab")
        try? await Task.sleep(for: .seconds(3.5))
        precondition(fixture.openingJobs.isEmpty, "openBackgroundJob_afterOpening_unlocked")

        // 이미 붙어 있다: 클릭할 때마다 그 탭으로 가고 새 탭은 열지 않는다.
        SessionAppResolver.attached = 9
        SessionAppResolver.location = TerminalLocation(bundleIdentifier: "orca")
        for _ in 0..<2 {
            let shown = await fixture.openBackgroundJob("j", folder: "/p")
            precondition(shown && fixture.openingJobs.isEmpty, "openBackgroundJob_attached_handledAndUnlocked")
        }
        precondition(SessionAppLauncher.focused == [.init(bundleIdentifier: "orca"), .init(bundleIdentifier: "orca")]
                     && SessionAppLauncher.newTabs.count == 2, "openBackgroundJob_attached_focusesItsTab")

        // 붙어 있지만 어느 터미널인지 모른다: 새 탭 없이 터미널 앱만 앞으로.
        SessionAppResolver.location = nil
        let unknown = await fixture.openBackgroundJob("j", folder: "/p")
        precondition(unknown && SessionAppLauncher.focused.last == .some(TerminalLocation())
                     && SessionAppLauncher.newTabs.count == 2, "openBackgroundJob_attachedUnknownTerminal_noNewTab")

        // 열 앱이 없다: false 로 여느 세션처럼 열게 하고, 다음 클릭을 막지 않는다.
        SessionAppResolver.attached = nil
        SessionAppLauncher.hasApp = false
        let opened = await fixture.openBackgroundJob("j", folder: "/p")
        precondition(!opened && fixture.openingJobs.isEmpty, "openBackgroundJob_noApp_falseAndUnlocked")
        print("PASS: a background session goes to the tab it is attached in, and opens one new tab only when there is none")
    }
}
'''

with tempfile.TemporaryDirectory() as tmp:
    source = Path(tmp) / "BackgroundJobOpenChecks.swift"
    source.write_text(swift)
    binary = Path(tmp) / "checks"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", str(source), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
