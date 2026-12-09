import SwiftUI

/// 나타날 때 단순 페이드 대신 콘텐츠를 스프링으로 들어오게 한다: `.scale`은 드롭다운 콘텐츠를
/// 위쪽 가장자리를 기준으로 0.85에서 키우고, `.rise`는 목록 행을 6pt 들어 올린다. `delay`로 형제 뷰의 시차를 둔다.
struct PopIn: ViewModifier {
    enum Style { case scale, rise }

    var style: Style = .scale
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(style == .scale && !shown ? 0.85 : 1, anchor: .top)
            .offset(y: style == .rise && !shown ? 6 : 0)
            .opacity(shown ? 1 : 0)
            .onAppear {
                guard !shown else { return }
                withAnimation(reduceMotion ? .easeOut(duration: 0.12)
                              : .spring(response: 0.3, dampingFraction: 0.6).delay(delay)) {
                    shown = true
                }
            }
    }
}

/// "새것이다": 1.06배로 부풀며 흰 테두리가 생겼다가 0.45s 뒤에 가라앉는다.
struct NewHighlight: ViewModifier {
    var cornerRadius: CGFloat
    var delay: Double = 0
    var active = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(lit ? 1.06 : 1)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(NotchPalette.ink.opacity(lit ? 0.75 : 0), lineWidth: 1.5)
            )
            .task {
                guard active, !reduceMotion else { return }
                try? await Task.sleep(for: .seconds(delay))
                withAnimation(.spring(response: 0.25, dampingFraction: 0.55)) { lit = true }
                try? await Task.sleep(for: .seconds(0.45))
                withAnimation(.easeOut(duration: 0.3)) { lit = false }
            }
    }
}

/// 블러 + 페이드로, boring.notch와 DynamicNotchKit이 쓰는 열린 노치 전환:
/// 콘텐츠가 그냥 페이드인하지 않고 초점이 맞춰지며 들어온다.
private struct BlurFade: ViewModifier {
    var radius: CGFloat
    var opacity: Double

    func body(content: Content) -> some View {
        content.blur(radius: radius).opacity(opacity)
    }
}

extension AnyTransition {
    static func blurFade(radius: CGFloat = 8) -> AnyTransition {
        .modifier(active: BlurFade(radius: radius, opacity: 0), identity: BlurFade(radius: 0, opacity: 1))
    }
}

extension View {
    func popIn(_ style: PopIn.Style = .scale, delay: Double = 0) -> some View {
        modifier(PopIn(style: style, delay: delay))
    }

    func newHighlight(cornerRadius: CGFloat, delay: Double = 0, active: Bool = true) -> some View {
        modifier(NewHighlight(cornerRadius: cornerRadius, delay: delay, active: active))
    }
}

/// 작업 중인 세션 행: 노치의 이동하는 글로우가 희미한 고정 테두리 위에서 행의 외곽선을 따라
/// 돈다. 동작 줄이기에서는 테두리만 남는다.
struct TracingGlowOutline: View {
    var cornerRadius: CGFloat
    var color: Color
    /// 행의 작업이 시작된 시각: 한 바퀴를 거기서부터 세므로 행들이 한꺼번에 같은 박자로 돌지 않는다.
    var since: Date? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        TimelineView(.animation(minimumInterval: 1.0 / 25.0, paused: reduceMotion)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(since ?? Date(timeIntervalSinceReferenceDate: 0))
            let phase = elapsed.truncatingRemainder(dividingBy: 3) / 3
            shape
                .strokeBorder(AngularGradient(stops: [
                    .init(color: color.opacity(0), location: 0),
                    .init(color: color.opacity(reduceMotion ? 0 : 0.55), location: 0.1),
                    .init(color: color.opacity(0), location: 0.25),
                    .init(color: color.opacity(0), location: 1),
                ], center: .center, angle: .degrees(phase * 360)), lineWidth: 2.2)
                .background(shape.strokeBorder(color.opacity(0.22), lineWidth: 1.5))
        }
    }
}

/// 노치 글로우처럼 빛나는 텍스트: 밝은 띠가 3s마다 그 위를 쓸고 지나간다(글로우의
/// 스윕 주기). `secondary` 색이 있으면(Claude와 Codex가 모두 작업 중) 텍스트가
/// 6s마다 한 에이전트의 색에서 다른 에이전트의 색으로, 다시 돌아오며 서서히 바뀐다. 유휴이면 멈춘다.
struct GlowSweepText: ViewModifier {
    var active: Bool
    var color: Color
    var bright: Color
    var secondary: Color? = nil
    var secondaryBright: Color? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            sweep(content)
        } else {
            content
        }
    }

    /// `NotchGlowLayers`와 같다: `Color.mix(with:by:)`는 macOS 15가 필요한데 타깃은 14.2다.
    static func blend(_ from: Color, _ to: Color?, _ fraction: Double) -> Color {
        guard let to, fraction > 0 else { return from }
        guard let blended = NSColor(from).usingColorSpace(.sRGB)?
            .blended(withFraction: fraction, of: NSColor(to)) else { return from }
        return Color(nsColor: blended)
    }

    private func sweep(_ content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 25.0, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let mix = secondary == nil ? 0 : 0.5 - 0.5 * cos(2 * .pi * t / 6)
            let base = Self.blend(bright, secondaryBright, mix)
            let band = Self.blend(Self.blend(color, secondary, mix), .white, 0.65)
            let phase = reduceMotion ? 0.5 : (t.truncatingRemainder(dividingBy: 3)) / 3
            let center = phase * 1.6 - 0.3
            // 스톱이 아니라 띠의 끝점이 움직인다: 텍스트의 양 끝을 지나면 그라디언트가 그냥 `base`를
            // 유지하므로, 띠가 끝에 걸려 멈추지 않고 완전히 밖으로 미끄러져 나간다.
            content.foregroundStyle(LinearGradient(colors: [base, band, base],
                                                   startPoint: UnitPoint(x: center - 0.25, y: 0.5),
                                                   endPoint: UnitPoint(x: center + 0.25, y: 0.5)))
        }
    }
}

/// 요약 줄의 상태 점. 조용할 때는 회색이고, 작업 중에는 작업 중인 에이전트의 색으로 숨 쉬며,
/// `secondary`가 있으면(두 에이전트 모두 작업 중) `GlowSweepText`의 6s 주기로 두 색 사이를
/// 오가서 점과 텍스트가 함께 바뀐다.
struct StatusDot: View {
    var active: Bool
    var color: Color
    var secondary: Color? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 25.0, paused: !active || reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let moving = active && !reduceMotion
            let mix = moving && secondary != nil ? 0.5 - 0.5 * cos(2 * .pi * t / 6) : 0
            let wave = moving ? 0.5 + 0.5 * cos(2 * .pi * t / 2.4) : 1
            let fill = active ? GlowSweepText.blend(color, secondary, mix) : NotchPalette.ink.opacity(0.35)
            Circle()
                .fill(fill)
                .frame(width: 7, height: 7)
                .opacity(active ? 0.55 + 0.45 * wave : 1)
                .shadow(color: active ? fill.opacity(0.8 * wave) : .clear, radius: 3)
        }
    }
}

/// `active`인 동안 천천히 흐려졌다가 돌아오는 상태 단어. 일시정지된 TimelineView가 구동하므로
/// 조용해지면 아무것도 다시 그리지 않고, 동작 줄이기에서는 가만히 있는다.
struct Breathing: ViewModifier {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 25.0, paused: !active || reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let wave = 0.5 + 0.5 * cos(2 * .pi * t / 2.4)
            content.opacity(!active || reduceMotion ? 1 : 0.45 + 0.55 * wave)
        }
    }
}
