import AppKit

func debugLog(_ message: @autoclosure () -> String) {}

@main
struct SessionAppChecks {
    @MainActor static func main() {
        precondition(SessionAppDestination.codex(originator: "Codex Desktop", source: "vscode") == .codex)
        precondition(SessionAppDestination.codex(originator: "codex_chatgpt_ios_remote", source: "vscode") == .codex)
        precondition(SessionAppDestination.codex(originator: "codex_cli_rs", source: "cli") == .terminal)
        precondition(SessionAppDestination.codex(originator: "codex_vscode", source: "vscode") == .vscode)
        precondition(SessionAppDestination.codex(originator: "Antigravity", source: "vscode") == .antigravity)
        precondition(SessionAppDestination.codex(originator: "", source: "") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .desktop, ideName: "Terminal") == .claude)
        precondition(SessionAppDestination.claude(entrypoint: .terminal, ideName: "Visual Studio Code") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .vscode, ideName: "Antigravity") == .antigravity)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Cursor") == .cursor)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Terminal") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Unrecognised editor") == nil)
        for destination in [SessionAppDestination.codex, .claude, .terminal, .vscode, .antigravity] {
            let application = destination.bundleIdentifiers.lazy.compactMap {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
            }.first
            print("\(destination.label): \(application?.path ?? "not installed")")
        }
        precondition(SessionAppResolver.application(containing: "/Users/example/.local/bin/codex") == nil)
        precondition(SessionAppResolver.application(containing: "/Applications/ChatGPT.app/Contents/Resources/codex") == .codex)
        if CommandLine.arguments.count > 1 {
            let actual = SessionAppResolver.codexOwner(of: URL(fileURLWithPath: CommandLine.arguments[1]))
            precondition(actual == .terminal, "Resumed terminal session must override old Desktop metadata")
            print("Live transcript owner: Terminal")
        }
        let orcaBin = "/Applications/Orca.app/Contents/Resources/bin"
        let orcaTerminal = SessionAppResolver.terminal(environment: [
            "TERM_PROGRAM=Orca", "ORCA_TERMINAL_HANDLE=term_54f0", "ORCA_CLI_BIN_DIR=" + orcaBin,
            "__CFBundleIdentifier=com.stablyai.orca"], tty: nil)
        precondition(orcaTerminal?.tab == .commands([[orcaBin + "/orca", "terminal", "switch", "--terminal", "term_54f0"]])
                     && orcaTerminal?.bundleIdentifier == "com.stablyai.orca",
                     "terminal_orcaWithHandle_switchesTab")
        let orcaNoHandle = SessionAppResolver.terminal(environment: ["TERM_PROGRAM=Orca", "__CFBundleIdentifier=com.stablyai.orca"], tty: nil)
        precondition(orcaNoHandle?.tab == nil && orcaNoHandle?.bundleIdentifier == "com.stablyai.orca",
                     "terminal_orcaWithoutHandle_appOnly")
        let orcaNoCLI = SessionAppResolver.terminal(environment: ["TERM_PROGRAM=Orca", "ORCA_TERMINAL_HANDLE=term_54f0"], tty: nil)
        precondition(orcaNoCLI?.tab == nil && orcaNoCLI?.bundleIdentifier == "com.stablyai.orca",
                     "terminal_orcaWithoutCLIDir_appOnly")
        let orcaChat = SessionAppResolver.terminal(environment: ["__CFBundleIdentifier=com.stablyai.orca"], tty: nil)
        precondition(orcaChat?.tab == nil && orcaChat?.bundleIdentifier == "com.stablyai.orca",
                     "terminal_orcaChat_appOnly")
        // 백그라운드 세션 열기: 가짜 orca 가 받은 인자를 적는다. "notwt"로 끝나는 폴더는 Orca 의 워크트리가 아닌 것으로 친다.
        let fake = FileManager.default.temporaryDirectory.appendingPathComponent("orca-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fake) }
        let orca = fake.appendingPathComponent("orca"), calls = fake.appendingPathComponent("calls")
        try! Data(##"""
            #!/bin/sh
            for a in "$@"; do printf '%s|' "$a"; done >> "$(dirname "$0")/calls"; echo >> "$(dirname "$0")/calls"
            case "$4" in *notwt) exit 1;; esac

            """##.utf8).write(to: orca)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: orca.path)
        func attach(_ job: String, _ folder: String) -> [String]? {
            try? FileManager.default.removeItem(at: calls)
            guard let command = SessionAppLauncher.attachCommand(orca: orca.path, job: job, folder: folder) else { return nil }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command[0])
            process.arguments = Array(command.dropFirst())
            try! process.run()
            process.waitUntilExit()
            return ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        precondition(attach("6958c411", "/p/batch-server") == ["terminal|create|--worktree|path:/p/batch-server|--command|claude attach 6958c411|--focus|"],
                     "attachCommand_worktreeFolder_opensThere")
        precondition(attach("6958c411", "/p/notwt") == ["terminal|create|--worktree|path:/p/notwt|--command|claude attach 6958c411|--focus|",
                                                        "terminal|create|--worktree|active|--command|claude attach 6958c411|--focus|"],
                     "attachCommand_notWorktree_opensInActive")
        let odd = fake.path + "/a b $(touch pwned) notwt"
        precondition(attach("6958c411", odd)?.first == "terminal|create|--worktree|path:\(odd)|--command|claude attach 6958c411|--focus|"
                     && !FileManager.default.fileExists(atPath: fake.appendingPathComponent("pwned").path),
                     "attachCommand_oddFolder_passedLiterally")
        precondition(attach("x; touch pwned", "/p/batch-server") == nil, "attachCommand_unsafeJob_nil")
        print("PASS: input-host precedence, Desktop vs vscode transport, CLI, editors, unknown-host fallback")
    }
}
