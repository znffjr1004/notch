import AppKit
import ApplicationServices

/// "볼륨·밝기 표시 바꾸기": macOS 시스템 배너가 나타나는 순간 가로챈다.
/// 볼륨과 밝기 배너는 화면 밖으로 보내고 ClangNotch 자체 조절창
/// (`SystemControlOSD`)이 대신 보여 주며, 그 외 모든 배너(AirPods, …)는
/// 오른쪽 위 모서리에서 화면의 가로 가운데, 메뉴 막대 바로 아래로 옮긴다.
///
/// macOS 27에서 이 배너들은 MenuBarAgent의 창이다. 키보드를 거치지 않는 볼륨 변경
/// (AirPods Max 크라운)은 키 탭으로 잡을 수 없으므로, 창이 만들어지는 순간
/// Accessibility로 창 자체를 옮긴다. 필요한 것:
/// Accessibility 권한.
///
/// macOS 27.2부터 이동은 무시된다(배너 창을 바깥에서 옮길 수 없음); 거기서도 여전히 되는
/// 것은 창을 알아채는 것이고, 키 없이 이뤄진 변경이
/// 조절창을 띄우는 방법이 이것이다. 키 자체는 `SystemControlOSD`가 처리하므로 배너가 뜨지 않는다.
@MainActor
final class SystemBannerCenterer {
    static let shared = SystemBannerCenterer()

    nonisolated private static let agentBundleID = "com.apple.MenuBarAgent"
    private static let volumeBannerID = "volume-system-banner"
    private static let brightnessBannerID = "display-brightness-system-banner"

    private var observer: AXObserver?
    private var observedPID: pid_t?
    private var launchObserver: NSObjectProtocol?

    private init() {}

    func syncWithSettings() {
        if AppSettings.shared.centerSystemBanners { start() } else { stop() }
    }

    func start() {
        SystemControlOSD.shared.start()
        if launchObserver == nil {
            // MenuBarAgent는 KeepAlive다; 재시작 뒤에는 옛 옵저버가 죽어 있다.
            launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
            ) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Self.agentBundleID else { return }
                Task { @MainActor in SystemBannerCenterer.shared.attach() }
            }
        }
        attach()
    }

    func stop() {
        if let launchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(launchObserver)
        }
        launchObserver = nil
        detach()
        SystemControlOSD.shared.stop()
    }

    private func attach() {
        guard AXIsProcessTrusted(),
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: Self.agentBundleID).first,
              agent.processIdentifier != observedPID
        else { return }
        detach()

        let pid = agent.processIdentifier
        var newObserver: AXObserver?
        let created = AXObserverCreate(pid, { _, window, _, _ in
            // 런 루프 소스는 메인 런 루프에 있다.
            MainActor.assumeIsolated { SystemBannerCenterer.takeOver(window) }
        }, &newObserver)
        guard created == .success, let newObserver else {
            debugLog("[SystemBanner] AXObserverCreate failed: \(created.rawValue)")
            return
        }
        AXObserverAddNotification(newObserver, AXUIElementCreateApplication(pid), kAXWindowCreatedNotification as CFString, nil)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .defaultMode)
        observer = newObserver
        observedPID = pid
        debugLog("[SystemBanner] watching MenuBarAgent pid \(pid)")
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        observedPID = nil
    }

    private static func takeOver(_ window: AXUIElement) {
        // MenuBarAgent의 메뉴 막대 창은 다이얼로그이고 배너는 아니다. 배너는
        // AXIdentifier를 가진다; 메뉴 막대에서 ⌘-드래그 중인 아이콘은 이름 없는 창이며,
        // 그것을 가운데로 옮기자 메뉴 막대 아이콘 재배치가 깨졌다 (2026-11-03).
        guard (attribute(window, kAXSubroleAttribute) as? String) != kAXDialogSubrole as String,
              let identifier = attribute(window, "AXIdentifier") as? String, !identifier.isEmpty,
              let frame = frame(of: window)
        else { return }

        // AX 프레임은 주 화면에서 원점이 왼쪽 위이고, NSScreen은 왼쪽 아래다.
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let mid = CGPoint(x: frame.midX, y: primaryTop - frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mid) }) ?? NSScreen.main else { return }

        switch identifier {
        case volumeBannerID:
            move(window, to: CGPoint(x: -10_000, y: frame.minY))
            SystemControlOSD.shared.showVolume(on: screen)
        case brightnessBannerID:
            move(window, to: CGPoint(x: -10_000, y: frame.minY))
            SystemControlOSD.shared.showBrightness(on: screen)
        default:
            // x만 바뀐다: MenuBarAgent가 이미 배너를 메뉴 막대 바로 아래에 놓으며,
            // 더 위로 옮기면 물리적 노치 뒤로 들어간다.
            move(window, to: CGPoint(x: screen.frame.midX - frame.width / 2, y: frame.minY))
        }
    }

    private static func move(_ window: AXUIElement, to point: CGPoint) {
        var origin = point
        guard let value = AXValueCreate(.cgPoint, &origin) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: position, size: size)
    }
}
