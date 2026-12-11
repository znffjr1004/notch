import AppKit
import SwiftUI
import Combine

@MainActor
public final class UICoordinator: ObservableObject {
    public static let shared = UICoordinator()

    @Published private(set) var isVisible: Bool = true
    /// 커서 아래의 닫힌 윙. 비켜 주고(`WingFade`) 클릭을 통과시킨다.
    @Published private(set) var hoveredWing: NotchWing?

    private var notchPanel: NotchPanel?
    private var menuBarController: MenuBarController?

    private init() {
        observeFullScreen()
        observeScreenChanges()
        observeMouse()
    }

    // MARK: - 클릭 통과

    private var mouseTimer: Timer?
    private var mouseMonitors: [Any] = []
    private(set) var cursorOverNotch = false
    /// 다른 앱에서 왼쪽 버튼이 눌린 곳. 다시 올라올 때까지.
    private var outsidePressStart: CGPoint?
    /// 닫힌 노치가 윙을 보여 주는 동안 물리 노치의 너비. 아니면 nil. 그 가운데 부분만 노치를 열고, 그 너머의 윙은
    /// 아래 메뉴 막대를 위해 비켜 준다.
    private var wingsBeyond: CGFloat?

    /// 노치 창은 크고 투명한 영역을 덮는다. 창이 아래 앱으로 클릭을 흘려보내려면 `ignoresMouseEvents == true` 여야 한다
    /// (hitTest 에서 nil 을 반환하는 것만으로는 충분하지 않다). 그래서 커서를 추적하다가 상호작용하는 노치 영역 위에
    /// 있을 때만 이벤트를 받는다.
    private func observeMouse() {
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            self?.updateCursorState()
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.updateCursorState()
            return event
        }
        // 왼쪽 클릭은 눌린 곳에서 다시 올라올 때만 열린 노치를 닫는다: 드래그로 바뀐 클릭(선반으로 가는 파일)은 노치를
        // 열어 둔다.
        let clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] event in
            switch event.type {
            case .leftMouseDown:
                self?.outsidePressStart = NSEvent.mouseLocation
            case .leftMouseUp:
                guard let start = self?.outsidePressStart else { return }
                self?.outsidePressStart = nil
                if outsidePressIsClick(from: start, to: NSEvent.mouseLocation) {
                    NotificationCenter.default.post(name: .notchClickedOutside, object: nil)
                }
            default:
                NotificationCenter.default.post(name: .notchClickedOutside, object: nil)
            }
        }
        // 다른 앱에서 끌어 온 파일은 mouseMoved 를 보내지 않는다: 드래그를 따라가서 커서가 노치 위에 오자마자
        // 노치가 파일을 받게 한다(파일 선반).
        let drags = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] _ in
            self?.updateCursorState()
        }
        mouseMonitors = [global, local, clicks, drags].compactMap { $0 }
        // 이동 이벤트 없이 커서가 멈춰 있을 때를 위한 대체 경로.
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateCursorState() }
        }
    }

    /// 클릭 통과를 즉시 다시 평가한다. 모달 경고창이 자체 run loop 를 돌리는 동안에는 0.2초 폴링이 실행되지 않으므로,
    /// 경고창을 여는 호출자는 먼저 마우스를 놓아 준다.
    func refreshClickThrough() {
        updateCursorState()
    }

    private func updateCursorState() {
        guard let panel = notchPanel else { return }
        guard isVisible else { return }
        let f = panel.frame
        let w = panel.notchInteractiveSize.width
        let h = panel.notchInteractiveSize.height
        // 상호작용 영역: 패널 안 상단 중앙(화면 좌표, 좌하단 원점).
        // 화면 상단 위로 확장(+20)해서, 맨 위 가장자리로 휙 올린 커서도 포함되게 한다 — contains() 는 maxY 를 제외하고
        // 커서는 화면 상단에 고정되기 때문이다.
        let region = CGRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h + 20)
        // 1초 가시성 폴링은 Mission Control 이 나타나는 것보다 최대 1초 늦을 수 있고, 그때가 바로 커서가 맨 위로 달려가는
        // 때다. `&&` 는 단락 평가하므로 창 목록 확인은 커서가 실제로 노치 위에 있을 때만 실행된다.
        let mouse = NSEvent.mouseLocation
        // 화면 어디서든 마우스를 움직일 때마다 여기로 온다: 노치 상자 밖이면 모양을 만들지 않고 끝낸다(이 경로가 이 함수
        // 비용의 대부분이었다).
        var over = false
        var wing: NotchWing?
        let besidePoint = CGPoint(x: mouse.x - region.minX, y: f.maxY - mouse.y)
        if panel.notchInteractiveBeside.contains(where: { $0.contains(besidePoint) }) {
            over = !MissionControlDetector.isActive()
        } else if region.contains(mouse) {
            let localPoint = CGPoint(x: mouse.x - region.minX, y: max(0.001, f.maxY - mouse.y))
            let insideShape = panel.notchInteractiveShape?.path(in: CGRect(origin: .zero, size: panel.notchInteractiveSize))
                .contains(localPoint) ?? true
            if insideShape, let notchWidth = wingsBeyond, abs(mouse.x - region.midX) > notchWidth / 2 {
                // 닫힌 윙 위: 윙이 비켜 주고, 클릭은 그 아래 메뉴 막대로 간다.
                wing = mouse.x < region.midX ? .left : .right
            } else {
                over = insideShape && !MissionControlDetector.isActive()
            }
        }
        if wing != hoveredWing { hoveredWing = wing }

        panel.ignoresMouseEvents = !over
        if over != cursorOverNotch {
            cursorOverNotch = over
            NotificationCenter.default.post(
                name: over ? .notchCursorEntered : .notchCursorExited, object: nil)
        }
    }

    // MARK: - 디스플레이 변경

    /// 모니터가 연결/해제될 때 노치를 내장 노치 디스플레이로 다시 옮긴다(안 그러면 화면 밖에 있거나 어긋난다).
    private func observeScreenChanges() {
        // 디스플레이가 생기거나 없어지는 경우, 또는 설정 › 노치 › 표시에서 다른 디스플레이를 고른 경우.
        for name in [NSApplication.didChangeScreenParametersNotification, .notchDisplayDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))  // 화면 목록이 안정되길 기다린다
                    self?.handleScreenChange()
                }
            }
        }
    }

    private func handleScreenChange() {
        if notchPanel == nil {
            setupNotchPanel()
        } else {
            repositionNotchPanel()
        }
        // 전체 화면 앱이나 Mission Control 이 활성이 아니면 가시성을 다시 보장한다.
        if !shouldHideNotch { show() }
    }

    /// Mission Control 은 항상 노치를 숨기고, 전체 화면 앱은 사용자가 유지하도록 설정하지 않은 한 숨긴다.
    private var shouldHideNotch: Bool {
        (FullScreenDetector.isFullScreenActive() && !AppSettings.shared.keepNotchInFullScreen)
            || missionControlMatters && MissionControlDetector.isActive()
    }

    private var hiddenForMissionControl = false

    /// Mission Control 때문에 창 목록을 매초 읽는 것이 유휴 노치에서 가장 꾸준한 비용이었다(2026-11-12). 커서가 맨 위 가까이
    /// 있을 때 중요하다: 노치가 가릴 Spaces 줄에 손을 뻗을 때, 또는 Mission Control 뒤에 노치를 되살릴 때.
    private var missionControlMatters: Bool {
        guard !hiddenForMissionControl else { return true }
        guard let screen = NotchDetector.notchScreen else { return true }
        return NSEvent.mouseLocation.y > screen.frame.maxY - 220
    }

    private func repositionNotchPanel() {
        guard let panel = notchPanel, let screen = NotchDetector.notchScreen else { return }
        let f = screen.frame
        let frame = NSRect(
            x: f.origin.x + (f.width - windowSize.width) / 2,
            y: f.origin.y + f.height - windowSize.height,
            width: windowSize.width,
            height: windowSize.height
        )
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        NotchOverlaySpace.pin(panel)
    }

    // MARK: - 전체 화면 감지

    private var fullScreenPollTimer: Timer?
    private var lastFullScreen: Bool?

    /// 활성 Space 종류를 폴링하고(가벼운 CGS 호출) 전체 화면이면 노치를 숨긴다.
    /// Space 변경 알림은 최근 macOS 에서 믿을 수 없어서 폴링이 주 경로다.
    private func observeFullScreen() {
        fullScreenPollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.applyFullScreenVisibility() }
        }
    }

    private func applyFullScreenVisibility() {
        // Mission Control 은 Spaces 줄을 노치가 있는 바로 그 자리에 두므로 거기서도 숨긴다 — 안 그러면 Space 에 손을 뻗을 때
        // 노치가 열려 클릭을 먹는다. 설정은 폴링마다 읽으므로 켜고 끄는 것이 1초 안에 적용된다.
        let fullScreen = FullScreenDetector.isFullScreenActive() && !AppSettings.shared.keepNotchInFullScreen
        let shouldHide = fullScreen || (missionControlMatters && MissionControlDetector.isActive())
        // 전체 화면 앱만: Mission Control 은 1~2초 만에 오가는데, 그때마다 오디오 탭을 다시 만들면 막대가 저 혼자 튀게 된다.
        NowPlayingLevels.shared.setNotchHidden(fullScreen)
        hiddenForMissionControl = shouldHide && !fullScreen
        guard shouldHide != lastFullScreen else { return }  // 바뀔 때만 동작
        lastFullScreen = shouldHide
        if shouldHide { hide() } else { show() }
    }

    public func setupUI() {
        // 노치 없는 Mac 은 화면 상단 중앙에 같은 막대를 갖는다.
        setupNotchPanel()

        // 메뉴 막대는 대체/추가 제어로 항상 설정한다
        setupMenuBar()
    }

    private func setupNotchPanel() {
        guard let screen = NotchDetector.notchScreen else { return }

        let screenFrame = screen.frame

        // 창은 고정 크기이고 상단 중앙에 둔다
        let windowX = screenFrame.origin.x + (screenFrame.width - windowSize.width) / 2
        let windowY = screenFrame.origin.y + screenFrame.height - windowSize.height

        let frame = NSRect(
            x: windowX,
            y: windowY,
            width: windowSize.width,
            height: windowSize.height
        )

        let panel = NotchPanel(contentRect: frame)
        panel.setContent {
            ClangNotchContentView()
        }

        // 패널을 보여 준다
        panel.orderFrontRegardless()
        NotchOverlaySpace.pin(panel)

        notchPanel = panel
    }

    private func setupMenuBar() {
        menuBarController = MenuBarController()
        menuBarController?.setup()
    }

    /// 클릭 통과 영역을 갱신한다: 보이는 노치만 클릭을 받고, 나머지(크고 투명한) 창은 통과시킨다.
    /// `wingsBeyond`: 닫힌 노치가 윙을 보여 줄 때 물리 노치의 너비.
    func setInteractiveSize(_ size: CGSize, shape: NotchShape? = nil, wingsBeyond: CGFloat? = nil,
                            beside: [CGRect] = []) {
        notchPanel?.notchInteractiveBeside = beside
        notchPanel?.notchInteractiveSize = size
        notchPanel?.notchInteractiveShape = shape
        self.wingsBeyond = wingsBeyond
        if wingsBeyond == nil, hoveredWing != nil { hoveredWing = nil }
    }

    public func show() {
        isVisible = true
        notchPanel?.alphaValue = 1
        notchPanel?.ignoresMouseEvents = true  // 기본은 통과. 노치 위에서는 모니터가 켠다
        updateCursorState()
    }

    public func hide() {
        isVisible = false
        hoveredWing = nil
        notchPanel?.alphaValue = 0
        notchPanel?.ignoresMouseEvents = true
    }
}

enum NotchWing { case left, right }

extension Notification.Name {
    static let notchCursorEntered = Notification.Name("notchCursorEntered")
    static let notchCursorExited = Notification.Name("notchCursorExited")
    /// 다른 앱으로 간 마우스 다운(ClangNotch 자신의 창은 이런 것을 보고하지 않는다).
    static let notchClickedOutside = Notification.Name("notchClickedOutside")
}
