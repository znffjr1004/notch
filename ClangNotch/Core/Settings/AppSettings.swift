import Foundation
import SwiftUI

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    /// `HookReceiver`의 포트. 이 키는 리시버보다 먼저 있었으므로 포트를 바꿔도 값이 이어진다.
    @AppStorage("telemetryOtlpPort") public var hookPort: Int = 4318
    @AppStorage("showMenuBarItem") public var showMenuBarItem: Bool = false
    @AppStorage("showSourceCodex") public var showSourceCodex: Bool = true
    @AppStorage("showSourceClaudeCode") public var showSourceClaudeCode: Bool = true

    /// 날개 비켜 주기: 커서 아래의 닫힌 날개가 옆으로 비켜난다(`WingFade`). 꺼 두면 날개를 클릭해도
    /// 가운데를 클릭할 때처럼 노치가 열린다.
    @AppStorage("wingStepAside") public var wingStepAside: Bool = true
    /// 그 툴팁: 날개가 비켜 있는 동안 노치 아래 탭이 클릭할 위치를 알려 준다(`WingOpenHint`).
    @AppStorage("wingOpenHint") public var wingOpenHint: Bool = true

    // 앱별 볼륨 믹서 (Core Audio 프로세스 탭, macOS 14.2+, 오디오 캡처 권한 필요)
    @AppStorage("enableAudioMixer") public var enableAudioMixer: Bool = false

    // 키보드 잠금 (CGEventTap 기반 시스템 전역 키보드 차단, Accessibility 권한 필요)
    @AppStorage("enableKeyboardLock") public var enableKeyboardLock: Bool = false

    // "볼륨·밝기 표시 바꾸기": macOS 볼륨/밝기 배너를 우리 조절창으로 대체하고
    // 나머지 시스템 배너는 가운데로 옮긴다 (SystemBannerCenterer + SystemControlOSD, Accessibility 필요)
    @AppStorage("centerSystemBanners") public var centerSystemBanners: Bool = true
    // "밝기 키는 다른 앱에 넘기기": HUD 스위치가 켜져 있어도 밝기 키는 계속 macOS로 전달되며,
    // 이 키로 외부 디스플레이를 조절하는 MonitorControl 같은 앱도 받는다.
    @AppStorage("passBrightnessKeys") public var passBrightnessKeys: Bool = false
    // "밝기 조절창 보이기": 그 키를 넘겨 주는 동안에도 우리 조절창이 결과와 함께 계속 뜬다.
    @AppStorage("showPassedBrightnessHUD") public var showPassedBrightnessHUD: Bool = true
    // "조절창 위치": 메뉴 막대 아래 "left", "center" 또는 "right" (SystemControlOSD).
    @AppStorage("osdPosition") public var osdPosition: String = "center"
    // macOS가 소리를 줄일 수 없는 출력(HDMI/DisplayPort 스피커)을 위한 SoftwareVolume의 오디오 탭.
    // 기본은 꺼짐: 모든 앱의 소리를 가로채기 때문. 자체 스위치가 따로 있고, 키 탭에는 Accessibility가 필요하다.
    @AppStorage("enableSoftwareVolume") public var enableSoftwareVolume: Bool = false
    // 그 탭이 건드리지 않는 번들 ID, 줄바꿈으로 구분; 각 항목은 그 헬퍼도 포함한다
    // (com.hnc.Discord → com.hnc.Discord.helper.Renderer). Discord를 넣은 이유: Go Live가
    // 그대로면 ClangNotch가 다시 재생한 친구들의 목소리를 스트리밍하기 때문 (2026-11-09).
    @AppStorage("softwareVolumeExcludedApps") public var softwareVolumeExcludedApps: String = "com.hnc.Discord"

    // 속도 테스트에서 Wi-Fi SSID를 네트워크 이름으로 표시. macOS는 SSID를 위치 서비스 뒤에
    // 숨기므로, 이 옵션을 켜는 것이 권한을 요청하는 계기가 된다.
    @AppStorage("enableNetworkName") public var enableNetworkName: Bool = true

    /// SKT 공유 데이터 (T world). 기본은 꺼짐: 사용자 본인의 SKT 계정이 필요하다.
    @AppStorage("enableTWorld") public var enableTWorld: Bool = false
    /// 정확한 핫스팟 이름; 비어 있으면 SKT 공유 데이터 카드를 숨긴다.
    @AppStorage("tworldHotspotSSID") public var tworldHotspotSSID: String = "아이폰"

    // Mac, 블루투스 액세서리, iOS 기기의 배터리 잔량.
    // 무선 iPhone/iPad 값을 읽으려면 libimobiledevice + 로컬 네트워크 권한이 필요하다.
    @AppStorage("enableBattery") public var enableBattery: Bool = true

    // 에어팟 드롭다운: AirPods가 연결되면 노치 아래에 이름과 잔량을 표시. enableBattery 필요.
    @AppStorage("enableAirPodsDropdown") public var enableAirPodsDropdown: Bool = true
    // 그 아래: AirPods, Max, 헤드셋이 20%로, 다시 10%로 떨어지면 같은 카드를 띄우고,
    // 20%를 넘겨 충전되기 전에는 다시 띄우지 않는다. 그리고 그 아래: 해당 기기에 대한 macOS 자체
    // 저전력 알림도 함께 유지 (끄면 카드만).
    @AppStorage("airPodsLowBatteryDropdown") public var airPodsLowBatteryDropdown: Bool = true
    @AppStorage("airPodsLowBatteryNotification") public var airPodsLowBatteryNotification: Bool = true
    // Mac 자체가 20%, 10%로 떨어질 때, 이 Mac의 모델로 그린 같은 카드.
    @AppStorage("macLowBatteryDropdown") public var macLowBatteryDropdown: Bool = true
    // 그 아래: 그 카드가 10초 뒤에 접힘 (끄면 닫을 때까지 유지).
    @AppStorage("macLowBatteryAutoHide") public var macLowBatteryAutoHide: Bool = true

    // 끄면: 에어팟 드롭다운이 X를 누르거나 노치 속으로 밀어 올릴 때까지 유지;
    // Max나 다른 헤드셋은 여전히 10초 뒤에 접힌다.
    @AppStorage("airPodsDropdownAutoHide") public var airPodsDropdownAutoHide: Bool = true

    // 지금 재생 표시: 재생 중인 것(macOS의 Now Playing)을 닫힌 노치의 날개에 표시하며, 읽는 데는
    // /usr/bin/perl을 쓴다 (NowPlayingMonitor). 그 아래: 무언가 재생되기 시작하면 미디어 드롭다운.
    @AppStorage("enableNowPlaying") public var enableNowPlaying: Bool = true
    @AppStorage("enableNowPlayingDropdown") public var enableNowPlayingDropdown: Bool = true
    // 그 아래도: 음파 막대가 소리를 따라가며, 재생 중인 앱에서 오디오
    // 캡처 탭으로 읽는다 (NowPlayingLevels). 끄면: 탭 없이 막대가 저 혼자 움직인다.
    @AppStorage("enableNowPlayingLevels") public var enableNowPlayingLevels: Bool = true
    // 재생이 멈추면 닫힌 노치의 미디어 날개가 "now" 또는 "later"로 사라진다 (1.5초,
    // 그동안 막대는 쉰다).
    @AppStorage("nowPlayingHideAfterStop") public var nowPlayingHideAfterStop: String = "later"
    // 에이전트(또는 테더링)가 날개를 차지하고 있을 때 오른쪽 날개 가장자리의 몇 개 막대.
    @AppStorage("nowPlayingMiniWhileWorking") public var nowPlayingMiniWhileWorking: Bool = true

    // 드롭다운 머무는 시간 (설정 › 노치), 초 단위, 드롭다운이 끝까지 내려온 시점부터 센다.
    // AirPods·Mac 카드는 자동으로 접기가 켜져 있을 때만 각자의 값을 쓴다.
    // 단 뚜껑을 닫은 채 쓰는 헤드폰과 버즈는 예외로 항상 접힌다.
    @AppStorage("foldSecondsDone") public var foldSecondsDone: Int = 5
    @AppStorage("foldSecondsTether") public var foldSecondsTether: Int = 8
    @AppStorage("foldSecondsAirPods") public var foldSecondsAirPods: Int = 6
    @AppStorage("foldSecondsHeadphones") public var foldSecondsHeadphones: Int = 10
    @AppStorage("foldSecondsMac") public var foldSecondsMac: Int = 10
    @AppStorage("foldSecondsMedia") public var foldSecondsMedia: Int = 5

    // 열린 노치 헤더에 표시할 배터리 기기 ID, 줄바꿈으로 구분.
    @AppStorage("headerBatteryDeviceIDs") public var headerBatteryDeviceIDs: String = ""

    // 닫힌 노치의 저전력 우선순위, 줄바꿈으로 구분, 앞쪽이 가장 높음.
    // 헤더 목록과는 따로 정한다.
    @AppStorage("closedBatteryPriorityIDs") public var closedBatteryPriorityIDs: String = ""

    // 닫힌 노치 배지를 끈 기기, 줄바꿈으로 구분; 각 기기는 20%를 넘으면 다시 활성화된다.
    @AppStorage("lowBatteryNotchSnoozedIDs") public var lowBatteryNotchSnoozedIDs: String = ""

    // 확장된 노치의 탭 칩 순서, NotchMode rawValue를 쉼표로 이은 값.
    // 설정에서 순서를 바꿀 수 있다; 알 수 없거나 새 모드는 NotchMode.order(from:)가 뒤에 붙인다.
    @AppStorage("notchModeOrder") public var notchModeOrder: String =
        "ai,volume,battery,keyboardLock"
    /// 탭 독의 ⋯ 안에 넣은 탭, NotchMode rawValue를 쉼표로 이은 값. 기능은 그대로 켜져 있다.
    @AppStorage("notchHiddenModes") public var notchHiddenModes: String = ""

    // 배터리 세이버: 배터리 사용 중에는 글로우를 30fps로 제한, 충전 중에는 제한 없음.
    @AppStorage("batterySaverEnabled") public var batterySaverEnabled: Bool = true

    @AppStorage("showPermissionIndicator") public var showPermissionIndicator: Bool = true
    /// 어디서든 ⌃⌥⌘J로 나를 기다리는 다음 세션을 띄운다 (`WaitingSessionHotKey`).
    @AppStorage("waitingSessionHotKey") public var waitingSessionHotKey: Bool = true
    @AppStorage("showTodoList") public var showTodoList: Bool = true
    // "플랜 표시 (사용량 카드)" Claude Code와 Codex 항목 아래: 각 사용량 카드 제목 옆의
    // 플랜 배지.
    @AppStorage("showClaudePlan") public var showClaudePlan: Bool = true
    /// Claude가 백그라운드에서 돌리는 셸·Monitor를 추적해 끝날 때까지 Done을 미룬다.
    @AppStorage("showClaudeBackgroundShells") public var showClaudeBackgroundShells: Bool = true
    /// 붙은 터미널이 없는 백그라운드 세션을 열 앱: `BackgroundSessionApp` raw value.
    @AppStorage("backgroundSessionApp") public var backgroundSessionApp: String = BackgroundSessionApp.orca.rawValue
    /// 셸 기다리는 시간: `ShellWaitTime.Mode` raw value, 직접 지정의 분.
    @AppStorage(ShellWaitTime.modeKey) public var shellWaitMode: String = ShellWaitTime.Mode.standard.rawValue
    @AppStorage(ShellWaitTime.minutesKey) public var shellWaitMinutes: Int = ShellWaitTime.defaultMinutes
    @AppStorage("showCodexPlan") public var showCodexPlan: Bool = true
    // "사용량 한도 표시" Codex 항목 아래: Codex 사용량 카드 (노치와 메뉴 막대 팝오버). 한도는
    // 세션 로그로 들어오고, 이 옵션이 켜져 있는 동안은 5분마다 로컬
    // `codex app-server`에서도 가져온다 (자체 로그인 없음, Claude와 다름).
    @AppStorage("showCodexUsage") public var showCodexUsage: Bool = true
    // 설정 › 실험 기능 › "Codex 질문에 노치에서 답하기": 답변은 Codex 앱의 내부 IPC 소켓(CodexAppIPC)과
    // 공유 데몬의 실험적 API(CodexDaemonIPC)로 들어가며,
    // 업데이트로 바뀔 수 있다. 기본은 꺼짐. 키는 처음 이름을 유지한다.
    @AppStorage("experimentalCodexAppAnswers") public var experimentalCodexAppAnswers: Bool = false
    // 설정 › 실험 기능 › "Claude 다음 단계에 노치에서 답하기": 턴이 끝난 뒤에도 남아 있다가
    // 선택으로 세션을 깨우는 Stop 훅 (NextStepHooks). 기본은 꺼짐; 훅은
    // 이 옵션이 켜져 있는 동안에만 ~/.claude/settings.json에 있다.
    @AppStorage("experimentalClaudeNextStepAnswers") public var experimentalClaudeNextStepAnswers: Bool = false
    // 설정 › 에이전트 › 보안: 권한 드롭다운은 위험 표시가 뜬 요청과, 다 보이지 않아 끝까지 읽지 않은 명령의
    // 허용을 막는다(업스트림 b6782ea·35c1b27). 위험을 아는 사람이 그래도 허용하게 하는 스위치. 기본 꺼짐.
    // 위험 표시가 뜬 요청의 "항상 허용"(규칙 저장)은 스위치와 상관없이 막는다.
    @AppStorage("permissionAllowFlagged") public var permissionAllowFlagged: Bool = false
    @AppStorage("permissionAllowUnread") public var permissionAllowUnread: Bool = false
    /// 마지막 답이 채팅으로 묻는 질문으로 끝나면 완료 대신 "확인 필요" 드롭다운과 NEEDS YOU 카드(업스트림 5526678).
    @AppStorage("detectChatQuestions") public var detectChatQuestions: Bool = true
    // 설정 › 실험 기능 › "Claude 아이콘에 모자 씌우기": 닫힌 날개의 Claude 아이콘이 세션이 하는 일에 맞는
    // 모자를 쓴다 (ClaudeIconHat). 기본은 꺼짐.
    @AppStorage("experimentalClaudeIconHats") public var experimentalClaudeIconHats: Bool = false
    /// 노치 드롭다운의 완료·주의 사운드; 열린 헤더의 벨도 포함.
    @AppStorage("notchSoundsEnabled") public var notchSoundsEnabled: Bool = true
    /// 전체 화면 앱 위에서 노치를 숨기지 않고 유지 (Mission Control은 여전히 숨김).
    @AppStorage("keepNotchInFullScreen") public var keepNotchInFullScreen: Bool = false
    /// 노치가 놓이는 디스플레이(UUID); 비어 있으면 자동, MacBook의 노치를 우선.
    /// `NotchDetector`는 같은 키를 UserDefaults에서 직접 읽는다.
    @AppStorage("notchDisplayUUID") public var notchDisplayUUID: String = ""
    /// 노치 색: "wallpaper", "auto", "light" 또는 "dark" (`NotchAppearanceMode`).
    @AppStorage("notchAppearance") public var notchAppearance: String = "dark"
    /// 배경 따라의 색: "wallpaper"(배경화면 파일에서 읽음) 또는 "custom"(`notchCustomColor`).
    @AppStorage("notchWallpaperSource") public var notchWallpaperSource: String = "wallpaper"
    /// 열린 노치·드롭다운 바탕: true 면 리퀴드 글래스(macOS 26 이상), false 면 틴트(단색). 닫힌 노치는 언제나 단색.
    @AppStorage("notchLiquidGlass") public var notchLiquidGlass: Bool = true
    /// 리퀴드 글래스의 투명도, 0…1 (`NotchGlassSurface.clarity`). 키 이름은 업스트림과 같다.
    @AppStorage("notchGlassClarity") public var notchGlassClarity: Double = NotchGlass.defaultClarity
    /// 리퀴드 글래스의 위쪽 띠 (`NotchGlassSurface.topBand`).
    @AppStorage("notchGlassTopBand") public var notchGlassTopBand: Bool = true
    /// 리퀴드 글래스의 재질: `NotchGlassMaterial` 의 raw value.
    @AppStorage("notchGlassMaterial") public var notchGlassMaterial: String = NotchGlassMaterial.frosted.rawValue
    /// 배경 따라 › 직접 지정에서 스포이트로 고른 "#RRGGBB".
    @AppStorage("notchCustomColor") public var notchCustomColor: String = ""
    /// 호버로 노치가 열릴 때의 가벼운 트랙패드 탭.
    @AppStorage("notchHapticsEnabled") public var notchHapticsEnabled: Bool = true
    /// 세션이 턴을 마칠 때의 같은 탭; 음소거한 세션은 조용하다.
    @AppStorage("doneHapticsEnabled") public var doneHapticsEnabled: Bool = true
    /// 1(가장 약함) … 8(가장 강함); 7과 8도 가장 강한 탭을 그대로 쓴다.
    @AppStorage("notchHapticStrength") public var notchHapticStrength: Int = 8
    /// 질문이나 권한 요청의 소리가 다시 나기까지 기다릴 수 있는 시간(분); 0 = 다시 울리지 않음.
    @AppStorage("attentionReminderMinutes") public var attentionReminderMinutes: Int = 5
    /// 사용량 카드: 예상 도착 눈금과 각 막대 아래의 페이스 선.
    @AppStorage("usagePaceEnabled") public var usagePaceEnabled: Bool = true
    /// 화면이 잠겨 있는 동안에는 노치 사운드 없음.
    @AppStorage("muteSoundsWhenLocked") public var muteSoundsWhenLocked: Bool = true
    /// 0–1, 시스템 볼륨 위에 얹는 값.
    @AppStorage("notchSoundsVolume") public var notchSoundsVolume: Double = 0.7
    /// 세션 줄의 컨텍스트 메뉴에서 음소거한 세션 ID, 줄바꿈으로 구분.
    @AppStorage("mutedSoundSessionIDs") public var mutedSoundSessionIDs: String = ""
    /// 쉼표로 구분한 호스트(`user@address`, `user@address:port` 또는 `~/.ssh/config` 별칭; `SSHHost` 참고)의
    /// Claude Code 세션을 앱이 소유한 SSH
    /// 역방향 터널로 노치에 미러링한다 (RemoteClaudeManager 참고).
    @AppStorage("remoteClaudeHosts") public var remoteClaudeHosts: String = ""
    /// 설정 › 에이전트 › SSH 원격 세션 스위치: 꺼져 있으면 아무것도 연결되지 않고 호스트 목록은
    /// 접혀 숨는다. 스위치가 생기기 전에 채워 둔 목록은 스위치를 켠 상태가 된다
    /// (`migrateRemoteSwitches`).
    @AppStorage("remoteClaudeEnabled") public var remoteClaudeEnabled: Bool = false
    @AppStorage("remoteCodexEnabled") public var remoteCodexEnabled: Bool = false
    /// 위와 같은 쉼표 구분 호스트, SSH로 세션 파일을 읽어
    /// 그 Codex 세션을 노치에 미러링한다 (RemoteCodexManager 참고).
    @AppStorage("remoteCodexHosts") public var remoteCodexHosts: String = ""

    // 컨텍스트 및 표시 설정
    @AppStorage("showContextProgress") public var showContextProgress: Bool = true

    // Claude 사용량 쿼터 추적
    @AppStorage("enableClaudeUsage") public var enableClaudeUsage: Bool = false
    @AppStorage("claudeUsageRefreshMode") public var claudeUsageRefreshMode: String = "smart"  // "smart" 또는 "fixed"
    @AppStorage("claudeUsageRefreshInterval") public var claudeUsageRefreshInterval: Int = 300  // 초 단위

    /// 앱 문구 언어 — 설정 창, 노치, 메뉴 막대 팝오버: "system"(2026-11-13부터 기본값:
    /// 한국어 시스템에서는 한국어, 그 외에는 영어), "ko" 또는 "en".
    /// 기존 선택이 살아남도록 키는 옛 이름을 유지한다. `L(_:_:)` 참고.
    @AppStorage("settingsLanguage") public var settingsLanguage: String = "system"

    public init() {}

    /// SSH 스위치는 호스트 목록보다 나중에 생겼다 (2026-11-12): 이미 채워 둔 목록이
    /// 기본값이 꺼짐인 스위치 뒤에서 조용해지지 않고 계속 동작하게 한다.
    func migrateRemoteSwitches() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "remoteClaudeEnabled") == nil, !SSHHost.list(remoteClaudeHosts).isEmpty { remoteClaudeEnabled = true }
    }
}

/// General에서 고른 언어의 앱 문구. UserDefaults를 직접 읽으므로
/// 메인 액터 밖(백그라운드 작업에서 만드는 상태·오류 문구)에서도 동작한다.
func L(_ korean: String, _ english: String) -> String {
    switch UserDefaults.standard.string(forKey: "settingsLanguage") {
    case "en": return english
    case "ko": return korean
    default: return systemLanguageIsKorean ? korean : english
    }
}

/// 시스템의 (또는 언어 및 지역 › 응용 프로그램에서 정한 이 앱의) 첫 번째 언어가 한국어다.
/// 한 번만 읽는다: macOS는 바뀐 언어를 어차피 다음 실행 때 앱에 넘긴다.
private let systemLanguageIsKorean = Locale.preferredLanguages.first?.hasPrefix("ko") ?? false
