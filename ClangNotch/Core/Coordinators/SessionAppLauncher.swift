import AppKit

/// 터미널 세션 자신의 터미널 앱과, 그 터미널이 지원하면 탭이나 패널. 세션이 터미널에서 실행되지만 어느 터미널인지
/// 모르면 비어 있다.
struct TerminalLocation: Equatable, Sendable {
    /// 터미널에 탭이나 패널을 보이라고 하는 방법. 런처는 이름으로 터미널을 알지 못한다: `SessionAppResolver` 가 터미널이
    /// 프로세스에 남긴 것에서 방법을 고른다.
    enum Tab: Equatable, Sendable {
        /// 터미널이 스스로 여는 주소.
        case url(URL)
        /// 터미널 자신의 CLI: 실행 파일과 인자, 명령을 차례로 하나씩.
        case commands([[String]])
    }

    var bundleIdentifier: String?
    var tab: Tab?
}

/// 입력 호스트가 에이전트의 전송 방식보다 우선한다(Desktop 은 vscode 도 보고한다).
enum SessionAppDestination: Equatable, Sendable {
    case codex, claude, terminal, ssh, vscode, antigravity, cursor, windsurf, zed, intelliJ, air

    var label: String {
        switch self {
        case .codex: return "Codex app"
        case .claude: return "Claude app"
        case .terminal: return "Terminal"
        case .ssh: return "SSH"
        case .vscode: return "VS Code"
        case .antigravity: return "Antigravity"
        case .cursor: return "Cursor"
        case .windsurf: return "Windsurf"
        case .zed: return "Zed"
        case .intelliJ: return "IntelliJ IDEA"
        case .air: return "JetBrains Air"
        }
    }

    var iconName: String {
        switch self {
        case .terminal: return "terminal"
        case .ssh: return "network"
        case .codex, .claude: return "macwindow"
        case .vscode, .zed, .intelliJ, .air: return "chevron.left.forwardslash.chevron.right"
        case .antigravity: return "atom"
        case .cursor: return "cursorarrow"
        case .windsurf: return "water.waves"
        }
    }

    var bundleIdentifiers: [String] {
        switch self {
        case .codex: return ["com.openai.codex"]
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .terminal, .ssh: return ["dev.warp.Warp-Stable", "com.superlogical.rex", "com.apple.Terminal"]
        case .vscode: return ["com.microsoft.VSCode", "com.visualstudio.code.oss"]
        case .antigravity: return ["com.google.antigravity-ide", "com.google.antigravity"]
        case .cursor: return ["com.todesktop.230313mzl4w4u92"]
        case .windsurf: return ["com.codeium.windsurf"]
        case .zed: return ["dev.zed.Zed"]
        // Air 는 IntelliJ IDEA 안에서 돈다(업스트림 53d4ab5).
        case .intelliJ, .air: return ["com.jetbrains.intellij", "com.jetbrains.intellij.ce", "com.jetbrains.intellij-EAP", "com.jetbrains.intellij.ce-EAP"]
        }
    }

    var isTerminal: Bool { self == .terminal || self == .ssh }

    var isEditor: Bool { [.vscode, .antigravity, .cursor, .windsurf, .zed, .intelliJ, .air].contains(self) }

    init?(bundleIdentifier: String) {
        let found = [Self.codex, .claude, .vscode, .antigravity, .cursor, .windsurf, .zed, .intelliJ, .terminal]
            .first { $0.bundleIdentifiers.contains(bundleIdentifier) }
        guard let found else { return nil }
        self = found
    }

    /// Claude 세션을 클릭하면 갈 곳: 데스크톱 앱의 세션은 그 앱, 그 밖엔 프로세스를 품은 에디터, 없으면 entrypoint 가
    /// 정한 곳(업스트림 aa4d901).
    static func claude(entrypoint: ClaudeEntrypoint, ideName: String, editor: SessionAppDestination?) -> Self? {
        entrypoint == .desktop ? .claude : editor ?? claude(entrypoint: entrypoint, ideName: ideName)
    }

    /// Codex CLI 가 도는 터미널에서 열 곳: 에디터 자체 터미널이면 그 에디터(터미널 탭으로는 찾을 수 없으니 위치는
    /// 버린다), 아니면 그 터미널.
    static func codexTerminal(_ terminal: TerminalLocation) -> (Self, TerminalLocation?) {
        guard let editor = terminal.bundleIdentifier.flatMap(Self.init(bundleIdentifier:)), editor.isEditor else {
            return (.terminal, terminal)
        }
        return (editor, nil)
    }

    /// 노치의 세션으로 이동 버튼: 터미널 또는 GUI 앱(데스크톱 앱이나 에디터). SSH 호스트의 세션은 갈 곳이 없다: 이 Mac 의
    /// 어느 터미널이 그 연결을 쥐고 있는지, 있다면, 알 수 없다. 그 버튼은 확인 이라고 쓰여 있고 알림만 지운다
    /// (`acknowledgesOnly`).
    var openTitle: String {
        if acknowledgesOnly { return L("확인", "OK") }
        return isTerminal ? L("터미널 열기", "Open terminal") : L("GUI 열기", "Open app")
    }

    var openIcon: String { isTerminal ? "terminal" : "macwindow" }

    var acknowledgesOnly: Bool { self == .ssh }

    static func editor(named name: String) -> Self? {
        let name = name.lowercased()
        if name.contains("antigravity") { return .antigravity }
        // Cursor 의 새 이름은 Grok Build 다. 번들 id 는 그대로다(업스트림 aa4d901).
        if name.contains("cursor") || name.contains("grok build") { return .cursor }
        if name.contains("windsurf") { return .windsurf }
        if name.contains("zed") { return .zed }
        if name.contains("vscode") || name.contains("visual studio code") || name == "code" { return .vscode }
        return nil
    }

    static func codex(originator: String, source: String) -> Self {
        let origin = originator.lowercased()
        if origin == "air-plugin:idea" { return .air }
        if origin.contains("codex desktop") || origin.contains("codex_chatgpt") { return .codex }
        if let editor = editor(named: origin) { return editor }
        if let editor = editor(named: source) { return editor }
        return .terminal
    }

    static func claude(entrypoint: ClaudeEntrypoint, ideName: String) -> Self? {
        switch entrypoint {
        case .desktop: return .claude
        case .terminal: return .terminal
        case .ssh: return .ssh
        case .vscode: return editor(named: ideName) ?? .vscode
        default:
            if let editor = editor(named: ideName) { return editor }
            return ideName.lowercased() == "terminal" ? .terminal : nil
        }
    }
}

/// 붙은 터미널이 없는 백그라운드 세션을 열 앱(설정 › 에이전트 › Claude Code). raw value 가 저장값이다.
enum BackgroundSessionApp: String, CaseIterable {
    case orca, herdr, herdrApp

    var label: String {
        switch self {
        case .orca: return "Orca"
        case .herdr: return L("Herdr (터미널)", "Herdr (terminal)")
        case .herdrApp: return L("Herdr 앱", "Herdr app")
        }
    }
}

/// 새 터미널에서 돌릴 명령. id 는 대화 파일과 훅(SSH 호스트의 것까지)에서 오므로, 모양을 검증한 id 로만 만들 수 있다.
/// 그래서 빈칸으로 이어 셸에 넘겨도 된다.
struct SessionCommand: Equatable {
    let words: [String]
    var line: String { words.joined(separator: " ") }

    private init(_ words: [String]) { self.words = words }

    static func attach(job: String) -> Self? { SessionTermination.isJobId(job) ? Self(["claude", "attach", job]) : nil }

    static func resume(_ agent: ActivityAgent, conversation: String) -> Self? {
        guard UUID(uuidString: conversation) != nil else { return nil }
        return switch agent {
        case .claude: Self(["claude", "--resume", conversation])
        case .codex: Self(["codex", "resume", conversation])
        }
    }
}

@MainActor
enum SessionAppLauncher {
    /// Claude 데스크톱 앱은 이 주소에서 자기 세션(`local_…`) 하나를 보여 준다. Dock 메뉴의 "Continue" 뒤에 있는 그 세션이다.
    /// 문서화되지 않았다: 4.23118.0 에서 읽어 2026-11-10 에 시도했다. 보관된 세션은 앱의 Code 페이지로 간다.
    static func claudeLink(session: String) -> URL? {
        session.hasPrefix("local_") ? URL(string: "claude://code/continue?session=\(session)") : nil
    }

    /// Codex 앱이 스레드에 대해 쓰는 자기 주소, 앱이 직접 쓰는 그대로.
    static func codexLink(thread: String) -> URL? {
        UUID(uuidString: thread) == nil ? nil : URL(string: "codex://threads/\(thread)")
    }

    /// `link` 는 세션에 대한 데스크톱 앱의 주소: 앱이 그 주소로 앞으로 나온다.
    /// 알려진 `terminal` 이 없으면 `destination` 의 앱이 앞으로 나온다.
    static func open(_ destination: SessionAppDestination, in terminal: TerminalLocation? = nil, at link: URL? = nil) {
        if let link, NSWorkspace.shared.open(link) { return }
        switch terminal?.tab {
        case .url(let url):
            if NSWorkspace.shared.open(url) { return }
        case .commands(let commands):
            run(commands)
        case nil:
            break
        }
        if let identifier = terminal?.bundleIdentifier, activate(identifier) { return }
        // 어느 터미널인지 모른다: 열려 있는 것 하나, 아니면 없음. 처음 설치된 것을 실행하면 빈 Warp 창만 앞에 나왔다
        // (2026-11-10).
        for identifier in destination.bundleIdentifiers where activate(identifier, launching: !destination.isTerminal) { return }
        debugLog("[SessionApp] No application to open for \(destination.label)")
    }

    /// 백그라운드 세션을 `app` 의 새 터미널에서 연다(`claude attach`). 그 앱이 없거나(Herdr 는 돌고 있지 않거나) 작업 id 를
    /// 받을 수 없으면 false.
    static func attach(job: String, folder: String, in app: BackgroundSessionApp) -> Bool {
        switch app {
        case .orca:
            guard let orca = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.stablyai.orca"),
                  let command = attachCommand(orca: orca.appendingPathComponent("Contents/Resources/bin/orca").path,
                                              job: job, folder: folder) else { return false }
            run([command])
        case .herdr:
            // ponytail: 기본 세션만. 이름 붙인 세션(`herdr --session x`)에서 열려면 그 소켓을 고르는 설정이 필요하다
            guard FileManager.default.fileExists(atPath: SessionAppResolver.herdrSocket),
                  let command = herdrAttachCommand(job: job, folder: folder) else { return false }
            Task.detached(priority: .userInitiated) {
                // 소켓만 남고 서버가 없으면 실패한다: 그때는 여느 터미널 세션처럼 터미널 앱만 앞으로.
                let client = succeeds(command) ? SessionAppResolver.herdrClientTerminal() : nil
                await MainActor.run {
                    if client == nil { debugLog("[SessionApp] Herdr did not open job \(job) or has no client on screen") }
                    open(.terminal, in: client)
                }
            }
        case .herdrApp:
            // `herdr-app do` 는 열린 창에만 닿는다.
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: SessionAppResolver.herdrAppBundle).isEmpty,
                  let command = herdrAppAttachCommand(job: job, folder: folder) else { return false }
            Task.detached(priority: .userInitiated) {
                let opened = succeeds(command)
                await MainActor.run {
                    if !opened { debugLog("[SessionApp] Herdr app did not open job \(job)") }
                    _ = activate(SessionAppResolver.herdrAppBundle)
                }
            }
        }
        return true
    }

    /// 끝난 대화를 새 터미널에서 이어 간다: 설정에서 고른 앱, 그 앱이 못 열면 기본 터미널. 대화는 자기 폴더에서만 이어진다.
    static func resume(_ command: SessionCommand, folder: String, in app: BackgroundSessionApp) async -> Bool {
        let orca = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.stablyai.orca")?
            .appendingPathComponent("Contents/Resources/bin/orca").path
        let herdrAppRuns = !NSRunningApplication.runningApplications(withBundleIdentifier: SessionAppResolver.herdrAppBundle).isEmpty
        let opened: Bool = await Task.detached(priority: .userInitiated) {
            switch app {
            case .orca: orca.map { succeeds(orcaCommand(command, orca: $0, folder: folder, orActive: false)) } ?? false
            case .herdr: FileManager.default.fileExists(atPath: SessionAppResolver.herdrSocket) && succeeds(herdrCommand(command, folder: folder))
            case .herdrApp: herdrAppRuns && herdrAppCommand(command, folder: folder).map(succeeds) == true
            }
        }.value
        guard opened else { return openInTerminal(command, folder: folder) }
        switch app {
        case .orca: _ = activate("com.stablyai.orca")
        case .herdr: open(.terminal, in: await Task.detached { SessionAppResolver.herdrClientTerminal() }.value)
        case .herdrApp: _ = activate(SessionAppResolver.herdrAppBundle)
        }
        return true
    }

    /// `.command` 파일을 여는 앱(기본은 터미널)에서 연다. 다른 앱을 조종하는 권한이 필요 없다.
    private static func openInTerminal(_ command: SessionCommand, folder: String) -> Bool {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("clangnotch-\(UUID().uuidString).command")
        guard FileManager.default.createFile(atPath: file.path, contents: Data(terminalScript(command, folder: folder).utf8),
                                             attributes: [.posixPermissions: 0o700]) else { return false }
        return NSWorkspace.shared.open(file)
    }

    /// 로그인 셸로 돈다: `claude` 의 위치는 사용자의 셸 설정에 있다. 파일은 시작하자마자 자기를 지운다.
    nonisolated static func terminalScript(_ command: SessionCommand, folder: String) -> String {
        let quoted = "'" + folder.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        return "#!/bin/zsh -li\nrm -f -- \"$0\"\ncd -- \(quoted) && exec \(command.line)\n"
    }

    /// 세션 폴더가 Orca 의 워크트리면 거기, 아니면(솔루션 루트, 하위 폴더) Orca 에서 지금 열린 워크트리에 띄운다.
    /// 폴더와 작업 id 는 셸에 인자로만 넘긴다.
    nonisolated static func attachCommand(orca: String, job: String, folder: String) -> [String]? {
        SessionCommand.attach(job: job).map { orcaCommand($0, orca: orca, folder: folder, orActive: true) }
    }

    nonisolated static func orcaCommand(_ command: SessionCommand, orca: String, folder: String, orActive: Bool) -> [String] {
        ["/bin/sh", "-c",
         #""$0" terminal create --worktree "path:$1" --command "$2" --focus"#
             + (orActive ? #" || "$0" terminal create --worktree active --command "$2" --focus"# : ""),
         orca, folder, command.line]
    }

    /// TUI herdr 의 지금 워크스페이스에 세션 폴더에서 새 탭을 띄우고 거기서 돌린다. 막 뜬 서버에는 워크스페이스가
    /// 없어 `tab create` 가 실패한다(`workspace_not_found`): 그때는 워크스페이스를 만든다. 둘 다 새 패널을
    /// `.result.root_pane.pane_id` 로 준다(0.9.5). 폴더와 명령은 셸에 인자로만 넘긴다.
    nonisolated static func herdrAttachCommand(job: String, folder: String,
                                               path: String = SessionAppResolver.herdrPath) -> [String]? {
        SessionCommand.attach(job: job).map { herdrCommand($0, folder: folder, path: path) }
    }

    nonisolated static func herdrCommand(_ command: SessionCommand, folder: String, path: String = SessionAppResolver.herdrPath) -> [String] {
        ["/usr/bin/env", "PATH=" + path, "/bin/sh", "-c",
         #"out=$(herdr tab create --cwd "$1" --focus || herdr workspace create --cwd "$1" --focus) && "#
             + #"pane=$(printf %s "$out" | /usr/bin/plutil -extract result.root_pane.pane_id raw -o - -) && "#
             + #"herdr pane run "$pane" "$2""#,
         "herdr", folder, command.line]
    }

    /// Herdr.app 의 지금 스페이스에 새 탭: 앱이 바로 보여 주고, macOS 에서는 로그인 프로필을 읽은 셸로 argv 를 띄운다.
    nonisolated static func herdrAppAttachCommand(job: String, folder: String,
                                                  path: String = SessionAppResolver.herdrPath) -> [String]? {
        SessionCommand.attach(job: job).flatMap { herdrAppCommand($0, folder: folder, path: path) }
    }

    nonisolated static func herdrAppCommand(_ command: SessionCommand, folder: String, path: String = SessionAppResolver.herdrPath) -> [String]? {
        guard let data = try? JSONSerialization.data(withJSONObject: ["argv": command.words, "folder": folder],
                                                     options: [.sortedKeys, .withoutEscapingSlashes]),
              let arguments = String(data: data, encoding: .utf8) else { return nil }
        return ["/usr/bin/env", "PATH=" + path, "herdr-app", "do", "tab.new", arguments]
    }

    private static func activate(_ identifier: String, launching: Bool = true) -> Bool {
        let workspace = NSWorkspace.shared
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
            bringWindowBack(app)
            app.activate(options: [])
            return true
        }
        guard launching, let url = workspace.urlForApplication(withBundleIdentifier: identifier) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        workspace.openApplication(at: url, configuration: configuration) { _, error in
            if let error { debugLog("[SessionApp] Could not open \(identifier): \(error.localizedDescription)") }
        }
        return true
    }

    /// `activate` 는 앱을 앞으로 가져오지만, Dock 에 넣거나 ⌘H 로 숨긴 창은 가져오지 못한다: 앱은 앞으로 왔는데 화면에는
    /// 아무것도 없었다. 창이 하나도 보이지 않을 때만 처리하므로, 보이는 창 옆에 사용자가 치워 둔 창은 그대로 있다.
    private static func bringWindowBack(_ app: NSRunningApplication) {
        if app.isHidden { app.unhide() }
        // ponytail: 손쉬운 사용 권한이 필요하다(키보드 잠금과 배너가 이미 요구한다). 없으면 최소화한 창이 Dock 에 남는다
        guard AXIsProcessTrusted() else {
            debugLog("[SessionApp] No Accessibility: a minimized \(app.localizedName ?? "app") window stays in the Dock")
            return
        }
        // 메인 스레드에서: 응답하지 않는 앱이 메인 스레드를 붙잡아도 기본 6초가 아니라 이 시간까지만이다.
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        func isMinimized(_ window: AXUIElement) -> Bool {
            AXUIElementSetMessagingTimeout(window, 0.5)
            var flag: CFTypeRef?
            return AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &flag) == .success
                && flag as? Bool == true
        }
        guard !windows.contains(where: { !isMinimized($0) }), let window = windows.first else { return }
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    /// 터미널의 명령들, 순서대로 메인 스레드 밖에서. 하나가 실패해도 나머지를 막지 않는다: 앱은 어느 쪽이든 앞으로
    /// 나왔고, 탭만 못 찾은 것이다.
    static func run(_ commands: [[String]]) {
        Task.detached(priority: .userInitiated) {
            for command in commands { _ = succeeds(command) }
        }
    }

    /// 명령 하나를 끝날 때까지 돌린다. 0 으로 끝났으면 true. 메인 스레드에서 부르지 않는다.
    nonisolated private static func succeeds(_ command: [String]) -> Bool {
        guard let executable = command.first else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(command.dropFirst())
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            debugLog("[SessionApp] Could not run \(executable): \(error.localizedDescription)")
            return false
        }
    }
}
