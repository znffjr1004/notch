import AppKit
import Combine
import CoreAudio
import IOBluetooth
import SwiftUI

/// 음파 막대: 재생 중인 소리(`NowPlayingLevels`)를 따라 움직이는 막대로, 앨범 아트의 색을 쓴다.
/// Core Animation이 그리므로 막대가 움직이는 동안에도 닫힌 노치에서 SwiftUI 재그리기 비용이 들지
/// 않는다(SwiftUI `repeatForever`는 디스플레이 주사율로 다시 그렸다: 2026-10-04 사용량 카드 CPU 수정).
/// 레벨이 없으면(오디오 캡처 미허용, 또는 마이크를 쓰는 중인 블루투스 출력) 막대가 스스로 튕긴다.
struct MediaWaveform: NSViewRepresentable {
    struct Style: Equatable {
        let bars: Int
        let barWidth: CGFloat
        let spacing: CGFloat
        let height: CGFloat

        var width: CGFloat { CGFloat(bars) * barWidth + CGFloat(bars - 1) * spacing }

        /// 앨범 아트 옆 오른쪽 윙, Dynamic Island처럼.
        static let wing = Style(bars: 5, barWidth: 1.8, spacing: 2.2, height: 14)
        /// 에이전트나 테더링이 윙을 쓰는 동안 오른쪽 윙의 가장자리.
        static let mini = Style(bars: 3, barWidth: 1.4, spacing: 1.6, height: 10)
        static let card = Style(bars: 6, barWidth: 2.4, spacing: 2.6, height: 22)
        /// 노치 띠의 앨범 아트 위, 어두워진 하단 위에 흰색으로(사용자가 렌더를 보고 고름,
        /// 2026-11-12).
        static let onArtwork = Style(bars: 4, barWidth: 1.7, spacing: 1.3, height: 9)
    }

    let style: Style
    var playing = true
    /// 앨범 아트의 색. nil이면 노치 자체의 글자색.
    var color: NSColor? = nil
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> WaveformView { WaveformView() }

    func updateNSView(_ view: WaveformView, context: Context) {
        let ink: NSColor = scheme == .dark ? .white : .black
        view.update(style: style, color: color ?? ink, playing: playing)
    }

    final class WaveformView: NSView {
        private var bars: [CALayer] = []
        private var current: (style: Style, color: NSColor, playing: Bool)?
        private var levels: [Float]?
        private var subscription: AnyCancellable?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            subscription = NowPlayingLevels.shared.bands.sink { [weak self] levels in
                self?.receive(levels)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var intrinsicContentSize: NSSize {
            current.map { NSSize(width: $0.style.width, height: $0.style.height) } ?? .zero
        }

        func update(style: Style, color: NSColor, playing: Bool) {
            if let current, current.style == style, current.color == color, current.playing == playing { return }
            let rebuild = current?.style != style
            current = (style, color, playing)
            if rebuild {
                invalidateIntrinsicContentSize()
                bars.forEach { $0.removeFromSuperlayer() }
                bars = (0..<style.bars).map { _ in
                    let bar = CALayer()
                    bar.cornerRadius = style.barWidth / 2
                    layer?.addSublayer(bar)
                    return bar
                }
            }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.35)
            for bar in bars { bar.backgroundColor = color.withAlphaComponent(0.92).cgColor }
            CATransaction.commit()
            needsLayout = true
        }

        /// 막대가 내려가는 최저 높이: 점 정도까지 내려가 비트가 튀어오를 여유를 둔다.
        private func rest(_ style: Style) -> CGFloat { max(style.barWidth / style.height, 0.12) }

        /// 막대 하나의 레벨: 막대들을 가장 낮은 대역부터 가장 높은 대역까지 고르게 배치하고, 대역과
        /// 딱 맞지 않으면 두 대역 사이 값을 쓴다(여섯 대역에 막대 다섯 개 또는 세 개).
        private func level(for index: Int, of count: Int, in levels: [Float]) -> CGFloat {
            guard levels.count > 1, count > 1 else { return CGFloat(levels.first ?? 0) }
            let position = Float(index) * Float(levels.count - 1) / Float(count - 1)
            let low = Int(position), high = min(low + 1, levels.count - 1)
            let mix = position - Float(low)
            return CGFloat(levels[low] * (1 - mix) + levels[high] * mix)
        }

        private func receive(_ new: [Float]?) {
            let wasMetered = levels != nil
            levels = new
            guard let current else { return }
            guard let new, current.playing else {
                if wasMetered { needsLayout = true }   // 다시 튕김
                return
            }
            if !wasMetered { bars.forEach { $0.removeAnimation(forKey: "bounce") } }
            CATransaction.begin()
            // 레벨 간격 약 50 ms 동안 ease-out으로: 비트가 튀어오르고, 가라앉기 전에 다음 레벨이
            // 이어받는다.
            CATransaction.setAnimationDuration(0.08)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            let floor = rest(current.style)
            for (index, bar) in bars.enumerated() {
                let level = self.level(for: index, of: bars.count, in: new)
                bar.transform = CATransform3DMakeScale(1, floor + (1 - floor) * level, 1)
            }
            CATransaction.commit()
        }

        override func layout() {
            super.layout()
            guard let (style, _, playing) = current else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let x0 = (bounds.width - style.width) / 2
            let floor = rest(style)
            for (index, bar) in bars.enumerated() {
                bar.bounds = CGRect(x: 0, y: 0, width: style.barWidth, height: style.height)
                bar.position = CGPoint(x: x0 + CGFloat(index) * (style.barWidth + style.spacing) + style.barWidth / 2,
                                       y: bounds.midY)
                guard playing else {
                    bar.removeAllAnimations()
                    bar.transform = CATransform3DMakeScale(1, floor, 1)
                    continue
                }
                // 레벨이 있으면 막대를 직접 움직이고, 없으면 스스로 튕긴다.
                guard levels == nil else { continue }
                bar.transform = CATransform3DMakeScale(1, floor, 1)
                let middle = CGFloat(style.bars - 1) / 2
                let reach = 1 - abs(CGFloat(index) - middle) / max(middle, 1) * 0.35
                let bounce = CABasicAnimation(keyPath: "transform.scale.y")
                bounce.fromValue = floor
                bounce.toValue = reach
                // 주기를 달리해 막대들이 하나의 펄스로 맞춰지지 않게 한다.
                bounce.duration = [0.42, 0.55, 0.37, 0.61, 0.48, 0.52][index % 6]
                bounce.autoreverses = true
                bounce.repeatCount = .infinity
                bounce.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bounce.timeOffset = Double(index) * 0.17
                bar.add(bounce, forKey: "bounce")
            }
            CATransaction.commit()
        }
    }
}

/// 트랙의 앨범 아트, 없으면 재생 중인 앱의 아이콘. `keepsShape`이면 넓은 그림(영상 썸네일)을
/// 폭에 따라 박스가 늘어나는 대신 가로가 세로의 1.6배인 고정 박스 안에 통째로 넣고 위아래에
/// 여백을 둔다(사용자, 2026-11-12). 정사각형 앨범 커버는 전처럼 정사각형을 채운다.
struct MediaArtwork: View {
    let playing: NowPlaying
    let size: CGFloat
    var keepsShape = false

    private var isWide: Bool {
        guard keepsShape, let artwork = playing.artwork, artwork.size.height > 0 else { return false }
        return artwork.size.width / artwork.size.height > 1.15
    }

    var body: some View {
        if isWide, let artwork = playing.artwork {
            Image(nsImage: artwork).resizable().interpolation(.high).scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous))
                .frame(width: size * 1.6, height: size)
        } else {
            Group {
                if let artwork = playing.artwork {
                    Image(nsImage: artwork).resizable().interpolation(.high).scaledToFill()
                } else if let icon = playing.picture {
                    Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                } else {
                    Image(systemName: "music.note").resizable().scaledToFit().padding(size * 0.22)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        }
    }
}

/// 미디어 드롭다운의 내용물로, Dynamic Island의 플레이어를 본뜬 것이다(사용자 디자인,
/// 2026-11-12): 고유한 모양의 앨범 아트, 앨범 아트 색의 막대와 함께 있는 제목·아티스트,
/// 굵은 시간 줄, 큼직한 흰색 버튼과 회색 출력 선택기.
struct MediaDropdownCardContent: View {
    let playing: NowPlaying
    let visible: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                MediaArtwork(playing: playing, size: 40, keepsShape: true)
                VStack(alignment: .leading, spacing: 1) {
                    FadingLine(text: playing.title, font: .system(size: 15, weight: .semibold), color: .primary)
                    FadingLine(text: playing.artist?.isEmpty == false ? playing.artist! : (playing.appName ?? ""),
                               font: .system(size: 15), color: .secondary)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                MediaWaveform(style: .card, playing: playing.isPlaying, color: playing.accent)
                    .frame(width: MediaWaveform.Style.card.width, height: MediaWaveform.Style.card.height)
            }
            Spacer(minLength: 14)
            if playing.duration != nil {
                MediaTimeline(playing: playing)
            }
            Spacer(minLength: 10)
            ZStack {
                HStack(spacing: 34) {
                    control("backward.fill", size: 19) { NowPlayingMonitor.shared.send(.prev) }
                    control(playing.isPlaying ? "pause.fill" : "play.fill", size: 25) { NowPlayingMonitor.shared.send(.toggle) }
                    control("forward.fill", size: 19) { NowPlayingMonitor.shared.send(.next) }
                }
                HStack {
                    PinButton()
                    Spacer()
                    AudioOutputMenu()
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .scaleEffect(visible ? 1 : 0.94)
        .opacity(visible ? 1 : 0)
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: visible)
    }

    private func control(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 40, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 카드의 핀: 고정하면 남아서 아무 데나 끌 수 있고, 고정을 풀면 노치 아래로 돌아간다.
private struct PinButton: View {
    @ObservedObject private var dropdown = AirPodsDropdown.media

    var body: some View {
        Button { dropdown.togglePin() } label: {
            Image(systemName: dropdown.pinned ? "pin.fill" : "pin")
                .font(.system(size: 17, weight: .regular))
                .rotationEffect(.degrees(dropdown.pinned ? 0 : 45))
                .foregroundStyle(dropdown.pinned ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: dropdown.pinned)
        }
        .buttonStyle(.plain)
        .help(dropdown.pinned ? L("핀 풀기: 원래 자리로", "Unpin: back under the notch")
                              : L("핀 꽂기: 접히지 않고 끌어서 옮길 수 있음", "Pin: stays up and can be dragged anywhere"))
    }
}

/// 한 줄. 공간보다 긴 텍스트는 왼쪽으로 계속 흐르며 간격을 두고 자기 복사본이 뒤따라서, 끝 뒤에
/// 시작이 다시 돌아온다(사용자, 2026-11-12: 시작으로 휙 되돌아가면 끌려가는 것처럼 보였다).
/// 움직이는 동안 가장자리가 사라지며, 카드가 떠 있는 동안에만 움직인다.
struct FadingLine: View {
    let text: String
    let font: Font
    let color: HierarchicalShapeStyle
    @State private var textWidth: CGFloat = 0
    @State private var room: CGFloat = 0
    @State private var shift: CGFloat = 0
    @State private var moving = false

    private static let gap: CGFloat = 36
    private static let speed: CGFloat = 30   // 초당 포인트
    private var overflows: Bool { textWidth > room + 0.5 }

    private var line: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        HStack(spacing: Self.gap) {
            line.background(GeometryReader { Color.clear.preference(key: WidthKey.self, value: $0.size.width) })
            if overflows { line }
        }
        .onPreferenceChange(WidthKey.self) { textWidth = $0 }
        .offset(x: -shift)
        // minWidth 0: 이게 없으면 프레임이 제목 전체 폭을 차지해서, 긴 제목이 카드 내용을 양쪽 가장자리
        // 밖으로 밀어냈다(사용자 스크린샷, 2026-11-12).
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { geometry in
            Color.clear.onAppear { room = geometry.size.width }
                .onChange(of: geometry.size.width) { _, width in room = width }
        })
        .clipped()
        .mask(LinearGradient(stops: [.init(color: moving ? .clear : .black, location: 0),
                                     .init(color: .black, location: moving ? 0.06 : 0),
                                     .init(color: .black, location: overflows ? 0.88 : 1),
                                     .init(color: overflows ? .clear : .black, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .task(id: "\(text)|\(overflows)|\(Int(textWidth))") { await flow() }
    }

    /// 시작 부분을 읽을 짧은 정지 뒤, 복사본 하나의 길이씩 이동하며 각 이동은 직전 이동이 텍스트를
    /// 남긴 자리에서 시작한다(복사본이 원본이 시작한 자리에 정확히 서므로 리셋이 보이지 않는다).
    private func flow() async {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { shift = 0; moving = false }
        guard overflows else { return }
        try? await Task.sleep(for: .seconds(1.4))
        let distance = textWidth + Self.gap
        let duration = Double(distance / Self.speed)
        while !Task.isCancelled {
            withAnimation(.easeOut(duration: 0.3)) { moving = true }
            withAnimation(.linear(duration: duration)) { shift = distance }
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            withTransaction(still) { shift = 0 }
        }
    }

    private struct WidthKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }
}

/// 경과 시간, 바, 남은 시간. 바를 클릭하거나 끌면 재생 위치가 움직인다.
private struct MediaTimeline: View {
    let playing: NowPlaying
    @State private var scrub: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = playing.duration ?? 0
            let position = scrub.map { $0 * duration } ?? playing.position(at: context.date) ?? 0
            let fraction = duration > 0 ? min(1, position / duration) : 0
            HStack(spacing: 10) {
                Text(Self.clock(position))
                    .frame(width: 38, alignment: .leading)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.primary.opacity(0.16))
                        Capsule().fill(.secondary)
                            .frame(width: max(6, geometry.size.width * fraction))
                    }
                    .frame(height: scrub == nil ? 6 : 8)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { scrub = min(1, max(0, $0.location.x / geometry.size.width)) }
                        .onEnded { value in
                            let target = min(1, max(0, value.location.x / geometry.size.width)) * duration
                            NowPlayingMonitor.shared.seek(to: target)
                            scrub = nil
                        })
                }
                .frame(height: 16)
                Text("\u{2212}" + Self.clock(max(0, duration - position)))
                    .frame(width: 42, alignment: .trailing)
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .animation(.easeOut(duration: 0.15), value: scrub == nil)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// 카드 오른쪽의 출력 선택기: macOS의 오디오 출력 목록에서 현재 출력에 체크 표시를 한다.
/// 하나를 고르면 메뉴 막대의 사운드 메뉴처럼 기본 출력이 된다. `NSMenu`를 여는 평범한 버튼이다:
/// SwiftUI `Menu`는 레이블을 시스템 고유 크기로 그려서 어떤 폰트를 줘도 아이콘이 작게
/// 남았다(사용자, 2026-11-12).
struct AudioOutputMenu: View {
    var size: CGFloat = 19
    @ObservedObject private var output = AudioOutputWatcher.shared

    var body: some View {
        Button { AudioOutputPicker.shared.show() } label: {
            Image(systemName: output.symbol)
                .font(.system(size: size, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: size + 13, height: size + 11)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("소리 출력 장치", "Sound output"))
    }
}

/// 노치 띠: 열린 노치의 맨 윗줄로, 카메라 하우징 옆의 다른 것이 들어가지 않는 자리다.
/// 무언가 재생 중이면 닫힌 노치의 윙이 보여 주던 자리에 그 내용을 보여 준다: 막대가 덮인 앨범
/// 아트와 왼쪽에서 흐르는 제목, 오른쪽에는 출력 버튼과 이전 · 재생/일시정지 · 다음.
struct NotchBandNowPlaying: View {
    @ObservedObject private var monitor = NowPlayingMonitor.shared
    /// 카메라 하우징의 폭으로, 가운데를 비워 둔다.
    let housingWidth: CGFloat
    /// 앨범 아트와 제목을 클릭했다: 노치가 닫히고 미디어 드롭다운이 내려온다
    /// (사용자, 2026-11-12; 예전에는 재생 중인 앱을 앞으로 가져왔다).
    let showCard: (NowPlaying) -> Void

    var body: some View {
        if let playing = monitor.nowPlaying, !monitor.pausedLong {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Button { showCard(playing) } label: {
                        HStack(spacing: 7) {
                            ZStack(alignment: .bottom) {
                                MediaArtwork(playing: playing, size: 22)
                                // 커버 하단을 어둡게 해서 밝은 커버 위에서도 흰 막대가 보이게 한다.
                                LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                                    .clipShape(RoundedRectangle(cornerRadius: 22 * 0.24, style: .continuous))
                                MediaWaveform(style: .onArtwork, playing: playing.isPlaying, color: .white)
                                    .frame(width: MediaWaveform.Style.onArtwork.width, height: MediaWaveform.Style.onArtwork.height)
                                    .padding(.bottom, 2.5)
                            }
                            .frame(width: 22, height: 22)
                            FadingLine(text: playing.artist?.isEmpty == false ? "\(playing.title) · \(playing.artist!)" : playing.title,
                                       font: .system(size: 11.5, weight: .medium), color: .primary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("재생 카드 보기", "Show the player card"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: housingWidth + 16)
                HStack(spacing: 4) {
                    AudioOutputMenu(size: 13)
                    control("backward.fill", size: 11) { NowPlayingMonitor.shared.send(.prev) }
                    control(playing.isPlaying ? "pause.fill" : "play.fill", size: 13) { NowPlayingMonitor.shared.send(.toggle) }
                    control("forward.fill", size: 11) { NowPlayingMonitor.shared.send(.next) }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .transition(.opacity)
        }
    }

    private func control(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 출력 버튼의 그림은 출력을 따른다: AirPods(프로, Max, 일반 페어)는 블루투스 제품 id로, 그 밖의
/// 블루투스 오디오는 헤드폰으로, 나머지는 AirPlay 마크로(사용자, 2026-11-12). 이름이 아니라 id를
/// 쓴다: 페어는 흔히 이름을 바꾼다("에어팟 프로").
@MainActor
final class AudioOutputWatcher: ObservableObject {
    static let shared = AudioOutputWatcher()
    @Published private(set) var symbol = "airplayaudio"

    private init() {
        symbol = Self.currentSymbol()
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
            MainActor.assumeIsolated {
                let symbol = AudioOutputWatcher.currentSymbol()
                if AudioOutputWatcher.shared.symbol != symbol { AudioOutputWatcher.shared.symbol = symbol }
            }
        }
    }

    private static func currentSymbol() -> String {
        AudioOutputs.defaultOutput().flatMap(bluetoothSymbol) ?? "airplayaudio"
    }

    /// 블루투스 출력의 그림(AirPods는 제품 id로, 그 외는 헤드폰). 그 밖의 출력이면 nil.
    /// 조절창에도 쓴다.
    static func bluetoothSymbol(_ id: AudioObjectID) -> String? {
        let transport = AudioMixerManager.transportType(id)
        guard transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE else {
            return nil
        }
        // 블루투스 출력의 UID는 주소에 접미사가 붙은 형태다: "AA-BB-CC-11-22-33:output".
        if let uid = AudioMixerManager.strProp(id, kAudioDevicePropertyDeviceUID),
           let device = IOBluetoothDevice(addressString: String(uid.prefix(17))) {
            let productID = unsafeBitCast(device, to: BTBatteryDevice.self).productID
            if AirPodsArt.kind(for: productID) != nil { return AirPodsArt.deviceSymbol(for: productID) }
        }
        return "headphones"
    }
}

@MainActor
final class AudioOutputPicker: NSObject {
    static let shared = AudioOutputPicker()

    func show() {
        let menu = NSMenu()
        let current = AudioOutputs.defaultOutput()
        for output in AudioOutputs.all() {
            let item = NSMenuItem(title: output.name, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSNumber(value: output.id)
            item.state = output.id == current ? .on : .off
            menu.addItem(item)
        }
        // 메뉴가 열려 있으면 카드가 접힌다: 커서가 카드를 벗어났기 때문이다.
        AirPodsDropdown.media.setHovering(true)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        AirPodsDropdown.media.setHovering(false)
    }

    @objc private func pick(_ item: NSMenuItem) {
        guard let id = (item.representedObject as? NSNumber)?.uint32Value else { return }
        AudioOutputs.setDefault(AudioObjectID(id))
    }
}

enum AudioOutputs {
    struct Output { let id: AudioObjectID; let name: String }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func all() -> [Output] {
        var where_ = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0,
                  let name = AudioMixerManager.strProp(id, kAudioObjectPropertyName),
                  // 비공개 집합 장치(우리 것, 다른 앱의 탭)는 고를 수 있는 출력이 아니다.
                  !name.hasPrefix("ClangNotch"), !isHidden(id) else { return nil }
            return Output(id: id, name: name)
        }
    }

    private static func isHidden(_ id: AudioObjectID) -> Bool {
        var hidden = address(kAudioDevicePropertyIsHidden)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &hidden, 0, nil, &size, &value) == noErr && value != 0
    }

    static func defaultOutput() -> AudioObjectID? {
        AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
    }

    static func setDefault(_ id: AudioObjectID) {
        var where_ = address(kAudioHardwarePropertyDefaultOutputDevice)
        var value = id
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil,
                                   UInt32(MemoryLayout<AudioObjectID>.size), &value)
    }
}
