"""Run the real now-playing handler (3d25365 behind, 13af952 hold), the keyboard-lock media key filter, the dropdown keepalive guard and the tether permission guard cut out of
their sources, and check the shape of the volume tap teardown and Bluetooth event hand-off (HAL taps and IOBluetooth
devices can't be made in a test). Upstream 437e0d7, 9f6c851, 5291291, fb15cbf, 4fa63c0.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]


def read(path):
    return (root / path).read_text()


def method(source, head):
    start = source.index(head)
    end = source.index('\n    }\n', start) + len('\n    }\n')
    return source[start:end].replace('private func', 'func', 1)


def fail(message):
    print('FAIL: ' + message)
    sys.exit(1)


def run_swift(name, code, sources=()):
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        (tmp / 'main.swift').write_text(code)
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', *[str(root / s) for s in sources],
                        str(tmp / 'main.swift'), '-o', str(tmp / name)], check=True)
        result = subprocess.run([str(tmp / name)], capture_output=True, text=True)
        if result.returncode != 0:
            fail(f'{name}: {result.stdout.strip()} {result.stderr.strip()}')


lock = read('ClangNotch/Core/KeyboardLock/KeyboardLockManager.swift')
volume = read('ClangNotch/Core/AudioTap/SoftwareVolume.swift')
dropdown = read('ClangNotch/Views/Battery/AirPodsDropdownView.swift')
tether = read('ClangNotch/Core/Network/TetherPlaceMonitor.swift')
mixer = read('ClangNotch/Core/AudioTap/AudioMixerManager.swift')
battery = read('ClangNotch/Core/Battery/BatteryManager.swift')

# 1. 키보드 잠금 중 볼륨 키(437e0d7): 잠금 탭보다 앞의 볼륨 탭이 먼저 거른다.
globals_end = lock.index('\n/// ', lock.index('private func isBlockedMediaKeyEvent'))
run_swift('lock', f'''import AppKit
import ApplicationServices
{lock[lock.index('private let blockedMediaKeyCodes'):globals_end]}
final class Lock {{
    var isLocked = false
{method(lock, '    func blocksMediaKey(')}
}}
func media(_ key: Int32) -> CGEvent {{
    NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                       context: nil, subtype: 8, data1: Int(key) << 16 | 0xA << 8, data2: -1)!.cgEvent!
}}
@main struct Main {{
    static func main() {{
        let lock = Lock()
        let up = media(NX_KEYTYPE_SOUND_UP)
        // 볼륨 탭은 NX_SYSDEFINED 만 받는다: 막지 않는 미디어 키(밝기)는 통과.
        let brightness = media(NX_KEYTYPE_BRIGHTNESS_UP)
        guard !lock.blocksMediaKey(up) else {{ print("unlocked keyboard blocks volume up"); exit(1) }}
        lock.isLocked = true
        guard lock.blocksMediaKey(up), lock.blocksMediaKey(media(NX_KEYTYPE_MUTE)) else {{ print("locked keyboard lets volume keys through"); exit(1) }}
        guard !lock.blocksMediaKey(brightness) else {{ print("locked keyboard blocks brightness keys"); exit(1) }}
    }}
}}
''')
handle = method(volume, '    private func handle(')
blocked = handle.find('KeyboardLockManager.shared.blocksMediaKey(event) { return nil }')
if blocked < 0 or blocked > handle.index('KeyTester.shared.mediaKey') or blocked < handle.index('tapWasDisabled'):
    fail('SoftwareVolume.handle drops locked media keys right after the tap-disabled branch, before handling any key')

# 2. 드롭다운 keepalive(9f6c851): 패널의 첫 드롭에서만 present.
property = re.search(r'\n    private var keepalivePresented = false\n', dropdown)
if not property:
    fail('AirPodsDropdownContainer keeps keepalivePresented')
run_swift('drop', f'''import AppKit
struct AirPodsBlobGeometry {{}}
enum AirPodsDropdown {{ static let dropDuration = 0.3 }}
final class Keepalive {{ var presents = 0; func presentClearFrame() {{ presents += 1 }} }}
final class Container {{
    let keepalive = Keepalive()
    var keepalivePresented = false
    var geometry: AirPodsBlobGeometry?
    var settled = true
    var glass = false
    let cardLayer = CAShapeLayer(), neckLayer = CAShapeLayer()
    var needsLayout = false
    func animate(from: CGFloat, to: CGFloat, duration: Double, easeOut: Bool) {{}}
    func clearShapes() {{}}
    func layoutSubtreeIfNeeded() {{}}
{method(dropdown, '    func drop(')}
}}
@main struct Main {{
    static func main() {{
        let c = Container()
        c.drop(AirPodsBlobGeometry(), color: CGColor(gray: 0, alpha: 1), glass: false)
        c.drop(AirPodsBlobGeometry(), color: CGColor(gray: 0, alpha: 1), glass: false)
        c.drop(AirPodsBlobGeometry(), color: CGColor(gray: 0, alpha: 1), glass: false)
        guard c.keepalive.presents == 1 else {{ print("keepalive presented \\(c.keepalive.presents) times for three drops"); exit(1) }}
    }}
}}
''')

# 3. 테더링 장소(5291291): 잃은 위치 권한은 실행당 한 번 묻는다.
tick_start = tether.index('    private func tick() {')
tick_guards = tether[tick_start:tether.index('        guard isOnHotspot else {', tick_start)].replace('private func', 'func', 1)
run_swift('tick', f'''import CoreLocation
final class NetworkInfoManager {{
    static let shared = NetworkInfoManager()
    var hasLocationAccess = false
    var requests = 0
    func requestAccess() {{ requests += 1 }}
}}
struct Location {{ var authorizationStatus: CLAuthorizationStatus }}
final class Monitor {{
    var places: [String] = []
    var location = Location(authorizationStatus: .notDetermined)
    var askedForAccess = false
    var active: String? = "x"
    var reached = 0
    func setActivePlace(_ place: String?) {{ active = place }}
{tick_guards}        reached += 1
    }}
}}
@main struct Main {{
    static func main() {{
        let access = NetworkInfoManager.shared
        let m = Monitor()
        m.tick()
        guard access.requests == 0, m.active == nil else {{ print("no places: no question"); exit(1) }}
        m.places = ["home"]
        m.tick(); m.tick()
        guard access.requests == 1, m.reached == 0 else {{ print("lost permission asks once per launch, asked \\(access.requests)"); exit(1) }}
        let denied = Monitor()
        denied.places = ["home"]
        denied.location.authorizationStatus = .denied
        denied.tick()
        guard access.requests == 1 else {{ print("denied permission is not asked again"); exit(1) }}
        access.hasLocationAccess = true
        m.tick()
        guard m.reached == 1 else {{ print("with permission the check goes on"); exit(1) }}
    }}
}}
''')

# 4. 볼륨 탭 해제(fb15cbf): 메인 밖, 끈 뒤에 완성된 탭은 붙지 않는다.
stop = method(mixer, '    func stop() {\n        running = false')
if 'for s in sessions.values { s.stop() }' in stop or not re.search(
        r'let ending = Array\(sessions\.values\)\n\s+sessions = \[:\]\n\s+Task\.detached\(priority: \.userInitiated\) \{ ending\.forEach \{ \$0\.stop\(\) \} \}', stop):
    fail('AudioMixerManager.stop empties sessions and ends their taps off the main thread')
if 'if !self.running || app.gain >= 0.99 {' not in mixer:
    fail('a tap finished after the volume tab was turned off is stopped, not kept')
if re.search(r'\n\s+s\.stop\(\); sessions\[pid\] = nil', mixer) or 'session?.stop()\n                    return' in mixer:
    fail('volume tap sessions are never stopped on the main thread')

# 5. 블루투스 알림(4fa63c0): 기기 값은 받은 스레드에서 읽고 상태·onChange 는 메인에서.
events = battery[battery.index('private final class BluetoothEvents'):]
for name in ['connected', 'disconnected']:
    body = method(events, f'    @objc private func {name}(')
    if not re.search(r'let read = Device\(device\)\n\s+DispatchQueue\.main\.async \{\n\s+MainActor\.assumeIsolated \{', body):
        fail(f'BluetoothEvents.{name} reads the device where the notification arrives and hands it to the main actor')
    if 'onChange(device' in body or 'connectedAddresses' in body.split('DispatchQueue.main.async')[0]:
        fail(f'BluetoothEvents.{name} touches state off the main actor')
if 'private let onChange: @MainActor (Device?, Event) -> Void' not in events:
    fail('BluetoothEvents.onChange runs on the main actor')

# 6. Now Playing(3d25365·13af952): 뒤에서 돌아온 음악은 카드 없이, 번갈아 오는 탭은 기다린다.
monitor = read('ClangNotch/Core/Media/NowPlayingMonitor.swift')
run_swift('nowplaying', f'''import AppKit
final class AppSettings {{ static let shared = AppSettings(); var enableNowPlayingDropdown = true }}
final class MediaDropdown {{ var canDropMedia = true; func refreshMedia(_ playing: NowPlaying) {{}} }}
enum AirPodsDropdown {{ static let media = MediaDropdown() }}
final class Monitor {{
    var nowPlaying: NowPlaying?
    var policy = NowPlayingCardPolicy()
    var hold = NowPlayingHold()
    var artworkStore = NowPlayingArtworkStore()
    var cardIsComing = false
    var scheduled: [String] = []
    func scheduleCard(for key: String) {{ scheduled.append(key) }}
{method(monitor, '    private func handle(')}
}}
func line(_ title: String, _ bundle: String, playing: Bool, behind: Bool? = nil) -> [String: Any] {{
    var json: [String: Any] = ["title": title, "bundle": bundle, "playing": playing]
    if let behind {{ json["behind"] = behind }}
    return json
}}
@main struct Main {{
    static func main() {{
        for behind in [true, false] {{
            let m = Monitor()
            m.policy.readNothing()
            m.handle(line("Clip", "com.apple.Safari", playing: true))
            m.handle(line("Clip", "com.apple.Safari", playing: false))
            m.cardIsComing = false
            m.handle(line("Song", "com.apple.Music", playing: true, behind: behind ? true : nil))
            guard m.nowPlaying?.title == "Song" else {{ print("music behind a paused video shows at once"); exit(1) }}
            let cards = m.scheduled.count
            if behind, cards != 1 || m.cardIsComing {{ print("music that kept playing behind a video drops no card, got \\(cards)"); exit(1) }}
            if !behind, cards != 2 {{ print("a newly started track still schedules its card, got \\(cards)"); exit(1) }}
        }}
        let tabs = Monitor()
        tabs.policy.readNothing()
        tabs.handle(line("BGM", "com.apple.Safari", playing: true))
        tabs.handle(line("Song", "com.apple.Safari", playing: true))
        tabs.handle(line("BGM", "com.apple.Safari", playing: true))
        guard tabs.nowPlaying?.title == "Song" else {{ print("the other tab taking its turn switched the notch back"); exit(1) }}
        tabs.handle(line("Song", "com.apple.Safari", playing: false))
        tabs.handle(line("BGM", "com.apple.Safari", playing: true))
        guard tabs.nowPlaying?.title == "BGM" else {{ print("the waiting tab shows once the shown one pauses"); exit(1) }}
    }}
}}
''', sources=['ClangNotch/Models/NowPlayingModels.swift'])

print('PASS: now playing behind/hold, locked media keys, first-drop keepalive, lost tether permission asked once, volume tap teardown, Bluetooth events on main')
