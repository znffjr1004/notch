import AppKit
import Carbon.HIToolbox

extension Notification.Name {
    /// userInfo["index"]: Int — 보이는 탭 띠에서의 위치.
    static let notchSelectTab = Notification.Name("notchSelectTab")
}

/// ⌘1–⌘7은 노치가 열려 있는 동안 탭을 전환한다. 패널은 키 창이 될 수 없으므로 키 입력을
/// 대신 CGEvent 탭으로 가져온다. 이 탭은 노치가 열려 있는 동안에만 존재한다. 닫혀 있거나,
/// peek 중이거나, 다른 앱이 앞에 있으면 탭이 없고 가로채는 것도 없다.
@MainActor
final class NotchTabShortcuts {
    static let shared = NotchTabShortcuts()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private init() {}

    /// 노치 뷰가 상태가 바뀔 때 호출한다.
    func setActive(_ active: Bool) {
        if active {
            guard eventTap == nil, AXIsProcessTrusted() else { return }
            _ = startTap()
        } else {
            stopTap()
        }
    }

    private static let digitKeyCodes: [Int64: Int] = [
        Int64(kVK_ANSI_1): 0, Int64(kVK_ANSI_2): 1, Int64(kVK_ANSI_3): 2, Int64(kVK_ANSI_4): 3,
        Int64(kVK_ANSI_5): 4, Int64(kVK_ANSI_6): 5, Int64(kVK_ANSI_7): 6
    ]

    private func startTap() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                // KeyboardLockManager의 탭처럼 동기식이고 할당이 없다.
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let refcon {
                        let shortcuts = Unmanaged<NotchTabShortcuts>.fromOpaque(refcon).takeUnretainedValue()
                        if let tap = shortcuts.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard type == .keyDown else { return Unmanaged.passUnretained(event) }
                // 정확히 ⌘만(caps lock / fn / 키패드 비트는 무시). ⌘⇧1, ⌃⌘1 등은 통과한다.
                let modifiers = event.flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
                guard modifiers == .maskCommand,
                      let index = NotchTabShortcuts.digitKeyCodes[event.getIntegerValueField(.keyboardEventKeycode)]
                else { return Unmanaged.passUnretained(event) }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .notchSelectTab, object: nil, userInfo: ["index": index])
                }
                return nil
            },
            userInfo: refcon
        ) else { return false }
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
        if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        eventTap = nil
        runLoopSource = nil
    }
}
