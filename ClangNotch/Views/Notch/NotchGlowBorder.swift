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
private struct ClosedToolTrack: View {
    let color: Color
    var isPaused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 숨겨진 노치(전체 화면 앱, Mission Control)는 알파 0일 뿐이다: 타임라인이 보는 사람도 없는
    /// 윙을 초당 25번 계속 다시 그리게 된다.
    @ObservedObject private var ui = UICoordinator.shared
    /// 뷰가 만들어질 때 취하므로, 일시정지 상태로 시작하는 트랙도 첫 프레임부터 이 값을 갖는다.
    @State private var frozenPhase = ClosedToolTrack.phase(at: Date())

    private static func phase(at date: Date) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 25.0, paused: reduceMotion || isPaused || !ui.isVisible)) { timeline in
            // 양 끝 근처에서는 세그먼트가 대부분 잘리고, 멈춘 세그먼트는 온전하게 남는다.
            let phase = isPaused ? min(max(frozenPhase, 0.26), 0.74) : Self.phase(at: timeline.date)
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(NotchPalette.ink.opacity(0.1))
                    Capsule().fill(color)
                        .frame(width: width * 0.35)
                        .offset(x: -width * 0.35 + phase * width * 1.35)
                }
                .frame(height: 1.5)
                .clipShape(Capsule())
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .onChange(of: isPaused) { _, paused in if paused { frozenPhase = Self.phase(at: Date()) } }
    }
}
