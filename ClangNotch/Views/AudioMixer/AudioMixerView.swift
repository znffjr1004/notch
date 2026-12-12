import SwiftUI

struct AudioMixerView: View {
    @ObservedObject var manager: AudioMixerManager

    private let pending = Color(red: 1.0, green: 0.78, blue: 0.3)

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 8) {
                if let holder = manager.micHolder { micWarningBanner(holder) }
                if manager.apps.isEmpty {
                    Text(L("소리를 내는 앱 없음", "No apps playing audio"))
                        .font(.system(size: 12))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, 20)
                } else {
                    // 앱마다 줄 하나, 한 상자 안에서 이름 위치부터 가는 선으로 나눈다(업스트림 66e300f).
                    VStack(spacing: 0) {
                        ForEach(Array(manager.apps.enumerated()), id: \.element.id) { index, app in
                            if index > 0 {
                                Rectangle()
                                    .fill(NotchPalette.ink.opacity(0.08))
                                    .frame(height: 0.5)
                                    .padding(.leading, AppVolumeRow.nameInset)
                            }
                            AppVolumeRow(app: app, manager: manager)
                        }
                    }
                    .notchCard(cornerRadius: 8)
                    .padding(.horizontal, 4)
                }
            }
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 앱이 마이크를 쓰고 *그리고* 출력이 블루투스일 때만 보인다. 탭한 앱의 볼륨을 낮추면
    /// 통화가 끊길 수 있다. 경고만 하고 잠그지는 않는다. 결정은 사용자가 한다.
    private func micWarningBanner(_ app: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.fill")
                .font(.system(size: 12))
                .foregroundColor(pending)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("\(app) 마이크 사용 중", "\(app) is using the mic"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.9))
                Text(L("블루투스로 볼륨 줄이면 통화가 끊길 수 있어요", "Lowering volume over Bluetooth can drop the call"))
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
            }
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(pending.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8).stroke(pending.opacity(0.3), lineWidth: 1)
        )
        .padding(.horizontal, 4)
    }
}

/// 앱 한 줄: 아이콘과 이름, 왼쪽부터 채워지는 넓은 막대, 그 뒤의 값(업스트림 b6f79ae). 게인은 손을 뗄 때
/// 적용된다. 막대 왼쪽 끝 스피커를 누르면 0 이 되고, 다음 누름에 원래 값으로 돌아온다.
private struct AppVolumeRow: View {
    let app: AudioApp
    let manager: AudioMixerManager
    @State private var gain: Float
    /// 스피커 누름이 0 으로 만든 값. 다음 누름이 되돌린다.
    @State private var beforeMute: Float?

    /// 이름이 시작하는 위치: 줄 여백 14, 아이콘 26, 그 뒤 간격 12.
    static let nameInset: CGFloat = 14 + 26 + 12

    init(app: AudioApp, manager: AudioMixerManager) {
        self.app = app
        self.manager = manager
        _gain = State(initialValue: app.gain)
    }

    var body: some View {
        HStack(spacing: 12) {
            icon
            Text(app.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(NotchPalette.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 112, alignment: .leading)
            track
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text("\(Int((gain * 100).rounded()))")
                    .font(.system(size: 17, weight: .bold))
                Text("%")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.68))
            }
            .monospacedDigit()
            .foregroundColor(NotchPalette.ink)
            .frame(width: 48, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // 외부 갱신을 반영한다(앱 목록을 다시 조회해도 모델 게인이 우선한다).
        .onChange(of: app.gain) { _, newValue in
            if abs(newValue - gain) > 0.001 { gain = newValue }
        }
        .accessibilityElement()
        .accessibilityLabel(app.name)
        .accessibilityValue("\(Int(gain * 100))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: gain = min(1, gain + 0.05)
            case .decrement: gain = max(0, gain - 0.05)
            @unknown default: return
            }
            beforeMute = nil
            manager.setGain(gain, for: app)
        }
    }

    @ViewBuilder
    private var icon: some View {
        let size: CGFloat = 26
        if let image = app.icon {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: "waveform")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(NotchPalette.ink)
                .frame(width: size, height: size)
                .background(NotchPalette.ink.opacity(0.11), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    private var track: some View {
        GeometryReader { geometry in
            let fill = max(40, (geometry.size.width - 6) * CGFloat(gain))
            ZStack(alignment: .leading) {
                Capsule().fill(NotchPalette.inkInverse.opacity(0.45))
                    .overlay(Capsule().strokeBorder(NotchPalette.ink.opacity(0.14), lineWidth: 0.5))
                HStack(spacing: 0) {
                    Image(systemName: gain < 0.01 ? "speaker.slash.fill" : gain < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(NotchPalette.inkInverse.opacity(0.9))
                    Spacer(minLength: 0)
                    Capsule().fill(NotchPalette.inkInverse.opacity(0.25)).frame(width: 3, height: 12)
                }
                .padding(.leading, 10)
                .padding(.trailing, 7)
                .frame(width: fill)
                .frame(maxHeight: .infinity)
                .background(NotchPalette.ink.opacity(0.94), in: Capsule())
                .padding(3)
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !VolumeRowMath.pressesSpeaker(startX: value.startLocation.x, movedX: value.translation.width)
                        else { return }
                        gain = VolumeRowMath.gain(atX: value.location.x, width: geometry.size.width)
                    }
                    .onEnded { value in
                        if VolumeRowMath.pressesSpeaker(startX: value.startLocation.x, movedX: value.translation.width) {
                            (gain, beforeMute) = VolumeRowMath.muteToggled(gain: gain, before: beforeMute)
                        } else {
                            beforeMute = nil
                        }
                        manager.setGain(gain, for: app)
                    }
            )
        }
        .frame(height: 28)
    }
}

/// 볼륨 줄 막대의 계산(업스트림 b6f79ae 의 `AppFader` 와 같은 규칙). 뷰 밖에 두어 `tests/run_volume_row_checks.py` 가 검사한다.
enum VolumeRowMath {
    /// 막대 안 x 위치의 게인: 3pt 안쪽 여백을 뺀 폭에서 0…1.
    static func gain(atX x: CGFloat, width: CGFloat) -> Float {
        Float(min(max((x - 3) / (width - 6), 0), 1))
    }

    /// 스피커 위에서 시작해 거의 움직이지 않은 누름. 거기서 시작한 끌기는 그대로 값을 바꾼다.
    static func pressesSpeaker(startX: CGFloat, movedX: CGFloat) -> Bool {
        startX < 34 && abs(movedX) < 4
    }

    /// 스피커 누름: 소리가 나면 0 으로(그 값을 기억), 0 이면 기억한 값(없으면 100%)으로.
    static func muteToggled(gain: Float, before: Float?) -> (gain: Float, before: Float?) {
        gain < 0.01 ? (before ?? 1, nil) : (0, gain)
    }
}
