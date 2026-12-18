import Foundation

/// 발견할 때와 클릭할 때 해석한다. 폴링하거나, 재개된 세션의 옛 메타데이터를 믿지 않는다.
enum SessionAppResolver {
    static func codexOwner(of file: URL) -> SessionAppDestination? {
        let owners = output("/usr/sbin/lsof", ["-a", "-c", "codex", "-t", "--", file.path])
            .split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        var terminalOwner = false
        for owner in owners {
            var ownerExecutable = ""
            var pid = owner
            for _ in 0..<12 {
                guard pid > 1 else { break }
                let info = output("/bin/ps", ["-p", String(pid), "-o", "ppid=,comm="])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let fields = info.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                guard fields.count == 2, let parent = Int32(fields[0]) else { break }
                let executable = String(fields[1])
                if pid == owner { ownerExecutable = executable }
                if let destination = application(containing: executable) {
                    return codexApp(destination, ownerExecutable: ownerExecutable)
                }
                if pid == owner { terminalOwner = true }
                guard parent != pid else { break }
                pid = parent
            }
        }
        return terminalOwner ? .terminal : nil
    }

    /// Air 는 IntelliJ IDEA 캐시에서 자기 Codex 를 띄운다. IDE 터미널의 Codex CLI 는 이걸 묻기 전에 터미널 세션으로
    /// 찾힌다(업스트림 53d4ab5).
    static func isAirAgent(_ executable: String) -> Bool {
        executable.contains("/acp-agents/codex-acp/")
    }

    /// Codex 를 띄운 앱: IntelliJ 안에서 돈 Air 의 Codex 면 Air.
    static func codexApp(_ destination: SessionAppDestination, ownerExecutable: String) -> SessionAppDestination {
        destination == .intelliJ && isAirAgent(ownerExecutable) ? .air : destination
    }

    /// codex 프로세스가 파일을 열고 있는지. 살아 있는 세션은 롤아웃 파일을 열어 둔다(Codex 앱은 로드된 모든 스레드에 대해),
    /// 그래서 false 면 쓰는 쪽이 종료된 것이다.
    static func isOpenByCodex(_ file: URL) -> Bool {
        !output("/usr/sbin/lsof", ["-a", "-c", "codex", "-t", "--", file.path])
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Claude 데스크톱 앱

    /// 대화를 담은 세션에 대한 Claude 데스크톱 앱의 id(`local_…`). 앱의 세션 저장소에서 가져온다: 세션마다 JSON 하나,
    /// 파일 이름이 그 id 이고 대화는 `cliSessionId` 에 있다. 보관된 세션은 앱의 링크가 닿지 못하므로 nil.
    /// 클릭할 때만 쓴다: 모든 레코드(수백 개)를 훑는다.
    static func claudeDesktopSession(conversationId: String) -> String? {
        let store = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        guard UUID(uuidString: conversationId) != nil,
              let files = FileManager.default.enumerator(at: store, includingPropertiesForKeys: nil) else { return nil }
        let needle = Data(conversationId.utf8)
        for case let file as URL in files where file.pathExtension == "json" && file.lastPathComponent.hasPrefix("local_") {
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.range(of: needle) != nil,
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  record["cliSessionId"] as? String == conversationId,
                  record["isArchived"] as? Bool != true else { continue }
            return file.deletingPathExtension().lastPathComponent
        }
        return nil
    }

    // MARK: - 터미널

    /// 터미널이 자신이 띄운 프로세스에 남기는 것.
    private struct Traces {
        let environment: [String]
        /// 디바이스 경로로 나타낸 제어 터미널("/dev/ttys012").
        let tty: String?

        subscript(name: String) -> String? {
            let prefix = name + "="
            return environment.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
                .flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// 프로세스가 돌고 있는 터미널과, 그 터미널에 지시할 수 있으면 프로세스의 탭이나 패널로 가는 방법: 터미널이
    /// 프로세스에 남긴 것에서 읽는다. 터미널을 가리키는 것이 없으면 nil. 부모 체인으로는 알 수 없다: Rex 의 셸은 백그라운드
    /// 서버에 매달려 있고, CLI 자신의 경로는 ChatGPT.app 안이다.
    static func terminal(pid: pid_t) -> TerminalLocation? {
        guard let environment = processArguments(pid: pid)?.environment else { return nil }
        return terminal(environment: environment, tty: tty(pid: pid))
    }

    /// 프로세스의 환경과 tty 를 읽은 뒤의 `terminal(pid:)`.
    static func terminal(environment: [String], tty: String?) -> TerminalLocation? {
        let traces = Traces(environment: environment, tty: tty)
        return tmuxLocation(traces) ?? herdrLocation(traces) ?? location(traces)
    }

    /// Herdr 데스크톱 앱(Herdr.app)의 번들.
    static let herdrAppBundle = "dev.herdr.app"
    /// TUI herdr 의 기본 세션 소켓. 서버가 돌면 있다(꺼지면서 남을 수도 있다).
    static let herdrSocket = FileManager.default.homeDirectoryForCurrentUser.path + "/.config/herdr/herdr.sock"
    /// `herdr`·`herdr-app` 을 찾을 PATH. GUI 앱의 PATH 에는 install.sh(`~/.local/bin`)와 Homebrew 의 위치가 없다.
    static let herdrPath = FileManager.default.homeDirectoryForCurrentUser.path
        + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

    /// Herdr 안의 프로세스. TUI herdr 패널은 탭·패널 id, 서버 소켓, 자기 실행 파일을 남긴다(0.9.5 에서 확인, 2026-12-17).
    /// `__CFBundleIdentifier` 는 서버를 띄운 터미널의 것이라, 지금 클라이언트가 도는 터미널을 쓴다(tmux 와 같다).
    /// `tab focus` 는 워크스페이스도 바꾸고, `agent focus` 는 탭 안의 그 패널로 간다(claude 를 에이전트로 알아봤을 때).
    /// Herdr.app 의 터미널은 herdr-core 가 돌리고 `HC_TERMINAL_ID` 만 남긴다: 앱이 그 터미널을 보여 주는 패널로 간다.
    /// 앱 쪽은 `herdr-app commands`(0.1.21)만 보고 작성했고 실행해 보지 못했다(2026-12-17).
    private static func herdrLocation(_ traces: Traces) -> TerminalLocation? {
        if traces["TERM_PROGRAM"] == "herdr", let pane = traces["HERDR_PANE_ID"] {
            var herdr = ["/usr/bin/env"] + (traces["HERDR_SOCKET_PATH"].map { ["HERDR_SOCKET_PATH=" + $0] } ?? [])
            herdr += traces["HERDR_BIN_PATH"].map { [$0] } ?? ["PATH=" + herdrPath, "herdr"]
            let show = (traces["HERDR_TAB_ID"].map { [herdr + ["tab", "focus", $0]] } ?? []) + [herdr + ["agent", "focus", pane]]
            var location = herdrClientTerminal() ?? TerminalLocation(bundleIdentifier: traces["__CFBundleIdentifier"])
            location.tab = showing(show, before: location.tab)
            return location
        }
        if let terminal = traces["HC_TERMINAL_ID"] {
            return TerminalLocation(bundleIdentifier: herdrAppBundle, tab: .commands([
                ["/usr/bin/env", "PATH=" + herdrPath, "herdr-app", "do", "pane.focus", "--terminal", terminal]
            ]))
        }
        return nil
    }

    /// TUI herdr 를 화면에 띄운 터미널. 데몬 서버는 tty 가 없다. 클라이언트의 환경은 `location(_:)` 으로만 읽어 다시
    /// Herdr 나 tmux 로 돌아오지 않는다.
    /// ponytail: 클라이언트가 여럿이면 가장 늦게 시작한 것, 세션도 가리지 않는다. 틀리면 서버별 클라이언트 목록 API 로
    static func herdrClientTerminal() -> TerminalLocation? {
        let clients = output("/usr/bin/pgrep", ["-x", "herdr"]).split(whereSeparator: \.isNewline)
            .compactMap { pid_t($0) }.filter { tty(pid: $0) != nil }
        guard let client = clients.max(by: { (startDate(pid: $0) ?? .distantPast) < (startDate(pid: $1) ?? .distantPast) }),
              let environment = processArguments(pid: client)?.environment else { return nil }
        return location(Traces(environment: environment, tty: tty(pid: client)))
    }

    /// 멀티플렉서(tmux, herdr)가 자기 탭·패널을 먼저 보이고, 그다음 그것을 띄운 터미널이 자기 탭을 보인다.
    private static func showing(_ show: [[String]], before tab: TerminalLocation.Tab?) -> TerminalLocation.Tab {
        switch tab {
        case .commands(let commands): return .commands(show + commands)
        case .url(let url): return .commands(show + [["/usr/bin/open", url.absoluteString]])
        case nil: return .commands(show)
        }
    }

    /// 셸에 설정하는 값으로 구분한, 탭이나 패널 하나를 보여 줄 수 있는 모든 터미널. 그 밖의 터미널은 앱으로만 앞으로
    /// 나온다. 터미널이 탭을 직접 지목할 수 있어야 한다(id 나 tty): Ghostty 와 Alacritty 는 그러지 못해서 앱 단위에 머문다.
    /// 이 Mac 에서 실행해 본 것: Rex, Warp (2026-09-30), tmux, Orca (2026-11-16). 문서만 보고 작성했고 설치돼 있지 않아
    /// 실행해 보지 못한 것: iTerm2, kitty, WezTerm. Terminal 의 스크립트는 딕셔너리에 맞춰 컴파일은 했지만 이것도 실행하지
    /// 않았다(2026-11-10).
    private static func location(_ traces: Traces) -> TerminalLocation? {
        // macOS 는 LaunchServices 가 연 모든 것에 이 값을 설정하므로, 어떤 터미널 앱이든 갖고 있다.
        var location = TerminalLocation(bundleIdentifier: traces["__CFBundleIdentifier"])
        switch traces["TERM_PROGRAM"] {
        case "rex":
            // Rex 의 셸은 백그라운드 서버에 매달려 있어서 자체 번들 식별자가 없다. 다른 터미널에서 시작한 셸은 그 터미널의
            // 식별자를 갖는다.
            location.bundleIdentifier = "com.superlogical.rex"
            if let directory = traces["REX_BIN_DIR"], let session = traces["REX_SESSION"], let block = traces["REX_BLOCK"] {
                let rex = [directory + "/rex"] + (traces["REX_SERVER"].map { ["-S", $0] } ?? []) + ["--autostart=false"]
                // 앱이 자기 다른 세션을 보여 주고 있을 수 있다: 그 세션을 먼저, 그다음 패널(창도 함께 전환된다).
                location.tab = .commands([
                    rex + ["do", "session.select", "session_id=" + session],
                    rex + ["focus", "-s", session, block]
                ])
            }
        case "Orca":
            // 각 Orca 터미널은 자기 핸들을 갖고, Orca 의 CLI 가 그 탭을 앞으로 가져온다(Claude Board 도 같다). Orca 의 채팅에는
            // 핸들이 없다: 앱이 앞으로 나온다.
            location.bundleIdentifier = "com.stablyai.orca"
            if let directory = traces["ORCA_CLI_BIN_DIR"], let handle = traces["ORCA_TERMINAL_HANDLE"] {
                location.tab = .commands([[directory + "/orca", "terminal", "switch", "--terminal", handle]])
            }
        case "Apple_Terminal":
            // 스크립트 가능할 뿐이고, 탭은 tty 로 안다. macOS 가 ClangNotch 에 Terminal 제어를 허용할지 한 번 묻는다.
            if let tty = traces.tty {
                location.tab = .commands([["/usr/bin/osascript", "-e", """
                    tell application "Terminal"
                        repeat with w in windows
                            repeat with t in tabs of w
                                if tty of t is "\(tty)" then
                                    set selected tab of w to t
                                    set index of w to 1
                                    return
                                end if
                            end repeat
                        end repeat
                    end tell
                    """]])
            }
        case "iTerm.app":
            // `iterm2:reveal?sessionid=` 는 변수 전체를 받아 그 세션을 앞으로 가져온다.
            var link = URLComponents()
            link.scheme = "iterm2"
            link.path = "reveal"
            link.queryItems = traces["ITERM_SESSION_ID"].map { [URLQueryItem(name: "sessionid", value: $0)] }
            if link.queryItems != nil, let url = link.url { location.tab = .url(url) }
        case "WezTerm":
            if let directory = traces["WEZTERM_EXECUTABLE_DIR"], let pane = traces["WEZTERM_PANE"] {
                // 여러 인스턴스가 실행 중이면 소켓이 알맞은 인스턴스를 고른다.
                let instance = traces["WEZTERM_UNIX_SOCKET"].map { ["/usr/bin/env", "WEZTERM_UNIX_SOCKET=" + $0] } ?? []
                location.tab = .commands([instance + [directory + "/wezterm", "cli", "activate-pane", "--pane-id", pane]])
            }
        default:
            // kitty 는 TERM_PROGRAM 을 설정하지 않는다. 원격 제어와 kitty.conf 의 `listen_on` 이 설정된 경우에만 수신한다.
            // 없으면 앱으로 앞으로 나온다.
            if let window = traces["KITTY_WINDOW_ID"], let socket = traces["KITTY_LISTEN_ON"],
               let kitty = traces["KITTY_PID"].flatMap({ pid_t($0) }).flatMap({ executablePath(pid: $0) }) {
                location.tab = .commands([[kitty, "@", "--to", socket, "focus-window", "--match", "id:" + window]])
            } else if let url = traces["WARP_FOCUS_URL"].flatMap(URL.init(string:)), url.scheme == "warp" {
                // Warp 는 모든 탭의 셸에 `WARP_FOCUS_URL=warp://session/<uuid>` 를 설정한다.
                location.tab = .url(url)
            }
        }
        return location.bundleIdentifier == nil && location.tab == nil ? nil : location
    }

    /// tmux 안의 프로세스. tty 는 패널의 것이고 터미널 변수는 tmux 서버를 시작한 터미널의 것이므로, 터미널은 패널의
    /// 세션에 붙은 클라이언트에서 가져오고, tmux 는 터미널이 그 클라이언트의 탭을 보여 주기 전에 패널을 보여 준다.
    /// 붙은 클라이언트가 없으면 패널은 어느 화면에도 없다: 빈 위치.
    private static func tmuxLocation(_ traces: Traces) -> TerminalLocation? {
        // TMUX 는 "<socket>,<server pid>,<session>" 형식이다.
        guard let pane = traces["TMUX_PANE"], let fields = traces["TMUX"]?.split(separator: ","), fields.count >= 2,
              let tmux = pid_t(fields[1]).flatMap({ executablePath(pid: $0) }) else { return nil }
        let server = [tmux, "-S", String(fields[0])]
        func ask(_ arguments: [String]) -> String {
            output(tmux, Array(server.dropFirst()) + arguments).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let session = ask(["display-message", "-p", "-t", pane, "#{session_id}"])
        guard !session.isEmpty,
              let client = ask(["list-clients", "-t", session, "-F", "#{client_pid}"])
                .split(whereSeparator: \.isNewline).first.flatMap({ pid_t($0) }),
              var location = terminal(pid: client) else { return TerminalLocation() }
        location.tab = showing([server + ["select-window", "-t", pane], server + ["select-pane", "-t", pane]], before: location.tab)
        return location
    }

    /// 백그라운드 작업에 `claude attach <작업 id>` 로 붙어 있는 터미널 프로세스. attach 는 세션 레지스트리에 아무것도 남기지
    /// 않아(Claude Code 2.1.352, 2026-12-18) argv 로 찾는다.
    static func attachedProcess(job: String) -> pid_t? {
        processIDs().first { isInTerminal($0) && isAttach(processArguments(pid: $0)?.arguments ?? [], job: job) }
    }

    /// 실행 파일 이름은 설치 방식마다 다르고(`claude`, `claude.exe`, 버전 번호) Orca 는 뒤에 `--plugin-dir …` 를 붙이므로,
    /// `attach` 바로 다음이 작업 id 인지만 본다.
    static func isAttach(_ arguments: [String], job: String) -> Bool {
        zip(arguments.dropFirst(), arguments.dropFirst(2)).contains { $0 == "attach" && $1 == job }
    }

    /// Codex 세션의 터미널. 터미널이 열지 않았으면 nil. 롤아웃의 쓰기 주체가 터미널에서 실행되면 정확하다. 요즘 Codex CLI 는
    /// 모든 롤아웃을 쓰는 공유 `codex app-server` 에 붙으므로, 세션을 인자로 지목한 클라이언트(`resume <id>`), 없으면
    /// 세션의 서버 연결을 연 클라이언트(`codexConnectionDate`), 그것도 없으면 세션 폴더에 있는 유일한 클라이언트를 쓴다.
    /// 여럿이 남으면 앱만 알 수 있으므로, 클릭이 엉뚱한 탭으로 가지 않는다.
    static func codexTerminal(file: URL, sessionId: String, cwd: String) -> TerminalLocation? {
        let writers = output("/usr/sbin/lsof", ["-a", "-c", "codex", "-t", "--", file.path])
            .split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        if let writer = writers.first(where: isInTerminal) { return terminal(pid: writer) ?? TerminalLocation() }

        let clients = processIDs(named: "codex").filter(isInTerminal)
        if let named = clients.first(where: { processArguments(pid: $0)?.arguments.contains(sessionId) == true }) {
            return terminal(pid: named) ?? TerminalLocation()
        }

        // TUI 는 스레드와 함께 이 빈 파일을 만든다. Desktop 과 폰 스레드에는 없다.
        let marker = codexDirectory.appendingPathComponent("tui-thread-reference-capabilities/\(sessionId)")
        guard FileManager.default.fileExists(atPath: marker.path) else { return nil }

        let folder = URL(fileURLWithPath: cwd).standardizedFileURL.path
        let inFolder = clients.filter {
            processDirectory(pid: $0).map { URL(fileURLWithPath: $0).standardizedFileURL.path } == folder
        }
        if let connected = codexConnectionDate(sessionId: sessionId) {
            if let client = lastStarted(inFolder, before: connected) { return terminal(pid: client) ?? TerminalLocation() }
        } else if inFolder.count == 1 {
            return terminal(pid: inFolder[0]) ?? TerminalLocation()
        }
        let apps = Set(inFolder.map { terminal(pid: $0)?.bundleIdentifier })
        return TerminalLocation(bundleIdentifier: apps.count == 1 ? apps.first ?? nil : nil)
    }

    /// 세션을 쥔 클라이언트가 공유 서버에 연결된 때. 스레드와 클라이언트 pid 를 잇는 것은 없지만, 서버 로그에 각 스레드
    /// 요청이 들어온 연결이 적혀 있고 클라이언트는 시작 직후 연결한다(2026-10-31 측정). 스레드 자체의 시각은 쓸 수 없다:
    /// TUI 가 여는 대화상자 뒤에 오기 때문이다. 로그가 그 연결을 밀어냈거나 Codex 업데이트로 이 줄들이 바뀌면 nil.
    private static func codexConnectionDate(sessionId: String) -> Date? {
        guard UUID(uuidString: sessionId) != nil,
              let names = try? FileManager.default.contentsOfDirectory(atPath: codexDirectory.path),
              let name = names.filter({ $0.hasPrefix("logs_") && $0.hasSuffix(".sqlite") }).max() else { return nil }
        func query(_ sql: String) -> String {
            output("/usr/bin/sqlite3", ["-readonly", codexDirectory.appendingPathComponent(name).path, sql])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let row = query("""
            select process_uuid || ' ' || feedback_log_body from logs
            where thread_id = '\(sessionId)' and feedback_log_body like '%app_server.connection_id=%'
            order by ts desc, ts_nanos desc limit 1
            """)
        guard let server = row.split(separator: " ").first,
              let label = row.range(of: #"app_server\.connection_id=\d+"#, options: .regularExpression),
              let connection = row[label].split(separator: "=").last else { return nil }
        let seconds = query("""
            select ts + ts_nanos / 1000000000.0 from logs
            where process_uuid = '\(server.replacingOccurrences(of: "'", with: "''"))'
              and feedback_log_body like 'app-server request: initialize connection_id=ConnectionId(\(connection))%'
            order by ts, ts_nanos limit 1
            """)
        return TimeInterval(seconds).map(Date.init(timeIntervalSince1970:))
    }

    /// `date` 직전에 시작한 마지막 클라이언트(몇 초 이내). 둘이 너무 가깝게 시작해서 어느 쪽인지 알 수 없으면 nil.
    private static func lastStarted(_ clients: [pid_t], before date: Date) -> pid_t? {
        let started = clients.compactMap { pid in startDate(pid: pid).map { (pid: pid, date: $0) } }
            .filter { (0...10).contains(date.timeIntervalSince($0.date)) }
            .sorted { $0.date > $1.date }
        guard let last = started.first else { return nil }
        if started.count > 1, last.date.timeIntervalSince(started[1].date) < 1 { return nil }
        return last.pid
    }

    private static var codexDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    /// 이 사용자 소유 프로세스의 argv 와 환경(KERN_PROCARGS2).
    private static func processArguments(pid: pid_t) -> (arguments: [String], environment: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })

        // 레이아웃: argc, 실행 파일 경로, NUL 패딩, 그다음 NUL 로 끝나는 문자열인 argv 와 envp. 빈 문자열이 envp 의 끝.
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var strings: [String] = []
        while index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            if index == start { break }
            strings.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        let count = min(argc, strings.count)
        return (Array(strings[..<count]), Array(strings[count...]))
    }

    /// 프로세스에 제어 터미널이 있는지. 서버나 앱의 헬퍼는 없다.
    private static func isInTerminal(_ pid: pid_t) -> Bool {
        processInfo(pid: pid).map { $0.e_tdev != UInt32.max } == true
    }

    /// 프로세스의 제어 터미널의 디바이스 경로. 없으면 nil.
    private static func tty(pid: pid_t) -> String? {
        guard let device = processInfo(pid: pid)?.e_tdev, device != UInt32.max,
              let name = devname(dev_t(bitPattern: device), S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    private static func executablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    private static func startDate(pid: pid_t) -> Date? {
        processInfo(pid: pid).map {
            Date(timeIntervalSince1970: TimeInterval($0.pbi_start_tvsec) + TimeInterval($0.pbi_start_tvusec) / 1_000_000)
        }
    }

    private static func processInfo(pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static func processDirectory(pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    private static func processIDs() -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 4096)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        return count > 0 ? Array(pids.prefix(min(count, pids.count))) : []
    }

    private static func processIDs(named name: String) -> [pid_t] {
        processIDs().filter { pid in
            var buffer = [CChar](repeating: 0, count: 64)
            return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 && String(cString: buffer) == name
        }
    }

    /// `pid` 를 품은 에디터: 에이전트 확장이거나 에디터 자체 터미널의 CLI. 둘 다 어느 에디터든 "vscode" 나 "cli" 로만
    /// 보고한다(업스트림 aa4d901).
    static func editor(hosting pid: pid_t) -> SessionAppDestination? {
        var ancestors: [SessionAppDestination?] = []
        var current = pid
        for _ in 0..<24 {
            guard current > 1, let path = executablePath(pid: current) else { break }
            ancestors.append(application(containing: path))
            guard let parent = processInfo(pid: current).map({ pid_t($0.pbi_ppid) }), parent != current else { break }
            current = parent
        }
        return editor(among: ancestors)
    }

    /// 사슬에서 가장 가까운 앱이 정한다: 에디터면 그것, 터미널이나 Claude·Codex 자체 앱이면 없음.
    static func editor(among ancestors: [SessionAppDestination?]) -> SessionAppDestination? {
        guard let nearest = ancestors.lazy.compactMap({ $0 }).first, nearest.isEditor else { return nil }
        return nearest
    }

    static func application(containing executable: String) -> SessionAppDestination? {
        guard let range = executable.range(of: ".app/") else { return nil }
        let appPath = String(executable[..<range.lowerBound]) + ".app"
        return Bundle(path: appPath)?.bundleIdentifier.flatMap(SessionAppDestination.init(bundleIdentifier:))
    }

    private static func output(_ executable: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
