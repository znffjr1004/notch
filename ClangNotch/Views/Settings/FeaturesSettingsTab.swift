import AppKit
import SwiftUI

/// 노치 탭 뒤에 있는 유틸리티 기능.
struct FeaturesSettingsTab: View {
    @ObservedObject var settings: AppSettings
    /// 아래 세 스위치가 필요로 하는 손쉬운 사용 허용 여부를 담는다.
    @ObservedObject private var keyboardLock = KeyboardLockManager.shared

    @State private var audioCaptureGranted = AudioCapturePermission.isGranted

    /// 캡션은 스위치가 필요로 하는 권한이 없을 때만 그 권한이 무엇인지 알려 준다 (사용자, 2026-11-15).
    private var needsAccessibility: String {
        keyboardLock.hasAccessibilityPermission ? "" : L(". 손쉬운 사용 권한 필요", ". Needs Accessibility")
    }
    private var needsAudioCapture: String {
        audioCaptureGranted ? "" : L(". 오디오 캡처 권한 필요", ". Needs audio-capture permission")
    }

    /// 손쉬운 사용이 필요한 스위치를 켜면 곧바로 권한을 요청한다.
    private func askForAccessibility(_ on: Bool) {
        guard on, !keyboardLock.hasAccessibilityPermission else { return }
        keyboardLock.requestPermission()
    }

    var body: some View {
        Form {
            Section {
                SettingToggle(L("앱별 볼륨 믹서", "Per-app volume mixer"),
                              L("앱마다 소리 크기 조절", "Volume per app") + needsAudioCapture,
                              isOn: $settings.enableAudioMixer)
                    .onChange(of: settings.enableAudioMixer) { _, on in
                        if on { AudioMixerManager.shared.start() } else { AudioMixerManager.shared.stop() }
                    }
                SettingToggle(L("배터리 잔량", "Battery levels"),
                              L("Mac·블루투스 기기·iPhone의 배터리", "The Mac, Bluetooth accessories and iPhone"),
                              isOn: $settings.enableBattery)
                    .onChange(of: settings.enableBattery) { _, on in
                        if on { BatteryManager.shared.startMonitoring() } else { BatteryManager.shared.stopMonitoring() }
                    }
                if !keyboardLock.hasAccessibilityPermission
                    && (settings.enableKeyboardLock || settings.centerSystemBanners || settings.enableSoftwareVolume) {
                    AccessibilityMissingRow(permission: keyboardLock)
                }
                SettingToggle(L("키보드 잠금", "Keyboard lock"),
                              L("키보드 입력 잠금", "Locks keyboard input") + needsAccessibility,
                              isOn: $settings.enableKeyboardLock)
                    .onChange(of: settings.enableKeyboardLock) { _, on in askForAccessibility(on) }
            } header: {
                Text(L("노치 탭", "Notch tabs"))
            }

            // 조절창: 볼륨·밝기 HUD 와 거기에 딸린 것.
            Section {
                SettingToggle(L("볼륨·밝기 표시 바꾸기", "Replace volume and brightness HUD"),
                              L("macOS 볼륨·밝기 표시 대신 메뉴 막대 아래 조절창 사용. 에어팟이나 맥스에서 크라운·제스처로 바꾼 소리는 macOS 표시도 함께 뜸",
                                "A HUD under the menu bar instead of macOS's volume and brightness display. Volume changed on AirPods or AirPods Max (crown, gestures) still shows macOS's display too") + needsAccessibility,
                              isOn: $settings.centerSystemBanners)
                    .onChange(of: settings.centerSystemBanners) { _, on in
                        SystemBannerCenterer.shared.syncWithSettings()
                        askForAccessibility(on)
                    }
                // HUD 스위치가 키를 가로챌 때만 의미가 있다: 그 아래에 들여써서 보여 준다.
                if settings.centerSystemBanners {
                    Picker(L("조절창 위치", "HUD position"), selection: $settings.osdPosition) {
                        Text(L("왼쪽", "Left")).tag("left")
                        Text(L("가운데", "Center")).tag("center")
                        Text(L("오른쪽", "Right")).tag("right")
                    }
                    .pickerStyle(.segmented)
                    .padding(.leading, 20)
                    SettingToggle(L("밝기 키는 다른 앱에 넘기기", "Leave brightness keys to other apps"),
                                  L("MonitorControl·Lunar·BetterDisplay로 외부 모니터 밝기까지 조절할 때 켜기. 외부 모니터가 연결돼 있을 때만 넘김",
                                    "On when MonitorControl, Lunar or BetterDisplay sets external displays too. Only while an external display is connected"),
                                  isOn: $settings.passBrightnessKeys)
                        .padding(.leading, 20)
                    if settings.passBrightnessKeys {
                        SettingToggle(L("밝기 조절창 보이기", "Show the brightness HUD"),
                                      L("끄면 그 앱의 표시만 뜸", "Off, only that app's display shows"),
                                      isOn: $settings.showPassedBrightnessHUD)
                            .padding(.leading, 40)
                    }
                }
                // 자체 스위치: HUD 스위치가 꺼져 있어도 볼륨 키 탭을 계속 유지한다.
                SettingToggle(L("볼륨 조절 안 되는 모니터 소리 줄이기", "Volume for monitors without volume control"),
                              L("HDMI·DisplayPort 스피커로 가는 소리를 가로채 줄여서 다시 재생",
                                "Intercepts sound headed to HDMI or DisplayPort speakers and replays it quieter") + needsAccessibility,
                              isOn: $settings.enableSoftwareVolume)
                    .onChange(of: settings.enableSoftwareVolume) { _, on in
                        SoftwareVolume.shared.syncWithSettings()
                        askForAccessibility(on)
                    }
                if settings.enableSoftwareVolume {
                    SoftwareVolumeExcludedApps(settings: settings)
                }
            } header: {
                Text(L("조절창", "HUD"))
            }
            // 에어팟 드롭다운: 노치 아래로 내려오는 카드의 모든 스위치. 이제 여럿이라서 위의 기능들과 따로 둔다 (2026-11-12).
            Section {
                SettingToggle(L("에어팟 연결 알림", "AirPods connection dropdown"),
                              L("에어팟이나 블루투스 헤드셋을 연결하면 노치 아래에 이름과 잔량 표시. 배터리 잔량이 켜져 있어야 함",
                                "Name and battery under the notch when AirPods or a Bluetooth headset connect. Needs Battery levels"),
                              isOn: $settings.enableAirPodsDropdown)
                    .disabled(!settings.enableBattery)
                // 카드가 켜져 있을 때만 의미가 있다: 그 아래에 들여써서 보여 준다.
                if settings.enableAirPodsDropdown {
                    SettingToggle(L("에어팟 연결 알림 자동으로 접기", "Fold the AirPods dropdown by itself"),
                                  L("\(settings.foldSecondsAirPods)초 뒤 저절로 접음. (에어팟 맥스, 블루투스 헤드셋, 뚜껑 닫힌 채 낀 에어팟은 \(settings.foldSecondsHeadphones)초 뒤 접힘). (시간은 설정 › 노치)",
                                    "Folds after \(settings.foldSecondsAirPods) seconds. (AirPods Max, Bluetooth headsets and buds worn with the lid shut fold after \(settings.foldSecondsHeadphones) seconds). (Times in Settings › Notch)"),
                                  isOn: $settings.airPodsDropdownAutoHide)
                        .padding(.leading, 20)
                        .disabled(!settings.enableBattery)
                }
                SettingToggle(L("에어팟·헤드셋 배터리 부족 시 드롭다운", "Dropdown when AirPods or a headset run low"),
                              L("에어팟, 에어팟 맥스, 헤드셋이 20%, 10%가 되면 한 번씩. 30% 이상으로 충전될 때까지 다시 안 뜸",
                                "Once at 20% and once at 10% for AirPods, AirPods Max and headsets. Not again until charged back to 30%"),
                              isOn: $settings.airPodsLowBatteryDropdown)
                    .disabled(!settings.enableBattery)
                if settings.airPodsLowBatteryDropdown {
                    SettingToggle(L("알림센터로 보내기", "Send to Notification Center"),
                                  L("끄면 이 기기들은 알림센터 알림 없이 드롭다운만", "Off, these devices get only the dropdown, nothing in Notification Center"),
                                  isOn: $settings.airPodsLowBatteryNotification)
                        .padding(.leading, 20)
                        .disabled(!settings.enableBattery)
                }
                SettingToggle(L("맥 배터리 부족 시 드롭다운", "Dropdown when this Mac runs low"),
                              L("이 맥의 모델 그림으로 20%, 10%가 되면 한 번씩. 충전 중엔 안 뜸",
                                "Drawn as this Mac's model, once at 20% and once at 10%. Not while charging"),
                              isOn: $settings.macLowBatteryDropdown)
                    .disabled(!settings.enableBattery)
                if settings.macLowBatteryDropdown {
                    SettingToggle(L("맥 배터리 부족 드롭다운 자동으로 접기", "Fold this Mac's dropdown by itself"),
                                  L("\(settings.foldSecondsMac)초 뒤 저절로 접음. (시간은 설정 › 노치)",
                                    "Folds after \(settings.foldSecondsMac) seconds. (Time in Settings › Notch)"),
                                  isOn: $settings.macLowBatteryAutoHide)
                        .padding(.leading, 20)
                        .disabled(!settings.enableBattery)
                }
            } header: {
                Text(L("에어팟 드롭다운", "AirPods dropdown"))
            }
            Section {
                SettingToggle(L("지금 재생 표시", "Show what's playing"),
                              L("음악·영상이 재생되면 닫힌 노치 왼쪽에 앨범 그림, 오른쪽에 음파. 에이전트가 일하거나 테더링 중이면 오른쪽 끝에 작은 음파만. MacOS의 '지금 재생'을 읽음",
                                "While music or a video plays, the closed notch shows its artwork on the left and bars on the right. While the agents work or you tether, just small bars at the right edge. Reads macOS's Now Playing"),
                              isOn: $settings.enableNowPlaying)
                    .onChange(of: settings.enableNowPlaying) { NowPlayingMonitor.shared.sync() }
                if settings.enableNowPlaying {
                    SettingToggle(L("재생 시작 시 드롭다운", "Dropdown when something starts playing"),
                                  L("재생이 시작되거나 곡이 바뀌면 노치 아래에 플레이어 드롭다운. \(settings.foldSecondsMedia)초 뒤 접힘(시간은 설정 › 노치). 같은 앱에서 곡을 넘기면 매번. 그 앱이 맨 앞이면 드롭다운이 내려오지 않음.",
                                    "A player dropdown under the notch when something starts playing or the track changes. Folds after \(settings.foldSecondsMedia) seconds (time in Settings › Notch). Every track within the same app. It doesn't come down while its app is in front."),
                                  isOn: $settings.enableNowPlayingDropdown)
                        .padding(.leading, 20)
                    SettingToggle(L("소리에 맞춰 음파 움직이기", "Move the bars with the sound"),
                                  L("재생 중인 앱의 소리를 읽어 음파를 움직임", "Reads the sound of the app that plays to move the bars")
                                    + needsAudioCapture + L(". 소리를 녹음하거나 저장하지 않음.", ". Nothing is recorded or saved."),
                                  isOn: $settings.enableNowPlayingLevels)
                        .padding(.leading, 20)
                        .onChange(of: settings.enableNowPlayingLevels) {
                            NowPlayingLevels.shared.follow(NowPlayingMonitor.shared.nowPlaying)
                        }
                    SettingToggle(L("에이전트가 일할 때도 작은 음파 표시", "Small bars while the agents work"),
                                  L("에이전트가 일하거나 테더링 중이면 날개 오른쪽 끝에 작은 음파를 표시.",
                                    "While the agents work or you tether, small bars show at the right wing's edge."),
                                  isOn: $settings.nowPlayingMiniWhileWorking)
                        .padding(.leading, 20)
                    Picker(L("멈추면 날개 숨기기", "When it stops, hide the wings"), selection: $settings.nowPlayingHideAfterStop) {
                        Text(L("바로", "At once")).tag("now")
                        Text(L("잠시 뒤 (1.5초)", "After a moment (1.5 s)")).tag("later")
                    }
                    .pickerStyle(.segmented)
                    .padding(.leading, 20)
                }
            } header: {
                Text(L("미디어", "Media"))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        // 권한을 준 채 시스템 설정에서 돌아오면: 안내가 사라진다.
        .onAppear { audioCaptureGranted = AudioCapturePermission.isGranted }
    }
}

/// 권한 안내 줄: 키보드 잠금, 볼륨·밝기 표시 바꾸기, 모니터 소리 줄이기는 손쉬운 사용 권한이 없으면 아무 일도 하지
/// 않는다. 서명이 바뀐 뒤(개발 빌드를 릴리스로 바꾼 경우) 옛 항목이 시스템 설정에 켜진 것으로 보이면서도 효력이 없을 수
/// 있어서, 삭제 후 다시 추가하라는 안내가 있다.
private struct AccessibilityMissingRow: View {
    @ObservedObject var permission: KeyboardLockManager

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("손쉬운 사용 권한이 없어 아래 키보드 잠금·볼륨·밝기 표시 바꾸기·모니터 소리 줄이기가 동작하지 않습니다",
                       "Without Accessibility, Keyboard lock, the volume and brightness HUD and monitor volume below do nothing"))
                Text(L("이미 켜져 있는데도 이 줄이 보이면 목록에서 ClangNotch를 −로 지우고 다시 추가",
                       "If ClangNotch is already on there, remove it with − and add it again"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(L("권한 열기…", "Open Settings…")) {
                permission.requestPermission()
                if !permission.hasAccessibilityPermission { permission.openAccessibilitySettings() }
            }
        }
        // 권한을 준 채 시스템 설정에서 돌아오면: 행이 사라진다.
        .onAppear { permission.refreshPermissionStatus() }
    }
}

/// "볼륨 조절 안 되는 모니터 소리 줄이기"가 건드리지 않는 앱들로, 자기 소리 경로를 유지한다(예: 자체 오디오를 건너뛰는
/// 화면 공유). 번들 ID 로 저장한다.
private struct SoftwareVolumeExcludedApps: View {
    @ObservedObject var settings: AppSettings

    private var bundleIDs: [String] {
        settings.softwareVolumeExcludedApps.split(separator: "\n").map(String.init)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("제외할 앱", "Apps left out"))
            Text(L("가로채지 않아 볼륨 키로 안 줄어듦. 화면 공유에 다른 사람 소리가 섞이는 앱(디스코드 등)",
                   "Not intercepted, so the volume keys don't turn them down. Apps whose screen share picks up other people's voices (Discord, …)"))
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(bundleIDs, id: \.self) { id in
                HStack(spacing: 8) {
                    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    if let url {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                            .resizable()
                            .frame(width: 18, height: 18)
                    }
                    Text(url.map { FileManager.default.displayName(atPath: $0.path) } ?? id)
                    Spacer()
                    Button {
                        set(bundleIDs.filter { $0 != id })
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button(L("앱 추가…", "Add App…"), action: add)
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let added = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        set(bundleIDs + added.filter { !bundleIDs.contains($0) })
    }

    private func set(_ ids: [String]) {
        settings.softwareVolumeExcludedApps = ids.joined(separator: "\n")
        SoftwareVolume.shared.apply()
    }
}
