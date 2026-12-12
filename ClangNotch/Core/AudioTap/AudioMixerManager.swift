import CoreAudio
import AppKit
import Combine

/// realtime IOProc이 읽는 스레드 안전 게인 보관소.
final class GainBox: @unchecked Sendable {
    private var _v: Float
    private let lock = NSLock()
    init(_ v: Float) { _v = v }
    var value: Float {
        get { lock.lock(); defer { lock.unlock() }; return _v }
        set { lock.lock(); _v = newValue; lock.unlock() }
    }
}

struct AudioApp: Identifiable {
    let pid: pid_t
    let processObjectID: AudioObjectID
    let bundleID: String
    let name: String
    let icon: NSImage?
    var gain: Float
    var id: pid_t { pid }
}

/// 아이콘은 갱신할 때마다 다시 조회된다; 대신 행이 보여 주는 것을 비교한다.
extension AudioApp: Equatable {
    static func == (lhs: AudioApp, rhs: AudioApp) -> Bool {
        lhs.pid == rhs.pid && lhs.processObjectID == rhs.processObjectID
            && lhs.bundleID == rhs.bundleID && lhs.name == rhs.name && lhs.gain == rhs.gain
    }
}

/// 활성 앱별 볼륨 세션 하나: 프로세스를 탭해(소스에서 음소거) 게인을 조정한
/// 사본을 기본 출력으로 재생한다. 게인 < 1.0인 동안에만 살아 있다.
final class TapSession {
    let gainBox: GainBox
    /// 사본이 재생되는 출력; 다른 기기로 전환해도 따라가지 않는다.
    let outputUID: String
    private var tapID = AudioObjectID(0)
    private var aggID = AudioObjectID(0)
    private var procID: AudioDeviceIOProcID?

    convenience init?(processObjectID: AudioObjectID, gain: Float, outputUID: String) {
        let desc = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        desc.name = "ClangNotchMix"
        self.init(description: desc, gain: gain, outputUID: outputUID)
    }

    init?(description desc: CATapDescription, gain: Float, outputUID: String) {
        gainBox = GainBox(gain)
        self.outputUID = outputUID

        desc.muteBehavior = .mutedWhenTapped
        guard AudioHardwareCreateProcessTap(desc, &tapID) == noErr,
              let tapUID = AudioMixerManager.strProp(tapID, kAudioTapPropertyUID) else { return nil }

        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "ClangNotchMixAgg",
            kAudioAggregateDeviceUIDKey: "clangnotch.mix.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]],
            kAudioAggregateDeviceTapAutoStartKey: 1,
        ]
        guard AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggID) == noErr else {
            AudioHardwareDestroyProcessTap(tapID); return nil
        }

        let box = gainBox
        let s = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { (_, inData, _, outData, _) in
            let g = box.value
            let inB = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            let outB = UnsafeMutableAudioBufferListPointer(outData)
            let count = min(inB.count, outB.count)
            for i in 0..<count {
                guard let ip = inB[i].mData, let op = outB[i].mData else { continue }
                let n = min(Int(inB[i].mDataByteSize), Int(outB[i].mDataByteSize)) / MemoryLayout<Float>.size
                let isp = ip.bindMemory(to: Float.self, capacity: n)
                let osp = op.bindMemory(to: Float.self, capacity: n)
                for j in 0..<n { osp[j] = isp[j] * g }
            }
            if outB.count > inB.count {
                for i in inB.count..<outB.count {
                    if let op = outB[i].mData { memset(op, 0, Int(outB[i].mDataByteSize)) }
                }
            }
        }
        guard s == noErr, procID != nil else {
            AudioHardwareDestroyAggregateDevice(aggID)
            AudioHardwareDestroyProcessTap(tapID)
            return nil
        }
        AudioDeviceStart(aggID, procID)
    }

    func stop() {
        if let procID {
            AudioDeviceStop(aggID, procID)
            AudioDeviceDestroyIOProcID(aggID, procID)
        }
        if aggID != 0 { AudioHardwareDestroyAggregateDevice(aggID) }
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID) }
    }
}

@MainActor
final class AudioMixerManager: ObservableObject {
    static let shared = AudioMixerManager()

    @Published private(set) var apps: [AudioApp] = []
    /// *출력이 블루투스인 동안* 마이크를 캡처 중인 앱의 이름 — 그때 BT 출력을 탭하면
    /// 통화가 끊길 수 있다. 경고만 한다(잠그지 않음); 판단은 사용자가 한다.
    /// 출력이 블루투스가 아니거나 마이크를 잡은 앱이 없으면 nil.
    @Published private(set) var micHolder: String?

    private var sessions: [pid_t: TapSession] = [:]
    /// 백그라운드 스레드에서 TapSession 생성이 진행 중인 pid (`applyGain` 참고).
    private var pendingCreations: Set<pid_t> = []
    private var timer: Timer?

    private static let gainsKey = "audioMixerGains"
    /// 번들 ID별 앱별 볼륨, 앱을 재시작해도 살아남도록 저장.
    /// (pid는 ClangNotch와 대상 앱 *모두* 재실행할 때마다 바뀌므로 키가 될 수 없다.)
    /// 100%는 저장하지 않는다; 기본값이며 없으면 전체 볼륨이라는 뜻이다.
    private var savedGains: [String: Float] {
        get { (UserDefaults.standard.dictionary(forKey: Self.gainsKey) as? [String: Float]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.gainsKey) }
    }

    private init() {}

    /// 볼륨 탭이 화면에 있다 (노치 뷰가 설정).
    private var tabVisible = false
    private var running = false

    func start() {
        guard !DemoMode.isActive else { return }
        running = true
        refresh()
        scheduleRefresh()
    }

    func setTabVisible(_ visible: Bool) {
        guard visible != tabVisible else { return }
        tabVisible = visible
        guard running else { return }
        if visible { refresh() }
        scheduleRefresh()
    }

    /// 볼륨 탭이 보이는 동안 2초마다; 100% 미만 저장 볼륨이 있어 새 탭이 필요할 수 있거나(앱이 재생을 시작함)
    /// 탭이 돌고 있는 동안 10초마다; 그 외에는 전혀 하지 않는다.
    /// 예전에는 탭이 있든 없든 2초마다 모든 오디오 프로세스를 계속 조회했다 (2026-11-12).
    private func scheduleRefresh() {
        timer?.invalidate()
        timer = nil
        let interval: TimeInterval? = tabVisible ? 2 : (!savedGains.isEmpty || !sessions.isEmpty) ? 10 : nil
        guard running, let interval else { return }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.refresh()
                self.scheduleRefresh()
            }
        }
    }

    func stop() {
        running = false
        timer?.invalidate(); timer = nil
        // 탭 해제는 오디오 서버를 기다린다: 다른 곳처럼 메인 밖에서(업스트림 fb15cbf).
        let ending = Array(sessions.values)
        sessions = [:]
        Task.detached(priority: .userInitiated) { ending.forEach { $0.stop() } }
        SoftwareVolume.shared.apply()
    }

    /// 자체 세션이 있는 프로세스. 두 번째 탭도 다른 탭이 음소거한 프로세스를 여전히 듣는다
    /// (2026-10-14 측정)이므로 `SoftwareVolume`의 전역 탭은 이들을 빼야 한다.
    var tappedProcessObjects: [AudioObjectID] {
        apps.filter { sessions[$0.pid] != nil }.map(\.processObjectID)
    }

    /// 소프트웨어 메인 볼륨이 움직였다; 앱별 사본은 그 전역 탭을 우회하므로 이들도 같이 조정한다.
    func mainVolumeChanged() {
        for app in apps { sessions[app.pid]?.gainBox.value = app.gain * SoftwareVolume.shared.multiplier }
    }

    /// 출력이 블루투스인 동안 앱이 마이크를 잡고 있으면 경고(잠그지 않음) — 그때 탭이
    /// 통화를 끊을 수 있다. 스피커/유선 출력 → 경고 없음 (탭이 마이크를 건드릴 수 없다).
    private func updateMicWarning() {
        let outBT = Self.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
            .map { Self.transportType($0) == kAudioDeviceTransportTypeBluetooth } ?? false
        let holder = outBT ? Self.micCapturingAppName() : nil
        // 바뀌지 않은 값도 계속 publish되어 2초마다 노치 전체를 다시 만든다.
        if micHolder != holder { micHolder = holder }
    }

    func setGain(_ gain: Float, for app: AudioApp) {
        // 데모 앱은 실제 프로세스가 아니다: 슬라이더만 움직인다.
        if DemoMode.isActive {
            if let i = apps.firstIndex(where: { $0.pid == app.pid }) { apps[i].gain = gain }
            return
        }
        var g = savedGains
        if gain >= 0.99 { g[app.bundleID] = nil } else { g[app.bundleID] = gain }
        savedGains = g
        // 첫 저장 볼륨이 생기면 탭이 닫혀 있는 동안에도 느린 확인이 필요하다; 마지막 것이 사라지면 필요 없다.
        if !tabVisible { scheduleRefresh() }
        applyGain(gain, pid: app.pid, processObjectID: app.processObjectID)
        if let i = apps.firstIndex(where: { $0.pid == app.pid }) { apps[i].gain = gain }
    }

    /// `TapSession` 생성/해제는 블로킹 CoreAudio HAL API(프로세스 탭 +
    /// 집합 기기 생성, 처음 쓸 때는 오디오 캡처 TCC 프롬프트를 기다릴 수도 있음)를 호출한다.
    /// 이를 메인 스레드에서 돌리면 볼륨 슬라이더를 만질 때마다 앱 전체가 멈췄으므로
    /// 두 경로 모두 백그라운드 작업으로 보내고, 메인 액터로 돌아와서는
    /// `sessions`/`pendingCreations` 장부 갱신만 한다.
    private func applyGain(_ gain: Float, pid: pid_t, processObjectID: AudioObjectID) {
        if let s = sessions[pid] {
            if gain >= 0.99 {
                sessions[pid] = nil
                Task.detached(priority: .userInitiated) { s.stop() }
                SoftwareVolume.shared.apply()
            } else {
                s.gainBox.value = gain * SoftwareVolume.shared.multiplier
            }
            return
        }
        guard gain < 0.99, !pendingCreations.contains(pid), let uid = Self.defaultOutputUID() else { return }
        pendingCreations.insert(pid)
        Task.detached(priority: .userInitiated) { [weak self] in
            let session = TapSession(processObjectID: processObjectID, gain: gain, outputUID: uid)
            guard let self else { session?.stop(); return }
            await MainActor.run {
                self.pendingCreations.remove(pid)
                guard let session else { return }
                guard let app = self.apps.first(where: { $0.pid == pid }) else {
                    Task.detached(priority: .userInitiated) { session.stop() }
                    return
                }
                // 생성이 진행되는 동안 볼륨 탭이 꺼졌거나 사용자가 슬라이더를 100%로 되돌렸을 수 있다.
                if !self.running || app.gain >= 0.99 {
                    Task.detached(priority: .userInitiated) { session.stop() }
                } else {
                    session.gainBox.value = app.gain * SoftwareVolume.shared.multiplier
                    self.sessions[pid] = session
                    SoftwareVolume.shared.apply()
                }
            }
        }
    }

    private func refresh() {
        updateMicWarning()
        // 출력을 전환한 뒤에는 이전 기기로 계속 재생하는 세션을 버린다;
        // 아래 루프가 새 기기용으로 다시 만든다.
        let outputUID = Self.defaultOutputUID()
        for (pid, s) in sessions where s.outputUID != outputUID {
            sessions[pid] = nil
            Task.detached(priority: .userInitiated) { s.stop() }
            SoftwareVolume.shared.apply()
        }
        let outputting = Self.outputtingProcesses()
        let saved = savedGains
        var list: [AudioApp] = []
        var livePids = Set<pid_t>()
        for (obj, pid) in outputting {
            livePids.insert(pid)
            let running = NSRunningApplication(processIdentifier: pid)
            let bundleID = Self.strProp(obj, kAudioProcessPropertyBundleID) ?? (running?.bundleIdentifier ?? "?")
            let (name, icon) = Self.appInfo(bundleID: bundleID, helper: running)
            let gain = saved[bundleID] ?? 1.0
            list.append(AudioApp(pid: pid, processObjectID: obj, bundleID: bundleID,
                                 name: name, icon: icon, gain: gain))
            // 저장된 100% 미만 게인은 앱이 다시 출력하기 시작하면 복원한다.
            if gain < 0.99 && sessions[pid] == nil {
                applyGain(gain, pid: pid, processObjectID: obj)
            }
        }
        // 출력을 멈췄거나 종료된 앱의 세션을 해제한다 (저장된 게인은 유지).
        for (pid, s) in sessions where !livePids.contains(pid) {
            sessions[pid] = nil
            Task.detached(priority: .userInitiated) { s.stop() }
            SoftwareVolume.shared.apply()
        }
        let sorted = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if sorted != apps { apps = sorted }
    }

    private static func shortName(_ bundleID: String) -> String {
        bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    /// 오디오는 헬퍼 프로세스(예: com.hnc.Discord.helper.Renderer,
    /// com.apple.WebKit.GPU)에서 나온다. 부모/메인 앱을 찾아 헬퍼 대신
    /// 실제 이름과 아이콘을 보여 줄 수 있게 한다.
    private static func appInfo(bundleID: String, helper: NSRunningApplication?) -> (String, NSImage?) {
        var mainID = bundleID
        for marker in [".helper", ".Helper"] {
            if let r = bundleID.range(of: marker) { mainID = String(bundleID[..<r.lowerBound]); break }
        }
        if bundleID.contains("WebKit") { mainID = "com.apple.Safari" }  // WebKit GPU → Safari (최선의 추정)

        let mainApp = NSRunningApplication.runningApplications(withBundleIdentifier: mainID).first
        let name = mainApp?.localizedName ?? helper?.localizedName ?? shortName(mainID)
        let icon = mainApp?.icon ?? helper?.icon
        return (name, icon)
    }

    // MARK: - Core Audio 헬퍼 (TapSession의 init이 쓸 수 있도록 nonisolated)

    nonisolated static func outputtingProcesses() -> [(AudioObjectID, pid_t)] {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let selfBundle = Bundle.main.bundleIdentifier
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var sz: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &sz) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(sz) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &sz, &ids) == noErr else { return [] }
        return ids.compactMap { obj in
            guard boolProp(obj, kAudioProcessPropertyIsRunningOutput), let pid = pidProp(obj),
                  pid != selfPID else { return nil }
            // ClangNotch 자신은 제외한다 (자체 탭 재생이 오디오 출력으로 나타난다).
            if let b = strProp(obj, kAudioProcessPropertyBundleID), b == selfBundle { return nil }
            return (obj, pid)
        }
    }

    nonisolated static func boolProp(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> Bool {
        var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(o, &a) else { return false }
        var sz = UInt32(MemoryLayout<UInt32>.size); var v: UInt32 = 0
        return AudioObjectGetPropertyData(o, &a, 0, nil, &sz, &v) == noErr && v != 0
    }

    nonisolated static func pidProp(_ o: AudioObjectID) -> pid_t? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(o, &a) else { return nil }
        var sz = UInt32(MemoryLayout<pid_t>.size); var pid: pid_t = 0
        return AudioObjectGetPropertyData(o, &a, 0, nil, &sz, &pid) == noErr ? pid : nil
    }

    nonisolated static func strProp(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(o, &a) else { return nil }
        var sz = UInt32(MemoryLayout<CFString?>.size); var cf: Unmanaged<CFString>? = nil
        guard AudioObjectGetPropertyData(o, &a, 0, nil, &sz, &cf) == noErr, let cf else { return nil }
        return cf.takeRetainedValue() as String
    }

    /// 마이크 입력을 캡처 중인 첫 앱의 이름 (우리 자신 제외). 헬퍼
    /// 프로세스는 부모 앱으로 해석한다 (예: Discord renderer → "Discord").
    static func micCapturingAppName() -> String? {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var sz: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &sz) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(sz) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &sz, &ids) == noErr else { return nil }
        for obj in ids {
            guard boolProp(obj, kAudioProcessPropertyIsRunningInput),
                  let pid = pidProp(obj), pid != selfPID else { continue }
            let running = NSRunningApplication(processIdentifier: pid)
            let bundleID = strProp(obj, kAudioProcessPropertyBundleID) ?? (running?.bundleIdentifier ?? "")
            return appInfo(bundleID: bundleID, helper: running).0
        }
        return nil
    }

    nonisolated static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var a = AudioObjectPropertyAddress(mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var dev = AudioObjectID(0); var sz = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &sz, &dev) == noErr, dev != 0 else { return nil }
        return dev
    }

    nonisolated static func transportType(_ dev: AudioObjectID) -> UInt32 {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var t: UInt32 = 0; var sz = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &sz, &t) == noErr else { return 0 }
        return t
    }

    nonisolated static func defaultOutputUID() -> String? {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var dev = AudioObjectID(0); var sz = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &sz, &dev) == noErr else { return nil }
        return strProp(dev, kAudioDevicePropertyDeviceUID)
    }
}

// MARK: - 데모

extension AudioMixerManager {
    /// `--demo`: 뒤에 오디오 탭이 없는 지어낸 앱들.
    func demoApply(_ apps: [AudioApp]) {
        self.apps = apps
    }
}
