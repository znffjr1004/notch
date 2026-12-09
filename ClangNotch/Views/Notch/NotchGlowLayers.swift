import AppKit
import SwiftUI

/// 글로우 테두리의 그리기를 Core Animation으로 한다. 띠의 이동과 색 변화는 렌더 서버에서 디스플레이
/// 주사율로 돌아서 앱이 프레임마다 그리는 것이 없다. SwiftUI 버전은 배터리에서 TimelineView로
/// 15 fps로 다시 그렸고, 밝은 배경화면에서는 띠가 프레임마다 약 10pt씩 눈에 띄게 튀었다(2026-11-09).
struct NotchGlowLayers: NSViewRepresentable, Animatable {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    let glowColor: NSColor
    let brightColor: NSColor
    let secondaryGlowColor: NSColor?
    let secondaryBrightColor: NSColor?
    let tracesOutline: Bool
    /// 시계가 정한 자리에 띠를 멈춰 둔다(동작 줄이기, 숨겨진 노치).
    let paused: Bool
    /// 0이면 디스플레이가 정하고, 배터리 절약 모드에서는 30으로 제한한다.
    let maxFrameRate: Float
    /// 닫힌 윙이 비켜나면 그쪽의 글로우도 함께 사라진다.
    let wingFade: WingFade?
    /// 열리는 곳 표시: 탭이 얼마나 나왔는지, 0…1. 외곽선이 그 둘레를 돈다(`NotchShape`).
    var tabProgress: CGFloat = 0

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { AnimatablePair(AnimatablePair(topCornerRadius, bottomCornerRadius), tabProgress) }
        set { (topCornerRadius, bottomCornerRadius, tabProgress) = (newValue.first.first, newValue.first.second, newValue.second) }
    }

    func makeNSView(context: Context) -> NotchGlowLayerView { NotchGlowLayerView() }

    func updateNSView(_ view: NotchGlowLayerView, context: Context) {
        view.configure(NotchGlowLayerView.Config(
            topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
            glow: glowColor.srgb, bright: brightColor.srgb,
            secondaryGlow: secondaryGlowColor?.srgb, secondaryBright: secondaryBrightColor?.srgb,
            tracesOutline: tracesOutline, paused: paused, maxFrameRate: maxFrameRate, wingFade: wingFade, tabProgress: tabProgress))
    }
}

final class NotchGlowLayerView: NSView {
    struct Config: Equatable {
        var topCornerRadius: CGFloat
        var bottomCornerRadius: CGFloat
        var glow: NSColor
        var bright: NSColor
        var secondaryGlow: NSColor?
        var secondaryBright: NSColor?
        var tracesOutline: Bool
        var paused: Bool
        var maxFrameRate: Float
        var wingFade: WingFade?
        var tabProgress: CGFloat
    }

    /// 닫힌 띠가 노치를 한 번 가로지르는 데 걸리는 초.
    private static let sweepPeriod: Double = 3.0
    /// 닫힌 띠의 폭으로, 노치 폭에 대한 비율.
    private static let bandWidth: CGFloat = 0.45
    /// 열린 노치의 하이라이트가 외곽선 전체를 한 바퀴 도는 데 걸리는 초.
    private static let outlinePeriod: Double = 5.0
    /// 겹쳐진 세그먼트로, (외곽선에서의 비율, 색 불투명도, 밝은 색 여부)이며 가장 넓은 것부터다.
    /// 고르게 단계를 둔 반투명 레이어를 많이 쌓으면 양 끝으로 매끄럽게 사라지고, 거친 몇 겹은
    /// 거칠어 보인다. 밝은 중심부도 같은 식으로 단계를 두었다 — 불투명한 중심 세그먼트 하나는 양 끝이
    /// 뚜렷하게 갈라져 보였다. 각 레이어의 끝이 눈에 보이는 한 단계이므로 단계가 희미하도록 유지한다:
    /// 0.28의 본체 레이어 12개와 0.3의 중심 레이어 6개도 이음매가 보였다.
    private static let outlineLayers: [(length: CGFloat, opacity: CGFloat, isBright: Bool)] =
        (0..<32).map { (0.34 - CGFloat($0) * 0.01, 0.1, false) }
        + (0..<16).map { (0.16 - CGFloat($0) * 0.009, 0.11, true) }
    /// 쌓인 세 개의 할로로, 안쪽부터이며 (블러 반경, 색 불투명도).
    private static let halos: [(radius: CGFloat, opacity: CGFloat)] = [(8, 0.7), (16, 0.4), (24, 0.2)]
    static let lineWidth: CGFloat = 2.5

    private var config: Config?
    /// 안쪽부터이며 각각 다음 것을 안에 담고, 가장 안쪽은 `content`를 담는다.
    private let haloLayers = NotchGlowLayerView.halos.map { _ in CALayer() }
    private let content = CALayer()
    private let band = CAGradientLayer()
    private let bandMask = CAShapeLayer()
    private var traceLayers: [CAShapeLayer] = []
    /// 할로를 담아서 비켜난 윙이 그 번짐까지 포함해 할로를 사라지게 할 수 있다. 마스크는 윙이 사라지는
    /// 동안에만 켜 둔다: 항상 움직이는 글로우에서는 프레임마다 패스 하나의 비용이 든다.
    private let fadeContainer = CALayer()
    private let wingMask = CAGradientLayer()
    /// 할로의 번짐도 잘려 나가지 않고 가장자리 밖에서 사라지도록 뷰보다 넓게 한다.
    private static let wingMaskMargin: CGFloat = 40

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false
        var inner: CALayer = content
        for halo in haloLayers {
            halo.addSublayer(inner)
            halo.shadowOffset = .zero
            halo.shadowOpacity = 1
            inner = halo
        }
        fadeContainer.addSublayer(inner)
        layer?.addSublayer(fadeContainer)
        wingMask.startPoint = CGPoint(x: 0, y: 0.5)
        wingMask.endPoint = CGPoint(x: 1, y: 0.5)
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        band.locations = [0, 0.2, 0.4, 0.5, 0.6, 0.8, 1]
        band.anchorPoint = .zero
        bandMask.fillColor = nil
        bandMask.strokeColor = NSColor.white.cgColor
        bandMask.lineWidth = Self.lineWidth
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { update(rebuild: false) }
    }

    func configure(_ new: Config) {
        guard new != config else { return }
        var sameButFade = new
        sameButFade.wingFade = config?.wingFade
        sameButFade.tabProgress = config?.tabProgress ?? 0
        if sameButFade == config {
            // 윙이 비켜나거나 돌아오는 경우와 그에 맞춰 열리는 곳 표시 탭이 자라 나오는 경우만: 글로우를
            // 다시 시작하지 않고 외곽선을 사라지게 하고 다시 그린다.
            let fadeChanged = new.wingFade != config?.wingFade
            config = new
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyPath(new)
            CATransaction.commit()
            if fadeChanged { applyWingFade(animated: true) }
            return
        }
        let rebuild = new.tracesOutline != config?.tracesOutline
        config = new
        update(rebuild: rebuild)
    }

    // MARK: - 레이아웃

    private func update(rebuild: Bool) {
        guard let config else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if rebuild {
            content.sublayers?.forEach { $0.removeFromSuperlayer() }
            traceLayers = []
            if config.tracesOutline {
                traceLayers = Self.outlineLayers.map { _ in
                    let layer = CAShapeLayer()
                    layer.fillColor = nil
                    layer.lineWidth = Self.lineWidth
                    // Butt 캡: 둥근 캡은 각 레이어의 끝 밖으로 부풀어 이음매를 드러낸다.
                    layer.lineCap = .butt
                    return layer
                }
                traceLayers.forEach(content.addSublayer)
            } else {
                content.addSublayer(band)
            }
            content.mask = config.tracesOutline ? nil : bandMask
        }

        let bounds = self.bounds
        fadeContainer.frame = bounds
        for halo in haloLayers { halo.frame = bounds }
        content.frame = bounds
        applyPath(config)
        startAnimations(config)
        applyWingFade(animated: false)
    }

    private func applyPath(_ config: Config) {
        var shape = NotchShape(topCornerRadius: config.topCornerRadius,
                               bottomCornerRadius: config.bottomCornerRadius, drawsTopEdge: false)
        shape.tabWidth = config.wingFade?.hintWidth ?? 0
        shape.tabProgress = config.tabProgress
        let path = shape.path(in: bounds).cgPath
        if config.tracesOutline {
            for layer in traceLayers {
                layer.frame = bounds
                layer.path = path
            }
        } else {
            bandMask.frame = bounds
            bandMask.path = path
            // 외곽선보다 키워서 하단을 따라가는 선의 바깥쪽 절반과 그 아래의 열리는 곳 표시 탭이
            // 덮이게 한다.
            band.bounds = CGRect(x: 0, y: 0, width: bounds.width * Self.bandWidth,
                                 height: bounds.height + 6 + NotchShape.tabDepth)
        }
    }

    private func applyWingFade(animated: Bool) {
        let fade = config?.wingFade
        let solid = fade?.isSolid ?? true
        guard !solid || fadeContainer.mask != nil else { return }
        let frame = bounds.insetBy(dx: -Self.wingMaskMargin, dy: -Self.wingMaskMargin)
        let stops = (fade ?? WingFade(notchWidth: 0)).stops(width: frame.width)
        let locations = stops.map { NSNumber(value: Double($0.location)) }
        if fadeContainer.mask == nil {
            // 불투명하게 둬서 비켜나는 동작이 거기서부터 애니메이션되게 한다.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            wingMask.frame = frame
            wingMask.locations = locations
            wingMask.colors = stops.map { _ in NSColor.white.cgColor }
            fadeContainer.mask = wingMask
            CATransaction.commit()
        }
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.2)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        if solid {
            // 다시 불투명으로: 되돌아가는 페이드가 끝나면 마스크를 뗀다.
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.config?.wingFade?.isSolid ?? true else { return }
                self.fadeContainer.mask = nil
            }
        }
        wingMask.frame = frame
        wingMask.locations = locations
        wingMask.colors = stops.map { NSColor(white: 1, alpha: $0.opacity).cgColor }
        CATransaction.commit()
    }

    // MARK: - 애니메이션

    private var period: Double { config?.tracesOutline == true ? Self.outlinePeriod : Self.sweepPeriod }

    /// SwiftUI 버전처럼 벽시계에서 시작한다: 노치 상태가 바뀔 때 글로우를 새것으로 바꿔도 같은 자리에서
    /// 이어진다.
    private func startAnimations(_ config: Config) {
        let period = self.period
        let phase = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        let animated: [CALayer] = haloLayers + [band] + traceLayers
        animated.forEach { $0.removeAllAnimations() }

        // 현재 위상의 모델 값: 일시정지 중과 애니메이션 아래에서 보이는 것.
        let mix = config.secondaryGlow == nil ? 0 : Self.smoothstep(0.3, 0.7, phase)
        let glow = Self.blend(config.glow, config.secondaryGlow, mix)
        let bright = Self.blend(config.bright, config.secondaryBright, mix)
        for (halo, style) in zip(haloLayers, Self.halos) {
            halo.shadowRadius = style.radius
            halo.shadowColor = glow.withAlphaComponent(style.opacity).cgColor
        }
        if config.tracesOutline {
            for (layer, style) in zip(traceLayers, Self.outlineLayers) {
                let (from, to) = Self.segment(style.length, at: CGFloat(phase))
                layer.strokeStart = from
                layer.strokeEnd = to
                layer.strokeColor = (style.isBright ? bright : glow).withAlphaComponent(style.opacity).cgColor
            }
        } else {
            band.position = CGPoint(x: Self.bandX(phase, width: bounds.width), y: 0)
            band.colors = Self.bandColors(glow: glow, bright: bright)
        }
        guard !config.paused, bounds.width > 0 else { return }

        func add(_ animation: CAAnimation, to layer: CALayer, key: String) {
            animation.duration = period
            animation.repeatCount = .infinity
            animation.timeOffset = phase * period
            animation.isRemovedOnCompletion = false
            if config.maxFrameRate > 0 {
                animation.preferredFrameRateRange = CAFrameRateRange(
                    minimum: 30, maximum: config.maxFrameRate, preferred: config.maxFrameRate)
            }
            layer.add(animation, forKey: key)
        }

        if config.tracesOutline {
            for (layer, style) in zip(traceLayers, Self.outlineLayers) {
                add(Self.strokeKeyframes("strokeStart", length: style.length, end: false), to: layer, key: "start")
                add(Self.strokeKeyframes("strokeEnd", length: style.length, end: true), to: layer, key: "end")
            }
        } else {
            let travel = CABasicAnimation(keyPath: "position.x")
            travel.fromValue = Self.bandX(0, width: bounds.width)
            travel.toValue = Self.bandX(1, width: bounds.width)
            add(travel, to: band, key: "travel")
        }

        // 띠가 가운데를 지나는 동안 정확히 절반에서 뒤집지 않고 보조 색으로 교차 페이드한다. 감길 때의
        // 되돌림은 띠가 노치 밖에 있을 때 일어나므로 보이지 않는다.
        guard let secondaryGlow = config.secondaryGlow else { return }
        let secondaryBright = config.secondaryBright ?? config.bright
        func colourKeyframes(_ keyPath: String, _ from: Any, _ to: Any) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = [from, from, to, to]
            animation.keyTimes = [0, 0.3, 0.7, 1]
            // 가운데 구간에서 ease in-out으로, 예전 smoothstep과 비슷하다.
            animation.timingFunctions = [CAMediaTimingFunction(name: .linear),
                                         CAMediaTimingFunction(name: .easeInEaseOut),
                                         CAMediaTimingFunction(name: .linear)]
            return animation
        }
        for (halo, style) in zip(haloLayers, Self.halos) {
            add(colourKeyframes("shadowColor", config.glow.withAlphaComponent(style.opacity).cgColor,
                                secondaryGlow.withAlphaComponent(style.opacity).cgColor), to: halo, key: "colour")
        }
        if config.tracesOutline {
            for (layer, style) in zip(traceLayers, Self.outlineLayers) {
                let from = (style.isBright ? config.bright : config.glow).withAlphaComponent(style.opacity).cgColor
                let to = (style.isBright ? secondaryBright : secondaryGlow).withAlphaComponent(style.opacity).cgColor
                add(colourKeyframes("strokeColor", from, to), to: layer, key: "colour")
            }
        } else {
            add(colourKeyframes("colors", Self.bandColors(glow: config.glow, bright: config.bright),
                                Self.bandColors(glow: secondaryGlow, bright: secondaryBright)),
                to: band, key: "colour")
        }
    }

    /// 닫힌 띠는 앞쪽 가장자리 밖에서 시작해 뒤쪽 가장자리 밖으로 완전히 빠져나가며 미끄러진다.
    private static func bandX(_ phase: Double, width: CGFloat) -> CGFloat {
        (CGFloat(phase) * (1 + bandWidth) - bandWidth) * width
    }

    private static func bandColors(glow: NSColor, bright: NSColor) -> [CGColor] {
        [glow.withAlphaComponent(0), glow.withAlphaComponent(0.3), glow, bright, glow,
         glow.withAlphaComponent(0.3), glow.withAlphaComponent(0)].map(\.cgColor)
    }

    /// 한 위상에서의 외곽선 세그먼트 하나. 중심이 외곽선 시작 앞에서 끝 뒤까지 이동한다
    /// (경로는 좌상단에서 시작해 아래로, 가로질러, 위로 올라 우상단에서 끝난다).
    private static func segment(_ length: CGFloat, at phase: CGFloat) -> (CGFloat, CGFloat) {
        let longest = outlineLayers[0].length
        let centre = phase * (1 + longest) - longest / 2
        let from = min(max(centre - length / 2, 0), 1)
        let to = min(max(centre + length / 2, 0), 1)
        return (from, max(from, to))
    }

    /// 한 주기 동안 세그먼트의 시작 또는 끝으로, 외곽선 안으로 클램프한다: 0…1에 들어오고 나가는
    /// 시점 사이는 선형이라 거기의 키프레임이 정확하다.
    private static func strokeKeyframes(_ keyPath: String, length: CGFloat, end: Bool) -> CAKeyframeAnimation {
        let longest = outlineLayers[0].length
        let offset = end ? length / 2 : -length / 2
        // centre(t) + offset이 이 위상들에서 0과 1을 가로지른다.
        let enter = (longest / 2 - offset) / (1 + longest)
        let leave = (1 + longest / 2 - offset) / (1 + longest)
        let times = ([0, enter, leave, 1] as [CGFloat]).map { min(max($0, 0), 1) }
        let value: (CGFloat) -> CGFloat = { t in
            let (from, to) = segment(length, at: t)
            return end ? to : from
        }
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.keyTimes = times.map { NSNumber(value: Double($0)) }
        animation.values = times.map(value)
        animation.calculationMode = .linear
        return animation
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> CGFloat {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return CGFloat(t * t * (3 - 2 * t))
    }

    private static func blend(_ from: NSColor, _ to: NSColor?, _ fraction: CGFloat) -> NSColor {
        guard let to, fraction > 0 else { return from }
        return from.blended(withFraction: fraction, of: to) ?? from
    }
}

private extension NSColor {
    var srgb: NSColor { usingColorSpace(.sRGB) ?? self }
}
