import AppKit
import SwiftUI

final class ClangNotchAppDelegate: NSObject, NSApplicationDelegate {
    private var settingsWindow: NSWindow?
    private var settingsToolbar: SettingsToolbarController?
    private var settingsNavigator: SettingsNavigator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // ssh가 사용자에게 무언가 물으려고 이 복사본을 띄웠다(`SSHHost`): 답을 내고 종료한다.
        if SSHAskpass.runIfRequested() { return }

        // 녹화 모드: 노치와 스크립트된 세션만 쓴다. 훅 수신기는 없다
        // (실제 인스턴스가 포트 4318을 갖는다).
        if DemoMode.isActive {
            Task { @MainActor in
                UICoordinator.shared.setupUI()
                DemoDriver.shared.start()
            }
            return
        }

        #if !DEBUG
        // 다른 ClangNotch가 이미 실행 중이면 둘 중 새로운 쪽이 남는다(`SingleInstance`).
        if MainActor.assumeIsolated({ SingleInstance.thisCopyShouldQuit() }) {
            NSApp.terminate(nil)
            return
        }
        #endif

        Task { @MainActor in
            UICoordinator.shared.setupUI()
        }

        Task { @MainActor in
            HookReceiver.shared.start()
        }

        Task { @MainActor in
            AppSettings.shared.migrateRemoteSwitches()
            RemoteClaudeManager.shared.apply()
            RemoteCodexManager.shared.apply()
        }

        // `--settings agents`: 실행 시 설정 창을 해당 페이지로 연다. 일일이 눌러 가지 않고
        // 페이지를 보기 위한 것이다.
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--settings"), index + 1 < arguments.count,
           let page = SettingsPage(rawValue: arguments[index + 1]) {
            Task { @MainActor in self.showSettingsWindow(page: page) }
        }

        Task { @MainActor in
            SystemBannerCenterer.shared.syncWithSettings()
            // 모니터 소리 줄이기는 볼륨·밝기 표시 바꾸기가 꺼져 있어도 동작한다.
            SoftwareVolume.shared.syncWithSettings()
            // 손쉬운 사용 설정을 따라가기 시작한다. 위의 키 탭이 이를 기다린다.
            KeyboardLockManager.shared.refreshPermissionStatus()
            WaitingSessionHotKey.setEnabled(AppSettings.shared.waitingSessionHotKey)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            RemoteClaudeManager.shared.stopAll()
            RemoteCodexManager.shared.stopAll()
            HookReceiver.shared.stop()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @objc func showSettingsWindow() {
        if let existingWindow = settingsWindow, existingWindow.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existingWindow.makeKeyAndOrderFront(nil)
            return
        }

        let (settingsView, toolbarController, navigator) = MainActor.assumeIsolated {
            let navigator = SettingsNavigator()
            return (AgentSettingsView(navigator: navigator), SettingsToolbarController(navigator: navigator), navigator)
        }
        settingsNavigator = navigator

        let hostingController = NSHostingController(rootView: settingsView)
        // 창 크기는 아래에서 정한다. 컨트롤러에 맡기면 고정 600pt 뷰에 툴바의 52pt를 더했고,
        // 뷰(툴바 아래까지 그려짐)는 그 띠를 아래쪽에 빈 채로 남겼다.
        hostingController.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 450, height: 300),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // 사이드바는 제목 표시줄 아래까지 올라간다. 통합 툴바는 그 표시줄을 52pt 높이로 만들어
        // 신호등 버튼이 뒤로/앞으로 컨트롤 및 제목과 나란히 서게 한다. 콘텐츠보다 먼저 설정한다.
        // 나중에 추가하면 창 크기가 66pt 더 커진다.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = toolbarController.toolbar
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = true
        window.contentViewController = hostingController
        window.title = L("ClangNotch 설정", "ClangNotch Settings")
        // 새 키: 이전 키는 탭 스타일 창의 600×560 프레임을 복원한다.
        window.setFrameAutosaveName("SettingsWindowSidebar")
        // 저장된 프레임이 창 크기를 잘못 잡은 빌드에서 나왔을 수 있으므로 크기는 여기서 정한다.
        // 뷰는 툴바 아래까지(full-size content) 그려지고 프레임을 채운다. setContentSize는
        // 툴바의 52pt를 위에 얹고 그 띠를 아래쪽에 빈 채로 남겼다(측정값 780×652, 2026-11-11).
        window.setFrame(NSRect(x: 0, y: 0, width: 780, height: 600), display: false)
        window.center()
        window.isReleasedWhenClosed = false

        settingsWindow = window
        // 툴바는 델리게이트를 약하게 참조한다.
        settingsToolbar = toolbarController
        // 닫힌 창이 SwiftUI 뷰 트리 전체를 살려 둔 채, 관찰 중인 모든 매니저를 계속 따라갔다.
        // 다음에 열어 교체될 때까지 그랬다.
        var closeObserver: NSObjectProtocol?
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
            window?.contentViewController = nil
            if self?.settingsWindow === window {
                self?.settingsWindow = nil
                self?.settingsToolbar = nil
                self?.settingsNavigator = nil
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// `page`를 연 설정 창.
    @MainActor
    func showSettingsWindow(page: SettingsPage) {
        showSettingsWindow()
        settingsNavigator?.open(page)
    }
}
