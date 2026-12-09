import AppKit
import AudioToolbox
import CoreAudio
import SwiftUI

/// 지금 조절창이 보여 주는 것.
struct SystemControlReading: Equatable {
    enum Kind { case volume, mute, brightness }
    var kind: Kind
    var title: String
    var fraction: Double
    var badge: String
    /// 소리가 나가는 블루투스 헤드폰의 배터리, BatteryManager가 알고 있으면.
    var battery: Int? = nil
    /// 블루투스 출력(AirPods, Max, 기타 헤드폰)의 그림, 왼쪽 위.
    var device: String? = nil
}

/// ClangNotch 자체 볼륨/밝기 HUD("조절창"), 메뉴 막대 바로 아래 가운데 위쪽에 macOS의 시스템 배너
/// 대신 그린다. BetterDisplay의 OSD를 본떴지만
/// ClangNotch는 이 기능에 BetterDisplay가 필요하지 않다.
///
/// 키: `SoftwareVolume`의 키 탭이 `handleKey`에 넘기고, `handleKey`가 값을 직접 정하므로
/// macOS는 배너를 띄우지 않는다. AirPods Max 크라운: macOS가 배너를 띄우고,
/// `SystemBannerCenterer`가 그것을 화면 밖으로 옮기려 하지만(macOS 27.2부터 무시됨) `showVolume`을 호출한다;
/// 값은 여기서 읽고 HUD가 떠 있는 동안 폴링한다. macOS가 줄일 수 없는 출력: `SoftwareVolume`이 키를 받아
/// `showSoftwareVolume`을 호출한다.
@MainActor
final class SystemControlOSD: ObservableObject {
    static let shared = SystemControlOSD()

    @Published private(set) var reading: SystemControlReading?
    /// 유리가 나타나고 사라지는 효과를 구동; 페이드아웃 동안 `reading`은 그대로 유지된다.
    @Published private(set) var shown = false
    /// 범위 끝에서 키를 다시 눌렀을 때 증가시켜 그 아이콘을 튕긴다.
    @Published private(set) var minBounce = 0
    @Published private(set) var maxBounce = 0
    /// 값이 내려가는 동안 숫자는 아래로, 올라가는 동안 위로 굴러간다.
    @Published private(set) var countsDown = false

    /// 창은 보이는 알약 모양에 그림자 여유를 더한 크기, BetterDisplay와 같다.
    static let pillSize = CGSize(width: 292, height: 64)
    static let shadowPadding: CGFloat = 40
    private static let gapBelowMenuBar: CGFloat = 10
    /// 조절창 위치가 왼쪽/오른쪽일 때 화면 가장자리에서 알약까지, 메뉴 막대 아래와 같다.
    private static let gapFromScreenEdge: CGFloat = 10
    private static let visibleDuration: TimeInterval = 1.5

    private var panel: ActiveLookingPanel?
    private var panelScreen: NSScreen?
    /// 열린 노치가 화면 위쪽에서 아래로 뻗은 길이, 열려 있지 않으면 0.
    /// 알약은 거기서 그 아래에 놓이고, 노치가 닫힐 때 다시 위로 미끄러진다.
    var openNotchDepth: CGFloat = 0 {
        didSet {
            guard openNotchDepth != oldValue, shown, let panel, let screen = panelScreen else { return }
            let target = origin(for: panel, on: screen)
            let opening = openNotchDepth > oldValue
            NSAnimationContext.runAnimationGroup { context in
                // 노치 자체의 곡선: notchOpenSpring의 안정화, notchCloseAnimation.
                context.duration = opening ? 0.4 : notchCloseDuration
                context.timingFunction = opening
                    ? CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                    : CAMediaTimingFunction(controlPoints: 0.25, 0.8, 0.35, 1)
                // 창의 animator를 통해서는 setFrame만 애니메이션되고, setFrameOrigin은 아무 효과가 없다.
                panel.animator().setFrame(NSRect(origin: target, size: panel.frame.size), display: true)
            }
        }
    }
    private var hideWork: DispatchWorkItem?
    private var pollTimer: Timer?
    private var showGeneration = 0
    /// HUD가 마지막으로 무엇을 보여 줄지 고를 때의 두 값.
    private var volumeBaseline: SystemControlReading?
    private var brightnessBaseline: SystemControlReading?
    /// 키 한 단계는 1/16(0.0625); 자동 밝기는 한 번 표시되는 동안 그보다 훨씬 적게 변한다.
    private static let switchThreshold = 0.03

    private init() {}

    // 키 탭은 SoftwareVolume의 것이다; 모니터 소리 줄이기는 단독으로 유지할 수 있다.
    func start() {
        SoftwareVolume.shared.syncWithSettings()
    }

    func stop() {
        SoftwareVolume.shared.syncWithSettings()
        hide()
    }

    /// macOS가 자체 볼륨 배너를 띄웠다 (키 또는 AirPods Max 크라운).
    func showVolume(on screen: NSScreen?) {
        show(Self.currentVolumeReading(), on: screen, pollsSystem: true)
    }

    /// macOS가 줄일 수 없는 출력에 대한 ClangNotch 자체 볼륨 (`SoftwareVolume`).
    func showSoftwareVolume(level: Double, muted: Bool) {
        show(Self.volumeReading(fraction: level, muted: muted), on: NSScreen.main)
    }

    /// macOS가 자체 밝기 배너를 띄웠다.
    func showBrightness(on screen: NSScreen?) {
        show(Self.currentBrightnessReading(), on: screen, pollsSystem: true)
    }

    /// `osd` 데모 장면: 지어낸 값이라 이 Mac의 출력 이름은 표시되지 않는다.
    func demoVolume(_ fraction: Double) {
        show(SystemControlReading(kind: .volume, title: "AirPods Max", fraction: fraction,
                                  badge: "\(Int((fraction * 100).rounded()))%", battery: 80, device: "airpodsmax"),
             on: NotchDetector.notchScreen)
    }

    func demoBrightness(_ fraction: Double) {
        guard Self.builtInDisplayID != nil else { return }
        show(Self.brightnessReading(fraction: fraction), on: NotchDetector.notchScreen)
    }

    // MARK: - 키

    private static let soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7  // NX_KEYTYPE_*

    /// `SoftwareVolume`의 키 탭에서 온 볼륨, 음소거 또는 밝기 키. macOS 27.2부터
    /// MenuBarAgent가 옮겨 둔 배너를 제자리로 되돌려 놓으므로(2026-10-24 테스트) 키를
    /// macOS에 넘기지 않고 값을 여기서 정한다; 값을 직접 정하면 배너가 뜨지 않는다.
    /// false면 키를 macOS로 통과시킨다. ⌥⇧는 macOS처럼 4분의 1 단위로 움직인다.
    func handleKey(_ key: Int, isDown: Bool, isRepeat: Bool, fine: Bool) -> Bool {
        let step = fine ? 1.0 / 64 : 1.0 / 16
        switch key {
        case Self.soundUp, Self.soundDown, Self.mute:
            guard let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
                  let reading = Self.currentVolumeReading(),
                  Self.isSettable(device, key == Self.mute ? kAudioDevicePropertyMute
                                                           : kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            else { return false }
            guard isDown else { return true }
            if key == Self.mute {
                guard !isRepeat else { return true }
                Self.setVolumeProperty(device, kAudioDevicePropertyMute, UInt32(reading.kind == .mute ? 0 : 1))
            } else {
                let fraction = Self.stepped(reading.fraction, by: key == Self.soundUp ? step : -step)
                Self.setVolumeProperty(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(fraction))
                // macOS처럼 0에서 음소거하고 그 위에서 해제한다: 일부 출력(헤드폰,
                // 2026-11-03 보고)에서는 볼륨 0이 아주 조용할 뿐이라 소리가 새어 나왔다.
                let mute = fraction == 0
                if (reading.kind == .mute) != mute {
                    Self.setVolumeProperty(device, kAudioDevicePropertyMute, UInt32(mute ? 1 : 0))
                }
            }
            showVolume(on: NSScreen.main)
            return true
        case Self.brightnessUp, Self.brightnessDown:
            // 밝기 키는 다른 앱에 넘기기: MonitorControl 같은 앱은 이 키로 외부 디스플레이를
            // 조절하는데, 여기서 잡아 두면 내장 패널만 조절된다 (2026-11-10 보고). 키는
            // 그대로 넘기고, 조절창은 계속 뜨며 그 앱이 정한 값을 폴링해 가져온다. 그 앱은
            // 모든 화면을 조절하므로 조절창은 내장 패널이 아니라 볼륨 조절창이 뜨는 곳에 놓인다.
            // 다른 화면이 연결된 경우에만: 내장 패널만 있으면 넘길 대상이 없고, macOS가 키를 받아
            // 조절창 옆에 자체 배너를 띄우는데,
            // 27.2부터는 이를 화면 밖으로 옮길 수 없다 (2026-11-14 보고).
            if AppSettings.shared.passBrightnessKeys, Self.hasExternalDisplay {
                if isDown, AppSettings.shared.showPassedBrightnessHUD { showBrightness(on: NSScreen.main) }
                return false
            }
            guard let id = Self.builtInDisplayID, let reading = Self.currentBrightnessReading(),
                  let setBrightness = Self.setBrightness
            else { return false }
            guard isDown else { return true }
            _ = setBrightness(id, Float(Self.stepped(reading.fraction, by: key == Self.brightnessUp ? step : -step)))
            showBrightness(on: Self.screen(for: id))
            return true
        default:
            return false
        }
    }

    /// `value`에서 키 한 단계, macOS처럼 단계 격자에 맞춰 착지한다.
    private static func stepped(_ value: Double, by step: Double) -> Double {
        min(max(((value / abs(step)).rounded() + (step > 0 ? 1 : -1)) * abs(step), 0), 1)
    }

    private static func isSettable(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var settable: DarwinBoolean = false
        return AudioHardwareServiceIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    private static func setVolumeProperty<T>(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value = value
        AudioHardwareServiceSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value)
    }

    // MARK: - 표시

    private func show(_ reading: SystemControlReading?, on screen: NSScreen?, pollsSystem: Bool = false) {
        guard let reading else { return }
        if shown, let previous = self.reading, previous.kind == reading.kind {
            if reading.fraction <= 0, previous.fraction <= 0 { minBounce += 1 }
            if reading.fraction >= 1, previous.fraction >= 1 { maxBounce += 1 }
            if reading.fraction != previous.fraction { countsDown = reading.fraction < previous.fraction }
        }
        showGeneration += 1

        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !shown {
            // 새로 나타날 때는 직전 값에서 미끄러지는 대신 이 값에서 시작한다.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { self.reading = reading }
            place(panel, on: screen ?? NSScreen.main ?? NSScreen.screens.first)
            panel.orderFrontRegardless()
            // 노치처럼 데스크톱 Space에서 빼 둔다: 키가 계속 들어오는 중의 Space 전환이
            // 가끔 알약을 표시된 Space에만 남겨 두었다, 재실행할 때까지
            // (2026-11-10).
            NotchOverlaySpace.pin(panel)
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            self.reading = reading
            shown = true
        }

        pollTimer?.invalidate()
        pollTimer = nil
        if pollsSystem {
            // macOS는 배너가 떠 있는 동안 그 배너를 재사용한다 — 돌리는 크라운, 그리고
            // 다른 키를 누를 때(밝기 → 볼륨) — 그래서 새 창 이벤트가 오지 않는다.
            // 대신 두 값을 직접 따라간다.
            volumeBaseline = Self.currentVolumeReading()
            brightnessBaseline = Self.currentBrightnessReading()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                MainActor.assumeIsolated { SystemControlOSD.shared.pollTick() }
            }
        }
        scheduleHide()
    }

    private func pollTick() {
        guard let reading else { return }
        let showsBrightness = reading.kind == .brightness
        let other = showsBrightness ? Self.currentVolumeReading() : Self.currentBrightnessReading()
        let otherBaseline = showsBrightness ? volumeBaseline : brightnessBaseline
        if let other, let otherBaseline,
           other.kind != otherBaseline.kind || abs(other.fraction - otherBaseline.fraction) >= Self.switchThreshold {
            // 다른 키가 넘겨받았다: 그것을 표시하고, 이후 전환은 여기서부터 잰다.
            volumeBaseline = Self.currentVolumeReading()
            brightnessBaseline = Self.currentBrightnessReading()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { self.reading = other }
            scheduleHide()
            return
        }
        guard let new = showsBrightness ? Self.currentBrightnessReading() : Self.currentVolumeReading(),
              new != reading else { return }
        if new.fraction != reading.fraction { countsDown = new.fraction < reading.fraction }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { self.reading = new }
        scheduleHide()
    }

    private func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { SystemControlOSD.shared.hide() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.visibleDuration, execute: work)
    }

    private func hide() {
        hideWork?.cancel()
        hideWork = nil
        pollTimer?.invalidate()
        pollTimer = nil
        guard let panel, shown else { return }
        let generation = showGeneration
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            shown = false
        } completion: {
            // 페이드 중에 새 값이 도착했을 수 있다.
            if SystemControlOSD.shared.showGeneration == generation { panel.orderOut(nil) }
        }
    }

    private func makePanel() -> ActiveLookingPanel {
        let size = CGSize(width: Self.pillSize.width + Self.shadowPadding * 2,
                          height: Self.pillSize.height + Self.shadowPadding * 2)
        let panel = ActiveLookingPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: SystemControlOSDView(osd: self))
        return panel
    }

    private func place(_ panel: NSPanel, on screen: NSScreen?) {
        guard let screen else { return }
        panelScreen = screen
        panel.setFrameOrigin(origin(for: panel, on: screen))
    }

    /// 조절창 위치(left, centre 또는 right)의 메뉴 막대 아래. 가운데일 때는 이 화면에서 노치가 열려 있는 동안
    /// 열린 노치 아래로 간다; 양옆에는 열린 노치가 닿지 않는다.
    private func origin(for panel: NSPanel, on screen: NSScreen) -> NSPoint {
        var top = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
        let x: CGFloat
        switch AppSettings.shared.osdPosition {
        case "left":
            x = screen.frame.minX + Self.gapFromScreenEdge - Self.shadowPadding
        case "right":
            x = screen.frame.maxX - Self.gapFromScreenEdge + Self.shadowPadding - panel.frame.width
        default:
            x = screen.frame.midX - panel.frame.width / 2
            if screen == NotchDetector.notchScreen { top = max(top, openNotchDepth) }
        }
        let pillTop = screen.frame.maxY - top - Self.gapBelowMenuBar
        return NSPoint(x: x, y: pillTop + Self.shadowPadding - panel.frame.height)
    }

    // MARK: - 읽기

    private static func volumeReading(fraction: Double, muted: Bool) -> SystemControlReading {
        let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        let title = device.flatMap { AudioMixerManager.strProp($0, kAudioObjectPropertyName) } ?? L("사운드", "Sound")
        return SystemControlReading(kind: muted ? .mute : .volume, title: title, fraction: fraction,
                                    badge: muted ? L("음소거", "Muted") : "\(Int((fraction * 100).rounded()))%",
                                    battery: device.flatMap(bluetoothBattery),
                                    device: device.flatMap(AudioOutputWatcher.bluetoothSymbol))
    }

    /// CoreAudio의 블루투스 출력 UID는 기기 주소로 시작하며
    /// ("AC-90-85-…:output"), 이는 BatteryManager가 그 기기에 쓰는 id이기도 하다.
    private static func bluetoothBattery(_ device: AudioObjectID) -> Int? {
        guard [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE]
                .contains(AudioMixerManager.transportType(device)),
              let uid = AudioMixerManager.strProp(device, kAudioDevicePropertyDeviceUID) else { return nil }
        let address = hexDigits(uid.prefix(17))
        return BatteryManager.shared.devices.first { $0.live && hexDigits($0.id) == address }?.displayLevel
    }

    private static func hexDigits<S: StringProtocol>(_ text: S) -> String {
        text.lowercased().filter(\.isHexDigit)
    }

    private static func currentVolumeReading() -> SystemControlReading? {
        guard let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioHardwareServiceGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr else { return nil }
        address.mSelector = kAudioDevicePropertyMute
        var muted: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        let hasMute = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr
        return volumeReading(fraction: Double(volume), muted: hasMute && muted != 0)
    }

    /// 내장 디스플레이의 밝기만 읽는다.
    private static func brightnessReading(fraction: Double) -> SystemControlReading {
        let percent = fraction * 100
        let badge = "\(Int(percent.rounded()))% • \(formatNits(builtInNits(percent: percent))) " + L("니트", "nits")
        return SystemControlReading(kind: .brightness, title: L("내장 디스플레이", "Built-in Display"), fraction: fraction, badge: badge)
    }

    private static var builtInDisplayID: CGDirectDisplayID? {
        NSScreen.screens.compactMap(displayID(of:)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    private static func currentBrightnessReading() -> SystemControlReading? {
        guard let id = builtInDisplayID, let getBrightness else { return nil }
        var value: Float = 0
        guard getBrightness(id, &value) == 0 else { return nil }
        return brightnessReading(fraction: Double(value))
    }

    /// 비공개 DisplayServices 프레임워크의 `DisplayServicesGetBrightness`, 런타임에 찾는다.
    private static let getBrightness: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let symbol = dlsym(handle, "DisplayServicesGetBrightness")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)
    }()

    /// `DisplayServicesSetBrightness`, 옆에 있는 setter.
    private static let setBrightness: (@convention(c) (CGDirectDisplayID, Float) -> Int32)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let symbol = dlsym(handle, "DisplayServicesSetBrightness")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)
    }()

    /// BetterDisplay의 밝기 퍼센트에 대응하는 내장 패널 nits, 이 MacBook에서 17개 키 단계마다
    /// OSD에서 읽은 값 (2026-10-14). 25% 미만에서는 BetterDisplay가 소프트웨어로 어둡게 한다.
    private static let builtInNitsTable: [(percent: Double, nits: Double)] = [
        (0, 0), (6.25, 0.20), (12.5, 0.91), (18.75, 2.3), (25, 4.5), (31.25, 9.3), (37.5, 19),
        (43.75, 36), (50, 60), (56.25, 92), (62.5, 134), (68.75, 185), (75, 246),
        (81.25, 317), (87.5, 400), (93.75, 494), (100, 600),
    ]

    private static func builtInNits(percent: Double) -> Double {
        let p = min(max(percent, 0), 100)
        guard let upper = builtInNitsTable.firstIndex(where: { $0.percent >= p }), upper > 0 else {
            return builtInNitsTable[0].nits
        }
        let (p0, n0) = builtInNitsTable[upper - 1]
        let (p1, n1) = builtInNitsTable[upper]
        let t = (p - p0) / (p1 - p0)
        // 곡선이 거의 지수형이므로 점 사이를 기하 단위로 보간한다 (0 근처에서는 선형).
        return n0 > 0 ? n0 * pow(n1 / n0, t) : n0 + (n1 - n0) * t
    }

    private static func formatNits(_ nits: Double) -> String {
        if nits >= 10 { return String(Int(nits.rounded())) }
        if nits >= 1 { return String(format: "%.1f", nits) }
        return String(format: "%.2f", nits)
    }

    /// 내장 화면 외의 화면: MonitorControl 같은 앱이 조절할 대상.
    private static var hasExternalDisplay: Bool {
        NSScreen.screens.compactMap(displayID(of:)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { displayID(of: $0) == id }
    }
}

/// Liquid Glass는 key이자 활성으로 보이는 창에서만 맑고 렌즈 같은 모습을 그리고,
/// 그 외에서는 흐린 블러로 돌아간다. BetterDisplay의 OSDPanel처럼 외관 검사
/// (그중 둘은 비공개 AppKit 셀렉터)에 key가 되지 않고 답해서 입력은 있던 곳에
/// 그대로 남는다. AppKit이 이름을 바꾸면 유리가 다시 흐려질 뿐이다.
final class ActiveLookingPanel: NSPanel {
    @objc(_hasActiveAppearance) private func hasActiveAppearancePrivate() -> Bool { true }
    @objc(_hasKeyAppearance) private func hasKeyAppearancePrivate() -> Bool { true }
    @objc(hasKeyAppearance) private func appearsKey() -> Bool { true }
}
