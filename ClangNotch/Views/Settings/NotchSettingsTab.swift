import AppKit
import SwiftUI

/// 노치 자체: 어떤 탭이 있는지, 어떤 순서인지, 어떻게 열리는지.
struct NotchSettingsTab: View {
    @ObservedObject var settings: AppSettings
    /// 연결된 디스플레이. "노치를 띄울 화면"용이며 디스플레이가 오가면 갱신된다.
    @State private var screens = NSScreen.screens

    /// "노치를 띄울 화면": 자동, 연결된 각 디스플레이, 그리고 지금 연결되지 않은 저장된 디스플레이 하나(선택기에 빈 선택지가
    /// 나오지 않게).
    private var displayPicker: some View {
        Picker(L("노치를 띄울 화면", "Display for the notch"), selection: $settings.notchDisplayUUID) {
            Text(L("자동 (맥북 노치 우선)", "Automatic (MacBook notch first)")).tag("")
            ForEach(screens, id: \.self) { screen in
                if let uuid = screen.displayUUID {
                    Text(screen.safeAreaInsets.top > 0
                         ? screen.localizedName + L(" · 내장", " · Built-in")
                         : screen.localizedName)
                        .tag(uuid)
                }
            }
            if !settings.notchDisplayUUID.isEmpty, !screens.contains(where: { $0.displayUUID == settings.notchDisplayUUID }) {
                Text(String(settings.notchDisplayUUID.prefix(8)) + L(" · 연결 안 됨", " · Not connected"))
                    .tag(settings.notchDisplayUUID)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
        }
        .onChange(of: settings.notchDisplayUUID) {
            NotificationCenter.default.post(name: .notchDisplayDidChange, object: nil)
        }
    }

    /// 드롭다운의 시간: 초를 입력하는 테두리 상자와 그 옆의 − / +. 입력한 값이 2…60 을 벗어나면 범위 안으로 되돌린다.
    /// 그룹 Form 에서 텍스트 필드가 든 단독 HStack 은 라벨 열이 되고 필드가 그 아래로 내려간다(사용자의 스크린샷,
    /// 2026-11-12). LabeledContent 는 가운데 정렬된 한 줄을 유지한다.
    private func foldRow(_ title: String, _ seconds: Binding<Int>, range: ClosedRange<Int> = 2...60) -> some View {
        LabeledContent(title) {
            HStack(alignment: .center, spacing: 6) {
                TextField("", value: Binding(get: { seconds.wrappedValue },
                                             set: { seconds.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }),
                          format: .number)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 46)
                Text(L("초", "s"))
                    .foregroundColor(.secondary)
                Stepper("", value: seconds, in: range)
                    .labelsHidden()
            }
        }
    }

    var body: some View {
        Form {
            Section {
                NotchAppearancePicker(selection: $settings.notchAppearance)
                if settings.notchAppearance == NotchAppearanceMode.wallpaper.rawValue {
                    WallpaperColorSource(settings: settings)
                }
                if NotchGlass.available {
                    Picker(L("바탕", "Surface"), selection: $settings.notchLiquidGlass) {
                        Text(L("리퀴드 글래스", "Liquid Glass")).tag(true)
                        Text(L("틴트", "Tint")).tag(false)
                    }
                    .pickerStyle(.segmented)
                    if settings.notchLiquidGlass {
                        Picker(L("재질", "Material"), selection: $settings.notchGlassMaterial) {
                            Text(L("간유리", "Frosted")).tag(NotchGlassMaterial.frosted.rawValue)
                            Text(L("맑은 유리", "Clear")).tag(NotchGlassMaterial.clear.rawValue)
                            Text(L("진한 유리", "Dark")).tag(NotchGlassMaterial.dark.rawValue)
                        }
                        .pickerStyle(.segmented)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(L("투명도", "Clarity"))
                                Spacer()
                                Text("\(Int((settings.notchGlassClarity * 100).rounded()))%")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Slider(value: $settings.notchGlassClarity, in: 0...1)
                        }
                        SettingToggle(L("위쪽 띠", "Top band"),
                                      L("열린 노치 위쪽을 노치 색으로 채움.", "Fills the top of the open notch with the notch colour."),
                                      isOn: $settings.notchGlassTopBand)
                    }
                }
            } header: {
                Text(L("노치 색", "Notch color"))
            }

            Section {
                NotchTabOrderView()
            } header: {
                Text(L("탭", "Tabs"))
            }

            Section {
                SettingToggle(L("노치앱으로 인해 가려진 메뉴바 아이콘 보이기", "Show menu bar icons the notch app covers"),
                              L("노치가 펼쳐져 가려지는 부분에 커서를 올리면, 배경이 옅어져 뒤의 메뉴바가 보이고 클릭할 수 있게 됩니다. 노치는 가운데를 클릭해야 펼쳐짐.",
                                "With the cursor on a part the widened notch covers, its background fades so the menu bar behind it shows and can be clicked. The notch opens with a click on its middle."),
                              isOn: $settings.wingStepAside)
                if settings.wingStepAside {
                    SettingToggle(L("툴팁 표시", "Show the tooltip"),
                                  L("날개가 비켜나 있는 동안 노치 아래에 \"가운데에 올려서 펼치기\"를 띄움",
                                    "While a wing is aside, \"Hover the middle to open\" shows under the notch"),
                                  isOn: $settings.wingOpenHint)
                        .padding(.leading, 20)
                }
                SettingToggle(L("열릴 때 햅틱", "Haptic on open"),
                              L("노치가 펼쳐질 때 트랙패드 햅틱", "Trackpad haptic when the notch opens"),
                              isOn: $settings.notchHapticsEnabled)
                SettingToggle(L("끝날 때 햅틱", "Haptic when done"),
                              L("세션이 작업을 끝내면 트랙패드 햅틱", "Trackpad haptic when a session finishes"),
                              isOn: $settings.doneHapticsEnabled)
                if settings.notchHapticsEnabled || settings.doneHapticsEnabled {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L("햅틱 세기", "Haptic strength"))
                            Spacer()
                            Text("\(settings.notchHapticStrength)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: Binding(get: { Double(settings.notchHapticStrength) },
                                              set: { settings.notchHapticStrength = Int($0.rounded()) }),
                               in: 1...8, step: 1)
                            .onChange(of: settings.notchHapticStrength) { _, strength in
                                TrackpadHaptics.tap(strength: strength)
                            }
                    }
                }
            } header: {
                Text(L("열기와 햅틱", "Opening and haptics"))
            }

            Section {
                foldRow(L("완료", "Done"), $settings.foldSecondsDone)
                foldRow(L("재생 중", "Now playing"), $settings.foldSecondsMedia)
                foldRow(L("에어팟", "AirPods"), $settings.foldSecondsAirPods)
                foldRow(L("에어팟 맥스·헤드셋, 뚜껑 닫힌 채 낀 에어팟", "AirPods Max, headsets, buds worn with the lid shut"),
                        $settings.foldSecondsHeadphones)
                foldRow(L("맥 배터리 부족", "Mac low battery"), $settings.foldSecondsMac)
                foldRow(L("테더링", "Tethering"), $settings.foldSecondsTether)
                Text(L("다 내려온 뒤부터 카운트 시작. 커서를 올려 두면 멈춤. 에어팟, 맥 드롭다운은 '자동으로 접기'를 켰을 때만(맥스, 헤드셋, 뚜껑 닫힌 채 낀 에어팟은 늘 접힘)",
                       "Counted from when it is all the way down. Paused while the cursor is on it. AirPods and Mac dropdowns only with their auto-fold on (Max, headsets and buds worn with the lid shut always fold)"))
                    .font(.caption).foregroundColor(.secondary)
            } header: {
                Text(L("드롭다운 머무는 시간", "How long dropdowns stay"))
            }

            Section {
                SettingToggle(L("전체 화면에서도 표시", "Show in full screen"),
                              L("전체 화면 앱 위에도 노치 유지", "Keeps the notch over full-screen apps"),
                              isOn: $settings.keepNotchInFullScreen)
                displayPicker
            } header: {
                Text(L("표시", "Visibility"))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

/// 설정 › 노치 › 노치 색: 그림 타일 넷, 각각 데스크톱 위의 작은 노치.
private struct NotchAppearancePicker: View {
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 14) {
            ForEach(NotchAppearanceMode.allCases, id: \.self) { mode in
                let selected = selection == mode.rawValue
                Button { selection = mode.rawValue } label: {
                    VStack(spacing: 6) {
                        NotchAppearanceTile(mode: mode)
                            .frame(width: 92, height: 60)
                            .padding(3)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                        Text(title(mode))
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .primary : .secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private func title(_ mode: NotchAppearanceMode) -> String {
        switch mode {
        case .wallpaper: return L("배경 따라", "Wallpaper")
        case .auto:      return L("자동", "Auto")
        case .light:     return L("라이트", "Light")
        case .dark:      return L("다크", "Dark")
        }
    }
}

/// 배경 따라의 색: 배경화면에서 읽거나, 스포이트로 화면에서 집는다.
private struct WallpaperColorSource: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var appearance = NotchAppearance.shared

    var body: some View {
        Picker(L("색 가져오기", "Colour from"), selection: $settings.notchWallpaperSource) {
            Text(L("바탕화면에서", "Wallpaper")).tag("wallpaper")
            Text(L("직접 지정", "Custom")).tag("custom")
        }
        .pickerStyle(.segmented)

        if settings.notchWallpaperSource == "custom" {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("스포이드", "Eyedropper"))
                    Text(L("화면 아무 곳이나 눌러 그 색을 노치에 칠함", "Click anywhere on screen to paint the notch that colour"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let color = NotchAppearance.color(hex: settings.notchCustomColor) {
                    Circle()
                        .fill(Color(nsColor: color))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
                        .frame(width: 20, height: 20)
                        .help(settings.notchCustomColor)
                }
                Button {
                    NSColorSampler().show { picked in
                        guard let picked else { return }
                        Task { @MainActor in settings.notchCustomColor = NotchAppearance.hex(picked) }
                    }
                } label: {
                    Label(L("색 찍기", "Pick"), systemImage: "eyedropper")
                }
            }
        } else if appearance.wallpaperUnreadable {
            Text(L("폴더로 바뀌는 바탕화면은 지금 사진을 알 수 없어 다크로 표시. 직접 지정 권장",
                   "A rotating wallpaper folder doesn't say which picture is showing, so the notch stays dark. Use Custom"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct NotchAppearanceTile: View {
    let mode: NotchAppearanceMode

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack {
            switch mode {
            case .wallpaper:
                scene(desktop: [Color(red: 0.95, green: 0.55, blue: 0.35), Color(red: 0.45, green: 0.25, blue: 0.6)],
                      surface: Color(red: 0.93, green: 0.58, blue: 0.42), ink: .black)
            case .auto:
                scene(desktop: desktop, surface: Color(white: 0.96), ink: .black)
                scene(desktop: desktop, surface: .black, ink: .white)
                    .mask(DiagonalHalf())
            case .light:
                scene(desktop: desktop, surface: Color(white: 0.96), ink: .black)
            case .dark:
                scene(desktop: desktop, surface: .black, ink: .white)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private var desktop: [Color] {
        [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)]
    }

    /// 위쪽 가장자리에 열린 노치가 매달린 데스크톱, 그 안에 두 줄의 글자.
    private func scene(desktop: [Color], surface: Color, ink: Color) -> some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: desktop, startPoint: .topLeading, endPoint: .bottomTrailing)
            UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8, style: .continuous)
                .fill(surface)
                .frame(width: 64, height: 36)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(ink.opacity(0.85)).frame(width: 30, height: 4)
                        Capsule().fill(ink.opacity(0.4)).frame(width: 44, height: 4)
                        Capsule().fill(ink.opacity(0.4)).frame(width: 22, height: 4)
                    }
                    .padding(.top, 9)
                    .padding(.leading, 8)
                }
        }
    }
}

/// 타일의 오른쪽 아래 삼각형. 자동의 반은 밝고 반은 어두운 타일용.
private struct DiagonalHalf: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.maxX * 0.62, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.maxX * 0.38, y: rect.maxY))
            p.closeSubpath()
        }
    }
}
