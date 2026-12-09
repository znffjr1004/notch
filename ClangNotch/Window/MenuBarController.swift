import AppKit
import SwiftUI
import Combine

@MainActor
final class MenuBarController: NSObject {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var eventMonitor: Any?
    private var cancellables = Set<AnyCancellable>()
    private var settingsCancellable: AnyCancellable?
    private var animationTimer: Timer?
    private var animationKey: String?
    private var animationFrames: [NSImage] = []
    private var animationIndex = 0
    private var frameCache: [String: [NSImage]] = [:]
    /// 버튼에 올리는 정지 상태 글리프. 세션 목록이 갱신돼도 다시 그리지 않는다.
    private var staticIconKey: String?

    // 작업 중 팔레트. 에이전트가 실행되는 동안 각각 왼쪽에서 오른쪽으로 흐른다.
    private static let claudeColors = [NSColor(srgbRed: 1.0, green: 0.62, blue: 0.18, alpha: 1), NSColor(srgbRed: 1.0, green: 0.31, blue: 0.48, alpha: 1)]
    private static let codexColors = [NSColor(srgbRed: 0.18, green: 0.49, blue: 1.0, alpha: 1), NSColor(srgbRed: 0.15, green: 0.83, blue: 0.90, alpha: 1)]
    private static let bothColors: [NSColor] = [.systemOrange, .systemBlue]
    // 대기는 중간 회색의 같은 노치다. 가는 윤곽선은 주변의 흰색 템플릿 아이콘 옆에서
    // 사라졌다. 대기와 흐르는 상태는 색만으로 구분한다.
    private static let idleGray = NSColor(white: 0.75, alpha: 1)
    private static let frameCount = 10
    private static let frameInterval: TimeInterval = 0.2

    func setup() {
        updateMenuBarVisibility()
        settingsCancellable = AppSettings.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateMenuBarVisibility()
            }

        // 저장된 장소에서 테더링 중이면 아이콘이 빨개진다.
        TetherPlaceMonitor.shared.$activePlaceName
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateIconForCurrentState() }
            .store(in: &cancellables)

        // 키보드가 잠긴 동안에는 사용자가 평소 숨겨 두었더라도 메뉴 막대 아이콘을 강제로
        // 보이게 한다. 노치에 닿을 수 없을 때(예: 전체 화면 앱 뒤) 쓰는 예비 토글이다.
        KeyboardLockManager.shared.$isLocked
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateMenuBarVisibility()
                self?.updateIconForCurrentState()
            }
            .store(in: &cancellables)

        // 아이콘은 에이전트가 하는 일을 따른다.
        // objectWillChange는 변경 전에 발생하므로, 읽기 전에 잠시 안정시킨다.
        Publishers.MergeMany(
            ClaudeCodeManager.shared.objectWillChange.eraseToAnyPublisher(),
            CodexManager.shared.objectWillChange.eraseToAnyPublisher()
        )
        .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.updateIconForCurrentState()
        }
        .store(in: &cancellables)
    }

    private func updateMenuBarVisibility() {
        // 스위치가 결정한다. 잠긴 키보드는 잠겨 있는 동안에만 아이콘을 되살리며, 노치에 닿을
        // 수 없을 때 잠금을 푸는 수단이 된다. 기능이 켜져 있기만 해도 계속 띄웠더니 스위치가
        // 아무 일도 하지 않았다.
        let shouldShow = AppSettings.shared.showMenuBarItem || KeyboardLockManager.shared.isLocked
        if shouldShow {
            if statusItem == nil {
                setupStatusItemAndPopover()
                updateIconForCurrentState()
            }
        } else if let statusItem {
            stopAnimation()
            closePopover()
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
            if let eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
                self.eventMonitor = nil
            }
            popover = nil
        }
    }

    private func setupStatusItemAndPopover() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem?.button {
            button.image = Self.notchGlyph(colors: [Self.idleGray])
            staticIconKey = "idle"
            button.action = #selector(togglePopover)
            button.target = self
        }

        let popover = NSPopover()
        popover.contentSize = NSSize(width: 300, height: 400)
        popover.behavior = .transient
        popover.animates = true
        // 사용량 카드는 노치와 공유하며 어두운 표면에 맞춰 그려진다.
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentViewController = NSHostingController(rootView: AgentMenuBarContentView())
        self.popover = popover

        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.closePopover()
        }
    }

    private func updateIconForCurrentState() {
        guard statusItem != nil else { return }
        updateIcon(for: MenuBarActivity.current)
    }

    private func updateIcon(for activity: MenuBarActivity) {
        guard let button = statusItem?.button else { return }

        // 키보드 잠금이 우선한다. 드롭다운을 열지 않고도 한눈에 보이길 원하기 때문이다.
        if KeyboardLockManager.shared.isLocked {
            // 안 그러면 작업 그라디언트의 다음 프레임이 잠금 위에 덧그려진다.
            stopAnimation()
            var lockConfig = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            lockConfig = lockConfig.applying(.init(paletteColors: [.systemGreen]))
            button.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Keyboard Locked")?
                .withSymbolConfiguration(lockConfig)
            staticIconKey = "lock"
            return
        }

        // 저장된 장소에서의 테더링은 끝날 때까지 빨갛게 유지된다. 안 그러면 놓치기 쉽다.
        if TetherPlaceMonitor.shared.activePlaceName != nil {
            stopAnimation()
            if staticIconKey != "red" {
                button.image = Self.notchGlyph(colors: [.systemRed])
                staticIconKey = "red"
            }
            return
        }

        // 회색 노치는 대기를 뜻한다. 에이전트가 작업하는 동안에는 노치를 가로질러 흐르는
        // 그라디언트가 입혀진다. Claude는 주황→분홍, Codex는 파랑→청록, 둘 다 실행 중이면
        // 주황↔파랑이고, 하나가 사용자를 기다리면 단색 빨강으로 바뀐다. 색은 이미지에 구워져
        // 있다. 이 상태 버튼은 템플릿 마스킹과 contentTintColor를 무시하기 때문이다.
        switch activity {
        case .idle:
            stopAnimation()
            if staticIconKey != "idle" {
                button.image = Self.notchGlyph(colors: [Self.idleGray])
                staticIconKey = "idle"
            }
        case .working(let claude, let codex, _):
            let key: String
            let colors: [NSColor]
            if claude && codex { key = "both"; colors = Self.bothColors }
            else if claude { key = "claude"; colors = Self.claudeColors }
            else { key = "codex"; colors = Self.codexColors }
            staticIconKey = nil
            startAnimation(key: key, colors: colors)
        case .needsPermission, .awaitingAnswer:
            stopAnimation()
            if staticIconKey != "red" {
                button.image = Self.notchGlyph(colors: [.systemRed])
                staticIconKey = "red"
            }
        }
    }

    /// 프레임은 팔레트마다 한 번만 렌더링하고 이후에는 교체만 하지만, 교체할 때마다 메뉴
    /// 막대가 버튼의 복사본을 다시 그린다. 10 fps에서는 에이전트가 작업하는 동안 앱에서 가장
    /// 큰 CPU 비용이었다. 같은 2초 루프를 5 fps로 돌린다(2026-10-29). 절전 모드로는 일부러
    /// 멈추지 않는다. 사용자가 움직임이 유지되길 원한다.
    private func startAnimation(key: String, colors: [NSColor]) {
        if animationKey == key, animationTimer != nil { return }
        stopAnimation()
        if frameCache[key] == nil {
            frameCache[key] = (0..<Self.frameCount).map { frame in
                Self.notchGlyph(colors: colors, phase: CGFloat(frame) / CGFloat(Self.frameCount))
            }
        }
        animationKey = key
        animationFrames = frameCache[key] ?? []
        animationIndex = 0
        statusItem?.button?.image = animationFrames.first
        guard animationFrames.count > 1 else { return }
        let timer = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                // stopAnimation()이 타이머 발화와 이 태스크 실행 사이에 프레임을 비울 수 있다.
                // 여기서 `% 0`이 2026-09-22에 UI 전체를 트랩시켰다.
                guard let self, let button = self.statusItem?.button, !self.animationFrames.isEmpty else { return }
                self.animationIndex = (self.animationIndex + 1) % self.animationFrames.count
                button.image = self.animationFrames[self.animationIndex]
            }
        }
        // .common은 메뉴와 팝오버가 이벤트를 추적하는 동안에도 계속 움직이게 한다.
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func stopAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        animationKey = nil
        animationFrames = []
    }

    /// 앱 자체의 실루엣. 노치가 매달린 메뉴 막대 한 조각을 1x, 2x로 래스터라이즈한다.
    /// 두 색이 왼쪽에서 오른쪽으로 반복되는 그라디언트로 채워지며, `phase`(0..<1)가 이를
    /// 한 주기만큼 밀어 연속 프레임이 끊김 없이 루프된다.
    private static func notchGlyph(colors: [NSColor], phase: CGFloat = 0) -> NSImage {
        let side: CGFloat = 18
        let image = NSImage(size: NSSize(width: side, height: side))
        for scale in [1.0, 2.0] as [CGFloat] {
            let pixels = Int(side * scale)
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            rep.size = image.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            // 아래 경로 좌표는 y 아래 방향이고, 비트맵 컨텍스트는 y 위 방향이다.
            context.cgContext.translateBy(x: 0, y: CGFloat(pixels))
            context.cgContext.scaleBy(x: scale, y: -scale)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 1.5, y: 5))
            path.line(to: NSPoint(x: 16.5, y: 5))
            path.line(to: NSPoint(x: 16.5, y: 7.5))
            path.line(to: NSPoint(x: 13, y: 7.5))
            path.appendArc(from: NSPoint(x: 13, y: 13), to: NSPoint(x: 5, y: 13), radius: 3)
            path.appendArc(from: NSPoint(x: 5, y: 13), to: NSPoint(x: 5, y: 7.5), radius: 3)
            path.line(to: NSPoint(x: 5, y: 7.5))
            path.line(to: NSPoint(x: 1.5, y: 7.5))
            path.close()
            colors[0].set()
            if colors.count > 1,
               let gradient = NSGradient(colorsAndLocations: (colors[0], 0), (colors[1], 0.25), (colors[0], 0.5),
                                         (colors[1], 0.75), (colors[0], 1)) {
                // 글리프 너비의 4배에 걸친 두 주기. 보이는 창이 그 밖으로 나가지 않도록 한 주기만큼
                // 왼쪽에서 시작하며, phase가 커지면 패턴이 오른쪽으로 밀린다.
                path.addClip()
                let bounds = path.bounds
                let period = bounds.width * 2
                gradient.draw(in: NSRect(x: bounds.minX - period + phase * period, y: bounds.minY,
                                         width: period * 2, height: bounds.height), angle: 0)
            } else {
                path.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            image.addRepresentation(rep)
        }
        image.accessibilityDescription = "ClangNotch"
        return image
    }

    @objc private func togglePopover() {
        guard let popover = popover, let button = statusItem?.button else { return }

        if popover.isShown {
            closePopover()
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func closePopover() {
        popover?.performClose(nil)
    }

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}
