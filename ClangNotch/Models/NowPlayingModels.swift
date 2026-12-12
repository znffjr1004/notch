import AppKit
import Foundation

/// macOS의 Now Playing이 아는, 지금 재생 중인 것.
struct NowPlaying: Equatable {
    var title: String
    var artist: String?
    /// 재생하는 앱: 영상을 실제로 재생하는 WebKit.GPU 프로세스일 때는 Safari.
    var bundleID: String?
    var appName: String?
    var isPlaying: Bool
    var artwork: NSImage?
    /// 음파 막대가 쓰는 색: 아트워크에서 가장 선명한 색.
    var accent: NSColor?
    /// 소리를 내는 프로세스(Safari의 WebKit.GPU), 그 레벨을 읽기 위한 것.
    var pid: pid_t?
    var duration: TimeInterval?
    /// `elapsedAt` 시점의 재생 위치, `rate`로 진행 (0이면 일시정지).
    var elapsed: TimeInterval?
    var elapsedAt: Date?
    var rate: Double = 0

    /// 지금의 재생 위치.
    func position(at now: Date) -> TimeInterval? {
        guard let elapsed else { return nil }
        let moved = isPlaying ? now.timeIntervalSince(elapsedAt ?? now) * (rate > 0 ? rate : 1) : 0
        return min(max(0, elapsed + moved), duration ?? .greatestFiniteMagnitude)
    }

    /// 한 앱의 한 트랙. 경과 시간이나 아트워크가 도착해도 새 트랙이 되지 않는다.
    var key: String { [bundleID ?? "", title, artist ?? ""].joined(separator: "\u{1F}") }

    /// 아트워크는 제목보다 알림 하나 늦게 오고, 이 트랙에서 바뀔 때만 온다:
    /// 아트워크 없는 읽기는 같은 트랙에서 `old`가 가졌던 그림을 유지하고, 새 트랙은
    /// 자기 것이 도착할 때까지 없이 시작한다.
    func keepingArtwork(of old: NowPlaying?) -> NowPlaying {
        guard artwork == nil, let old, old.key == key else { return self }
        var copy = self
        copy.artwork = old.artwork
        copy.accent = old.accent
        return copy
    }

    /// 아트워크, 없으면 앱 아이콘.
    var picture: NSImage? {
        if let artwork { return artwork }
        guard let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

extension NowPlaying {
    /// 디자인이 정한 아트워크의 색: 선명한 픽셀을 평균 낸 뒤 부드러운
    /// 밝은 틴트로 만든 것(보라색 커버는 옅은 라벤더 막대가 된다). 회색 그림이면 Nil.
    static func accent(of image: NSImage) -> NSColor? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var vivid = (r: 0.0, g: 0.0, b: 0.0, weight: 0.0)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let color = NSColor(srgbRed: CGFloat(pixels[i]) / 255, green: CGFloat(pixels[i + 1]) / 255,
                                blue: CGFloat(pixels[i + 2]) / 255, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            guard s > 0.25, b > 0.25 else { continue }
            let weight = Double(s * b)
            vivid.r += Double(color.redComponent) * weight
            vivid.g += Double(color.greenComponent) * weight
            vivid.b += Double(color.blueComponent) * weight
            vivid.weight += weight
        }
        // 대부분 회색, 검정 또는 흰색인 아트워크: 막대는 노치 자체의 색을 유지한다.
        guard vivid.weight > Double(side * side) * 0.04 else { return nil }
        let mixed = NSColor(srgbRed: vivid.r / vivid.weight, green: vivid.g / vivid.weight, blue: vivid.b / vivid.weight, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        mixed.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: min(max(s * 0.45, 0.14), 0.32), brightness: 0.9, alpha: 1)
    }
}

/// 최근 재생한 트랙의 아트워크. 다른 트랙에게서 Now Playing을 되찾은 트랙은
/// 제목만 있고 아트워크가 전혀 없이 읽힐 수 있고, 재생되는 동안에도 아트워크가 따라오지 않는다:
/// Safari의 아이콘이 표시됐다 (사용자, 2026-11-14; 그날 Safari 탭에서 읽음, 아트워크 없이 7초
/// 재생, 그림은 다음 트랙 변경에서야 돌아옴).
struct NowPlayingArtworkStore {
    static let limit = 20
    /// 최신순.
    private var kept: [(key: String, artwork: NSImage, accent: NSColor?)] = []

    /// `playing`이 가진 그림을 기억한다; 없으면 `playing`에 이 트랙이
    /// 지난번에 가졌던 그림을 붙인다 (같은 이미지: 반복일 뿐인 읽기는 변경이 아니다).
    mutating func filling(_ playing: NowPlaying) -> NowPlaying {
        let key = playing.key
        if let artwork = playing.artwork {
            if kept.first?.key != key || kept.first?.artwork !== artwork {
                kept.removeAll { $0.key == key }
                kept.insert((key, artwork, playing.accent), at: 0)
                if kept.count > Self.limit { kept.removeLast() }
            }
            return playing
        }
        guard let known = kept.first(where: { $0.key == key }) else { return playing }
        var copy = playing
        copy.artwork = known.artwork
        copy.accent = known.accent
        return copy
    }
}

/// 한 브라우저의 두 탭이 함께 재생하면 시스템의 "now playing"을 번갈아 차지한다: 각 탭이 약 5초마다 위치를
/// 보고하며 브라우저의 유일한 플레이어가 되므로 읽은 값이 몇 초마다 뒤집힌다(2026-12-09 녹화). 보여 주는 트랙이
/// 아직 재생 중일 때 `window` 안에 돌아온 트랙은 다른 탭의 차례이며, 보여 주는 것이 멈출 때까지 기다린다
/// (업스트림 13af952).
struct NowPlayingHold {
    static let window: TimeInterval = 8
    private var lastPlaying: [String: Date] = [:]

    /// `reading` 이 `shown` 을 대신하는지.
    mutating func shows(_ reading: NowPlaying, over shown: NowPlaying?, now: Date) -> Bool {
        lastPlaying = lastPlaying.filter { now.timeIntervalSince($0.value) < Self.window }
        let returning = lastPlaying[reading.key] != nil
        lastPlaying[reading.key] = reading.isPlaying ? now : nil
        guard let shown, shown.key != reading.key, lastPlaying[shown.key] != nil else { return true }
        // 일시정지된 트랙은 재생 중인 트랙을 밀어내지 않는다: 그 트랙의 일시정지가 오거나 조용해질 때까지.
        return reading.isPlaying && !returning
    }
}

/// 미디어 드롭다운이 내려오는 시점. 재생 중인 것을 보여 주려던 첫 시도는 카드가 계속 내려와서 버려졌다:
/// 소리가 여러 곳에서 나면 Now Playing 앱이 계속 주인이 바뀌고,
/// 바뀔 때마다 카드가 내려왔다. 그래서 재생 중인 것이 다른 앱으로 옮겨 가면 카드는
/// 최근 10분 안에 보여 주지 않았고 마지막 카드로부터 20초 안이 아닌 트랙에만 내려온다.
/// 마지막 카드의 앱 안에서는 새 트랙마다 하나씩 내려오며, 이전 트랙도 그렇다 (키보드로
/// 건너뛰면 20초 규칙에서 카드를 놓쳤다, 사용자 2026-11-12); 일시정지 뒤 같은 트랙이
/// 다시 재생될 때는 내려오지 않는다. 재생하는 앱이 앞에 있을 때도, 읽기를 시작할 때
/// 이미 재생 중이던 것(실행, 재설치, 브리지 재시작)에도 내려오지 않는다.
struct NowPlayingCardPolicy {
    enum Change: Equatable {
        case nothing
        /// 재생이 시작됐거나 다른 트랙이 재생된다: 잠깐 유지되면 카드가 내려올 수 있다.
        case started(key: String)
        /// 같은 트랙: 새 아트워크, 또는 일시정지.
        case sameTrack
    }

    static let repeatWindow: TimeInterval = 10 * 60
    static let minimumGap: TimeInterval = 20

    private var seeded = false
    private var shownTracks: [String: Date] = [:]
    private var lastCard = Date.distantPast
    private var lastCardKey: String?
    private var lastCardApp: String?

    /// 읽기를 처음부터 다시 시작한다: 첫 답은 이미 재생 중이던 것이다.
    mutating func restart() { seeded = false }

    /// 제목 없는 읽기: 재생 중인 것이 없거나 앱 전환이 반쯤 진행됐다.
    mutating func readNothing() { seeded = true }

    mutating func change(from old: NowPlaying?, to new: NowPlaying) -> Change {
        guard seeded else { seeded = true; return .nothing }
        if new.isPlaying, old?.isPlaying != true || old?.key != new.key { return .started(key: new.key) }
        return old?.key == new.key ? .sameTrack : .nothing
    }

    /// 변경이 유지된 뒤: 카드가 지금 내려올지. 내려오면 기록한다.
    mutating func allowsCard(for playing: NowPlaying, key: String, frontmostBundleID: String?, now: Date) -> Bool {
        shownTracks = shownTracks.filter { now.timeIntervalSince($0.value) < Self.repeatWindow }
        return wouldAllowCard(for: playing, key: key, frontmostBundleID: frontmostBundleID, now: now)
    }

    /// 아무것도 바꾸지 않는 같은 답: 트랙이 바뀌는 순간 묻는다, 그래서
    /// 날개가 새 트랙을 먼저 보여 주는 대신 카드가 내려오기 전에 비켜설 수 있다.
    func wouldAllowCard(for playing: NowPlaying, key: String, frontmostBundleID: String?, now: Date) -> Bool {
        guard playing.isPlaying, playing.key == key else { return false }
        if let bundleID = playing.bundleID, frontmostBundleID == bundleID { return false }
        let sameApp = lastCardApp != nil && playing.bundleID == lastCardApp
        if let shown = shownTracks[key], now.timeIntervalSince(shown) < Self.repeatWindow,
           !sameApp || key == lastCardKey { return false }
        if !sameApp, now.timeIntervalSince(lastCard) < Self.minimumGap { return false }
        return true
    }

    mutating func cardShown(for playing: NowPlaying, at now: Date) {
        shownTracks[playing.key] = now
        lastCard = now
        lastCardKey = playing.key
        lastCardApp = playing.bundleID
    }
}
