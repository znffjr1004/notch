//
//  RemoteClaudeManager.swift
//  ClangNotch
//
//  SSH 호스트에서 도는 Claude Code 세션을 notch에 비춘다.
//

import Foundation

/// `AppSettings.remoteClaudeHosts`의 각 호스트 별칭마다 (1) 훅 스크립트와 그것을 호출하는 훅 항목을
/// 호스트의 `~/.claude`에 설치한 뒤, (2) SSH 리버스 터널을 유지해 호스트의 `~/.claude/clangnotch.sock`이
/// 이 앱의 리시버에 닿게 한다. 리시버의 `/claude-hook` 라우트가 그 이벤트를
/// `ClaudeCodeManager.handleRemoteHook`에 넘긴다. 모든 것은 사용자 자신의 `~/.ssh/config`와 키로
/// `/usr/bin/ssh`를 통해 실행된다. ssh가 물어봐야 하는 것은 `SSHAskpass`(`SSHHost`)를 거친다.
///
/// 설정을 실행할 수 없는 호스트(Windows는 POSIX 셸이 없고, curl·jq·python3도 없음)는 Codex 호스트처럼
/// 대신 읽는다: `RemoteSessionFollower`가 transcript의 새 줄을 보내면
/// `ClaudeCodeManager.handleRemoteTranscript`가 같은 이벤트로 바꾼다. 거기에는 아무것도 설치하지 않으며,
/// 훅만 보고하는 승인 프롬프트는 표시되지 않는다.
@MainActor
final class RemoteClaudeManager: ObservableObject {
    static let shared = RemoteClaudeManager()

    /// 호스트별 사람이 읽을 수 있는 연결 상태. Settings용.
    @Published private(set) var statuses: [String: String] = [:]

    private var hosts: [String] = []
    private var tunnels: [String: Process] = [:]
    /// 훅 대신 읽기로 처리하는 호스트의 follower들.
    private var readers: [String: RemoteSessionFollower] = [:]
    private var retryTasks: [String: Task<Void, Never>] = [:]
    private var failures: [String: Int] = [:]
    /// 호스트가 중지될 때마다 올린다. 그 호스트에 대해 아직 진행 중인 설치가 포기하게 하려는 것이다.
    private var generations: [String: Int] = [:]

    private nonisolated static let remoteScriptPath = "~/.claude/clangnotch-hook.sh"
    private nonisolated static let hookCommand = "$HOME/.claude/clangnotch-hook.sh"
    private nonisolated static let askCommand = hookCommand + " ask"
    /// PostToolUseFailure: 취소되거나 거부된 도구는 PostToolUse를 보내지 않는다. 이게 없으면
    /// Esc로 닫은 질문이 notch에 영영 남았다(2026-11-12).
    private nonisolated static let hookEvents = ["UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "Notification", "Stop", "SessionEnd"]

    private init() {}

    /// 실행 시: 모든 호스트를 처음부터, 아무것도 묻지 않고.
    func apply() {
        stopAll()
        sync()
    }

    /// 설정의 호스트 목록을 따른다: 목록에서 빠진 호스트는 버리고, 새 호스트는 연결한다.
    /// `asking`은 사용자가 방금 추가한 호스트이며, 그 호스트의 질문(신뢰할지? 비밀번호?)은 창을 열 수 있다.
    func sync(asking: String? = nil) {
        let settings = AppSettings.shared
        let wanted = settings.remoteClaudeEnabled ? SSHHost.list(settings.remoteClaudeHosts) : []
        for host in hosts where !wanted.contains(host) { stop(host) }
        for host in wanted where !hosts.contains(host) {
            guard SSHHost.isValid(host) else {
                statuses[host] = L("잘못된 주소", "Invalid address")
                continue
            }
            connect(host, interactive: host == asking)
        }
        hosts = wanted
        statuses = statuses.filter { wanted.contains($0.key) }
    }

    /// 다시 연결: 이 호스트에 다시 연결하며, 이번에는 질문을 열 수 있다.
    func reconnect(_ host: String) {
        guard hosts.contains(host), SSHHost.isValid(host) else { return }
        stop(host)
        connect(host, interactive: true)
    }

    func stopAll() {
        hosts.forEach(stop)
        hosts = []
    }

    private func stop(_ host: String) {
        retryTasks.removeValue(forKey: host)?.cancel()
        generations[host, default: 0] += 1
        // 종료하기 전에 비워서 `tunnelClosed`가 이 종료를 의도된 것으로 처리하게 한다.
        let process = tunnels.removeValue(forKey: host)
        process?.terminate()
        readers.removeValue(forKey: host)?.stop()
        ClaudeCodeManager.shared.removeRemoteSessions(host: host)
        failures[host] = nil
    }

    // MARK: - 연결

    private func connect(_ host: String, interactive: Bool = false) {
        let generation = generations[host, default: 0]
        statuses[host] = L("훅 설치 중…", "Installing hook…")
        Task {
            let remoteHome: String
            do {
                remoteHome = try await Self.install(on: host, interactive: interactive)
            } catch {
                guard self.generations[host, default: 0] == generation else { return }
                // 호스트가 훅을 받을 수 없다: 대신 transcript를 읽는다.
                if (error as? RemoteClaudeError)?.cannotSetUp == true {
                    read(host, interactive: interactive)
                    return
                }
                // 사용자를 기다리는 중(확인할 호스트, 비밀번호).
                if (error as? RemoteClaudeError)?.needsUser == true {
                    statuses[host] = error.localizedDescription
                } else {
                    scheduleRetry(host, reason: error.localizedDescription)
                }
                return
            }
            guard self.generations[host, default: 0] == generation else { return }
            openTunnel(host, remoteHome: remoteHome, interactive: interactive)
        }
    }

    /// 훅 없는 경로: 호스트의 transcript를 따라간다(`RemoteSessionFollower`).
    private func read(_ host: String, interactive: Bool) {
        let follower = RemoteSessionFollower(host: host, source: .claude, sink: .lines { file, lines, skew, history in
            // 순서대로, 메인 스레드에서: 줄들이 하나의 대화이기 때문이다.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    ClaudeCodeManager.shared.handleRemoteTranscript(host: host, file: file, lines: lines, skew: skew, history: history)
                }
            }
        }) { [weak self] event in
            guard let self, self.readers[host] != nil else { return }
            switch event {
            case .status(let text):
                self.statuses[host] = text
            case .connected:
                self.statuses[host] = L("연결됨 · 대화 기록 읽기 (훅 없이: 질문·권한 대기는 내용 없이 표시)",
                                        "Connected · reading transcripts (no hooks: questions and approvals show without their text)")
            case .stateFile(let name, let content):
                ClaudeCodeManager.shared.handleRemoteRegistry(host: host, file: name, content: content)
            case .dropped:
                ClaudeCodeManager.shared.removeRemoteSessions(host: host)
            case .agentRunning, .sessionFile:
                break
            }
        }
        readers[host] = follower
        follower.start(interactive: interactive)
    }

    private func openTunnel(_ host: String, remoteHome: String, interactive: Bool) {
        let port = AppSettings.shared.hookPort
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = SSHHost.options + [
            "-o", "ExitOnForwardFailure=yes",
            // TCP 포트 대신 사용자별 소켓: 호스트의 다른 것과 충돌하지 않고, `install`이 낡은 소켓을 먼저 지운다.
            // 반쯤 죽은 세션(잠자기 뒤)이 남긴 TCP bind는 호스트의 sshd가 알아챌 때까지, 길면 몇 시간 동안
            // 재연결을 막는다.
            "-R", "\(remoteHome)/.claude/clangnotch.sock:127.0.0.1:\(port)",
        ] + SSHHost.destination(host) + [
            // 터널을 유지시키는 것은 호스트의 레지스트리 레코드(`~/.claude/sessions/*.json`)를 따라가는
            // follower이며 stdin으로 들어온다. 질문이나 승인이 Esc로 취소되어도 훅은 아무 말도 하지 않아
            // 질문이 notch에 영영 남았는데, 레코드가 `waiting`에서 `idle`로 가는 것은 알려 준다
            // (`handleRemoteRegistry`). 이 앱이 어떻게 종료되든(SIGKILL이어도) follower의 다음 heartbeat가
            // 읽는 이가 없음을 알고 끝나며, 터널도 함께 끝난다.
            "sh",
        ]
        process.environment = SSHHost.environment(for: host, interactive: interactive)
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        let stream = RemoteFollowerStream(sink: .lines { _, _, _, _ in }, accepts: { _ in false }) { event in
            guard case .stateFile(let name, let content) = event else { return }
            Task { @MainActor in
                ClaudeCodeManager.shared.handleRemoteRegistry(host: host, file: name, content: content)
            }
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { stream.receive(data) }
        }
        process.terminationHandler = { [weak self] process in
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in self?.tunnelClosed(host, process: process, stderr: message) }
        }
        do {
            try process.run()
        } catch {
            scheduleRetry(host, reason: error.localizedDescription)
            return
        }
        // 로그인 실패는 ssh의 stdin을 일찍 닫는다. 치명적인 SIGPIPE 대신 오류를 받는다.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? input.fileHandleForWriting.write(contentsOf: Data(RemoteSessionFollower.shScript(for: .claudeRegistry).utf8))
        try? input.fileHandleForWriting.close()
        tunnels[host] = process
        statuses[host] = L("연결 중…", "Connecting…")

        // ssh는 거부된 포워딩을 로그인 뒤에야 보고하므로, 그것을 넘기고 살아남으면 연결된 것으로 본다.
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard tunnels[host] === process else { return }
            statuses[host] = L("연결됨", "Connected")
            // 터널이 안정적임이 입증된 뒤에야 백오프를 처음부터 다시 시작한다.
            try? await Task.sleep(for: .seconds(55))
            guard tunnels[host] === process else { return }
            failures[host] = 0
        }
    }

    private func tunnelClosed(_ host: String, process: Process, stderr: String) {
        guard tunnels[host] === process else { return }
        tunnels[host] = nil
        // 더는 이벤트(Stop도)가 올 수 없다. 행이 working으로 읽히게 두지 않는다.
        ClaudeCodeManager.shared.removeRemoteSessions(host: host)
        let failure = SSHHost.failure(stderr, host: host)
        if failure.needsUser {
            statuses[host] = failure.message
        } else {
            scheduleRetry(host, reason: failure.message)
        }
    }

    private func scheduleRetry(_ host: String, reason: String) {
        let attempt = failures[host, default: 0]
        failures[host] = attempt + 1
        let delay = min(60, 5 << min(attempt, 4))
        statuses[host] = L("\(reason) — \(delay)초 후 재시도", "\(reason) — retrying in \(delay)s")
        retryTasks[host] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.connect(host)
        }
    }

    // MARK: - 호스트 설정

    /// 훅 스크립트를 쓰고, 의존성을 확인하고, 낡은 터널 소켓을 지우고, 훅 항목을 호스트의
    /// `~/.claude/settings.json`에 병합한다(먼저 백업하고, 빠진 것이 있을 때만 쓴다).
    /// 소켓 경로용으로 호스트의 홈 디렉터리를 돌려준다.
    private nonisolated static func install(on host: String, interactive: Bool) async throws -> String {
        let script = hookScript.replacingOccurrences(of: "__HOST__", with: host)
        // 첫 단어들이 POSIX 셸 없는 호스트를 아무것도 쓰기 전에 멈춰 세운다: cmd.exe는 `exit`를 실행하고,
        // Windows PowerShell 5.1은 `||`를 아예 파싱하지 못한다.
        let output = try await ssh(host, command: """
            uname >/dev/null 2>&1 || exit 9; set -e; mkdir -p ~/.claude; cat > \(remoteScriptPath); chmod +x \(remoteScriptPath); \
            command -v curl >/dev/null || { echo '\(L("호스트에 curl이 없습니다", "curl is missing on the host"))' >&2; exit 3; }; \
            command -v jq >/dev/null || command -v python3 >/dev/null || { echo '\(L("호스트에 jq나 python3가 없습니다", "jq or python3 is missing on the host"))' >&2; exit 3; }; \
            rm -f ~/.claude/clangnotch.sock; echo "$HOME"; \
            if [ -f ~/.claude/settings.json ]; then cat ~/.claude/settings.json; fi
            """, input: Data(script.utf8), interactive: interactive)
        let (homeLine, current) = output.firstIndex(of: "\n").map {
            (String(output[..<$0]), String(output[output.index(after: $0)...]))
        } ?? (output, "")
        let remoteHome = homeLine.trimmingCharacters(in: .whitespaces)
        guard remoteHome.hasPrefix("/") else { throw RemoteClaudeError(L("호스트의 홈 디렉터리를 읽지 못했습니다", "Couldn't read the host's home directory")) }

        var settings: [String: Any] = [:]
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: Data(current.utf8)) as? [String: Any] else {
                throw RemoteClaudeError(L("호스트의 ~/.claude/settings.json이 순수 JSON이 아니어서 건드리지 않았습니다", "Host's ~/.claude/settings.json isn't plain JSON; left untouched"))
            }
            settings = parsed
        }

        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        var changed = false
        for event in hookEvents {
            var groups = hooks[event] as? [[String: Any]] ?? []
            let installed = groups.contains { group in
                (group["hooks"] as? [[String: Any]])?.contains { $0["command"] as? String == hookCommand } == true
            }
            guard !installed else { continue }
            groups.append(["hooks": [["type": "command", "command": hookCommand]]])
            hooks[event] = groups
            changed = true
        }
        // 질문 훅: 이 Mac 자신의 세션에 `PermissionHooks`가 하듯 질문 드롭다운이 여기서 답할 수 있도록
        // 붙들어 둔다(최대 600 s). 질문만: 호스트의 명령을 notch에서 승인하는 기능은 제공하지 않는다.
        var askGroups = hooks["PermissionRequest"] as? [[String: Any]] ?? []
        if !askGroups.contains(where: { group in
            (group["hooks"] as? [[String: Any]])?.contains { $0["command"] as? String == askCommand } == true
        }) {
            askGroups.append(["matcher": "AskUserQuestion",
                              "hooks": [["type": "command", "command": askCommand, "timeout": 605]]])
            hooks["PermissionRequest"] = askGroups
            changed = true
        }
        guard changed else { return remoteHome }
        settings["hooks"] = hooks

        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // 연결이 끊기면 원격 `cat`이 정상 EOF처럼 끝나므로, 업로드가 온전함을 증명하는 것은 바이트 수다.
        // 파일에 복사하면(`mv`가 아니라) dotfiles 심볼릭 링크가 유지된다.
        _ = try await ssh(host, command: """
            f=~/.claude/settings.json; t="$f.clangnotch-tmp"; cat > "$t"; \
            [ "$(wc -c < "$t")" -eq \(data.count) ] || { rm -f "$t"; echo '\(L("업로드가 중간에 끊겨 settings.json을 건드리지 않았습니다", "Upload was cut short; settings.json left untouched"))' >&2; exit 4; }; \
            cp "$f" "$f.clangnotch-bak" 2>/dev/null || true; cat "$t" > "$f"; rm -f "$t"
            """, input: data, interactive: interactive)
        return remoteHome
    }

    /// `host`에서 명령 하나를 실행하며 `input`을 그 stdin에 넣는다. stdout을 돌려준다.
    private nonisolated static func ssh(_ host: String, command: String, input: Data, interactive: Bool) async throws -> String {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = SSHHost.options + SSHHost.destination(host) + [command]
            process.environment = SSHHost.environment(for: host, interactive: interactive)
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = stderr
            // 로그인 실패는 ssh의 stdin을 일찍 닫는다. 치명적인 SIGPIPE 대신 오류를 받는다.
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try process.run()
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
            let output = stdout.fileHandleForReading.readDataToEndOfFile()
            let errors = stderr.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let stderr = String(decoding: errors, as: UTF8.self)
                // 255는 ssh 자신이다(연결 없음, 로그인 없음).
                if process.terminationStatus == 255 {
                    let failure = SSHHost.failure(stderr, host: host)
                    throw RemoteClaudeError(failure.message, needsUser: failure.needsUser)
                }
                // 호스트가 명령을 실행했는데 실패했다. 우리 자신의 불평(curl 없음, 끊긴 업로드)은 평문으로 오고,
                // Windows 호스트는 sh 문법에 자기 코드 페이지의 오류로 답한다. 어느 쪽도 재시도한다고
                // 나아지지 않는다: 그런 호스트는 대신 읽는다(`read`).
                let line = lastLine(stderr) ?? ""
                let readable = !line.isEmpty && !line.unicodeScalars.contains("\u{FFFD}")
                throw RemoteClaudeError(readable ? line
                    : L("호스트가 훅 설치 명령을 실행하지 못했습니다", "The host couldn't run the hook setup"),
                    needsUser: true, cannotSetUp: true)
            }
            return String(decoding: output, as: UTF8.self)
        }.value
    }

    private nonisolated static func lastLine(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline).last.map { String($0).trimmingCharacters(in: .whitespaces) }
    }

    /// `~/.claude/clangnotch-hook.sh`로 설치된다. 각 이벤트를 notch가 보여 주는 몇 개 필드로 줄이고
    /// (PostToolUse는 도구 출력 전체를 싣는다) 백그라운드로 보내서 Claude가 네트워크를 기다리지 않게 한다.
    /// 아무것도 출력하지 않는다: UserPromptSubmit 훅 출력은 Claude의 컨텍스트에 추가되기 때문이다.
    private nonisolated static let hookScript = #"""
        #!/bin/sh
        # Installed by ClangNotch: forwards Claude Code hook events to the Mac through the
        # SSH reverse tunnel the app keeps open. Remove the "clangnotch-hook.sh" entries
        # from ~/.claude/settings.json to uninstall.
        host='__HOST__'
        payload=$(cat)
        # "ask": a question (AskUserQuestion) about to be shown. It is held here while the notch
        # on the Mac may answer it; what comes back is the decision Claude Code reads from this
        # hook. Nothing back (the Mac is away, or the wait ran out) leaves it to Claude's own picker.
        if [ "$1" = ask ]; then
          if command -v jq >/dev/null 2>&1; then
            body=$(printf '%s' "$payload" | jq -c --arg host "$host" '. + {clangnotch_host: $host}') || exit 0
          else
            body=$(printf '%s' "$payload" | python3 -c 'import json, sys; d = json.load(sys.stdin); d["clangnotch_host"] = sys.argv[1]; print(json.dumps(d))' "$host") || exit 0
          fi
          curl -s -m 600 --unix-socket "$HOME/.claude/clangnotch.sock" -X POST http://localhost/permission-hook -H 'Content-Type: application/json' --data-binary "$body" 2>/dev/null
          exit 0
        fi
        if command -v jq >/dev/null 2>&1; then
          body=$(printf '%s' "$payload" | jq -c --arg host "$host" '{session_id, hook_event_name, cwd, tool_name, tool_use_id, notification_type, is_interrupt,
            prompt: ((.prompt // "") | .[0:300]),
            tool_input: (if .tool_name == "AskUserQuestion" then .tool_input elif (.tool_input | type) == "object" then (.tool_input | with_entries(select(.value | type == "string") | .value |= .[0:200])) else null end),
            clangnotch_host: $host}') || exit 0
        else
          body=$(printf '%s' "$payload" | python3 -c '
        import json, sys
        d = json.load(sys.stdin)
        o = {k: d.get(k) for k in ("session_id", "hook_event_name", "cwd", "tool_name", "tool_use_id", "notification_type", "is_interrupt")}
        o["prompt"] = (d.get("prompt") or "")[:300]
        t = d.get("tool_input")
        o["tool_input"] = t if d.get("tool_name") == "AskUserQuestion" else ({k: v[:200] for k, v in t.items() if isinstance(v, str)} if isinstance(t, dict) else None)
        o["clangnotch_host"] = sys.argv[1]
        print(json.dumps(o))
        ' "$host") || exit 0
        fi
        ( curl -s -m 3 --unix-socket "$HOME/.claude/clangnotch.sock" -X POST http://localhost/claude-hook -H 'Content-Type: application/json' --data-binary "$body" & ) </dev/null >/dev/null 2>&1
        exit 0

        """#
}

struct RemoteClaudeError: LocalizedError {
    let message: String
    /// 스스로 재시도하는 것은 무의미하다(`SSHHost.Failure`).
    let needsUser: Bool
    /// 호스트가 응답했지만 훅 설정을 실행할 수 없다.
    let cannotSetUp: Bool
    init(_ message: String, needsUser: Bool = false, cannotSetUp: Bool = false) {
        self.message = message
        self.needsUser = needsUser
        self.cannotSetUp = cannotSetUp
    }
    var errorDescription: String? { message }
}
