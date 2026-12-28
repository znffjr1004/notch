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

/// 노치 글로우처럼 빛나는 텍스트: 밝은 띠가 3s마다 그 위를 쓸고 지나간다(글로우의
/// 스윕 주기). `secondary` 색이 있으면(Claude와 Codex가 모두 작업 중) 텍스트가
/// 6s마다 한 에이전트의 색에서 다른 에이전트의 색으로, 다시 돌아오며 서서히 바뀐다. 유휴이면 멈춘다.
/// 설정만 담는다: 그리는 것은 `SweptText`.
struct GlowSweepText {
    var active: Bool
    var color: Color
    var bright: Color
    var secondary: Color? = nil
    var secondaryBright: Color? = nil

    /// `NotchGlowLayers`와 같다: `Color.mix(with:by:)`는 macOS 15가 필요한데 타깃은 14.2다.
    static func blend(_ from: Color, _ to: Color?, _ fraction: Double) -> Color {
        guard let to, fraction > 0 else { return from }
        guard let blended = NSColor(from).usingColorSpace(.sRGB)?
            .blended(withFraction: fraction, of: NSColor(to)) else { return from }
        return Color(nsColor: blended)
    }
}

/// `GlowSweepText` 아래의 한 줄 텍스트. 조용하면 그냥 `Text`. 빛나면 같은 텍스트를 배치만 하고 그리지 않으며,
/// 레이어가 그린다: 텍스트 그림이 그라디언트를 가리고, 렌더 서버가 그 띠를 밀어 간다. 초당 25번 텍스트에 새
/// 그라디언트를 주는 `TimelineView` 였을 때는 한 걸음마다 SwiftUI 가 열린 노치를 다시 그렸다(업스트림 a416cc5).
struct SweptText: View {
    let text: String
    let glow: GlowSweepText
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if glow.active {
            Text(text).hidden().overlay {
                SweptTextLayers(text: text, glow: glow, still: reduceMotion).allowsHitTesting(false)
            }
        } else {
            Text(text)
        }
    }
}

private struct SweptTextLayers: NSViewRepresentable {
    let text: String
    let glow: GlowSweepText
    let still: Bool

    func makeNSView(context: Context) -> SweptTextView { SweptTextView() }

    func updateNSView(_ view: SweptTextView, context: Context) {
        // 여기서 SwiftUI 가 그리는 그대로의 텍스트(글꼴, 숫자, 크기)를 알파 그림으로.
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let key = "\(text)|\(scale)|\(context.environment.font.map { "\($0)" } ?? "")"
        if view.maskKey != key {
            let renderer = ImageRenderer(content: Text(text).foregroundStyle(.white)
                .environment(\.self, context.environment))
            renderer.scale = scale
            view.setMask(renderer.cgImage, scale: scale, key: key)
        }
        let white = Color.white
        func colors(_ base: Color, _ band: Color) -> [CGColor] {
            let base = NSColor(base).cgColor
            return [base, NSColor(GlowSweepText.blend(band, white, 0.65)).cgColor, base]
        }
        view.update(SweptTextView.Config(
            colors: colors(glow.bright, glow.color),
            secondary: glow.secondary.map { colors(glow.secondaryBright ?? glow.bright, $0) },
            still: still))
    }
}

final class SweptTextView: NSView {
    struct Config: Equatable {
        /// 바탕, 띠, 바탕.
        var colors: [CGColor]
        /// 두 에이전트가 모두 일할 때 다른 에이전트의 같은 것.
        var secondary: [CGColor]?
        var still: Bool
    }

    private static let period = 3.0
    private static let colourCycle = 6.0
    private static let sine = CAMediaTimingFunction(controlPoints: 0.37, 0, 0.63, 1)

    private let gradient = CAGradientLayer()
    private let textMask = CALayer()
    private var config: Config?
    fileprivate var maskKey = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        textMask.contentsGravity = .center
        gradient.mask = textMask
        layer?.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    fileprivate func setMask(_ image: CGImage?, scale: CGFloat, key: String) {
        maskKey = key
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textMask.contents = image
        textMask.contentsScale = scale
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        textMask.frame = bounds
        CATransaction.commit()
    }

    /// 띠의 가운데는 텍스트 앞 0.3 에서 텍스트 뒤 0.3 까지, 폭은 텍스트의 절반: stop 이 아니라 끝점이 움직이므로
    /// 양 끝을 지나면 그라디언트가 그냥 바탕색을 유지해 띠가 끝에 걸려 멈추지 않는다.
    private static func points(at phase: Double) -> (CGPoint, CGPoint) {
        let centre = phase * 1.6 - 0.3
        return (CGPoint(x: centre - 0.25, y: 0.5), CGPoint(x: centre + 0.25, y: 0.5))
    }

    func update(_ new: Config) {
        guard config != new else { return }
        config = new
        gradient.removeAllAnimations()
        let now = Date().timeIntervalSinceReferenceDate
        let phase = new.still ? 0.5 : now.truncatingRemainder(dividingBy: Self.period) / Self.period
        let (start, end) = Self.points(at: phase)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.colors = new.colors
        gradient.startPoint = start
        gradient.endPoint = end
        CATransaction.commit()

        func add(_ animation: CABasicAnimation, cycle: Double) {
            animation.repeatCount = .infinity
            animation.timeOffset = now.truncatingRemainder(dividingBy: cycle)
            animation.isRemovedOnCompletion = false
            gradient.add(animation, forKey: animation.keyPath)
        }
        if let secondary = new.secondary {
            let colours = CABasicAnimation(keyPath: "colors")
            colours.fromValue = new.colors
            colours.toValue = secondary
            colours.duration = Self.colourCycle / 2
            colours.autoreverses = true
            colours.timingFunction = Self.sine
            add(colours, cycle: Self.colourCycle)
        }
        guard !new.still else { return }
        for (keyPath, from, to) in [("startPoint", Self.points(at: 0).0, Self.points(at: 1).0),
                                    ("endPoint", Self.points(at: 0).1, Self.points(at: 1).1)] {
            let travel = CABasicAnimation(keyPath: keyPath)
            travel.fromValue = NSValue(point: from)
            travel.toValue = NSValue(point: to)
            travel.duration = Self.period
            add(travel, cycle: Self.period)
        }
    }
}

/// 요약 줄의 상태 점. 조용할 때는 회색이고, 작업 중에는 작업 중인 에이전트의 색으로 숨 쉬며,
/// `secondary`가 있으면(두 에이전트 모두 작업 중) `GlowSweepText`의 6s 주기로 두 색 사이를
/// 오가서 점과 텍스트가 함께 바뀐다.
/// Core Animation 으로 그린다(업스트림 a416cc5): 25fps `TimelineView` 였을 때는 무엇이든 일하는 동안 SwiftUI 가
/// 열린 노치를 계속 다시 그렸다.
struct StatusDot: View {
    var active: Bool
    var color: Color
    var secondary: Color? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        StatusDotLayers(active: active, color: NSColor(color), secondary: secondary.map { NSColor($0) },
                        quiet: (scheme == .dark ? NSColor.white : .black).withAlphaComponent(0.35),
                        still: reduceMotion)
            // 뷰는 7pt 점에 3pt 글로우 자리를 더한 크기다(NSView 는 넘치는 그림자를 자른다). 레이아웃은 7pt 그대로.
            .frame(width: StatusDotView.side, height: StatusDotView.side)
            .padding(-(StatusDotView.side - StatusDotView.dot) / 2)
            .allowsHitTesting(false)
    }
}

private struct StatusDotLayers: NSViewRepresentable {
    let active: Bool
    let color: NSColor
    let secondary: NSColor?
    let quiet: NSColor
    let still: Bool

    func makeNSView(context: Context) -> StatusDotView { StatusDotView() }

    func updateNSView(_ view: StatusDotView, context: Context) {
        view.update(StatusDotView.Config(active: active, color: color, secondary: secondary, quiet: quiet, still: still))
    }
}

final class StatusDotView: NSView {
    struct Config: Equatable {
        var active: Bool
        var color: NSColor
        var secondary: NSColor?
        var quiet: NSColor
        var still: Bool
    }

    static let dot: CGFloat = 7
    static let side: CGFloat = 19
    /// 숨: 2.4s 에 갔다 온다. 색: 6s 에 갔다 온다.
    private static let breath = 2.4
    private static let colourCycle = 6.0
    /// 타임라인이 쓰던 코사인을 곡선으로.
    private static let sine = CAMediaTimingFunction(controlPoints: 0.37, 0, 0.63, 1)

    private let dotLayer = CALayer()
    private var config: Config?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        dotLayer.cornerRadius = Self.dot / 2
        dotLayer.shadowRadius = 3
        dotLayer.shadowOffset = .zero
        layer?.addSublayer(dotLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotLayer.bounds = CGRect(x: 0, y: 0, width: Self.dot, height: Self.dot)
        dotLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    func update(_ new: Config) {
        guard config != new else { return }
        config = new
        dotLayer.removeAllAnimations()
        let fill = new.active ? new.color : new.quiet
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotLayer.backgroundColor = fill.cgColor
        dotLayer.shadowColor = fill.cgColor
        dotLayer.opacity = 1
        // 동작 줄이기에서는 정지: 멈춘 타임라인이 그리던 대로 글로우가 있는 온전한 점.
        dotLayer.shadowOpacity = new.active ? 0.8 : 0
        CATransaction.commit()
        guard new.active, !new.still else { return }

        let now = Date().timeIntervalSinceReferenceDate
        func add(_ keyPath: String, from: Any, to: Any, cycle: Double) {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = from
            animation.toValue = to
            animation.duration = cycle / 2
            animation.autoreverses = true
            animation.repeatCount = .infinity
            animation.timingFunction = Self.sine
            animation.timeOffset = now.truncatingRemainder(dividingBy: cycle)
            animation.isRemovedOnCompletion = false
            dotLayer.add(animation, forKey: keyPath)
        }
        add("opacity", from: 1.0, to: 0.55, cycle: Self.breath)
        add("shadowOpacity", from: 0.8, to: 0.0, cycle: Self.breath)
        if let secondary = new.secondary {
            add("backgroundColor", from: new.color.cgColor, to: secondary.cgColor, cycle: Self.colourCycle)
            add("shadowColor", from: new.color.cgColor, to: secondary.cgColor, cycle: Self.colourCycle)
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

/// 닫힌 날개의 경과 시간: "42s", "1m 05s", "1h 05m".
struct ClosedElapsedLabel: View {
    let since: Date

    /// 시간이 얼마든 "00m 00s" 만큼: 세는 동안 날개 폭이 바뀌지 않는다.
    static let width: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        return ceil(("00m 00s" as NSString).size(withAttributes: [.font: font]).width)
    }()

    static func text(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        if whole < 60 { return "\(whole)s" }
        if whole < 3600 { return "\(whole / 60)m \(String(format: "%02d", whole % 60))s" }
        return "\(whole / 3600)h \(String(format: "%02d", whole % 3600 / 60))m"
    }

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            Text(Self.text(context.date.timeIntervalSince(since)))
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(NotchPalette.ink.opacity(0.6))
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: Self.width, alignment: .trailing)
    }
}
