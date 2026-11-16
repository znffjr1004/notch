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
        print("PASS: input-host precedence, Desktop vs vscode transport, CLI, editors, unknown-host fallback")
    }
}
