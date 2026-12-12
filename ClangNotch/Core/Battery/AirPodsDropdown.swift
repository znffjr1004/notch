import AppKit
import IOBluetooth
import SwiftUI

extension Notification.Name {
    /// 에어팟 드롭다운을 클릭했다: 노치를 Battery 탭으로 연다.
    static let notchOpenBattery = Notification.Name("notchOpenBattery")
}

/// 에어팟 드롭다운: AirPods가 연결되면 방울이 노치에서 아래로 늘어나다가 끊어져
/// 이름과 배터리 잔량이 담긴 둥근 카드가 된다. 자체 패널에 들어 있어서 조절창처럼
/// 닫힌 노치의 윙이 너비를 바꿔도 카드를 다시 그리지 않는다.
@MainActor
final class AirPodsDropdown: ObservableObject {
    /// AirPods, 헤드셋, 그리고 이 Mac.
    static let shared = AirPodsDropdown(isMedia: false)
    /// 미디어 드롭다운은 별도의 카드다(사용자, 2026-11-12): 핀으로 고정한 플레이어가 더는
    /// AirPods와 배터리 카드가 내려오는 것을 막지 않는다.
    static let media = AirPodsDropdown(isMedia: true)

    let isMedia: Bool
    /// 두 카드 중 다른 쪽. 그 아래에 쌓기 위해 쓴다.
    private var other: AirPodsDropdown { isMedia ? .shared : .media }

    struct Card: Equatable {
        let address: String
        let productID: UInt16
        let name: String
        /// 두 버드 중 낮은 쪽, 또는 헤드폰의 단일 잔량.
        let level: Int?
        let caseLevel: Int?
        /// 광고에서 읽은 AirPods Max 색상 코드.
        var color: UInt8? = nil
        /// 그 버드만 귀에 있을 때의 "L" 또는 "R": 카드가 그 버드와 잔량만 보여 준다.
        var side: String? = nil
        /// AirPods가 아닌 헤드셋: 렌더가 없으므로 이 SF Symbol로 그린다.
        var symbol: String? = nil
        /// 각 버드의 잔량과, 버드와 케이스 중 어느 것이 충전 중인지. 케이스의 광고로만
        /// 알 수 있으며, 연결만으로 내려온 카드는 충전 표시가 없다.
        var leftLevel: Int? = nil
        var rightLevel: Int? = nil
        var leftCharging = false
        var rightCharging = false
        var caseCharging = false
        /// 헤드셋 대신 이 Mac(`AirPodsArt.thisMac`).
        var isThisMac = false
        /// 미디어 드롭다운: 기기 대신 방금 재생이 시작된 것.
        var media: NowPlaying? = nil

        /// 배터리 부족 카드: 버드 간 차이가 10포인트 이상이면 따로 나누어 어느 쪽이 부족한지 보여 준다.
        var splitsOnLevels = false
        /// 연결만으로(`deviceConnected`) 내려왔고 Mac이 가진 잔량으로 페어로 그린 카드:
        /// 착용 상태를 알려 주는 프레임이 아직 없다.
        var awaitsFrame = false

        /// 한 버드는 케이스에서 충전 중이고 다른 버드는 밖에 있다: 카드는 페어 대신 각 버드를
        /// 자신의 배터리와 함께 보여 준다.
        var splitsBuds: Bool {
            guard let left = leftLevel, let right = rightLevel else { return false }
            return leftCharging != rightCharging || (splitsOnLevels && abs(left - right) >= 10)
        }
    }

    enum Phase: Equatable { case hidden, dropping(Date), settled, rising }

    @Published private(set) var card: Card? { didSet { tellMediaCard() } }
    @Published private(set) var phase: Phase = .hidden { didSet { tellMediaCard() } }

    /// 노치의 미디어 윙은 미디어 드롭다운이 나와 있는 동안 숨겨지며, 드롭다운이
    /// 노치 안으로 완전히 들어간 뒤에 다시 나온다: 올라가기 시작할 때 돌아오면
    /// 아직 올라가는 방울 옆에 보였다(사용자 녹화, 2026-11-12).
    private func tellMediaCard() {
        guard isMedia else { return }
        NowPlayingMonitor.shared.setCardIsDown(phase != .hidden && card?.media != nil)
    }

    /// 다른 카드가 노치 아래에 내려와 있는 동안(핀으로 치워진 것이 아닌 경우) 그 카드의 아래 가장자리 위치.
    /// 이 카드가 그 아래로 내려오도록 쓴다. 그 카드가 없으면 0.
    var stackDepth: CGFloat = 0 {
        didSet {
            guard stackDepth != oldValue, phase == .settled, !pinned, let panel, let screen = NotchDetector.notchScreen else { return }
            layOut(on: screen)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.4
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.1, 0.4, 1)
                panel.animator().setFrame(cardFrame(on: screen), display: true)
            }
        }
    }

    /// 이 카드가 제자리에 내려와 있는 동안, 화면 상단에서 이 카드의 아래 가장자리까지의 거리.
    private var occupiedDepth: CGFloat {
        switch phase {
        case .dropping, .settled: return pinned ? 0 : cardTop + cardSize.height
        case .hidden, .rising: return 0
        }
    }
    /// 이름, 렌더, 잔량은 방울이 자리 잡기 직전에 페이드 인한다.
    @Published private(set) var contentVisible = false
    /// 노치가 리퀴드 글래스면 이 드롭의 유리(`DropGlassBackground`), 내려올 때 정해진다(업스트림 3b5ab48).
    @Published private(set) var glass: NotchDropGlass?
    /// 유리 카드가 부풀어 있다; 그 사이는 애니메이션되는 방울.
    @Published private(set) var glassOpen = false

    static let cardSize = CGSize(width: 340, height: 192)
    static let mediaCardSize = CGSize(width: 340, height: 168)
    var cardSize: CGSize { card?.media != nil ? Self.mediaCardSize : Self.cardSize }
    /// 카드가 내려오는 동안 오버슈트를 위해 주변에 두는 여유 공간.
    static let margin: CGFloat = 24
    static let gapBelowMenuBar: CGFloat = 10
    static let dropDuration: TimeInterval = 0.9
    static let riseDuration: TimeInterval = 0.65
    /// 유리 그림자는 카드 밖으로 번진다: 내려앉은 패널이 카드 크기면 네 모서리에서 사각형으로 잘린다.
    /// 그만큼 옆·아래로 넓힌다(위는 메뉴 막대라 넓히지 않는다).
    static func shadowRoom(glass: Bool) -> CGFloat { glass ? margin : 0 }

    /// 유리는 목이 길게 늘어나지 않고 스프링으로 부풀고 줄어든다.
    static func timing(glass: Bool) -> (drop: TimeInterval, rise: TimeInterval) {
        glass ? (0.5, 0.4) : (dropDuration, riseDuration)
    }
    private var dropTime: TimeInterval { Self.timing(glass: glass != nil).drop }
    private var riseTime: TimeInterval { Self.timing(glass: glass != nil).rise }

    private func dropGlass() -> NotchDropGlass? {
        let settings = AppSettings.shared
        guard NotchGlass.available, settings.notchLiquidGlass else { return nil }
        let theme = NotchAppearance.shared.theme(settings)
        return NotchDropGlass(color: theme.surface ?? .black, clarity: settings.notchGlassClarity, scheme: theme.scheme,
                              material: NotchGlassMaterial(rawValue: settings.notchGlassMaterial) ?? .frosted)
    }
    /// 설정 › 노치 › 드롭다운 머무는 시간, 카드가 자리 잡은 때부터 센다.
    private static var visibleDuration: TimeInterval { TimeInterval(AppSettings.shared.foldSecondsAirPods) }
    /// 헤드폰(Max, 다른 헤드셋)은 자동으로 접기가 꺼져 있어도 이 시간 뒤에 접힌다: 그때쯤이면
    /// 머리에 쓰고 있기 때문이다(사용자, 2026-11-10). 다른 카드는 그 뒤에도 닫을 때까지 남는다.
    private static var headphonesDuration: TimeInterval { TimeInterval(AppSettings.shared.foldSecondsHeadphones) }
    private static var macDuration: TimeInterval { TimeInterval(AppSettings.shared.foldSecondsMac) }

    /// 뚜껑을 닫은 채 귀에 넣은 버드도 같은 방식으로 접힌다: 그 카드 위로 닫아 줄 뚜껑이 없다
    /// (사용자, 2026-11-12: 자동으로 접기가 꺼져 있으면 영영 떠 있었다).
    private var foldsAnyway: Bool {
        card.map { $0.symbol != nil || AirPodsArt.kind(for: $0.productID) == .headphones
            || AirPodsLidWatcher.shared.wornWithLidShut($0.address) } ?? false || foldsSoon
    }

    /// 두 버드가 모두 귀에 있다(`AirPodsLidWatcher`): 케이스에 뚜껑을 알려 줄 버드가 남아 있지 않으므로
    /// 두 번째 버드가 들어간 지 2초 뒤에 자동으로 접기 설정과 상관없이 카드가 접히며,
    /// 이를 위한 별도 설정은 없다(사용자, 2026-11-12).
    private var bothWorn: String?
    private var foldsSoon: Bool { card != nil && card?.address == bothWorn }
    private static let bothWornDuration: TimeInterval = 2

    func setBothWorn(_ worn: Bool, address: String) {
        if worn { bothWorn = address } else if bothWorn == address { bothWorn = nil }
        if worn { keepAlive(address: address) }
    }

    /// 이 Mac의 배터리 부족 카드에는 자체 스위치가 있다(맥 배터리 부족 시 드롭다운 › 자동으로 접기):
    /// 10초, 또는 닫을 때까지.
    private var isMacCard: Bool { card?.isThisMac ?? false }

    /// 미디어 드롭다운은 자동으로 접기와 상관없이 항상 접힌다: 기기에 관한 것이 아니기 때문이다.
    private var isMediaCard: Bool { card?.media != nil }
    private static var mediaDuration: TimeInterval { TimeInterval(AppSettings.shared.foldSecondsMedia) }

    private var visibleTime: TimeInterval {
        if isMediaCard { return Self.mediaDuration }
        if isMacCard { return Self.macDuration }
        if foldsSoon { return Self.bothWornDuration }
        return foldsAnyway ? Self.headphonesDuration : Self.visibleDuration
    }

    /// 노치 뷰가 설정한다. 카드는 노치가 열려 있는 동안 건너뛰고 노치가 열리면 사라지며,
    /// 내려오는 드롭다운은 카드를 더 아래로 밀기만 한다(`peekDepth`).
    var notchState: NotchState = .closed {
        didSet { if notchState == .open, !pinned { dismiss() } }
    }

    /// 미디어 드롭다운의 핀: 핀을 꽂으면 접히지 않고 화면 어디로든 끌 수 있으며,
    /// 핀을 빼면 노치 아래로 미끄러져 돌아가 평소 시간 뒤에 접힌다. 그동안 기기의 카드는
    /// 기다린다(2026-11-12, 첫 버전. `shared`와 `media`가 각각 패널을 가진다).
    @Published private(set) var pinned = false
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?

    func togglePin() {
        guard card?.media != nil, phase == .settled, let panel, let screen = NotchDetector.notchScreen else { return }
        pinned.toggle()
        if pinned {
            hideWork?.cancel()
            hideDeadline = nil
            // 노치 아래의 자기 자리가 다른 카드에게 비었다.
            if other.stackDepth > 0 { other.stackDepth = 0 }
            return
        }
        // 제자리로 돌아가되, 다른 카드가 지금 그곳에 내려와 있으면 그 아래로 간다.
        stackDepth = other.occupiedDepth
        layOut(on: screen)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.45
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.1, 0.4, 1)
            panel.animator().setFrame(cardFrame(on: screen), display: true)
        }
        if !hovering { scheduleHide(after: visibleTime) }
    }

    /// 핀으로 고정한 카드를 끈다: 포인터가 어디로 가든 따라간다.
    func drag(ended: Bool) {
        guard pinned, let panel else { return }
        if ended { dragStart = nil; return }
        let mouse = NSEvent.mouseLocation
        let start = dragStart ?? (mouse, panel.frame.origin)
        dragStart = start
        panel.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                     y: start.origin.y + mouse.y - start.mouse.y))
    }

    /// 드롭다운(완료, 질문, 권한 …)이 화면 상단에서 얼마나 아래까지 닿는지. 내려온 것이
    /// 없으면 0. 카드는 그 아래에 놓이고, 그것이 접히면 다시 올라간다.
    var peekDepth: CGFloat = 0 {
        didSet {
            guard peekDepth != oldValue, phase == .settled, !pinned, let panel, let screen = NotchDetector.notchScreen else { return }
            layOut(on: screen)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.4
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.1, 0.4, 1)
                panel.animator().setFrame(cardFrame(on: screen), display: true)
            }
            // 이 카드 아래에 쌓인 카드는 함께 움직인다.
            if other.stackDepth > 0 { other.stackDepth = occupiedDepth }
        }
    }

    private var panel: NSPanel?
    private var container: AirPodsDropdownContainer?
    /// 노치가 끝나는 곳과, 카드의 윗면이 화면 상단에서 얼마나 아래에 있는지.
    private var menuBar: CGFloat = 32
    private var cardTop: CGFloat = 42
    private var waitTask: Task<Void, Never>?
    private var hideWork: DispatchWorkItem?
    private var hideDeadline: Date?
    private var hovering = false
    private var generation = 0
    /// 케이스 열림이 카드를 마지막으로 내린 시각을 주소별로.
    private var openedByCase: [String: Date] = [:]
    /// 광고에서 본 AirPods Max 색상 코드를 주소별로. 실행 간에 유지한다: 착용한 Max는
    /// 스캔을 멈추므로, 다시 실행하면 벗었다가 다시 쓸 때까지 배터리 부족 카드가 기본 색인
    /// 스타라이트로 나왔다(2026-11-12).
    var knownColors: [String: UInt8] = (UserDefaults.standard.dictionary(forKey: AirPodsDropdown.colorsKey)
        as? [String: Int] ?? [:]).mapValues { UInt8(truncatingIfNeeded: $0) } {
        didSet {
            guard knownColors != oldValue else { return }
            UserDefaults.standard.set(knownColors.mapValues { Int($0) }, forKey: Self.colorsKey)
        }
    }
    private static let colorsKey = "airPodsKnownColors"

    private init(isMedia: Bool) {
        self.isMedia = isMedia
    }

    // MARK: - 트리거

    /// 실행 뒤에 Bluetooth 기기가 연결되었다(그때 이미 연결되어 있던 기기는 BatteryManager가
    /// 걸러 낸다). AirPods는 잔량을 몇 초 늦게 보고하므로, BatteryManager의 다음 읽기를
    /// 기다렸다가 몇 초 뒤 그것이 가진 값으로 진행한다.
    func deviceConnected(address: String, productID: UInt16) {
        let settings = AppSettings.shared
        guard settings.enableAirPodsDropdown, settings.enableBattery, !DemoMode.isActive,
              AirPodsArt.kind(for: productID) != nil else { return }
        // Max는 머리에 쓸 때 카드를 내리며(`AirPodsLidWatcher`), 연결되기 몇 초 전이다. 벗은 상태에서는
        // 몇 분마다 스스로 다시 연결되며(bluetoothd: out of ear, 2026-11-10),
        // 그때마다 자동으로 접기가 꺼진 채 떠 있던 카드를 내렸다.
        if AirPodsArt.kind(for: productID) == .headphones { return }
        // 광고가 방금 이를 보였고(케이스가 열림, 버드 착용), 연결이 뒤따른다.
        if let opened = openedByCase[address], Date().timeIntervalSince(opened) < 5 { return }
        // 시작된 연결이 아직 이루어지는 중에 버드 위로 뚜껑이 닫혔다.
        if AirPodsLidWatcher.shared.caseShut(address) { return }
        // 스캔이 놓쳤다: 마지막으로 알려진 잔량으로 지금 내리고, 새 잔량은 아래에서 채운다.
        _ = AirPodsArt.device(for: productID, color: knownColors[address])
        _ = AirPodsArt.chargingCase
        frameSaid = nil
        func card(_ device: BatteryDevice?) -> Card {
            var card = Self.card(address: address, productID: productID, device: device)
            card.awaitsFrame = true
            return card
        }
        show(card(BatteryManager.shared.devices.first { $0.id == address }))
        waitTask?.cancel()
        waitTask = Task { @MainActor in
            var device: BatteryDevice?
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
                device = BatteryManager.shared.devices.first { $0.id == address && $0.live }
                if device != nil { break }
            }
            guard let device else { return }
            // 그 사이 프레임이 알린 내용(어느 버드를 착용했는지, 무엇이 충전되는지)은 유지되며,
            // 새 잔량으로 다시 그려진다.
            if let said = frameSaid, said.address == address { said.again() } else { refresh(card(device)) }
        }
    }

    /// 지금 이 AirPods 때문에 떠 있는 카드는 연결만으로 내려왔고 어떤 프레임도
    /// 그것을 대변하지 않았다: `AirPodsLidWatcher`가 내용과 상관없이 그 페어의 다음 프레임을 넘겨준다.
    func awaitsFrame(address: String) -> Bool {
        card?.address == address && card?.awaitsFrame == true && (phase == .settled || isDropping)
    }

    /// 연결이 카드를 내린 뒤 마지막으로 넘겨받은 프레임. 새 잔량이 오면
    /// 카드를 다시 그리는 데 쓴다.
    private var frameSaid: (address: String, again: () -> Void)?

    /// 다른 Bluetooth 헤드셋이 연결되었다(B&W Px8 …): 헤드폰 심볼이 있는 같은 카드이며,
    /// macOS가 가진 잔량 하나를 IOBluetooth의 주소 또는 액세서리 목록의 이름 아래에서 가져온다.
    /// 그 잔량은 연결 몇 초 뒤에 오는 경우가 많다.
    func headsetConnected(address: String, name: String) {
        let settings = AppSettings.shared
        guard settings.enableAirPodsDropdown, settings.enableBattery, !DemoMode.isActive else { return }
        func reading() -> BatteryDevice? {
            let devices = BatteryManager.shared.devices
            return devices.first { $0.id == address } ?? devices.first { $0.id.hasPrefix("acc:") && $0.name == name }
        }
        func card(_ level: Int?) -> Card {
            Card(address: address, productID: 0, name: name, level: level, caseLevel: nil, symbol: "headphones")
        }
        show(card(reading()?.percent))
        waitTask?.cancel()
        waitTask = Task { @MainActor in
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
                if let device = reading(), device.live {
                    self.refresh(card(device.percent))
                    return
                }
            }
        }
    }

    /// 부족해짐(`BatteryManager`): AirPods, Max 또는 다른 헤드셋에 같은 카드.
    func lowBattery(_ device: BatteryDevice) {
        guard AppSettings.shared.enableBattery, !DemoMode.isActive else { return }
        let productID = IOBluetoothDevice(addressString: device.id)
            .map { unsafeBitCast($0, to: BTBatteryDevice.self).productID } ?? 0
        guard AirPodsArt.kind(for: productID) != nil else {
            show(Card(address: device.id, productID: 0, name: device.name, level: device.displayLevel,
                      caseLevel: nil, symbol: "headphones"))
            return
        }
        _ = AirPodsArt.device(for: productID, color: knownColors[device.id])
        var card = Self.card(address: device.id, productID: productID, device: device)
        card.leftLevel = device.parts.first { $0.label == "L" }?.percent
        card.rightLevel = device.parts.first { $0.label == "R" }?.percent
        // 버드 하나만 연결됨: 하나만 귀에 있을 때처럼 그 버드만 보여 준다.
        if (card.leftLevel == nil) != (card.rightLevel == nil) { card.side = card.leftLevel != nil ? "L" : "R" }
        // 케이스에서 충전 중인 버드(다른 쪽이 부족한 것)는 번개 표시를 유지한다.
        if let charging = AirPodsLidWatcher.shared.charging(device.id) {
            card.leftCharging = charging.left
            card.rightCharging = charging.right
        }
        card.splitsOnLevels = true
        show(card)
    }

    /// `AirPodsLidWatcher`가 우리 케이스가 열리는 것을 봤다. 잔량은 BatteryManager에 있으면 거기서,
    /// 없으면 광고의 십 단위에서 가져온다. `drops`가 false면 버드가 귀에서 빠진 것이다: 떠 있는
    /// 카드만 바뀌어 누가 아직 꽂혀 있는지 보여 준다.
    func caseOpened(address: String, productID: UInt16, level: Int?, caseLevel: Int?, side: String? = nil,
                    sides: (left: Int?, right: Int?)? = nil,
                    charging: (left: Bool, right: Bool, case: Bool)? = nil, drops: Bool = true) {
        if drops {
            openedByCase[address] = Date()
            // 두 버드를 착용한 동안 스캔이 멈추므로 케이스에 다시 들어가도
            // 보이지 않을 수 있다: 새 열림은 버드가 케이스에 있는 상태로 시작한다.
            if bothWorn == address { bothWorn = nil }
        }
        frameSaid = (address, { [weak self] in
            self?.caseOpened(address: address, productID: productID, level: level, caseLevel: caseLevel, side: side,
                             sides: sides, charging: charging, drops: false)
        })
        _ = AirPodsArt.device(for: productID, color: knownColors[address])
        _ = AirPodsArt.chargingCase
        let device = BatteryManager.shared.devices.first { $0.id == address }
        let known = Self.card(address: address, productID: productID, device: device)
        let sideLevel = side.flatMap { s in device?.parts.first { $0.label == s }?.percent }
        var new = Card(address: address, productID: productID, name: known.name,
                       level: side != nil ? (sideLevel ?? level) : (device == nil ? level : known.level),
                       caseLevel: device == nil ? caseLevel : known.caseLevel ?? caseLevel, side: side)
        // BatteryManager의 잔량은 있으면 광고의 십 단위보다 정밀하다.
        new.leftLevel = device?.parts.first { $0.label == "L" }?.percent ?? sides?.left
        new.rightLevel = device?.parts.first { $0.label == "R" }?.percent ?? sides?.right
        if let charging {
            new.leftCharging = charging.left
            new.rightCharging = charging.right
            new.caseCharging = charging.case
        }
        if drops { show(new) } else { refresh(new) }
    }

    /// 이 Mac이 20% 또는 10%로 떨어졌다(`BatteryManager`). 마케팅 이름은 처음 한 번
    /// system_profiler 실행이 필요하므로 메인 스레드 밖에서 한다.
    func macLowBattery(level: Int) {
        guard AppSettings.shared.enableBattery, !DemoMode.isActive else { return }
        Task.detached(priority: .userInitiated) {
            let name = AirPodsArt.thisMacName
            await MainActor.run {
                var card = Card(address: "mac", productID: 0, name: name, level: level, caseLevel: nil)
                card.isThisMac = true
                AirPodsDropdown.shared.show(card)
            }
        }
    }

    /// `--demo --demo-scene macbattery`: 이 Mac의 배터리가 부족한 모습을 이 Mac의 모델로 그린다.
    func demoShowMacLow(level: Int) {
        var card = Card(address: "demo-mac", productID: 0, name: AirPodsArt.thisMacName, level: level, caseLevel: nil)
        card.isThisMac = true
        show(card)
    }

    /// `--demo --demo-scene airpodslow`: `lowBattery`가 만드는 대로 가상의 배터리 부족 카드.
    func demoShowLow(max: Bool) {
        var card = Card(address: "demo-low", productID: max ? 0x202D : 0x2024, name: max ? "AirPods Max" : "AirPods Pro",
                        level: max ? 18 : 15, caseLevel: max ? nil : 62, color: max ? 0x12 : nil)
        if !max { card.leftLevel = 15; card.rightLevel = 71 }
        card.splitsOnLevels = true
        show(card)
    }

    /// 스크립트된 데모 장면은 이 Mac의 접기 시간 설정과 상관없이 자체적으로 카드를 접어(`demoFold`),
    /// 녹화가 어디서든 똑같이 나오게 한다.
    var demoKeeps = false

    /// `--demo --demo-scene airpodslid`: 왼쪽 버드가 열린 케이스에서 나온다. 떠 있는 카드는
    /// `caseOpened(…, drops: false)`가 하듯이 그 버드와 아직 충전 중인 버드로 나뉜다.
    func demoTakeBudOut() {
        guard var card, card.address == "demo" else { return }
        card.leftCharging = false
        show(card)
    }

    /// 뚜껑이 닫혔거나, 스크립트가 그 카드를 끝냈다.
    func demoFold() { dismiss() }

    /// `--demo --demo-scene media`: 가상의 트랙에 대한 미디어 드롭다운(`showMedia`는
    /// 실제용이며 데모에서는 꺼 둔다).
    func demoShowMedia(_ playing: NowPlaying) {
        show(Card(address: "media", productID: 0, name: playing.title, level: nil, caseLevel: nil, media: playing))
    }

    /// `--demo --demo-scene airpods`: 뒤에 실제 기기가 없는 가상의 카드.
    func demoShow(max: Bool) {
        var card = Card(address: "demo", productID: max ? 0x202D : 0x2024, name: max ? "AirPods Max" : "AirPods Pro",
                        level: max ? 80 : 100, caseLevel: max ? nil : 40, color: max ? 0x12 : nil)
        if !max {   // 방금 열림: 두 버드 모두 케이스에서 충전 중
            card.leftLevel = 100; card.rightLevel = 100
            card.leftCharging = true; card.rightCharging = true
        }
        show(card)
    }

    /// 무언가 재생을 시작했다(`NowPlayingMonitor`). 기기의 카드를 밀어내지는 않으며,
    /// 기기의 카드(연결, 부족)는 이것을 밀어낸다. 표시되었는지를 반환한다.
    @discardableResult
    func showMedia(_ playing: NowPlaying) -> Bool {
        guard !DemoMode.isActive, notchState != .open else { return false }
        if phase != .hidden, card?.media == nil { return false }
        show(Card(address: "media", productID: 0, name: playing.title, level: nil, caseLevel: nil, media: playing))
        return true
    }

    /// 미디어 카드를 지금 내릴 수 있다: 노치가 닫혀 있고, 기기의 카드도 없고
    /// 이미 떠 있는 미디어 카드도 없다(그것은 그 자리에서 바뀐다).
    var canDropMedia: Bool { !DemoMode.isActive && notchState != .open && phase == .hidden }

    /// 카드가 떠 있는 동안 재생 중인 것이 바뀌었다(아트워크, 일시정지, 버튼으로 넘긴 다음 트랙):
    /// 카드가 따라간다. 시간은 다시 시작하지 않는다.
    func refreshMedia(_ playing: NowPlaying) {
        guard card?.media != nil, phase == .settled || isDropping else { return }
        card?.media = playing
    }

    /// 재생할 것이 남지 않았다(앱 종료, 탭 닫힘, 완전히 조용해짐). 핀으로 고정한 카드는
    /// 남아서 기다린다: 마지막 트랙이 멈춘 자리에서 멈춘 채, 무언가 다시 재생되어
    /// 그 자리를 대신할 때까지(사용자, 2026-11-12). 예전에는 트랙이 계속 흘러갔다.
    func mediaGone() {
        guard var media = card?.media, phase == .settled || isDropping else { return }
        media.elapsed = media.position(at: Date())
        media.elapsedAt = Date()
        media.isPlaying = false
        media.rate = 0
        card?.media = media
    }

    /// 미디어 드롭다운을 클릭했다: 재생하는 앱을 앞으로 가져온다.
    private func openMediaApp(_ playing: NowPlaying) {
        dismiss()
        NowPlayingMonitor.openApp(of: playing)
    }

    /// 카드의 AirPods에 무슨 일이 생기고 있다(버드가 케이스에서 나옴): 시간을
    /// 다시 시작해, 버드를 꺼냈다가 넣어도 카드 하나로 유지되게 한다.
    func keepAlive(address: String) {
        guard card?.address == address, phase == .settled, !hovering else { return }
        scheduleHide(after: visibleTime)
    }

    /// 우리 케이스가 닫혔다: 그 카드를 즉시 접는다.
    func caseClosed(address: String) {
        guard card?.address == address else { return }
        dismiss()
    }

    private static func card(address: String, productID: UInt16, device: BatteryDevice?) -> Card {
        let parts: [BatteryPart] = device?.parts ?? []
        let sides: [Int] = parts.filter { $0.label == "L" || $0.label == "R" }.map(\.percent)
        let fallbackName = AirPodsArt.kind(for: productID) == .headphones ? "AirPods Max" : "AirPods"
        return Card(address: address, productID: productID,
                    name: device?.name ?? fallbackName,
                    level: sides.min() ?? device?.percent,
                    caseLevel: parts.first { $0.label == "케이스" }?.percent)
    }

    // MARK: - 표시

    private func show(_ new: Card) {
        var new = new
        if new.color == nil { new.color = knownColors[new.address] }
        guard notchState != .open || pinned, let screen = NotchDetector.notchScreen else { return }
        // 연결이 끊겼다가 곧바로 다시 연결됨: 떠 있는 카드를 갱신한다.
        // 같은 AirPods가 다시 왔다(다른 버드가 들어감, 새 잔량): 카드를 갱신하고
        // 시간을 다시 처음부터 준다.
        if card?.address == new.address, phase == .settled || isDropping {
            card = new
            if phase == .settled, !hovering { scheduleHide(after: visibleTime) }
            return
        }
        generation += 1
        let current = generation
        hideWork?.cancel()
        hovering = false
        card = new
        contentVisible = false
        // 다른 카드가 이미 그곳에 내려와 있다: 그 아래로 내려온다.
        stackDepth = other.occupiedDepth
        layOut(on: screen)
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.ignoresMouseEvents = true
        panel.setFrame(fullFrame(on: screen), display: false)
        glass = dropGlass()
        glassOpen = false
        phase = .dropping(Date())
        container?.drop(geometry, color: fillColor, glass: glass != nil)
        panel.orderFrontRegardless()
        // 조절창(`SystemControlOSD.show`)과 같은 Space 함정.
        NotchOverlaySpace.pin(panel)
        if glass != nil {
            // 한 턴 뒤에: 접힌 방울이 한 번 그려진 다음 부푼다.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current else { return }
                withAnimation(.spring(duration: Self.timing(glass: true).drop, bounce: 0.3)) { self.glassOpen = true }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + dropTime * 0.82) { [weak self] in
            guard let self, self.generation == current else { return }
            self.contentVisible = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + dropTime) { [weak self] in
            guard let self, self.generation == current else { return }
            self.settle(on: screen)
        }
    }

    /// 떠 있는 카드의 새 잔량이며, 새로 내릴 것은 없다. 접히는 중인 카드는 접힌 채로 둔다:
    /// `show`가 다시 내려오게 만들 것이다(잔량이 들어온 바로 그때 뚜껑이 닫힌 경우).
    private func refresh(_ new: Card) {
        guard card?.address == new.address, phase == .settled || isDropping else { return }
        show(new)
    }

    private var isDropping: Bool { if case .dropping = phase { true } else { false } }

    private func settle(on screen: NSScreen) {
        guard let panel else { return }
        // 이제부터는 카드 자체만 클릭을 받고, 패널은 카드 크기로 줄어든다.
        phase = .settled
        panel.setFrame(cardFrame(on: screen), display: false)
        container?.settle()
        panel.ignoresMouseEvents = false
        scheduleHide(after: visibleTime)
    }

    func dismiss() {
        guard phase == .settled || isDropping, let panel, let screen = NotchDetector.notchScreen else { return }
        if pinned { pinned = false; dragStart = nil }
        hideWork?.cancel()
        generation += 1
        let current = generation
        var from = 1.0
        if case .dropping(let start) = phase { from = min(Date().timeIntervalSince(start) / dropTime, 1) }
        contentVisible = false
        phase = .rising
        panel.ignoresMouseEvents = true
        panel.setFrame(fullFrame(on: screen), display: false)
        container?.rise(geometry, from: from)
        if glass != nil {
            withAnimation(.spring(duration: riseTime * from, bounce: 0)) { glassOpen = false }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + riseTime * from) { [weak self] in
            guard let self, self.generation == current else { return }
            panel.orderOut(nil)
            self.phase = .hidden
            self.card = nil
            self.stackDepth = 0
            // 이 카드 아래로 내려왔던 카드가 그 자리로 올라간다.
            if self.other.stackDepth > 0 { self.other.stackDepth = 0 }
        }
    }

    func openBatteryTab() {
        // 핀으로 고정한 카드는 제자리에 남고, 앱만 앞으로 나온다.
        if let media = card?.media {
            if pinned { NowPlayingMonitor.openApp(of: media) } else { openMediaApp(media) }
            return
        }
        dismiss()
        NotificationCenter.default.post(name: .notchOpenBattery, object: nil)
    }

    /// 커서가 카드 위에 있는 동안 카운트다운이 멈추고, 있던 지점부터 다시 간다.
    func setHovering(_ inside: Bool) {
        guard phase == .settled, inside != hovering else { return }
        hovering = inside
        if inside {
            hideWork?.cancel()
        } else {
            let left = hideDeadline.map { $0.timeIntervalSinceNow } ?? visibleTime
            scheduleHide(after: max(left, 1.5))
        }
    }

    private func scheduleHide(after seconds: TimeInterval) {
        guard !pinned, !demoKeeps else { return }
        hideWork?.cancel()
        hovering = false
        hideDeadline = Date().addingTimeInterval(seconds)
        // 설정 › 기능 › 에어팟 연결 알림 자동으로 접기: 시간이 다 되었을 때 읽으므로 이를 끄면
        // 이미 내려온 카드는 유지된다. 데모 장면과 헤드폰은 항상 접힌다.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let settings = AppSettings.shared
            let folds = self.isMediaCard || (self.isMacCard ? settings.macLowBatteryAutoHide
                : settings.airPodsDropdownAutoHide || self.foldsAnyway)
            guard folds || DemoMode.isActive else { return }
            self.dismiss()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: - 지오메트리

    private func layOut(on screen: NSScreen) {
        menuBar = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
        cardTop = max(menuBar, peekDepth, stackDepth) + Self.gapBelowMenuBar
        if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea?.width,
           let right = screen.auxiliaryTopRightArea?.width {
            notchWidth = screen.frame.width - left - right
            hasHousing = true
        } else {
            // 카메라 하우징이 없다: 그곳에 ClangNotch가 그리는 노치의 너비이며, 드롭은
            // 화면 위쪽 가장자리에서 매달린다(2026-11-10, 외부 디스플레이).
            notchWidth = getClosedNotchSize(screen: screen).width
            hasHousing = false
        }
    }

    private var notchWidth: CGFloat = 0
    private var hasHousing = true

    private var geometry: AirPodsBlobGeometry {
        AirPodsBlobGeometry(size: CGSize(width: cardSize.width + Self.margin * 2,
                                         height: cardTop + cardSize.height + Self.margin),
                            menuBar: menuBar, cardTop: cardTop, card: cardSize, notchWidth: notchWidth,
                            hasHousing: hasHousing)
    }

    private var fillColor: CGColor {
        let theme = NotchAppearance.shared.theme(AppSettings.shared)
        return theme.surface.map { NSColor($0).cgColor } ?? NSColor.black.cgColor
    }

    /// 화면 상단에서 카드 바로 아래까지: 방울이 노치에서 자라난다.
    private func fullFrame(on screen: NSScreen) -> NSRect {
        let width = cardSize.width + Self.margin * 2
        let height = cardTop + cardSize.height + Self.margin
        return NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
    }

    /// 카드 그대로의 크기: 그보다 크면 메뉴 막대 위에 놓여 그 클릭을 먹어 버린다.
    private func cardFrame(on screen: NSScreen) -> NSRect {
        let size = cardSize, room = Self.shadowRoom(glass: glass != nil)
        return NSRect(x: screen.frame.midX - size.width / 2 - room, y: screen.frame.maxY - cardTop - size.height - room,
                      width: size.width + room * 2, height: size.height + room)
    }

    private func makePanel() -> NSPanel {
        let panel = AirPodsDropdownPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                         backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // 노치 아래(mainMenu + 3)에 두어 방울의 뿌리가 그 뒤에 가려지게 한다.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let container = AirPodsDropdownContainer(model: self)
        self.container = container
        panel.contentView = container
        return panel
    }
}

private final class AirPodsDropdownPanel: ActiveLookingPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
