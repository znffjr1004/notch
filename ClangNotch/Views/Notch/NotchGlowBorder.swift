import SwiftUI

/// 노치 외곽선을 따라 이동하는 글로우: 닫힌 노치에서는 가로로 쓸고 지나가고, 열린 노치와
/// 드롭다운에서는 외곽선을 따라 흐른다. `NotchGlowLayers`가 그린다.
struct NotchGlowBorder: View {
    let topCornerRadius: CGFloat
    let bottomCornerRadius: CGFloat
    let glowColor: Color
    let brightColor: Color
    let secondaryGlowColor: Color?
    let secondaryBrightColor: Color?
    /// 가로로 쓸고 지나가는 대신 외곽선을 따라 일정한 속도로 이동한다.
    /// 그러지 않으면 열린 패널의 높은 옆면이 한꺼번에 밝아졌다가 사라진다.
    let tracesOutline: Bool
    /// 닫힌 윙이 비켜나면 그쪽의 글로우도 함께 사라진다.
    let wingFade: WingFade?

    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var powerMonitor = PowerStateMonitor.shared
    /// 전체 화면에서는 숨겨지고 패널은 투명해질 뿐이라 글로우가 계속 애니메이션됐다.
    @ObservedObject private var ui = UICoordinator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        topCornerRadius: CGFloat,
        bottomCornerRadius: CGFloat,
        glowColor: Color,
        brightColor: Color,
        secondaryGlowColor: Color? = nil,
        secondaryBrightColor: Color? = nil,
        tracesOutline: Bool = false,
        wingFade: WingFade? = nil
    ) {
        self.topCornerRadius = topCornerRadius
        self.bottomCornerRadius = bottomCornerRadius
        self.glowColor = glowColor
        self.brightColor = brightColor
        self.secondaryGlowColor = secondaryGlowColor
        self.secondaryBrightColor = secondaryBrightColor
        self.tracesOutline = tracesOutline
        self.wingFade = wingFade
    }

    /// 열리는 곳 표시가 나와 있다: 글로우가 그 탭을 돌아 지나간다.
    private var hintShown: Bool {
        guard let wingFade else { return false }
        return wingFade.hintWidth > 0 && !wingFade.isSolid
    }

    var body: some View {
        NotchGlowLayers(
            topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
            glowColor: NSColor(glowColor), brightColor: NSColor(brightColor),
            secondaryGlowColor: secondaryGlowColor.map { NSColor($0) },
            secondaryBrightColor: secondaryBrightColor.map { NSColor($0) },
            tracesOutline: tracesOutline,
            paused: reduceMotion || !ui.isVisible,
            // 배터리 절약: 배터리에서는 최대 30 fps. 2026-11-09 배터리에서 측정: GPU 사용률이 60 fps에서
            // +17–19%p(약 170 mW), 30 fps에서 +10%p, 예전 15 fps SwiftUI 글로우는 +14%p.
            maxFrameRate: settings.batterySaverEnabled && !powerMonitor.isCharging ? 30 : 0,
            wingFade: wingFade,
            tabProgress: hintShown ? 1 : 0
        )
        .animation(WingOpenHint.animation, value: hintShown)
        .allowsHitTesting(false)
    }
}

/// 닫힌 패널의 젤리 진입이 가라앉은 뒤 하나의 외곽선이 퍼져 나간다.
/// 타임라인이 없다: 삽입되면 애니메이션 하나를 시작하고 제거되면 모든 작업이 멈춘다.
struct ClosedNotchJellyRipple: View {
    let topCornerRadius: CGFloat
    let bottomCornerRadius: CGFloat
    let glowColor: Color

    @State private var isExpanded = false

    var body: some View {
        NotchShape(
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        )
        .stroke(glowColor.opacity(0.75), lineWidth: 1.5)
        .scaleEffect(
            x: isExpanded ? 1.08 : 0.62,
            y: isExpanded ? 1.38 : 0.72,
            anchor: .top
        )
        .opacity(isExpanded ? 0 : 0.8)
        .blur(radius: isExpanded ? 4 : 0)
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeOut(duration: 0.62)) {
                isExpanded = true
            }
        }
    }
}

/// 작업 중인 세션 행: 노치의 움직이는 글로우가 희미하게 고정된 테두리 위로 행의 윤곽을 돈다. 동작 줄이기에서는
/// 테두리만 남는다. (NotchMotion 이 아니라 여기 있는 것은, 레이아웃 체크가 NotchMotion 을 앱 싱글턴 없이 컴파일하기
/// 때문이다.)
/// Core Animation 으로 그린다(업스트림 a416cc5): 25fps `TimelineView` 안의 `AngularGradient` 선이었을 때는
/// 행마다(스크롤로 안 보이는 행까지) 한 걸음마다 CoreGraphics 가 메인 스레드에서 그라디언트를 칠했다. 이제 원뿔
/// 그라디언트 레이어가 렌더 서버에서 행 테두리 밑으로 돈다.
struct TracingGlowOutline: NSViewRepresentable {
    var cornerRadius: CGFloat
    var color: Color
    /// 행의 작업이 시작된 때: 한 바퀴를 거기서부터 세서 행들이 같은 박자로 돌지 않는다.
    var since: Date? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 숨겨진 노치는 알파 0일 뿐이다: 보는 사람이 없으면 돌지 않는다.
    @ObservedObject private var ui = UICoordinator.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var powerMonitor = PowerStateMonitor.shared

    func makeNSView(context: Context) -> TracingGlowOutlineView { TracingGlowOutlineView() }

    func updateNSView(_ view: TracingGlowOutlineView, context: Context) {
        view.update(TracingGlowOutlineView.Config(
            cornerRadius: cornerRadius, color: NSColor(color), since: since,
            reduceMotion: reduceMotion, hidden: !ui.isVisible,
            // 배터리 절약: 배터리로 돌 때는 글로우처럼 최대 30fps.
            maxFrameRate: settings.batterySaverEnabled && !powerMonitor.isCharging ? 30 : 0))
    }
}

/// `TracingGlowOutline` 의 레이어: 테두리, 그리고 행 가운데를 축으로 도는 정사각형 원뿔 그라디언트(행의 테두리를
/// 통해서만 보인다).
final class TracingGlowOutlineView: NSView {
    struct Config: Equatable {
        var cornerRadius: CGFloat
        var color: NSColor
        var since: Date?
        var reduceMotion: Bool
        var hidden: Bool
        var maxFrameRate: Float
    }

    private static let period = 3.0
    private static let rimWidth: CGFloat = 1.5
    private static let traceWidth: CGFloat = 2.2

    private let rim = CALayer()
    /// SwiftUI 좌표처럼 뒤집혀 있다(y 아래로): 그래서 `AngularGradient` 처럼 시계 방향으로 돈다.
    private let trace = CALayer()
    private let border = CALayer()
    private let spinner = CAGradientLayer()
    private var config: Config?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        rim.cornerCurve = .continuous
        rim.borderWidth = Self.rimWidth
        border.cornerCurve = .continuous
        border.borderWidth = Self.traceWidth
        border.borderColor = NSColor.white.cgColor
        trace.isGeometryFlipped = true
        trace.mask = border
        spinner.type = .conic
        spinner.startPoint = CGPoint(x: 0.5, y: 0.5)
        spinner.endPoint = CGPoint(x: 1, y: 0.5)
        // 원뿔 레이어의 stop 은 회전과 반대로 놓이므로 그라디언트를 거울로 뒤집는다: 0 → 0.1 → 0.25 가
        // 1 → 0.9 → 0.75 가 되고, 긴 페이드가 여전히 바퀴를 앞서 간다(뒤집지 않으면 뒤따랐다).
        spinner.locations = [0, 0.75, 0.9, 1]
        trace.addSublayer(spinner)
        layer?.addSublayer(rim)
        layer?.addSublayer(trace)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 클릭과 호버는 아래 행의 것이다.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(_ new: Config) {
        let old = config
        guard old != new else { return }
        config = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rim.cornerRadius = new.cornerRadius
        border.cornerRadius = new.cornerRadius
        rim.borderColor = new.color.withAlphaComponent(0.22).cgColor
        let clear = new.color.withAlphaComponent(0).cgColor
        spinner.colors = [clear, clear, new.color.withAlphaComponent(0.55).cgColor, clear]
        trace.isHidden = new.reduceMotion
        CATransaction.commit()
        if old?.since != new.since || old?.reduceMotion != new.reduceMotion || old?.hidden != new.hidden
            || old?.maxFrameRate != new.maxFrameRate {
            restart()
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rim.frame = bounds
        trace.frame = bounds
        border.frame = bounds
        // 어느 쪽으로 돌아도 행을 덮을 만큼 크게.
        let side = (bounds.width * bounds.width + bounds.height * bounds.height).squareRoot() + 2
        spinner.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        spinner.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    /// 한 바퀴의 위상은 타임라인이 읽던 것처럼 시계와 `since` 에서 나온다.
    private func restart() {
        spinner.removeAllAnimations()
        guard let config else { return }
        let elapsed = Date().timeIntervalSince(config.since ?? Date(timeIntervalSinceReferenceDate: 0))
        let phase = elapsed.truncatingRemainder(dividingBy: Self.period) / Self.period
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spinner.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(phase * 2 * .pi)))
        CATransaction.commit()
        guard !config.reduceMotion, !config.hidden else { return }

        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = 2 * Double.pi
        turn.duration = Self.period
        turn.repeatCount = .infinity
        turn.timeOffset = phase * Self.period
        turn.isRemovedOnCompletion = false
        if config.maxFrameRate > 0 {
            turn.preferredFrameRateRange = CAFrameRateRange(
                minimum: 30, maximum: config.maxFrameRate, preferred: config.maxFrameRate)
        }
        spinner.add(turn, forKey: "turn")
    }
}
