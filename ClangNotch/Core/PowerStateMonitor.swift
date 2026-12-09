import Foundation
import IOKit.ps

/// 절전을 위해 Mac이 어댑터로 동작하는지 여부. IOKit이 전원 소스가 바뀔 때마다 콜백하므로
/// 폴링하지 않는다.
@MainActor
public final class PowerStateMonitor: ObservableObject {
    public static let shared = PowerStateMonitor()

    @Published public private(set) var isCharging = true

    private var runLoopSource: CFRunLoopSource?

    private init() {
        refresh()
        let context = Unmanaged.passUnretained(self).toOpaque()
        runLoopSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerStateMonitor>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in monitor.refresh() }
        }, context)?.takeRetainedValue()
        if let runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
        }
    }

    /// 데스크탑 Mac도 AC 전원으로 보고하므로, 배터리로 집계되는 일이 없다.
    private func refresh() {
        let snapshot = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?
        let charging = source != kIOPSBatteryPowerValue
        if charging != isCharging { isCharging = charging }
    }
}
