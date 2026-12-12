import AppKit
import ApplicationServices

private let blockedMediaKeyCodes: Set<Int> = [
    Int(NX_KEYTYPE_SOUND_UP),
    Int(NX_KEYTYPE_SOUND_DOWN),
    Int(NX_KEYTYPE_MUTE),
    Int(NX_KEYTYPE_PLAY),
    Int(NX_KEYTYPE_NEXT),
    Int(NX_KEYTYPE_PREVIOUS),
    Int(NX_KEYTYPE_FAST),
    Int(NX_KEYTYPE_REWIND),
]
private let systemDefinedEventType = CGEventType(rawValue: UInt32(NX_SYSDEFINED))!

private func isBlockedMediaKeyEvent(_ event: CGEvent) -> Bool {
    guard let nsEvent = NSEvent(cgEvent: event),
          Int(nsEvent.subtype.rawValue) == NX_SUBTYPE_AUX_CONTROL_BUTTONS else {
        return false
    }

    let keyCode = (nsEvent.data1 & 0xFFFF0000) >> 16
    return blockedMediaKeyCodes.contains(keyCode)
}

/// CGEventTap으로 시스템 전체의 키보드 입력을 막아, 키 입력을 일으키지 않고 물리
/// 키보드를 닦을 수 있게 한다(KeyboardCleanTool 같은 앱과 같은 방식). 마우스/트랙패드는
/// 건드리지 않으므로 토글에 계속 닿을 수 있다. 일반 키와 볼륨·미디어 컨트롤을 삼킨다.
@MainActor
final class KeyboardLockManager: ObservableObject {
    static let shared = KeyboardLockManager()

    @Published private(set) var isLocked = false
    @Published private(set) var hasAccessibilityPermission = AXIsProcessTrusted()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private init() {
        // 손쉬운 사용 권한은 앱이 실행 중일 때도 시스템 설정에서 부여/회수될 수 있다. 탭이
        // 우연히 다시 열릴 때만이 아니라 사용자가 앱으로 돌아올 때마다 따라잡는다.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissionStatus()
            }
        }
        // 시스템 설정에서 스위치를 바꿔도 ClangNotch는 거의 활성화되지 않는다. 손쉬운 사용
        // 목록이 바뀔 때 이것이 게시되고, 답은 잠시 뒤에 따라온다.
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                for delay in [0.5, 2.0] {
                    try? await Task.sleep(for: .seconds(delay))
                    self?.refreshPermissionStatus()
                }
            }
        }
    }

    func toggle() {
        isLocked ? unlock() : lock()
    }

    func lock() {
        guard !isLocked else { return }
        guard AXIsProcessTrusted() else {
            hasAccessibilityPermission = false
            debugLog("[KeyboardLock] lock() blocked — Accessibility permission not granted")
            return
        }
        guard startTap() else {
            debugLog("[KeyboardLock] lock() failed — could not create event tap")
            return
        }
        isLocked = true
        debugLog("[KeyboardLock] locked")
    }

    /// 잠금 탭보다 앞에 놓인 탭용(업스트림 437e0d7).
    func blocksMediaKey(_ event: CGEvent) -> Bool {
        isLocked && isBlockedMediaKeyEvent(event)
    }

    func unlock() {
        guard isLocked else { return }
        stopTap()
        isLocked = false
        debugLog("[KeyboardLock] unlocked")
    }

    /// 시스템 손쉬운 사용 권한 프롬프트를 띄운다(앱당 한 번만 표시된다).
    func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        hasAccessibilityPermission = AXIsProcessTrustedWithOptions(options)
    }

    /// 프롬프트 없이 권한을 다시 확인한다. 마지막 확인 이후 사용자가 시스템 설정에서 접근을
    /// 허용했을 경우를 위해 탭이 다시 나타날 때 호출한다.
    func refreshPermissionStatus() {
        let trusted = AXIsProcessTrusted()
        guard trusted != hasAccessibilityPermission else { return }
        guard trusted else {
            accessibilityLost()
            return
        }
        hasAccessibilityPermission = trusted
        // 실행 후(또는 서명 변경 후 다시) 허용되었다. 그때는 HUD의 AX 옵저버와 볼륨 키 탭이
        // 실패했고 시작할 때만 설정되므로, 지금 설정한다.
        if trusted {
            SystemBannerCenterer.shared.syncWithSettings()
            SoftwareVolume.shared.syncWithSettings()
        }
    }

    /// 손쉬운 사용 권한을 잃었다: 입력을 붙잡는 탭을 모두 바로 내린다. 아니면 맥의 키보드와 마우스가
    /// 먹통이 된다(`EventTapRecovery`). 볼륨 키 탭은 다시 허용되면 저절로 돌아오고(`refreshPermissionStatus`),
    /// 탭 단축키는 다음에 노치를 열 때 돌아온다. 키보드 잠금과 키 테스트는 다시 시작해야 한다.
    func accessibilityLost() {
        hasAccessibilityPermission = false
        unlock()
        NotchTabShortcuts.shared.setActive(false)
        if KeyTester.shared.isTesting { KeyTester.shared.stop() }
        SoftwareVolume.shared.dropKeyTap()
    }

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - 이벤트 탭

    private func startTap() -> Bool {
        let eventMask: UInt32 = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << systemDefinedEventType.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { _, type, event, refcon in
                // 이벤트 탭 콜백은 동기식이고 할당이 없어야 한다. 여기서 MainActor로 넘어가면 탭이
                // 오래 멈춰 macOS가 이를 비활성화할 수 있고, 그러면 잠금이 켜진 것처럼 보이는데
                // 키 입력은 계속 통과한다.
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let refcon {
                        let manager = Unmanaged<KeyboardLockManager>.fromOpaque(refcon).takeUnretainedValue()
                        EventTapRecovery.tapWasDisabled(manager.eventTap)
                    }
                    return Unmanaged.passUnretained(event)
                }
                if type == .keyDown || type == .keyUp || type == .flagsChanged {
                    return nil
                }
                if type == systemDefinedEventType && isBlockedMediaKeyEvent(event) {
                    return nil
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }

        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func stopTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }
}
