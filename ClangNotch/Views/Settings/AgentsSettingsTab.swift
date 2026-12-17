import AppKit
import SwiftUI

/// 추적할 코딩 에이전트와 노치에서 그 활동이 어떻게 보이는지. 공통 설정이 먼저, 그다음 에이전트마다 섹션 하나라서
/// 에이전트에 관한 것이 페이지 여기저기에 흩어지지 않는다.
struct AgentsSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var remote = RemoteClaudeManager.shared
    @ObservedObject private var remoteCodex = RemoteCodexManager.shared

    /// 에이전트마다 스위치 하나: 노치에 보이는 것과 세션 로그를 읽는 것은 함께 간다.
    private var claudeEnabled: Binding<Bool> { $settings.showSourceClaudeCode }
    private var codexEnabled: Binding<Bool> { $settings.showSourceCodex }

    var body: some View {
        Form {
            Section {
                Toggle(L("효과음", "Sounds"), isOn: $settings.notchSoundsEnabled)
                HStack(spacing: 8) {
                    Text(L("효과음 크기", "Sound volume"))
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    // 손을 놓으면 새 음량으로 완료음이 난다.
                    Slider(value: $settings.notchSoundsVolume, in: 0...1) { editing in
                        if !editing { NotchSounds.playDone() }
                    }
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
                .disabled(!settings.notchSoundsEnabled)
                Picker(L("답을 기다리면 다시 알림", "Remind while waiting"), selection: $settings.attentionReminderMinutes) {
                    Text(L("안 함", "Never")).tag(0)
                    Text(L("3분마다", "Every 3 min")).tag(3)
                    Text(L("5분마다", "Every 5 min")).tag(5)
                    Text(L("10분마다", "Every 10 min")).tag(10)
                }
                .disabled(!settings.notchSoundsEnabled)
                Toggle(L("화면이 잠겨 있으면 소리 끄기", "Mute while the screen is locked"), isOn: $settings.muteSoundsWhenLocked)
                    .disabled(!settings.notchSoundsEnabled)
                SettingToggle(L("사용량 추정", "Usage forecast"),
                              L("지금 속도로 쓰면 리셋 때 몇 %일지 예측",
                                "Predicts the % at reset at the current pace"),
                              isOn: $settings.usagePaceEnabled)
                SettingToggle(L("컨텍스트 막대 표시", "Show context bar"),
                              L("세션 화면 맨 위에 컨텍스트를 얼마나 썼는지 표시",
                                "How much context is used, atop the session view"),
                              isOn: $settings.showContextProgress)
                // Codex 승인도 포함하므로, Claude Code 아래에 있지 않다.
                Toggle(L("권한 대기 표시 (날개의 Needs OK)", "Show permission indicator (Needs OK on the wing)"), isOn: $settings.showPermissionIndicator)
                    .disabled(!claudeEnabled.wrappedValue && !codexEnabled.wrappedValue)
                SettingToggle(L("채팅 질문 감지", "Detect questions in chat"),
                              L("마지막 답이 질문으로 끝나면 확인 필요 드롭다운과 NEEDS YOU 카드에 표시.",
                                "Show a Needs reply dropdown and NEEDS YOU card when a reply ends with a question."),
                              isOn: $settings.detectChatQuestions)
                    .disabled(!claudeEnabled.wrappedValue && !codexEnabled.wrappedValue)
                SettingToggle(L("⌃⌥⌘J로 기다리는 세션 열기", "Open the waiting session with ⌃⌥⌘J"),
                              L("권한·질문을 기다리는 세션의 터미널로 이동. 누를 때마다 다음 세션",
                                "Brings up the terminal of a session waiting for permission or an answer; press again for the next"),
                              isOn: $settings.waitingSessionHotKey)
                    .onChange(of: settings.waitingSessionHotKey) { _, on in WaitingSessionHotKey.setEnabled(on) }
            } header: {
                Text(L("공통 · Claude Code · Codex", "Shared · Claude Code · Codex"))
            }

            Section {
                Toggle(L("사용", "Enabled"), isOn: claudeEnabled)
                Toggle(L("할 일 목록 표시 (Current Tasks 카드)", "Show todo list (Current Tasks card)"), isOn: $settings.showTodoList)
                    .disabled(!claudeEnabled.wrappedValue)
                // 터미널이 붙지 않은 백그라운드 세션(`claude --bg`)을 클릭하면 이 앱의 새 탭에서 `claude attach`.
                Picker(L("백그라운드 세션 열 곳", "Open background sessions in"), selection: $settings.backgroundSessionApp) {
                    ForEach(BackgroundSessionApp.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                .disabled(!claudeEnabled.wrappedValue)
                SettingToggle(L("백그라운드 셸 기다리기", "Wait on background shells"),
                              L("Claude가 백그라운드에서 돌리는 셸, Monitor가 끝날 때까지 완료를 미루고 날개에 Shell로 표시",
                                "Done waits for the shells and Monitors Claude runs in the background; the wing shows Shell meanwhile"),
                              isOn: $settings.showClaudeBackgroundShells)
                    .disabled(!claudeEnabled.wrappedValue)
                ShellWaitTimeRow(settings: settings)
                    .disabled(!claudeEnabled.wrappedValue || !settings.showClaudeBackgroundShells)
                SettingToggle(L("사용량 한도 추적", "Enable usage quota tracking"),
                              L("Claude Code 로그인 정보로 5시간, 주간 한도 확인. 키체인 확인 창이 한 번 뜰 수 있음",
                                "Checks the 5-hour and weekly limits with Claude Code's sign-in. Keychain may ask once"),
                              isOn: $settings.enableClaudeUsage)
                ClaudeUsageSettingsView()
                    .disabled(!settings.enableClaudeUsage)
                Toggle(L("플랜 표시 (사용량 카드)", "Show plan (usage card)"), isOn: $settings.showClaudePlan)
                    .disabled(!claudeEnabled.wrappedValue || !settings.enableClaudeUsage)
                SettingToggle(L("SSH 원격 세션", "Remote sessions over SSH"),
                              L("SSH로 접속되는 다른 컴퓨터에서 도는 Claude Code 세션도 이 노치에 표시",
                                "Also shows Claude Code sessions running on other computers you reach over SSH"),
                              isOn: $settings.remoteClaudeEnabled)
                    .disabled(!claudeEnabled.wrappedValue)
                    .onChange(of: settings.remoteClaudeEnabled) { remote.sync() }
                if settings.remoteClaudeEnabled {
                    RemoteHostsEditor(
                        hosts: $settings.remoteClaudeHosts, statuses: remote.statuses,
                        details: [
                            L("리눅스, 맥 컴퓨터: 그 컴퓨터의 ~/.claude에 훅 스크립트(clangnotch-hook.sh)를 넣고 settings.json에 훅 항목을 추가함. 원래 파일은 settings.json.clangnotch-bak으로 남음. 작업 중·질문·권한 대기·완료를 모두 표시함. 선택지가 있는 질문은 노치에서 바로 답할 수 있음",
                              "Linux and macOS: puts a hook script (clangnotch-hook.sh) in that computer's ~/.claude and adds hook entries to settings.json. The original is kept as settings.json.clangnotch-bak. Working, questions, approvals and Done all show, and a question with options can be answered from the notch"),
                            L("윈도우 컴퓨터(또는 curl·jq가 없어 훅을 못 넣는 컴퓨터): 아무것도 설치하지 않고 Claude Code가 남기는 대화 기록과 세션 상태만 읽어 옴. 질문과 권한 대기는 기다린다는 것만 표시하고 내용은 표시할 수 없음",
                              "Windows (or a computer without curl and jq, where the hooks can't go): installs nothing and only reads the transcripts and session state Claude Code writes. A question or an approval shows only as waiting, without its text"),
                            L("어느 환경인지는 연결할 때 확인해 상태에 표시함",
                              "The kind of computer is checked when connecting and shown in the state"),
                            L("이 Mac이 켜져 있는 동안 SSH 연결 하나를 열어 둠",
                              "One SSH connection stays open while this Mac is on"),
                        ],
                        sync: { remote.sync(asking: $0) }, reconnect: remote.reconnect)
                        .disabled(!claudeEnabled.wrappedValue)
                }
            } header: {
                Text("Claude Code")
            }

            Section {
                Toggle(L("사용", "Enabled"), isOn: codexEnabled)
                SettingToggle(L("사용량 한도 표시", "Show usage limits"),
                              L("Codex의 5시간·주간 한도를 사용량 카드에 표시. 세션 기록과 이 맥의 Codex에서 읽으며 따로 로그인 없음",
                                "Shows Codex's 5-hour and weekly limits, read from its session logs and the Codex on this Mac. No extra sign-in"),
                              isOn: $settings.showCodexUsage)
                    .disabled(!codexEnabled.wrappedValue)
                    .onChange(of: settings.showCodexUsage) { _, on in if on { CodexManager.shared.refresh() } }
                CodexAccountStatus()
                Toggle(L("플랜 표시 (사용량 카드)", "Show plan (usage card)"), isOn: $settings.showCodexPlan)
                    .disabled(!codexEnabled.wrappedValue || !settings.showCodexUsage)
                SettingToggle(L("SSH 원격 세션", "Remote sessions over SSH"),
                              L("SSH로 접속되는 다른 컴퓨터에서 도는 Codex 세션도 이 노치에 표시",
                                "Also shows Codex sessions running on other computers you reach over SSH"),
                              isOn: $settings.remoteCodexEnabled)
                    .disabled(!codexEnabled.wrappedValue)
                    .onChange(of: settings.remoteCodexEnabled) { remoteCodex.sync() }
                    .onChange(of: settings.showSourceCodex) { remoteCodex.apply() }
                if settings.remoteCodexEnabled {
                    RemoteHostsEditor(
                        hosts: $settings.remoteCodexHosts, statuses: remoteCodex.statuses,
                        details: [
                            L("리눅스, 맥, 윈도우 컴퓨터. 그 컴퓨터에는 아무것도 설치하거나 바꾸지 않고 Codex가 남기는 세션 기록만 읽어 옴",
                              "Linux, macOS and Windows. Installs and changes nothing there, only reads the session logs Codex writes"),
                            L("작업 중·질문·완료가 표시됨. 권한 요청 알림과 노치에서 답하기는 안 됨",
                              "Working, questions and Done show. No approval requests or answering from the notch"),
                            L("어느 환경인지는 연결할 때 확인함",
                              "The kind of computer is checked when connecting"),
                            L("이 Mac이 켜져 있는 동안 SSH 연결 하나를 열어 둠",
                              "One SSH connection stays open while this Mac is on"),
                        ],
                        sync: { remoteCodex.sync(asking: $0) }, reconnect: remoteCodex.reconnect)
                        .disabled(!codexEnabled.wrappedValue)
                }
            } header: {
                Text("Codex")
            }

            Section {
                SettingToggle(L("위험 표시가 떠도 허용", "Allow despite a danger sign"),
                              L("받은 스크립트 실행, 관리자 권한(sudo), 비밀 정보 접근 같은 위험 표시가 떠도 노치에서 허용할 수 있음. 항상 허용은 여전히 막힘.",
                                "Allow from the notch even when it flags a downloaded script, administrator rights (sudo) or secrets. Always allow stays blocked."),
                              isOn: $settings.permissionAllowFlagged)
                SettingToggle(L("긴 명령도 펼치지 않고 허용", "Allow long commands without opening them"),
                              L("3줄이나 180자를 넘는 명령을 전체 보기로 끝까지 보지 않아도 허용할 수 있음.",
                                "Allow a command longer than 3 lines or 180 characters without reading it to the end in Show all."),
                              isOn: $settings.permissionAllowUnread)
            } header: {
                Text(L("보안: 노치에서 허용", "Security: allowing from the notch"))
            } footer: {
                Text(L("기본 노치 동작은 위험해 보이거나 다 보이지 않는 명령은 다 읽은 뒤에 허용, 또는 터미널에서 허용하게 됩니다. 설정을 허용한 뒤 발생하는 명령의 결과는 사용자 책임입니다.",
                       "By default the notch allows a command that looks dangerous or doesn't show in full only once it has been read, or in the terminal. What a command does after you turn these on is your own responsibility."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

/// 에이전트의 "SSH 원격 세션" 스위치 아래에 펼쳐지는 것: 호스트들(각각 연결 상태, 다시 연결, 삭제), 호스트를 추가하는
/// 입력란(`user@address`, 또는 `~/.ssh/config` 에서 선택), 그리고 연결하면 무슨 일이 일어나는지에 대한 풀이. 목록은
/// 설정에 쉼표로 구분한 문자열로 저장된다.
private struct RemoteHostsEditor: View {
    @Binding var hosts: String
    let statuses: [String: String]
    /// 이 에이전트의 원격이 하는 일, 한 줄씩.
    let details: [String]
    /// 목록이 바뀌었다. 인자는 방금 추가한 호스트로, 질문을 할 수 있다.
    let sync: (String?) -> Void
    let reconnect: (String) -> Void

    @State private var draft = ""

    private var list: [String] { SSHHost.list(hosts) }

    private func add(_ host: String) {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !list.contains(host) else { return }
        hosts = (list + [host]).joined(separator: ", ")
        draft = ""
        sync(host)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("호스트", "Hosts"))
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(list, id: \.self) { host in
                HStack(spacing: 8) {
                    Text(host).font(.callout.monospaced())
                    Spacer()
                    Text(statuses[host] ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                    Button { reconnect(host) } label: { Image(systemName: "arrow.clockwise") }
                        .help(L("다시 연결 (처음 보는 호스트 확인과 비밀번호를 물을 수 있음)", "Reconnect (may ask to confirm a new host, or for a password)"))
                    Button {
                        hosts = list.filter { $0 != host }.joined(separator: ", ")
                        sync(nil)
                    } label: { Image(systemName: "minus.circle") }
                        .help(L("목록에서 빼기", "Remove from the list"))
                }
                .buttonStyle(.borderless)
            }
            // 자기 제목 아래의 테두리 있는 입력란: 폼에서 테두리가 없으면 플레이스홀더가 회색 글자 한 줄로 읽혀서 어디에
            // 입력하는지 아무도 몰랐다.
            Text(L("호스트 추가", "Add a host"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            HStack {
                TextField("", text: $draft, prompt: Text(L("사용자@주소  (예: me@192.168.0.10)", "user@address  (e.g. me@192.168.0.10)")))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { add(draft) }
                let aliases = SSHHost.configAliases.filter { !list.contains($0) }
                if !aliases.isEmpty {
                    Menu(L("SSH 설정에서", "From SSH config")) {
                        ForEach(aliases, id: \.self) { alias in Button(alias) { add(alias) } }
                    }
                    .fixedSize()
                }
                Button(L("추가", "Add")) { add(draft) }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(L("동작 방식", "How it works"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(details + [
                    L("주소: 사용자@주소 (포트가 22가 아니면 사용자@주소:포트), 또는 ~/.ssh/config에 만들어 둔 별칭",
                      "Address: user@address (user@address:port if the port isn't 22), or an alias from ~/.ssh/config"),
                    L("처음 연결하는 컴퓨터면 신뢰할지 묻고, 키로 로그인이 안 되면 비밀번호를 물음",
                      "A computer seen for the first time is confirmed once, and the password is asked when key login doesn't work"),
                ], id: \.self) { line in
                    Text(line)
                }
            }
            .font(.caption2)
            .foregroundColor(.secondary.opacity(0.8))
        }
    }
}

/// Codex 묶음의 계정 줄, "Claude Code 계정"의 짝: Codex 자신의 로그인 파일이 있는지. 있는지만 확인한다.
/// 사용량 자체는 세션 로그로 들어온다.
private struct CodexAccountStatus: View {
    private var detected: Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.codex/auth.json")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L("Codex 계정", "Codex Account"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                HStack(spacing: 4) {
                    Circle()
                        .fill(detected ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(detected ? L("감지됨", "Detected") : L("감지 안 됨", "Not detected"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Text(L("Codex가 이 Mac에 남긴 로그인 확인. 감지 안 되면 Codex에서 로그인", "Checks the sign-in Codex left on this Mac. Sign in with Codex if not detected"))
                .font(.caption2)
                .foregroundColor(.secondary.opacity(0.7))
        }
    }
}

/// 셸 기다리는 시간: 끝난 턴이 백그라운드 셸을 얼마나 기다리는지(`ShellWaitTime`). 직접 지정이면 분 입력칸이 나온다.
private struct ShellWaitTimeRow: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(L("셸 기다리는 시간", "Wait on shells"), selection: $settings.shellWaitMode) {
                Text(L("기본", "Default")).tag(ShellWaitTime.Mode.standard.rawValue)
                Text(L("직접 지정", "Custom")).tag(ShellWaitTime.Mode.custom.rawValue)
                Text(L("끝날 때까지", "Until they end")).tag(ShellWaitTime.Mode.untilEnd.rawValue)
            }
            if settings.shellWaitMode == ShellWaitTime.Mode.custom.rawValue {
                LabeledContent(L("기다리는 시간", "Wait")) {
                    HStack(alignment: .center, spacing: 6) {
                        let range = ShellWaitTime.minutesRange
                        TextField("", value: Binding(get: { settings.shellWaitMinutes },
                                                     set: { settings.shellWaitMinutes = min(range.upperBound, max(range.lowerBound, $0)) }),
                                  format: .number)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 46)
                        Text(L("분", "min"))
                            .foregroundColor(.secondary)
                        Stepper("", value: $settings.shellWaitMinutes, in: range)
                            .labelsHidden()
                    }
                }
            }
            Text(L("턴이 끝난 뒤 셸이 도는 동안 날개 표시, 완료 보류. 기본은 출력 없이 10분 또는 총 30분. 끝날 때까지는 상한 없음.",
                   "After a turn ends, the wing stays and Done waits while its shells run. Default: 10 min without output or 30 min in all. Until they end has no limit."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
