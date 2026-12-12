import AVFoundation
import AppKit
import SwiftUI

/// 에어팟 드롭다운의 드롭이 배치되는 크기들로, 좌상단 원점이며 패널 전체 기준이다.
struct AirPodsBlobGeometry {
    let size: CGSize
    /// 노치가 끝나는 곳.
    let menuBar: CGFloat
    /// 카드가 쉬는 위치의 상단.
    let cardTop: CGFloat
    let card: CGSize
    /// 카메라 하우징의 폭, 또는 하우징이 없는 화면에서 ClangNotch가 그리는 노치의 폭.
    /// 메뉴 막대 하단 가장자리보다 위에서는 블롭이 그 안에서만 보일 수 있다.
    let notchWidth: CGFloat
    /// 카메라 하우징이 목의 위쪽을 가린다. 하우징이 없으면 목이 화면 상단 가장자리 위에서 시작하므로
    /// 블롭이 거기서 끝까지 매달린다: 메뉴 막대 안에서 시작하면 가시처럼 튀어나왔고, 카드가 떨어져 나간
    /// 둥근 상자처럼 위로 떠올랐다(2026-11-10 녹화).
    let hasHousing: Bool
}

/// 패널의 내용물. 카드와 목은 노치 색의 Core Animation 셰이프 레이어 두 개라서 드롭이 렌더 서버에서
/// 디스플레이 주사율로 움직인다. 이름·렌더 이미지·레벨은 그 위의 SwiftUI다. (2026-11-09: 블러 +
/// 알파 임계값을 쓴 SwiftUI Canvas는 메인 스레드에서 매 프레임 돌아 끊겼다.)
@MainActor
final class AirPodsDropdownContainer: NSView {
    private let cardLayer = CAShapeLayer()
    private let neckLayer = CAShapeLayer()
    /// 두 셰이프를 함께 담아 마스크 하나로 메뉴 막대 밖에 머물게 한다: 노치 폭 안쪽을 빼고는 하단
    /// 가장자리 위에 아무것도 없다. 이게 없으면 블롭이 메뉴 막대 위로 노치 양옆을 넘어 그려졌다
    /// (2026-11-09 녹화).
    private let blobLayer = CALayer()
    private let blobMask = CAShapeLayer()
    private let hosting: FirstClickHostingView<AirPodsDropdownContent>
    /// 노치 자체 패널과 같다: 이게 없으면 카드가 떨어지는 동안 Stage Manager나 데스크톱을 전환할 때
    /// 드롭이 잠시 멈추고 카드가 분리됐다(사용자, 2026-11-12).
    private let keepalive = StageSwitchKeepalive(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
    private var keepalivePresented = false
    private var geometry: AirPodsBlobGeometry?
    private var settled = false
    /// 리퀴드 글래스: SwiftUI 가 카드를 유리로 그리고(`DropGlassBackground`) 셰이프는 비운다.
    private var glass = false

    private static let corner: CGFloat = 26
    private static let samples = 48

    init(model: AirPodsDropdown) {
        hosting = FirstClickHostingView(rootView: AirPodsDropdownContent(model: model))
        super.init(frame: .zero)
        wantsLayer = true
        // 유리 방울은 내려오는 동안 카드 자기 프레임 위(노치 뒤)에서 시작한다.
        hosting.wantsLayer = true
        hosting.layer?.masksToBounds = false
        blobLayer.addSublayer(neckLayer)
        blobLayer.addSublayer(cardLayer)
        blobLayer.mask = blobMask
        layer?.addSublayer(blobLayer)
        addSubview(hosting)
        addSubview(keepalive)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 패널이 방금 전체 프레임 크기가 됐다. keepalive 는 드롭마다가 아니라 패널의 첫 드롭에서만 present 한다:
    /// present 마다 Metal 이 GPU 메모리 약 68MB 를 드롭하는 1초 동안 잡았다(업스트림 9f6c851, 곡 바뀔 때마다 튀던 메모리).
    func drop(_ geometry: AirPodsBlobGeometry, color: CGColor, glass: Bool) {
        if !keepalivePresented {
            keepalive.presentClearFrame()
            keepalivePresented = true
        }
        self.geometry = geometry
        self.glass = glass
        settled = false
        cardLayer.fillColor = color
        neckLayer.fillColor = color
        if glass { clearShapes() } else { animate(from: 0, to: 1, duration: AirPodsDropdown.dropDuration, easeOut: false) }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func clearShapes() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [cardLayer, neckLayer] {
            shape.removeAllAnimations()
            shape.path = nil
        }
        CATransaction.commit()
    }

    /// 패널이 방금 카드 크기로 줄었다.
    func settle() {
        settled = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blobLayer.frame = bounds
        blobMask.path = CGPath(rect: bounds, transform: nil)
        for shape in [cardLayer, neckLayer] {
            shape.removeAllAnimations()
            shape.frame = bounds
        }
        cardLayer.path = glass ? nil : CGPath(roundedRect: bounds, cornerWidth: Self.corner, cornerHeight: Self.corner, transform: nil)
        neckLayer.path = nil
        CATransaction.commit()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// 패널이 방금 전체 프레임 크기로 다시 커졌다. `from`은 블롭이 내려와 있던 거리다.
    func rise(_ geometry: AirPodsBlobGeometry, from: Double) {
        self.geometry = geometry
        settled = false
        if !glass { animate(from: from, to: 0, duration: AirPodsDropdown.riseDuration * from, easeOut: true) }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        super.layout()
        if settled || geometry == nil {
            // 유리 카드의 패널은 그림자 자리만큼 옆·아래로 넓다(`AirPodsDropdown.cardFrame`).
            let m = settled ? AirPodsDropdown.shadowRoom(glass: glass) : 0
            hosting.frame = NSRect(x: m, y: m, width: bounds.width - m * 2, height: bounds.height - m)
        } else if let g = geometry {
            // AppKit의 원점은 좌하단이다.
            hosting.frame = NSRect(x: (bounds.width - g.card.width) / 2, y: bounds.height - g.cardTop - g.card.height,
                                   width: g.card.width, height: g.card.height)
        }
    }

    private func animate(from start: Double, to end: Double, duration: TimeInterval, easeOut: Bool) {
        guard let g = geometry, duration > 0 else { return }
        let steps = (0...Self.samples).map { start + (end - start) * Double($0) / Double(Self.samples) }
        let paths = steps.map { Self.paths(g, at: $0) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blobLayer.frame = CGRect(origin: .zero, size: g.size)
        let mask = CGMutablePath()
        mask.addRect(CGRect(x: 0, y: 0, width: g.size.width, height: g.size.height - g.menuBar))   // 메뉴 막대 아래(AppKit은 y가 위로)
        if g.notchWidth > 0 {
            mask.addRect(CGRect(x: (g.size.width - g.notchWidth) / 2, y: g.size.height - g.menuBar,
                                width: g.notchWidth, height: g.menuBar))
        }
        blobMask.path = mask
        for (shape, values) in [(cardLayer, paths.map(\.card)), (neckLayer, paths.map(\.neck))] {
            shape.removeAllAnimations()
            shape.frame = CGRect(origin: .zero, size: g.size)
            shape.path = values.last
            let animation = CAKeyframeAnimation(keyPath: "path")
            animation.values = values
            animation.duration = duration
            animation.calculationMode = .linear
            if easeOut { animation.timingFunction = CAMediaTimingFunction(name: .easeIn) }
            shape.add(animation, forKey: "drop")
        }
        CATransaction.commit()
    }

    // MARK: - 셰이프

    /// HTML 목업을 따른 키프레임(포인트 단위): 카드가 노치에서 아래로 부풀며 나오고(메뉴 막대 아래로
    /// 내려가기 전에는 노치보다 넓지 않다), 목이 가늘어지다 끊기고, 카드가 살짝 넘쳤다가 자리 잡는다.
    private static func paths(_ g: AirPodsBlobGeometry, at t: Double) -> (card: CGPath, neck: CGPath) {
        let w = g.card.width, h = g.card.height, mb = g.menuBar, top = g.cardTop
        let card = sample([(0, mb - 100, 110, 70), (0.25, mb - 20, 160, 120), (0.38, mb, 180, 150),
                           (0.5, mb + 2, w * 0.92, h * 0.9), (0.68, top + 10, w, h), (1, top, w, h)], at: t) // 상단, 폭, 높이
        let neck = sample([(0, 90, 70, 70), (0.38, 150, 130, 170), (0.5, 150, 110, 170), (0.6, 110, 30, 120),
                           (0.68, 50, 0, 40), (0.74, 0, 0, 0), (1, 0, 0, 0)], at: t)         // 상단 폭, 허리, 하단 폭

        let mid = g.size.width / 2
        let rect = CGRect(x: mid - card.1 / 2, y: card.0, width: card.1, height: card.2)
        let radius = min(corner, rect.width / 2 - 0.5, rect.height / 2 - 0.5)
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: g.size.height)
        var transform = flip
        let cardPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: &transform)

        // 카메라 하우징 안쪽에서 카드의 위쪽 가장자리까지. 양옆이 허리 쪽으로 오목해졌다가 카드와 만나는
        // 곳에서 퍼져 하나의 방울처럼 보이며, 두 레이어 사이에 이음매가 보이지 않도록 카드와 2pt 겹친다.
        let topY = g.hasHousing ? mb - 14 : -20, bottomY = rect.minY + 2
        // 하우징이 없으면 목 전체가 보이는데, 전체 폭에서는 굵은 줄기가 다시 들어가는 것처럼
        // 보였다(사용자, 2026-11-10): 위는 더 좁고 가운데는 잘록하게 했다.
        let topHalf = neck.0 * (g.hasHousing ? 1 : 0.8) / 2, waist = neck.1 * (g.hasHousing ? 1 : 0.5) / 2
        let bottomHalf = min(neck.2, rect.width - 2 * radius) / 2
        let neckPath = CGMutablePath()
        neckPath.move(to: CGPoint(x: mid - topHalf, y: topY), transform: flip)
        neckPath.addLine(to: CGPoint(x: mid + topHalf, y: topY), transform: flip)
        neckPath.addCurve(to: CGPoint(x: mid + bottomHalf, y: bottomY),
                          control1: CGPoint(x: mid + waist, y: topY), control2: CGPoint(x: mid + waist, y: bottomY),
                          transform: flip)
        neckPath.addLine(to: CGPoint(x: mid - bottomHalf, y: bottomY), transform: flip)
        neckPath.addCurve(to: CGPoint(x: mid - topHalf, y: topY),
                          control1: CGPoint(x: mid - waist, y: bottomY), control2: CGPoint(x: mid - waist, y: topY),
                          transform: flip)
        neckPath.closeSubpath()
        return (cardPath, neckPath)
    }

    /// 구간마다 smoothstep을 적용하는 구간별 보간.
    private static func sample(_ keys: [(Double, CGFloat, CGFloat, CGFloat)], at t: Double) -> (CGFloat, CGFloat, CGFloat) {
        guard let next = keys.firstIndex(where: { $0.0 >= t }), next > 0 else { return (keys[0].1, keys[0].2, keys[0].3) }
        let a = keys[next - 1], b = keys[next]
        let raw = (t - a.0) / max(b.0 - a.0, 0.0001)
        let s = CGFloat(raw * raw * (3 - 2 * raw))
        return (a.1 + (b.1 - a.1) * s, a.2 + (b.2 - a.2) * s, a.3 + (b.3 - a.3) * s)
    }
}

/// 앱이 활성 상태인 일이 드물어서, 첫 클릭이 창 활성화에 쓰이지 않고 카드에 닿아야 한다.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 이름, X, Apple의 렌더 이미지, 레벨을 카드 위에 겹쳐 놓은 것.
struct AirPodsDropdownContent: View {
    @ObservedObject var model: AirPodsDropdown
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var appearance = NotchAppearance.shared

    var body: some View {
        let visible = model.contentVisible
        Group {
            if let media = model.card?.media {
                MediaDropdownCardContent(playing: media, visible: visible)
                    .frame(width: AirPodsDropdown.mediaCardSize.width, height: AirPodsDropdown.mediaCardSize.height)
                    .clipped()
            } else if let card = model.card {
                VStack(spacing: 0) {
                    ZStack {
                        Text(card.name)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 40)
                        HStack {
                            Spacer()
                            Button { model.dismiss() } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, height: 22)
                                    .background(Circle().fill(.primary.opacity(0.12)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 14)
                    .padding(.horizontal, 16)

                    Spacer(minLength: 0)

                    let kind = AirPodsArt.kind(for: card.productID)
                    let split = kind == .buds && card.symbol == nil && card.splitsBuds
                    HStack(alignment: .bottom, spacing: split ? 26 : 40) {
                        if split {
                            // 한 버드는 케이스에서 충전 중이고 다른 하나는 나와 있다: 각자 배터리가 따로 있다.
                            ForEach(["L", "R"], id: \.self) { side in
                                let left = side == "L"
                                item(AirPodsArt.singleBud(for: card.productID, left: left),
                                     symbol: AirPodsArt.deviceSymbol(for: card.productID), height: 58,
                                     level: left ? card.leftLevel : card.rightLevel,
                                     charging: left ? card.leftCharging : card.rightCharging,
                                     visible: visible, delay: left ? 0 : 0.05, bounceKey: "split")
                                // 페어가 분리된다: 각 버드가 가운데에서 옆으로 튀어나온다.
                                .transition(.asymmetric(
                                    insertion: .offset(x: left ? 34 : -34).combined(with: .scale(scale: 0.7, anchor: .bottom))
                                        .combined(with: .opacity),
                                    removal: .offset(x: left ? 34 : -34).combined(with: .opacity)))
                            }
                        } else {
                            let art = card.isThisMac ? AirPodsArt.thisMac
                                : card.side.map { AirPodsArt.singleBud(for: card.productID, left: $0 == "L") }
                                ?? AirPodsArt.frontPair(for: card.productID)
                                ?? AirPodsArt.device(for: card.productID, color: card.color)
                            let charging = card.side.map { $0 == "L" ? card.leftCharging : card.rightCharging }
                                ?? (card.leftCharging && card.rightCharging)
                            // 페어(버드 하나가 아니라)와 Max는 macOS 자체 배너처럼 돈다.
                            let video = card.side == nil && card.symbol == nil && !card.isThisMac
                                ? AirPodsArt.bannerVideo(for: card.productID, color: card.color) : nil
                            item(art, symbol: card.isThisMac ? "laptopcomputer"
                                    : card.symbol ?? AirPodsArt.deviceSymbol(for: card.productID),
                                 height: video != nil ? 100 : kind == .headphones || card.symbol != nil || card.isThisMac ? 92 : 58,
                                 video: video, level: card.level,
                                 charging: charging, visible: visible, delay: 0,
                                 bounceKey: card.side ?? "both")
                            .transition(.scale(scale: 0.75, anchor: .bottom).combined(with: .opacity))
                        }
                        if kind == .buds, let caseLevel = card.caseLevel {
                            let caseVideo = AirPodsArt.bannerVideo(for: card.productID, isCase: true, color: card.color)
                            item(AirPodsArt.chargingCase, symbol: "airpods.chargingcase",
                                 height: caseVideo != nil ? 100 : 62, video: caseVideo, level: caseLevel,
                                 charging: card.caseCharging, visible: visible, delay: 0.1)
                        }
                    }
                    // L과 R로 갈라지거나 다시 페어로 합쳐질 때 탄성 있게 튄다.
                    .animation(.spring(response: 0.5, dampingFraction: 0.58), value: split)
                    .padding(.bottom, 16)
                }
                .opacity(visible ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: visible)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 패널은 안정된 뒤, 정확히 카드 크기일 때만 클릭을 받는다.
        .contentShape(Rectangle())
        // 기기 카드는 배터리 탭을, 미디어 드롭다운은 재생 중인 앱을 연다.
        .onTapGesture { model.openBatteryTab() }
        // 눌러서 노치 쪽으로 밀어 올리면 노치 안으로 돌아간다. 고정된 카드는 대신 움직인다.
        .simultaneousGesture(DragGesture(minimumDistance: 3)
            .onChanged { drag in
                if model.pinned { model.drag(ended: false) } else if drag.translation.height < -12 { model.dismiss() }
            }
            .onEnded { _ in model.drag(ended: true) })
        .onHover { model.setHovering($0) }
        .background(alignment: .topLeading) {
            if let glass = model.glass {
                DropGlassBackground(glass: glass, open: model.glassOpen, size: model.cardSize)
            }
        }
        .environment(\.colorScheme, model.glass?.scheme ?? appearance.theme(settings).scheme)
    }

    private static let artBox: CGFloat = 100

    private func item(_ image: NSImage?, symbol: String, height: CGFloat, video: URL? = nil, level: Int?,
                      charging: Bool = false, visible: Bool, delay: Double, bounceKey: String = "") -> some View {
        VStack(spacing: 6) {
            Group {
                if let video {
                    LoopingVideo(url: video).frame(width: height)
                } else if let image {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                } else {
                    Image(systemName: symbol).resizable().scaledToFit().foregroundStyle(.secondary)
                        .padding(height * 0.12)
                }
            }
            .frame(height: height)
            .scaleEffect(visible ? 1 : 0.82, anchor: .bottom)
            .offset(y: visible ? 0 : 8)
            .opacity(visible ? 1 : 0)
            .animation(.spring(response: 0.45, dampingFraction: 0.62).delay(delay), value: visible)
            // 버드 하나가 들어가고 이어서 두 번째가 들어간다: 그림이 페어로 바뀌면서 버드가 튄다.
            .keyframeAnimator(initialValue: CGFloat(1), trigger: bounceKey) { view, scale in
                view.scaleEffect(scale, anchor: .bottom)
            } keyframes: { _ in
                SpringKeyframe(0.8, duration: 0.08)
                SpringKeyframe(1.16, duration: 0.18, spring: .snappy)
                SpringKeyframe(0.95, duration: 0.14)
                SpringKeyframe(1, duration: 0.3, spring: .bouncy)
            }
            // 모든 그림이 같은 박스 안에서 가운데 정렬된다: 가만히 있는 버드가 돌아가는 케이스보다
            // 짧아도 배터리 위로 가라앉지 않고 케이스와 높이를 맞춘다.
            .frame(height: Self.artBox)

            if let level {
                AirPodsBatteryGlyph(level: level, charging: charging)
                Text("\(level)%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// iOS의 작은 배터리: 외곽선, 레벨만큼 채움, 돌기. 색은 기기 줄과 같다.
private struct AirPodsBatteryGlyph: View {
    let level: Int
    /// 충전 중에는 채움 위에 어두운 회색 번개.
    var charging = false

    private var bolt: some View {
        Image(systemName: "bolt.fill").font(.system(size: 10.5, weight: .heavy))
    }

    var body: some View {
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary, lineWidth: 1)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(level <= 20 ? Color.red : level <= 40 ? Color.yellow : Color.green)
                    .frame(width: max(2, 20 * CGFloat(min(level, 100)) / 100))   // 안쪽: 24 - 2 × 2 패딩
                    .padding(2)
            }
            .frame(width: 24, height: 11)
            .overlay {
                if charging {
                    // iOS의 모양: 배터리 높이만큼 큰 어두운 번개를, 그 둘레에 같은 심볼을 사방으로 1포인트씩 키워 그린
                    // 밝은 테두리로 채움에서 도려낸다.
                    ZStack {
                        ForEach(0..<16, id: \.self) { i in
                            let angle = Double(i) * .pi / 8
                            bolt.foregroundStyle(Color(white: 0.95))
                                .offset(x: cos(angle), y: sin(angle))
                        }
                        bolt.foregroundStyle(Color(white: 0.22))
                    }
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: charging)
            RoundedRectangle(cornerRadius: 1).fill(.secondary).frame(width: 1.5, height: 4)
        }
    }
}

/// 리퀴드 글래스 카드: 노치 아래의 유리 방울이 카드로 부푼다(업스트림 3b5ab48, 닫기 구슬 없이).
private struct DropGlassBackground: View {
    let glass: NotchDropGlass
    let open: Bool
    let size: CGSize

    private static let seed: CGFloat = 22

    var body: some View {
        if #available(macOS 26, *) {
            let side = open ? size : CGSize(width: Self.seed, height: Self.seed)
            GlassEffectContainer {
                Color.clear
                    .frame(width: side.width, height: side.height)
                    .notchDropGlass(glass, in: RoundedRectangle(cornerRadius: min(26, side.height / 2), style: .continuous))
                    // 접힌 방울은 노치 뒤, 카드 자리 위에서 기다린다.
                    .offset(y: open ? 0 : -(AirPodsDropdown.gapBelowMenuBar + Self.seed))
                    .frame(width: size.width, height: size.height, alignment: .top)
            }
            .allowsHitTesting(false)
        }
    }
}

/// macOS AirPods 배너 루프 하나로, 소리 없이 계속 돌며 영상이 있는 곳은 투명하다(알파가 있는
/// HEVC). 카드가 떠 있는 동안에만 재생한다.
private struct LoopingVideo: NSViewRepresentable {
    let url: URL

    final class PlayerView: NSView {
        let player = AVQueuePlayer()
        var looper: AVPlayerLooper?
        var url: URL?
        private let playerLayer = AVPlayerLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            playerLayer.player = player
            playerLayer.videoGravity = .resizeAspect
            playerLayer.backgroundColor = NSColor.clear.cgColor
            layer?.addSublayer(playerLayer)
            player.isMuted = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }

        func play(_ url: URL) {
            guard url != self.url else { return }
            self.url = url
            player.removeAllItems()
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            player.play()
        }
    }

    func makeNSView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.play(url)
        return view
    }

    func updateNSView(_ view: PlayerView, context: Context) { view.play(url) }

    static func dismantleNSView(_ view: PlayerView, coordinator: ()) {
        view.player.pause()
        view.looper = nil
    }
}
