import AppKit

/// 설정 › 에이전트 › 원격 SSH 호스트에 입력한 원격 호스트, 그리고 이 앱이 `/usr/bin/ssh` 로 거기에 접속하는 방법
/// (`RemoteClaudeManager`, `RemoteCodexManager`).
///
/// 호스트는 `user@address`, `user@address:port`, 주소만, 또는 `~/.ssh/config` 의 별칭이다. 2026-11-12 까지는 터미널에서
/// 이미 질문 없이 접속되던 호스트만 됐다: ssh 가 배치 모드로 실행되어, 처음 보는 호스트나 비밀번호로 로그인하는 호스트는
/// 그냥 실패했다. 이제 ssh 는 이 실행 파일 자신인 `SSHAskpass` 를 통해 묻는다.
enum SSHHost {
    /// 설정 값: 쉼표로 구분하고, 추가한 순서대로.
    static func list(_ setting: String) -> [String] {
        var seen = Set<String>()
        return setting.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// 호스트는 ssh 에 인자로 전달되고, 셸 스크립트(Claude 의 훅)에 박히고, 나중에 삭제되는 폴더(Codex 의 미러)의
    /// 이름이 된다.
    static func isValid(_ host: String) -> Bool {
        !host.isEmpty && !host.hasPrefix("-") && host != "." && host != ".."
            && host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._@-:".contains($0)) }
            && host.filter { $0 == ":" }.count <= 1 && host.filter { $0 == "@" }.count <= 1
    }

    /// ssh 의 목적지 인자: 호스트가 `:port` 로 끝나면 `-p <port>`.
    static func destination(_ host: String) -> [String] {
        let parts = host.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, let port = UInt16(parts[1]) { return ["-p", String(port), String(parts[0])] }
        return [host]
    }

    /// 사용자의 대화형 ControlMaster 연결은 절대 공유하지(또는 끊지) 않는다. alive 프로브가 ~45초 안에 끊긴 연결을
    /// 알아챈다. 비밀번호는 한 번만 시도한다: 저장된 비밀번호가 틀리면 세 번 보내지 말고 연결을 실패시켜야 한다.
    static let options = [
        "-T", "-o", "ControlMaster=no", "-o", "ControlPath=none",
        "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "-o", "ConnectTimeout=10",
        "-o", "NumberOfPasswordPrompts=1",
    ]

    /// ssh 가 묻는 것(이 호스트를 신뢰할까? 비밀번호?)은 `SSHAskpass` 로 간다. `interactive` 가 없으면 키체인에서만
    /// 답하므로, 백그라운드 재연결이 창을 여는 일은 없다.
    static func environment(for host: String, interactive: Bool) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["SSH_ASKPASS"] = Bundle.main.executablePath
        environment["SSH_ASKPASS_REQUIRE"] = "force"
        environment[SSHAskpass.hostVariable] = host
        environment[SSHAskpass.interactiveVariable] = interactive ? "1" : nil
        // 아래 실패 문구는 영어로 매칭한다.
        environment["LC_ALL"] = "C"
        return environment
    }

    struct Failure {
        let message: String
        /// 스스로 재시도해도 소용없다: 사용자가 무언가에 답하거나 호스트를 고쳐야 한다.
        let needsUser: Bool
    }

    /// ssh 자신의 불평(종료 상태 255)을 사용자의 말로.
    static func failure(_ stderr: String, host: String) -> Failure {
        let text = stderr.lowercased()
        if text.contains("host key verification failed") {
            if text.contains("identification has changed") {
                return Failure(message: L("호스트 키가 전과 다릅니다 — ~/.ssh/known_hosts에서 이 호스트 줄을 확인하세요",
                                          "The host's key has changed — check its line in ~/.ssh/known_hosts"), needsUser: true)
            }
            return Failure(message: L("처음 연결하는 호스트 — 다시 연결을 눌러 확인", "New host — press Reconnect to confirm it"), needsUser: true)
        }
        if text.contains("permission denied") || text.contains("too many authentication failures") {
            // 더 이상 통하지 않는 저장된 비밀번호는 묻지도 않고 매번 실패한다.
            SSHAskpass.forgetPassword(for: host)
            return Failure(message: L("로그인 실패 — 다시 연결을 눌러 비밀번호 입력", "Login failed — press Reconnect to enter the password"), needsUser: true)
        }
        if text.contains("could not resolve hostname") {
            return Failure(message: L("호스트 이름을 찾을 수 없습니다", "Can't find a host by that name"), needsUser: true)
        }
        if text.contains("connection refused") {
            return Failure(message: L("연결 거부됨 — 그 컴퓨터에서 SSH 서버가 켜져 있는지 확인", "Connection refused — is the SSH server on there?"), needsUser: false)
        }
        if text.contains("timed out") || text.contains("no route to host") || text.contains("network is unreachable") {
            return Failure(message: L("응답 없음 — 꺼져 있거나 네트워크가 닿지 않음", "No answer — it is off or out of reach"), needsUser: false)
        }
        let last = stderr.split(whereSeparator: \.isNewline).last.map { String($0).trimmingCharacters(in: .whitespaces) }
        return Failure(message: last ?? L("연결 끊김", "Disconnected"), needsUser: false)
    }

    /// `~/.ssh/config` 의 `Host` 이름(패턴 제외), 추가 메뉴용.
    static var configAliases: [String] {
        guard let config = try? String(contentsOfFile: NSHomeDirectory() + "/.ssh/config", encoding: .utf8) else { return [] }
        var seen = Set<String>()
        return config.split(whereSeparator: \.isNewline).flatMap { line -> [String] in
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
            guard words.first?.lowercased() == "host" else { return [] }
            return words.dropFirst().filter { !$0.contains("*") && !$0.contains("?") && !$0.hasPrefix("!") && isValid($0) }
        }.filter { seen.insert($0).inserted }
    }
}

/// ssh 의 askpass 프로그램: ssh 는 `$SSH_ASKPASS "<question>"` 을 실행하고 답을 stdout 에서 읽는다.
/// `SSHHost.environment` 가 이 실행 파일을 가리키게 하며, 이 파일은 앱의 나머지가 시작되기 전에 답하고 종료한다
/// (`runIfRequested`).
///
/// - 처음 보는 호스트의 "Are you sure you want to continue connecting (yes/no/[fingerprint])?": ssh 자신의 문구(키의
///   지문이 들어 있다)를 담은 창과 신뢰하고 연결 / 취소.
/// - 비밀번호나 키 암호: 키체인에 있는 것, 없으면 보안 입력란과 "키체인에 저장" 이 있는 창. 거부된 저장값은
///   `SSHHost.failure` 가 지운다.
/// - 그 밖의 것(일회용 코드): 항상 묻고 저장하지 않는다.
/// 창은 연결을 수동으로 시작했을 때만 연다(`interactiveVariable`).
///
/// 이 앱이 시작한 ssh 에만 답한다(`startedByThisApp`). 변수만으로 충분하던 시절에는 아무 프로그램이든 그 변수와
/// "password" 가 들어간 질문으로 이 실행 파일을 실행해서, 키체인 자체의 확인 절차 없이 저장된 비밀번호를 stdout 으로
/// 받을 수 있었다(2026-11-12 발견, 이를 담은 릴리스가 나오기 전).
enum SSHAskpass {
    static let hostVariable = "CLANGNOTCH_SSH_HOST"
    static let interactiveVariable = "CLANGNOTCH_SSH_INTERACTIVE"

    private static func passwordKey(_ host: String) -> String { "ssh-password:" + host }

    static func forgetPassword(for host: String) {
        KeychainHelper.delete(key: passwordKey(host))
    }

    @MainActor static func runIfRequested() -> Bool {
        let environment = ProcessInfo.processInfo.environment
        guard let host = environment[hostVariable], CommandLine.arguments.count == 2 else { return false }
        // 이 앱 자신의 ssh 가 묻는 게 아니다: 답도 창도 없고, 아무것도 읽지 않는다.
        guard startedByThisApp else { exit(1) }
        let question = CommandLine.arguments[1]
        let interactive = environment[interactiveVariable] == "1"
        let lowered = question.lowercased()

        if lowered.contains("(yes/no") {
            guard interactive, confirm(question, host: host) else { exit(1) }
            answer("yes")
        }
        let isPassword = lowered.contains("password") || lowered.contains("passphrase")
        if isPassword, let saved = KeychainHelper.load(key: passwordKey(host)) { answer(saved) }
        guard interactive, let (secret, save) = ask(question, host: host, canSave: isPassword) else { exit(1) }
        if save { KeychainHelper.save(key: passwordKey(host), value: secret) }
        answer(secret)
    }

    /// 호출자는 `/usr/bin/ssh` 이고, 그 ssh 는 이 실행 파일이 직접 시작했거나, Windows 호스트의 연결을 지켜보는 `/bin/sh`
    /// (`RemoteSessionFollower.sshWatch`)를 거쳐 시작했다. 다른 누군가가 시작한 ssh 는 부모가 다르고, 부모가 이미 종료된
    /// ssh 는 launchd 소속이다.
    private static var startedByThisApp: Bool {
        guard let own = Bundle.main.executableURL?.resolvingSymlinksInPath().path else { return false }
        let ssh = getppid()
        guard path(of: ssh) == "/usr/bin/ssh", var ancestor = parent(of: ssh) else { return false }
        // `/bin/sh` 는 `/private/var/select/sh` 가 가리키는 셸로 실행된다(여기서는 bash).
        if let shell = path(of: ancestor), ["/bin/sh", "/bin/bash", "/bin/dash", "/bin/zsh"].contains(shell) {
            guard let above = parent(of: ancestor) else { return false }
            ancestor = above
        }
        return path(of: ancestor).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == own
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 1 ? parent : nil
    }

    private static func answer(_ text: String) -> Never {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
        exit(0)
    }

    @MainActor private static func confirm(_ question: String, host: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("처음 연결하는 호스트입니다: \(host)", "New host: \(host)")
        // ssh 자신의 문구에는 키의 지문이 들어 있다. 가려낼 수 있을 때는 쉬운 말로 풀어 보여 준다.
        let lines = question.split(whereSeparator: \.isNewline).map(String.init)
        let fingerprint = lines.first { $0.contains("key fingerprint is") }
            .flatMap { $0.split(separator: " ").last { $0.hasPrefix("SHA256:") || $0.hasPrefix("MD5:") } }
        let known = lines.contains { $0.contains("known by the following other names") }
        if let fingerprint {
            alert.informativeText = [
                L("이 Mac이 아직 본 적 없는 컴퓨터입니다. 맞는 컴퓨터인지는 아래 지문으로 확인할 수 있습니다.",
                  "This Mac hasn't seen that computer before. The fingerprint below is how to tell it is the right one."),
                L("지문: \(fingerprint)", "Fingerprint: \(fingerprint)"),
                known ? L("같은 지문의 컴퓨터를 다른 이름으로 이미 신뢰하고 있습니다.", "A computer with this fingerprint is already trusted under another name.") : nil,
                L("신뢰하면 이 Mac의 ~/.ssh/known_hosts에 기억되어 다시 묻지 않습니다.",
                  "Trusting it is remembered in this Mac's ~/.ssh/known_hosts and not asked again."),
            ].compactMap { $0 }.joined(separator: "\n\n")
        } else {
            alert.informativeText = lines.filter { !$0.lowercased().contains("(yes/no") }.joined(separator: "\n")
        }
        let trust = alert.addButton(withTitle: L("신뢰하고 연결", "Trust and Connect"))
        let cancel = alert.addButton(withTitle: L("취소", "Cancel"))
        // 창이 사용자가 입력하던 곳에서 키보드를 가져간다: Return 으로 실수로 호스트를 신뢰하면 안 된다(테스트 중 실제로
        // 그랬다, 2026-11-12). 신뢰하려면 클릭해야 한다.
        trust.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        return show(alert) == .alertFirstButtonReturn
    }

    @MainActor private static func ask(_ question: String, host: String, canSave: Bool) -> (String, Bool)? {
        let alert = NSAlert()
        alert.messageText = L("SSH 로그인: \(host)", "SSH login: \(host)")
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = asked.lowercased()
        // ssh 의 "user@host's password:" 와 "Enter passphrase for key '…':" 를 쉬운 말로.
        if lowered.hasSuffix("'s password:") {
            alert.informativeText = L("이 컴퓨터는 키로 로그인되지 않습니다. \(asked.dropLast(12))의 비밀번호를 입력하세요.",
                                      "Key login didn't work there. Enter the password of \(asked.dropLast(12)).")
        } else if lowered.hasPrefix("enter passphrase for key") {
            alert.informativeText = L("SSH 키의 암호를 입력하세요.", "Enter the passphrase of the SSH key.") + "\n" + asked
        } else {
            alert.informativeText = asked
        }
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        if canSave {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L("키체인에 저장", "Save in Keychain")
            alert.suppressionButton?.state = .on
        }
        alert.addButton(withTitle: L("연결", "Connect"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        alert.window.initialFirstResponder = field
        guard show(alert) == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return nil }
        return (field.stringValue, canSave && alert.suppressionButton?.state == .on)
    }

    @MainActor private static func show(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .floating
        return alert.runModal()
    }
}
