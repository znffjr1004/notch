import SwiftUI
import AppKit

func check(_ condition: @autoclosure () -> Bool, _ message: String = "Check failed") {
    guard condition() else {
        print("FAIL: \(message)")
        exit(1)
    }
}

/// 설정에서 숨긴 탭은 독의 ⋯ 안에서 기다린다.
func checkHiddenTabs() {
    let hidden = NotchMode.hidden(from: "speed,ai,volume,battery")
    check(hidden == [.volume, .battery], "hidden_agentsAndUnknown_ignored")
    check(NotchMode.hidden(from: "") == [], "hidden_default_none")
    check(NotchMode.hidden(from: "battery,keyboardLock", keyboardLocked: true) == [.battery],
          "hidden_keyboardBlocked_unlockControlStays")
    let tabs: [NotchMode] = [.ai, .shelf, .volume, .battery, .keyboardLock]
    check(NotchMode.bar(tabs, hidden: hidden, open: false, active: .ai) == [.ai, .shelf, .keyboardLock], "bar_folded_hiddenLeftOut")
    check(NotchMode.bar(tabs, hidden: hidden, open: true, active: .ai) == [.ai, .shelf, .keyboardLock, .volume, .battery],
          "bar_unfolded_hiddenAtEnd")
    check(NotchMode.bar(tabs, hidden: hidden, open: false, active: .battery) == [.ai, .shelf, .keyboardLock, .battery],
          "bar_hiddenTabOnScreen_shown")
    check(NotchMode.bar(tabs, hidden: [], open: false, active: .ai) == tabs, "bar_nothingHidden_unchanged")
}

@main
struct NotchLayoutChecks {
    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        let expected: [NotchMode: CGFloat] = [
            .ai: 600,
            .volume: 600, .battery: 600,
            .keyboardLock: 600
        ]
        for (mode, width) in expected {
            check(mode.expandedSize == CGSize(width: width, height: 540))
        }
        checkHiddenTabs()
        // 가장 큰 화면(통계)과 그 아래 독, 그림자까지 창 안에 들어가고, 화면이 낮으면 통계가 줄어든다.
        let statistics = statisticsNotchSize(screen: nil)
        check(statistics.height <= statisticsNotchHeight && statistics.height >= openNotchSize.height, "statistics_height_inRange")
        check(windowSize.width >= statistics.width + 2 * shadowPadding
              && windowSize.height >= statistics.height + tabDockGap + tabDockHeight + shadowPadding, "statistics_withDock_fitsWindow")
        check(NotchMode.order(from: "battery,ai").prefix(2) == [.battery, .ai])
        check(Set(NotchMode.order(from: "battery,ai")) == Set(NotchMode.allCases))
        check(NotchMode.order(from: "folder,battery,ai").prefix(2) == [.battery, .ai])
        check(Set(NotchMode.order(from: "folder,battery,ai")) == Set(NotchMode.allCases))
        check(NotchMode.order(from: "ai,volume,battery,keyboardLock") == [.ai, .shelf, .volume, .battery, .keyboardLock],
              "order_savedWithoutShelf_putsItAfterAgents")
        check(NotchMode.order(from: "battery,shelf,ai").prefix(3) == [.battery, .shelf, .ai],
              "order_savedWithShelf_keepsUserPlace")
        check(NotchMode.order(from: "battery,volume").last == .shelf, "order_savedWithoutAgents_appendsShelf")

        // closedNotch_onNotchedScreen_matchesHardware: 노치가 있는 Mac에서만 확인할 수 있다.
        if let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }),
           let left = s.auxiliaryTopLeftArea?.width, let right = s.auxiliaryTopRightArea?.width {
            check(getClosedNotchSize(screen: s) == CGSize(width: s.frame.width - left - right, height: s.safeAreaInsets.top),
                  "closed notch must equal the hardware notch")
        }

        // 아이콘 모자: 서브에이전트가 긴 턴보다 우선하고, 안전모는 2분에 나온다.
        let hatNow = Date()
        var hatState = ClaudeCodeState()
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == nil, "An idle session wears no hat")
        hatState.turnStartTime = hatNow.addingTimeInterval(-119)
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == nil && ClaudeIconHat.hardhatDue(hatState, now: hatNow) != nil,
              "Under two minutes: no hat yet, and a time to redraw at")
        hatState.turnStartTime = hatNow.addingTimeInterval(-120)
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == .hardhat && ClaudeIconHat.hardhatDue(hatState, now: hatNow) == nil,
              "Two minutes in: the hard hat")
        let helper = { (id: String) in ClaudeSubagent(id: id, description: "", agentType: "Explore", awaitedToolUseId: nil) }
        hatState.subagents = [helper("a")]
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == .tophat, "Subagents outrank the long turn")
        hatState.subagents = [helper("a"), helper("b"), helper("c")]
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == .wizard, "Three subagents are an orchestra")

        let surface = NotchShape(topCornerRadius: 19, bottomCornerRadius: 24)
            .path(in: CGRect(x: 0, y: 0, width: 420, height: 340))
        check(surface.contains(CGPoint(x: 210, y: 100)))
        check(!surface.contains(CGPoint(x: 5, y: 100)), "Transparent shoulders must pass clicks through")
        check(!surface.contains(CGPoint(x: 20, y: 339)), "Transparent bottom corners must pass through")

        let model = NotchViewModel()
        let closed = model.closedNotchSize
        model.open(size: NotchMode.ai.expandedSize)
        model.resizeOpen(to: NotchMode.keyboardLock.expandedSize)
        check(model.notchState == .open && model.notchSize.width == 600)
        model.peek(duration: nil, additionalHeight: 1000)
        check(model.notchState == .open, "A notification must not replace an open tab")
        model.close()

        model.peek(duration: nil, additionalHeight: 1000, width: openNotchSize.width)
        check(model.notchSize == CGSize(width: 600, height: 340), "Codex questions need the expanded tab width")
        model.close()
        model.peek(duration: nil)
        check(model.notchSize.width == 420, "Other dropdowns must keep their existing width")
        model.close()

        model.peek(duration: 0.04, additionalHeight: 70)
        model.peek(duration: nil, additionalHeight: 1000)
        try await Task.sleep(for: .milliseconds(100))
        check(model.notchState == .peeking, "A replaced peek must cancel its old timer")
        check(model.notchSize == CGSize(width: 420, height: 340))
        model.resizeOpen(to: NotchMode.ai.expandedSize)
        check(model.notchSize.width == 420, "Selected tab width must not leak into a question")
        model.close()
        check(model.notchSize == closed)

        model.peek(duration: 0.04)
        model.open(size: NotchMode.battery.expandedSize)
        try await Task.sleep(for: .milliseconds(100))
        check(model.notchState == .open && model.notchSize.width == 600)
        model.close()
        model.peek(duration: 0.04)
        try await Task.sleep(for: .milliseconds(100))
        check(model.notchState == .closed && model.notchSize == closed)

        // 탭 독은 열림 스프링이 끝 크기에 닿은 뒤에만 뜬다(`isOpenSettled`).
        check(abs(springArrival(response: notchOpenResponse, damping: notchOpenDamping) - 0.272) < 0.005,
              "The open spring first reaches its size at about 0.27 s")
        let dock = NotchViewModel()
        dock.open(size: NotchMode.ai.expandedSize)
        check(!dock.isOpenSettled, "The dock waits while the notch still grows")
        try await Task.sleep(for: .milliseconds(400))
        check(dock.isOpenSettled, "The dock shows once the spring arrives")
        dock.open(size: sessionDetailNotchSize)
        check(dock.isOpenSettled && dock.notchSize == sessionDetailNotchSize,
              "Opening an open notch only resizes it: the dock must not blink")
        dock.close()
        check(!dock.isOpenSettled, "Closing hides the dock at once")
        dock.open()
        dock.close()
        try await Task.sleep(for: .milliseconds(400))
        check(!dock.isOpenSettled, "An opening closed before its spring arrives never shows the dock")

        let questions = CodexQuestionLayoutFixture(notchVM: NotchViewModel())
        func request(_ text: String, options: [AgentInputOption] = []) -> CodexInputRequest {
            CodexInputRequest(id: "layout", questions: [AgentInputQuestion(header: "Question", question: text, options: options)])
        }
        let chrome = NotchChromeFixture()
        check(!chrome.baseNotchActive, "A closed idle notch draws no chrome")
        check(chrome.notchBackground == .clear, "notchBackground_idleOnNotchedScreen_isClear")
        chrome.hasPhysicalNotch = false
        check(chrome.notchBackground == .black, "notchBackground_idleWithoutPhysicalNotch_drawsSurface")
        chrome.hasPhysicalNotch = true
        chrome.isSettlingClosed = true
        check(chrome.notchBackground == .black, "notchBackground_settlingOnNotchedScreen_drawsSurface")
        chrome.isSettlingClosed = false
        chrome.codexManager.pendingInputRequests = [request("답변 대기")]
        check(chrome.baseNotchActive, "A Codex question must keep the closed notch background visible without active work")
        chrome.settings.showSourceCodex = false
        check(!chrome.baseNotchActive, "A hidden Codex source must not keep the background visible")
        chrome.settings.showSourceCodex = true
        chrome.codexManager.pendingInputRequests.removeAll()
        check(!chrome.baseNotchActive, "Finishing the question must release the idle background")
        chrome.doneFlash = 1
        check(chrome.baseNotchActive, "A Done flash must draw the closed notch background after work ends")
        chrome.doneFlash = nil
        // "다음 명령까지 숨기기": 숨긴 세션의 작업은 Claude 날개를 넓히지 않는다.
        func claudeWing(_ sessions: [String: ClaudeCodeState], hidden: Set<String> = []) -> (CGFloat, CGFloat) {
            let fixture = ClosedWingFixture()
            fixture.settings.showSourceCodex = false
            fixture.claudeCodeManager.state.isThinking = true
            fixture.claudeCodeManager.availableSessions = sessions.keys.sorted().map { FixtureSession(id: $0) }
            fixture.claudeCodeManager.sessionStates = sessions
            fixture.claudeCodeManager.hiddenIDs = hidden
            let layout = fixture.layout()
            return (layout.leftWidth, layout.rightWidth)
        }
        var busy = ClaudeCodeState()
        busy.isThinking = true
        var fetching = busy
        fetching.activeTools = [ClaudeToolExecution(id: "fetch", toolName: "WebFetch", argument: nil, startTime: Date())]
        let oneWorking = claudeWing(["a": busy])
        check(claudeWing(["a": busy, "b": busy]) != oneWorking, "Two working sessions widen the Claude wing")
        check(claudeWing(["a": busy, "b": busy], hidden: ["b"]) == oneWorking, "layout_hiddenWorkingSession_notCounted")
        check(claudeWing(["b": fetching]) == oneWorking, "layout_runningTool_wingKeepsWidth")
        check(claudeWing(["a": busy, "b": fetching], hidden: ["b"]) == oneWorking, "layout_hiddenSessionTool_notShown")

        let wings = ClosedWingFixture()
        wings.codexManager.pendingInputRequests = [request("Codex 답변 대기")]
        check(wings.layout().leftVisible && wings.layout().leftWidth < 80 && wings.layout().rightWidth == 58, "A lone question keeps the compact Answer wing and a short Waiting on the left")
        wings.claudeCodeManager.state.isThinking = true
        wings.claudeCodeManager.state.turnStartTime = Date()
        let waitingWithClaude = wings.layout()
        check(waitingWithClaude.leftVisible && waitingWithClaude.claudeOnRight, "A waiting Codex question must not hide Claude's normal right wing")
        check(waitingWithClaude.leftWidth == 58 && waitingWithClaude.rightWidth > ClosedElapsedLabel.width + 6, "Answer and Claude must each reserve their own content width")
        wings.claudeCodeManager.state.turnStartTime = nil
        wings.settings.showSourceCodex = false
        check(wings.layout().leftVisible && !wings.layout().claudeOnRight, "A hidden Codex source must leave Claude in its single-agent layout")
        wings.settings.showSourceCodex = true
        wings.codexManager.pendingInputRequests.removeAll()
        wings.codexManager.state.isThinking = true
        check(wings.layout().leftVisible && wings.layout().claudeOnRight, "The existing two-active-agent layout must stay intact")
        let claudeWait = ClaudeInputRequest(id: "claude-wait", input: ["questions": [["question": "Claude 답변 대기"]]])
        wings.claudeCodeManager.pendingInputRequests = [claudeWait]
        wings.claudeCodeManager.state.activeTools = [ClaudeToolExecution(id: "claude-wait", toolName: "AskUserQuestion", argument: nil, startTime: Date())]
        check(wings.layout().leftVisible && !wings.layout().claudeOnRight && wings.layout().rightWidth == 58, "A Claude question must show Answer on the right while Codex keeps its left wing")
        wings.codexManager.pendingInputRequests = [request("Codex 답변 대기")]
        check(wings.layout().leftVisible && wings.layout().leftWidth == 58 && wings.layout().rightWidth == 58 && !wings.layout().claudeOnRight, "Two waiting agents must each show a compact Answer instead of AskUserQuestion")
        wings.codexManager.pendingInputRequests.removeAll()
        wings.codexManager.state.isThinking = false
        check(wings.layout().leftVisible && wings.layout().leftWidth < 80 && wings.layout().rightWidth == 58, "A lone Claude question must keep its compact right Answer, not AskUserQuestion on the left")
        wings.doneFlash = .init(source: .claude)
        check(wings.layout().leftWidth < 80 && wings.layout().rightWidth == 58, "A waiting question must keep Answer over Done")
        wings.claudeCodeManager.pendingInputRequests.removeAll()
        wings.claudeCodeManager.state.activeTools.removeAll()
        let done = wings.layout()
        check(done.leftVisible && done.rightWidth == DoneCheckmarkView.size && done.leftWidth > 18, "Done takes the left wing and the check the right wing on an idle notch")
        wings.claudeCodeManager.state.isThinking = true
        wings.codexManager.state.isThinking = true
        check(!wings.layout().claudeOnRight && wings.layout().rightWidth == DoneCheckmarkView.size, "Done replaces the two-agent layout for its moment")
        wings.claudeCodeManager.state.isThinking = false
        wings.codexManager.state.isThinking = false
        wings.doneFlash = nil
        wings.batteryManager.closedNotchLowBattery = 15
        check(wings.layout().leftVisible && wings.layout().batteryWings, "A low battery alone takes both wings: the device on the left")
        wings.nowPlayingMonitor.isShowing = true
        check(wings.layout().leftVisible && !wings.layout().batteryWings, "Music keeps both wings; the battery rides as the small badge")
        wings.nowPlayingMonitor.isShowing = false
        wings.claudeCodeManager.state.isThinking = true
        check(!wings.layout().batteryWings, "An agent at work keeps its wings; the battery rides as the small badge")
        wings.claudeCodeManager.state.isThinking = false
        wings.batteryManager.closedNotchLowBattery = nil
        check(!wings.layout().leftVisible && !wings.layout().batteryWings, "No low battery, no wings")
        questions.triggerCodexInputNotice(request("짧은 질문"))
        let shortHeight = questions.notchVM.notchSize.height
        check(shortHeight < 170, "A short question must not leave a large empty band")
        let options = ["첫 번째", "두 번째", "세 번째"].map { AgentInputOption(label: $0, description: "") }
        questions.triggerCodexInputNotice(request("짧은 질문", options: options))
        let choicesHeight = questions.notchVM.notchSize.height
        check(choicesHeight > shortHeight && choicesHeight < 230, "Compact options need their actual line heights")
        questions.triggerCodexInputNotice(request(String(repeating: "여러 줄로 표시해야 하는 긴 질문입니다. ", count: 5), options: options))
        check(questions.notchVM.notchSize.height > choicesHeight, "Wrapped question text must increase the dropdown height")
        let described = options.map { AgentInputOption(label: $0.label, description: "선택지에 대한 추가 설명입니다.") }
        questions.triggerCodexInputNotice(request("짧은 질문", options: described))
        check(questions.notchVM.notchSize.height > choicesHeight, "Option descriptions must contribute their rendered height")
        questions.triggerCodexInputNotice(request("긴 내용", options: [AgentInputOption(label: "선택", description: String(repeating: "아주 긴 설명을 모두 읽을 수 있어야 합니다. ", count: 100))]))
        check(questions.notchVM.notchSize == CGSize(width: 600, height: maximumPeekHeight), "Long content must use the capped scroll viewport")
        questions.triggerCodexInputNotice(request("짧은 질문"))
        check(questions.notchVM.notchSize.height == shortHeight, "A shorter replacement must shrink again")

        check(!chrome.wingsOut, "No wings out on a quiet notch: an agent starting pops the notch out")
        chrome.nowPlayingMonitor.isShowing = true
        check(chrome.wingsOut, "Music wings out: an agent starting widens them")
        chrome.nowPlayingMonitor.isShowing = false
        chrome.tetherMonitor.activePlaceName = "Office"
        check(chrome.wingsOut, "Tethering wings out")
        chrome.tetherMonitor.activePlaceName = nil
        chrome.batteryManager.closedNotchLowBattery = 9
        check(chrome.wingsOut, "Low battery wings out")
        chrome.batteryManager.closedNotchLowBattery = nil

        let asking = AskingSessionFixture()
        check(asking.askingSession == nil && asking.askingSessionOpenTitle == "이동" && asking.askingSessionOpenIcon == "terminal",
              "No asking session: Go with the terminal icon")
        let codexAsk = CodexInputRequest(id: "codex-ask", questions: [AgentInputQuestion(header: "Q", question: "?", options: [])])
        var codexState = CodexState()
        codexState.pendingInputRequest = codexAsk
        asking.codexManager.availableSessions = [FixtureSession(id: "other"), FixtureSession(id: "cx")]
        asking.codexManager.sessionStates = ["cx": codexState]
        asking.codexInputRequest = codexAsk
        check(asking.askingSessionOpenTitle == "codex cx" && asking.askingSessionOpenIcon == "macwindow",
              "A Codex question goes to the Codex session that asked")
        asking.codexInputRequest = nil
        let claudeAsk = ClaudeInputRequest(id: "claude-ask", input: ["questions": [["question": "?"]]])
        var claudeState = ClaudeCodeState()
        claudeState.pendingInputRequests = [claudeAsk]
        asking.claudeCodeManager.sessionsAwaitingInput = [FixtureSession(id: "cl")]
        asking.claudeCodeManager.sessionStates = ["cl": claudeState]
        asking.claudeInputRequest = claudeAsk
        check(asking.askingSessionOpenTitle == "claude cl" && asking.askingSessionOpenIcon == "terminal-cl",
              "A Claude question goes to the Claude session that asked")
        asking.claudeCodeManager.sessionStates = [:]
        check(asking.askingSession == nil, "A question no session holds falls back to Go")

        let claudeQuestion = CodexQuestionLayoutFixture(notchVM: NotchViewModel())
        claudeQuestion.triggerCodexInputNotice(request("이전 질문"))
        let claudeInput = ClaudeInputRequest(id: "claude", input: ["questions": [["header": "질문", "question": "선택지를 골라 주세요", "options": [["label": "선택", "description": "자세한 설명"]]]]])
        claudeQuestion.triggerClaudeInputNotice(claudeInput)
        check(claudeQuestion.notchVM.notchSize.width == 600)
        check(claudeQuestion.codexInputRequest == nil && claudeQuestion.claudeInputRequest == claudeInput, "Replacing a question must use the new source")
        try await Task.sleep(for: .seconds(13))
        check(claudeQuestion.showQuestionNotice && claudeQuestion.notchVM.notchState == .peeking, "An unanswered question must remain after 12 seconds")
        claudeQuestion.dismissQuestionNotice()
        check(!claudeQuestion.showQuestionNotice && claudeQuestion.notchVM.notchState == .closed)
        check(claudeQuestion.claudeInputRequest == claudeInput, "Manual collapse must keep the question pending")
        print("PASS: question layout, Claude waiting past 12s, source replacement and manual collapse")
    }
}
