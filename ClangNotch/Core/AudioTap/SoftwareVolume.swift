import AppKit
import AudioToolbox
import CoreAudio

/// macOS가 줄일 수 없는 출력의 볼륨 — 모니터 스피커 단자로 가는 HDMI/DisplayPort 오디오.
/// 그 드라이버에는 볼륨이나 음소거 제어가 아예 없고(`DCPAVAudioDriver`에서 확인,
/// 2026-10-14) V28UE는 DDC/CI를 무시하므로, 방법은 소리가 나가기 전에 줄이는 것뿐이다:
/// 전역 프로세스 탭 하나가 소스에서 모든 것을 음소거하고 크기를 조정한 사본을 재생한다.
///
/// 소리가 그런 기기로 갈 때 ClangNotch가 볼륨·음소거 키를 직접 가져가(macOS와 다른 앱보다 앞선
/// HID 수준 이벤트 탭) 조절창을 보여 준다; 그 외 출력과 밝기는 같은 탭이
/// 볼륨·밝기 표시 바꾸기가 켜져 있는 동안 키를 `SystemControlOSD`에 넘기고,
/// 꺼져 있으면 macOS로 통과시킨다. 100%에서는 오디오 탭이 전혀 없다. 그 아래에서는 침묵 중에도 탭이 유지된다: 소리가
/// 시작될 때 탭을 시작하면 첫 버퍼가 전체 볼륨으로 새어 나간다. ClangNotch가 죽으면 macOS가
/// 탭을 버리고 소리가 100%로 돌아온다.
@MainActor
final class SoftwareVolume {
    static let shared = SoftwareVolume()

    private static let levelsKey = "softwareVolumeLevels"
    /// 출력 UID별 마지막 레벨, 재시작해도 전체 볼륨으로 돌아오지 않도록.
    private var levels: [String: Double] {
        get { (UserDefaults.standard.dictionary(forKey: Self.levelsKey) as? [String: Double]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.levelsKey) }
    }
    private var muted = false
    private var running = false

    private var session: TapSession?
    /// `session`이 어떤 설정으로 만들어졌는지; 바뀌면 새 탭이 필요하다.
    private var sessionKey: String?
    private var building = false
    /// 만들지 못한 탭은 같은 설정에서 다시 시도하지 않는다 (예: 권한 없음).
    private var failedKey: String?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var keyTap: CFMachPort?
    private var keyTapSource: CFRunLoopSource?
    /// 키를 가져갈 출력, `apply()`가 최신으로 유지해 키 탭이
    /// 이벤트마다 CoreAudio에 묻지 않고 판단할 수 있게 한다.
    private var keyTarget: String?

    private init() {}

    /// 샘플에 곱하는 게인: 레벨의 제곱, macOS 자체 볼륨이 줄어드는 방식에 가깝다
    /// (선형 진폭이면 50%가 −6 dB뿐). 줄일 것이 없으면 1.
    var multiplier: Float {
        guard running, AppSettings.shared.enableSoftwareVolume, let uid = Self.uncontrollableOutputUID() else { return 1 }
        if muted { return 0 }
        let level = Float(levels[uid] ?? 1)
        return level * level
    }

    func start() {
        guard !running else { return }
        running = true
        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            Task { @MainActor in SoftwareVolume.shared.apply() }
        }
        var address = Self.defaultOutputAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        // 나중에 시작하는 제외 앱의 헬퍼도 탭에서 빼야 한다.
        var processes = Self.processListAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &processes, .main, listener)
        deviceListener = listener
        startKeyTap()
        apply()
    }

    /// 키 탭은 스위치 두 개를 담당한다, 볼륨·밝기 표시 바꾸기와 모니터 소리 줄이기; 어느 쪽이든
    /// 켜져 있으면 유지한다. 또한 Accessibility가 허용되기 전에는 만들지 못했던 탭도 되살린다.
    func syncWithSettings() {
        let settings = AppSettings.shared
        guard settings.centerSystemBanners || settings.enableSoftwareVolume else {
            stop()
            return
        }
        start()
        startKeyTap()
        apply()
    }

    func stop() {
        guard running else { return }
        running = false
        if let deviceListener {
            var address = Self.defaultOutputAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, deviceListener)
            var processes = Self.processListAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &processes, .main, deviceListener)
        }
        deviceListener = nil
        stopKeyTap()
        apply()
    }

    // MARK: - 키

    private static let soundUp = 0, soundDown = 1, mute = 7  // NX_KEYTYPE_*
    private static let step = 1.0 / 16

    /// 소리가 `uid`로 가는 동안 볼륨 또는 음소거 키가 눌렸다 (또는 반복됐다).
    private func pressed(_ key: Int, for uid: String) {
        var level = levels[uid] ?? 1
        switch key {
        case Self.soundUp, Self.soundDown:
            let steps = (level / Self.step).rounded() + (key == Self.soundUp ? 1 : -1)
            level = min(max(steps * Self.step, 0), 1)
            levels[uid] = level
            muted = false
        default:
            muted.toggle()
        }
        apply()
        SystemControlOSD.shared.showSoftwareVolume(level: level, muted: muted)
    }

    private func startKeyTap() {
        guard keyTap == nil else { return }
        let mask = CGEventMask(1 << NX_SYSDEFINED)
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, _ in
                // 메인 런 루프이므로 메인 스레드.
                MainActor.assumeIsolated { SoftwareVolume.shared.handle(type, event) }
            },
            userInfo: nil
        ) else {
            debugLog("[SoftwareVolume] key tap failed (Accessibility?)")
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return
        }
        keyTap = tap
        keyTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// 손쉬운 사용 권한을 잃었다(`KeyboardLockManager.accessibilityLost`): 키 탭을 바로 내린다.
    /// 다시 허용되면 `syncWithSettings`가 되살린다.
    func dropKeyTap() { stopKeyTap() }

    private func stopKeyTap() {
        if let keyTap { CGEvent.tapEnable(tap: keyTap, enable: false); CFMachPortInvalidate(keyTap) }
        if let keyTapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), keyTapSource, .commonModes) }
        keyTap = nil
        keyTapSource = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            EventTapRecovery.tapWasDisabled(keyTap)
            return Unmanaged.passUnretained(event)
        }
        // 이 탭은 키보드 잠금 탭(.cgSessionEventTap)보다 앞에서 돈다: 잠금이 막는 키는 여기서 먼저 걸러 낸다.
        if KeyboardLockManager.shared.blocksMediaKey(event) { return nil }
        // 미디어 키: subtype 8, 키는 data1의 상위 절반, 그 뒤에 0xA 누름 / 0xB 뗌.
        guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }
        let key = (ns.data1 & 0xFFFF_0000) >> 16
        let isDown = (ns.data1 & 0xFF00) >> 8 == 0xA
        let isRepeat = ns.data1 & 0x1 != 0
        // 실행 중인 키 테스트는 모든 키를 받는다, 이것들도: 불만 켜고 적용하지는 않는다.
        if KeyTester.shared.mediaKey(key, isDown: isDown) { return nil }
        guard let uid = keyTarget, [Self.soundUp, Self.soundDown, Self.mute].contains(key) else {
            // macOS가 직접 설정할 수 있는 출력과 디스플레이: 볼륨·밝기 표시 바꾸기가 켜져 있으면 조절창이
            // 설정하므로 시스템 배너가 없다; 꺼져 있으면 키는 평소처럼 macOS로 간다.
            guard AppSettings.shared.centerSystemBanners else { return Unmanaged.passUnretained(event) }
            let fine = ns.modifierFlags.isSuperset(of: [.option, .shift])
            return SystemControlOSD.shared.handleKey(key, isDown: isDown, isRepeat: isRepeat, fine: fine)
                ? nil : Unmanaged.passUnretained(event)
        }
        if isDown && (key != Self.mute || !isRepeat) { pressed(key, for: uid) }
        return nil
    }

    /// 탭을 출력 기기, 레벨, 앱별 세션에 맞춘다.
    func apply() {
        // 꺼져 있으면 이 출력들의 키는 정상 경로로 간다 (macOS가 바꿀 수 없다고 표시한다).
        keyTarget = running && AppSettings.shared.enableSoftwareVolume ? Self.uncontrollableOutputUID() : nil
        AudioMixerManager.shared.mainVolumeChanged()
        let gain = multiplier
        guard gain < 0.99, let uid = keyTarget, let me = Self.ownProcessObject() else {
            if let session {
                // 다른 출력으로 전환한 뒤 앱이 옮겨 가는 데 잠깐 걸리며,
                // 탭이 없으면 그 사이 이 기기에 닿는 소리는 100%로 나온다.
                let switchedAway = sessionKey?.hasPrefix(keyTarget ?? "-") != true
                self.session = nil
                sessionKey = nil
                Task.detached(priority: .userInitiated) {
                    if switchedAway { try? await Task.sleep(for: .seconds(1)) }
                    session.stop()
                }
            }
            return
        }

        let excluded = [me] + AudioMixerManager.shared.tappedProcessObjects + Self.excludedAppProcessObjects()
        let key = uid + excluded.map(String.init).joined(separator: ",")
        if let session, key == sessionKey {
            session.gainBox.value = gain
            return
        }
        guard !building, key != failedKey else { return }
        building = true
        Task.detached(priority: .userInitiated) {
            // 이 기기로 가는 오디오만: 전역 탭은 앱이 다른 출력으로 보내는 것도 음소거하게 된다,
            // 예: Echoless가 정리한 마이크를 Discord용으로 BlackHole에 쓰는 경우.
            let description = CATapDescription(excludingProcesses: excluded, deviceUID: uid, stream: 0)
            description.name = "ClangNotchSoftwareVolume"
            let fresh = TapSession(description: description, gain: gain, outputUID: uid)
            await MainActor.run {
                let shared = SoftwareVolume.shared
                shared.building = false
                // 그 사이에 음소거되지 않은 소리가 새지 않도록 새것을 옛것과 맞바꾼다.
                let old = shared.session
                shared.session = fresh
                shared.sessionKey = fresh == nil ? nil : key
                if let old { Task.detached(priority: .userInitiated) { old.stop() } }
                guard fresh != nil else {
                    shared.failedKey = key
                    debugLog("[SoftwareVolume] tap failed for \(uid)")
                    return
                }
                shared.apply()
            }
        }
    }

    // MARK: - Core Audio

    private static var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    private static var processListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    /// 설정에서 제외한 앱의 프로세스는 탭에서 뺀다. 다시 재생한 사본은
    /// ClangNotch에서 나오므로, 예컨대 Discord의 Go Live(시스템 오디오에서 Discord 자체 소리를 뺀 것)가
    /// 친구들의 목소리를 스트리밍했다 (2026-11-09). 그 앱들은 대신 자체 볼륨으로 줄인다.
    private static func excludedAppProcessObjects() -> [AudioObjectID] {
        let prefixes = AppSettings.shared.softwareVolumeExcludedApps.split(separator: "\n").map(String.init)
        guard !prefixes.isEmpty else { return [] }
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = processListAddress
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { obj in
            guard let bundleID = AudioMixerManager.strProp(obj, kAudioProcessPropertyBundleID) else { return false }
            return prefixes.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
        }
    }

    /// 자체 볼륨 제어가 없는 기본 출력의 UID.
    private static func uncontrollableOutputUID() -> String? {
        guard let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        // HDMI는 가상 볼륨에 "있다"고 답하지만 설정은 허용하지 않는다.
        var settable: DarwinBoolean = false
        guard AudioHardwareServiceIsPropertySettable(device, &address, &settable) != noErr || !settable.boolValue
        else { return nil }
        return AudioMixerManager.strProp(device, kAudioDevicePropertyDeviceUID)
    }

    /// ClangNotch 자체 오디오 프로세스. 다시 재생한 사본도 출력이므로 전역 탭은
    /// 이것을 빼야 하고, 안 그러면 자기 자신을 탭하게 된다.
    private static func ownProcessObject() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != 0 ? object : nil
    }
}
