#!/usr/bin/env python3
"""ClaudeCodeManager.lookUpTerminals를 소스에서 잘라 가짜 조회(터미널과 에디터)로 돌린다.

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
enum SessionAppDestination: Equatable, Sendable { case vscode }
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

    /// 모든 프로세스가 에디터 안에 있다: 붙잡아 둔 pid 1 의 늦은 결과에도 에디터가 있다.
    static func editor(hosting pid: pid_t) -> SessionAppDestination? { .vscode }
}

@MainActor
final class Fixture {
    var terminalsByPid: [Int: TerminalLocation] = [:]
    var terminalLookups: Set<Int> = []
    var editorsByPid: [Int: SessionAppDestination] = [:]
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
        precondition(fixture.editorsByPid == [2: .vscode], "lookUpTerminals_editorFoundWithTerminal")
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
        precondition(fixture.editorsByPid.isEmpty, "lookUpTerminals_endedPids_editorsForgotten")
        SessionAppResolver.release(1)
        let ok2 = await eventually { SessionAppResolver.snapshot().finished.contains(1) }
        precondition(ok2, "lookUpTerminals_heldLookup_finishes")
        try? await Task.sleep(nanoseconds: 100_000_000)
        precondition(fixture.terminalsByPid[1] == nil, "lookUpTerminals_lateResultForEndedPid_dropped")
        precondition(fixture.editorsByPid.isEmpty, "lookUpTerminals_lateEditorForEndedPid_dropped")

        // 같은 pid가 다시 보이면 다시 찾는다(pid는 재사용된다).
        fixture.lookUpTerminals(for: both)
        let ok3 = await eventually { fixture.terminalsByPid[1] != nil }
        precondition(ok3, "lookUpTerminals_reusedPid_lookedUpAgain")
        print("PASS: terminal and editor lookup runs off the main thread once per process, forgets ended ones, drops late results")
    }
}
'''

# codexOwner(업스트림 53d4ab5): 롤아웃을 연 codex 프로세스에서 부모를 따라 올라가 첫 앱을 찾고, IntelliJ 안의 Air 의
# Codex 면 Air. lsof·ps 는 가짜 출력으로.
resolver = (root / "ClangNotch/Core/Coordinators/SessionAppResolver.swift").read_text()
def cut(head):
    start = resolver.index(head)
    return resolver[start:resolver.index("\n    }\n", start) + len("\n    }\n")]
owner_swift = """import Foundation
enum SessionAppDestination: Equatable { case intelliJ, air, vscode, terminal }
enum SessionAppResolver {
    nonisolated(unsafe) static var processes: [Int32: (parent: Int32, executable: String)] = [:]
    nonisolated(unsafe) static var owners = ""
    static func output(_ executable: String, _ arguments: [String]) -> String {
        if executable.hasSuffix("lsof") { return owners }
        guard let pid = Int32(arguments[1]), let process = processes[pid] else { return "" }
        return "  \\(process.parent) \\(process.executable)\\n"
    }
    static func application(containing executable: String) -> SessionAppDestination? {
        executable.contains("IntelliJ IDEA.app/") ? .intelliJ : executable.contains("Visual Studio Code.app/") ? .vscode
            : executable.contains("Terminal.app/") ? .terminal : nil
    }
""" + cut("    static func codexOwner(of file: URL)") + cut("    static func isAirAgent(") + cut("    static func codexApp(") + """}
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); exit(1) } }
let idea = "/Applications/IntelliJ IDEA.app/Contents/MacOS/idea"
let air = "/Users/a/Library/Caches/JetBrains/IntelliJIdea2026.2/acp-agents/codex-acp/2.13.0/bin/codex"
let file = URL(fileURLWithPath: "/rollout.jsonl")
func owner(_ chain: [String]) -> SessionAppDestination? {
    SessionAppResolver.owners = "101\\n"
    SessionAppResolver.processes = [:]
    for (index, executable) in chain.enumerated() {
        SessionAppResolver.processes[Int32(101 - index)] = (index == chain.count - 1 ? 1 : Int32(100 - index), executable)
    }
    return SessionAppResolver.codexOwner(of: file)
}
check(owner([air, "/usr/local/bin/node", idea]) == .air, "Air's Codex under IntelliJ is Air")
check(owner(["/opt/homebrew/bin/codex", "/bin/zsh", idea]) == .intelliJ, "a plain codex under IntelliJ is IntelliJ")
check(owner([air, "/Applications/Visual Studio Code.app/Contents/MacOS/Electron"]) == .vscode, "only IntelliJ makes Air")
check(owner(["/opt/homebrew/bin/codex", "/bin/zsh", "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"]) == .terminal, "a codex in Terminal")
check(owner(["/opt/homebrew/bin/codex", "/bin/zsh"]) == .terminal, "a codex with no app above it is a terminal's")
SessionAppResolver.owners = ""
check(SessionAppResolver.codexOwner(of: file) == nil, "no codex holds the file")
print("PASS: codexOwner follows the owner's parents to the first app, Air's Codex in IntelliJ is Air")
"""

with tempfile.TemporaryDirectory(prefix="clangnotch-terminal-lookup-checks-") as folder:
    source = Path(folder) / "Checks.swift"
    source.write_text(swift)
    binary = Path(folder) / "checks"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    str(source), "-o", str(binary)], check=True)
    # 조회가 메인 스레드로 돌아오면 붙잡아 둔 조회가 메인을 막는다: 멈추지 말고 실패한다.
    subprocess.run([str(binary)], check=True, timeout=60)
    owner_source = Path(folder) / "Owner.swift"
    owner_source.write_text(owner_swift)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", str(owner_source), "-o", str(Path(folder) / "owner")], check=True)
    subprocess.run([str(Path(folder) / "owner")], check=True, timeout=60)
