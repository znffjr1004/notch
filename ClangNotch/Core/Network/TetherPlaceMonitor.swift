// TetherPlaceMonitor.swift
// Mac 이 저장된 장소(집, 회사…)의 iPhone 핫스팟에 붙어 있는 동안 노치가 잔소리한다 — 진짜 Wi-Fi 가 있는 곳에서
// 모바일 데이터를 태우고 있는 것이다.

import AppKit
import CoreLocation
import CoreWLAN
import Network

struct TetherPlace: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    let latitude: Double
    let longitude: Double
    var radius: Double = 200
}

/// 감지할 때마다 새 값이므로, 장소가 같아도 노치가 알린다.
struct TetherAlert: Equatable {
    let id = UUID()
    let placeName: String
}

@MainActor
final class TetherPlaceMonitor: NSObject, ObservableObject {
    static let shared = TetherPlaceMonitor()

    @Published private(set) var places: [TetherPlace] = [] {
        didSet { save() }
    }
    @Published private(set) var alert: TetherAlert?
    /// Mac 이 지금 테더링 중인 저장된 장소. 테더링이 끝날 때까지 유지되므로, 노치 알림을 놓쳐도 경고가 남는다.
    @Published private(set) var activePlaceName: String?
    /// 현재 장소에서 테더링한 총 분(分), 닫힌 노치의 "집 · 12분" 용. 이 앱이 Mac 이 거기 있다고 판단한 때부터 센다 — 이미
    /// 핫스팟에 붙은 채로 집에 도착하면 연결이 시작된 때가 아니라 0 에서 시작하고, 앱을 다시 실행해도 0 에서 시작한다.
    @Published private(set) var connectedMinutes = 0
    private var placeSince: Date?

    var connectedLabel: String {
        switch connectedMinutes {
        case ..<1:  return L("방금", "just now")
        case ..<60: return L("\(connectedMinutes)분", "\(connectedMinutes)m")
        default:
            let hours = connectedMinutes / 60, minutes = connectedMinutes % 60
            return minutes == 0 ? L("\(hours)시간", "\(hours)h") : L("\(hours)시간 \(minutes)분", "\(hours)h \(minutes)m")
        }
    }
    @Published private(set) var isLocating = false
    @Published private(set) var lastError: String?

    /// 대체 타이머의 간격(새 연결 자체는 `pathMonitor` 로 온다). 위치 확인과 알림은 테더링이 이어지는 동안 더 느린 주기로
    /// 반복한다.
    private let pollInterval: TimeInterval = 60
    private let alertInterval: TimeInterval = 10 * 60
    /// 같은 핫스팟에서 장소를 떠나도 네트워크에는 아무 변화가 없으므로 위치 확인만이 알아챈다. 한 장소에서 경고하는 동안에는
    /// 이 간격으로 확인한다. 알림은 제 주기를 유지한다.
    private let placeRecheckInterval: TimeInterval = 2 * 60
    private var lastAlert: Date?
    private static let storageKey = "tetherPlaces"

    private let location = CLLocationManager()
    /// 네트워크 변화(핫스팟 ↔ Wi-Fi)는 일어나는 즉시 여기로 온다. 타이머는 대체일 뿐이다. 변화가 있을 때 OS 가 우리를
    /// 깨우므로, 유휴 시에는 비용이 없다.
    private let pathMonitor = NWPathMonitor()
    private var timer: Timer?
    private var lastCheck: Date?
    private var awaitingCheck = false
    private var pendingPlaceName: String?
    private var fixTimeoutTask: Task<Void, Never>?
    /// 이번 실행에서 위치 권한을 이미 물었는지(잃은 권한은 실행당 한 번만 묻는다).
    private var askedForAccess = false

    private override init() {
        super.init()
        location.delegate = self
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let stored = try? JSONDecoder().decode([TetherPlace].self, from: data) {
            places = stored
        }
    }

    /// 실행할 때 호출된다 — 알림이 어떤 탭도 열려 있지 않아도 울려야 한다.
    /// `--demo --demo-scene tether`: 위치나 네트워크를 읽지 않고, 저장된 장소에서 테더링 중인 상태.
    func demoTether(place: String) {
        activePlaceName = place
        connectedMinutes = 12
        alert = TetherAlert(placeName: place)
    }

    func start() {
        // 데모는 위치나 네트워크를 읽지 않는다. `demoTether` 가 보여 줄 것을 정한다.
        guard timer == nil, !DemoMode.isActive else { return }
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        pathMonitor.start(queue: .main)
        // 한 장소에서 잠들고 다른 장소에서 깨어나도 같은 핫스팟 연결이 유지될 수 있으므로, 직전 판정을 다음 10분 확인까지
        // 그대로 둘 수 없다.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.recheck() }
        }
        tick()
    }

    func addCurrentLocation(named name: String) {
        guard !name.isEmpty else { return }
        pendingPlaceName = name
        isLocating = true
        lastError = nil
        requestFreshFix()
    }

    func remove(_ id: TetherPlace.ID) {
        places.removeAll { $0.id == id }
        recheck()
    }

    func rename(_ name: String, for id: TetherPlace.ID) {
        guard let index = places.firstIndex(where: { $0.id == id }) else { return }
        places[index].name = name
    }

    func setRadius(_ radius: Double, for id: TetherPlace.ID) {
        guard let index = places.firstIndex(where: { $0.id == id }) else { return }
        places[index].radius = radius
        recheck()
    }

    /// 테더링 중에 장소 목록이 바뀌었다 — 다음 10분 확인이 아니라 지금 판정한다.
    private func recheck() {
        lastCheck = nil
        tick()
    }

    private var isOnHotspot: Bool {
        let hotspot = AppSettings.shared.tworldHotspotSSID
        return !hotspot.isEmpty && CWWiFiClient.shared().interface()?.ssid() == hotspot
    }

    private func tick() {
        guard !places.isEmpty else {
            setActivePlace(nil)
            return
        }
        guard NetworkInfoManager.shared.hasLocationAccess else {
            // 장소는 권한이 있을 때 저장됐으니 "묻지 않음"은 권한을 잃었다는 뜻이다(새로 서명한 사본은 처음부터
            // 시작한다): 말없이 확인을 멈추지 말고 실행당 한 번 묻는다(업스트림 5291291).
            if !askedForAccess, location.authorizationStatus == .notDetermined {
                askedForAccess = true
                NetworkInfoManager.shared.requestAccess()
            }
            setActivePlace(nil)
            return
        }
        guard isOnHotspot else {
            // 핫스팟에서 벗어났다: 다음 연결은 곧바로 알린다.
            lastCheck = nil
            setActivePlace(nil)
            return
        }
        if let placeSince {
            let minutes = Int(Date().timeIntervalSince(placeSince) / 60)
            if connectedMinutes != minutes { connectedMinutes = minutes }
        }
        let checkInterval = activePlaceName == nil ? alertInterval : placeRecheckInterval
        if let lastCheck, Date().timeIntervalSince(lastCheck) < checkInterval { return }
        lastCheck = Date()
        awaitingCheck = true
        requestFreshFix()
    }

    /// `requestLocation()` 은 locationd 가 캐시한 위치를 그대로 돌려주는데, 깨어난 직후에는 그것이 Mac 이 마지막에 있던
    /// 곳이다 — 지금은 다른 곳인데 집으로 나온다. 새 위치가 올 때까지(`handleFix` 가 캐시된 것을 건너뛴다) 또는 타임아웃이
    /// 포기할 때까지 업데이트가 이어진다.
    private func requestFreshFix() {
        location.startUpdatingLocation()
        fixTimeoutTask?.cancel()
        fixTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.handleFailure()
        }
    }

    private func stopLocating() {
        location.stopUpdatingLocation()
        fixTimeoutTask?.cancel()
        fixTimeoutTask = nil
    }

    private func handleFix(_ fix: CLLocation) {
        guard fix.horizontalAccuracy >= 0, fix.timestamp.timeIntervalSinceNow > -30 else { return }
        stopLocating()
        let coordinate = fix.coordinate
        if let name = pendingPlaceName {
            places.append(TetherPlace(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude))
            pendingPlaceName = nil
            isLocating = false
            // 지금 테더링 중인 장소를 추가하면 곧바로 경고해야 한다. 이 위치는 지금 서 있는 곳이므로, 다음 10분 확인을 기다리지
            // 말고 바로 판정한다.
            if isOnHotspot {
                lastCheck = Date()
                awaitingCheck = true
            }
        }
        if awaitingCheck {
            awaitingCheck = false
            let here = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            // 위치를 기다리는 동안 핫스팟이 끊길 수 있다.
            let place = isOnHotspot ? places.first(where: {
                here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) <= $0.radius
            }) : nil
            let previousPlaceName = activePlaceName
            setActivePlace(place?.name)
            // 새 장소는 즉시 알리고, 같은 곳에 머물면 `alertInterval` 마다만 반복한다.
            if let place, place.name != previousPlaceName
                || lastAlert.map({ Date().timeIntervalSince($0) >= alertInterval }) ?? true {
                lastAlert = Date()
                alert = TetherAlert(placeName: place.name)
            }
        }
    }

    /// 실제로 바뀐 것만 발행한다 — 메뉴 막대는 발행될 때마다 아이콘을 다시 그린다.
    private func setActivePlace(_ name: String?) {
        guard activePlaceName != name else { return }
        activePlaceName = name
        placeSince = name == nil ? nil : Date()
        if connectedMinutes != 0 { connectedMinutes = 0 }
    }

    private func handleFailure() {
        stopLocating()
        if pendingPlaceName != nil {
            lastError = L("현재 위치를 받지 못했습니다. 잠시 후 다시 시도하세요.", "Couldn't get the current location. Try again shortly.")
        }
        if awaitingCheck {
            // 확인되지 않았다고 해서 "아직 그 장소"인 것은 아니다: 다음 확인까지 경고를 내린다.
            setActivePlace(nil)
        }
        pendingPlaceName = nil
        isLocating = false
        awaitingCheck = false
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(places) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}

extension TetherPlaceMonitor: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last else { return }
        Task { @MainActor in self.handleFix(fix) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 이번 것 뒤에도 업데이트는 계속 시도한다. 타임아웃이 포기 시점을 정한다.
        if (error as? CLError)?.code == .locationUnknown { return }
        Task { @MainActor in self.handleFailure() }
    }
}
