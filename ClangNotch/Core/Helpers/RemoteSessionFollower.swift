//
//  RemoteSessionFollower.swift
//  ClangNotch
//
// SSH 호스트에서 에이전트의 세션 파일을 따라간다.
//

import Foundation

/// SSH 호스트 하나에 거는 연결 하나. 그 호스트에서 작은 팔로워 스크립트가 에이전트가 세션 파일에 덧붙이는 내용을
/// 보내 준다. `RemoteCodexManager` 는 호스트를 가리지 않고 Codex 에 이 연결을 쓰고(파일은 `CodexManager` 가 스캔하는
/// 폴더 아래에 쓰인다), `RemoteClaudeManager` 는 Windows 처럼 훅을 쓸 수 없는 호스트의 Claude Code 에 쓴다(읽은 줄이
/// 훅 이벤트가 된다).
///
/// 호스트에는 아무것도 설치하거나 바꾸지 않는다. 스크립트는 명령에 실려 가서 읽기만 한다. POSIX `sh`(Linux, macOS,
/// WSL, Git Bash) 또는 Windows PowerShell 5.1 용이며, sh 를 먼저 시도해 hello 줄로 답하는 쪽을 쓴다. 모든 것은 사용자
/// 자신의 `~/.ssh/config` 와 키로 `/usr/bin/ssh` 를 통해 실행되고, ssh 가 물어야 하는 것은 `SSHAskpass`(`SSHHost`)를
/// 거친다.
@MainActor
final class RemoteSessionFollower {
    /// 에이전트가 호스트에 세션 파일을 두는 곳.
    struct Source: Sendable {
        /// 에이전트의 폴더를 옮기는 환경 변수. 없으면 홈 디렉터리 안의 폴더.
        let environmentVariable: String
        let homeFolder: String
        let subfolder: String
        let fileFilter: String
        /// 에이전트가 제자리에서 다시 쓰는 작은 `*.json` 파일들의 폴더. 하나가 바뀔 때마다 통째로 보낸다(`Event.stateFile`).
        /// 없으면 비어 있다.
        let stateSubfolder: String
        /// `Event.agentRunning` 용으로, 에이전트 프로세스의 명령줄에 들어 있는 단어.
        let processWord: String
        let accepts: @Sendable (String) -> Bool

        /// `~/.codex/sessions/**/rollout-*.jsonl`
        static let codex = Source(environmentVariable: "CODEX_HOME", homeFolder: ".codex", subfolder: "sessions",
                                  fileFilter: "rollout-*.jsonl", stateSubfolder: "", processWord: "codex",
                                  accepts: { $0.hasPrefix("rollout-") })
        /// `~/.claude/projects/<project>/<conversation id>.jsonl`. 서브에이전트 대화 기록(`subagents/`, `agent-*`)은
        /// 제외한다. `~/.claude/sessions/<pid>.json` 은 실행 중인 프로세스마다의 레지스트리 기록으로, 사용자를 기다리는 때가
        /// 여기에 적힌다. 레지스트리 기록만 쓴다: 나머지는 훅이 이미 보고하는 호스트용.
        static let claudeRegistry = Source(environmentVariable: "CLAUDE_CONFIG_DIR", homeFolder: ".claude", subfolder: "sessions",
                                           fileFilter: "", stateSubfolder: "sessions", processWord: "",
                                           accepts: { _ in false })
        static let claude = Source(environmentVariable: "CLAUDE_CONFIG_DIR", homeFolder: ".claude", subfolder: "projects",
                                   fileFilter: "*.jsonl", stateSubfolder: "sessions", processWord: "claude",
                                   accepts: { !$0.hasPrefix("agent-") })
    }

    /// `source` 용 sh 팔로워. 다른 연결의 원격 명령(`RemoteClaudeManager` 의 터널)으로 실행하도록 `sh` 의 stdin 에
    /// 넣어 주며, `RemoteFollowerStream` 으로 읽는다.
    nonisolated static func shScript(for source: Source) -> String {
        fill(shTemplate, with: source)
    }

    enum Sink: Sendable {
        /// 각 파일은 줄 단위로 온전하게만 이 폴더 아래에 쓰인다.
        case files(URL)
        /// 파일의 온전한 줄들이 오는 대로, 그리고 호스트 시계가 얼마나 어긋났는지(`Event.connected` 참고). `history`:
        /// 연결이 열릴 때 파일에 이미 들어 있던 내용이며, 방금 일어난 일이 아니다.
        case lines(@Sendable (_ file: String, _ lines: Data, _ skew: TimeInterval, _ history: Bool) -> Void)
    }

    enum Event {
        /// 설정에 보여 줄 만한 상태: 연결 중, 실패, 재시도 전 대기.
        case status(String)
        /// 팔로워가 실행된다. `skew` 는 이 Mac 의 시계에서 호스트 시계를 뺀 값으로, 둘이 30초 이상 차이 날 때만 쓰고
        /// 아니면 0.
        case connected(skew: TimeInterval)
        /// 호스트에서 에이전트 프로세스가 실행 중인지. 바뀔 때 보낸다.
        case agentRunning(Bool)
        /// 세션 파일에 최근 줄이 있다.
        case sessionFile
        /// 상태 파일의 전체 내용, 현재 기준. 파일이 없어졌으면 nil.
        case stateFile(name: String, content: Data?)
        /// 연결이 끊겼다(재시도가 뒤따를 수 있다). 이 호스트에서는 더 이상 아무것도 오지 않는다.
        case dropped
    }

    private enum Shell { case sh, powershell }

    let host: String
    private let source: Source
    private let sink: Sink
    private let onEvent: (Event) -> Void

    private var process: Process?
    private var stream: RemoteFollowerStream?
    /// PowerShell 팔로워의 `sshWatch` 가 읽는 파이프의 쓰기 쪽 끝. 수명 동안 열어 둔다.
    private var input: Pipe?
    /// 답한 셸. 다음에 먼저 시도한다.
    private var shell: Shell?
    /// 실행 중인 팔로워가 hello 줄까지는 왔다.
    private var greeted = false
    private var retryTask: Task<Void, Never>?
    private var failures = 0

    init(host: String, source: Source, sink: Sink, onEvent: @escaping (Event) -> Void) {
        self.host = host
        self.source = source
        self.sink = sink
        self.onEvent = onEvent
    }

    /// 연결한다. `interactive`: ssh 의 질문(이 호스트를 신뢰할까? 비밀번호?)이 창을 열 수 있다.
    func start(interactive: Bool = false) {
        launch(shell ?? .sh, interactive: interactive)
    }

    /// 연결을 완전히 끝낸다. `dropped` 는 뒤따르지 않는다.
    func stop() {
        retryTask?.cancel()
        retryTask = nil
        // 종료하기 전에 비워 두어, `closed` 가 이 종료를 의도된 것으로 본다.
        let running = process
        process = nil
        closeInput()
        running?.terminate()
        stream?.stop()
        stream = nil
        failures = 0
    }

    // MARK: - 연결

    private func launch(_ shell: Shell, interactive: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        let input = Pipe(), output = Pipe(), errors = Pipe()
        switch shell {
        case .sh:
            // 스크립트는 stdin 으로 들어간다: 로그인 셸이 무엇이든(fish, csh) 그 셸의 인용 규칙을 거칠 필요가 없다.
            process.arguments = SSHHost.options + SSHHost.destination(host) + ["sh"]
        case .powershell:
            // -EncodedCommand 는 cmd.exe 와 PowerShell 어느 쪽이 기본 셸이어도 똑같이 읽힌다.
            let encoded = script(Self.powerShellTemplate).data(using: .utf16LittleEndian)!.base64EncodedString()
            // 그쪽의 일반적인 기본 셸인 cmd.exe 는 8191자를 받는다.
            assert(encoded.count < 8050, "the PowerShell follower no longer fits cmd.exe's command line")
            // `sshWatch` 를 거친다. 앱이 사라지면 ssh 를 끝내 준다: 아래 참고.
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", Self.sshWatch, "sh"] + SSHHost.options + SSHHost.destination(host) + [
                "powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand \(encoded)",
            ]
        }
        process.environment = SSHHost.environment(for: host, interactive: interactive)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        let stream = RemoteFollowerStream(sink: sink, accepts: source.accepts) { [weak self] event in
            Task { @MainActor in self?.handle(event, shell: shell, process: process) }
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { stream.receive(data) }
        }
        process.terminationHandler = { [weak self] process in
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in
                self?.closed(shell: shell, interactive: interactive, process: process, stderr: message)
            }
        }
        do {
            try process.run()
        } catch {
            retry(reason: error.localizedDescription)
            return
        }
        // 로그인에 실패하면 ssh 의 stdin 이 일찍 닫힌다. 치명적인 SIGPIPE 대신 오류를 받는다.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        switch shell {
        case .sh:
            try? input.fileHandleForWriting.write(contentsOf: Data(script(Self.shTemplate).utf8))
            try? input.fileHandleForWriting.close()
        case .powershell:
            // `sshWatch` 용으로 열어 둔다. sh 팔로워는 필요 없다: 다음 쓰기에서 스스로 죽는다.
            self.input = input
        }

        self.process = process
        self.stream = stream
        greeted = false
        onEvent(.status(L("연결 중…", "Connecting…")))
    }

    private func handle(_ event: RemoteFollowerStream.Event, shell: Shell, process: Process) {
        guard self.process === process else { return }
        switch event {
        case .hello(let skew):
            greeted = true
            self.shell = shell
            onEvent(.connected(skew: skew))
            // 연결이 안정적임이 확인된 뒤에야 백오프를 처음부터 다시 시작한다.
            Task {
                try? await Task.sleep(for: .seconds(60))
                guard self.process === process else { return }
                failures = 0
            }
        case .heartbeat(let agentRunning):
            onEvent(.agentRunning(agentRunning))
        case .sessionFile:
            onEvent(.sessionFile)
        case .stateFile(let name, let content):
            onEvent(.stateFile(name: name, content: content))
        case .failed:
            process.terminate()
        }
    }

    private func closed(shell: Shell, interactive: Bool, process: Process, stderr: String) {
        guard self.process === process else { return }
        let hadGreeted = greeted
        self.process = nil
        closeInput()
        stream?.stop()
        stream = nil
        // 더 이상 줄이 올 수 없다. 소유자는 행이 작업 중으로 보이게 두면 안 된다.
        onEvent(.dropped)
        // ssh 자체가 실패하면 255 이다. hello 전의 그 외 종료는 호스트에 이 셸이 없다는 뜻이다(Windows 에는 sh 가 없다):
        // 포기하기 전에 다른 셸에 차례를 준다.
        if !hadGreeted, process.terminationStatus != 255, shell == .sh, self.shell == nil {
            launch(.powershell, interactive: interactive)
            return
        }
        if !hadGreeted, process.terminationStatus != 255 {
            self.shell = nil
            retry(reason: L("호스트에서 sh 또는 PowerShell을 실행하지 못했습니다", "Neither sh nor PowerShell ran on the host"))
            return
        }
        let failure = SSHHost.failure(stderr, host: host)
        // 사용자를 기다리는 중(확인할 호스트, 비밀번호): 혼자 다시 시도해도 소용없다.
        if failure.needsUser, !hadGreeted {
            onEvent(.status(failure.message))
            return
        }
        retry(reason: failure.message)
    }

    /// 수동으로 닫는다: `Process` 가 파이프를 계속 잡고 있고, `sshWatch` 는 이 끝에서 기다린다.
    private func closeInput() {
        try? input?.fileHandleForWriting.close()
        input = nil
    }

    private func retry(reason: String) {
        let attempt = failures
        failures += 1
        let delay = min(60, 5 << min(attempt, 4))
        onEvent(.status(L("\(reason) — \(delay)초 후 재시도", "\(reason) — retrying in \(delay)s")))
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.start()
        }
    }

    // MARK: - 팔로워

    // 둘 다 stdout 에 같은 줄을 내보내며 `RemoteFollowerStream` 이 읽는다:
    //   @C <shell> <unix time>          시작할 때 한 번
    //   @F <file name> <kind> <bytes>   뒤에 그 바이트 수만큼 파일 내용이 이어진다
    //   @H <0|1>                        3초마다(PowerShell 은 15초마다): 호스트에서 에이전트 프로세스가 실행 중인지
    //   @S <file name> <bytes>          상태 파일의 전체 내용, 바뀔 때마다
    //   @X <file name>                  상태 파일이 없어졌다
    // 파일은 1초마다 살펴보고, 1분 동안 아무것도 바뀌지 않으면 3초마다 살펴본다: 1초일 때 Linux 팔로워는 코어의 1.4%,
    // Windows 팔로워는 0.4~0.6%를 썼고, 3초일 때 Windows 팔로워는 0.17% 였다(2026-11-12; 측정 방법은
    // `powerShellTemplate` 참고). 최근 5분 안이나 그 이후에 수정된 파일은 `meta`(첫 줄), 이어서 `tail`(나머지) 또는
    // `part`(마지막 256 KB, 줄 중간에서 시작)로 보내고, 그 뒤로 늘어나는 부분은 `data` 로 보낸다. 파일은 크기로 따라간다:
    // 쓰는 쪽이 열어 둔 파일은 Windows 폴더 목록에서 수정 시각이 오래된 채로 남는다.

    /// 이 소스의 폴더, 파일 필터, 프로세스 단어를 채워 넣은 팔로워 템플릿.
    private func script(_ template: String) -> String {
        Self.fill(template, with: source)
    }

    private nonisolated static func fill(_ template: String, with source: Source) -> String {
        template
            .replacingOccurrences(of: "__ENV__", with: source.environmentVariable)
            .replacingOccurrences(of: "__HOME__", with: source.homeFolder)
            .replacingOccurrences(of: "__SUB__", with: source.subfolder)
            .replacingOccurrences(of: "__FILTER__", with: source.fileFilter)
            .replacingOccurrences(of: "__STATE__", with: source.stateSubfolder)
            .replacingOccurrences(of: "__WORD__", with: source.processWord)
    }

    /// 연결이 끊기면 스스로 끝난다: 다음 쓰기가 실패한다(SIGPIPE).
    private nonisolated static let shTemplate = #"""
        d="${__ENV__:-$HOME/__HOME__}/__SUB__"
        sd="${__ENV__:-$HOME/__HOME__}/__STATE__"
        umask 077
        t=$(mktemp -d) || exit 1
        trap 'rm -rf "$t"' EXIT
        trap 'exit 0' HUP INT TERM PIPE
        printf '@C sh %s\n' "$(date +%s)" || exit 0
        first=1
        q=0
        e=3
        su=
        while :; do
          if [ -n "__FILTER__" ]; then
            touch "$t/next"
            if [ $first = 1 ]; then set -- -mmin -5; else set -- -newer "$t/mark"; fi
            find "$d" -type f -name '__FILTER__' ! -name 'agent-*' ! -path '*/subagents/*' "$@" 2>/dev/null | while IFS= read -r f; do
              k=${f##*/}
              s=$(wc -c < "$f" 2>/dev/null) || continue
              s=$((s))
              send() {
                tail -c "+$(($2 + 1))" "$f" 2>/dev/null | head -c "$(($3 - $2))" > "$t/buf"
                c=$(wc -c < "$t/buf"); c=$((c))
                printf '@F %s %s %s\n' "$k" "$1" "$c"
                cat "$t/buf"
              }
              if [ -f "$t/o-$k" ]; then
                o=$(cat "$t/o-$k")
                [ "$s" -gt "$o" ] || continue
                send data "$o" "$s"
              else
                m=$(head -n 1 "$f" | wc -c); m=$((m))
                send meta 0 "$m"
                o=$((s - 262144))
                if [ "$o" -gt "$m" ]; then send part "$o" "$s"; else send tail "$m" "$s"; fi
              fi
              echo "$s" > "$t/o-$k"
              : > "$t/hit"
            done
            mv -f "$t/next" "$t/mark"
            first=0
          fi
          if [ -n "__STATE__" ]; then
            u=$(cksum "$sd"/*.json 2>/dev/null)
            if [ "$u" != "$su" ]; then
              su=$u
              for f in "$sd"/*.json; do
                [ -f "$f" ] || continue
                k=${f##*/}
                c=$(cksum < "$f" 2>/dev/null) || { su=; continue; }
                [ "$c" = "$(cat "$t/s-$k" 2>/dev/null)" ] && continue
                cat "$f" > "$t/buf" 2>/dev/null || { su=; continue; }
                b=$(wc -c < "$t/buf"); b=$((b))
                printf '@S %s %s\n' "$k" "$b"
                cat "$t/buf"
                echo "$c" > "$t/s-$k"
                : > "$t/hit"
              done
              for g in "$t"/s-*; do
                [ -f "$g" ] || continue
                k=${g##*/s-}
                [ -f "$sd/$k" ] || { printf '@X %s\n' "$k"; rm -f "$g"; }
              done
            fi
          fi
          q=$((q + 1))
          if [ -f "$t/hit" ]; then rm -f "$t/hit"; q=0; fi
          if [ "$e" -ge 3 ]; then
            e=0
            if [ -z "__WORD__" ] || pgrep -f __WORD__ >/dev/null 2>&1; then a=1; else a=0; fi
            printf '@H %s\n' "$a" || exit 0
          fi
          if [ "$q" -lt 60 ]; then w=1; else w=3; fi
          e=$((e + w))
          sleep "$w"
        done </dev/null

        """#

    /// ssh(그 인자들)를 실행하고, stdin 이 닫히면 끝낸다. 이 앱이 어떻게 종료되든, SIGKILL 이어도 stdin 은 닫힌다.
    /// Windows 에 필요하다: 앱이 사라져 아무도 ssh 의 출력을 읽지 않아도 그쪽에서는 팔로워의 쓰기가 계속 성공하고, 닫힌
    /// stdin 도 쓴 바이트도 Windows 명령에는 닿지 않아서 ssh 와 팔로워가 영영 살아 있었다(2026-11-12).
    /// 스크립트의 상태 코드는 ssh 의 것 그대로다.
    private static let sshWatch =
        #"exec 3<&0; /usr/bin/ssh "$@" </dev/null 3<&- & s=$!; (cat <&3; kill $s) >/dev/null 2>&1 & exec 3<&-; wait $s"#

    /// Windows 의 sshd 는 연결이 끊겨도 명령을 그대로 둔 채 있고 그 쓰기는 계속 성공하므로(2026-11-12 측정), 위의 sshd 가
    /// 사라지면 끝난다. 짧게 유지한다: 인코딩하면 cmd.exe 의 8191자 명령줄에 들어가야 한다.
    ///
    /// 비용은 16코어 Windows 11 노트북에서 CPU 사이클로 측정했다(2026-11-12): `Get-Process` 가 보여 주는 클록 틱 시간은
    /// 그 절반쯤으로 읽힌다. 1초 간격의 한 번 훑기는 같은 코드를 연달아 돌릴 때보다 열 배 든다(목록 조회 6 ms 대 0.5 ms,
    /// 프로세스 하나 찾기 12 ms). 그래서 중요한 것은 한 번 훑을 때 얼마나 건드리느냐다:
    /// - 매번: 이미 따라가는 파일들, 상태 파일들, 그리고 상태 폴더가 없으면 오늘 날짜 폴더(Codex 가 새 세션을 두는 곳).
    /// - 15초마다, 프로세스 목록 한 번으로: 위의 sshd 가 아직 있는지, 에이전트가 실행 중인지. 3초마다 `Get-Process` 를
    ///   하면 프로세스가 59 MB 에서 104 MB 가 됐다.
    /// - 전체 트리 순회는 그 자체 시간이 허용하는 만큼만, 코어의 약 1%: 5~60초마다, 상태 파일이 바뀐 뒤에는 그 5분의 1
    ///   간격으로 하며, 이렇게 새 Claude Code 세션이 보인다. 세션 파일 3000개에서 필터를 건 `Get-ChildItem -Recurse` 는
    ///   0.1~0.5초, .NET 의 `GetFiles` 는 그 4분의 1 걸렸다. 후자는 읽을 수 없는 폴더에서 포기하므로 그때는 전자가
    ///   대신한다. 이 순회는 30일 안에 만들어진 파일마다 실제 시각을 물어보는 단계이기도 하다: 쓰는 쪽이 열어 둔 파일에
    ///   이어 쓴 세션은 파일 자체에 물어보기 전까지 폴더 목록에 옛 시각이 남는다(2026-11-12 에 다시 확인).
    private static let powerShellTemplate = #"""
        $h=$env:__ENV__;if(!$h){$h=Join-Path $env:USERPROFILE '__HOME__'}
        $d=Join-Path $h '__SUB__'
        $o=[Console]::OpenStandardOutput()
        $z=$PID;for($y=0;$y -lt 4;$y++){$c=Get-CimInstance Win32_Process -Filter "ProcessId=$z";if(!$c){break};if($c.Name -eq 'sshd.exe'){break};$z=$c.ParentProcessId}
        if(!$c -or $y -ge 4){$z=0}
        function W($s){try{$b=[Text.Encoding]::ASCII.GetBytes($s+"`n");$o.Write($b,0,$b.Length);$o.Flush()}catch{exit}}
        function F($p){New-Object IO.FileStream($p,'Open','Read','ReadWrite,Delete')}
        function L($p){try{$f=F $p;$l=$f.Length;$f.Close();$l}catch{-1}}
        function S($k,$y,$p,$a,$e){$n=[int]($e-$a);$b=New-Object byte[] $n;$r=0
        try{$f=F $p;$f.Position=$a;while($r -lt $n){$c=$f.Read($b,$r,$n-$r);if($c -le 0){break};$r+=$c};$f.Close()}catch{}
        W "@F $k $y $r";try{$o.Write($b,0,$r);$o.Flush()}catch{exit}}
        function N($q){$p=$q.FullName;if($t.ContainsKey($p) -or $p -like '*\subagents\*' -or $q.Name -like 'agent-*'){return};$t[$p]=-1;$g[$p]=$w}
        W("@C ps "+[DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
        $t=@{};$g=@{};$m=(Get-Date).AddMinutes(-5);$n=0;$i=0;$e=15;$sd=Join-Path $h '__STATE__';$st=@{};$v=0;$nx=$m;$nf=$m
        for(;;){
        $w=Get-Date;$y=($w -ge $nx -or ($v -and $w -ge $nf))
        if(!'__STATE__'){foreach($q in @(Get-ChildItem (Join-Path $d $w.ToString('yyyy\\MM\\dd')) -Filter '__FILTER__' -EA 0|?{$_.LastWriteTime -gt $m -or $_.CreationTime -gt $m})){N $q}}
        if($y){$v=0;$x=$w.AddSeconds(-120);$c=$w.AddDays(-30)
        try{$fs=[IO.DirectoryInfo]::new($d).GetFiles('__FILTER__','AllDirectories')}catch{$fs=@(Get-ChildItem $d -Recurse -Filter '__FILTER__' -EA 0)}
        foreach($q in $fs){if($q.LastWriteTime -gt $m -or $q.CreationTime -gt $m -or ($q.CreationTime -gt $c -and [IO.File]::GetLastWriteTime($q.FullName) -gt $x)){N $q}}
        $j=[Math]::Min(60,[Math]::Max(5,[int](((Get-Date)-$w).TotalMilliseconds/10)));$nx=$w.AddSeconds($j);$nf=$w.AddSeconds($j/5);$m=$w.AddSeconds(-5)}
        foreach($p in @($t.Keys)){$a=$t[$p]
        if($a -ge 0 -and $g[$p] -lt $w.AddHours(-2) -and $n%10){continue}
        $s=L $p;if($s -lt 0){$t.Remove($p);continue}
        $k=Split-Path $p -Leaf
        if($a -lt 0){$c=0;$b=0;try{$f=F $p;while(($c=$f.ReadByte()) -ge 0){$b++;if($c -eq 10){break}};$f.Close()}catch{}
        S $k meta $p 0 $b;$a=$s-262144;if($a -gt $b){S $k part $p $a $s}else{S $k tail $p $b $s};$t[$p]=$s;$g[$p]=$w;$i=0}
        elseif($s -gt $a){S $k data $p $a $s;$t[$p]=$s;$g[$p]=$w;$i=0}}
        if('__STATE__'){$sn=@{};Get-ChildItem $sd -Filter '*.json' -EA 0|%{$k=$_.Name;if($_.Extension -ne '.json'){return};$sn[$k]=1
        try{$b=[IO.File]::ReadAllBytes($_.FullName)}catch{return};$q=[Convert]::ToBase64String($b)
        if($st[$k] -ne $q){$st[$k]=$q;W "@S $k $($b.Length)";try{$o.Write($b,0,$b.Length);$o.Flush()}catch{exit};$i=0;$v=1}}
        foreach($k in @($st.Keys)){if(!$sn[$k]){$st.Remove($k);W "@X $k"}}}
        $n++;$i++
        if($e -ge 15){$e=0;$u=0;$al=!$z;foreach($q in [Diagnostics.Process]::GetProcesses()){if($q.Id -eq $z){$al=1};if($q.ProcessName -like '*__WORD__*'){$u=1}};if(!$al){exit};W "@H $u"}
        $j=1;if($i -ge 60){$j=3};$e+=$j
        Start-Sleep $j}
        """#
}

/// 한 팔로워의 출력을 읽어 거기 실린 세션 파일을 넘긴다: 폴더 아래에 써서(Codex: `CodexManager` 가 파일을 읽는다)
/// 또는 줄로(Claude: 훅 이벤트로 바뀐다). 온전한 줄만 통과하므로 반쪽짜리 레코드를 읽는 일이 없다. 자기 큐에서
/// 실행된다: 첫 `part` 는 256 KB 이고 도구 출력은 수 메가바이트일 수 있다.
final class RemoteFollowerStream: @unchecked Sendable {
    enum Event: Sendable {
        /// 팔로워가 시작됐다. `skew` 는 이 Mac 의 시계에서 호스트 시계를 뺀 값으로, 30초 이상 차이 날 때만이다(그러면 각
        /// 줄의 타임스탬프가 그만큼 이동된다). 아니면 0.
        case hello(skew: TimeInterval)
        case heartbeat(agentRunning: Bool)
        /// 세션 파일에 최근 줄이 있다: 지금 스캔할 만하다.
        case sessionFile
        /// 상태 파일의 전체 내용. 없어졌으면 nil.
        case stateFile(name: String, content: Data?)
        /// 팔로워 것이 아닌 출력: 이 연결은 쓸모없다.
        case failed
    }

    private struct Frame {
        let name: String
        let kind: String
        var remaining: Int
        /// 이 연결이 이미 갖고 있는 파일(다시 보낸 것), 또는 건너뛴 파일의 나머지.
        let discard: Bool
    }

    private let queue = DispatchQueue(label: "RemoteFollowerStream", qos: .utility)
    private let sink: RemoteSessionFollower.Sink
    private let accepts: @Sendable (String) -> Bool
    private let onEvent: @Sendable (Event) -> Void
    private var buffer = Data()
    /// 수신 중인 상태 파일.
    private var stateBody = Data()
    private var frame: Frame?
    private var files: [String: FileHandle] = [:]
    /// 이 연결이 첫 줄을 받은 파일들.
    private var known: Set<String> = []
    /// 각 파일의 끝나지 않은 마지막 줄.
    private var carries: [String: Data] = [:]
    /// 첫 줄을 받고 나머지를 기다리는 파일들.
    private var fresh: Set<String> = []
    /// 다음 바이트가 줄 중간에서 시작하는 파일들: 첫 줄바꿈까지 버린다.
    private var midLine: Set<String> = []
    private var skew: TimeInterval = 0
    private var agentRunning: Bool?
    private var stopped = false

    private static let maxFrame = 64 * 1024 * 1024
    private static let maxState = 256 * 1024
    private static let timestampPrefix = Data(#"{"timestamp":""#.utf8)
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    init(sink: RemoteSessionFollower.Sink, accepts: @escaping @Sendable (String) -> Bool,
         onEvent: @escaping @Sendable (Event) -> Void) {
        self.sink = sink
        self.accepts = accepts
        self.onEvent = onEvent
    }

    func receive(_ data: Data) {
        queue.async {
            guard !self.stopped else { return }
            self.buffer.append(data)
            self.drain()
        }
    }

    /// 파일을 닫는다. 이게 반환된 뒤에는 아무것도 쓰이지 않는다.
    func stop() {
        queue.sync {
            stopped = true
            files.values.forEach { try? $0.close() }
            files = [:]
            buffer = Data()
        }
    }

    private func drain() {
        while !stopped {
            if var current = frame {
                guard !buffer.isEmpty else { return }
                let count = min(current.remaining, buffer.count)
                let range = buffer.startIndex..<buffer.index(buffer.startIndex, offsetBy: count)
                if current.kind == "state" {
                    stateBody.append(buffer.subdata(in: range))
                } else if !current.discard {
                    append(buffer.subdata(in: range), to: current.name, history: current.kind != "data")
                }
                buffer.removeSubrange(range)
                current.remaining -= count
                frame = current.remaining == 0 ? nil : current
                if current.remaining == 0 { finished(current) }
                continue
            }
            guard let newline = buffer.firstIndex(of: 0x0A) else {
                // 우리 줄이 아니고 끝도 보이지 않는다.
                if buffer.count > 8192 { fail() }
                return
            }
            let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(buffer.startIndex...newline)
            header(line)
        }
    }

    private func header(_ line: String) {
        let parts = line.split(separator: " ").map(String.init)
        switch parts.first {
        case "@C":
            guard parts.count == 3, let remote = TimeInterval(parts[2]) else { return fail() }
            let difference = Date().timeIntervalSince1970 - remote
            skew = abs(difference) >= 30 ? difference.rounded() : 0
            onEvent(.hello(skew: skew))
        case "@H":
            // 3초마다. 바뀐 것만 메인 스레드로 보낼 만하다.
            let running = parts.count > 1 && parts[1] == "1"
            if running != agentRunning {
                agentRunning = running
                onEvent(.heartbeat(agentRunning: running))
            }
        case "@S":
            guard parts.count == 3, let length = Int(parts[2]), (0...Self.maxState).contains(length),
                  Self.isStateName(parts[1]) else { return fail() }
            stateBody = Data()
            let next = Frame(name: parts[1], kind: "state", remaining: length, discard: false)
            if length == 0 { finished(next) } else { frame = next }
        case "@X":
            guard parts.count == 2, Self.isStateName(parts[1]) else { return fail() }
            onEvent(.stateFile(name: parts[1], content: nil))
        case "@F":
            guard parts.count == 4, let length = Int(parts[3]), (0...Self.maxFrame).contains(length),
                  Self.isFileName(parts[1]) else { return fail() }
            let name = parts[1], kind = parts[2]
            let unwanted = !accepts(name)
            var discard = false
            switch kind {
            case "meta":
                discard = known.contains(name)
                if !discard, !unwanted { open(name) }
            case "tail", "part":
                discard = !fresh.contains(name)
                if kind == "part", !discard { midLine.insert(name) }
            case "data":
                discard = !known.contains(name) || fresh.contains(name)
            default:
                return fail()
            }
            let next = Frame(name: name, kind: kind, remaining: length, discard: discard || unwanted)
            if length == 0 { finished(next) } else { frame = next }
        default:
            // 스크립트가 실행되기 전에 셸이 출력하는 그 밖의 것(배너, 프로파일의 echo).
            break
        }
    }

    private func finished(_ frame: Frame) {
        if frame.kind == "state" {
            onEvent(.stateFile(name: frame.name, content: stateBody))
            stateBody = Data()
            return
        }
        guard !frame.discard, frame.kind == "tail" || frame.kind == "part" else { return }
        fresh.remove(frame.name)
        onEvent(.sessionFile)
    }

    private static func isStateName(_ name: String) -> Bool {
        name.count <= 80 && name.hasSuffix(".json")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    /// 이름이 경로가 될 수 있다: 평범한 `.jsonl` 파일 이름만 통과한다.
    private static func isFileName(_ name: String) -> Bool {
        name.count <= 160 && name.hasSuffix(".jsonl") && !name.contains("..")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    private func open(_ name: String) {
        if case .files(let directory) = sink {
            let url = directory.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            files[name] = handle
        }
        known.insert(name)
        carries[name] = Data()
        fresh.insert(name)
    }

    private func append(_ data: Data, to name: String, history: Bool) {
        guard known.contains(name) else { return }
        var carry = carries[name] ?? Data()
        carry.append(data)
        if midLine.contains(name) {
            guard let newline = carry.firstIndex(of: 0x0A) else {
                carries[name] = Data()
                return
            }
            carry.removeSubrange(carry.startIndex...newline)
            midLine.remove(name)
        }
        guard let last = carry.lastIndex(of: 0x0A) else {
            carries[name] = carry
            return
        }
        let lines = carry.subdata(in: carry.startIndex..<carry.index(after: last))
        carries[name] = carry.subdata(in: carry.index(after: last)..<carry.endIndex)
        switch sink {
        case .files:
            try? files[name]?.write(contentsOf: skew == 0 ? lines : shifted(lines))
        case .lines(let receive):
            receive(name, lines, skew, history)
        }
    }

    /// 모든 레코드는 `{"timestamp":"…"` 로 시작한다. 이 Mac 의 시계로 옮겨진다.
    private func shifted(_ lines: Data) -> Data {
        var result = Data(capacity: lines.count)
        var start = lines.startIndex
        while start < lines.endIndex {
            let end = lines[start...].firstIndex(of: 0x0A).map { lines.index(after: $0) } ?? lines.endIndex
            let line = lines[start..<end]
            let prefix = Self.timestampPrefix
            if line.starts(with: prefix),
               let quote = line.dropFirst(prefix.count).prefix(40).firstIndex(of: UInt8(ascii: "\"")),
               let date = formatter.date(from: String(decoding: line[line.index(line.startIndex, offsetBy: prefix.count)..<quote], as: UTF8.self)) {
                result.append(prefix)
                result.append(Data(formatter.string(from: date.addingTimeInterval(skew)).utf8))
                result.append(line[quote...])
            } else {
                result.append(line)
            }
            start = end
        }
        return result
    }

    private func fail() {
        stopped = true
        buffer = Data()
        onEvent(.failed)
    }
}
