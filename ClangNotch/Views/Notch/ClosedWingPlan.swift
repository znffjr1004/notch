import AppKit

/// 닫힌 노치의 두 날개에 무엇을 얼마나 넓게 보여 줄지. 화면은 그리지 않는 계산이라 따로 검사한다
/// (tests/ClosedWingPlanChecks.swift). `ClangNotchContentView.closedHeader`가 이것을 읽어 그린다.
struct ClosedWingPlan {
    /// 날개에 실리는 도구 한 줄.
    struct Tool: Equatable {
        var name: String
        var isRunning = false
        /// 실행 중일 때 오른쪽 날개에 쓰는 인자나 설명.
        var detail: String?
        /// 끝난 뒤 오른쪽 날개에 쓰는 걸린 시간.
        var duration = ""
    }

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
        /// 보여 줄 도구: 도는 것, 없으면 5초 안에 끝난 것.
        var claudeTool: Tool?
        var codexTool: Tool?
        /// Codex 도구가 지금 도는 중이다(5초 안에 끝난 것이 아니라).
        var codexToolRunningNow = false
        var thinkingModel: String?
        /// 날개 레이블이 바뀌는 도중이면 지금 보이는 레이블.
        var displayedLabel = ""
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
        var labelCap: CGFloat
        var detailCap: CGFloat
        var doneCheckmark: CGFloat
        var iconStack: (Int) -> CGFloat
        var mediaWing: CGFloat
        var mediaMini: CGFloat
        var batteryBadge: (_ showsIcon: Bool) -> CGFloat
        var batteryWingIcon: CGFloat
        var tetheringLabel: String
        var text: (String, CGFloat, NSFont.Weight) -> CGFloat
        var mono: (String, CGFloat) -> CGFloat
    }

    let isClaudeActive: Bool
    let isCodexActive: Bool
    let isCodexQuestionWait: Bool
    let isSimultaneousClaudeCodex: Bool
    let hasPermissionNeeded: Bool
    let isKeyboardLocked: Bool
    let isThinking: Bool
    let currentToolName: String?
    let hasCurrentTool: Bool
    let showsCodexQuestionOnLeft: Bool
    let showsClaudeQuestionOnRight: Bool
    let showsQuestionOnRight: Bool
    let showsQuestionWaitOnLeft: Bool
    let showsDone: Bool
    let showLeftWing: Bool
    let sourceLabel: String
    let closedLabel: String
    let showsClaudeIcon: Bool
    let showsCodexIcon: Bool
    let leftWingWidth: CGFloat
    let simultaneousClaudeLabel: String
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
        let measuredMonoTextWidth = metrics.mono
        let isClaudeActive = input.claudeActive
        let isCodexActive = input.codexActive
        let isClaudeQuestionWait = input.claudeQuestionWait
        let isCodexQuestionWait = input.codexQuestionWait
        let isSimultaneousClaudeCodex = (input.claudeRealActivity || isClaudeQuestionWait)
            && (input.codexRealActivity || isCodexQuestionWait)
        let hasPermissionNeeded = input.permissionNeeded
        let isKeyboardLocked = input.keyboardLocked

        let currentClaudeTool = input.claudeTool
        let currentCodexTool = input.codexTool
        let isThinking = (isClaudeActive && currentClaudeTool == nil) || (isCodexActive && currentCodexTool == nil)

        // 현재 도구 이름(Codex가 활성이면 Codex, 아니면 Claude를 우선).
        let currentToolName: String? = {
            if let codexTool = currentCodexTool, isCodexActive || input.codexToolRunningNow {
                return codexTool.name
            }
            return currentClaudeTool?.name
        }()
        let hasCurrentTool = currentToolName != nil

        // 답을 기다리는 단독 질문은 오른쪽 윙의 "Answer"가 알린다. 왼쪽의 도구 이름은 새로 알려 주는
        // 것이 없고 막대만 키운다: "AskUserQuestion"만으로 120pt를 차지하고, 가운데를 지키려면 두 윙이
        // 같은 폭을 차지해야 하므로 240pt의 빈 검은 막대가 된다. 왼쪽 윙은 대신 날개 알약 선이 멈춘
        // 짧은 "Waiting"을 보여 준다.
        let isQuestionWait = isClaudeQuestionWait || isCodexQuestionWait
        // Codex는 왼쪽, 작업 중인 Claude는 오른쪽에 둔다. 둘 다 작업할 때와 같다.
        let showsCodexQuestionOnLeft = isCodexQuestionWait && isSimultaneousClaudeCodex
        let showsClaudeQuestionOnRight = isClaudeQuestionWait && isSimultaneousClaudeCodex
        let showsQuestionOnRight = showsClaudeQuestionOnRight || (isQuestionWait && !isSimultaneousClaudeCodex)
        let showsQuestionWaitOnLeft = isQuestionWait && !isSimultaneousClaudeCodex

        // 끝난 턴은 잠시 두 윙을 모두 차지하지만, 사용자를 기다리는 것(Locked, Answer, Needs OK)
        // 위로 오지는 않는다.
        let showsDone = input.done && !isKeyboardLocked && !isQuestionWait && !hasPermissionNeeded

        // 완전 유휴(도구/생각 없음)이면 닫힌 노치는 아무것도 보여 주지 않는다.
        let showLeftWing = showsDone
            || ((hasCurrentTool || isThinking) && (!isQuestionWait || isSimultaneousClaudeCodex))
            || showsCodexQuestionOnLeft
            || showsQuestionWaitOnLeft

        // 닫힌 패널은 도구 한 줄을 통째로 잡아 두지 않고 콘텐츠를 따라간다.
        // 긴 명령은 여전히 이전의 컴팩트 상한에서 멈추고 거기서 잘린다.
        // Claude와 Codex가 모두 실행 중이면 각 윙이 에이전트 하나씩을 맡는다: Codex는
        // 왼쪽(글로우 스윕이 파랑으로 시작), Claude는 오른쪽.
        let sourceLabel = showsQuestionWaitOnLeft ? "Waiting"
            : isSimultaneousClaudeCodex
            ? (currentCodexTool?.name ?? "Thinking")
            : (currentToolName ?? "Thinking")
        let closedLabel = input.displayedLabel.isEmpty ? sourceLabel : input.displayedLabel
        let labelCapsuleWidth = min(metrics.labelCap, measuredTextWidth(closedLabel, 10, .medium) + 12)
        let showsClaudeIcon = (hasCurrentTool || isThinking) && isClaudeActive && !isCodexActive
        let showsCodexIcon = (hasCurrentTool || isThinking) && isCodexActive
        let leftIconWidth: CGFloat = showsCodexIcon ? metrics.iconStack(input.codexWorking)
            : showsClaudeIcon ? metrics.iconStack(input.claudeWorking)
            : 8
        let leftWingWidth: CGFloat = showsDone ? 12 + 6 + measuredTextWidth("Done", 10, .medium)
            : showsCodexQuestionOnLeft ? 58
            : showsQuestionWaitOnLeft ? 12 + 6 + labelCapsuleWidth
            : (showLeftWing ? leftIconWidth + 6 + labelCapsuleWidth : 0)
        let simultaneousClaudeLabel = currentClaudeTool?.name ?? "Thinking"
        let showsSimultaneousClaudeWing = isSimultaneousClaudeCodex && !isClaudeQuestionWait
            && (isCodexQuestionWait || !hasPermissionNeeded) && !showsDone

        // 잠긴 키보드가 오른쪽 윙을 차지한다 — 입력이 막힌 동안은 거기 다른 것을 읽을
        // 가치가 없다.
        // 질문이 기다리는 동안 오른쪽 윙이 싣는 것은 "Answer"와 그 점뿐이므로,
        // 도구 줄의 전체 120이 아니라 그만큼만 차지한다.
        let agentRightWingWidth: CGFloat = {
            if isKeyboardLocked {
                return measuredTextWidth("Locked", 10, .semibold) + 18
            }
            if showsDone { return metrics.doneCheckmark }
            if showsSimultaneousClaudeWing {
                return min(metrics.labelCap, measuredTextWidth(simultaneousClaudeLabel, 10, .medium) + 12) + 6
                    + metrics.iconStack(input.claudeWorking)
            }
            if showsQuestionOnRight || hasPermissionNeeded { return 58 }
            if let codexTool = currentCodexTool, isCodexActive || input.codexToolRunningNow {
                if codexTool.isRunning {
                    guard let argument = codexTool.detail else { return 8 }
                    return 12 + min(metrics.detailCap, measuredTextWidth(String(argument.prefix(20)), 9, .regular))
                }
                return measuredMonoTextWidth(codexTool.duration, 9)
            }
            if let claudeTool = currentClaudeTool {
                if claudeTool.isRunning {
                    guard let description = claudeTool.detail else { return 8 }
                    return 12 + min(metrics.detailCap, measuredTextWidth(String(description.prefix(20)), 9, .regular))
                }
                return measuredMonoTextWidth(claudeTool.duration, 9)
            }
            if isThinking {
                return 12 + (input.thinkingModel.map { measuredTextWidth($0, 9, .medium) } ?? 0)
            }
            return 0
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
        self.isThinking = isThinking
        self.currentToolName = currentToolName
        self.hasCurrentTool = hasCurrentTool
        self.showsCodexQuestionOnLeft = showsCodexQuestionOnLeft
        self.showsClaudeQuestionOnRight = showsClaudeQuestionOnRight
        self.showsQuestionOnRight = showsQuestionOnRight
        self.showsQuestionWaitOnLeft = showsQuestionWaitOnLeft
        self.showsDone = showsDone
        self.showLeftWing = showLeftWing
        self.sourceLabel = sourceLabel
        self.closedLabel = closedLabel
        self.showsClaudeIcon = showsClaudeIcon
        self.showsCodexIcon = showsCodexIcon
        self.leftWingWidth = leftWingWidth
        self.simultaneousClaudeLabel = simultaneousClaudeLabel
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
