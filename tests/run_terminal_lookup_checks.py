#!/usr/bin/env python3
"""ClaudeCodeManager.lookUpTerminals를 소스에서 잘라 가짜 조회로 돌린다.

새로 보인 세션 프로세스만 메인 스레드 밖에서 찾고, 끝난 프로세스는 잊고, 끝난 뒤에 도착한 결과는 버리는지 본다.
"""
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
claude = (root / "ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift").read_text()
start = claude.index("    private func lookUpTerminals(")
method = claude[start:claude.index("\n    }", start) + len("\n    }")].replace("private func", "func", 1)

swift = '''import Foundation

struct TerminalLocation: Equatable, Sendable { var bundleIdentifier: String? }
struct LiveSessionRecord { var terminalPid: Int }

/// 가짜 조회: 누구를 몇 번 찾았는지, 메인 스레드에서 찾았는지 적는다. `hold`한 pid는 `release`할 때까지 기다린다.
enum SessionAppResolver {
    private static let lock = NSLock()
    private static var gates: [Int: DispatchSemaphore] = [:]
    private(set) static var lookedUp: [Int] = []
    private(set) static var finished: Set<Int> = []
    private(set) static var onMainThread = false

    static func hold(_ pid: Int) { lock.withLock { gates[pid] = DispatchSemaphore(value: 0) } }
    static func release(_ pid: Int) { lock.withLock { gates.removeValue(forKey: pid) }?.signal() }
    static func snapshot() -> (lookedUp: [Int], finished: Set<Int>, onMain: Bool) {
        lock.withLock { (lookedUp, finished, onMainThread) }
    }

    static func terminal(pid: pid_t) -> TerminalLocation? {
        let gate = lock.withLock { () -> DispatchSemaphore? in
            lookedUp.append(Int(pid))
            if Thread.isMainThread { onMainThread = true }
            return gates[Int(pid)]
        }
        gate?.wait()
        lock.withLock { _ = finished.insert(Int(pid)) }
        return TerminalLocation(bundleIdentifier: "pid-\\(pid)")
    }
}

@MainActor
final class Fixture {
    var terminalsByPid: [Int: TerminalLocation] = [:]
    var terminalLookups: Set<Int> = []
''' + method + '''
}

@MainActor
func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<300 {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

@main
struct TerminalLookupChecks {
    @MainActor static func main() async {
        let fixture = Fixture()
        let both = ["a": LiveSessionRecord(terminalPid: 1), "b": LiveSessionRecord(terminalPid: 2)]
        SessionAppResolver.hold(1)
        fixture.lookUpTerminals(for: both)
        precondition(fixture.terminalLookups == [1, 2], "lookUpTerminals_newPids_tracked")
        let ok1 = await eventually { fixture.terminalsByPid[2] != nil }
        precondition(ok1, "lookUpTerminals_newPid_resolves")
        precondition(fixture.terminalsByPid[2]?.bundleIdentifier == "pid-2", "lookUpTerminals_newPid_storesItsTerminal")
        precondition(!SessionAppResolver.snapshot().onMain, "lookUpTerminals_lookup_offMainThread")

        // 두 조회가 다 시작된 뒤 다시 스캔하고, 새로 생겼을 조회가 돌 시간을 준다.
        let started = await eventually { SessionAppResolver.snapshot().lookedUp.count == 2 }
        precondition(started, "lookUpTerminals_bothLookupsStart")
        fixture.lookUpTerminals(for: both)
        try? await Task.sleep(nanoseconds: 100_000_000)
        precondition(SessionAppResolver.snapshot().lookedUp.sorted() == [1, 2], "lookUpTerminals_knownPid_notLookedUpAgain")

        // 두 프로세스가 모두 끝났다: 찾아 둔 것(pid 2)도, 찾는 중인 것(pid 1)도 잊는다. 그 뒤에 도착한 결과는 버린다.
        fixture.lookUpTerminals(for: [:])
        precondition(fixture.terminalLookups.isEmpty && fixture.terminalsByPid.isEmpty, "lookUpTerminals_endedPids_forgotten")
        SessionAppResolver.release(1)
        let ok2 = await eventually { SessionAppResolver.snapshot().finished.contains(1) }
        precondition(ok2, "lookUpTerminals_heldLookup_finishes")
        try? await Task.sleep(nanoseconds: 100_000_000)
        precondition(fixture.terminalsByPid[1] == nil, "lookUpTerminals_lateResultForEndedPid_dropped")

        // 같은 pid가 다시 보이면 다시 찾는다(pid는 재사용된다).
        fixture.lookUpTerminals(for: both)
        let ok3 = await eventually { fixture.terminalsByPid[1] != nil }
        precondition(ok3, "lookUpTerminals_reusedPid_lookedUpAgain")
        print("PASS: terminal lookup runs off the main thread once per process, forgets ended ones, drops late results")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="clangnotch-terminal-lookup-checks-") as folder:
    source = Path(folder) / "Checks.swift"
    source.write_text(swift)
    binary = Path(folder) / "checks"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    str(source), "-o", str(binary)], check=True)
    # 조회가 메인 스레드로 돌아오면 붙잡아 둔 조회가 메인을 막는다: 멈추지 말고 실패한다.
    subprocess.run([str(binary)], check=True, timeout=60)
