import AppKit

/// 키보드 탭의 Key Test 카드: 지금 눌려 있는 키를 가상 키 코드로 보여 준다.
/// 테스트가 도는 동안(카드의 버튼으로 시작)에만 ClangNotch가 키를 가져가며, 다른 모든
/// 앱에는 키가 가지 않게 한다. 터미널에 닿은 Esc가 에이전트의 턴을 끝냈기 때문이다.
/// 테스트는 버튼으로 끝나거나 카드가 화면을 벗어나면 끝나므로, 닫힌 노치 뒤에 입력이
/// 계속 잡혀 있는 일이 없다.
@MainActor
final class KeyTester: ObservableObject {
    static let shared = KeyTester()

    @Published private(set) var isTesting = false
    @Published private(set) var pressed: Set<Int> = []
    /// 최근 2초 안에 뗀 키: 더 흐릿한 잔광으로 그린다.
    @Published private(set) var afterglow: Set<Int> = []

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var flashes: [Int: DispatchWorkItem] = [:]
    private var fades: [Int: DispatchWorkItem] = [:]

    private init() {}

    func toggle() { isTesting ? stop() : start() }

    func start() {
        guard eventTap == nil else { return }
        // 손쉬운 사용 권한이 없으면 탭을 만들 수 없으므로, 아무 일도 하지 않는 대신 권한을 요청한다.
        guard AXIsProcessTrusted() else {
            // 잠금 버튼과 같다: macOS 프롬프트를 띄우고, 그래도 안 되면 시스템 설정을 연다.
            let permission = KeyboardLockManager.shared
            permission.requestPermission()
            if !permission.hasAccessibilityPermission { permission.openAccessibilitySettings() }
            return
        }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue) | (1 << UInt64(NX_SYSDEFINED))
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, _ in
                // 메인 런 루프이므로 메인 스레드다.
                MainActor.assumeIsolated { KeyTester.shared.handle(type, event) }
                    ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: nil
        ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return }
        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isTesting = true
    }

    func stop() {
        if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: false); CFMachPortInvalidate(eventTap) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        eventTap = nil
        runLoopSource = nil
        (Array(flashes.values) + Array(fades.values)).forEach { $0.cancel() }
        flashes = [:]
        fades = [:]
        pressed = []
        afterglow = []
        isTesting = false
    }

    /// 볼륨·밝기 키는 이 탭에 도달하지 않는다. `SoftwareVolume`이 먼저 가져가기 때문이다.
    /// 테스트 중에는 그 키를 여기로 넘기고 버리며, true는 키가 쓰였다는 뜻이다.
    func mediaKey(_ key: Int, isDown: Bool) -> Bool {
        guard isTesting else { return false }
        if let code = Self.mediaKeyCodes[key] { set(code, down: isDown) }
        return true
    }

    /// true이면 이벤트를 삼킨다.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return false
        case .keyDown, .keyUp:
            set(Int(event.getIntegerValueField(.keyboardEventKeycode)), down: type == .keyDown)
            return true
        case .flagsChanged:
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if let bit = Self.modifierBits[code] {
                set(code, down: event.flags.rawValue & bit != 0)
            } else {
                // Caps Lock은 눌림/뗌이 아니라 상태 변화를 보고한다: 깜빡이게 한다.
                flash(code)
            }
            return true
        default:
            guard type.rawValue == UInt32(NX_SYSDEFINED), let ns = NSEvent(cgEvent: event),
                  ns.subtype.rawValue == 8 else { return false }
            return mediaKey((ns.data1 & 0xFFFF_0000) >> 16, isDown: (ns.data1 & 0xFF00) >> 8 == 0xA)
        }
    }

    private func set(_ code: Int, down: Bool) {
        flashes[code]?.cancel()
        fades[code]?.cancel()
        if down {
            pressed.insert(code)
            afterglow.remove(code)
            return
        }
        guard pressed.remove(code) != nil else { return }
        afterglow.insert(code)
        let work = DispatchWorkItem { [weak self] in self?.afterglow.remove(code) }
        fades[code] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func flash(_ code: Int) {
        set(code, down: true)
        let work = DispatchWorkItem { [weak self] in self?.set(code, down: false) }
        flashes[code] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// 장치 의존 플래그 비트(NX_DEVICE*KEYMASK). 왼쪽과 오른쪽을 따로 센다.
    private static let modifierBits: [Int: UInt64] = [
        56: 0x02, 60: 0x04,        // shift
        59: 0x01, 62: 0x2000,      // control
        58: 0x20, 61: 0x40,        // option
        55: 0x08, 54: 0x10,        // command
        63: 0x80_0000,             // fn
    ]

    /// 맨 윗줄 미디어 기능의 NX_KEYTYPE_*를, 그것을 담당하는 F 키로 대응시킨다.
    private static let mediaKeyCodes: [Int: Int] = [
        3: 122, 2: 120,            // 밝기 내림/올림 → F1, F2
        18: 98, 20: 98,            // 이전, 되감기 → F7
        16: 100,                   // 재생 → F8
        17: 101, 19: 101,          // 다음, 빨리감기 → F9
        7: 109, 1: 103, 0: 111,    // 음소거, 볼륨 내림, 올림 → F10, F11, F12
    ]
}
