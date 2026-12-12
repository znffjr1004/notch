import AppKit
import SwiftUI

/// 노치를 그리는 테두리 없는 투명 창. 보이는 노치보다 훨씬 크며, `UICoordinator`가
/// `notchInteractiveSize` / `notchInteractiveShape` 밖의 모든 곳에서 클릭을 통과시킨다.
final class NotchPanel: ActiveLookingPanel {
    var notchInteractiveSize = CGSize(width: 250, height: 40)
    var notchInteractiveShape: NotchShape?
    /// 노치 밖이지만 노치로 치는 자리(탭 독). 노치 상자 좌표: 원점은 왼쪽 위, y 는 아래로.
    var notchInteractiveBeside: [CGRect] = []

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel, .utilityWindow, .hudWindow],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        // 메뉴 막대 위에 두어 노치가 그것을 덮을 수 있게 한다.
        level = .mainMenu + 3
        // 모든 Space에 있고 Spaces가 미끄러지는 동안 제자리에 고정된다. 전체 화면 Space에는 없다:
        // 거기서는 노치가 어차피 숨는다(`UICoordinator.applyFullScreenVisibility`).
        // 이후 `NotchOverlaySpace`가 Stage Manager를 위해 데스크탑 Spaces에서 빼낸다.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }

    func setContent<Content: View>(@ViewBuilder content: () -> Content) {
        let hosting = NSHostingView(rootView: content())
        hosting.autoresizingMask = [.width, .height]
        let container = NSView(frame: frame)
        hosting.frame = container.bounds
        container.addSubview(hosting)
        // 위 중앙, 노치 뒤: 창 스크린샷은 창이 그리는 영역으로 잘리는데, 왼쪽 아래 구석에서는
        // 그 구석까지 스크린샷이 늘어나 노치가 한쪽으로 밀렸다(사용자, 2026-11-12).
        let keepalive = StageSwitchKeepalive(frame: NSRect(x: container.bounds.midX, y: container.bounds.maxY - 1,
                                                          width: 1, height: 1))
        keepalive.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        container.addSubview(keepalive)
        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
