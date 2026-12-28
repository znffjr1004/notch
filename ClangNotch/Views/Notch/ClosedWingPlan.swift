import AppKit

/// 닫힌 노치의 두 날개에 무엇을 얼마나 넓게 보여 줄지. 화면은 그리지 않는 계산이라 따로 검사한다
/// (tests/ClosedWingPlanChecks.swift). `ClangNotchContentView.closedHeader`가 이것을 읽어 그린다.
struct ClosedWingPlan {
    /// 지금 상태. 뷰가 매니저와 설정에서 채운다.
    struct Input {
        var claudeActive = false
        var codexActive = false
        var claudeRealActivity = false
        var codexRealActivity = false
        var claudeQuestionWait = false
        var codexQuestionWait = false
        var permissionNeeded = false
        var keyboardLocked = false
        var done = false
        /// 보여 줄 시간의 시작: 도는 턴, 없으면 셸만 기다리는 세션의 셸. 유예 기간에는 없다.
        var claudeStart: Date?
        var codexStart: Date?
        /// 날개의 Claude 아이콘 수: 작업 중인 세션과 그 서브에이전트(업스트림 d72352e).
        var claudeWorking = 0
        var codexWorking = 0
        var tetherPlace: String?
        var tetherConnected = ""
        var mediaShowing = false
        var mediaMiniWhileWorking = false
        var lowBattery = false
        var notchWidth: CGFloat = 0
    }

    /// 글자 폭과 다른 뷰의 크기. 앱은 실제 글꼴과 뷰를, 검사는 가짜 값을 넣는다.
    struct Metrics {
        /// 경과 시간 한 칸. 시간이 가도 날개 폭이 바뀌지 않게 늘 같다.
        var elapsed: CGFloat
        var doneCheckmark: CGFloat
        var iconStack: (Int) -> CGFloat
        var mediaWing: CGFloat
        var mediaMini: CGFloat
        var batteryBadge: (_ showsIcon: Bool) -> CGFloat
        var batteryWingIcon: CGFloat
        var tetheringLabel: String
        var text: (String, CGFloat, NSFont.Weight) -> CGFloat
    }

    let isClaudeActive: Bool
    let isCodexActive: Bool
    let isCodexQuestionWait: Bool
    let isSimultaneousClaudeCodex: Bool
    let hasPermissionNeeded: Bool
    let isKeyboardLocked: Bool
    let showsCodexQuestionOnLeft: Bool
    let showsClaudeQuestionOnRight: Bool
    let showsQuestionOnRight: Bool
    let showsQuestionWaitOnLeft: Bool
    let showsDone: Bool
    let showLeftWing: Bool
    let showsClaudeIcon: Bool
    let showsCodexIcon: Bool
    let leftWingWidth: CGFloat
    /// 왼쪽 아이콘 옆의 시간: 두 에이전트가 함께 일할 때 Codex 의 것.
    let leftTime: Date?
    /// 오른쪽 날개의 시간.
    let rightTime: Date?
    let showsSimultaneousClaudeWing: Bool
    let agentRightWingWidth: CGFloat
    let showsTetherWings: Bool
    let tetherRightLabel: String
    let baseRightWingWidth: CGFloat
    let showsTetherIcon: Bool
    let showsMediaWings: Bool
    let showsMediaMini: Bool
    let mediaArtSize: CGFloat
    let mediaWingWidth: CGFloat
    let showsBatteryWings: Bool
    let rightWingWidth: CGFloat
    let hasLeftWing: Bool
    let leftContentWidth: CGFloat
    let leftSlot: CGFloat
    let rightSlot: CGFloat
    let wingWidth: CGFloat
    let hasAnyContent: Bool
    let totalWidth: CGFloat

    init(_ input: Input, _ metrics: Metrics) {
        let measuredTextWidth = metrics.text
        let isClaudeActive = input.claudeActive
        let isCodexActive = input.codexActive
        let isClaudeQuestionWait = input.claudeQuestionWait
        let isCodexQuestionWait = input.codexQuestionWait
        let isSimultaneousClaudeCodex = (input.claudeRealActivity || isClaudeQuestionWait)
            && (input.codexRealActivity || isCodexQuestionWait)
        let hasPermissionNeeded = input.permissionNeeded
        let isKeyboardLocked = input.keyboardLocked

        // 일하는 에이전트는 아이콘과 시간만 보인다. 도구 이름은 길이에 따라 막대를 300~420pt 로 늘였고, 노치를 열면
        // 세션 줄에 있다(사용자, 2026-12-27).
        let showsWork = isClaudeActive || isCodexActive
        // 방금 끝난 Codex 의 유예가 일하는 Claude 의 자리를 잡고 있지 않는다.
        let codexLeads = isCodexActive && (input.codexRealActivity || !input.claudeRealActivity)

        // 답을 기다리는 단독 질문은 오른쪽 윙의 "Answer"가 알리고, 왼쪽에는 물은 에이전트의 아이콘만 둔다.
        let isQuestionWait = isClaudeQuestionWait || isCodexQuestionWait
        // Codex는 왼쪽, 작업 중인 Claude는 오른쪽에 둔다. 둘 다 작업할 때와 같다.
        let showsCodexQuestionOnLeft = isCodexQuestionWait && isSimultaneousClaudeCodex
        let showsClaudeQuestionOnRight = isClaudeQuestionWait && isSimultaneousClaudeCodex
        let showsQuestionOnRight = showsClaudeQuestionOnRight || (isQuestionWait && !isSimultaneousClaudeCodex)
        let showsQuestionWaitOnLeft = isQuestionWait && !isSimultaneousClaudeCodex

        // 끝난 턴은 잠시 두 윙을 모두 차지하지만, 사용자를 기다리는 것(Locked, Answer, Needs OK)
        // 위로 오지는 않는다.
        let showsDone = input.done && !isKeyboardLocked && !isQuestionWait && !hasPermissionNeeded

        // 완전 유휴(일하는 에이전트 없음)이면 닫힌 노치는 아무것도 보여 주지 않는다.
        let showLeftWing = showsDone
            || (showsWork && (!isQuestionWait || isSimultaneousClaudeCodex))
            || showsCodexQuestionOnLeft
            || showsQuestionWaitOnLeft

        // Claude와 Codex가 모두 실행 중이면 각 윙이 에이전트 하나씩을 맡는다: Codex는
        // 왼쪽(글로우 스윕이 파랑으로 시작), Claude는 오른쪽.
        let showsClaudeIcon = showsWork && !codexLeads
        let showsCodexIcon = codexLeads
        let leftIconWidth = metrics.iconStack(showsCodexIcon ? input.codexWorking : input.claudeWorking)
        let leftTime = isSimultaneousClaudeCodex && showsCodexIcon ? input.codexStart : nil
        let leftWingWidth: CGFloat = showsDone ? 12 + 6 + measuredTextWidth("Done", 10, .medium)
            : showsCodexQuestionOnLeft ? 58
            : showsQuestionWaitOnLeft ? 12
            : showLeftWing ? leftIconWidth + (leftTime == nil ? 0 : 6 + metrics.elapsed) : 0
        let showsSimultaneousClaudeWing = isSimultaneousClaudeCodex && !isClaudeQuestionWait
            && (isCodexQuestionWait || !hasPermissionNeeded) && !showsDone

        // 잠긴 키보드가 오른쪽 윙을 차지한다 — 입력이 막힌 동안은 거기 다른 것을 읽을
        // 가치가 없다.
        let rightTime = isSimultaneousClaudeCodex || !codexLeads ? input.claudeStart : input.codexStart
        let agentRightWingWidth: CGFloat = {
            if isKeyboardLocked {
                return measuredTextWidth("Locked", 10, .semibold) + 18
            }
            if showsDone { return metrics.doneCheckmark }
            if showsSimultaneousClaudeWing {
                return metrics.iconStack(input.claudeWorking) + (rightTime == nil ? 0 : 6 + metrics.elapsed)
            }
            if showsQuestionOnRight || hasPermissionNeeded { return 58 }
            return showsWork && rightTime != nil ? metrics.elapsed : 0
        }()
        // 저장된 장소에서의 테더링: 에이전트가 조용하면 두 윙을 차지하고("테더링"과
        // "집 · 12분"), 작업 중에는 오른쪽 가장자리의 빨간 핫스팟 아이콘으로 줄어든다.
        let tetherPlace = input.tetherPlace
        let showsTetherWings = tetherPlace != nil && !showLeftWing && agentRightWingWidth == 0
        let tetherRightLabel = tetherPlace.map { "\($0) · \(input.tetherConnected)" } ?? ""
        let tetherLeftWidth = 14 + 6 + measuredTextWidth(metrics.tetheringLabel, 10, .semibold)
        let baseRightWingWidth = showsTetherWings ? measuredTextWidth(tetherRightLabel, 10, .medium) : agentRightWingWidth
        let showsTetherIcon = tetherPlace != nil && !showsTetherWings
        let tetherIconWidth: CGFloat = showsTetherIcon ? 14 + (baseRightWingWidth > 0 ? 6 : 0) : 0

        // 지금 재생 표시: 에이전트가 조용하고 테더링이 없으면 두 윙을 차지하고(왼쪽에 앨범 아트,
        // 오른쪽에 막대, Dynamic Island처럼), 그 외에는 테더링 아이콘처럼 오른쪽 가장자리의
        // 막대 몇 개로 줄어든다.
        let showsMediaWings = input.mediaShowing && !showLeftWing && agentRightWingWidth == 0
            && tetherPlace == nil
        let showsMediaMini = input.mediaShowing && !showsMediaWings && input.mediaMiniWhileWorking
        let mediaArtSize: CGFloat = 20
        let mediaWingWidth: CGFloat = showsMediaWings ? metrics.mediaWing : 0
        let mediaMiniWidth: CGFloat = showsMediaMini
            ? metrics.mediaMini + (baseRightWingWidth > 0 || showsTetherIcon ? 6 : 0) : 0

        // 낮은 순위의 배터리는 오른쪽 윙의 바깥 가장자리에 타고, 윙이 다른 무엇을 보여 주든 회복되거나
        // 꺼질 때까지 거기 머문다. 윙에 다른 것이 없으면 둘을 차지한다: 왼쪽에 기기,
        // 오른쪽에 그 배터리.
        let showsBatteryWings = input.lowBattery && !showLeftWing && agentRightWingWidth == 0
            && tetherPlace == nil && !input.mediaShowing
        let batteryBadgeWidth: CGFloat = !input.lowBattery ? 0
            : metrics.batteryBadge(!showsBatteryWings)
                + (baseRightWingWidth > 0 || showsTetherIcon || showsMediaMini || showsMediaWings ? 6 : 0)
        let rightWingWidth = baseRightWingWidth + mediaWingWidth + tetherIconWidth + mediaMiniWidth + batteryBadgeWidth

        // 두 윙은 같은 폭을 차지해야 한다. 그러지 않으면 가운데 정렬된 이 줄이 폭 차이의 절반만큼
        // 옆으로 밀려 짧은 쪽의 내용이 물리적 노치 밑으로 들어간다.
        // 슬롯에는 각 윙의 8pt 가장자리 패딩이 포함된다.
        let hasLeftWing = showLeftWing || showsTetherWings || showsMediaWings || showsBatteryWings
        let leftContentWidth = showsTetherWings ? tetherLeftWidth : showsMediaWings ? mediaArtSize
            : showsBatteryWings ? metrics.batteryWingIcon : leftWingWidth
        let leftSlot: CGFloat = hasLeftWing ? leftContentWidth + 8 : 0
        let rightSlot: CGFloat = rightWingWidth > 0 ? rightWingWidth + 8 : 0
        let wingWidth = max(leftSlot, rightSlot)

        // 보여 줄 것이 없으면 노치 폭을 그대로 반환한다
        let hasAnyContent = hasLeftWing || rightWingWidth > 0
        // 각 윙은 정확히 `wingWidth`를 차지하고, 물리적 노치는 그 사이에 고정된다.
        let totalWidth = input.notchWidth + wingWidth * 2

        self.isClaudeActive = isClaudeActive
        self.isCodexActive = isCodexActive
        self.isCodexQuestionWait = isCodexQuestionWait
        self.isSimultaneousClaudeCodex = isSimultaneousClaudeCodex
        self.hasPermissionNeeded = hasPermissionNeeded
        self.isKeyboardLocked = isKeyboardLocked
        self.showsCodexQuestionOnLeft = showsCodexQuestionOnLeft
        self.showsClaudeQuestionOnRight = showsClaudeQuestionOnRight
        self.showsQuestionOnRight = showsQuestionOnRight
        self.showsQuestionWaitOnLeft = showsQuestionWaitOnLeft
        self.showsDone = showsDone
        self.showLeftWing = showLeftWing
        self.showsClaudeIcon = showsClaudeIcon
        self.showsCodexIcon = showsCodexIcon
        self.leftWingWidth = leftWingWidth
        self.leftTime = leftTime
        self.rightTime = rightTime
        self.showsSimultaneousClaudeWing = showsSimultaneousClaudeWing
        self.agentRightWingWidth = agentRightWingWidth
        self.showsTetherWings = showsTetherWings
        self.tetherRightLabel = tetherRightLabel
        self.baseRightWingWidth = baseRightWingWidth
        self.showsTetherIcon = showsTetherIcon
        self.showsMediaWings = showsMediaWings
        self.showsMediaMini = showsMediaMini
        self.mediaArtSize = mediaArtSize
        self.mediaWingWidth = mediaWingWidth
        self.showsBatteryWings = showsBatteryWings
        self.rightWingWidth = rightWingWidth
        self.hasLeftWing = hasLeftWing
        self.leftContentWidth = leftContentWidth
        self.leftSlot = leftSlot
        self.rightSlot = rightSlot
        self.wingWidth = wingWidth
        self.hasAnyContent = hasAnyContent
        self.totalWidth = totalWidth
    }
}
