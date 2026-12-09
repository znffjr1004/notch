import Foundation
import ServiceManagement

/// SMAppService로 메인 앱의 macOS 로그인 항목 등록을 감싼다.
/// 진실의 원천은 UserDefaults가 아니라 시스템 상태이므로, 토글은
/// 사용자가 System Settings > General > Login Items에서 바꿔도 동기화된 채로 있다.
enum LoginItem {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            debugLog("LoginItem toggle failed: \(error)")
        }
    }
}
