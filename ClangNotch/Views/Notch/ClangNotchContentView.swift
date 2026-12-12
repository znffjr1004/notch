import SwiftUI
import Combine
import AppKit

enum NotchMode: String, CaseIterable, Identifiable {
    case ai, volume, keyboardLock, battery, shelf

    var id: String { rawValue }

    var expandedSize: CGSize { openNotchSize }

    /// 탐색 메뉴와 설정에서 표시하는 이름.
    var label: String {
        switch self {
        case .ai:           return "Agents"
        case .volume:       return "Volume"
        case .keyboardLock: return "Keyboard"
        case .battery:      return "Battery"
        case .shelf:        return "Shelf"
        }
    }

    /// 저장은 rawValue 쉼표 나열. 저장값에 없는 케이스(나중에 추가된 탭)는 뒤에 붙인다 —
    /// Shelf 만은 Agents 바로 뒤에 끼운다(저장값에 Agents 도 없으면 역시 뒤).
    static func order(from stored: String) -> [NotchMode] {
        var saved = stored.split(separator: ",").compactMap { NotchMode(rawValue: String($0)) }
        // 선반은 나중에 생겼다: 세션과 배터리 사이, Agents 바로 뒤에 들어간다.
        if !saved.contains(.shelf), let agents = saved.firstIndex(of: .ai) {
            saved.insert(.shelf, at: agents + 1)
        }
        return saved + allCases.filter { !saved.contains($0) }
    }

}

struct ClangNotchContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var notchVM = NotchViewModel()
    @StateObject private var settings = AppSettings.shared
    @StateObject private var appearance = NotchAppearance.shared
    @StateObject private var claudeCodeManager = ClaudeCodeManager.shared
    @StateObject private var codexManager = CodexManager.shared
    // 관찰하지 않는다: 이들이 발행하는 값을 읽도록 넘겨받은 탭만 관찰한다. 그러지 않으면 소리 나는
    // 앱의 복사본이나 변경이 노치 전체를 다시 그리게 된다.
    private let audioMixer = AudioMixerManager.shared
    @StateObject private var keyboardLockManager = KeyboardLockManager.shared
    @StateObject private var batteryManager = BatteryManager.shared
    @StateObject private var tetherMonitor = TetherPlaceMonitor.shared
    @StateObject private var nowPlayingMonitor = NowPlayingMonitor.shared
    /// 커서가 올라가 있는 닫힌 윙(`wingFade`).
    @ObservedObject private var ui = UICoordinator.shared
    @State private var expandedMode: NotchMode = .ai
    @State private var hoverTask: Task<Void, Never>?
    @State private var isHoverGrown = false
    @State private var hoverExitNotBefore = Date.distantPast
    @State private var isMenuTracking = false
    /// 파일을 노치 위로 끌고 있다(파일 선반).
    @State private var isFileDragOver = false
    @ObservedObject private var shelfStore = ShelfStore.shared
    @State private var showStartupGlow = false
    @State private var startupGlowTask: Task<Void, Never>?
    @State private var showQuestionNotice = false
    /// 확대 버튼으로 키운 질문 드롭다운(Claude 질문만).
    @State private var questionExpanded = false
    /// 질문 드롭다운이나 다음 단계 드롭다운의 닫기 알약이 열려 있다. 드롭다운이 들어올 때
    /// 지우고 나갈 때는 지우지 않아서, 접혀 사라지는 드롭다운은 계속 캡슐을 보여 준다.
    @State private var questionDismissOpen = false
    @ObservedObject private var chatQuestionCenter = ChatQuestionCenter.shared
    /// 확인 필요 드롭다운의 X 캡슐이 "지우기"로 펼쳐졌는지.
    @State private var chatQuestionDismissOpen = false
    /// 질문 드롭다운이 지금 보여 주는 질문(한 번에 하나씩). 날개 헤더의 "질문 n/m" 이 쓴다.
    @State private var questionStep = 0
    @State private var codexInputRequest: CodexInputRequest?
    @State private var claudeInputRequest: ClaudeInputRequest?
    /// 방금 정상적으로 끝난 Claude나 Codex의 턴. 닫힌 윙이 3s 동안 Done을 보여 준다.
    @State private var doneFlash: DoneFlash?
    @State private var doneFlashTask: Task<Void, Never>?
    /// 작업 중인 세션이 안전모에 이르면 올려서 윙을 다시 그리게 한다(아이콘 모자).
    @State private var hatClock = 0
    @StateObject private var permissionCenter = PermissionRequestCenter.shared
    @State private var showPermissionNotice = false
    /// 화면에 있는 요청으로, 드롭다운이 접히는 동안에도 계속 보여 주기 위해 보관한다.
    @State private var shownPermission: PermissionRequestItem?
    /// 전체 보기를 누른 권한 요청.
    @State private var expandedPermission: UUID?
    /// 노치 아래 매달린 탭 독의 크기: 클릭 영역(`updateInteractiveRegion`)에 쓴다.
    @State private var detachedDockSize = CGSize.zero
    /// 세션 줄에서 열어 세션 화면이 보여 주는 세션.
    @State private var sessionDetail: SessionDetailTarget?
    @State private var doneNotice: DoneNotice?
    @State private var doneNoticeTask: Task<Void, Never>?
    /// 다른 드롭다운이 노치를 쥐고 있는 동안 도착한 종료로, 그 드롭다운이 사라지면 보여 준다.
    @State private var pendingDoneNotice: DoneNotice?
    /// clear 가 아직 안 돈 `foldPeek`: 닫힌 뒤 다시 보기는 노치를 그쪽에 맡긴다.
    @State private var foldingPeek = false
    @State private var tetherPlaceName: String?
    @State private var tetherNoticeTask: Task<Void, Never>?
    @State private var closedJellyScaleX: CGFloat = 1
    @State private var closedJellyScaleY: CGFloat = 1
    @State private var closedJellyContentOpacity: Double = 1
    @State private var showClosedJellyRipple = false
    @State private var closedJellyTask: Task<Void, Never>?
    @State private var showClosedJellyDismiss = false
    @State private var closedJellyDismissTask: Task<Void, Never>?
    @State private var closedDisplayedLabel = ""
    @State private var pendingClosedLabel: String?
    @State private var closedLabelTransitionTask: Task<Void, Never>?
    /// 표면이 상태 사이에서 크기가 바뀌는 동안은 false이고, 글로우는 그것을 기다린다.
    @State private var isGlowSettled = true
    @State private var glowSettleTask: Task<Void, Never>?
    /// 현재 크기 변경이 닫힌 노치에서 시작됐는지.
    @State private var glowExpandsFromClosed = false

    private let animationSpring = Animation.interactiveSpring(response: 0.38, dampingFraction: 0.8, blendDuration: 0)
    private let hoverGrowScale = CGSize(width: 1.06, height: 1.12)
    private var sizeAnimation: Animation {
        guard notchVM.notchState == .closed else { return reduceMotion ? animationSpring : notchOpenSpring }
        // 접힘은 내려앉을 때까지 자기 곡선을 유지하고, 그 뒤로는 윙에서만 크기가
        // 바뀌며 그것은 윙 콘텐츠의 `closedWingResizeAnimation`과 맞아야 한다.
        return notchVM.isSettlingClosed ? notchVM.closeAnimation : closedWingResizeAnimation
    }
    private var modeSwitchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .interactiveSpring(response: 0.3, dampingFraction: 0.86)
    }

    private var modeContentTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .blurFade(radius: 6).combined(with: .scale(scale: 0.985, anchor: .top))
    }

    private let startupGlowColor = Color(red: 0.55, green: 0.8, blue: 0.9)
    private let startupBrightColor = Color(red: 0.75, green: 0.9, blue: 1.0)
    private let errorGlowColor = Color(red: 0.9, green: 0.2, blue: 0.2)
    private let errorBrightColor = Color(red: 1.0, green: 0.3, blue: 0.3)
    private let claudeGlowColor = Color(red: 0.9, green: 0.4, blue: 0.1)
    private let claudeBrightColor = Color(red: 1.0, green: 0.55, blue: 0.2)
    // Claude 수준의 휘도로 끌어올렸다: 더 어두운 파랑은 검은 노치 위에서 쓸고 지나가는
    // 테두리를 거칠고 굼뜨게 보이게 했다.
    private let codexGlowColor = Color(red: 0.2, green: 0.5, blue: 1.0)
    private let codexBrightColor = Color(red: 0.5, green: 0.75, blue: 1.0)
    // 닫힌 윙의 GPT 아이콘 글로우는 원래의 Codex 파랑을 유지한다.
    private let codexIndicatorColor = Color(red: 0.1, green: 0.3, blue: 0.7)
    // Apple Pay의 확인 파랑(다크 모드 시스템 파랑).
    private let doneBlue = Color(red: 0.04, green: 0.52, blue: 1.0)

    private struct DoneFlash: Equatable {
        enum Source { case claude, codex }
        let id = UUID()
        let source: Source
        /// 끝난 턴. Done 윙을 탭하면 그 세션으로 간다.
        var turn: CompletedTurn?
    }

    private struct DoneNotice: Equatable {
        let source: DoneFlash.Source
        let turn: CompletedTurn
        let projectName: SessionLabel
        /// 턴이 채팅으로 묻는 질문으로 끝났다: 완료 대신 확인 필요 드롭다운이고, 저절로 접히지 않는다.
        var question: ChatQuestionCenter.Item? = nil
        let at = Date()
    }

    private var isExpanded: Bool {
        notchVM.notchState == .open || notchVM.notchState == .peeking
    }

    /// 설정 › 노치 › 노치 색: 닫힌 윙을 포함한 노치 전체에 적용된다.
    private var theme: NotchTheme { appearance.theme(settings) }

    private var notchScheme: ColorScheme { theme.scheme }

    private var topCornerRadius: CGFloat {
        isExpanded ? cornerRadiusInsets.opened.top : cornerRadiusInsets.closed.top
    }

    private var bottomCornerRadius: CGFloat {
        isExpanded ? cornerRadiusInsets.opened.bottom : cornerRadiusInsets.closed.bottom
    }

    /// Claude Code에 실제 활동이 있는지(유예 기간만이 아닌) 판단한다.
    private var claudeHasRealActivity: Bool {
        claudeCodeManager.state.isActive
            || visibleClaudeStates.contains { $0.isActive }
    }

    /// 다음 프롬프트까지 숨겨진 것을 뺀 Claude 세션들의 상태.
    private var visibleClaudeStates: [ClaudeCodeState] {
        claudeCodeManager.sessionStates.filter { !claudeCodeManager.isHidden($0.key) }.map(\.value)
    }

    /// Codex에 실제 활동이 있는지(유예 기간만이 아닌) 판단한다.
    private var codexHasRealActivity: Bool {
        settings.showSourceCodex && (codexManager.state.isActive
            || codexManager.sessionStates.values.contains { $0.isActive })
    }

    private var hasSimultaneousClaudeCodexActivity: Bool {
        claudeHasRealActivity && codexHasRealActivity
    }

    /// 현재 활성인 AI 소스가 있는지.
    private var anyAIActive: Bool {
        claudeCodeManager.hasAnySessionActivity
            || (settings.showSourceCodex && codexManager.hasAnySessionActivity)
    }

    /// 한 번 재생되는 닫힌 노치 진입에 쓰는 실제 작업 상태. 유지되는 유휴 세션은 다시 일으키지 않고,
    /// 도구가 바뀌어도 현재 패널은 그대로 유지한다.
    private var hasLiveAgentActivity: Bool {
        claudeHasRealActivity || codexHasRealActivity
    }

    private var hasVolume: Bool { settings.enableAudioMixer }

    private var hasBattery: Bool { settings.enableBattery }

    /// 열린 헤더는 요약 줄과 헤더 버튼이 물리 노치 아래에 한 줄 더 들어가야 한다.
    private var headerHeight: CGFloat {
        notchVM.notchState == .open ? notchVM.closedNotchSize.height + openHeaderHeight : notchVM.closedNotchSize.height
    }

    /// 설정에서 지정한 순서대로, 지금 쓸 수 있는 탭만. 탭이 보이는지는 설정 › 기능의 스위치
    /// 하나로만 정한다(2026-11-12: 노치 › 탭의 체크박스와 둘이서 엇갈려 없앰).
    private var visibleModes: [NotchMode] {
        NotchMode.order(from: settings.notchModeOrder).filter(isAvailable)
    }

    /// 고른 탭이 숨겨지거나 사라졌으면 남은 첫 탭으로 넘어간다.
    private var activeMode: NotchMode {
        visibleModes.contains(expandedMode) ? expandedMode : (visibleModes.first ?? .ai)
    }

    private func isAvailable(_ mode: NotchMode) -> Bool {
        switch mode {
        case .ai:           return true
        case .volume:       return hasVolume
        case .keyboardLock: return hasKeyboardLock
        case .battery:      return hasBattery
        case .shelf:        return true
        }
    }

    /// 설정을 잠그는 도중에 껐더라도 실제로 잠겨 있는 동안은 true다 —
    /// 키보드가 아직 막혀 있는데 잠금 해제 컨트롤이 사라지면 안 된다.
    private var hasKeyboardLock: Bool { settings.enableKeyboardLock || keyboardLockManager.isLocked }

    /// 리퀴드 글래스: 열린 노치와 드롭다운만, 닫힌 노치나 그 날개는 아니다.
    private var surfaceIsGlass: Bool {
        settings.notchLiquidGlass && NotchGlass.available && notchVM.notchState != .closed
    }

    /// 패널에서 접으면 물리적 노치에 내려앉을 때까지 표면을 검게 두었다가 한 프레임에 내린다 —
    /// 이미 카메라 하우징 아래에 있어서 퇴장 효과가 없다.
    private var notchBackground: Color {
        notchActive || notchVM.isSettlingClosed || !notchVM.hasPhysicalNotch ? theme.surface ?? .black : .clear
    }

    /// 노치 크롬을 아예 그릴지 여부. 완전 유휴(AI 없음, 펼침 아님)이면 끈다 —
    /// 물리적 노치 아래에 검은 막대를 두지 않으며, 노치가 없는 화면은
    /// 맨 표면을 그대로 둔다(`notchBackground`).
    private var baseNotchActive: Bool {
        notchVM.notchState != .closed
            || anyAIActive
            || keyboardLockManager.isLocked
            || tetherMonitor.activePlaceName != nil
            || !claudeCodeManager.sessionsNeedingPermission.isEmpty
            || !claudeCodeManager.sessionsAwaitingInput.isEmpty
            || (settings.showSourceCodex && !codexManager.pendingInputRequests.isEmpty)
            // 채팅 질문은 훅 질문과 달리 세션을 기다림 상태로 두지 않는다: 이것 없이는 활동 유예 뒤 배경이
            // 투명해지고 질문 날개만 남는다.
            || hasChatQuestions
            || batteryManager.closedNotchLowBattery != nil
            || doneFlash != nil
            || nowPlayingMonitor.isShowing
    }

    /// 에이전트 없이 닫힌 노치에 나와 있는 날개: 음악, 테더링, 배터리 부족.
    private var wingsOut: Bool {
        nowPlayingMonitor.isShowing || tetherMonitor.activePlaceName != nil
            || batteryManager.closedNotchLowBattery != nil
    }

    private var notchActive: Bool {
        baseNotchActive || showClosedJellyDismiss || isHoverGrown
    }

    private var pointerContext: NotchPointerContext {
        NotchPointerContext(
            isClosed: notchVM.notchState == .closed,
            isPeeking: notchVM.notchState == .peeking,
            hasDoneFlashTurn: doneFlash?.turn != nil,
            showsDoneNotice: doneNotice != nil,
            showsTetherNotice: tetherPlaceName != nil,
            showsQuestionOrPermission: showQuestionNotice || showPermissionNotice
        )
    }

    /// 활동 글로우 테두리 조건(body가 타입 체크를 통과하도록 분리했다).
    private var shouldShowActivityGlow: Bool {
        // 에이전트가 작업하는 동안 열린 패널과 드롭다운의 외곽선도 따라간다.
        guard doneFlash == nil else { return false }
        // 질문이나 권한 드롭다운은 물어본 세션이 응답을 기다리며 유휴여도 글로우가 켜진다.
        if notchVM.notchState == .peeking && (showQuestionNotice || showPermissionNotice) { return true }
        // 완료 드롭다운은 실제로 아직 진행 중인 작업이 있을 때만 글로우가 켜진다: 끝난 세션의
        // 활동 유예 기간이 켰다가 드롭다운 도중에 끊었다.
        if notchVM.notchState == .peeking && doneNotice != nil {
            return claudeHasRealActivity || codexHasRealActivity
        }
        return claudeCodeManager.hasAnySessionActivity
            || (settings.showSourceCodex && codexManager.hasAnySessionActivity)
    }

    /// 닫힌 상태에서 열 때 테더링 글로우는 이미 있던 닫힌 스윕 뷰와 같아서
    /// 표면과 함께 크기가 바뀌므로 숨길 필요가 없다 — 경고가 깜박이며 사라지지 않는다.
    /// 닫힌 상태에서 시작/오류 글로우가 그려져 있으면 테더링 글로우가 새로 생겼다는 뜻이다: 숨긴다.
    private var tetherGlowGrowsWithSurface: Bool {
        glowExpandsFromClosed && notchVM.notchState != .closed
            && tetherMonitor.activePlaceName != nil
            && !showStartupGlow
    }

    /// 글로우 테두리 오버레이(타입 체크 속도를 위해 body 모디파이어 체인에서 분리했다).
    @ViewBuilder
    private var glowOverlay: some View {
        ZStack {
            if showStartupGlow && notchVM.notchState == .closed {
                NotchGlowBorder(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                glowColor: startupGlowColor, brightColor: startupBrightColor, wingFade: wingFade)
            } else if tetherMonitor.activePlaceName != nil {
                // 저장된 장소에서의 테더링: 에이전트가 작업 중이든 아니든 글로우가 빨강으로 쓸고 지나간다.
                // 닫힌 상태에서 열 때는 표면이 가라앉을 때까지 닫힌 스윕을 유지한다.
                NotchGlowBorder(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                glowColor: errorGlowColor, brightColor: errorBrightColor,
                                tracesOutline: notchVM.notchState != .closed
                                    && (isGlowSettled || !glowExpandsFromClosed),
                                wingFade: wingFade)
            } else if shouldShowActivityGlow {
                let showBothSources = hasSimultaneousClaudeCodexActivity
                    && !((showQuestionNotice || showPermissionNotice) && notchVM.notchState == .peeking)
                NotchGlowBorder(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                glowColor: showBothSources ? codexGlowColor : currentGlowColor,
                                brightColor: showBothSources ? codexBrightColor : currentBrightColor,
                                secondaryGlowColor: showBothSources ? claudeGlowColor : nil,
                                secondaryBrightColor: showBothSources ? claudeBrightColor : nil,
                                tracesOutline: notchVM.notchState != .closed,
                                wingFade: wingFade)
            }

            if showClosedJellyRipple && notchVM.notchState == .closed {
                ClosedNotchJellyRipple(
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    // 조용한 노치에서 음악이 윙을 펼치면 물결이 에이전트가 아니라 앨범 아트의 색으로
                    // 퍼진다(Claude 주황으로 나왔다, 사용자 2026-11-12).
                    glowColor: !hasLiveAgentActivity && nowPlayingMonitor.isShowing
                        ? Color(nsColor: nowPlayingMonitor.nowPlaying?.accent ?? .white)
                        : currentBrightColor
                )
                // 물결이 퍼지는 가장자리 밖에서도.
                .mask { WingFadeMask(fade: wingFade).animation(WingFade.animation, value: wingFade).padding(-24) }
            }

            if notchVM.notchState == .closed && !closedDisplayedLabel.isEmpty {
                ClosedNotchToolTransitionWipe(
                    trigger: closedDisplayedLabel,
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    glowColor: hasSimultaneousClaudeCodexActivity ? codexBrightColor : currentBrightColor,
                    secondaryGlowColor: hasSimultaneousClaudeCodexActivity ? claudeBrightColor : nil
                )
                .mask { WingFadeMask(fade: wingFade).animation(WingFade.animation, value: wingFade).padding(-24) }
            }
        }
    }

    /// 선택된 탭 칩의 색조.
    private let chipAccent = NotchPalette.accent
    /// 키보드 잠금 표시 — 호박색, 앱에서 "무언가 잡혀 있다"는 톤.
    private let lockedTint = Color(red: 1.0, green: 0.78, blue: 0.3)

    /// 코디네이터의 모니터가 전한 노치 위 커서 진입(true)/이탈(false).
    private var cursorHoverPublisher: AnyPublisher<Bool, Never> {
        let enter = NotificationCenter.default.publisher(for: .notchCursorEntered).map { _ in true }
        let exit = NotificationCenter.default.publisher(for: .notchCursorExited).map { _ in false }
        return enter.merge(with: exit).eraseToAnyPublisher()
    }

    /// 활성 소스에 따라 어떤 글로우 색을 쓸지 정한다.
    private var currentGlowColor: Color {
        if showPermissionNotice && notchVM.notchState == .peeking {
            return permissionCenter.queue.first?.agent == .codex ? codexGlowColor : claudeGlowColor
        }
        if showQuestionNotice && notchVM.notchState == .peeking {
            return codexInputRequest == nil ? claudeGlowColor : codexGlowColor
        }
        if claudeHasRealActivity {
            return claudeGlowColor
        } else if codexHasRealActivity {
            return codexGlowColor
        } else if settings.showSourceCodex && codexManager.hasAnySessionActivity && !claudeCodeManager.hasAnySessionActivity {
            return codexGlowColor
        }
        return claudeGlowColor
    }

    /// 활성 소스에 따라 어떤 밝은 색을 쓸지 정한다.
    private var currentBrightColor: Color {
        if showPermissionNotice && notchVM.notchState == .peeking {
            return permissionCenter.queue.first?.agent == .codex ? codexBrightColor : claudeBrightColor
        }
        if showQuestionNotice && notchVM.notchState == .peeking {
            return codexInputRequest == nil ? claudeBrightColor : codexBrightColor
        }
        if claudeHasRealActivity {
            return claudeBrightColor
        } else if codexHasRealActivity {
            return codexBrightColor
        } else if settings.showSourceCodex && codexManager.hasAnySessionActivity && !claudeCodeManager.hasAnySessionActivity {
            return codexBrightColor
        }
        return claudeBrightColor
    }

    /// 현재 상태의 보이는 노치 외곽선. 닫힌 본체는 헤더 하나 높이다.
    private var notchSurfaceSize: CGSize {
        CGSize(width: notchVM.notchSize.width,
               height: isExpanded ? notchVM.notchSize.height : notchVM.closedNotchSize.height)
    }

    /// 윙이 없으면 닫힌 표면은 맨 노치이고 `NotchShape`가 옆면을 프레임에서 `topCornerRadius`만큼
    /// 안쪽에 두는데 — 카메라 하우징 안쪽 4pt라서 시작 글로우가 노치 안쪽에 선을 그렸다. 글로우를
    /// 양쪽 플레어만큼 넓혀서 옆면이 하우징 바로 바깥에 놓이게 한다. 윙이 있으면 옆면이 어차피
    /// 메뉴 막대에 나와 있다.
    private var glowSurfaceWidth: CGFloat {
        guard notchVM.notchState == .closed,
              notchVM.notchSize.width <= notchVM.closedNotchSize.width + 0.5 else { return notchSurfaceSize.width }
        return notchVM.closedNotchSize.width + topCornerRadius * 2
    }

    private var notchVisual: some View {
        notchBody
            .padding(.horizontal, isExpanded ? expandedNotchInset : cornerRadiusInsets.closed.bottom)
            .padding(.bottom, isExpanded ? 12 : 0)
            // 닫힘, 엿보기, 열림 상태 내내 가운데 정렬된 프레임 아이덴티티 하나를 유지한다.
            // 여기서 조건부로 삽입하면 열린 헤더가 한쪽에서 먼저 배치됐다.
            .frame(width: notchVM.notchSize.width,
                   height: isExpanded ? notchVM.notchSize.height : nil, alignment: .top)
            .overlay(alignment: .bottomTrailing) {
                if showsQuestionResizeHandle {
                    CornerResizeHandle(cornerRadius: cornerRadiusInsets.opened.bottom) { toggleQuestionExpanded() }
                        // 표면 자신의 모서리에서: 옆면이 위쪽 모서리 반경만큼 안쪽에 있다.
                        .padding(.trailing, cornerRadiusInsets.opened.top)
                        .help(questionExpanded ? L("작게", "Smaller") : L("크게", "Larger"))
                        .transition(.opacity)
                }
            }
            .contentShape(
                NotchShape(
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius
                )
            )
            // 창은 노치 위를 빼고는 클릭이 통과하므로, 코디네이터의 커서 모니터가 호버를 구동한다
            // (SwiftUI 자체의 .onHover는 안정적으로 발화하지 못한다).
            .onReceive(cursorHoverPublisher) { hovering in
                handleHover(hovering)
            }
            .onReceive(NotificationCenter.default.publisher(for: .notchClickedOutside)) { _ in
                guard notchOutsideClickCloses(pointerContext, isMenuTracking: isMenuTracking) else { return }
                hoverTask?.cancel()
                dismissQuestionNotice()
                notchVM.close()
                updateInteractiveRegion()
            }
            .onDrop(of: [.fileURL], isTargeted: $isFileDragOver) { providers in
                loadFileURLs(providers) { shelfStore.add($0) }
                return true
            }
            .onChange(of: isFileDragOver) { _, targeted in
                switch notchFileDragAction(pointerContext, isTargeted: targeted, isShelf: activeMode == .shelf) {
                case .openShelf:
                    expandedMode = .shelf
                    openSelectedMode()
                case .switchToShelf:
                    sessionDetail = nil
                    expandedMode = .shelf
                case .none:
                    break
                }
            }
            .onTapGesture {
                // 탭할 때만 연다. 열려 있는 동안 빈 곳을 탭해도 닫지 않는다 —
                // 버튼을 살짝 빗나간 것이 노치를 닫아서는 안 된다(노치 바깥을 클릭하면
                // 닫힌다).
                switch notchTapAction(pointerContext) {
                case .focusDoneSession:
                    if let doneFlash, let turn = doneFlash.turn {
                        focusSession(doneFlash.source, turn.sessionId)
                        acknowledge(doneFlash.source, turn.sessionId)
                    }
                case .open:
                    // 가리키고 있으면 완료 드롭다운을 읽도록 붙잡아 두고, 클릭하면 노치가 열린다.
                    // 예전에는 드롭다운이 저절로 접힐 때까지 기다렸다.
                    if doneNotice != nil {
                        doneNoticeTask?.cancel()
                        doneNotice = nil
                    }
                    if settings.notchHapticsEnabled { TrackpadHaptics.tap(strength: settings.notchHapticStrength) }
                    openSelectedMode()
                case .ignore:
                    break
                }
            }
            // 마스크, 글로우, 젤리 스케일은 고정 폭 컨테이너에 놓고 그 안의 모양만 크기가 바뀐다.
            // 이 효과들이 크기가 바뀌는 프레임 자체에 걸려 있으면 내용이 움직이는 프레임의 왼쪽 가장자리를
            // 기준으로 그려졌다: 열 때 모든 것이 옆으로 ~65pt 미끄러지고 오른쪽이 마지막에 따라 들어왔다.
            .frame(width: windowSize.width, alignment: .top)
            .background(alignment: .top) {
                // 두 레이어를 모두 마운트해 두어 프레임이 마스크와 보조를 맞춰 애니메이션된다.
                // 닫을 때 뷰를 바꾸면 마스크가 아직 줄어드는 중에 닫힌 배경이 최종 크기로 삽입되어
                // 각진 모서리가 보였다.
                ZStack {
                    notchBackground
                        .opacity(surfaceIsGlass ? 0 : 1)
                    // 고른 색은 어디서나 평평하고, 원래의 어두운 모습만
                    // 열린 노치의 검정에서 슬레이트로 가는 페이드를 갖는다.
                    if theme.surface == nil {
                        LinearGradient(colors: [.black, NotchPalette.background], startPoint: .top, endPoint: .bottom)
                            .opacity(notchVM.notchState == .open && !surfaceIsGlass ? 1 : 0)
                    }
                    // 닫혀 있는 동안에는 유리와 함께 트리에서 빠진다.
                    if surfaceIsGlass {
                        NotchGlassSurface(color: theme.surface ?? .black,
                                          shape: NotchShape(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius),
                                          clarity: settings.notchGlassClarity, topBand: settings.notchGlassTopBand,
                                          raisedTop: NotchGlass.raisedTop)
                            .transition(.opacity)
                    }
                }
                .frame(width: notchSurfaceSize.width, height: notchSurfaceSize.height)
            }
            .mask(alignment: .top) {
                // 애니메이션은 마스크에만 둔다: 노치 전체에 두면 커서가 윙에 있는 동안
                // 내려오는 드롭다운까지 가로챈다.
                WingFadeMask(fade: wingFade)
                    .animation(WingFade.animation, value: wingFade)
                    .clipShape(NotchShape(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius))
                    .frame(width: notchSurfaceSize.width, height: notchSurfaceSize.height)
            }
            // 매달린 표면과 함께이므로 닫힌 노치의 젤리 스케일도 받는다.
            .overlay(alignment: .top) {
                if settings.wingOpenHint {
                    WingOpenHint(notchHeight: notchVM.closedNotchSize.height, shown: !wingFade.isSolid,
                                 surface: theme.surface ?? .black)
                }
            }
            .overlay(alignment: .top) {
                if dockDetached {
                    modeSwitcher
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { detachedDockSize = $0 }
                        .padding(.top, notchSurfaceSize.height + Self.detachedDockGap)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .top) {
                glowOverlay
                    .frame(width: glowSurfaceWidth, height: notchSurfaceSize.height)
                    // 상태를 바꾸면 글로우가 최종 크기로 나타나는 새 뷰로 바뀌어 아직 크기가 바뀌는 표면보다
                    // 앞서므로, 그 뒤에 페이드인한다.
                    .opacity(isGlowSettled || tetherGlowGrowsWithSurface ? 1 : 0)
            }
            .modifier(IdleLandingFade(height: notchSurfaceSize.height,
                                      closedHeight: notchVM.closedNotchSize.height,
                                      isLanding: notchVM.isSettlingClosed && !baseNotchActive && notchVM.hasPhysicalNotch))
            .onChange(of: notchVM.notchState) { oldState, newState in
                // 드롭다운 <-> 열린 패널은 표면과 함께 크기가 바뀌는 같은 외곽선 추적 글로우를
                // 유지한다. 거기서 숨기면 반 초 동안 깜박이며 꺼질 뿐이었다.
                guard (oldState == .closed) != (newState == .closed) else { return }
                glowSettleTask?.cancel()
                var hide = Transaction(animation: nil)
                hide.disablesAnimations = true
                withTransaction(hide) {
                    isGlowSettled = false
                    glowExpandsFromClosed = oldState == .closed
                }
                // 접힘은 자기 곡선이 끝날 때 내려앉는다: 거기서 열림 스프링의 450ms를 기다리면
                // 닫힌 노치가 잠시 글로우 없이 있게 된다.
                let wait = newState == .closed ? notchVM.closeDuration : 0.45
                glowSettleTask = Task {
                    // 열림 스프링은 300ms에도 아직 가라앉는 중이다. 그때 그린 글로우는 바운스를 탄다.
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeIn(duration: 0.2)) { isGlowSettled = true }
                }
            }
            // 표시만의 변형: 닫힌 표면이 카메라에서 자라 나오는 동안 레이아웃과 패널의
            // 클릭 통과 영역은 고정된다.
            .scaleEffect(
                x: closedJellyScaleX * (isHoverGrown ? hoverGrowScale.width : 1),
                y: closedJellyScaleY * (isHoverGrown ? hoverGrowScale.height : 1),
                anchor: .top
            )
    }

    private var notchChangesA: some View {
        notchVisual
                .onChange(of: chatQuestionSyncKey) { _, key in
                    chatQuestionCenter.sync(claudeActive: key.claudeActive, claudeListed: key.claudeListed,
                                            claudeHookSessions: key.claudeHookSessions,
                                            codexActive: key.codexActive, codexListed: key.codexListed,
                                            codexHookSessions: key.codexHookSessions)
                }
                .onChange(of: settings.detectChatQuestions) { _, on in
                    if !on { chatQuestionCenter.clearAll() }
                }
                .onChange(of: chatQuestionCenter.items) { _, items in
                    // 답을 받았거나(세션이 다시 일함) 지운 질문의 드롭다운은 걷는다.
                    if let pending = pendingDoneNotice?.question, !items.contains(where: { $0.id == pending.id }) {
                        pendingDoneNotice = nil
                    }
                    if let shown = doneNotice?.question, !items.contains(where: { $0.id == shown.id }) {
                        dismissDoneNotice()
                    }
                }
                .onChange(of: notchVM.notchState) { _, newState in
                    if newState != .closed {
                        resetClosedJellyReveal()
                        isHoverGrown = false
                    }
                    // 열면 탭의 크기로 돌아간다(세션 화면은 더 넓게 만들어 놓았다).
                    if newState == .open {
                        notchVM.resizeOpen(to: activeMode.expandedSize)
                    }
                    updateInteractiveRegion()
                }
                .onChange(of: notchVM.notchSize) { _, _ in
                    updateInteractiveRegion()
                }
                .onChange(of: settings.wingStepAside) { _, _ in
                    updateInteractiveRegion()
                }
                .onChange(of: settings.showSourceClaudeCode) { _, _ in
                    claudeCodeManager.syncHooks()
                }
                .onChange(of: dockDetached) { updateInteractiveRegion() }
                .onChange(of: detachedDockSize) { updateInteractiveRegion() }
                .onChange(of: settings.showSourceCodex) { _, enabled in
                    codexManager.setTrackingEnabled(enabled)
                }
    }

    private var layoutChanges: some View {
        notchChangesA
            // 믹서는 탭이 화면에 있을 때만 오디오 프로세스를 자주 찾는다.
            .onChange(of: notchVM.notchState == .open && activeMode == .volume, initial: true) { _, visible in
                audioMixer.setTabVisible(visible)
            }
            .onChange(of: activeMode) { _, mode in
                hoverExitNotBefore = Date().addingTimeInterval(0.55)
                sessionDetail = nil
                notchVM.resizeOpen(to: mode.expandedSize)
            }
            // 세션 화면을 떠나는 것(뒤로, 다른 탭, 또는 노치 닫힘)은 본 것으로 친다.
            .onChange(of: sessionDetail) { old, new in
                if let old, old != new { acknowledge(old.agent == .claude ? .claude : .codex, old.sessionId) }
            }
            .onChange(of: permissionCenter.queue) { _, queue in
                handlePermissionQueue(queue)
            }
            // 답 버튼과 Send는 읽기 전용 목록보다 커서 다시 맞춘다.
            .onChange(of: permissionCenter.answerableQuestionSessions) { _, _ in
                if showQuestionNotice, !showPermissionNotice, let request = claudeInputRequest {
                    triggerClaudeInputNotice(request)
                }
            }
            .onChange(of: notchVM.notchState) { _, state in
                // 패널이 열려 있는 동안 도착한 요청이나 차례를 기다린 Done 은 닫히면 내려온다.
                // 속도 알림처럼 닫힘 애니메이션이 끝나기를 기다려서 둘이 부딪치지 않게 한다. 아직 접히는 중인
                // 드롭다운은 스스로 다시 확인한다(업스트림 b074543).
                if state == .closed { sessionDetail = nil }
                guard state == .closed else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard notchVM.notchState == .closed, !foldingPeek,
                          !permissionCenter.queue.isEmpty || pendingDoneNotice != nil else { return }
                    restorePeek()
                }
            }
    }

    private var decoratedNotch: some View {
        VStack(spacing: 0) {
            layoutChanges
                .onChange(of: hasLiveAgentActivity) { wasActive, isActive in
                    if !wasActive && isActive {
                        cancelClosedJellyDismiss()
                        // 이미 나와 있는 날개는 에이전트 날개로 넓어진다: 표면을 다시 튀어나오게 하면 날개가 먼저 닫혔다(업스트림 4bc7ed9).
                        if !wingsOut { triggerClosedJellyReveal() }
                    } else if !isActive {
                        resetClosedJellyReveal()
                    }
                }
                // 조용한 노치에서 음악이 시작되면 에이전트의 윙처럼 튀어나오고,
                // 표면이 전체 크기로 불쑥 나타나지 않는다.
                .onChange(of: nowPlayingMonitor.isShowing) { wasShowing, isShowing in
                    guard !wasShowing, isShowing, !hasLiveAgentActivity, tetherMonitor.activePlaceName == nil else { return }
                    cancelClosedJellyDismiss()
                    triggerClosedJellyReveal()
                }
                .onChange(of: claudeCodeManager.lastCompletedTurn) { _, turn in
                    guard let turn, settings.showSourceClaudeCode, !claudeCodeManager.isHidden(turn.sessionId) else { return }
                    handleCompletedTurn(turn, .claude)
                }
                .onChange(of: codexManager.lastCompletedTurn) { _, turn in
                    guard let turn, settings.showSourceCodex else { return }
                    handleCompletedTurn(turn, .codex)
                }
                .onChange(of: baseNotchActive) { wasActive, isActive in
                    // 패널에서 접으면 노치에 내려앉고 거기서 대신 지운다.
                    if wasActive && !isActive && !notchVM.isSettlingClosed {
                        triggerClosedJellyDismiss()
                    } else if isActive {
                        cancelClosedJellyDismiss()
                    }
                }
                .onChange(of: notchVM.isSettlingClosed) { _, settling in
                    // 유휴 노치에 내려앉은 접힘은 위의 닫기를 건너뛰었으므로, 그 넓은 레이아웃 때문에 다음 진입에서
                    // 이미 전체 크기인 글로우 뒤로 검은 표면이 자라나게 된다. 표면이 비어 있는
                    // 지금 초기화한다.
                    guard !settling else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        if !baseNotchActive, notchVM.notchState == .closed {
                            notchVM.resetClosedPresentationAfterDismiss()
                        }
                    }
                }
                .onChange(of: claudeCodeManager.pendingInputRequests, initial: true) { old, requests in
                    if let request = requests.first, request != claudeInputRequest {
                        // `old == requests`는 실행 시 첫 패스다: 이미 기다리고 있는 질문은 조용히 둔다.
                        // 다음 단계 박스는 턴이 끝나기 몇 초 전에 오는데, 턴 종료 때 완료 소리가 나므로
                        // 박스에도 알림음을 울리면 그런 턴마다 두 번 울렸다.
                        if old != requests, request.id != claudeInputRequest?.id, !request.isWrapUp {
                            let sessionId = claudeCodeManager.sessionStates.first { $0.value.pendingInputRequests.contains { $0.id == request.id } }?.key
                            NotchSounds.playAttention(for: sessionId)
                        }
                        triggerClaudeInputNotice(request)
                    } else if requests.isEmpty, claudeInputRequest != nil {
                        claudeInputRequest = nil
                        if let request = codexManager.pendingInputRequests.first {
                            triggerCodexInputNotice(request)
                        } else {
                            dismissQuestionNotice()
                        }
                    }
                }
                .onChange(of: codexManager.pendingInputRequests, initial: true) { old, requests in
                    if let request = requests.first, request != codexInputRequest {
                        if old != requests, request.id != codexInputRequest?.id {
                            let sessionId = codexManager.sessionStates.first { $0.value.pendingInputRequest?.id == request.id }?.key
                            NotchSounds.playAttention(for: sessionId)
                        }
                        triggerCodexInputNotice(request)
                    } else if requests.isEmpty, codexInputRequest != nil {
                        codexInputRequest = nil
                        if let request = claudeCodeManager.pendingInputRequests.first {
                            triggerClaudeInputNotice(request)
                        } else {
                            dismissQuestionNotice()
                        }
                    }
                }
                .onChange(of: notchVM.notchState) { _, newState in
                    if newState != .peeking { dismissTetherNotice() }
                }
                .onChange(of: tetherMonitor.alert) { _, alert in
                    if let alert { triggerTetherNotice(alert.placeName) }
                }
                .shadow(
                    color: isExpanded ? .black.opacity(0.6) : .clear,
                    radius: 8
                )
                .animation(sizeAnimation, value: notchVM.notchState)
                .animation(sizeAnimation, value: notchVM.notchSize)
        }
    }

    var body: some View {
        decoratedNotch
        .padding(.bottom, isExpanded ? 8 : closedNotchGlowPadding)
        .frame(maxWidth: windowSize.width, maxHeight: windowSize.height, alignment: .top)
        .compositingGroup()
        .environment(\.notchGlass, surfaceIsGlass)
        .environment(\.notchGlassMaterial, NotchGlassMaterial(rawValue: settings.notchGlassMaterial) ?? .frosted)
        .environment(\.colorScheme, notchScheme)
        .preferredColorScheme(notchScheme)
        // 노치 안 스크롤 뷰는 스크롤바를 그리지 않는다. 마우스가 연결되면 넓은 스크롤바가 내용을 가렸다.
        .scrollIndicators(.never)
        // ⌘1–⌘7은 n번째 보이는 탭을 고르지만 열려 있을 때만이다: 이를 공급하는 탭은
        // 열 때 만들어지고 닫을 때 해체되므로 그 외에는 아무것도 가로채지 않는다.
        .onChange(of: notchVM.notchState) { _, state in
            NotchTabShortcuts.shared.setActive(state == .open)
            AirPodsDropdown.shared.notchState = state
            AirPodsDropdown.media.notchState = state
            // 배경 따라: 마지막으로 본 뒤 바뀐 배경화면을 잡아낸다.
            if state != .closed { appearance.refreshWallpaper() }
        }
        .onChange(of: settings.notchAppearance) { appearance.refreshWallpaper() }
        // 조절창은 열린 노치를 덮지 않고 그 아래로 옮겨 간다.
        .onChange(of: notchVM.notchState == .open ? notchVM.notchSize.height : 0, initial: true) { _, depth in
            SystemControlOSD.shared.openNotchDepth = depth
        }
        // 에어팟 드롭다운은 그사이 내려오는 드롭다운 아래에 계속 떠 있다.
        .onChange(of: notchVM.notchState == .peeking ? notchVM.notchSize.height : 0, initial: true) { _, depth in
            AirPodsDropdown.shared.peekDepth = depth
            AirPodsDropdown.media.peekDepth = depth
        }
        .onChange(of: settings.notchWallpaperSource) { appearance.refreshWallpaper() }
        .onAppear { appearance.refreshWallpaper() }
        .onReceive(NotificationCenter.default.publisher(for: .notchOpenBattery)) { _ in
            guard visibleModes.contains(.battery) else { return }
            expandedMode = .battery
            openSelectedMode()
        }
        .onReceive(NotificationCenter.default.publisher(for: .notchSelectTab)) { note in
            guard notchVM.notchState == .open, let index = note.userInfo?["index"] as? Int,
                  visibleModes.indices.contains(index) else { return }
            withAnimation(modeSwitchAnimation) { expandedMode = visibleModes[index] }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jumpToWaitingSession)) { _ in
            jumpToWaitingSession()
        }
        // 무언가 계속 기다리는 동안 다시 재촉한다: N분마다, 음소거되지 않은 첫 대기 세션의
        // 주의 소리를 울린다. 다음 단계 박스는 오래 머물기 때문에 세지 않는다.
        .task(id: "\(waitingSessionIDs)-\(settings.attentionReminderMinutes)") {
            let minutes = settings.attentionReminderMinutes
            guard minutes > 0, !waitingSessionIDs.isEmpty else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled else { return }
                // 이미 열린 노치를 보고 있으므로 재촉할 필요가 없다.
                if notchVM.notchState != .open,
                   let id = waitingSessionIDs.first(where: { !NotchSounds.isMuted($0) }) {
                    NotchSounds.playAttention(for: id)
                }
            }
        }
        // 컨텍스트 메뉴(세션 줄 우클릭)는 노치 밖에 그려진다: 거기로 나가도
        // 메뉴 아래의 노치가 닫히면 안 된다. 메뉴가 사라지면 다시 확인한다.
        // 노치가 열려 있을 때만: 설정 창의 Picker가 이를 건드려서는 안 된다.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            guard notchVM.notchState == .open else { return }
            isMenuTracking = true
            hoverTask?.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            guard isMenuTracking else { return }
            isMenuTracking = false
            // 메뉴를 추적하는 동안 커서 모니터가 쉬고 있었다: 커서를 새로 읽는다.
            UICoordinator.shared.refreshClickThrough()
            if !UICoordinator.shared.cursorOverNotch { handleHover(false) }
        }
        .onAppear {
            triggerStartupGlow()
            if hasLiveAgentActivity {
                triggerClosedJellyReveal()
            }
            updateInteractiveRegion()
            // 활성화되어 있으면 Claude 사용량 쿼터 추적을 시작한다(웹뷰 세션을 데우고,
            // 아직 인증되지 않았으면 인라인 로그인을 띄운다).
            if settings.enableClaudeUsage {
                ClaudeUsageManager.shared.startRefreshing()
            }
            NowPlayingMonitor.shared.sync()
            // 카드를 기다리지 않고 T 월드 세션을 복원하고 그 keep-alive를 시작한다.
            Task { await TWorldSession.shared.prepare() }
            if settings.enableAudioMixer { audioMixer.start() }
            // 배터리 부족 알림은 탭을 열지 않아도 울려야 하므로 기동 시부터 감시한다.
            if settings.enableBattery { batteryManager.startMonitoring() }
            tetherMonitor.start()
        }
        .onDisappear {
            NotchTabShortcuts.shared.setActive(false)
            startupGlowTask?.cancel()
            tetherNoticeTask?.cancel()
            closedJellyTask?.cancel()
            closedJellyDismissTask?.cancel()
            closedLabelTransitionTask?.cancel()
            glowSettleTask?.cancel()
            doneFlashTask?.cancel()
            doneNoticeTask?.cancel()
        }
    }

    @ViewBuilder
    private var notchBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 헤더 - 항상 보인다
            notchHeader
                .frame(height: headerHeight)
                // 본문 위에: 닫기 알약이 헤더에서 본문 위로 매달린다(업스트림 1155f68).
                .zIndex(1)

            // 펼친 콘텐츠
            if notchVM.notchState == .open {
                expandedContent
                    .frame(height: max(0, notchVM.notchSize.height - headerHeight - 12))
                    .transition(reduceMotion ? .opacity : .blurFade(radius: 10))
            } else if notchVM.notchState == .peeking {
                peekContent
                    .frame(height: max(0, notchVM.notchSize.height - notchVM.closedNotchSize.height - 12))
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private var notchHeader: some View {
        if notchVM.notchState == .closed {
            closedHeader
        } else if notchVM.notchState == .peeking {
            peekHeader
        } else {
            openHeader
        }
    }

    /// 윙의 도구 이름과 상세가 가질 수 있는 최대 폭. 두 윙이 더 넓은 쪽의 폭을 쓰므로 긴 이름이
    /// 두 번 돌아온다: 124와 96은 긴 명령이 돌 때 메뉴 막대를 가로지르는 막대를 만들었다
    /// (사용자, 2026-11-12). 더 긴 텍스트는 "…"로 끝난다.
    private static let wingLabelCap: CGFloat = 96
    private static let wingDetailCap: CGFloat = 72

    /// 닫힌 날개 계산(`ClosedWingPlan`)이 쓰는 실제 글꼴 폭과 뷰 크기.
    private var closedWingMetrics: ClosedWingPlan.Metrics {
        ClosedWingPlan.Metrics(
            labelCap: Self.wingLabelCap, detailCap: Self.wingDetailCap, doneCheckmark: DoneCheckmarkView.size,
            iconStack: { ClosedAgentIconStack.width(for: $0) },
            mediaWing: MediaWaveform.Style.wing.width, mediaMini: MediaWaveform.Style.mini.width,
            batteryBadge: { ClosedLowBatteryBadge.width(showsIcon: $0) }, batteryWingIcon: ClosedLowBatteryBadge.wingIconWidth,
            tetheringLabel: L("테더링", "Tethering"),
            text: { text, size, weight in
                ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width)
            },
            // 시간은 위의 비례 글꼴보다 넓은 고정폭 디자인으로 그려진다: 더 좁은 글꼴에 맞춘 윙은
            // "1.1s"를 "1." 위에 "1s"로 줄바꿈했다.
            mono: { text, size in
                ceil((text as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular)]).width)
            })
    }

    /// 닫힌 윙의 Claude 아이콘들. 설정 › 실험 기능 › "Claude 아이콘에 모자 씌우기"가 켜져 있으면
    /// 각각 자기 세션의 모자를 쓴다(아이콘 모자).
    private func claudeWingIcons(count: Int, spreadsLeading: Bool, glowColor: Color) -> some View {
        ClosedAgentIconStack(agent: .claude, count: count, hats: claudeWingHats,
                             spreadsLeading: spreadsLeading, glowColor: glowColor)
            // 생각만 하는 턴은 몇 분 동안 아무것도 쓰지 않으므로 안전모에 이르러도 윙을 다시 그리게 할
            // 것이 없다: 그때까지 한 번 잠든다.
            .task(id: claudeHardhatDue) {
                guard let due = claudeHardhatDue else { return }
                try? await Task.sleep(for: .seconds(due.timeIntervalSinceNow + 0.2))
                if !Task.isCancelled { hatClock &+= 1 }
            }
    }

    /// 작업 중인 모든 Claude 세션의 모자로, 윙이 아이콘을 그리는 순서다. 맨 앞 아이콘은 작업하는
    /// 동안 선택된 세션이고(윙이 그 도구를 먼저 이름 붙인다), 나머지는 턴 시작 순으로 자리를 지켜서
    /// 세션이 보고해 와도 모자가 아이콘 사이를 뛰어다니지 않는다.
    private var claudeWingHats: [ClaudeIconHat?] {
        guard settings.experimentalClaudeIconHats else { return [] }
        _ = hatClock
        let now = Date()
        let selected = claudeCodeManager.selectedSession?.id
        let working = claudeCodeManager.availableSessions
            .filter { !claudeCodeManager.isHidden($0.id) }
            .compactMap { session in claudeCodeManager.sessionStates[session.id].map { (id: session.id, state: $0) } }
            .filter { $0.state.isActive }
        let sessions: [ClaudeIconHat?] = working
            .sorted { a, b in
                if (a.id == selected) != (b.id == selected) { return a.id == selected }
                let (x, y) = (a.state.turnStartTime ?? .distantPast, b.state.turnStartTime ?? .distantPast)
                return x != y ? x < y : a.id < b.id
            }
            .map { ClaudeIconHat.wearing($0.state, now: now) }
        // 서브에이전트 복사본은 세션 아이콘 뒤에 오고 프로펠러 모자를 쓴다(업스트림 d72352e).
        let subagents = working.reduce(0) { $0 + $1.state.subagents.count }
        return Array((sessions + Array(repeating: .propeller, count: subagents)).prefix(ClosedAgentIconStack.maxIcons))
    }

    private var claudeHardhatDue: Date? {
        guard settings.experimentalClaudeIconHats else { return nil }
        let now = Date()
        return claudeCodeManager.sessionStates.values
            .filter(\.isActive)
            .compactMap { ClaudeIconHat.hardhatDue($0, now: now) }
            .min()
    }

    @ViewBuilder
    private var closedHeader: some View {
        // Claude Code의 활성 도구(JSONL 파싱에서) - 모든 세션을 확인한다.
        let claudeActiveTool = claudeCodeManager.state.activeTools.first
            ?? visibleClaudeStates.compactMap { $0.activeTools.first }.first
            // 서브에이전트만 기다리는 세션은 그중 하나가 실행하는 것을 보여 준다.
            ?? visibleClaudeStates.compactMap { $0.subagents.compactMap(\.tool).first }.first
            // 끝난 턴이 백그라운드 셸만 기다리는 세션은 "Shell"/"Monitor"와 그 셸이 돈 시간.
            ?? (settings.showClaudeBackgroundShells
                ? visibleClaudeStates.first { $0.shellWaitSince != nil && $0.turnStartTime == nil }?.backgroundShells.first?.asTool
                : nil)
        // 최근 완료된 Claude 도구(지난 5초 이내).
        // 세션이 아직 활성일 때만 — 활동이 끝나면 notchActive가 false(투명 배경)가 되므로
        // 여기서 윙을 그리면 바탕화면 위에 잔상이 남는다.
        let recentClaudeTool: ClaudeToolExecution? = {
            // 다시 생각으로 돌아감: 모델 줄이 끝난 도구의 시간보다 우선한다.
            guard claudeCodeManager.hasAnySessionActivity,
                  !claudeCodeManager.state.isThinking,
                  let recent = claudeCodeManager.state.recentTools.first,
                  let endTime = recent.endTime,
                  Date().timeIntervalSince(endTime) < 5.0 else { return nil }
            return recent
        }()
        // Codex의 활성 도구(JSONL 파싱에서)
        let codexActiveTool: CodexToolExecution? = settings.showSourceCodex
            ? (codexManager.state.activeTools.first
                ?? codexManager.sessionStates.values.compactMap { $0.activeTools.first }.first)
            : nil
        // 최근 완료된 Codex 도구(지난 5초 이내) — 위와 같은 활동 게이트.
        let recentCodexTool: CodexToolExecution? = {
            guard settings.showSourceCodex,
                  codexManager.hasAnySessionActivity,
                  !codexManager.state.isThinking,
                  let recent = codexManager.state.recentTools.first,
                  let endTime = recent.endTime,
                  Date().timeIntervalSince(endTime) < 5.0 else { return nil }
            return recent
        }()
        // 어떤 도구를 보여 줄지 정한다(활성 Codex, 그다음 활성 Claude, 그다음 최근 것을 우선).
        let currentClaudeTool: ClaudeToolExecution? = claudeActiveTool ?? recentClaudeTool
        let currentCodexTool: CodexToolExecution? = codexActiveTool ?? recentCodexTool
        // 에이전트별 작업 중인 세션에서 다음 프롬프트까지 숨겨진 것을 뺀 수(요약 줄의
        // "작업 중 N"은 여전히 센다). 윙 아이콘은 세션이 하나 늘 때마다 뒤에 지그재그 복사본이 하나 붙는다.
        let claudeWorkingCount = claudeCodeManager.availableSessions
            .filter { claudeCodeManager.sessionStates[$0.id]?.isActive == true && !claudeCodeManager.isHidden($0.id) }.count
        // 작업 중인 서브에이전트도 세션처럼 Claude 아이콘 복사본을 하나씩 받는다: 모자(실험 기능)만 그것을 알렸다
        // (업스트림 d72352e).
        let claudeIconCount = claudeWorkingCount + claudeCodeManager.availableSessions
            .filter { !claudeCodeManager.isHidden($0.id) }
            .reduce(0) { $0 + (claudeCodeManager.sessionStates[$1.id].map { $0.isActive ? $0.subagents.count : 0 } ?? 0) }
        let codexWorkingCount = codexManager.availableSessions
            .filter { codexManager.sessionStates[$0.id]?.isActive == true }.count
        let thinkingModelName: String? = {
            if settings.showSourceCodex && codexManager.hasAnySessionActivity {
                return extractCodexModelName(codexManager.state.model)
            }
            return extractModelName(claudeCodeManager.state.model)
        }()
        let lowBattery = batteryManager.closedNotchLowBattery
        // 무엇을 어느 날개에 얼마나 넓게 보여 줄지는 `ClosedWingPlan`이 정한다. 여기서는 그 결과를 그린다.
        let plan = ClosedWingPlan(ClosedWingPlan.Input(
            claudeActive: claudeCodeManager.hasAnySessionActivity,
            codexActive: settings.showSourceCodex && codexManager.hasAnySessionActivity,
            claudeRealActivity: claudeHasRealActivity,
            codexRealActivity: codexHasRealActivity,
            claudeQuestionWait: settings.showSourceClaudeCode && (!claudeCodeManager.pendingInputRequests.isEmpty || claudeHasChatQuestion),
            codexQuestionWait: settings.showSourceCodex && (!codexManager.pendingInputRequests.isEmpty || codexHasChatQuestion),
            permissionNeeded: settings.showPermissionIndicator
                && (!claudeCodeManager.sessionsNeedingPermission.isEmpty || !codexManager.pendingInputRequests.isEmpty),
            // 시스템 전체의 키보드 차단은 아무것도 열지 않고도 보여야 한다.
            keyboardLocked: keyboardLockManager.isLocked,
            done: doneFlash != nil,
            claudeTool: currentClaudeTool.map {
                .init(name: $0.displayName, isRunning: $0.isRunning, detail: $0.description, duration: $0.formattedDuration)
            },
            codexTool: currentCodexTool.map {
                .init(name: $0.toolName, isRunning: $0.isRunning, detail: $0.argument, duration: $0.formattedDuration)
            },
            codexToolRunningNow: codexActiveTool != nil,
            thinkingModel: thinkingModelName,
            displayedLabel: closedDisplayedLabel,
            claudeWorking: claudeIconCount,
            codexWorking: codexWorkingCount,
            tetherPlace: tetherMonitor.activePlaceName,
            tetherConnected: tetherMonitor.connectedLabel,
            mediaShowing: nowPlayingMonitor.isShowing,
            mediaMiniWhileWorking: settings.nowPlayingMiniWhileWorking,
            lowBattery: lowBattery != nil,
            notchWidth: notchVM.closedNotchSize.width
        ), closedWingMetrics)

        if !plan.hasAnyContent {
            // 빈 상태 - 노치만 있고 윙은 없다
            Spacer()
                .frame(width: notchVM.closedNotchSize.width)
                // 표면은 안에 아무것도 없어도 그려진 채 있을 수 있으므로(테더링 글로우), 빈 넓은 막대로
                // 두지 말고 윙이 마지막으로 차지한 폭을 돌려준다.
                .onAppear {
                    notchVM.updateClosedPresentationWidth(notchVM.closedNotchSize.width)
                    // 마지막 도구 이름을 잊어서, 다음 진입은 옛 이름이 아니라 자기 레이블에 맞춰 크기가 정해지고
                    // 크기를 바꿨다가 다시 지우는 일이 없게 한다.
                    closedLabelTransitionTask?.cancel()
                    closedLabelTransitionTask = nil
                    pendingClosedLabel = nil
                    closedDisplayedLabel = ""
                }
        } else {
            HStack(spacing: 0) {
                // 왼쪽 윙
                if plan.hasLeftWing {
                    HStack(spacing: 6) {
                        if plan.showsMediaWings, let playing = nowPlayingMonitor.nowPlaying {
                            MediaArtwork(playing: playing, size: plan.mediaArtSize)
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        } else if plan.showsBatteryWings, let lowBattery {
                            Image(systemName: lowBattery.compactSymbol)
                                .font(.system(size: 15))
                                .foregroundColor(NotchPalette.ink.opacity(0.92))
                                .frame(width: ClosedLowBatteryBadge.wingIconWidth)
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        } else if plan.showsTetherWings {
                            Image(systemName: "personalhotspot")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 14)
                            Text(L("테더링", "Tethering"))
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize()
                        } else if plan.showsCodexQuestionOnLeft {
                            HStack(spacing: 4) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.system(size: 8))
                                Text("Answer")
                                    .font(.system(size: 9, weight: .medium))
                            }
                            .foregroundColor(.blue)
                        } else if plan.showsQuestionWaitOnLeft {
                            let waitColor = plan.isCodexQuestionWait ? codexIndicatorColor : claudeGlowColor
                            Group {
                                if plan.isCodexQuestionWait {
                                    Image("ChatGPTIcon")
                                        .resizable()
                                        .foregroundColor(NotchPalette.ink)
                                } else {
                                    Image("ClaudeIcon")
                                        .resizable()
                                }
                            }
                            .frame(width: 12, height: 12)
                            ClosedToolTransitionLabel(
                                label: plan.closedLabel,
                                foregroundOpacity: 0.7,
                                glowColor: waitColor,
                                isPaused: true
                            )
                        } else if plan.showsDone, let doneFlash {
                            if doneFlash.source == .claude {
                                Image("ClaudeIcon")
                                    .resizable()
                                    .frame(width: 12, height: 12)
                                    .overlay {
                                        if settings.experimentalClaudeIconHats { ClaudeIconHatView(hat: .crown, cutsOut: true) }
                                    }
                                    .compositingGroup()
                            } else {
                                Image("ChatGPTIcon")
                                    .resizable()
                                    .foregroundColor(NotchPalette.ink)
                                    .frame(width: 12, height: 12)
                            }
                            Text("Done")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(doneBlue)
                                .lineLimit(1)
                                .fixedSize()
                        } else if plan.hasCurrentTool || plan.isThinking {
                            // 소스별 표시 색
                            let indicatorColor = plan.isCodexActive ? codexIndicatorColor : claudeGlowColor
                            let isActive = plan.isCodexActive || plan.isClaudeActive
                            if plan.showsClaudeIcon {
                                claudeWingIcons(count: claudeIconCount, spreadsLeading: true, glowColor: indicatorColor)
                                    .matchedGeometryEffect(id: "claudeWingIcon", in: wingIconNamespace)
                            } else if plan.showsCodexIcon {
                                ClosedAgentIconStack(agent: .codex, count: codexWorkingCount,
                                                     spreadsLeading: true, glowColor: indicatorColor)
                                    // Codex가 Claude에게서 왼쪽 윙을 넘겨받으면 거기서 튀어나온다.
                                    .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
                            } else {
                                Circle()
                                    .fill(indicatorColor)
                                    .frame(width: 8, height: 8)
                                    .shadow(color: indicatorColor.opacity(isActive ? 0.6 : 0.3), radius: isActive ? 3 : 1)
                            }

                            if plan.hasCurrentTool || plan.isThinking {
                                // 단일 Text라서 내용이 바뀔 때 튀지 않고 크로스페이드된다.
                                ClosedToolTransitionLabel(
                                    label: plan.closedLabel,
                                    foregroundOpacity: plan.currentToolName != nil ? 0.85 : 0.7,
                                    glowColor: indicatorColor
                                )
                            }
                        }
                    }
                    // 활동 레이블은 윙의 바깥 왼쪽 가장자리에 붙고,
                    // 오른쪽의 통계만 물리적 노치에 붙는다.
                    .foregroundColor(plan.showsTetherWings ? errorBrightColor : nil)
                    .frame(width: plan.leftContentWidth, alignment: .leading)
                    .padding(.leading, 8)
                }

                // 쓰지 않는 폭은 바깥쪽 정렬 콘텐츠와 물리적 노치 사이에 있어야 하고,
                // 콘텐츠 앞에 있어서는 안 된다.
                if plan.leftSlot < plan.wingWidth {
                    Spacer().frame(width: plan.wingWidth - plan.leftSlot)
                }

                Spacer().frame(width: notchVM.closedNotchSize.width)

                if plan.rightSlot < plan.wingWidth {
                    Spacer().frame(width: plan.wingWidth - plan.rightSlot)
                }

                // 오른쪽 윙 - 도구 정보 또는 상태
                if plan.baseRightWingWidth > 0 {
                    Group {
                        if plan.isKeyboardLocked {
                            HStack(spacing: 4) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Locked")
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundColor(lockedTint)
                        } else if plan.showsDone, let doneFlash {
                            DoneCheckmarkView(color: doneBlue)
                                .id(doneFlash.id)
                        } else if plan.showsQuestionOnRight {
                            HStack(spacing: 4) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.system(size: 8))
                                Text("Answer")
                                    .font(.system(size: 9, weight: .medium))
                            }
                            .foregroundColor(plan.showsClaudeQuestionOnRight || !plan.isCodexQuestionWait ? .orange : .blue)
                        } else if plan.showsSimultaneousClaudeWing {
                            // 왼쪽 윙의 거울상: 레이블, 그다음 바깥 가장자리의 점.
                            HStack(spacing: 6) {
                                ClosedToolTransitionLabel(
                                    label: plan.simultaneousClaudeLabel,
                                    foregroundOpacity: currentClaudeTool != nil ? 0.85 : 0.7,
                                    glowColor: claudeGlowColor
                                )
                                claudeWingIcons(count: claudeIconCount, spreadsLeading: false, glowColor: claudeGlowColor)
                                    // 왼쪽 윙의 Claude 아이콘과 같은 id: Codex가 합류하면
                                    // Claude의 아이콘이 튀지 않고 노치를 가로질러 미끄러진다.
                                    .matchedGeometryEffect(id: "claudeWingIcon", in: wingIconNamespace)
                            }
                        } else if let codexTool = currentCodexTool, plan.isCodexActive || codexActiveTool != nil {
                            // Codex 도구 정보
                            HStack(spacing: 4) {
                                if codexTool.isRunning {
                                    ProgressView()
                                        .scaleEffect(0.3)
                                        .frame(width: 8, height: 8)
                                    if let arg = codexTool.argument {
                                        Text(arg.prefix(20))
                                            .font(.system(size: 9))
                                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                                            .lineLimit(1)
                                    }
                                } else {
                                    Text(codexTool.formattedDuration)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        } else if let claudeTool = currentClaudeTool, !plan.hasPermissionNeeded {
                            // Claude Code 도구 정보
                            HStack(spacing: 4) {
                                if claudeTool.isRunning {
                                    ProgressView()
                                        .scaleEffect(0.3)
                                        .frame(width: 8, height: 8)
                                    if let desc = claudeTool.description {
                                        Text(desc.prefix(20))
                                            .font(.system(size: 9))
                                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                                            .lineLimit(1)
                                    }
                                } else {
                                    Text(claudeTool.formattedDuration)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        } else if plan.isThinking {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .scaleEffect(0.3)
                                    .frame(width: 8, height: 8)
                                if let modelName = thinkingModelName {
                                    Text(modelName)
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                                }
                            }
                        } else if plan.hasPermissionNeeded {
                            HStack(spacing: 4) {
                                NeedsOKDot()
                                Text("Needs OK")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundColor(.orange)
                            }
                        } else if plan.showsTetherWings {
                            Text(plan.tetherRightLabel)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(NotchPalette.ink.opacity(0.75))
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    .frame(width: plan.baseRightWingWidth, alignment: .trailing)
                    .padding(.trailing, lowBattery == nil && !plan.showsTetherIcon && !plan.showsMediaMini ? 8 : 6)
                }
                if plan.showsMediaWings {
                    MediaWaveform(style: .wing, playing: nowPlayingMonitor.nowPlaying?.isPlaying ?? false,
                                  color: nowPlayingMonitor.nowPlaying?.accent)
                        .frame(width: plan.mediaWingWidth, height: MediaWaveform.Style.wing.height)
                        .opacity(rightWingLayerOpacity)
                        .animation(WingFade.animation, value: rightWingLayerOpacity)
                        .padding(.trailing, lowBattery == nil ? 8 : 6)
                        .transition(.opacity)
                }
                if plan.showsTetherIcon {
                    Image(systemName: "personalhotspot")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(errorBrightColor)
                        .frame(width: 14)
                        .padding(.trailing, lowBattery == nil && !plan.showsMediaMini ? 8 : 6)
                }
                if plan.showsMediaMini {
                    MediaWaveform(style: .mini, playing: nowPlayingMonitor.nowPlaying?.isPlaying ?? false,
                                  color: nowPlayingMonitor.nowPlaying?.accent)
                        .frame(width: MediaWaveform.Style.mini.width, height: MediaWaveform.Style.mini.height)
                        .opacity(rightWingLayerOpacity)
                        .animation(WingFade.animation, value: rightWingLayerOpacity)
                        .padding(.trailing, lowBattery == nil ? 8 : 6)
                        .transition(.opacity.combined(with: .scale(scale: 0.5, anchor: .trailing)))
                }
                if let lowBattery {
                    ClosedLowBatteryBadge(device: lowBattery, showsIcon: !plan.showsBatteryWings)
                        .frame(width: ClosedLowBatteryBadge.width(showsIcon: !plan.showsBatteryWings), alignment: .trailing)
                        .padding(.trailing, 8)
                }
            }
            .frame(width: plan.totalWidth)
            .onChange(of: plan.totalWidth, initial: true) { _, width in
                notchVM.updateClosedPresentationWidth(
                    width + cornerRadiusInsets.closed.bottom * 2
                )
            }
            .onAppear {
                if closedDisplayedLabel.isEmpty {
                    closedDisplayedLabel = plan.sourceLabel
                } else if closedDisplayedLabel != plan.sourceLabel {
                    scheduleClosedLabelTransition(to: plan.sourceLabel)
                }
            }
            .onChange(of: plan.sourceLabel) { _, label in
                scheduleClosedLabelTransition(to: label)
            }
            .opacity(closedJellyContentOpacity)
            .animation(.easeInOut(duration: 0.18), value: closedDisplayedLabel)
            // 표면과 같은 곡선이라 콘텐츠가 검은 가장자리와 함께 움직인다.
            .animation(closedWingResizeAnimation, value: plan.totalWidth)
            // Codex가 합류하거나 떠나면 Claude가 윙 사이를 옮겨 간다: 윙의 폭이
            // 그대로여도 애니메이션한다.
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.72),
                       value: plan.isSimultaneousClaudeCodex)
            // 막대가 오고 가도 폭은 그대로인 경우가 많은데(윙은 더 넓은 쪽, 에이전트가 작업하는 동안은
            // 도구 이름에 맞춘다) 폭이 바뀔 때만 애니메이션했다: 음악이 멈추면
            // 막대가 한 프레임에 떨어졌다(사용자, 2026-11-13).
            .animation(.easeOut(duration: 0.28), value: plan.showsMediaMini)
            .animation(.easeOut(duration: 0.28), value: plan.showsMediaWings)
            .animation(.easeOut(duration: 0.28), value: plan.showsBatteryWings)
        }
    }

    /// 각 와이프가 끝나게 둔다. 그동안 도착한 이벤트는 최신 레이블로 합쳐서
    /// 도구가 연달아 나와도 효과가 보이지 않게 되지 않으면서 최신 상태를 유지한다.
    private func scheduleClosedLabelTransition(to label: String) {
        if closedLabelTransitionTask != nil {
            pendingClosedLabel = label
            return
        }

        guard label != closedDisplayedLabel else { return }

        closedLabelTransitionTask = Task { @MainActor in
            var nextLabel = label

            while !Task.isCancelled {
                closedDisplayedLabel = nextLabel
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }

                guard let pending = pendingClosedLabel,
                      pending != closedDisplayedLabel else {
                    pendingClosedLabel = nil
                    break
                }

                pendingClosedLabel = nil
                nextLabel = pending
            }

            closedLabelTransitionTask = nil
        }
    }

    /// 전체 모델 ID에서 모델 이름을 뽑는다(예: "claude-opus-4-5-20251101"에서 "opus")
    private func extractModelName(_ modelId: String) -> String? {
        let parts = modelId.lowercased().split(separator: "-")
        // 알려진 모델 이름을 찾는다
        if parts.contains("opus") { return "Opus" }
        if parts.contains("sonnet") { return "Sonnet" }
        if parts.contains("haiku") { return "Haiku" }
        // 폴백: 가능하면 둘째 부분을 반환한다(보통 모델 이름)
        if parts.count > 1 {
            return String(parts[1]).capitalized
        }
        return nil
    }

    /// Codex 모델 ID에서 모델 이름을 뽑는다(예: "gpt-6.1-sol"에서 "Sol")
    private func extractCodexModelName(_ modelId: String) -> String? {
        let parts = modelId.lowercased().split(separator: "-")
        // 계열 이름은 마지막 글자만 있는 부분이고 버전 번호는 버린다.
        if let name = parts.last(where: { $0 != "gpt" && $0.allSatisfy(\.isLetter) }) {
            return name.capitalized
        }
        // 폴백: 첫째 부분
        if let first = parts.first {
            return String(first).uppercased()
        }
        return nil
    }

    private var openHeader: some View {
        VStack(spacing: 0) {
            // 모든 컨트롤을 물리적 카메라 하우징 아래에 둔다. 그 옆에는 노치 띠가
            // 재생 중인 것을 보여 준다.
            ZStack {
                Color.clear
                if settings.enableNowPlaying {
                    NotchBandNowPlaying(housingWidth: notchVM.closedNotchSize.width) { playing in
                        notchVM.close()
                        Task { @MainActor in
                            // 노치가 제자리로 돌아온 뒤에, 카드가 그 사이로 떨어지지 않게.
                            try? await Task.sleep(for: .seconds(notchCloseDuration))
                            AirPodsDropdown.media.showMedia(nowPlayingMonitor.nowPlaying ?? playing)
                        }
                    }
                    // 하우징의 가운데보다 조금 낮게, 그 아래 헤더에 가깝게
                    // (사용자, 2026-11-12: 설정 버튼보다 너무 위에 떠 있었다).
                    .offset(y: 5)
                }
            }
            .frame(height: notchVM.closedNotchSize.height)
            HStack(spacing: 10) {
                agentOverview
                // 요약 줄과 버튼 사이에 남은 폭을 차지하고 거기에 맞게 줄어든다.
                HeaderStatusChips()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                // Apple 자체의 음소거 모양: 종, 소리가 꺼져 있으면 사선이 그어진다.
                NotchControlButton(systemName: settings.notchSoundsEnabled ? "bell" : "bell.slash",
                                   tint: settings.notchSoundsEnabled ? nil : NotchPalette.ink.opacity(0.45)) {
                    settings.notchSoundsEnabled.toggle()
                }
                .help(settings.notchSoundsEnabled ? L("효과음 끄기", "Mute sounds") : L("효과음 켜기", "Turn sounds on"))
                NotchControlButton(systemName: "gearshape") { openSettings() }
                    .help(L("설정", "Settings"))
                NotchControlButton(systemName: "power", tint: NotchPalette.ink.opacity(0.5)) { confirmQuit() }
                    .help(L("ClangNotch 종료", "Quit ClangNotch"))
            }
            .frame(height: openHeaderHeight)
        }
    }

    private var expandedContent: some View {
        // 탭 독은 노치 아래에 매달리므로(`dockDetached`) 노치 안은 탭 내용만 차지한다.
        selectedModeContent
            .id(activeMode)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .transition(modeContentTransition)
            .padding(.top, 8)
    }

    @ViewBuilder
    private var selectedModeContent: some View {
        if activeMode == .volume, hasVolume {
            AudioMixerView(manager: audioMixer)
        } else if activeMode == .keyboardLock, hasKeyboardLock {
            ScrollView(.vertical) { KeyboardLockView(manager: keyboardLockManager) }
        } else if activeMode == .battery, hasBattery {
            BatteryView(manager: batteryManager)
        } else if activeMode == .shelf {
            ShelfView(store: shelfStore)
        } else if let sessionDetail {
            SessionDetailView(
                target: sessionDetail, manager: claudeCodeManager, codexManager: codexManager,
                onBack: { showSessionDetail(nil) },
                openTitle: openTitle(sessionDetail.agent == .codex ? .codex : .claude, sessionDetail.sessionId),
                onOpenTerminal: { openSession(sessionDetail) }
            )
            .transition(modeContentTransition)
        } else {
            aiExpandedContent
        }
    }

    /// 노치 아래 매달린 탭 독: 캡슐 하나에 탭이 아이콘·이름으로 늘어서고, 고른 탭은 잉크 캡슐(업스트림 ab31232).
    private var modeSwitcher: some View {
        modeChips(matchID: "selectedChip-dock")
            .padding(4)
            .notchPiece(Capsule(), fill: NotchPalette.ink.opacity(0.1))
            .background {
                if !surfaceIsGlass {
                    Capsule().fill(theme.surface ?? .black)
                } else {
                    // 노치 밖에는 뒤에 깔린 유리가 없으므로 노치의 유리를 따로 입는다.
                    NotchGlassSurface(color: theme.surface ?? .black, shape: Capsule(),
                                      clarity: settings.notchGlassClarity, topBand: false)
                }
            }
            .overlay(Capsule().strokeBorder(NotchPalette.ink.opacity(0.1), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
            .fixedSize()
    }

    /// 탭 독이 열린 노치 아래로 떨어진 거리.
    static let detachedDockGap: CGFloat = 8
    /// 노치가 다 열린 뒤에만: 일찍 넣으면 자라는 가장자리보다 먼저 제자리에 서 있었다.
    private var dockDetached: Bool { notchVM.notchState == .open && notchVM.isOpenSettled && visibleModes.count > 1 }

    @Namespace private var chipNamespace
    /// 왼쪽과 오른쪽 윙의 Claude 아이콘을 묶어서 둘 사이를 옮겨 다니게 한다.
    @Namespace private var wingIconNamespace

    private func modeChips(matchID: String) -> some View {
        HStack(spacing: 2) {
            ForEach(visibleModes) { mode in
                NotchNavigationButton(mode: mode, selected: activeMode == mode,
                                      needsAttention: mode == .ai && attentionCount > 0,
                                      namespace: chipNamespace, matchID: matchID) {
                    withAnimation(modeSwitchAnimation) {
                        expandedMode = mode
                    }
                }
                .id(mode)
            }
        }
    }

    private var attentionCount: Int {
        (settings.showSourceClaudeCode ? claudeCodeManager.sessionsNeedingPermission.count : 0)
            + (settings.showSourceClaudeCode ? claudeCodeManager.sessionsAwaitingInput.count : 0)
            + (settings.showSourceCodex ? codexManager.pendingInputRequests.count : 0)
            + chatQuestions.count
    }

    /// 보이는 에이전트의, 채팅으로 물은 질문들(최신이 먼저).
    private var chatQuestions: [ChatQuestionCenter.Item] {
        guard settings.detectChatQuestions else { return [] }
        return chatQuestionCenter.items.filter { $0.agent == .codex ? settings.showSourceCodex : settings.showSourceClaudeCode }
    }

    private var hasChatQuestions: Bool { !chatQuestions.isEmpty }
    private var claudeHasChatQuestion: Bool { chatQuestions.contains { $0.agent == .claude } }
    private var codexHasChatQuestion: Bool { chatQuestions.contains { $0.agent == .codex } }

    private func chatAccent(_ agent: PermissionRequestItem.Agent) -> Color {
        agent == .codex ? codexGlowColor : claudeGlowColor
    }

    private func chatSource(_ item: ChatQuestionCenter.Item) -> DoneFlash.Source {
        item.agent == .codex ? .codex : .claude
    }

    /// `ChatQuestionCenter.sync` 의 입력: 바뀔 때만 센터를 맞춘다.
    private struct ChatQuestionSyncKey: Equatable {
        let claudeActive: Set<String>, claudeListed: Set<String>, claudeHookSessions: Set<String>
        let codexActive: Set<String>, codexListed: Set<String>, codexHookSessions: Set<String>
    }

    private var chatQuestionSyncKey: ChatQuestionSyncKey {
        let claude = claudeCodeManager.sessionStates, codex = codexManager.sessionStates
        return ChatQuestionSyncKey(
            claudeActive: Set(claude.filter { $0.value.isActive }.map(\.key)),
            claudeListed: Set(claudeCodeManager.availableSessions.map(\.id)),
            claudeHookSessions: Set(claude.filter { !$0.value.pendingInputRequests.isEmpty || $0.value.stagedWrapUp != nil }.map(\.key)),
            codexActive: Set(codex.filter { $0.value.isActive }.map(\.key)),
            codexListed: Set(codexManager.availableSessions.map(\.id)),
            codexHookSessions: Set(codex.filter { $0.value.pendingInputRequest != nil }.map(\.key)))
    }

    /// 채팅 질문의 세션으로 간다. 질문은 그 세션이 다시 일하기 시작하면(답을 받으면) 사라진다.
    private func goToChatQuestionSession(_ item: ChatQuestionCenter.Item) {
        let src = chatSource(item)
        if acknowledgesOnly(src, item.sessionId) {
            chatQuestionCenter.dismiss(id: item.id)
        } else {
            focusSession(src, item.sessionId)
        }
    }

    /// ⌃⌥⌘J의 정지 지점(`WaitingSessionHotKey.stops`). 질문은 다음 단계 박스가 아닌 진짜 질문이다.
    /// 권한 대기는 권한 대기 표시가 꺼져 있어도 센다: 그 설정은 윙에 관한 것이다.
    private var jumpStops: [String] {
        let claude = settings.showSourceClaudeCode, codex = settings.showSourceCodex
        return WaitingSessionHotKey.stops(
            queued: permissionCenter.queue.compactMap { item in item.sessionId.map { (item.agent == .codex, $0) } },
            claudePermissions: claude ? claudeCodeManager.sessionsNeedingPermission.map(\.id) : [],
            claudeQuestions: claude ? claudeCodeManager.availableSessions
                .filter { claudeCodeManager.sessionStates[$0.id]?.pendingInputRequests.contains { !$0.isWrapUp } == true }
                .map(\.id) : [],
            codexQuestions: codex ? codexManager.sessionStates.filter { $0.value.pendingInputRequest != nil }.map(\.key).sorted() : []
        )
    }

    /// ⌃⌥⌘J가 마지막으로 간 지점으로, 다음에 누르면 그다음으로 넘어간다.
    @State private var lastJumpStop: String?

    private func jumpToWaitingSession() {
        guard let stop = WaitingSessionHotKey.next(after: lastJumpStop, in: jumpStops) else { return }
        lastJumpStop = stop
        let session = WaitingSessionHotKey.session(of: stop)
        focusSession(session.isCodex ? .codex : .claude, session.id)
    }

    /// 권한이나 진짜 질문(다음 단계 박스가 아님)을 기다리는 세션들.
    private var waitingSessionIDs: [String] {
        var ids: [String] = []
        if settings.showSourceClaudeCode {
            if settings.showPermissionIndicator {
                ids += claudeCodeManager.sessionsNeedingPermission.map(\.id)
            }
            ids += claudeCodeManager.availableSessions
                .filter { claudeCodeManager.sessionStates[$0.id]?.pendingInputRequests.contains { !$0.isWrapUp } == true }
                .map(\.id)
        }
        if settings.showSourceCodex {
            ids += codexManager.sessionStates.filter { $0.value.pendingInputRequest != nil }.map(\.key).sorted()
        }
        return ids
    }

    private var overviewHasActivity: Bool {
        (settings.showSourceClaudeCode && claudeHasRealActivity)
            || codexHasRealActivity
    }

    /// 요약 줄: 열린 노치의 맨 위에 있어서 모든 탭에서 보인다.
    private var agentOverview: some View {
        HStack(spacing: 12) {
            // 지금 작업 중인 세션 수.
            let working = (settings.showSourceClaudeCode
                           ? claudeCodeManager.availableSessions.filter { claudeCodeManager.sessionStates[$0.id]?.isActive == true }.count : 0)
                + (settings.showSourceCodex
                   ? codexManager.availableSessions.filter { codexManager.sessionStates[$0.id]?.isActive == true }.count : 0)
            let glow = overviewGlow
            HStack(spacing: 6) {
                StatusDot(active: overviewHasActivity, color: glow.color, secondary: glow.secondary)
                // 작업 중에는 글로우가 글자를 밝히고, 회색은 유휴일 때만 글자에 닿는다.
                SweptText(text: !overviewHasActivity ? L("대기 중", "Quiet")
                          : working > 0 ? L("작업 중 \(working)", "Working \(working)") : L("작업 중", "Working"),
                          glow: glow)
                    .foregroundStyle(NotchPalette.ink.opacity(0.55))
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(NotchPalette.ink.opacity(0.08)))
            // 로고별 에이전트당 세션 수. 세션이 없는 에이전트는 뺀다.
            let claudeCount = settings.showSourceClaudeCode ? claudeCodeManager.availableSessions.count : 0
            if claudeCount > 0 {
                let count = claudeCount
                overviewAgentCount(Image("ClaudeIcon").resizable(), count)
                    .help(L("Claude 세션 \(count)", "Claude sessions: \(count)"))
            }
            let codexCount = settings.showSourceCodex ? codexManager.availableSessions.count : 0
            if codexCount > 0 {
                let count = codexCount
                overviewAgentCount(Image("ChatGPTIcon").resizable().foregroundColor(NotchPalette.ink), count)
                    .help(L("Codex 세션 \(count)", "Codex sessions: \(count)"))
            }
            if attentionCount > 0 {
                Label("\(attentionCount)", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                    .foregroundStyle(.red)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Capsule().fill(Color.red.opacity(0.18)))
                    .modifier(Breathing(active: true))
                    .help(L("답변·승인 대기", "Waiting for your response"))
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func overviewAgentCount(_ logo: some View, _ count: Int) -> some View {
        HStack(spacing: 4) {
            logo.frame(width: 12, height: 12)
            Text("\(count)")
        }
    }

    /// 작업 중인 에이전트의 색으로 글로우처럼 켜지는 "작업 중": 둘 다 작업하면 번갈아 바뀐다.
    private var overviewGlow: GlowSweepText {
        let claude = settings.showSourceClaudeCode && claudeHasRealActivity
        let codex = codexHasRealActivity
        if claude && codex {
            return GlowSweepText(active: true, color: codexGlowColor, bright: codexBrightColor,
                                 secondary: claudeGlowColor, secondaryBright: claudeBrightColor)
        }
        let useCodex = codex && !claude
        return GlowSweepText(active: overviewHasActivity,
                             color: useCodex ? codexGlowColor : claudeGlowColor,
                             bright: useCodex ? codexBrightColor : claudeBrightColor)
    }

    private var usageOverview: some View {
        VStack(spacing: 12) {
            // 데모의 Codex 전용 장면에는 Claude 카드가 전혀 없다.
            if settings.showSourceClaudeCode && !(DemoMode.isActive && DemoMode.scene == .codex) {
                NotchSection {
                    if settings.enableClaudeUsage {
                        ClaudeUsageNotchSection()
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L("Claude 사용량", "Claude usage"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(NotchPalette.ink.opacity(0.55))
                            Text(L("사용량 조회가 꺼져 있습니다. 설정에서 켜면 5시간·7일 사용량을 확인할 수 있습니다.", "Usage tracking is off. Turn it on in Settings to see 5-hour and 7-day usage."))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button(L("사용량 설정 열기", "Open usage settings")) { openSettings() }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(chipAccent)
                        }
                    }
                }
            }
            // 데모의 Claude 전용 장면에는 Codex 카드가 전혀 없다("사용 데이터 아직 없음"으로 읽혔다).
            if settings.showSourceCodex && settings.showCodexUsage,
               !(DemoMode.isActive && (DemoMode.scene == .claude || DemoMode.scene == .ssh)) {
                NotchSection {
                    if codexManager.rateLimits.hasData {
                        CodexUsageNotchSection(rateLimits: codexManager.rateLimits)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L("Codex 사용량", "Codex usage"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(NotchPalette.ink.opacity(0.55))
                            Text(L("아직 사용량 데이터가 없습니다. Codex 세션에서 한도 정보가 수신되면 표시됩니다.", "No usage data yet. It appears once a Codex session reports its limits."))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var aiExpandedContent: some View {
        ScrollView(.vertical) {
            VStack(spacing: 12) {
                if settings.showSourceCodex, let request = codexManager.pendingInputRequests.first {
                    let sessionId = codexManager.sessionStates.first { $0.value.pendingInputRequest?.id == request.id }?.key
                    NotchSection(title: "NEEDS YOU · Codex", rail: codexGlowColor, onDismiss: { codexManager.dismissInputRequest(id: request.id) }) {
                        QuestionOptionsView(questions: request.questions, sourceName: "Codex", accentColor: .blue,
                                            onSubmit: codexQuestionAnswer(for: request),
                                            openTitle: sessionId.map { openTitle(.codex, $0) },
                                            onOpen: sessionId.map { id in {
                                                if acknowledgesOnly(.codex, id) {
                                                    codexManager.dismissInputRequest(id: request.id)
                                                } else {
                                                    focusSession(.codex, id)
                                                    notchVM.close()
                                                }
                                            } })
                    }
                }
                if settings.showSourceClaudeCode && settings.showPermissionIndicator && !claudeCodeManager.sessionsNeedingPermission.isEmpty {
                    NotchSection(title: "NEEDS YOU · Claude", rail: claudeGlowColor, onDismiss: {
                        if let session = claudeCodeManager.sessionsNeedingPermission.first {
                            claudeCodeManager.dismissPermission(sessionId: session.id)
                        }
                    }) {
                        let permissionSession = claudeCodeManager.sessionsNeedingPermission.first
                        Button {
                            if let permissionSession {
                                if acknowledgesOnly(.claude, permissionSession.id) {
                                    claudeCodeManager.dismissPermission(sessionId: permissionSession.id)
                                } else {
                                    focusSession(.claude, permissionSession.id)
                                    notchVM.close()
                                }
                            }
                        } label: {
                            Label(permissionSession.map { openTitle(.claude, $0.id) } ?? L("에디터에서 권한 확인", "Review permission in your editor"),
                                  systemImage: permissionSession.map { acknowledgesOnly(.claude, $0.id) } == true ? "checkmark" : "arrow.up.forward.app")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(NotchHoverButtonStyle())
                    }
                }
                if settings.showSourceClaudeCode, let request = claudeCodeManager.pendingInputRequests.first {
                    let sessionId = claudeCodeManager.sessionStates.first { $0.value.pendingInputRequests.contains { $0.id == request.id } }?.key
                    NotchSection(title: "NEEDS YOU · Claude", rail: claudeGlowColor, onDismiss: { claudeCodeManager.dismissInputRequest(id: request.id) }) {
                        QuestionOptionsView(questions: request.questions, sourceName: "Claude", accentColor: .orange,
                                            // 노치가 답할 수 있는 질문이나 다음 단계 박스: 드롭다운에서처럼 그 선택지가
                                            // 여기서도 버튼이다.
                                            onSubmit: request.isWrapUp ? nextStepSubmit(for: request, sessionId: sessionId)
                                                : claudeQuestionAnswer(for: request),
                                            openTitle: sessionId.map { openTitle(.claude, $0) },
                                            onOpen: sessionId.map { id in {
                                                if acknowledgesOnly(.claude, id) {
                                                    acknowledgeClaude(request.id, sessionId: id)
                                                } else {
                                                    focusSession(.claude, id)
                                                    notchVM.close()
                                                }
                                            } })
                            .id(request.id)
                    }
                }
                if let item = chatQuestions.first {
                    NotchSection(title: item.agent == .codex ? "NEEDS YOU · Codex" : "NEEDS YOU · Claude",
                                 rail: chatAccent(item.agent), onDismiss: { chatQuestionCenter.dismiss(id: item.id) }) {
                        ChatQuestionCardView(item: item, projectName: sessionLabel(chatSource(item), item.sessionId),
                                             accent: chatAccent(item.agent),
                                             openTitle: openTitle(chatSource(item), item.sessionId),
                                             openIcon: openIcon(chatSource(item), item.sessionId),
                                             onOpen: {
                                                 goToChatQuestionSession(item)
                                                 notchVM.close()
                                             })
                            .id(item.id)
                    }
                }


                // 바깥쪽 AI 스크롤 뷰가 스크롤을 맡으므로 세션 목록은 모든 행을 그린다.
                NotchSection(title: "Sessions") {
                    ClaudeSessionListView(
                        manager: claudeCodeManager,
                        codexManager: codexManager,
                        onOpen: { openSession($0) },
                        onSelect: { showSessionDetail($0) },
                        onTerminate: { confirmTerminate($0) }
                    )
                }

                // 켜져 있고 항목이 있으면 할 일 목록을 보여 준다
                if settings.showSourceClaudeCode && settings.showTodoList && !claudeCodeManager.state.todos.isEmpty {
                    NotchSection(title: claudeCodeManager.selectedSession.map { "Current Tasks · \($0.displayName)" } ?? "Current Tasks") {
                        TodoListView(todos: claudeCodeManager.state.todos, maxItems: 4)
                    }
                }

                usageOverview

            }
            .padding(.horizontal, 1)
            .padding(.top, 1)
            .padding(.bottom, 8)
        }
    }

    /// 드롭다운 첫 줄에서 하드웨어 노치 한쪽 옆의 폭(카메라 옆, 날개 헤더가 쓰는 자리).
    private var wingSide: CGFloat {
        (notchVM.notchSize.width - 2 * expandedNotchInset - notchVM.closedNotchSize.width) / 2 - 8
    }

    /// 드롭다운의 첫 줄, 카메라 양옆(업스트림 1855f27): 무엇인지는 왼쪽에, 닫기는 오른쪽에.
    @ViewBuilder
    private var peekHeader: some View {
        Group {
            if showPermissionNotice, let item = permissionCenter.queue.first ?? shownPermission {
                // X 는 노치에서 닫기만 한다: 하단의 "터미널에서" 와 달리 터미널을 앞으로 가져오지 않는다.
                PermissionPeekHeader(item: item, position: 1, total: permissionCenter.queue.count,
                                     accent: agentAccent(item.agent), side: wingSide) {
                    permissionCenter.decide(item.id, .terminal)
                }
            } else if showQuestionNotice {
                let wrapUp = claudeInputRequest?.isWrapUp == true
                let count = (codexInputRequest?.questions ?? claudeInputRequest?.questions ?? []).count
                AskPeekHeader(agent: codexInputRequest == nil ? .claude : .codex,
                              title: wrapUp ? L("다음 단계", "Next step")
                                  : count > 1 ? L("질문 \(min(questionStep, count - 1) + 1)/\(count)", "Question \(min(questionStep, count - 1) + 1)/\(count)")
                                  : L("질문", "Question"),
                              accent: questionNoticeColor, side: wingSide, dismissOpen: $questionDismissOpen,
                              scale: wrapUp ? 1 : questionScale,
                              onDismiss: { dismissQuestionNotice() }, onClear: { clearQuestionNotice() })
            } else if showPermissionNotice {
                Color.clear
            } else if let tetherPlaceName {
                TetherPeekHeader(placeName: tetherPlaceName)
            } else if let doneNotice, let item = doneNotice.question {
                AskPeekHeader(agent: item.agent, title: L("확인 필요", "Needs reply"),
                              accent: chatAccent(item.agent), side: wingSide, dismissOpen: $chatQuestionDismissOpen,
                              onDismiss: { dismissDoneNotice() },
                              // 센터에서 지우기만 한다: 드롭다운은 `onChange(of: chatQuestionCenter.items)` 가 한 번 접는다.
                              // 여기서도 접으면 그 onChange 가 접히는 중(닫힘)에 다시 불러 내용을 바로 비운다.
                              onClear: { chatQuestionCenter.dismiss(id: item.id) })
            } else if let doneNotice {
                DonePeekHeader(agent: doneNotice.source == .codex ? .codex : .claude,
                               elapsed: doneNotice.turn.elapsed, accent: doneBlue, side: wingSide) {
                    dismissDoneNotice()
                }
            } else {
                Color.clear
            }
        }
    }

    @ViewBuilder
    private var peekContent: some View {
        Group {
            if showPermissionNotice, let item = permissionCenter.queue.first ?? shownPermission {
                permissionDropdown(item)
            } else if showQuestionNotice {
                questionContent
            } else if let tetherPlaceName {
                TetherPeekContent(placeName: tetherPlaceName)
            } else if let doneNotice {
                doneDropdown(doneNotice)
            }
        }
    }

    /// 질문한 Claude 세션의 훅이 노치에서 기다리는 동안 설정되어, 선택지를 고르면
    /// 여기서 질문에 답한다.
    private var claudeQuestionAnswer: (([String: Any]) -> Void)? {
        claudeInputRequest.flatMap(claudeQuestionAnswer(for:))
    }

    /// 모든 Claude 질문에 같다: 질문 드롭다운의 것과 NEEDS YOU 카드의 것으로, 드롭다운 위로 노치가
    /// 열린 뒤에도 질문이 답을 받게 한다(사용자,
    /// 2026-11-12). 노치가 열려 있는 동안 훅은 계속 붙들려 있다.
    private func claudeQuestionAnswer(for request: ClaudeInputRequest) -> (([String: Any]) -> Void)? {
        // 다음 단계 박스의 버튼은 앱에 메시지를 보낸다: 노치는 그것을 누를 수 없다.
        guard !request.isWrapUp, let sessionId = claudeSessionId(asking: request),
              permissionCenter.answerableQuestionSessions.contains(sessionId) else { return nil }
        let center = permissionCenter
        return { answers in center.answerQuestion(sessionId: sessionId, answers: answers) }
    }

    /// 노치가 Codex 질문에 직접 답할 수 있을 때 설정된다(`canAnswerFromNotch`). 나머지는
    /// 질문받은 곳에서 답한다.
    private var codexQuestionAnswer: (([String: Any]) -> Void)? {
        codexInputRequest.flatMap(codexQuestionAnswer(for:))
    }

    private func codexQuestionAnswer(for request: CodexInputRequest) -> (([String: Any]) -> Void)? {
        // 실험 기능: Codex의 내부 소켓에 얹혀 있어서 업데이트로 바뀔 수 있다.
        // 데모는 저장된 설정을 건드리지 않고 켜진 모습을 보여 준다.
        guard settings.experimentalCodexAppAnswers || DemoMode.isActive,
              let sessionId = codexManager.sessionStates.first(where: {
                  $0.value.pendingInputRequest?.id == request.id
              })?.key,
              codexManager.canAnswerFromNotch(request, sessionId: sessionId) else { return nil }
        let manager = codexManager
        return { answers in manager.answerInputRequest(request, sessionId: sessionId, answers: answers) }
    }

    private var questionNoticeColor: Color {
        codexInputRequest == nil ? .orange : codexGlowColor
    }

    /// 질문 드롭다운의 글자 크기: 확대되면 커져서 늘어난 공간이 읽힌다.
    private var questionScale: CGFloat { questionExpanded ? 1.4 : 1 }

    /// 누가 어디서 물었는지: 물은 세션의 이름과 폴더(업스트림 0d3be00, 완료 드롭다운과 같다), 원격이면 SSH 마크와
    /// 호스트. "질문"·몇 번째·닫기 알약은 날개 헤더(`AskPeekHeader`)에 있다.
    private var questionHeader: some View {
        HStack(spacing: 6) {
            if let origin = askingSessionOrigin {
                SessionLabelText(label: origin.label, size: 15 * questionScale, prominent: true)
                if let host = origin.host {
                    // `SessionAppDestination.ssh`'s mark.
                    HStack(spacing: 3) {
                        Image(systemName: "network").font(.system(size: 10 * questionScale, weight: .semibold))
                        Text(host)
                    }
                    .font(.system(size: 11 * questionScale))
                    .foregroundColor(NotchPalette.ink.opacity(0.6))
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// 질문 드롭다운의 질문이 어디서 왔는지: 질문한 세션의 이름과 폴더,
    /// 그리고 SSH 호스트에서 돌고 있으면 그 호스트.
    private var askingSessionOrigin: (label: SessionLabel, host: String?)? {
        if let request = codexInputRequest,
           let session = codexManager.availableSessions.first(where: {
               codexManager.sessionStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            return (sessionLabel(.codex, session.id), session.remoteHost)
        }
        if let request = claudeInputRequest, let sessionId = claudeSessionId(asking: request) {
            return (sessionLabel(.claude, sessionId),
                    claudeCodeManager.availableSessions.first { $0.id == sessionId }?.remoteHost)
        }
        return nil
    }

    /// Claude 질문을 쥐고 있는 세션으로, 그 요청 기준.
    private func claudeSessionId(asking request: ClaudeInputRequest) -> String? {
        claudeCodeManager.sessionStates.first { $0.value.pendingInputRequests.contains { $0.id == request.id } }?.key
    }

    /// 세션의 다음 단계 훅이 노치에서 기다리는 동안 설정되어(설정 › 실험 기능),
    /// 다음 단계 드롭다운의 버튼이 여기서 박스에 답한다.
    private func nextStepAnswer(for request: ClaudeInputRequest, sessionId: String?) -> ((AgentInputOption) -> Void)? {
        guard let sessionId, permissionCenter.answerableNextStepSessions.contains(sessionId) else { return nil }
        let center = permissionCenter
        return { option in
            center.answerNextStep(sessionId: sessionId, requestId: request.id,
                                  label: option.label, message: option.description)
        }
    }

    /// NEEDS YOU 카드에서도 같은 답이며, 그 선택지는 `[question: label]`로 돌아온다.
    private func nextStepSubmit(for request: ClaudeInputRequest, sessionId: String?) -> (([String: Any]) -> Void)? {
        guard let pick = nextStepAnswer(for: request, sessionId: sessionId),
              let question = request.questions.first else { return nil }
        return { answers in
            guard let label = answers[question.question] as? String,
                  let option = question.options.first(where: { $0.label == label }) else { return }
            pick(option)
        }
    }

    private func wrapUpDropdown(_ request: ClaudeInputRequest) -> some View {
        let sessionId = claudeSessionId(asking: request)
        return WrapUpDropdownView(
            request: request,
            projectName: sessionId.map { sessionLabel(.claude, $0) } ?? SessionLabel(title: nil, folder: ""),
            accent: agentAccent(.claude),
            openTitle: askingSessionOpenTitle,
            onOpen: { goToAskingSession() },
            dismissOpen: $questionDismissOpen,
            // 질문 드롭다운처럼 접기만 한다. Answer와 NEEDS YOU 카드는 남는다.
            onDismiss: { dismissQuestionNotice() },
            onClear: { clearQuestionNotice() },
            onPick: nextStepAnswer(for: request, sessionId: sessionId)
        )
    }

    private var questionContent: some View {
        Group {
            if let request = claudeInputRequest, request.isWrapUp {
                wrapUpDropdown(request)
            } else {
                plainQuestionContent
            }
        }
    }

    private var plainQuestionContent: some View {
        VStack(spacing: 6) {
            questionHeader

            if let request = codexInputRequest {
                ScrollView(.vertical) {
                    QuestionOptionsView(questions: request.questions, sourceName: "Codex", accentColor: .blue,
                                        onSubmit: codexQuestionAnswer, goTitle: askingSessionOpenTitle,
                                        goIcon: askingSessionOpenIcon,
                                        onGo: { goToAskingSession() }, scale: questionScale,
                                        onStep: { questionStep = $0 })
                        .id(request.id)
                        .background(ThinScrollers())
                }
            } else if let request = claudeInputRequest {
                ScrollView(.vertical) {
                    QuestionOptionsView(questions: request.questions, sourceName: "Claude", accentColor: .orange,
                                        onSubmit: claudeQuestionAnswer, goTitle: askingSessionOpenTitle,
                                        goIcon: askingSessionOpenIcon,
                                        onGo: { goToAskingSession() }, scale: questionScale,
                                        onStep: { questionStep = $0 })
                        .id(request.id)
                        .background(ThinScrollers())
                }
            }
        }
        .padding(.top, 4)
    }

    /// 질문 드롭다운의 크기 손잡이로, Claude와 Codex 질문에 모두 쓴다. 다음 단계
    /// 드롭다운에는 없다.
    private var showsQuestionResizeHandle: Bool {
        notchVM.notchState == .peeking && showQuestionNotice && !showPermissionNotice
            && (codexInputRequest != nil || claudeInputRequest.map { !$0.isWrapUp } == true)
    }

    private func toggleQuestionExpanded() {
        questionExpanded.toggle()
        if questionExpanded {
            notchVM.resizePeek(to: expandedQuestionSize())
        } else if let request = claudeInputRequest {
            triggerClaudeInputNotice(request)
        } else if let request = codexInputRequest {
            triggerCodexInputNotice(request)
        }
    }

    private struct QuestionOptionsView: View {
        let questions: [AgentInputQuestion]
        let sourceName: String
        let accentColor: Color
        /// 에이전트의 훅이 노치에서 기다리는 동안 설정된다: 선택지가 버튼이 되고
        /// 선택은 `[question: label]`로 돌아간다(다중 선택은 레이블 목록).
        var onSubmit: (([String: Any]) -> Void)? = nil
        /// NEEDS YOU 카드: 푸터가 세션의 GUI나 터미널로 가는 버튼이 된다(전에는 버튼처럼
        /// 보였지만 아무것도 하지 않았다). `openTitle`이 어디로 가는지 이름 붙인다.
        var openTitle: String? = nil
        var onOpen: (() -> Void)? = nil
        /// 질문 드롭다운: 완료 드롭다운의 이동 버튼(터미널 열기 / GUI 열기)을 오른쪽 아래에 둔다.
        var goTitle: String? = nil
        var goIcon = "terminal"
        var onGo: (() -> Void)? = nil
        /// 확대된 질문 드롭다운은 모든 것을 이만큼 크게 그린다.
        var scale: CGFloat = 1
        /// 지금 보이는 질문, 날개 헤더의 "질문 1/2" 용.
        var onStep: ((Int) -> Void)? = nil
        @State private var picks: [Int: Set<Int>] = [:]
        /// 답할 수 있는 질문은 하나씩 온다(업스트림 1855f27): 고른 것이 잠깐 보인 뒤 다음 질문이 오고,
        /// ‹ 이전 은 앞의 선택이 표시된 채로 돌아간다.
        @State private var step = 0
        @State private var advancing = false

        private var canSend: Bool {
            questions.indices.allSatisfy { picks[$0]?.isEmpty == false }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 10 * scale) {
                if onSubmit != nil, !questions.isEmpty {
                    // 모두 배치하고 하나만 보인다: 드롭다운 높이는 가장 큰 질문 기준으로 한 번 재고, 다음 질문이
                    // 버튼을 밀어내지 못한다. 고른 것이 보인 뒤 바로 바뀐다(교차 페이드는 둘이 잠깐 겹쳐 보였다).
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                            questionBlock(question, index: index)
                                .opacity(index == step ? 1 : 0)
                                .allowsHitTesting(index == step)
                                .accessibilityHidden(index != step)
                        }
                    }
                } else {
                    // 읽기만(답은 에이전트에서): 모두, 구분선으로 나눠.
                    ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                        if index > 0 { Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 1) }
                        questionBlock(question, index: index)
                    }
                }

                if questions.isEmpty {
                    Text(L("질문 내용은 \(sourceName)에서 확인해 주세요.", "See \(sourceName) for the question."))
                        .font(.system(size: 11 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.7))
                }
                footer
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onAppear { onStep?(step) }
            .onChange(of: step) { _, now in onStep?(now) }
        }

        /// 질문(0d3be00 의 12.5pt 보통 굵기) 아래 선, 그 아래 선택지.
        private func questionBlock(_ question: AgentInputQuestion, index: Int) -> some View {
            VStack(alignment: .leading, spacing: 8 * scale) {
                VStack(alignment: .leading, spacing: 4 * scale) {
                    if question.multiSelect || (onSubmit == nil && questions.count > 1) {
                        Text(question.multiSelect ? L("\(question.header) · 복수 선택", "\(question.header) · multiple choice") : question.header)
                            .font(.system(size: 10.5 * scale, weight: .semibold))
                            .foregroundColor(accentColor)
                    }
                    Text(question.question)
                        .font(.system(size: 12.5 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 1)
                VStack(alignment: .leading, spacing: 5 * scale) {
                    ForEach(Array(question.options.enumerated()), id: \.offset) { optionIndex, option in
                        if onSubmit != nil {
                            optionButton(option, picked: picks[index]?.contains(optionIndex) == true,
                                         multiSelect: question.multiSelect) {
                                pick(optionIndex, in: index, multiSelect: question.multiSelect)
                            }
                            .popIn(.rise, delay: Double(min(optionIndex, 6)) * 0.035)
                        } else {
                            HStack(alignment: .top, spacing: 5) {
                                Circle()
                                    .fill(NotchPalette.ink.opacity(0.5))
                                    .frame(width: 4, height: 4)
                                    .padding(.top, 5)
                                optionText(option)
                            }
                        }
                    }
                }
            }
        }

        private var footer: some View {
            HStack(spacing: 8) {
                if onSubmit != nil, step > 0 {
                    Button { step -= 1 } label: {
                        Label(L("이전", "Back"), systemImage: "chevron.left")
                            .font(.system(size: 12 * scale, weight: .semibold))
                            .foregroundColor(NotchPalette.ink.opacity(0.75))
                            .padding(.horizontal, 10)
                            .frame(height: 28 * scale)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(NotchPalette.ink.opacity(0.22)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else if let onOpen {
                    Button(action: onOpen) {
                        Label(openTitle ?? L("\(sourceName)에서 응답", "Answer in \(sourceName)"),
                              systemImage: "arrow.up.right.square")
                            .font(.system(size: 11 * scale, weight: .semibold))
                            .foregroundColor(accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(NotchPalette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else if onGo != nil {
                    // 옆의 이동 버튼이 이동을 하고, 이것은 어디서 답하는지만 말한다.
                    Text(onSubmit == nil ? L("\(sourceName)에서 응답", "Answer in \(sourceName)")
                                         : L("다른 답은 \(sourceName)에서", "Other answers in \(sourceName)"))
                        .font(.system(size: 11.5 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.4))
                } else {
                    Label(onSubmit == nil ? L("\(sourceName)에서 응답", "Answer in \(sourceName)")
                                          : L("다른 답은 \(sourceName)에서", "Other answers in \(sourceName)"),
                          systemImage: "arrow.up.right.square")
                        .font(.system(size: 10 * scale, weight: .medium))
                        .foregroundColor(accentColor.opacity(0.8))
                }
                Spacer(minLength: 0)
                // 복수 선택 질문은 버튼으로 넘어가고, 마지막 질문의 버튼이 전부 보낸다.
                if onSubmit != nil, questions.indices.contains(step), questions[step].multiSelect {
                    let last = step == questions.count - 1
                    let ready = picks[step]?.isEmpty == false && (!last || canSend)
                    Button { if last { submit() } else { step += 1 } } label: {
                        Text(last ? L("보내기", "Send") : L("다음", "Next"))
                            .font(.system(size: 12 * scale, weight: .semibold))
                            .foregroundColor(ready ? .black : NotchPalette.ink.opacity(0.4))
                            .padding(.horizontal, 14)
                            .frame(height: 28 * scale)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ready ? accentColor : NotchPalette.ink.opacity(0.08)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!ready)
                }
                if let onGo, let goTitle {
                    PeekBarButton(title: goTitle, icon: goIcon, height: 28 * scale, action: onGo)
                        .fixedSize()
                        .newHighlight(cornerRadius: 10, delay: 0.25)
                        .help(L("질문한 에이전트가 실행 중인 터미널이나 앱으로 이동", "Go to the terminal or app running the agent that asked"))
                        // 모서리의 크기 손잡이를 비켜서.
                        .padding(.trailing, onSubmit != nil ? 18 : 0)
                }
            }
        }

        private func optionText(_ option: AgentInputOption) -> some View {
            VStack(alignment: .leading, spacing: 2 * scale) {
                Text(option.label)
                    .font(.system(size: 10 * scale, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.9))
                if !option.description.isEmpty {
                    Text(option.description)
                        .font(.system(size: 10 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                }
            }
        }

        private func optionButton(_ option: AgentInputOption, picked: Bool, multiSelect: Bool,
                                  action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(alignment: .center, spacing: 8 * scale) {
                    Image(systemName: multiSelect ? (picked ? "checkmark.square.fill" : "square")
                                                  : (picked ? "checkmark.circle.fill" : "circle"))
                        .font(.system(size: 12 * scale, weight: .medium))
                        .foregroundColor(picked ? accentColor : NotchPalette.ink.opacity(0.4))
                    VStack(alignment: .leading, spacing: 2 * scale) {
                        Text(option.label)
                            .font(.system(size: 13 * scale, weight: .medium))
                            .foregroundColor(NotchPalette.ink)
                        if !option.description.isEmpty {
                            Text(option.description)
                                .font(.system(size: 12 * scale))
                                .foregroundColor(NotchPalette.ink.opacity(0.5))
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12 * scale)
                .padding(.vertical, 8 * scale)
                .notchPiece(RoundedRectangle(cornerRadius: 10 * scale, style: .continuous),
                            fill: picked ? accentColor.opacity(0.2) : NotchPalette.ink.opacity(0.06),
                            tint: picked ? accentColor.opacity(0.3) : nil, slab: true)
                .overlay(RoundedRectangle(cornerRadius: 10 * scale, style: .continuous)
                    .stroke(picked ? accentColor.opacity(0.7) : .clear, lineWidth: 1.2))
                .contentShape(RoundedRectangle(cornerRadius: 10 * scale, style: .continuous))
            }
            .buttonStyle(.plain)
        }

        private func pick(_ option: Int, in question: Int, multiSelect: Bool) {
            if multiSelect {
                picks[question, default: []].formSymmetricDifference([option])
                return
            }
            // 첫 선택이 보이는 동안의 두 번째 탭은 아무것도 하지 않는다.
            guard !advancing else { return }
            picks[question] = [option]
            advancing = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                advancing = false
                if question < questions.count - 1 {
                    step = question + 1
                } else {
                    submit()
                }
            }
        }

        private func submit() {
            guard canSend, let onSubmit else { return }
            var answers: [String: Any] = [:]
            for (index, question) in questions.enumerated() {
                let labels = (picks[index] ?? []).sorted().map { question.options[$0].label }
                answers[question.question] = question.multiSelect ? labels : labels.first
            }
            onSubmit(answers)
        }
    }


    private func handleHover(_ hovering: Bool) {
        hoverTask?.cancel()

        if hovering {
            switch notchHoverAction(pointerContext) {
            case .grow:
                withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { isHoverGrown = true }
            case .holdDoneNotice:
                doneNoticeTask?.cancel()
            case .ignore:
                break
            }
        } else {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { isHoverGrown = false }
            // 질문과 권한 읽기는 답하거나 명시적으로 닫기 전까지 컴팩트하게 유지되고,
            // 열린 패널은 그 바깥을 클릭하기를 기다린다.
            switch notchExitAction(pointerContext) {
            case .stay:
                return
            case .dismissDoneNoticeSoon:
                scheduleDoneNoticeDismiss(after: 1.5)
                return
            case .closeAfterDelay:
                break
            }
            guard !isMenuTracking else { return }
            let delay = max(0.15, hoverExitNotBefore.timeIntervalSinceNow)
            hoverTask = Task {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    // .open뿐 아니라 .peeking도: 자기 타이머가 취소된 엿보기(이후 사라진 open()
                    // 때문에)는 닫아 줄 다른 것이 남지 않아서 펼쳐진 직사각형으로 계속
                    // 남게 된다.
                    if notchVM.notchState == .open || notchVM.notchState == .peeking {
                        dismissQuestionNotice()
                        // 커서를 치우면 테더링 드롭다운도 닫는다: 남겨 두면 뒤에서 기다리던 Done 보다
                        // 먼저 다시 내려올 차례를 가져갔다.
                        tetherNoticeTask?.cancel()
                        tetherPlaceName = nil
                        notchVM.close()
                        updateInteractiveRegion()
                    }
                }
            }
        }
    }

    private func triggerClosedJellyReveal() {
        guard notchVM.notchState == .closed else { return }

        closedJellyTask?.cancel()
        showClosedJellyRipple = false

        if reduceMotion {
            closedJellyContentOpacity = 0
            withAnimation(.easeOut(duration: 0.2)) {
                closedJellyContentOpacity = 1
            }
            return
        }

        snapClosedJellyScale(x: 0.55, y: 0.78)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            closedJellyContentOpacity = 0
        }

        closedJellyTask = Task {
            await Task.yield()
            guard !Task.isCancelled else { return }

            withAnimation(.spring(response: 0.62, dampingFraction: 0.58, blendDuration: 0)) {
                closedJellyScaleX = 1
                closedJellyScaleY = 1
            }

            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                closedJellyContentOpacity = 1
            }

            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            showClosedJellyRipple = true

            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            showClosedJellyRipple = false
        }
    }

    /// 젤리 스케일을 즉시 어딘가에 둔다. 애니메이션 없는 쓰기는 진행 중인 애니메이션의 남은 부분을
    /// 새 값 위에 남겨 둔다: Done이 끊어 버린 닫기의 1 → 0.04가 닫힌 노치를 1.93배로 그리고
    /// 닫기 남은 3분의 1초에 걸쳐 내려놓았다(2026-11-14 화면 녹화에서 확인). 길이 0의 애니메이션이
    /// 진행 중인 것을 대체한다.
    private func snapClosedJellyScale(x: CGFloat, y: CGFloat) {
        withAnimation(.linear(duration: 0)) {
            closedJellyScaleX = x
            closedJellyScaleY = y
        }
    }

    private func resetClosedJellyReveal() {
        closedJellyTask?.cancel()
        snapClosedJellyScale(x: 1, y: 1)
        closedJellyContentOpacity = 1
        showClosedJellyRipple = false
    }

    private func triggerClosedJellyDismiss() {
        guard notchVM.notchState == .closed, notchVM.hasPhysicalNotch else { return }

        closedJellyTask?.cancel()
        closedJellyDismissTask?.cancel()
        showClosedJellyRipple = false
        showClosedJellyDismiss = true

        if reduceMotion {
            withAnimation(.easeOut(duration: 0.12)) {
                closedJellyContentOpacity = 0
            }
        } else {
            withAnimation(.timingCurve(0.42, 0, 1, 1, duration: 0.38)) {
                closedJellyScaleX = 0.04
                closedJellyScaleY = 0.04
            }
        }

        closedJellyDismissTask = Task {
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 120 : 380))
            guard !Task.isCancelled else { return }

            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                showClosedJellyDismiss = false
                closedJellyScaleX = 1
                closedJellyScaleY = 1
                closedJellyContentOpacity = 1
                notchVM.resetClosedPresentationAfterDismiss()
            }
            closedJellyDismissTask = nil
        }
    }

    private func cancelClosedJellyDismiss() {
        guard showClosedJellyDismiss || closedJellyDismissTask != nil else { return }

        closedJellyDismissTask?.cancel()
        closedJellyDismissTask = nil
        snapClosedJellyScale(x: 1, y: 1)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showClosedJellyDismiss = false
            closedJellyContentOpacity = 1
        }
    }

    /// 닫힌 노치만 보여 준다: 열린 패널은 이미 세션을 나열하고, 드롭다운은 윙을 가린다.
    /// 3s 안에 두 번째 종료가 오면 다시 재생하고 시계를 다시 시작한다.
    private func showDoneFlash(_ source: DoneFlash.Source, turn: CompletedTurn? = nil) {
        guard notchVM.notchState == .closed else { return }
        doneFlash = DoneFlash(source: source, turn: turn)
        // 턴의 끝은 doneFlash가 붙들기 한 패스 전에 표면을 떨어뜨릴 수 있다.
        cancelClosedJellyDismiss()
        doneFlashTask?.cancel()
        doneFlashTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) { doneFlash = nil }
            }
        }
    }

    private func triggerCodexInputNotice(_ request: CodexInputRequest) {
        // 새 질문은 평소 크기로 시작한다.
        if request.id != codexInputRequest?.id { questionExpanded = false }
        // 들어오는 드롭다운은 새것이든 다시 보이는 것이든 닫기 알약이 평범한 X인 상태로 시작한다.
        if request.id != codexInputRequest?.id || !showQuestionNotice { questionDismissOpen = false }
        codexInputRequest = request
        claudeInputRequest = nil

        showInputNotice(questions: request.questions, sourceName: "Codex", accentColor: .blue)
    }

    private func triggerClaudeInputNotice(_ request: ClaudeInputRequest) {
        // 새 질문은 평소 크기로 시작한다.
        if request.id != claudeInputRequest?.id { questionExpanded = false }
        // ...그리고 닫기 알약은 평범한 X로, 같은 질문이 다시 보일 때도.
        if request.id != claudeInputRequest?.id || !showQuestionNotice { questionDismissOpen = false }
        claudeInputRequest = request
        codexInputRequest = nil

        if request.isWrapUp {
            showQuestionNotice = true
            guard !showPermissionNotice else { return }
            resetClosedJellyReveal()
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: wrapUpDropdown(request), width: permissionNotchWidth),
                         width: permissionNotchWidth)
            return
        }
        showInputNotice(questions: request.questions, sourceName: "Claude", accentColor: .orange)
    }

    private func showInputNotice(questions: [AgentInputQuestion], sourceName: String, accentColor: Color) {

        let content = VStack(spacing: 6) {
            questionHeader
            QuestionOptionsView(questions: questions, sourceName: sourceName, accentColor: accentColor,
                                onSubmit: sourceName == "Claude" ? claudeQuestionAnswer : codexQuestionAnswer,
                                goTitle: askingSessionOpenTitle, onGo: {})
        }
        .padding(.top, 4)
        .frame(width: openNotchSize.width - expandedNotchInset * 2)
        .fixedSize(horizontal: false, vertical: true)
        let additionalHeight = ceil(NSHostingView(rootView: content).fittingSize.height) + 12
        showQuestionNotice = true
        // 권한 드롭다운에는 기한이 있다: 사라지면 질문이 보인다.
        guard !showPermissionNotice else { return }
        resetClosedJellyReveal()
        // 다시 맞추기(답 버튼이 도착)는 사용자가 키운 드롭다운을 유지한다.
        if questionExpanded, notchVM.notchState == .peeking {
            notchVM.resizePeek(to: expandedQuestionSize())
            return
        }
        notchVM.peek(duration: nil, additionalHeight: additionalHeight, width: openNotchSize.width)
    }

    /// 질문 드롭다운의 이동 버튼은 세션의 것처럼 읽힌다: 터미널 열기 또는 GUI 열기.
    private var askingSessionOpenTitle: String {
        askingSession.map { openTitle($0.source, $0.id) } ?? L("이동", "Go")
    }

    private var askingSessionOpenIcon: String {
        askingSession.map { openIcon($0.source, $0.id) } ?? "terminal"
    }

    /// 지금 드롭다운에 보이는 질문을 한 세션.
    private var askingSession: (source: DoneFlash.Source, id: String)? {
        if let request = codexInputRequest,
           let session = codexManager.availableSessions.first(where: {
               codexManager.sessionStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            return (.codex, session.id)
        }
        if let request = claudeInputRequest,
           let session = claudeCodeManager.sessionsAwaitingInput.first(where: {
               claudeCodeManager.sessionStates[$0.id]?.pendingInputRequests.contains { $0.id == request.id } == true
           }) {
            return (.claude, session.id)
        }
        return nil
    }

    /// 질문한 세션의 앱이나 터미널을 앞으로 가져온다 — 답을 거기서 입력해야 하므로 세션 화면의
    /// 터미널 열기 / GUI 열기와 같은 목적지다. 질문한 세션을 알아낼 수 없을 때만
    /// AI 탭을 펼치는 것으로 폴백한다.
    private func goToAskingSession() {
        if let request = codexInputRequest,
           let session = codexManager.availableSessions.first(where: {
               codexManager.sessionStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            if acknowledgesOnly(.codex, session.id) {
                codexManager.dismissInputRequest(id: request.id)
            } else {
                codexManager.focusApp(for: session)
            }
            dismissQuestionNotice()
        } else if let request = claudeInputRequest,
                  let session = claudeCodeManager.sessionsAwaitingInput.first(where: {
                      claudeCodeManager.sessionStates[$0.id]?.pendingInputRequests.contains { $0.id == request.id } == true
                  }) {
            if acknowledgesOnly(.claude, session.id) {
                acknowledgeClaude(request.id, sessionId: session.id)
            } else {
                claudeCodeManager.focusIDE(for: session)
            }
            dismissQuestionNotice()
        } else {
            expandedMode = .ai
            resetClosedJellyReveal()
            notchVM.open(size: NotchMode.ai.expandedSize)
        }
    }

    /// `dismissSpeedNotice()`를 거울처럼 따른다: 알림을 내리면 그것이 연 엿보기도 접어야 하고,
    /// 그러지 않으면 노치가 아무것도 없이 펼쳐진 채 남는다.
    private func dismissQuestionNotice() {
        showQuestionNotice = false
        questionExpanded = false
        if notchVM.notchState != .open {
            restorePeek()
        }
    }

    /// 닫기 알약의 알림도 지우기: NEEDS YOU 카드의 X가 하는 일을 하고, 그다음 드롭다운이 접힌다.
    private func clearQuestionNotice() {
        if let request = codexInputRequest {
            codexManager.dismissInputRequest(id: request.id)
        } else if let request = claudeInputRequest {
            claudeCodeManager.dismissInputRequest(id: request.id)
        }
        dismissQuestionNotice()
    }

    /// 닫힌 노치에서만 내려온다: 열린 패널이나 다른 알림이 이미 그 공간을 쥐고 있고,
    /// 테더링이 계속되는 동안 모니터가 경고를 반복한다.
    private func triggerTetherNotice(_ placeName: String) {
        guard notchVM.notchState == .closed, !showQuestionNotice,
              !showPermissionNotice, doneNotice == nil else { return }
        tetherPlaceName = placeName
        resetClosedJellyReveal()
        notchVM.peek(duration: nil, additionalHeight: 64)
        tetherNoticeTask?.cancel()
        tetherNoticeTask = Task {
            try? await Task.sleep(for: .seconds(Double(settings.foldSecondsTether) + Self.peekSettleTime))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) { dismissTetherNotice() }
            }
        }
    }

    private func dismissTetherNotice() {
        tetherNoticeTask?.cancel()
        let wasShowing = tetherPlaceName != nil
        tetherPlaceName = nil
        // 위에 내려온 알림이 이제 엿보기를 쥐고 있다: 닫는 것은 그 알림에 맡긴다.
        if wasShowing, notchVM.notchState == .peeking,
           !showQuestionNotice, !showPermissionNotice, doneNotice == nil {
            restorePeek()
        }
    }

    // MARK: - 권한 드롭다운 / 완료 드롭다운

    private func agentAccent(_ agent: PermissionRequestItem.Agent) -> Color {
        agent == .codex ? codexGlowColor : claudeGlowColor
    }

    private func permissionDropdown(_ item: PermissionRequestItem, expanded: Bool? = nil) -> some View {
        PermissionDropdownView(
            item: item, position: 1, total: permissionCenter.queue.count, accent: agentAccent(item.agent),
            inTerminal: item.sessionId.flatMap { sessionDestination(item.agent == .codex ? .codex : .claude, $0) }?.isTerminal ?? true,
            expanded: expanded ?? (expandedPermission == item.id),
            onExpand: {
                expandedPermission = item.id
                notchVM.peek(duration: nil, additionalHeight: peekHeight(for: permissionDropdown(item, expanded: true), width: permissionNotchWidth),
                             width: permissionNotchWidth)
            }
        ) { decision in
            permissionCenter.decide(item.id, decision)
            // "In terminal"은 프롬프트가 있을 터미널도 앞으로 가져온다.
            if decision == .terminal, let sessionId = item.sessionId {
                focusSession(item.agent == .codex ? .codex : .claude, sessionId)
            }
        }
        // 요청마다 읽지 않은 상태로 시작한다: 큐의 다음 요청이 같은 자리에 그려지면 앞 요청의
        // `seenEnd`·`shownAt` 을 물려받았다(업스트림 1042ffb).
        .id(item.id)
    }

    @ViewBuilder
    private func doneDropdown(_ notice: DoneNotice) -> some View {
        if let item = notice.question {
            ChatQuestionDropdownView(item: item, projectName: notice.projectName, accent: chatAccent(item.agent),
                                     openTitle: openTitle(notice.source, notice.turn.sessionId),
                                     openIcon: openIcon(notice.source, notice.turn.sessionId)) {
                // 완료처럼 먼저 접고, 그다음 세션으로 간다.
                dismissDoneNotice()
                Task {
                    try? await Task.sleep(for: .seconds(dropdownFoldDuration))
                    await MainActor.run { goToChatQuestionSession(item) }
                }
            }
        } else {
            plainDoneDropdown(notice)
        }
    }

    private func plainDoneDropdown(_ notice: DoneNotice) -> some View {
        DoneDropdownView(
            agent: notice.source == .codex ? .codex : .claude,
            projectName: notice.projectName, turn: notice.turn, accent: doneBlue,
            openTitle: openTitle(notice.source, notice.turn.sessionId),
            openIcon: openIcon(notice.source, notice.turn.sessionId)
        ) {
            // 먼저 접고, 그다음 앱을 전환한다: 둘을 한꺼번에 하면 접힘이 중간에 끊겼다.
            dismissDoneNotice()
            // SSH 호스트 세션의 확인: 접고 본 것으로 치는 것이 전부다.
            guard !acknowledgesOnly(notice.source, notice.turn.sessionId) else {
                acknowledge(notice.source, notice.turn.sessionId)
                return
            }
            Task {
                try? await Task.sleep(for: .seconds(dropdownFoldDuration))
                await MainActor.run {
                    focusSession(notice.source, notice.turn.sessionId)
                    acknowledge(notice.source, notice.turn.sessionId)
                }
            }
        }
    }

    /// 주어진 드롭다운 폭에서 닫힌 노치 아래로 드롭다운이 필요로 하는 높이.
    private func peekHeight<V: View>(for view: V, width: CGFloat) -> CGFloat {
        let content = view
            .frame(width: width - expandedNotchInset * 2)
            .fixedSize(horizontal: false, vertical: true)
        return ceil(NSHostingView(rootView: content).fittingSize.height) + 12
    }

    /// 요청은 저절로 오고 간다(답하거나, 시간이 다 되거나, Claude 자체 프롬프트에서 답하거나):
    /// 드롭다운은 아직 기다리는 가장 오래된 것을 따른다.
    private func handlePermissionQueue(_ queue: [PermissionRequestItem]) {
        if let first = queue.first {
            guard notchVM.notchState != .open else { return }
            if first.id != shownPermission?.id { NotchSounds.playAttention(for: first.sessionId) }
            showPermissionNotice = true
            shownPermission = first
            resetClosedJellyReveal()
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: permissionDropdown(first), width: permissionNotchWidth),
                         width: permissionNotchWidth)
        } else if showPermissionNotice {
            if notchVM.notchState == .peeking, !hasNoticeAfter(permission: true) {
                foldPeek {
                    // 그사이 도착한 요청이 이제 드롭다운을 쥔다.
                    guard permissionCenter.queue.isEmpty else { return }
                    showPermissionNotice = false
                    shownPermission = nil
                }
                return
            }
            showPermissionNotice = false
            shownPermission = nil
            // 닫혀 있어도: 그 뒤에 온 질문은 내려올 다른 길이 없다.
            if notchVM.notchState != .open { restorePeek() }
        }
    }

    /// 주어진 알림이 사라진 뒤에도 드롭다운을 원하는 것이 있는지.
    private func hasNoticeAfter(permission: Bool = false, done: Bool = false) -> Bool {
        (!permission && showPermissionNotice) || showQuestionNotice
            || tetherPlaceName != nil || (!done && doneNotice != nil) || pendingDoneNotice != nil
    }

    /// 내용이 담긴 채로 드롭다운을 접고, 접혀 들어간 뒤에 그 내용을 지운다.
    /// 먼저 지우면 닫히는 내내 드롭다운이 비어 있게 된다.
    /// 지운 다음 `restorePeek()`: 접히는 동안 온 알림(또는 접히는 알림에 가려 있던 것)이 내려오지 못하고,
    /// 지워지는 알림을 위해 다시 내려온 드롭다운이 빈 채로 남는 일을 막는다(업스트림 b074543 모델로 발견).
    private func foldPeek(then clear: @escaping () -> Void) {
        foldingPeek = true
        notchVM.fold()
        Task {
            try? await Task.sleep(for: .seconds(dropdownFoldDuration))
            await MainActor.run {
                clear()
                foldingPeek = false
                restorePeek()
            }
        }
    }

    /// 아직 드롭다운을 쥐고 있는 알림 중 우선순위가 가장 높은 것에 맞춰 드롭다운을 다시 맞추거나
    /// 닫는다. 사라지는 모든 알림이 여기를 지나므로, 어느 것도 다른 알림 아래의
    /// 노치를 닫아 버리거나(빈 채로 열려 멈추게) 하지 못한다.
    private func restorePeek() {
        // showPermissionNotice 가 아니라 큐: 패널이 열려 있는 동안 온 요청은 보인 적이 없다.
        if !permissionCenter.queue.isEmpty {
            handlePermissionQueue(permissionCenter.queue)
        } else if showQuestionNotice, let request = claudeInputRequest {
            triggerClaudeInputNotice(request)
        } else if showQuestionNotice, let request = codexInputRequest {
            triggerCodexInputNotice(request)
        } else if tetherPlaceName != nil {
            notchVM.peek(duration: nil, additionalHeight: 64)
        } else if let doneNotice {
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: doneDropdown(doneNotice), width: permissionNotchWidth),
                         width: permissionNotchWidth)
        } else if let pending = pendingDoneNotice {
            pendingDoneNotice = nil
            // 확인 필요는 아직 답을 기다리면 몇 분 뒤에도 내려온다.
            if Date().timeIntervalSince(pending.at) < 60
                || pending.question.map({ q in chatQuestionCenter.items.contains { $0.id == q.id } }) == true {
                showDoneNotice(pending)
            } else {
                notchVM.fold()
            }
        } else if notchVM.notchState == .peeking {
            notchVM.fold()
        }
    }

    /// 종료가 완료 드롭다운을 내린다. 단, 자기 앱이 앞에 있으면(거기서는 윙의 Done으로
    /// 충분하다) 또는 다른 드롭다운이 노치를 쥐고 있으면(차례를 기다린다) 내리지 않는다.
    private func handleCompletedTurn(_ turn: CompletedTurn, _ source: DoneFlash.Source) {
        // 훅 질문이나 다음 단계 상자가 있는 턴은 질문 드롭다운이 맡는다. 노치가 열려 있어도 센터에는 남긴다
        // (NEEDS YOU 카드, 날개).
        let hasHookQuestion: Bool = switch source {
        case .claude:
            claudeCodeManager.sessionStates[turn.sessionId].map { !$0.pendingInputRequests.isEmpty || $0.stagedWrapUp != nil } ?? false
        case .codex:
            codexManager.sessionStates[turn.sessionId]?.pendingInputRequest != nil
        }
        let question = chatQuestionCenter.evaluate(turn: turn, agent: source == .codex ? .codex : .claude,
                                                   hasExistingHookQuestion: hasHookQuestion)
        guard notchVM.notchState != .open else { return }
        if question != nil { NotchSounds.playAttention(for: turn.sessionId) } else { NotchSounds.playDone(for: turn.sessionId) }
        if settings.doneHapticsEnabled, !NotchSounds.isMuted(turn.sessionId) {
            TrackpadHaptics.tap(strength: settings.notchHapticStrength)
        }
        if isSessionAppFrontmost(source, turn.sessionId) {
            showDoneFlash(source, turn: turn)
            return
        }
        var notice = DoneNotice(source: source, turn: turn, projectName: sessionLabel(source, turn.sessionId))
        notice.question = question
        // 확인 필요가 떠 있으면 새 완료는 그 뒤에서 기다린다. 기다리는 자리의 확인 필요는 평범한 완료에 밀리지 않는다.
        if showPermissionNotice || showQuestionNotice || tetherPlaceName != nil || doneNotice?.question != nil {
            if pendingDoneNotice?.question == nil || question != nil { pendingDoneNotice = notice }
        } else {
            showDoneNotice(notice)
        }
    }

    private func showDoneNotice(_ notice: DoneNotice) {
        // 노치가 열린 동안 차례가 온 확인 필요는 내리지 않는다: NEEDS YOU 카드와 날개가 이미 보여 준다.
        // 내렸다면 보이지 않는 알림으로 남아 뒤의 완료를 막는다(드롭다운 모델이 찾음).
        if notice.question != nil, notchVM.notchState == .open { return }
        if notice.question?.id != doneNotice?.question?.id { chatQuestionDismissOpen = false }
        doneFlashTask?.cancel()
        doneFlash = nil
        doneNotice = notice
        resetClosedJellyReveal()
        notchVM.peek(duration: nil, additionalHeight: peekHeight(for: doneDropdown(notice), width: permissionNotchWidth),
                     width: permissionNotchWidth)
        // 설정 › 노치 › 드롭다운 머무는 시간, 완전히 내려온 때부터. 확인 필요는 답이나 X 를 기다린다.
        if notice.question == nil {
            scheduleDoneNoticeDismiss(after: Double(settings.foldSecondsDone) + Self.peekSettleTime)
        } else {
            doneNoticeTask?.cancel()
        }
    }

    /// 드롭다운이 완전히 내려오는 데 걸리는 시간(`notchOpenSpring`). 머무는 시간은 AirPods 카드처럼
    /// 거기서부터 센다.
    private static let peekSettleTime: Double = 0.5

    private func scheduleDoneNoticeDismiss(after seconds: Double) {
        doneNoticeTask?.cancel()
        doneNoticeTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissDoneNotice() }
        }
    }

    private func dismissDoneNotice() {
        doneNoticeTask?.cancel()
        guard let notice = doneNotice else { return }
        if notchVM.notchState == .peeking, !hasNoticeAfter(done: true) {
            foldPeek { if doneNotice == notice { doneNotice = nil } }
            return
        }
        doneNotice = nil
        if notchVM.notchState != .open { restorePeek() }
    }

    /// 세션 이름과 폴더. 이름이 없으면 폴더만 그린다.
    private func sessionLabel(_ source: DoneFlash.Source, _ sessionId: String) -> SessionLabel {
        let title: String? = switch source {
        case .claude: claudeCodeManager.sessionStates[sessionId]?.title
        case .codex: codexManager.threadNames[sessionId]
        }
        return SessionLabel(title: title, folder: projectName(source, sessionId))
    }

    private func projectName(_ source: DoneFlash.Source, _ sessionId: String) -> String {
        let cwd: String? = switch source {
        case .claude: claudeCodeManager.sessionStates[sessionId]?.cwd
        case .codex: codexManager.availableSessions.first { $0.id == sessionId }?.cwd
        }
        guard let cwd, !cwd.isEmpty else { return "" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    /// 목록에서 세션을 클릭하면 가는 곳: 그 터미널, 데스크톱 앱 또는 에디터.
    private func sessionDestination(_ source: DoneFlash.Source, _ sessionId: String) -> SessionAppDestination? {
        switch source {
        case .claude:
            guard let session = claudeCodeManager.availableSessions.first(where: { $0.id == sessionId }) else { return nil }
            return claudeCodeManager.appDestination(for: session)
        case .codex:
            guard let session = codexManager.availableSessions.first(where: { $0.id == sessionId }) else { return nil }
            return codexManager.appDestination(for: session)
        }
    }

    private func sessionTerminal(_ source: DoneFlash.Source, _ sessionId: String) -> TerminalLocation? {
        switch source {
        case .claude:
            return claudeCodeManager.availableSessions.first { $0.id == sessionId }
                .flatMap { claudeCodeManager.terminalLocation(for: $0) }
        case .codex:
            return codexManager.sessionTerminals[sessionId]
        }
    }

    /// 세션이 도는 곳에 따라 "터미널 열기" 또는 "GUI 열기", SSH 호스트의 것은 "확인".
    private func openTitle(_ source: DoneFlash.Source, _ sessionId: String) -> String {
        (sessionDestination(source, sessionId) ?? .terminal).openTitle
    }

    private func openIcon(_ source: DoneFlash.Source, _ sessionId: String) -> String {
        (sessionDestination(source, sessionId) ?? .terminal).openIcon
    }

    /// SSH 호스트의 질문에 대한 확인: 질문이 사라지고, Claude Code가 함께 띄우는 승인 마크
    /// (`permission_prompt` 알림)도 사라진다. 그것은 안 그러면 윙에
    /// Needs OK로 남았다.
    private func acknowledgeClaude(_ requestId: String, sessionId: String) {
        claudeCodeManager.dismissInputRequest(id: requestId)
        claudeCodeManager.dismissPermission(sessionId: sessionId)
    }

    /// 세션이 SSH 호스트에서 돈다: 그 버튼은 갈 곳이 없고 알림만 지운다.
    private func acknowledgesOnly(_ source: DoneFlash.Source, _ sessionId: String) -> Bool {
        sessionDestination(source, sessionId)?.acknowledgesOnly == true
    }

    /// 사용자가 이 세션의 끝난 턴을 봤다: 세션 목록의 확인 필요에서 뺀다.
    private func acknowledge(_ source: DoneFlash.Source, _ sessionId: String) {
        switch source {
        case .claude: claudeCodeManager.acknowledge(sessionId)
        case .codex: codexManager.acknowledge(sessionId)
        }
    }

    /// 앱 수준: 세션의 터미널이나 에디터가 가장 앞의 앱이다.
    private func isSessionAppFrontmost(_ source: DoneFlash.Source, _ sessionId: String) -> Bool {
        // 데모 세션에는 자기 앱이 없다: 앞에 있는 것은 그들의 것이 아니다.
        guard !DemoMode.isActive else { return false }
        guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              let destination = sessionDestination(source, sessionId) else { return false }
        if destination == .terminal, let terminal = sessionTerminal(source, sessionId)?.bundleIdentifier {
            return terminal == front
        }
        return destination.bundleIdentifiers.contains(front)
    }

    /// 목록에서 세션을 클릭하는 것과 같은 목적지.
    private func focusSession(_ source: DoneFlash.Source, _ sessionId: String) {
        switch source {
        case .claude:
            if let session = claudeCodeManager.availableSessions.first(where: { $0.id == sessionId }) {
                claudeCodeManager.focusIDE(for: session)
            }
        case .codex:
            if let session = codexManager.availableSessions.first(where: { $0.id == sessionId }) {
                codexManager.focusApp(for: session)
            }
        }
    }

    /// 세션의 터미널이나 앱으로 가고 노치를 닫는다(목록의 행, 세션 화면의 "터미널 열기"). 끝난 결과는 본 것이 된다.
    /// SSH 호스트의 세션은 어느 터미널인지 알 수 없어서 본 것으로만 치고, 세션 화면이었다면 목록으로 돌아간다.
    private func openSession(_ target: SessionDetailTarget) {
        let source: DoneFlash.Source = target.agent == .codex ? .codex : .claude
        // 확인 처리는 연 다음에: 끝난 세션은 확인하는 순간 목록에서 빠져 더는 찾을 수 없다.
        if acknowledgesOnly(source, target.sessionId) {
            acknowledge(source, target.sessionId)
            if sessionDetail != nil { showSessionDetail(nil) }
        } else {
            focusSession(source, target.sessionId)
            acknowledge(source, target.sessionId)
            notchVM.close()
        }
    }

    /// 세션 화면을 열고(nil이면 떠나고), 그에 맞춰 노치를 넓힌다.
    private func showSessionDetail(_ target: SessionDetailTarget?) {
        // 크기 변경은 커서가 가까이 있을 수 있는 가장자리를 움직인다: 그것을
        // 노치를 벗어난 것으로 읽지 않게 한다.
        hoverExitNotBefore = Date().addingTimeInterval(0.55)
        withAnimation(modeSwitchAnimation) { sessionDetail = target }
        notchVM.resizeOpen(to: target == nil ? activeMode.expandedSize : sessionDetailNotchSize)
    }

    /// 드롭에 담긴 파일 URL을 모아서 메인 스레드에서 한 번에 넘긴다.
    private func loadFileURLs(_ providers: [NSItemProvider], then: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [Int: URL] = [:]
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL { lock.lock(); urls[index] = url; lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { then(urls.keys.sorted().compactMap { urls[$0] }) }
    }

    private func openSelectedMode() {
        expandedMode = keyboardLockManager.isLocked ? .keyboardLock : activeMode
        resetClosedJellyReveal()
        notchVM.open(size: activeMode.expandedSize)
    }

    /// 보이는 바깥 경계가 상호작용을 맡고, 투명한 호스팅 공간은 통과한다.
    private func updateInteractiveRegion() {
        let hasWings = notchVM.notchState == .closed
            && notchVM.notchSize.width > notchVM.closedNotchSize.width + 1
        UICoordinator.shared.setInteractiveSize(
            notchVM.notchSize,
            shape: isExpanded ? NotchShape(topCornerRadius: topCornerRadius,
                                          bottomCornerRadius: bottomCornerRadius) : nil,
            wingsBeyond: hasWings && settings.wingStepAside ? notchVM.closedNotchSize.width : nil,
            // 독과 노치 사이 틈까지 넣어, 둘 사이를 누른 클릭이 바깥 클릭으로 노치를 닫지 않게 한다.
            beside: dockDetached
                ? [CGRect(x: (notchVM.notchSize.width - detachedDockSize.width) / 2, y: notchVM.notchSize.height,
                          width: detachedDockSize.width, height: Self.detachedDockGap + detachedDockSize.height)]
                : []
        )
    }

    /// 음파 막대는 NSView라서 표면의 SwiftUI 마스크가 닿지 않는다: 막대가 사라진 윙의 불투명도를
    /// 직접 받는다. 어차피 평평한 램프 너머에 있다.
    private var rightWingLayerOpacity: Double {
        1 - wingFade.right * (1 - WingFade.floor)
    }

    /// 커서 아래의 닫힌 윙이 비켜난다: 표면, 콘텐츠, 글로우가 노치 가장자리에서 바깥쪽으로
    /// 메뉴 막대로 녹아들고 클릭은 통과한다(`UICoordinator`).
    private var wingFade: WingFade {
        let wing = notchVM.notchState == .closed ? ui.hoveredWing : nil
        return WingFade(notchWidth: notchVM.closedNotchSize.width,
                        left: wing == .left ? 1 : 0, right: wing == .right ? 1 : 0,
                        hintWidth: settings.wingOpenHint ? WingOpenHint.tabWidth : 0)
    }

    private func triggerStartupGlow() {
        startupGlowTask?.cancel()
        showStartupGlow = true
        startupGlowTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) {
                    showStartupGlow = false
                }
            }
        }
    }

    private func openSettings() {
        // 열린 노치가 화면 가운데 뜨는 설정 창 위를 덮지 않게 먼저 접는다.
        notchVM.close()
        NSApp.sendAction(Selector(("showSettingsWindow")), to: NSApp.delegate, from: nil)
    }

    /// 전원 버튼은 설정 바로 옆에 있으므로 잘못 클릭해서 곧바로 종료되면 안 된다.
    private func confirmQuit() {
        confirm(L("ClangNotch를 종료할까요?", "Quit ClangNotch?"), info: nil, button: L("종료", "Quit")) {
            NSApp.terminate(nil)
        }
    }

    /// 세션 줄의 컨텍스트 메뉴에서 "세션 종료".
    private func confirmTerminate(_ session: ClaudeSession) {
        let name = claudeCodeManager.sessionStates[session.id]?.title ?? session.displayName
        confirm(L("'\(name)' 세션을 종료할까요?", "End the session \"\(name)\"?"),
                info: L("터미널의 claude 프로세스에 종료 신호를 보냅니다. 진행 중인 작업은 멈춥니다.",
                        "Sends a quit signal to the claude process in its terminal. Work in progress stops."),
                button: L("종료", "End")) {
            if !claudeCodeManager.terminateSession(session) { NSSound.beep() }
        }
    }

    private func confirm(_ message: String, info: String?, button: String, action: @escaping () -> Void) {
        // 노치 패널은 alert 레벨 위에 떠 있고 runModal이 도는 동안 클릭 통과 폴링이 멈추므로,
        // 알림이 뜨기 전에 접고 마우스를 놓아 준다.
        notchVM.close()
        updateInteractiveRegion()
        UICoordinator.shared.refreshClickThrough()
        let previousApp = NSWorkspace.shared.frontmostApplication
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(notchCloseDuration))
            let alert = NSAlert()
            alert.messageText = message
            if let info { alert.informativeText = info }
            alert.addButton(withTitle: button)
            alert.addButton(withTitle: L("취소", "Cancel"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                action()
            } else {
                previousApp?.activate(options: [])
            }
        }
    }

}

#Preview {
    ClangNotchContentView()
        .frame(width: 600, height: 300)
        .background(Color.gray.opacity(0.3))
}
