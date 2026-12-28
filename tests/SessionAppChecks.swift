import AppKit

func debugLog(_ message: @autoclosure () -> String) {}

@main
struct SessionAppChecks {
    @MainActor static func main() {
        precondition(SessionAppDestination.codex(originator: "Codex Desktop", source: "vscode") == .codex)
        precondition(SessionAppDestination.codex(originator: "air-plugin:idea", source: "appServer") == .air)
        precondition(SessionAppDestination(bundleIdentifier: "com.jetbrains.intellij") == .intelliJ)
        precondition(SessionAppDestination.intelliJ.isEditor)
        precondition(SessionAppDestination.terminal.openIcon == "terminal" && SessionAppDestination.ssh.openIcon == "terminal", "Terminal destinations show the terminal icon")
        precondition(SessionAppDestination.vscode.openIcon == "macwindow" && SessionAppDestination.codex.openIcon == "macwindow", "Apps and editors show a window icon")
        precondition(SessionAppResolver.isAirAgent("/Users/example/Library/Caches/JetBrains/IntelliJIdea2026.2/acp-agents/codex-acp/2.13.0/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex"))
        precondition(!SessionAppResolver.isAirAgent("/opt/homebrew/bin/codex"))
        precondition(SessionAppDestination.codex(originator: "codex_chatgpt_ios_remote", source: "vscode") == .codex)
        precondition(SessionAppDestination.codex(originator: "codex_cli_rs", source: "cli") == .terminal)
        precondition(SessionAppDestination.codex(originator: "codex_vscode", source: "vscode") == .vscode)
        precondition(SessionAppDestination.codex(originator: "Antigravity", source: "vscode") == .antigravity)
        precondition(SessionAppDestination.codex(originator: "", source: "") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .desktop, ideName: "Terminal") == .claude)
        precondition(SessionAppDestination.claude(entrypoint: .terminal, ideName: "Visual Studio Code") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .vscode, ideName: "Antigravity") == .antigravity)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Cursor") == .cursor)
        precondition(SessionAppDestination.claude(entrypoint: .vscode, ideName: "Grok Build") == .cursor, "Cursor's new name")
        precondition(SessionAppDestination.claude(entrypoint: .desktop, ideName: "Claude", editor: .vscode) == .claude, "The desktop app's session opens the desktop app")
        precondition(SessionAppDestination.claude(entrypoint: .terminal, ideName: "Terminal", editor: .cursor) == .cursor, "A CLI in Cursor's terminal opens Cursor")
        precondition(SessionAppDestination.claude(entrypoint: .terminal, ideName: "Terminal", editor: nil) == .terminal, "A CLI elsewhere opens its terminal")
        let vscodeTerminal = SessionAppDestination.codexTerminal(TerminalLocation(bundleIdentifier: "com.microsoft.VSCode"))
        precondition(vscodeTerminal.0 == .vscode && vscodeTerminal.1 == nil, "Codex in VS Code's terminal opens VS Code, no tab to look for")
        let iTerm = TerminalLocation(bundleIdentifier: "com.googlecode.iterm2", tab: .url(URL(string: "iterm2:///reveal?sessionid=x")!))
        let iTermTerminal = SessionAppDestination.codexTerminal(iTerm)
        precondition(iTermTerminal.0 == .terminal && iTermTerminal.1 == iTerm, "Codex in iTerm2 opens its tab")
        let unknown = SessionAppDestination.codexTerminal(TerminalLocation(bundleIdentifier: nil))
        precondition(unknown.0 == .terminal && unknown.1 == TerminalLocation(bundleIdentifier: nil), "An unknown terminal stays a terminal")
        let warp = TerminalLocation(bundleIdentifier: "dev.warp.Warp-Stable", tab: .url(URL(string: "warp://session/x")!))
        let warpTerminal = SessionAppDestination.codexTerminal(warp)
        precondition(warpTerminal.0 == .terminal && warpTerminal.1 == warp, "Codex in Warp, a known app that is no editor, opens its tab")
        precondition(SessionAppResolver.codexApp(.intelliJ, ownerExecutable: "/c/acp-agents/codex-acp/2/bin/codex") == .air, "Air's Codex in IntelliJ")
        precondition(SessionAppResolver.codexApp(.intelliJ, ownerExecutable: "/opt/homebrew/bin/codex") == .intelliJ)
        precondition(SessionAppResolver.codexApp(.vscode, ownerExecutable: "/c/acp-agents/codex-acp/2/bin/codex") == .vscode)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Terminal") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Unrecognised editor") == nil)
        for destination in [SessionAppDestination.codex, .claude, .terminal, .vscode, .antigravity] {
            let application = destination.bundleIdentifiers.lazy.compactMap {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
            }.first
            print("\(destination.label): \(application?.path ?? "not installed")")
        }
        precondition(SessionAppResolver.application(containing: "/Users/example/.local/bin/codex") == nil)
        precondition(SessionAppResolver.editor(among: [nil, nil, .cursor]) == .cursor, "An extension's process sits under its editor")
        precondition(SessionAppResolver.editor(among: [nil, .vscode, .terminal]) == .vscode, "The nearest app decides")
        precondition(SessionAppResolver.editor(among: [nil, .terminal, .vscode]) == nil, "A terminal opened from an editor is the terminal")
        precondition(SessionAppResolver.editor(among: [nil, .claude]) == nil, "Claude's own app is no editor")
        precondition(SessionAppResolver.editor(among: [nil, nil]) == nil, "No app up the chain")
        precondition(SessionAppDestination(bundleIdentifier: "com.todesktop.230313mzl4w4u92") == .cursor)
        precondition(SessionAppDestination(bundleIdentifier: "com.googlecode.iterm2") == nil)
        // 이 프로세스 자신은 어떤 에디터 안에도 없다(터미널이나 launchd 밑): 사슬을 끝까지 걸어도 멈추지 않고 nil 이거나 에디터다.
        _ = SessionAppResolver.editor(hosting: getpid())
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
        // 이미 붙은 터미널 찾기: 인자에 `attach <작업 id>` 가 이어져 있는 프로세스만(Orca 는 뒤에 인자를 더 붙인다). 그 명령을 띄운 셸이나 다른 작업은 아니다.
        precondition(SessionAppResolver.isAttach(["claude", "attach", "6958c411"], job: "6958c411")
                     && SessionAppResolver.isAttach(["node", "/x/cli.js", "attach", "6958c411"], job: "6958c411")
                     && SessionAppResolver.isAttach(["claude", "attach", "6958c411", "--plugin-dir", "/o r/ca"], job: "6958c411"),
                     "isAttach_attachCommand_true")
        precondition(!SessionAppResolver.isAttach(["claude", "attach", "bd193944"], job: "6958c411")
                     && !SessionAppResolver.isAttach(["/bin/sh", "-c", "claude attach 6958c411"], job: "6958c411")
                     && !SessionAppResolver.isAttach(["claude", "logs", "6958c411"], job: "6958c411")
                     && !SessionAppResolver.isAttach(["claude", "attach", "--help", "6958c411"], job: "6958c411")
                     && !SessionAppResolver.isAttach([], job: "6958c411"), "isAttach_otherCommands_false")
        // 실제 프로세스로: `script` 가 준 터미널에서 도는 셸의 인자에 `attach <id>` 가 있다.
        let attachedJob = "check-\(UUID().uuidString)"
        let held = Process()
        held.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        held.arguments = ["-q", "/dev/null", "/bin/sh", "-c", "sleep 20; :", "attach", attachedJob]
        held.standardInput = FileHandle.nullDevice
        held.standardOutput = FileHandle.nullDevice
        try! held.run()
        let deadline = Date().addingTimeInterval(5)
        while SessionAppResolver.attachedProcess(job: attachedJob) == nil, Date() < deadline { usleep(50_000) }
        precondition(SessionAppResolver.attachedProcess(job: attachedJob) != nil, "attachedProcess_running_found")
        precondition(SessionAppResolver.attachedProcess(job: attachedJob + "x") == nil, "attachedProcess_otherJob_nil")
        held.terminate()
        // TUI herdr: 가짜 herdr 가 받은 인자를 적고 0.9.5 처럼 새 패널을 JSON 으로 답한다. "nows"로 끝나는 폴더는 워크스페이스가
        // 없는 서버(tab create 실패), "fail"로 끝나는 폴더는 꺼진 서버(둘 다 실패)로 친다.
        try! Data(##"""
            #!/bin/sh
            for a in "$@"; do printf '%s|' "$a"; done >> "$(dirname "$0")/calls"; echo >> "$(dirname "$0")/calls"
            case "$1 $2 $4" in
              *fail) exit 1;;
              "tab create "*nows) echo '{"error":{"code":"workspace_not_found"}}' >&2; exit 1;;
              "tab create "*) echo '{"id":"cli:tab:create","result":{"root_pane":{"pane_id":"w1:p3","tab_id":"w1:t2"},"tab":{"tab_id":"w1:t2"}}}';;
              "workspace create "*) echo '{"result":{"root_pane":{"pane_id":"w1:p1"}}}';;
            esac

            """##.utf8).write(to: fake.appendingPathComponent("herdr"))
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.appendingPathComponent("herdr").path)
        func herdrAttach(_ job: String, _ folder: String) -> (calls: [String], status: Int32)? {
            try? FileManager.default.removeItem(at: calls)
            guard let command = SessionAppLauncher.herdrAttachCommand(job: job, folder: folder, path: fake.path + ":/usr/bin:/bin")
            else { return nil }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command[0])
            process.arguments = Array(command.dropFirst())
            process.standardError = FileHandle.nullDevice
            try! process.run()
            process.waitUntilExit()
            let lines = ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            return (lines, process.terminationStatus)
        }
        let herdrOpened = herdrAttach("6958c411", "/p/batch-server")
        precondition(herdrOpened?.calls == ["tab|create|--cwd|/p/batch-server|--focus|", "pane|run|w1:p3|claude attach 6958c411|"]
                     && herdrOpened?.status == 0, "herdrAttachCommand_folder_createsTabThenRuns")
        precondition(herdrAttach("6958c411", "/p/nows")?.calls == ["tab|create|--cwd|/p/nows|--focus|",
                                                                   "workspace|create|--cwd|/p/nows|--focus|",
                                                                   "pane|run|w1:p1|claude attach 6958c411|"],
                     "herdrAttachCommand_noWorkspace_createsWorkspace")
        let herdrDown = herdrAttach("6958c411", "/p/fail")
        precondition(herdrDown?.calls == ["tab|create|--cwd|/p/fail|--focus|", "workspace|create|--cwd|/p/fail|--focus|"]
                     && herdrDown?.status != 0, "herdrAttachCommand_serverDown_noRun")
        let herdrOdd = fake.path + "/a b $(touch pwned)"
        precondition(herdrAttach("6958c411", herdrOdd)?.calls.first == "tab|create|--cwd|\(herdrOdd)|--focus|"
                     && !FileManager.default.fileExists(atPath: fake.appendingPathComponent("pwned").path),
                     "herdrAttachCommand_oddFolder_passedLiterally")
        precondition(herdrAttach("x; touch pwned", "/p/batch-server") == nil, "herdrAttachCommand_unsafeJob_nil")
        // 끝난 대화 이어 가기: 대화 id 는 UUID 여야만 명령이 된다. 파일 이름과 훅에서 오는 값이라 셸에 그대로 넣으면 안 된다.
        let conversation = "0b7b8a52-6f0e-4b52-9a57-6d1c2f3e4a5b"
        let resume = SessionCommand.resume(.claude, conversation: conversation)!
        precondition(resume.line == "claude --resume \(conversation)"
                     && SessionCommand.resume(.codex, conversation: conversation)?.line == "codex resume \(conversation)",
                     "resume_uuid_command")
        for unsafe in ["", "x; touch pwned", "\(conversation); touch pwned", "$(touch pwned)", "--help", conversation + "\n"] {
            precondition(SessionCommand.resume(.claude, conversation: unsafe) == nil && SessionCommand.resume(.codex, conversation: unsafe) == nil,
                         "resume_notUUID_nil")
        }
        func recorded(_ command: [String]) -> [String] {
            try? FileManager.default.removeItem(at: calls)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command[0])
            process.arguments = Array(command.dropFirst())
            process.standardError = FileHandle.nullDevice
            try! process.run()
            process.waitUntilExit()
            return ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        // 다른 워크트리에서는 대화가 이어지지 않는다: Orca 가 모르는 폴더면 거기서 끝내고 기본 터미널에 맡긴다.
        precondition(recorded(SessionAppLauncher.orcaCommand(resume, orca: orca.path, folder: "/p/notwt", orActive: false))
                     == ["terminal|create|--worktree|path:/p/notwt|--command|\(resume.line)|--focus|"], "orcaCommand_notWorktree_notInActive")
        precondition(recorded(SessionAppLauncher.herdrCommand(resume, folder: "/p/app", path: fake.path + ":/usr/bin:/bin"))
                     == ["tab|create|--cwd|/p/app|--focus|", "pane|run|w1:p3|\(resume.line)|"], "herdrCommand_resume_runsInFolder")
        precondition(SessionAppLauncher.herdrAppCommand(resume, folder: "/p/app", path: "/x")?.last
                     == #"{"argv":["claude","--resume","\#(conversation)"],"folder":"/p/app"}"#, "herdrAppCommand_resume_argv")
        // 기본 터미널: 폴더 이름의 따옴표와 `$( )` 는 글자 그대로이고, 스크립트는 자기를 지운다.
        let oddHome = fake.appendingPathComponent("it's $(touch pwned) `x`")
        try! FileManager.default.createDirectory(at: oddHome, withIntermediateDirectories: true)
        let script = fake.appendingPathComponent("resume.command")
        try! Data(SessionAppLauncher.terminalScript(resume, folder: oddHome.path)
            .replacingOccurrences(of: "#!/bin/zsh -li", with: "#!/bin/zsh -f")
            .replacingOccurrences(of: "exec \(resume.line)", with: "exec /bin/pwd").utf8).write(to: script)
        let ran = Process(), told = Pipe()
        ran.executableURL = URL(fileURLWithPath: "/bin/zsh")
        ran.arguments = ["-f", script.path]
        ran.currentDirectoryURL = fake
        ran.standardOutput = told
        try! ran.run()
        ran.waitUntilExit()
        let place = String(decoding: told.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .newlines)
        precondition(place.hasSuffix("it's $(touch pwned) `x`") && !FileManager.default.fileExists(atPath: script.path)
                     && !FileManager.default.fileExists(atPath: fake.appendingPathComponent("pwned").path), "terminalScript_oddFolder_literal")
        // Herdr.app: 폴더는 JSON 안에서만 이스케이프된다.
        precondition(SessionAppLauncher.herdrAppAttachCommand(job: "6958c411", folder: #"/p/a "b""#, path: "/x")
                     == ["/usr/bin/env", "PATH=/x", "herdr-app", "do", "tab.new",
                         #"{"argv":["claude","attach","6958c411"],"folder":"/p/a \"b\""}"#],
                     "herdrAppAttachCommand_jsonArgs")
        precondition(SessionAppLauncher.herdrAppAttachCommand(job: "x; touch pwned", folder: "/p", path: "/x") == nil,
                     "herdrAppAttachCommand_unsafeJob_nil")
        // Herdr 안의 세션: TUI 패널은 탭 → 패널을 먼저 보인다(그 뒤는 화면의 herdr 클라이언트 터미널 몫이라 이 Mac 에 따라 다르다).
        let herdrPane = SessionAppResolver.terminal(environment: [
            "TERM_PROGRAM=herdr", "HERDR_PANE_ID=w1:p2", "HERDR_TAB_ID=w1:t1", "HERDR_SOCKET_PATH=/s.sock",
            "HERDR_BIN_PATH=/opt/homebrew/bin/herdr", "__CFBundleIdentifier=com.mitchellh.ghostty"], tty: nil)
        guard case .commands(let herdrShow)? = herdrPane?.tab else { preconditionFailure("terminal_herdrWithPane_focusesTabAndPane") }
        let herdrCLI = ["/usr/bin/env", "HERDR_SOCKET_PATH=/s.sock", "/opt/homebrew/bin/herdr"]
        precondition(Array(herdrShow.prefix(2)) == [herdrCLI + ["tab", "focus", "w1:t1"], herdrCLI + ["agent", "focus", "w1:p2"]]
                     && herdrPane?.bundleIdentifier != nil, "terminal_herdrWithPane_focusesTabAndPane")
        let herdrPaneOnly = SessionAppResolver.terminal(environment: ["TERM_PROGRAM=herdr", "HERDR_PANE_ID=w1:p2"], tty: nil)
        guard case .commands(let paneOnlyShow)? = herdrPaneOnly?.tab else { preconditionFailure("terminal_herdrPaneOnly_agentFocusViaPath") }
        precondition(paneOnlyShow.first == ["/usr/bin/env", "PATH=" + SessionAppResolver.herdrPath, "herdr", "agent", "focus", "w1:p2"],
                     "terminal_herdrPaneOnly_agentFocusViaPath")
        let herdrNoPane = SessionAppResolver.terminal(environment: ["TERM_PROGRAM=herdr", "__CFBundleIdentifier=com.mitchellh.ghostty"], tty: nil)
        precondition(herdrNoPane?.tab == nil && herdrNoPane?.bundleIdentifier == "com.mitchellh.ghostty",
                     "terminal_herdrWithoutPane_appOnly")
        let herdrApp = SessionAppResolver.terminal(environment: ["HC_TERMINAL_ID=t7"], tty: nil)
        precondition(herdrApp?.bundleIdentifier == "dev.herdr.app"
                     && herdrApp?.tab == .commands([["/usr/bin/env", "PATH=" + SessionAppResolver.herdrPath, "herdr-app", "do",
                                                    "pane.focus", "--terminal", "t7"]]),
                     "terminal_herdrAppTerminal_paneFocus")
        print("PASS: input-host precedence, Desktop vs vscode transport, CLI, editors, unknown-host fallback")
    }
}
