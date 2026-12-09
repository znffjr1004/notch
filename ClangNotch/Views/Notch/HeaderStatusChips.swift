import SwiftUI

/// 열린 노치 헤더의 오른쪽, 버튼 앞: 테더링 경고와 고정한 기기의 배터리 잔량이며 각각 작은
/// 캡슐이다. 요약 줄 옆에 다 들어가지 않으면 단계적으로 줄어든다: 경고는 글자를 떼고,
/// 이어폰은 낮은 쪽만 보여 주고, 그다음 끝에서부터 기기들이 "+N" 캡슐로 접힌다.
struct HeaderStatusChips: View {
    @ObservedObject private var battery = BatteryManager.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var tether = TetherPlaceMonitor.shared

    private struct Fit: Hashable {
        var tetherWords: Bool
        var splitEarbuds: Bool
        var shown: Int
    }

    /// 연결된 고정 기기로, 사용자가 정한 순서다.
    private var devices: [BatteryDevice] {
        settings.headerBatteryDeviceIDs.split(separator: "\n").compactMap { id in
            battery.devices.first { $0.id == id && $0.isConnected }
        }
    }

    var body: some View {
        let devices = self.devices
        let tethering = tether.activePlaceName != nil
        if tethering || !devices.isEmpty {
            let fits = [Fit(tetherWords: true, splitEarbuds: true, shown: devices.count),
                        Fit(tetherWords: false, splitEarbuds: true, shown: devices.count)]
                + stride(from: devices.count, through: 0, by: -1).map {
                    Fit(tetherWords: false, splitEarbuds: false, shown: $0)
                }
            ViewThatFits(in: .horizontal) {
                ForEach(fits, id: \.self) { fit in
                    row(fit, devices: devices, tethering: tethering)
                }
            }
        } else {
            // 무언가는 여기에 남아야 한다: 비어 있는 body는 호출한 쪽의 flexible 프레임까지
            // 함께 떨어뜨려서 헤더 버튼이 가운데로 밀렸다.
            Color.clear.frame(height: 0)
        }
    }

    private func row(_ fit: Fit, devices: [BatteryDevice], tethering: Bool) -> some View {
        HStack(spacing: 6) {
            if tethering { tetherChip(words: fit.tetherWords) }
            ForEach(devices.prefix(fit.shown)) { device in
                deviceChip(device, splitEarbuds: fit.splitEarbuds)
            }
            if fit.shown < devices.count {
                let hidden = devices.dropFirst(fit.shown)
                Text("+\(hidden.count)")
                    .foregroundColor(NotchPalette.ink.opacity(0.6))
                    .modifier(HeaderChip())
                    .help(hidden.map { "\($0.name) \($0.displayLevel)%" }.joined(separator: "\n"))
            }
            // 칩을 헤더 버튼에서 떼어 놓는다.
            Rectangle()
                .fill(NotchPalette.ink.opacity(0.14))
                .frame(width: 1, height: 14)
                .padding(.leading, 4)
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }

    private func tetherChip(words: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "personalhotspot")
                .font(.system(size: 10, weight: .semibold))
            if words { Text(L("테더링 중", "Tethering")) }
        }
        .foregroundColor(.red)
        .modifier(Breathing(active: true))
        .modifier(HeaderChip(fill: Color.red.opacity(0.16), stroke: Color.red.opacity(0.35)))
        .help(L("테더링 연결 중 · 해제 권장", "Tethering on · disconnect advised"))
    }

    private func deviceChip(_ device: BatteryDevice, splitEarbuds: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: device.compactSymbol)
                .font(.system(size: 11))
                .foregroundColor(NotchPalette.ink.opacity(0.6))
            // 따로 잡힌 이어폰은 L과 R을 보여 주므로 먼저 떨어지는 쪽이 보인다.
            // 한쪽만 잡힘: 아이콘이 이미 어느 쪽인지 알려 주므로 잔량만 보인다.
            let earbuds = device.parts.filter { $0.label == "L" || $0.label == "R" }
            if splitEarbuds && earbuds.count == 2 {
                ForEach(earbuds, id: \.label) { part in
                    Text(part.label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                    level(part.percent)
                }
            } else {
                level(device.displayLevel)
            }
        }
        .modifier(HeaderChip())
        .help(device.name)
    }

    private func level(_ percent: Int) -> some View {
        Text("\(percent)%")
            .foregroundColor(percent <= 20 ? Color(red: 0.95, green: 0.35, blue: 0.35) : NotchPalette.ink.opacity(0.8))
    }
}

private struct HeaderChip: ViewModifier {
    var fill = NotchPalette.ink.opacity(0.08)
    var stroke: Color? = nil

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(fill))
            .overlay { if let stroke { Capsule().strokeBorder(stroke, lineWidth: 1) } }
    }
}
