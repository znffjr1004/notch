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

/// 표시되는 명령이 바뀔 때 닫힌 패널 외곽선을 따라 한 번 지나가는 하이라이트.
/// 일반 글로우는 더 느린 주변 스윕을 유지한다.
struct ClosedNotchToolTransitionWipe: View {
    let trigger: String
    let topCornerRadius: CGFloat
    let bottomCornerRadius: CGFloat
    let glowColor: Color
    let secondaryGlowColor: Color?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 1
    @State private var isVisible = false
    @State private var useSecondaryColor = false
    @State private var wipeTask: Task<Void, Never>?

    init(
        trigger: String,
        topCornerRadius: CGFloat,
        bottomCornerRadius: CGFloat,
        glowColor: Color,
        secondaryGlowColor: Color? = nil
    ) {
        self.trigger = trigger
        self.topCornerRadius = topCornerRadius
        self.bottomCornerRadius = bottomCornerRadius
        self.glowColor = glowColor
        self.secondaryGlowColor = secondaryGlowColor
    }

    var body: some View {
        GeometryReader { proxy in
            let bandWidth: CGFloat = 48
            let bandOffset = -bandWidth + progress * (proxy.size.width + bandWidth)
            let activeColor = useSecondaryColor ? (secondaryGlowColor ?? glowColor) : glowColor

            if isVisible {
                NotchShape(
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    drawsTopEdge: false
                )
                .stroke(activeColor.opacity(0.95), lineWidth: 2.5)
                .shadow(color: activeColor.opacity(0.8), radius: 8)
                .mask {
                    LinearGradient(
                        colors: [.clear, .white, .white, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: bandWidth)
                    .offset(x: bandOffset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
        }
        .allowsHitTesting(false)
        .onChange(of: trigger) { oldValue, newValue in
            guard !oldValue.isEmpty, oldValue != newValue else { return }
            triggerWipe()
        }
        .onDisappear {
            wipeTask?.cancel()
        }
    }

    private func triggerWipe() {
        wipeTask?.cancel()

        if reduceMotion {
            isVisible = false
            return
        }

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            progress = 0
            isVisible = true
            useSecondaryColor = false
        }

        wipeTask = Task {
            // 닫힌 패널은 0.35s 동안 크기가 바뀔 수 있다. 그 지오메트리가 가라앉기를 기다려야
            // 확장과 수축 전환이 대칭을 이룬다.
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled else { return }
            if secondaryGlowColor != nil {
                withAnimation(.easeInOut(duration: 0.325)) {
                    progress = 0.5
                }
                try? await Task.sleep(for: .milliseconds(325))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.325)) {
                    // 스윕과 함께 애니메이션해서 색이 뒤집히지 않고 서서히 바뀌게 한다.
                    useSecondaryColor = true
                    progress = 1
                }
            } else {
                withAnimation(.easeInOut(duration: 0.65)) {
                    progress = 1
                }
            }
            try? await Task.sleep(for: .milliseconds(secondaryGlowColor == nil ? 650 : 325))
            guard !Task.isCancelled else { return }
            isVisible = false
        }
    }
}

/// 날개 알약: 에이전트 색의 가는 진행선 위에 도구 이름이 놓인다(2026-10-29에 upstream의 회색
/// 캡슐 대신 골랐다). 원본 색의 하이라이트가 다음 명령을 앞에서 뒤로 드러낸다.
struct ClosedToolTransitionLabel: View {
    let label: String
    let foregroundOpacity: Double
    let glowColor: Color
    /// 사용자를 기다리는 중: 선이 멈춰 있다.
    var isPaused = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var wipeProgress: CGFloat = 1
    @State private var showWipe = false
    @State private var wipeTask: Task<Void, Never>?

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(NotchPalette.ink.opacity(foregroundOpacity))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(ClosedToolTrack(color: glowColor, isPaused: isPaused))
            .contentTransition(.opacity)
            .animation(.easeInOut(duration: 0.18), value: label)
            .overlay {
                GeometryReader { proxy in
                    if showWipe {
                        LinearGradient(
                            colors: [.clear, glowColor.opacity(0.9), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 22)
                        .offset(x: -22 + wipeProgress * (proxy.size.width + 44))
                        .blendMode(.screen)
                    }
                }
            }
            .clipShape(Capsule())
            .onChange(of: label) { _, _ in
                triggerWipe()
            }
            .onDisappear {
                wipeTask?.cancel()
            }
    }

    private func triggerWipe() {
        wipeTask?.cancel()

        if reduceMotion {
            showWipe = false
            return
        }

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            wipeProgress = 0
            showWipe = true
        }

        wipeTask = Task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.39)) {
                wipeProgress = 1
            }
            try? await Task.sleep(for: .milliseconds(390))
            guard !Task.isCancelled else { return }
            showWipe = false
        }
    }
}

/// 날개 알약 아래의 선으로, 1.4s마다 세그먼트 하나가 그 위를 달린다. 동작 줄이기에서는 정지.
/// 일시정지되면 세그먼트가 달리던 위치에서 멈춘다: 위상이 시계에서 나오므로 일시정지된 트랙
/// (윙이 "Waiting"으로 바뀌면 새 뷰)도 같은 자리를 읽는다.
/// Core Animation 으로 그린다(업스트림 a416cc5): 25fps `TimelineView` 였을 때는 한 걸음마다 SwiftUI 가 닫힌 노치
/// 전체를 메인 스레드에서 다시 배치하고 그렸다 — 에이전트가 일하는 동안 앱 CPU 의 가장 큰 몫. 이제 글로우처럼
/// 렌더 서버가 세그먼트를 옮긴다.
private struct ClosedToolTrack: NSViewRepresentable {
    let color: Color
    var isPaused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    /// 숨겨진 노치(전체 화면 앱, Mission Control)는 알파 0일 뿐이다: 보는 사람이 없으면 아무것도 돌지 않는다.
    /// 커서 아래 날개도 본다(페이드).
    @ObservedObject private var ui = UICoordinator.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var powerMonitor = PowerStateMonitor.shared

    func makeNSView(context: Context) -> ClosedToolTrackView { ClosedToolTrackView() }

    func updateNSView(_ view: ClosedToolTrackView, context: Context) {
        let ink: NSColor = scheme == .dark ? .white : .black
        view.update(ClosedToolTrackView.Config(
            color: NSColor(color), rail: ink.withAlphaComponent(0.1),
            held: isPaused, still: reduceMotion || !ui.isVisible,
            // 배터리 절약: 배터리로 돌 때는 글로우처럼 최대 30fps.
            maxFrameRate: settings.batterySaverEnabled && !powerMonitor.isCharging ? 30 : 0,
            fade: WingFade(notchWidth: getClosedNotchSize().width,
                           left: ui.hoveredWing == .left ? 1 : 0, right: ui.hoveredWing == .right ? 1 : 0)))
    }
}

/// `ClosedToolTrack` 의 레이어. 날개 알약을 채우고 아래 1.5pt 만 그려서, SwiftUI 의 clip 처럼 알약의 캡슐이 선의
/// 양 끝을 자른다.
final class ClosedToolTrackView: NSView {
    struct Config: Equatable {
        var color: NSColor
        var rail: NSColor
        /// 사용자를 기다린다: 세그먼트가 있던 자리에 멈춘다.
        var held: Bool
        /// 동작 줄이기나 숨겨진 노치: 아무것도 움직이지 않는다.
        var still: Bool
        var maxFrameRate: Float
        var fade: WingFade
    }

    private static let period = 1.4
    private static let lineHeight: CGFloat = 1.5
    /// 세그먼트 길이(선 길이에 대한 비율).
    private static let segment: CGFloat = 0.35

    private let rail = CALayer()
    private let runner = CALayer()
    private let fadeMask = CAGradientLayer()
    private var config: Config?
    private var laidOutWidth: CGFloat = 0
    /// 뷰가 만들어질 때 취하므로, 일시정지 상태로 시작하는 트랙도 첫 프레임부터 이 값을 갖는다.
    private var frozenPhase = ClosedToolTrackView.phase()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        rail.masksToBounds = true
        rail.cornerRadius = Self.lineHeight / 2
        runner.cornerRadius = Self.lineHeight / 2
        runner.anchorPoint = CGPoint(x: 0, y: 0.5)
        rail.addSublayer(runner)
        layer?.addSublayer(rail)
        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 클릭은 노치의 것이다. 선은 받지 않는다.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static func phase() -> Double {
        Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
    }

    /// 세그먼트의 앞 끝: 0 에서는 선 앞에 다 나가 있고, 1 에서는 선을 다 지나 있다.
    private static func leading(_ phase: Double, width: CGFloat) -> CGFloat {
        -width * segment + CGFloat(phase) * width * (1 + segment)
    }

    func update(_ new: Config) {
        let old = config
        guard old != new else { return }
        config = new
        if new.held, let old, !old.held { frozenPhase = Self.phase() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rail.backgroundColor = new.rail.cgColor
        runner.backgroundColor = new.color.cgColor
        CATransaction.commit()
        if old?.held != new.held || old?.still != new.still || old?.maxFrameRate != new.maxFrameRate {
            restart()
        }
        if old?.fade != new.fade { applyFade(animated: old != nil) }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = bounds.height / 2
        // 뒤집히지 않은 뷰: y 0 이 알약의 아래 가장자리다.
        rail.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.lineHeight)
        runner.bounds = CGRect(x: 0, y: 0, width: bounds.width * Self.segment, height: Self.lineHeight)
        CATransaction.commit()
        if bounds.width != laidOutWidth {
            laidOutWidth = bounds.width
            restart()
        }
        applyFade(animated: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyFade(animated: false)
    }

    /// 타임라인이 읽던 것처럼 벽시계에서 시작한다: 윙 내용이 바뀌어 새로 만든 트랙도 같은 자리에서 이어 간다.
    private func restart() {
        runner.removeAllAnimations()
        guard let config, bounds.width > 0 else { return }
        let width = bounds.width
        let now = Self.phase()
        // 양 끝 근처에서는 세그먼트가 대부분 잘리고, 멈춘 세그먼트는 온전하게 남는다.
        let shown = config.held ? min(max(frozenPhase, 0.26), 0.74) : now
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        runner.position = CGPoint(x: Self.leading(shown, width: width), y: Self.lineHeight / 2)
        CATransaction.commit()
        guard !config.held, !config.still else { return }

        let travel = CABasicAnimation(keyPath: "position.x")
        travel.fromValue = Self.leading(0, width: width)
        travel.toValue = Self.leading(1, width: width)
        travel.duration = Self.period
        travel.repeatCount = .infinity
        travel.timeOffset = now * Self.period
        travel.isRemovedOnCompletion = false
        if config.maxFrameRate > 0 {
            travel.preferredFrameRateRange = CAFrameRateRange(
                minimum: 30, maximum: config.maxFrameRate, preferred: config.maxFrameRate)
        }
        runner.add(travel, forKey: "travel")
    }

    /// 윙의 SwiftUI 마스크는 NSView 에 닿지 않으므로 선이 같은 페이드를 직접 받는다: 패널 가운데(노치)를 중심으로 한
    /// 폭에 `WingFade` 의 stop 을 깐다.
    private func applyFade(animated: Bool) {
        guard let fade = config?.fade, let layer, let host = window?.contentView else { return }
        guard !fade.isSolid || layer.mask != nil else { return }
        let centre = convert(CGPoint(x: host.bounds.midX, y: 0), from: host).x
        let half = max(abs(centre - bounds.minX), abs(centre - bounds.maxX)) + 1
        let frame = CGRect(x: centre - half, y: 0, width: half * 2, height: bounds.height)
        let stops = fade.stops(width: frame.width)
        let locations = stops.map { NSNumber(value: Double($0.location)) }
        if layer.mask == nil {
            // 불투명으로 먼저 씌워서, 비켜 주기가 거기서부터 움직이게 한다.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fadeMask.frame = frame
            fadeMask.locations = locations
            fadeMask.colors = stops.map { _ in NSColor.white.cgColor }
            layer.mask = fadeMask
            CATransaction.commit()
        }
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.2)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        if fade.isSolid {
            // 불투명으로 돌아감: 되돌아오는 페이드가 끝나면 마스크를 뗀다.
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.config?.fade.isSolid ?? true else { return }
                self.layer?.mask = nil
            }
        }
        fadeMask.frame = frame
        fadeMask.locations = locations
        fadeMask.colors = stops.map { NSColor(white: 1, alpha: $0.opacity).cgColor }
        CATransaction.commit()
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
