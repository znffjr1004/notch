import AppKit
import Foundation

/// 지금 재생 표시: 재생 중인 것, 닫힌 노치의 날개와 미디어 드롭다운용.
///
/// macOS 15.4부터 MediaRemote는 Apple 서명 프로세스에만 답하므로, 우리는 `/usr/bin/perl` 안에서 읽는다:
/// perl이 `libClangNotchNowPlaying.dylib`(`NowPlayingBridge/`에서 빌드)를 로드하고
/// 그 `cn_stream`을 호출하며, 이는 재생 중인 것이 바뀔 때마다 JSON 한 줄을 출력한다. 프로세스 하나가,
/// MediaRemote 자체 알림으로, 그리고 무언가 재생되는 동안에는 5초 타이머로 깨어나
/// 다시 읽고(일부 앱이 알리지 않는 정지를 잡기 위해), 이 앱이 사라지면 스스로 종료한다.
/// macOS 27.2.1에서 확인 (2026-11-12): 우리 프로세스에서 직접 호출하면 아무것도 돌아오지 않고,
/// perl 안에서 같은 호출은 제목, 아티스트, 앱, 아트워크를 돌려준다.
@MainActor
final class NowPlayingMonitor: ObservableObject {
    static let shared = NowPlayingMonitor()

    @Published private(set) var nowPlaying: NowPlaying? {
        didSet {
            NowPlayingLevels.shared.follow(nowPlaying)
            if oldValue?.isPlaying != nowPlaying?.isPlaying || nowPlaying == nil {
                updateLinger(from: oldValue, to: nowPlaying)
                updatePausedLong()
            }
            if nowPlaying == nil, oldValue != nil { AirPodsDropdown.media.mediaGone() }
        }
    }

    /// 3분간 일시정지: 노치 띠도 놓아 준다. Music 같은 앱은 일시정지한
    /// 트랙을 종료할 때까지 "now playing"으로 유지하고, 하루 종일 거기 남아 있었다 (사용자, 2026-11-12).
    @Published private(set) var pausedLong = false
    private var pausedWork: DispatchWorkItem?
    private static let pausedLimit: TimeInterval = 3 * 60

    private func updatePausedLong() {
        pausedWork?.cancel()
        if pausedLong { pausedLong = false }
        guard let nowPlaying, !nowPlaying.isPlaying else { return }
        let work = DispatchWorkItem { NowPlayingMonitor.shared.pausedLong = true }
        pausedWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pausedLimit, execute: work)
    }

    /// 미디어 드롭다운이 내려와 있다. 그동안 날개는 비켜선다. 안 그러면 같은 아트워크와 막대가
    /// 두 번 보인다. 드롭다운이 올라가면 날개가 다시 튀어 돌아온다(사용자, 2026-11-12).
    @Published private(set) var cardIsDown = false

    /// 트랙이 방금 바뀌었고 변경이 유지되면 카드가 내려온다: 날개는 이미 비켜서고,
    /// 안 그러면 새 트랙이 그 순간 먼저 날개에 보인다 (사용자, 2026-11-12).
    @Published private(set) var cardIsComing = false

    /// 재생이 방금 멈췄고 날개가 잠시 남는다 (설정 › 기능 › 멈추면 숨기기 "잠시 뒤"),
    /// 그동안 막대는 쉰다. 일부 앱이 트랙 사이에 "paused"를 보고하는 순간도 덮는다.
    @Published private(set) var lingers = false
    private var lingerWork: DispatchWorkItem?
    private static let lingerTime: TimeInterval = 1.5

    /// 닫힌 노치에 표시: 무언가 재생 중이고(또는 방금 멈춰 머무는 중), 기능이
    /// 켜져 있고(꺼져 있으면 멈추고 `nowPlaying`은 nil), 카드가 내려와 있지도
    /// 내려오려는 중도 아니다.
    var isShowing: Bool {
        guard let nowPlaying else { return false }
        return (nowPlaying.isPlaying || lingers) && !cardIsDown && !cardIsComing
    }

    /// 재생 → 정지: 머무르거나 아니거나. 그 외의 것은 모두 머무름을 끝낸다.
    private func updateLinger(from old: NowPlaying?, to new: NowPlaying?) {
        lingerWork?.cancel()
        guard old?.isPlaying == true, let new, !new.isPlaying,
              AppSettings.shared.nowPlayingHideAfterStop == "later" else {
            if lingers { lingers = false }
            return
        }
        lingers = true
        let work = DispatchWorkItem { NowPlayingMonitor.shared.lingers = false }
        lingerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lingerTime, execute: work)
    }

    func setCardIsDown(_ down: Bool) {
        if cardIsDown != down { cardIsDown = down }
        NowPlayingLevels.shared.setCardDown(down)
    }

    private var process: Process?
    private var startedAt = Date.distantPast
    private var buffer = Data()
    /// 시작 후 몇 초 안에 종료한다; 세 번 그러면 다음 시도는 `restLimit` 뒤라, 이를 거부하는 macOS 에서
    /// perl 을 계속 다시 시작하지도, 영영 포기하지도 않는다(업스트림 83daa44).
    private var quickExits = 0
    private static let restLimit: TimeInterval = 300
    /// perl 이나 브리지 라이브러리가 없다: 다시 시도할 것이 없다.
    private var bridgeMissing = false
    private var retryWork: DispatchWorkItem?
    private var policy = NowPlayingCardPolicy()
    private var hold = NowPlayingHold()
    private var artworkStore = NowPlayingArtworkStore()
    private var dropWork: DispatchWorkItem?

    private var commands: FileHandle?

    /// 카드가 내려오려면 변경이 이만큼 유지되어야 한다: 앱을 전환하면 중간
    /// 상태를 거친다. 1.2초는 백그라운드 앱에서는 느리게 느껴졌다 (사용자, 2026-11-12).
    private static let settleDelay: TimeInterval = 0.35

    private static let perlScript = """
        use DynaLoader;
        my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
        my $sym = DynaLoader::dl_find_symbol($lib, "cn_stream") or die DynaLoader::dl_error();
        DynaLoader::dl_install_xsub("main::cn_stream", $sym);
        cn_stream();
        """

    private init() {}

    /// `--demo --demo-scene media`: 날개용으로 지어낸 트랙; 실제로 읽는 것은 없다.
    func demoApply(_ playing: NowPlaying?) {
        nowPlaying = playing
    }

    /// 설정 › 기능 › 지금 재생 표시.
    func sync() {
        if AppSettings.shared.enableNowPlaying { start() } else { stop() }
    }

    private func start() {
        guard process == nil, !bridgeMissing, !DemoMode.isActive else { return }
        let perl = URL(fileURLWithPath: "/usr/bin/perl")
        guard let library = Bundle.main.privateFrameworksURL?.appendingPathComponent("libClangNotchNowPlaying.dylib"),
              FileManager.default.fileExists(atPath: library.path),
              FileManager.default.isExecutableFile(atPath: perl.path) else {
            debugLog("[NowPlaying] perl or the bridge is missing; off")
            bridgeMissing = true
            return
        }
        let process = Process()
        process.executableURL = perl
        process.arguments = ["-e", Self.perlScript, library.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // 명령은 여기로 들어간다; 브리지는 이것이 닫히면 종료하므로 이 앱보다 오래 살 수 없다.
        let input = Pipe()
        process.standardInput = input
        // 메인 큐에서 순서대로: 아트워크 줄은 여러 읽기에 걸치는데, 별도 Task들은
        // 만든 순서대로 실행된다고 보장하지 않는다.
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { NowPlayingMonitor.shared.receive(data, from: process) } }
        }
        process.terminationHandler = { ended in
            DispatchQueue.main.async { MainActor.assumeIsolated { NowPlayingMonitor.shared.exited(ended) } }
        }
        do {
            try process.run()
        } catch {
            debugLog("[NowPlaying] perl didn't start: \(error)")
            bridgeMissing = true
            return
        }
        self.process = process
        commands = input.fileHandleForWriting
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        startedAt = Date()
        buffer = Data()
        policy.restart()
        hold = NowPlayingHold()
    }

    private func stop() {
        retryWork?.cancel()
        dropWork?.cancel()
        cardIsComing = false
        let running = process
        process = nil
        try? commands?.close()
        commands = nil
        running?.terminate()
        nowPlaying = nil
    }

    private func exited(_ ended: Process) {
        guard ended === process else { return }
        process = nil
        try? commands?.close()
        commands = nil
        nowPlaying = nil
        dropWork?.cancel()
        cardIsComing = false
        let ranFor = Date().timeIntervalSince(startedAt)
        quickExits = ranFor < 10 ? quickExits + 1 : 0
        debugLog("[NowPlaying] bridge exited (\(ended.terminationStatus)) after \(Int(ranFor))s")
        guard AppSettings.shared.enableNowPlaying else { return }
        let next = Self.nextTry(quickExits: quickExits)
        quickExits = next.quickExits
        if next.wait > 5 { debugLog("[NowPlaying] bridge keeps exiting; next try in \(Int(next.wait)) s") }
        let work = DispatchWorkItem { NowPlayingMonitor.shared.sync() }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + next.wait, execute: work)
    }

    /// 브리지가 끝난 뒤 다음 시도까지: 보통 5초, 빨리 세 번 끝나면 `restLimit` 쉬고 셈을 새로.
    static func nextTry(quickExits: Int) -> (wait: TimeInterval, quickExits: Int) {
        quickExits >= 3 ? (restLimit, 0) : (5, quickExits)
    }

    private func receive(_ data: Data, from source: Process) {
        guard source === process else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { handle(json) }
        }
    }

    private func handle(_ json: [String: Any]) {
        let playing = json["playing"] as? Bool ?? false
        guard let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            // 제목 없음: 재생 중인 것이 더 이상 없거나 앱 전환이 반쯤 진행됐다.
            if !playing { nowPlaying = nil }
            policy.readNothing()
            return
        }
        let old = nowPlaying
        var new = NowPlaying(title: title, artist: json["artist"] as? String,
                             bundleID: json["parent"] as? String ?? json["bundle"] as? String,
                             appName: json["app"] as? String, isPlaying: playing, artwork: nil)
        new.pid = (json["pid"] as? Int).map { pid_t($0) }
        new.duration = (json["duration"] as? Double).flatMap { $0 > 0 ? $0 : nil }
        new.elapsed = json["elapsedtime"] as? Double
        new.elapsedAt = (json["ts"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? Date()
        new.rate = json["playbackrate"] as? Double ?? (playing ? 1 : 0)
        if let art = json["art"] as? String, let data = Data(base64Encoded: art), let image = NSImage(data: data) {
            new.artwork = image
            new.accent = NowPlaying.accent(of: image)
        }
        new = artworkStore.filling(new.keepingArtwork(of: old))
        guard hold.shows(new, over: old, now: Date()), new != old else { return }
        let change = policy.change(from: old, to: new)
        // 일시정지된 영상 아래에서 계속 재생되던 음악이 돌아온 것이다(브리지의 `behind`): 멈춘 적이 없으니
        // 카드를 내리지 않는다(업스트림 3d25365).
        let behind = json["behind"] as? Bool ?? false
        if case .started(let key) = change, !behind, AppSettings.shared.enableNowPlayingDropdown,
           AirPodsDropdown.media.canDropMedia,
           policy.wouldAllowCard(for: new, key: key,
                                 frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, now: Date()) {
            cardIsComing = true
        }
        nowPlaying = new
        switch change {
        case .started(let key):
            // 올라와 있는 카드는 새 트랙을 즉시 보여 준다 (다음 버튼, 플레이리스트).
            AirPodsDropdown.media.refreshMedia(new)
            if !behind { scheduleCard(for: key) }
        // 올라와 있거나 일시정지된 카드의 새 아트워크.
        case .sameTrack: AirPodsDropdown.media.refreshMedia(new)
        case .nothing: break
        }
    }

    private func scheduleCard(for key: String) {
        dropWork?.cancel()
        let work = DispatchWorkItem { NowPlayingMonitor.shared.dropCard(for: key) }
        dropWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    /// 재생하는 앱을 앞으로 가져온다.
    static func openApp(of playing: NowPlaying) {
        guard let bundleID = playing.bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    enum Command: String { case toggle, next, prev }

    /// 미디어 드롭다운의 버튼. MediaRemote는 명령도 Apple 서명 프로세스에서만 받으므로
    /// 브리지를 통해 간다.
    func send(_ command: Command) { write(command.rawValue) }

    func seek(to seconds: TimeInterval) { write("seek \(seconds)") }

    private func write(_ line: String) {
        try? commands?.write(contentsOf: Data((line + "\n").utf8))
    }

    /// 재생 시작 시 드롭다운, `NowPlayingCardPolicy`가 정한다.
    private func dropCard(for key: String) {
        // 표시 여부와 무관하게 날개는 여기서부터 카드를 따른다: 내려가거나, 오지 않았으면 돌아온다.
        defer { cardIsComing = false }
        guard AppSettings.shared.enableNowPlayingDropdown, let playing = nowPlaying else { return }
        let now = Date()
        guard policy.allowsCard(for: playing, key: key,
                                frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, now: now),
              AirPodsDropdown.media.showMedia(playing) else { return }
        policy.cardShown(for: playing, at: now)
    }
}
