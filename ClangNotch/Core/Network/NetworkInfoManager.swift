// NetworkInfoManager.swift
// Mac 이 지금 쓰고 있는 네트워크의 이름.

import AppKit
import Foundation
import Combine
import CoreLocation
import CoreWLAN
import SystemConfiguration

@MainActor
final class NetworkInfoManager: NSObject, ObservableObject {
    static let shared = NetworkInfoManager()

    /// 위치 서비스가 허용하면 Wi-Fi SSID, 아니면 네트워크 서비스 이름("Wi-Fi", "Ethernet", "iPhone USB"…).
    @Published private(set) var name: String = L("알 수 없음", "Unknown")
    /// 정확한 SSID 만. 핫스팟을 식별할 때는 서비스 이름으로 대신하지 않는다.
    @Published private(set) var ssid: String?
    /// SSID 가 사용자가 허용하지 않은 권한 뒤에 숨어 있는 동안 true.
    @Published private(set) var ssidBlocked = false
    /// 위치 매니저를 그대로 따라서, 설정이 권한이 어디까지 왔는지 보여 줄 수 있다.
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined

    private let location = CLLocationManager()
    private var authorizationRefreshTask: Task<Void, Never>?
    private var restoresAccessoryActivationPolicy = false

    var hasLocationAccess: Bool {
        // macOS 는 기능상 동등한 위치 허용을 `.authorized` 로 보고한다.
        // 두 표현 모두 CoreWLAN 의 SSID 조회에 충분한 것으로 본다.
        authorization == .authorized || authorization == .authorizedAlways
    }

    private override init() {
        super.init()
        location.delegate = self
        authorization = location.authorizationStatus
        readCurrent()

        // 권한은 앱이 실행 중일 때 시스템 설정에서 허용하거나 취소할 수 있다 — 다음 새로 고침만이 아니라 사용자가 돌아올 때도
        // 따라잡는다.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // 액세서리 앱은 사용자가 시스템 설정에서 돌아올 때 didBecomeActive 를 안정적으로 받지 못한다.
            Task { @MainActor in self?.refresh() }
        }
    }

    /// macOS 14+ 는 SSID 를 위치 서비스 뒤에 숨긴다 — 없으면 CoreWLAN 이 nil 만 돌려준다. 읽도록 허용된 것을 다시 읽는다.
    /// 스스로 권한을 묻지는 않는다.
    func refresh() {
        // 앱을 바꿀 때마다 실행된다. 값이 그대로면 발행해서 노치를 다시 만들면 안 된다.
        let status = location.authorizationStatus
        if authorization != status { authorization = status }
        readCurrent()
    }

    /// 시스템 프롬프트를 보여 주거나, macOS 가 더 이상 프롬프트를 띄우지 않으면 사용자를 시스템 설정으로 보낸다.
    /// 시작할 때 한 번뿐이지 않도록 설정에서 구동한다 — 이 앱은 Dock 아이콘이 없어서 거기서 놓친 프롬프트는 복구할 수
    /// 없었다.
    func requestAccess() {
        switch location.authorizationStatus {
        case .notDetermined:
            // LSUIElement 앱의 프롬프트는 앞에 있는 것 뒤에 열리므로, 먼저 앱을 앞으로 가져온다. 다음 run-loop 턴이 필요하다:
            // 안 그러면 Core Location 이 여전히 활성화되지 않는 노치 패널을 본다.
            if NSApp.activationPolicy() == .accessory {
                restoresAccessoryActivationPolicy = NSApp.setActivationPolicy(.regular)
            }
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, self.location.authorizationStatus == .notDetermined else { return }
                self.location.requestAlwaysAuthorization()
                // macOS 에서는 일회성 위치 서비스를 시작하면 LSUIElement 앱에도 권한 요청이 보이게 된다.
                self.location.startUpdatingLocation()
                self.watchAuthorizationChange()
            }
        case .denied, .restricted:
            openLocationSettings()
            watchAuthorizationChange()
        default:
            refresh()
        }
    }

    func openLocationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") else { return }
        NSWorkspace.shared.open(url)
    }

    private func readCurrent() {
        if DemoMode.isActive {
            // tether 장면은 iPhone 의 핫스팟 위에 있다.
            let demoName = DemoMode.scene == .tether ? "iPhone" : "Studio Wi-Fi"
            ssid = demoName
            ssidBlocked = false
            name = demoName
            return
        }
        let interface = CWWiFiClient.shared().interface()
        let wanted = AppSettings.shared.enableNetworkName
        let authorized = hasLocationAccess
        let newSSID = (wanted && authorized) ? interface?.ssid() : nil
        if ssid != newSSID { ssid = newSSID }

        let blocked = wanted && !authorized && interface?.powerOn() == true
        if ssidBlocked != blocked { ssidBlocked = blocked }
        let newName = newSSID ?? serviceName() ?? L("알 수 없음", "Unknown")
        if name != newName { name = newName }
    }

    /// 시스템 설정이 액세서리 앱에는 delegate 를 호출하지 않고 위치 서비스를 갱신할 수 있다. 권한 동작 뒤에만 잠깐
    /// 폴링한다.
    private func watchAuthorizationChange() {
        authorizationRefreshTask?.cancel()
        authorizationRefreshTask = Task { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                self.refresh()
                if self.hasLocationAccess {
                    self.restoreAccessoryActivationPolicy()
                    return
                }
            }
            self?.restoreAccessoryActivationPolicy()
        }
    }

    private func restoreAccessoryActivationPolicy() {
        guard restoresAccessoryActivationPolicy else { return }
        NSApp.setActivationPolicy(.accessory)
        restoresAccessoryActivationPolicy = false
    }

    /// 기본 서비스의 사용자용 이름. 네트워크 구성에서 바로 가져오며, 권한이 필요 없다.
    private func serviceName() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "ClangNotch" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let service = global["PrimaryService"] as? String,
              let setup = SCDynamicStoreCopyValue(store, "Setup:/Network/Service/\(service)" as CFString) as? [String: Any]
        else { return nil }
        return setup["UserDefinedName"] as? String
    }
}

extension NetworkInfoManager: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.refresh()
            if manager.authorizationStatus != .notDetermined {
                self.restoreAccessoryActivationPolicy()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        Task { @MainActor in
            self.refresh()
            if status != .notDetermined {
                self.restoreAccessoryActivationPolicy()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        manager.stopUpdatingLocation()
        Task { @MainActor in self.refresh() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        manager.stopUpdatingLocation()
        Task { @MainActor in self.refresh() }
    }
}
