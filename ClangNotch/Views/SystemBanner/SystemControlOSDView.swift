import SwiftUI

/// 조절창: BetterDisplay 스타일의 알약 모양으로, 기기 이름과 값 배지, 작은 아이콘과 큰
/// 아이콘 사이의 바, 그 아래 16개 단계 눈금을 담는다.
///
/// BetterDisplay의 GlassOSD를 따른다(바이너리에서 읽어냄, 2026-10-14): 24pt 연속 둥근
/// 사각형 위에 40% 검정 틴트를 입힌 투명 Liquid Glass, 블러 인/아웃 등장, 굴러가는 숫자와
/// 탄성 있는 바, 한계에서 키를 다시 누르면 튕기는 끝 아이콘. 유리는 `ActiveLookingPanel`이
/// 활성 상태처럼 그리는 덕에만 투명하게 유지된다. 바탕이 리퀴드 글래스면 노치의 유리(재질·색·투명도)이고,
/// 틴트면 고정된 어두운 유리다(업스트림 f9fa93f).
struct SystemControlOSDView: View {
    @ObservedObject var osd: SystemControlOSD
    @ObservedObject private var appearance = NotchAppearance.shared
    @ObservedObject private var settings = AppSettings.shared

    private var notchGlass: NotchDropGlass? {
        guard NotchGlass.available, settings.notchLiquidGlass else { return nil }
        let theme = appearance.theme(settings)
        return NotchDropGlass(color: theme.surface ?? .black, clarity: settings.notchGlassClarity, scheme: theme.scheme,
                              material: NotchGlassMaterial(rawValue: settings.notchGlassMaterial) ?? .frosted)
    }

    var body: some View {
        content
            .frame(width: SystemControlOSD.pillSize.width + SystemControlOSD.shadowPadding * 2,
                   height: SystemControlOSD.pillSize.height + SystemControlOSD.shadowPadding * 2)
            .environment(\.colorScheme, notchGlass?.scheme ?? .dark)
    }

    @ViewBuilder
    private var content: some View {
        if #available(macOS 26, *) {
            if osd.shown, let reading = osd.reading {
                // 콘텐츠 뒤의 유리. GlassEffectContainer를 쓰면 콘텐츠가 유리에 접혀 들어가 흐려진다.
                Group {
                    if let notchGlass {
                        pill(reading).notchDropGlass(notchGlass, in: Self.shape)
                    } else {
                        pill(reading)
                            .background {
                                Self.shape.fill(.clear).glassEffect(.clear.tint(.black.opacity(0.4)), in: Self.shape)
                            }
                    }
                }
                    .transition(.modifier(active: Materialize(progress: 0), identity: Materialize(progress: 1)))
            }
        } else if osd.shown, let reading = osd.reading {
            pill(reading)
                .background(.ultraThinMaterial, in: Self.shape)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
        }
    }

    private static let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

    // 2x에서 BetterDisplay OSD로부터 측정한 크기(2026-10-14): 제목 대문자 높이 8.5pt,
    // 배지 숫자 6.5pt(맨 위에서 9pt 아래의 16pt 캡슐 안), 5pt 바는 40.5pt 아래 중앙.
    private func pill(_ reading: SystemControlReading) -> some View {
        let icons = icons(for: reading.kind)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(reading.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                badge(reading)
            }
            .frame(height: 16)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                // 출력 기기 아이콘. 바의 작은 아이콘 위에 놓인다.
                if let symbol = reading.device {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(NotchPalette.ink.opacity(0.9))
                        .frame(width: 24)
                }
            }
            .overlay(alignment: .trailing) {
                if let level = reading.battery { battery(level) }
            }
            HStack(spacing: 0) {
                Image(systemName: icons.min)
                    .font(.system(size: 11, weight: .medium))
                    .symbolEffect(.bounce, value: osd.minBounce)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 24)
                bar(reading)
                    .padding(.horizontal, 1)
                Image(systemName: icons.max)
                    .font(.system(size: 13, weight: .medium))
                    .symbolEffect(.bounce, value: osd.maxBounce)
                    .frame(width: 24)
            }
            .frame(height: 15)
            .padding(.top, 8)
        }
        .foregroundStyle(NotchPalette.ink)
        .padding(.top, 9)
        .padding(.leading, 9)
        .padding(.trailing, 15)
        .frame(width: SystemControlOSD.pillSize.width, height: SystemControlOSD.pillSize.height, alignment: .top)
    }

    /// 해당 종류에서 가장 넓은 값에 맞춰 고정해, 숫자가 굴러가는 동안 캡슐 크기가 변하지 않는다.
    private func badge(_ reading: SystemControlReading) -> some View {
        ZStack {
            ForEach(widestBadges(for: reading), id: \.self) { Text($0).hidden() }
            Text(reading.badge)
                .contentTransition(.numericText(countsDown: osd.countsDown))
        }
        .font(.system(size: 9, weight: .semibold))
        .monospacedDigit()
        .foregroundStyle(NotchPalette.inkInverse.opacity(0.75))
        .padding(.horizontal, 7)
        .frame(height: 16)
        .background(Capsule().fill(NotchPalette.ink.opacity(0.85)))
        .fixedSize()
    }

    /// 기기 배터리: 볼륨에 곁들이는 참고 정보처럼 읽히도록 약간 흐리게 한다.
    private func battery(_ level: Int) -> some View {
        HStack(spacing: 3) {
            Image(systemName: Self.batterySymbol(level))
                .font(.system(size: 11, weight: .medium))
            Text("\(level)%")
                .font(.system(size: 9, weight: .semibold))
                .monospacedDigit()
        }
        .foregroundStyle(NotchPalette.ink.opacity(0.9))
    }

    private static func batterySymbol(_ level: Int) -> String {
        switch level {
        case 88...: return "battery.100percent"
        case 63...: return "battery.75percent"
        case 38...: return "battery.50percent"
        case 13...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private func widestBadges(for reading: SystemControlReading) -> [String] {
        switch reading.kind {
        case .brightness:
            return ["100% • 600 " + L("니트", "nits")]
        case .volume, .mute:
            return ["100%", L("음소거", "Muted")]
        }
    }

    private func bar(_ reading: SystemControlReading) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(NotchPalette.ink.opacity(0.18))
                Capsule()
                    .fill(NotchPalette.ink.opacity(reading.kind == .mute ? 0.35 : 1))
                    .frame(width: geometry.size.width * reading.fraction)
            }
        }
        .frame(height: 5)
        // 16개 단계 눈금은 바를 아이콘 중심에서 벗어나게 하지 않고 바로 아래에 걸린다.
        .overlay(alignment: .top) {
            HStack(spacing: 0) {
                ForEach(0..<17, id: \.self) { index in
                    Circle().fill(NotchPalette.ink.opacity(0.35)).frame(width: 2, height: 2)
                    if index < 16 { Spacer(minLength: 0) }
                }
            }
            .padding(.horizontal, 8)
            .offset(y: 8)
        }
    }

    private func icons(for kind: SystemControlReading.Kind) -> (min: String, max: String) {
        switch kind {
        case .brightness: return ("sun.min.fill", "sun.max.fill")
        case .volume: return ("speaker.fill", "speaker.wave.3.fill")
        case .mute: return ("speaker.slash.fill", "speaker.wave.3.fill")
        }
    }
}

/// 유리 materialize 애니메이션의 대체: 흐릿하고 약간 작으며 투명한 상태로 들어온다.
private struct Materialize: ViewModifier {
    let progress: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: (1 - progress) * 8)
            .scaleEffect(0.92 + 0.08 * progress)
            .opacity(progress)
    }
}
