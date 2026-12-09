import CoreBluetooth
import IOBluetooth

/// 에어팟 케이스가 열리는 순간 iPhone처럼 에어팟 드롭다운을 내리고, 케이스가
/// 닫히면 접는다. 케이스는 열려 있는 동안 BLE "proximity" 광고(Apple 타입 0x07)를
/// 송출하며, 평문 부분에 모델, 배터리 십 단위, 뚜껑 바이트가 담겨 있다.
///
/// 누구의 케이스인지는 프레임의 마지막 16바이트에 드러난다. 이 부분은 AirPods가 주인의
/// 기기에 주는 키로 암호화되어 있는데, Mac은 우리 쪽 페어의 프레임은 이미 복호화된 상태로,
/// 타인의 프레임은 전송된 그대로 넘겨준다(2026-11-14: 우리 Pro와 Max의 프레임 482개는 모두
/// 읽혔고 타인의 2,652개는 하나도 읽히지 않았다. 2026-11-09에는 MobileBluetooth 키체인의
/// 키 중 어느 것으로도 복호화되지 않았는데, 이미 평문이었을지 모르는 바이트로 시험한 것이다).
/// 꼬리가 읽히는 프레임은 우리 것(`claim`)이며, 이후 그 페어에는 그런 프레임만 인정한다.
///
/// 여기서 꼬리가 한 번도 읽힌 적 없는 페어(다른 모델, 다른 macOS, 다른 계정의 AirPods)는
/// 예전 방식, 즉 지문으로 판별한다: 페어링된 우리 AirPods 중 하나의 모델이고, 왼쪽/오른쪽/케이스
/// 십 단위가 BatteryManager가 마지막으로 본 값과 일치하며, 가까운 거리여야 한다.
/// 타인의 AirPods도 이를 통과하므로 각 주변기기가 자기 뚜껑·귀 상태를 따로 유지하고,
/// 어떤 주변기기가 열림을 보인 직후 Mac이 한 페어에 연결되면 그 주변기기만
/// 그 페어로 인정한다(`owners`).
///
/// 스캔은 우리 AirPods 중 하나가 페어링되었으나 연결되지 않았거나 완전히 착용되지 않은 동안
/// 3초 중 1초 동안 실행하고(논스톱은 코어의 약 4.5%로 측정되었고, 10초 중 2초는 열림을
/// 놓쳤다), 모든 페어가 연결되어 완전히 착용되면 10초 중 1초로 줄인다. 닫힘은 뚜껑 바이트와 연결 해제로 읽는다.
@MainActor
final class AirPodsLidWatcher: NSObject, CBCentralManagerDelegate {
    static let shared = AirPodsLidWatcher()

    private override init() {
        super.init()
        // 이번 실행 이전에 입증된 페어는 한 시간이 지나 달라지기 전까지 근처에 있다고 본다.
        heard = owners.mapValues { _ in Date() }
        // 설정 › 기능 › 에어팟 연결 알림(또는 배터리 잔량)이 바뀌었다: 다음 Bluetooth 변경을 기다리지 않고
        // 지금 스캔을 시작하거나 멈춘다.
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let settings = AppSettings.shared
                let enabled = settings.enableAirPodsDropdown && settings.enableBattery
                guard enabled != AirPodsLidWatcher.shared.lastEnabled else { return }
                AirPodsLidWatcher.shared.lastEnabled = enabled
                AirPodsLidWatcher.shared.reevaluate()
                if !enabled { AirPodsDropdown.shared.dismiss() }
            }
        }
    }
    private var lastEnabled = true

    private struct Paired { let address: String; let productID: UInt16 }

    private var central: CBCentralManager?
    private var candidates: [Paired] = []
    private var scanning = false
    private var cycleWork: DispatchWorkItem?
    private static let scanSeconds: TimeInterval = 1
    private static let pauseSeconds: TimeInterval = 2
    /// 광고가 여기로 들어오며, 범위 안의 AirPods 프레임만 메인 스레드로 넘어간다.
    private let queue = DispatchQueue(label: "AirPodsLidWatcher", qos: .utility)

    /// 한 주변기기가 마지막으로 말한 것. 페어별이 아니라 주변기기별로 보관한다: 사람이 많아
    /// AirPods를 들고 다니는 곳에서는 우리와 같은 모델의 다른 페어가 지문을 통과하고, 그 프레임이
    /// 우리 것에 섞이면 방금 닫은 뚜껑이 다시 열린 것으로 바뀌어 카드가 또 내려왔다(2026-11-10:
    /// 반 시간 동안 다른 페어 40개가 들렸고, 그중 여럿은 `nearRSSI`보다 가까웠다).
    private struct Sighting {
        let address: String
        var at: Date
        var lidShut = false
        /// 귀에 있는 버드 수. Max를 머리에 썼으면 1.
        var inEar: Int
        /// 케이스 밖에 있는 버드.
        var out = 0
        /// 케이스 안에 있어 충전 중인 버드.
        var leftIn = false
        var rightIn = false
        /// 뚜껑이 열렸다고 알린 마지막 프레임.
        var openSeenAt: Date?
        /// 뚜껑이 마지막으로 움직이거나 버드가 빠지거나 케이스에 다시 들어간 뒤로 귀에 있던 버드의 최대 수.
        var wornPeak = 0
    }
    private var sightings: [UUID: Sighting] = [:]

    /// 각 페어로 입증된 주변기기를 주소별로 보관한다. 우리 AirPods는 Mac이 페어링된 기기에
    /// 부여하는 식별자로 나타난다(Pro의 증거는 bluetoothd가 시리얼 번호와 함께
    /// 로그에 남기는 것, 2026-11-10). 타인의 식별자는 주소가 바뀌면 함께 바뀐다.
    private var owners: [String: UUID] = (UserDefaults.standard.dictionary(forKey: AirPodsLidWatcher.ownersKey)
        as? [String: String] ?? [:]).compactMapValues(UUID.init)
    private static let ownersKey = "airPodsPeripheralIDs"
    /// 각 페어의 꼬리가 마지막으로 우리 것으로 읽힌 시각을 주소별로 보관한다. 실행 간에 유지되므로
    /// 우리 페어가 처음 말하기 전에 타인이 지문으로 통과할 수 없다.
    private var readAt: [String: Date] = UserDefaults.standard.dictionary(forKey: AirPodsLidWatcher.readAtKey)
        as? [String: Date] ?? [:]
    private static let readAtKey = "airPodsTailReadAt"
    private var readSavedAt = Date.distantPast
    /// 이 시간 동안 읽히지 않은 페어는 다시 지문으로 판별한다: Mac이 그 프레임을
    /// 복호화하지 않게 되면 그 페어에 대해 카드가 영영 내려오지 않기 때문이다.
    private static let readLapse: TimeInterval = 7 * 86400
    /// 입증된 각 페어가 여기에 있다는 신호를 마지막으로 보인 시각: 그 주변기기의 프레임, 또는
    /// 한동안 듣지 않은 뒤 Mac이 그것을 놓친 때.
    private var heard: [String: Date] = [:]
    /// 주변기기가 열림을 마지막으로 보인 시각(뚜껑 열림, 버드 착용, Max 착용)과 Mac이 각 페어에
    /// 마지막으로 연결한 시각. 열림 직후 연결이 이어지면 그 주변기기가 입증된다.
    private var openings: [UUID: (address: String, at: Date)] = [:]
    private var connections: [String: Date] = [:]
    /// Max가 머리에서 벗겨진 것으로 마지막에 알려진 상태. 자체 관측이 없는 주변기기의 프레임에 쓴다.
    private var takenOff: Set<String> = []

    /// 우리 것은 책상에서 -51…-78, 열린 직후 첫 프레임들은 흔히 -67…-75로 읽혔다. 방 안의 다른
    /// Pro 2는 -92…-104로 읽혔다 (2026-11-09).
    private static let nearRSSI = -82

    /// 모든 페어가 연결되어 완전히 착용됨: 내릴 카드가 없으므로 스캔은 확인만 한다.
    private var slow = false
    private static let slowPauseSeconds: TimeInterval = 9

    /// IOBluetooth가 올라온 뒤, 그리고 연결/해제 때마다 호출된다.
    func reevaluate() {
        let settings = AppSettings.shared
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).compactMap { device -> Paired? in
            guard let address = device.addressString else { return nil }
            let productID = unsafeBitCast(device, to: BTBatteryDevice.self).productID
            return AirPodsArt.kind(for: productID) != nil ? Paired(address: address, productID: productID) : nil
        }
        let enabled = settings.enableAirPodsDropdown && settings.enableBattery && !DemoMode.isActive
        candidates = enabled ? paired : []
        // 우리 AirPods가 모두 연결되어 완전히 착용될 때까지 계속 듣는다: 버드 둘 다 귀에
        // (두 번째 버드가 들어가는 것과, 연결된 채 다시 열린 케이스는 여기서만 보인다), 또는 Max를 썼을 때.
        // 입증된 주변기기의 말만 인정한다: 타인이 착용한 페어 때문에 우리 스캔이 멈출 수 있기 때문이다.
        let connected = Set((IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
            .filter { $0.isConnected() }.compactMap(\.addressString))
        let needsScan = enabled && paired.contains { p in
            guard connected.contains(p.address) else { return true }
            guard AirPodsArt.kind(for: p.productID) == .headphones else { return said(p.address)?.inEar != 2 }
            // Max를 벗으면 카드가 접히는데, 이는 스캔만 알 수 있다. 카드가
            // 떠 있는 동안(자동으로 접기 off) 중요하며, 그렇지 않으면 그때는 카드가 이미 사라진 뒤다.
            return said(p.address)?.inEar != 1 || !settings.airPodsDropdownAutoHide
        }
        if candidates.isEmpty {
            stop()
            return
        }
        // 완전히 착용되면 스캔이 멈추곤 했고, 버드가 케이스에 다시 들어가도 보이지 않았다:
        // 페어는 "둘 다 착용" 상태로 남고 아무것도 스캔하지 않아 다음 열림에 카드가 내려오지
        // 않았다(2026-11-12). 대신 10초 중 1초로 계속한다.
        let wasSlow = slow
        slow = !needsScan
        if wasSlow, !slow, !scanning {
            cycleWork?.cancel()
            cycleWork = nil
        }
        if central == nil {
            central = CBCentralManager(delegate: self, queue: queue)
        } else {
            cycle()
        }
    }

    private func stop() {
        cycleWork?.cancel()
        cycleWork = nil
        if scanning { central?.stopScan() }
        scanning = false
    }

    /// 우리 케이스가 열려 있는 동안(열린 시점부터 최대 1분), 그리고 우리 기기가 연결된 뒤 15초 동안
    /// 스캔을 논스톱으로 실행하므로, 뚜껑이 닫히거나 Max를 쓰는 것이 다음 1초 창이 아니라
    /// 한 프레임 안에 보인다.
    private var listensNonstop: Bool {
        if Self.traceAll { return true }
        if let at = lastConnection, Date().timeIntervalSince(at) < 15 { return true }
        guard let at = lastOpening, Date().timeIntervalSince(at) < 60 else { return false }
        return sightings.values.contains { !$0.lidShut && Date().timeIntervalSince($0.at) < 4 }
    }
    private var lastOpening: Date?

    /// 1초 켜고 2초 끈다. 열리는 케이스는 몇 초 동안 프레임을 빠르게 보내므로 2초 공백이
    /// 있어도 잡힌다(2초 켜고 8초 끄면 열림을 놓쳤다, 2026-11-09).
    private func cycle() {
        guard let central, central.state == .poweredOn, !candidates.isEmpty, cycleWork == nil else { return }
        // 중복 허용 없이는 스캔이 우리 페어를 한 번만 보고한다(두 버드가 한 주변기기를 공유하므로),
        // 그래서 논스톱 스캔은 중복을 허용해야 한다.
        let nonstop = listensNonstop
        central.scanForPeripherals(withServices: nil,
                                   options: nonstop ? [CBCentralManagerScanOptionAllowDuplicatesKey: true] : nil)
        scanning = true
        let pause = DispatchWorkItem { [weak self] in
            guard let self, self.scanning else { return }
            if self.listensNonstop {
                self.cycleWork = nil
                self.cycle()
                return
            }
            central.stopScan()
            self.scanning = false
            let resume = DispatchWorkItem { [weak self] in self?.cycleWork = nil; self?.cycle() }
            self.cycleWork = resume
            DispatchQueue.main.asyncAfter(deadline: .now() + (self.slow ? Self.slowPauseSeconds : Self.pauseSeconds),
                                          execute: resume)
        }
        cycleWork = pause
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.scanSeconds, execute: pause)
    }

    // MARK: - CBCentralManagerDelegate

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let on = central.state == .poweredOn
        DispatchQueue.main.async { MainActor.assumeIsolated { on ? self.cycle() : self.stop() } }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi: NSNumber) {
        guard let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              data.count >= 11, data[0] == 0x4C, data[1] == 0x00, data[2] == 0x07,
              rssi.intValue >= Self.nearRSSI, rssi.intValue < 0 else { return }
        let bytes = [UInt8](data)
        let id = peripheral.identifier
        DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(bytes, from: id) } }
    }

    // MARK: - 매칭

    private func handle(_ b: [UInt8], from id: UUID) {
        let model = UInt16(b[5]) | UInt16(b[6]) << 8
        if AirPodsArt.kind(for: model) == .headphones {
            handleHeadphones(b, model: model, from: id)
            return
        }
        let left = Int(b[8] >> 4), right = Int(b[8] & 0x0F), caseTenths = Int(b[9] & 0x0F)
        // 입증된 주변기기는 지문이 필요 없다: 마지막으로 BatteryManager가 읽은 뒤 잔량이
        // 바뀌었을 수 있다(오후 내내 iPhone과 함께 썼을 때). 그 외에는 모두
        // 지문으로 통과시킨다. 주변기기가 입증된 페어보다 앞서는, 아직 입증되지 않은 페어를 위해서다.
        let fits: (Paired) -> Bool = { $0.productID == model && self.matches($0.address, left, right, caseTenths) }
        let (read, guessed) = claim(b, model: model, from: id)
        guard let ours = read
                ?? guessed.first(where: { owners[$0.address] == id })
                ?? guessed.first(where: { proven($0.address) == nil && fits($0) })
                ?? guessed.first(where: fits)
        else { return }

        // 뚜껑 바이트의 비트 3은 뚜껑이 닫혀 있는 동안 켜진다(32/33 열림 → 3B/3C 닫힘 → 34 열림,
        // 2026-11-09 측정). 상태 비트 1은 버드가 귀에 있는 동안 켜진다(51 → 53). 두 버드는
        // 각자의 카운터로 번갈아 광고하지만 이 비트들은 서로 일치한다.
        let address = ours.address
        // 각 버드는 자신(0x02)과 다른 버드(0x08)가 귀에 있는지 알려 준다. 0x20이
        // 꺼진 프레임은 왼쪽 버드에서 온 것이며, 그 잔량은 배터리 상위 니블이다(오른쪽 버드만
        // 귀에 있을 때 반대 값의 왼쪽으로 보였다, 2026-11-09).
        let leftSpeaking = b[7] & 0x20 == 0
        // 상태 0x02는 어느 한 버드가 귀에 있다는 뜻이다(한 버드만 들어도 둘 다 이 비트를 켠다: 53과 33). 어느
        // 버드가 케이스 밖에 있는지는 케이스 바이트 상위 니블의 충전 플래그로 알 수 있으며,
        // 보내는 쪽 기준이다: 0x2는 자신이 충전 중, 0x1은 다른 쪽이 충전 중이다(B = 둘 다 케이스 안,
        // 9 / A = 하나가 밖, 2026-11-09). 어느 한 버드가 귀에 있는 동안 케이스 밖의 버드는 귀에 있는 것으로 센다.
        // 버드가 밖에 나와 있고 뚜껑이 닫히면 케이스가 버드의 도달 범위를 벗어난다: 케이스 잔량
        // 니블이 0xF로 읽히고 충전 플래그는 아무것도 말하지 않는다(8F). 이때 뚜껑 비트는 계속 꺼져 있으므로
        // 귀에 있는 버드 위로 뚜껑이 닫힌 것은 이렇게 드러난다(2026-11-12 추적: 뚜껑이 열렸을 때 98 / A8,
        // 닫히면 8F. 버드가 하나든 둘 다든 귀에 있을 때). 그때도 각 버드 자신의 귀 비트는
        // 여전히 맞다: 0x02는 자신이 귀에 있고, 0x08은 다른 쪽이 귀에 있다는 뜻이다.
        let caseOutOfReach = b[9] & 0x0F == 0x0F
        let anyInEar = b[7] & 0x02 != 0
        let flags = b[9] >> 4
        // 케이스가 범위 밖인데 말하는 버드는 케이스 밖에 있다. 다른 버드는 귀에 있으면
        // 밖에 있고, 아니면 케이스 안에 있는 것으로 본다.
        let thisOut = caseOutOfReach ? true : flags & 0x2 == 0
        let otherOut = caseOutOfReach ? b[7] & 0x08 != 0 : flags & 0x1 == 0
        let leftTenths = leftSpeaking ? Int(b[8] >> 4) : Int(b[8] & 0x0F)
        let rightTenths = leftSpeaking ? Int(b[8] & 0x0F) : Int(b[8] >> 4)
        // 케이스가 범위 밖이면 그 안에 남은 버드는 들리지 않는다: 잔량이 F로 읽힌다. 이때도 0x20이
        // 잔량의 순서는 정하지만 어느 버드가 보내는지는 알려 주지 않는다: 착용한 왼쪽 버드가
        // 오른쪽 버드가 닫힌 케이스에 있는 상태로 22 F8을 보냈고, 그 8이 왼쪽의 82 %와 일치했다(2026-11-14;
        // 2026-11-12 추적도 같게 읽혔다). 카드는 잔량 없이 오른쪽 버드를 보여 줬다.
        // 그래서 혼자 있는 F는 케이스 안에 있는 버드를 가리킨다.
        let unheard = caseOutOfReach && (leftTenths == 0xF) != (rightTenths == 0xF)
        let leftOut = unheard ? leftTenths != 0xF : leftSpeaking ? thisOut : otherOut
        let rightOut = unheard ? rightTenths != 0xF : leftSpeaking ? otherOut : thisOut
        let now = Date()
        let before = sightings[id]
        // 10초 동안 조용하다가 온 프레임은 닫힘 프레임을 놓쳤더라도 새로운 열림이다.
        let silent = before.map { now.timeIntervalSince($0.at) > 10 } ?? true
        let wasShut = silent ? true : before?.lidShut ?? true
        let outNow = (leftOut ? 1 : 0) + (rightOut ? 1 : 0)
        // 뚜껑 비트(32/33 열림, 3A/3B 닫힘). 버드가 밖에 있을 때는 뚜껑 바이트가
        // 3x/5x로 읽히는 프레임만 이를 담는다: 케이스 안의 버드는 뚜껑이 없는 1x를 보내며
        // 뚜껑이 닫힌 뒤에도 몇 초 동안 계속 보낸다. 착용한 버드의 프레임은 뚜껑이 닫히면 31 → 39로 바뀌며,
        // 이는 케이스가 버드의 도달 범위를 벗어나기(8F) 4초 전이다. 2026-11-12 논스톱 추적: 열고,
        // 버드를 넣고, 3초 간격으로 닫았다. 8F는 열림 뒤에도 1–2초 남아 있어서(카드가 내려왔다가
        // 접히고 다시 내려왔다), 마지막 열림 프레임 이후 3초가 지나야 닫힘을 뜻한다.
        // 두 버드가 모두 밖에 있으면 케이스에 도달할 버드가 없다: 뚜껑이 열린 채 8F(2026-11-12)이므로
        // 뚜껑은 마지막으로 알려진 상태로 둔다.
        let carriesLid = outNow == 0 || b[10] & 0x60 != 0
        let openSeenAt = carriesLid && b[10] & 0x08 == 0 ? now : silent ? nil : before?.openSeenAt
        let lidShut: Bool
        if carriesLid {
            lidShut = b[10] & 0x08 != 0
        } else if caseOutOfReach && outNow < 2 {
            lidShut = openSeenAt.map { now.timeIntervalSince($0) >= 3 } ?? true || wasShut
        } else {
            // 뚜껑 정보가 없다: 그대로 두고, 침묵 뒤에는 닫힌 것으로 본다. 그래서 뚜껑이 열렸다고
            // 알리는 다음 프레임이 열림으로 인정된다.
            lidShut = wasShut
        }
        let inEarCount = caseOutOfReach ? (b[7] & 0x02 != 0 ? 1 : 0) + (b[7] & 0x08 != 0 ? 1 : 0)
            : anyInEar ? outNow : 0
        // 침묵 뒤의 첫 프레임(앱 실행, 착용 중 스캔 재개)은 지금 착용 상태만 알려 줄 뿐이며,
        // 버드가 들어가는 것은 이후 프레임에서만 알 수 있다.
        let wasInEar = silent ? inEarCount : before?.inEar ?? 0
        let moved = !silent && before?.out != outNow
        // 뚜껑이 마지막으로 움직인 뒤, 또는 버드가 빠지거나 케이스에 다시 들어간 뒤의 어느 때보다
        // 귀에 있는 버드가 더 많을 때만 버드가 들어간 것으로 센다. 귀에서 뺐다가 다시 넣은 버드는
        // 이미 착용 중이던 버드다: 뚜껑이 닫힌 상태에서는 그때마다 카드가 내려왔다(사용자,
        // 2026-11-14). 뚜껑이 닫힌 채 케이스에서 꺼내 귀에 넣는 것은 여전히 카드를 내린다(acbf41c).
        let wornBefore = silent || moved || lidShut != wasShut ? wasInEar : before?.wornPeak ?? wasInEar
        remember(id, Sighting(address: address, at: now, lidShut: lidShut, inEar: inEarCount, out: outNow,
                              leftIn: !leftOut, rightIn: !rightOut, openSeenAt: openSeenAt,
                              wornPeak: max(wornBefore, inEarCount)))

        trace(b, id: id, leftSpeaking: leftSpeaking, out: outNow, inEar: inEarCount, lidShut: lidShut)
        let closing = lidShut && !wasShut
        // 뚜껑 열림(착용 여부와 무관: 귀에 있는 버드 위로 닫았다가 다시 열면 뚜껑이 닫힐 때까지
        // 카드가 돌아온다, 사용자 2026-11-12), 버드 하나 삽입, 두 번째 버드 삽입. 침묵 뒤에는
        // 뚜껑 정보를 담은 프레임만 열림을 알린다: 착용 중에 스캔이 멈췄고, 몇 분 뒤 버드 하나가 귀에 있는 채
        // 열린 뚜껑은 아무것도 내리지 못했다(2026-11-12).
        let lidOpened = !lidShut && wasShut && (inEarCount == 0 || !silent || carriesLid)
        let signal = !closing && (inEarCount > wornBefore || lidOpened)
        if signal { opened(id, address, at: now) }
        // 두 번째 버드가 들어가도 카드는 내려오지 않는다: 떠 있는 카드는 곧 접힌다(`setBothWorn`).
        let opening = signal && inEarCount < 2
        if closing || opening { traceNote(closing ? "→ fold (lid shut)" : "→ drop") }
        guard acts(id, for: address) else { return }

        if moved { AirPodsDropdown.shared.keepAlive(address: address) }
        let wornChanged = (inEarCount == 2) != (wasInEar == 2)
        // 천천히 확인하는 동안에는 침묵 뒤에 프레임이 올 수 있어서 변화가 가려진다.
        if wornChanged || (slow && inEarCount < 2) { reevaluate() }
        if wornChanged { AirPodsDropdown.shared.setBothWorn(inEarCount == 2, address: address) }
        if closing {
            AirPodsDropdown.shared.caseClosed(address: address)
            return
        }
        // 버드가 케이스에 다시 들어가거나, 마지막 버드가 귀에서 빠지거나, 착용한 버드가 되돌려졌다: 떠 있는 카드가
        // 이를 따르며, 그 때문에 카드가 내려오지는 않는다.
        let earsChanged = !silent && inEarCount != wasInEar
        // 버드가 빠지거나 케이스에 다시 들어가면 충전 상태가 바뀐다: 카드가 이를 따른다.
        // 연결만으로 내려온 카드(iPhone과 함께 착용하고 Mac으로 걸어온 경우: 볼 수 있는
        // 열림이 없다)는 페어로 그려졌다. 이 프레임이 착용 상태를 알려 준다(사용자,
        // 2026-11-14: 버드 하나가 귀에 있는데 카드는 페어가 돌아가는 모습을 보여 줬다).
        let awaited = AirPodsDropdown.shared.awaitsFrame(address: address)
        guard opening || earsChanged || moved || awaited else { return }
        if awaited { traceNote("→ the connection's card follows") }
        // 버드 하나가 들어가면 그 버드를, 둘 다이거나 하나도 없으면 페어를 보여 준다.
        let side = inEarCount == 1 ? (leftOut ? "L" : "R") : nil
        let level = side == nil ? min(left, right) : side == "L" ? leftTenths : rightTenths
        // 케이스 안의 버드는 충전 중이다(위의 플래그). 케이스 자체의 충전은 플래그 0x4다:
        // 충전기에서 떼면 B7, 꽂으면 F7(2026-11-11).
        let caseCharging = flags & 0x4 != 0
        AirPodsDropdown.shared.caseOpened(address: address, productID: model, level: tenths(level),
                                          caseLevel: tenths(caseTenths), side: side,
                                          sides: (tenths(leftTenths), tenths(rightTenths)),
                                          charging: (!leftOut, !rightOut, caseCharging), drops: opening)
    }

    // MARK: - 프레임 추적

    /// `defaults write com.clangerror.ClangNotch airPodsFrameTrace -bool true`: 우리 페어의 새 프레임마다,
    /// 그리고 그것을 어떻게 읽었는지를 ~/Library/Logs/ClangNotch/airpods-frames.log 에 남긴다. 설치된
    /// 앱만 광고를 들을 수 있으므로 케이스를 연구하는 방법이 이것이다. 기본값은 꺼짐.
    private var lastTraced: [Bool: [UInt8]] = [:]
    /// `airPodsFrameTraceAll`도 함께 켜면: 모든 프레임을 주변기기와 함께 남기고, 스캔이
    /// 중복 허용으로 논스톱 실행되어 각 버드가 얼마나 자주 말하는지 로그에 드러난다. 연구 전용.
    private static var traceAll: Bool { UserDefaults.standard.bool(forKey: "airPodsFrameTraceAll") }

    private func trace(_ b: [UInt8], id: UUID, leftSpeaking: Bool, out: Int, inEar: Int, lidShut: Bool) {
        guard UserDefaults.standard.bool(forKey: "airPodsFrameTrace") else { return }
        // 11 이후의 카운터 바이트는 프레임마다 바뀐다. 상태는 7…10에 있다.
        let state = Array(b.prefix(11))
        if !Self.traceAll {
            guard lastTraced[leftSpeaking] != state else { return }
        }
        lastTraced[leftSpeaking] = state
        let hex = b.map { String(format: "%02X", $0) }.joined(separator: " ")
        let read = "out=\(out) inEar=\(inEar) lidShut=\(lidShut)"
        let peripheral = Self.traceAll ? "\(id.uuidString.prefix(4)) " : ""
        appendTrace("\(peripheral)\(leftSpeaking ? "L" : "R") b7=\(String(format: "%02X", b[7])) b8=\(String(format: "%02X", b[8])) b9=\(String(format: "%02X", b[9])) b10=\(String(format: "%02X", b[10])) \(read) | \(hex)")
    }

    /// 프레임 사이에 카드가 전달받은 내용.
    private func traceNote(_ text: String) {
        guard UserDefaults.standard.bool(forKey: "airPodsFrameTrace") else { return }
        appendTrace(text)
    }

    private func appendTrace(_ text: String) {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ClangNotch")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("airpods-frames.log")
        let time = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second()
            .secondFraction(.fractional(2)))
        let line = "\(time) \(text)\n"
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: file)
        }
    }

    // MARK: - 누구의 프레임인가

    /// 이 프레임이 누구 것인가: 꼬리가 읽히면 우리 페어인 `read`, 그렇지 않으면 아직 지문으로 판별하는
    /// 해당 모델의 페어, 즉 꼬리가 최근에 읽히지 않은 페어인 `guessed`.
    private func claim(_ b: [UInt8], model: UInt16, from id: UUID) -> (read: Paired?, guessed: [Paired]) {
        let now = Date()
        let mine = candidates.filter { $0.productID == model }
        if Self.levelsRead(b) {
            // 20…22바이트는 페어의 Bluetooth 주소 끝부분이거나(주로 뚜껑 정보를 담은 프레임에서)
            // 0이다. 0은 같은 모델의 두 페어 중 어느 쪽인지 알려 주지 않는다:
            // 그때는 이 주변기기가 이미 묶여 있던 페어다.
            let ending = Array(b[20...22])
            let ours = mine.first { Self.ending(of: $0.address) == ending }
                ?? (ending == [0, 0, 0] ? (mine.count == 1 ? mine.first : mine.first { owners[$0.address] == id }) : nil)
            if let ours {
                tailRead(ours.address, from: id, at: now)
                return (ours, [])
            }
        }
        return (nil, mine.filter { readAt[$0.address].map { now.timeIntervalSince($0) > Self.readLapse } ?? true })
    }

    /// 꼬리의 14…16바이트는 두 버드와 케이스의 잔량(퍼센트)이다(충전 중이면 0x80,
    /// 없는 쪽은 FF). 따라서 그 십의 자리가 8, 9바이트의 평문 십 단위와 같다.
    /// 타인의 꼬리는 암호문이므로 주소 바이트까지 함께 보면 우연히 통과하는 일은 없다.
    private static func levelsRead(_ b: [UInt8]) -> Bool {
        guard b.count >= 23 else { return false }
        let fine = b[14...16].map { $0 == 0xFF ? 0xFF : $0 & 0x7F }
        guard fine.allSatisfy({ $0 == 0xFF || $0 <= 100 }) else { return false }
        let plain = [b[8] >> 4, b[8] & 0x0F, b[9] & 0x0F].map { $0 == 0xF ? 0xF : min($0, 10) }
        return fine.map { $0 == 0xFF ? 0xF : $0 / 10 }.sorted() == plain.sorted()
    }

    /// "aa-bb-cc-11-22-33" → 11 22 33.
    private static func ending(of address: String) -> [UInt8] {
        address.split(whereSeparator: { $0 == "-" || $0 == ":" }).suffix(3).compactMap { UInt8($0, radix: 16) }
    }

    /// 페어의 프레임이 읽혔다: 그 주변기기가 페어의 것이며, 기다릴 연결이 필요 없다.
    private func tailRead(_ address: String, from id: UUID, at now: Date) {
        // 페어가 처음 읽힐 때 기록하고, 이후에는 매시간 기록한다: 프레임은 초당 여러 개 온다.
        let first = readAt[address] == nil
        readAt[address] = now
        if first || now.timeIntervalSince(readSavedAt) > 3600 {
            readSavedAt = now
            UserDefaults.standard.set(readAt, forKey: Self.readAtKey)
        }
        heard[address] = now
        guard owners[address] != id else { return }
        owners[address] = id
        UserDefaults.standard.set(owners.mapValues(\.uuidString), forKey: Self.ownersKey)
    }

    private func remember(_ id: UUID, _ sighting: Sighting) {
        if sightings[id] == nil {
            // 새 주변기기는 하루 종일 지나간다. 10분 지난 것은 더 할 말이 없다.
            let proven = Set(owners.values)
            sightings = sightings.filter { proven.contains($0.key) || sighting.at.timeIntervalSince($0.value.at) < 600 }
        }
        sightings[id] = sighting
        if owners[sighting.address] == id { heard[sighting.address] = sighting.at }
    }

    /// 페어의 입증된 주변기기. 페어가 한 시간 안에 신호를 보인 동안에만 유효하다(Mac 옆의 닫힌 케이스는
    /// 몇 분마다 말한다). 그보다 길면 페어는 다른 곳에 있거나, 증거가
    /// 알고 보니 타인의 것이어서 주소와 함께 사라진 것이다: 지문이 다시 결정한다.
    private func proven(_ address: String) -> UUID? {
        guard let id = owners[address], let at = heard[address], Date().timeIntervalSince(at) < 3600 else { return nil }
        return id
    }

    /// 페어의 입증된 주변기기가 마지막으로 말한 것. 페어 자체에 대해서는 다른 누구의 말도 받아들이지 않는다.
    private func said(_ address: String) -> Sighting? {
        proven(address).flatMap { sightings[$0] }
    }

    /// 페어의 주변기기가 입증되기 전에는 지문이 결정하고, 입증된 뒤에는 그 주변기기만 결정한다.
    private func acts(_ id: UUID, for address: String) -> Bool {
        proven(address).map { $0 == id } ?? true
    }

    private func opened(_ id: UUID, _ address: String, at now: Date) {
        openings = openings.filter { now.timeIntervalSince($0.value.at) < 10 }
        openings[id] = (address, now)
        lastOpening = now
        prove(address)
    }

    /// Mac이 우리 AirPods 중 하나에 연결되었다. 열림이 몇 초 안에 이를 일으킨다.
    func connected(address: String) {
        connections[address] = Date()
        prove(address)
        // Max를 쓰면 곧바로 연결되는데, 그 "착용" 프레임은 스캔 창보다 최대 한 번 늦었다
        // (사용자, 2026-11-12): 지금부터 한동안 논스톱으로 듣는다.
        lastConnection = Date()
        traceNote("connected")
        if !scanning {
            cycleWork?.cancel()
            cycleWork = nil
            cycle()
        }
    }
    private var lastConnection: Date?

    private func prove(_ address: String) {
        guard let connection = connections[address] else { return }
        // 열림이 먼저 오고 연결이 몇 초 뒤에 온다(2.5초 측정). 스캔은
        // 열림을 최대 3초 늦게 넘길 수 있다.
        let near = openings.filter {
            $0.value.address == address && (-10.0...3.0).contains($0.value.at.timeIntervalSince(connection))
        }
        // 이미 입증된 주변기기도 열렸거나 방금 신호를 보냈다: 그것을 유지하며, 열림은
        // 마침 이 몇 초에 걸린 타인의 것이었다.
        if let current = owners[address],
           near[current] != nil || heard[address].map({ Date().timeIntervalSince($0) <= 10 }) == true { return }
        // 같은 몇 초 안에 열림이 두 번 있었다: 어느 것이 우리 것인지 알 수 없다. 이후의 연결이 알려 줄 것이다.
        guard near.count == 1, let id = near.keys.first else { return }
        owners[address] = id
        heard[address] = Date()
        UserDefaults.standard.set(owners.mapValues(\.uuidString), forKey: Self.ownersKey)
    }

    /// 페어가 방금 두 버드가 안에 든 채 뚜껑이 닫혔다고 말했는지 여부.
    func caseShut(_ address: String) -> Bool {
        guard let last = said(address), Date().timeIntervalSince(last.at) <= 10 else { return false }
        return last.lidShut && last.out == 0
    }

    /// 케이스에서 나온 버드가 마지막으로 알려진 닫힘 상태: 책상에 놓여 있다가 귀에 들어간 경우처럼,
    /// 카드 위로 뚜껑을 닫아 줄 것이 없으므로 스스로 접힌다(`AirPodsDropdown`).
    func wornWithLidShut(_ address: String) -> Bool {
        guard let last = said(address), Date().timeIntervalSince(last.at) <= 30 else { return false }
        return last.lidShut && last.out > 0
    }

    /// 페어 자신의 주변기기가 마지막으로 한 말을 기준으로 한 충전 상태: 케이스 안의 버드, 케이블이 꽂힌
    /// Max(양쪽 모두 같다). Bluetooth의 배터리 잔량으로는 알 수 없다. 최근 30초 동안 말이
    /// 없으면 nil이다. 침묵을 "충전 안 함"이나 "충전 중"으로 보지 않기 위해서다. 착용한 Max는
    /// 스캔을 멈추고, 그 뒤에 케이블이 꽂히거나 빠지는 것은 들리지 않는다.
    func charging(_ address: String) -> (left: Bool, right: Bool)? {
        guard let last = said(address), Date().timeIntervalSince(last.at) <= 30 else { return nil }
        if let cable = maxCharging[address] { return (cable, cable) }
        return (last.leftIn, last.rightIn)
    }

    /// 버드의 연결이 끊겼다(뚜껑이 닫혔다): 다음 열림이 다시 인정된다. 두 버드 위로 뚜껑이
    /// 닫히는 것이 방금 보인 경우만 유지하므로, 곧바로 다시 연결되어도 아무것도 내려오지 않는다.
    func forget(address: String) {
        let now = Date()
        sightings = sightings.filter {
            $0.value.address != address
                || ($0.value.lidShut && $0.value.out == 0 && now.timeIntervalSince($0.value.at) <= 10)
        }
        // 착용 중에는 스캔이 꺼져 있었으므로, 페어는 떠나지 않았는데도 들리지 않게 되었다.
        if owners[address] != nil, !scanning, cycleWork == nil { heard[address] = now }
        // Max는 한 번 벗어서 내려놓으면 연결이 끊긴다. 다음 프레임은 착용이다.
        if candidates.contains(where: { $0.address == address && AirPodsArt.kind(for: $0.productID) == .headphones }) {
            takenOff.insert(address)
        }
    }

    /// AirPods Max에는 뚜껑이 없지만 Smart Case 밖에 있을 때마다 광고한다. 상태 비트
    /// 0x02는 이어버드가 귀에 있을 때와 마찬가지로 머리에 쓰고 있는 동안 켜진다: 0x20 → 0x23 / 0x2B 착용, 0x29 /
    /// 0x21 해제, 0x20 내려놓음(2026-11-10). 예전에 착용으로 읽던 낮은 비트는 벗은 뒤에도
    /// 몇 초 동안 켜져 있어서(0x29) 카드가 접히지 않았고, 그 사이에 다시 쓰면 아무것도 내려오지
    /// 않았다. 0x02가 0 → 1로 바뀌는 에지가 카드를 내린다. 11번 바이트는 색상 코드다.
    private func handleHeadphones(_ b: [UInt8], model: UInt16, from id: UUID) {
        // 꼬리가 한 번도 읽힌 적 없는 Max: 한 모델 중 하나가 우리 것이고, 근처의 두 번째 것은
        // Mac이 우리 것에 연결하기 전까지는 거리로만 구분된다.
        let (read, guessed) = claim(b, model: model, from: id)
        guard b.count > 11, let ours = read ?? guessed.first else { return }
        let address = ours.address
        let acting = acts(id, for: address)
        let worn = b[7] & 0x02 != 0
        let was = sightings[id].map { $0.inEar == 1 } ?? (acting && takenOff.contains(address) ? false : nil)
        if acting {
            if worn { takenOff.remove(address) } else { takenOff.insert(address) }
        }
        let now = Date()
        remember(id, Sighting(address: address, at: now, inEar: worn ? 1 : 0))
        let putOn = worn && was == false
        if putOn { opened(id, address, at: now) }
        trace(b, id: id, leftSpeaking: true, out: 0, inEar: worn ? 1 : 0, lidShut: false)
        guard acting else { return }
        if putOn { traceNote("→ drop (Max on)") }

        AirPodsDropdown.shared.knownColors[address] = b[11]
        if was != worn { reevaluate() }
        // 벗었다. Smart Case 밖에서는 Max가 깨어 있고 연결된 채라서 카드를 접어 줄
        // 연결 해제가 오지 않는다.
        if was == true, !worn { AirPodsDropdown.shared.caseClosed(address: address) }
        // 케이블이 꽂히면 케이스 바이트의 상위 니블에서 0x8이 빠진다(8F → 0F, 뽑으면 다시 8F;
        // 2026-11-11). 떠 있는 카드는 케이블을 따르며, 꽂는 것만으로는 아무것도 내려오지 않는다.
        let charging = (b[9] >> 4) & 0x8 == 0
        let chargingChanged = maxCharging[address].map { $0 != charging } ?? false
        maxCharging[address] = charging
        guard putOn || chargingChanged else { return }
        let nibbles = [Int(b[8] >> 4), Int(b[8] & 0x0F)].filter { $0 != 0xF }
        let level = nibbles.max().flatMap(tenths)
        AirPodsDropdown.shared.caseOpened(address: address, productID: model, level: level, caseLevel: nil,
                                          sides: (level, level), charging: (charging, charging, false),
                                          drops: putOn)
    }

    private var maxCharging: [String: Bool] = [:]

    /// 평문 십 단위를 BatteryManager의 마지막 잔량과 비교한다. 위아래 한 단계까지 허용한다. 0xF는 알 수 없음.
    private func matches(_ address: String, _ left: Int, _ right: Int, _ caseTenths: Int) -> Bool {
        guard let device = BatteryManager.shared.devices.first(where: { $0.id == address }) else { return true }
        let known = Dictionary(device.parts.map { ($0.label, $0.percent) }, uniquingKeysWith: { a, _ in a })
        func close(_ tenthsValue: Int, _ percent: Int?) -> Bool {
            guard tenthsValue != 0xF, let percent else { return true }
            return abs(min(tenthsValue, 10) - min(percent / 10, 10)) <= 1
        }
        // 좌우는 어느 버드가 주(primary)인지에 따라 자리를 바꾼다.
        let sides = (close(left, known["L"]) && close(right, known["R"])) || (close(left, known["R"]) && close(right, known["L"]))
        return sides && close(caseTenths, known["케이스"])
    }

    private func tenths(_ value: Int) -> Int? { value == 0xF ? nil : min(value, 10) * 10 }
}
