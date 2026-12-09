import AppKit

@main
struct ClosedWingPlanChecks {
    static func main() {
        // 글자 폭은 글자 수, 고정폭은 그 두 배로 친다: 기대 폭을 손으로 셀 수 있다.
        let metrics = ClosedWingPlan.Metrics(
            labelCap: 96, detailCap: 72, doneCheckmark: 14,
            iconStack: { CGFloat(10 + 4 * ($0 - 1)) },
            mediaWing: 30, mediaMini: 12,
            batteryBadge: { $0 ? 30 : 20 }, batteryWingIcon: 20,
            tetheringLabel: "테더링",
            text: { text, _, _ in CGFloat(text.count) },
            mono: { text, _ in CGFloat(text.count * 2) })
        func plan(_ change: (inout ClosedWingPlan.Input) -> Void = { _ in }) -> ClosedWingPlan {
            var input = ClosedWingPlan.Input()
            input.notchWidth = 200
            change(&input)
            let plan = ClosedWingPlan(input, metrics)
            // 두 날개는 늘 같은 폭이라 노치가 가운데에 남는다.
            precondition(plan.wingWidth == max(plan.leftSlot, plan.rightSlot) && plan.totalWidth == 200 + plan.wingWidth * 2,
                         "plan_wings_sameWidthAroundNotch")
            return plan
        }
        let bash = ClosedWingPlan.Tool(name: "Bash", isRunning: true, detail: "ls -la")

        let idle = plan()
        precondition(!idle.hasAnyContent && idle.totalWidth == 200, "plan_idle_noWings")

        let working = plan { $0.claudeActive = true; $0.claudeRealActivity = true; $0.claudeTool = bash; $0.claudeWorking = 1 }
        precondition(working.showLeftWing && working.showsClaudeIcon && working.closedLabel == "Bash", "plan_claudeTool_leftWingShowsIt")
        precondition(working.leftWingWidth == 10 + 6 + 16 && working.agentRightWingWidth == 12 + 6, "plan_claudeTool_widthsFromLabelAndDetail")

        let thinking = plan { $0.claudeActive = true; $0.thinkingModel = "Opus" }
        precondition(thinking.isThinking && thinking.closedLabel == "Thinking" && thinking.agentRightWingWidth == 12 + 4,
                     "plan_noTool_thinkingWithModel")
        precondition(plan { $0.claudeActive = true; $0.displayedLabel = "Read" }.closedLabel == "Read", "plan_labelInTransition_showsDisplayed")

        // Done은 두 날개를 차지하지만 사용자를 기다리는 것 위로 오지 않는다.
        let done = plan { $0.done = true }
        precondition(done.showsDone && done.leftWingWidth == 12 + 6 + 4 && done.agentRightWingWidth == 14, "plan_done_bothWings")
        let locked = plan { $0.done = true; $0.keyboardLocked = true }
        precondition(!locked.showsDone && locked.agentRightWingWidth == 6 + 18, "plan_keyboardLocked_beatsDone")
        let asking = plan { $0.done = true; $0.claudeQuestionWait = true }
        precondition(!asking.showsDone && asking.showsQuestionWaitOnLeft && asking.sourceLabel == "Waiting"
                     && asking.showsQuestionOnRight && asking.agentRightWingWidth == 58, "plan_question_beatsDone")
        let permission = plan { $0.done = true; $0.permissionNeeded = true }
        precondition(!permission.showsDone && permission.agentRightWingWidth == 58, "plan_permission_beatsDone")

        // 둘 다 작업하면 Codex는 왼쪽, Claude는 오른쪽.
        let both = plan {
            $0.claudeActive = true; $0.claudeRealActivity = true; $0.claudeTool = .init(name: "Edit", isRunning: true)
            $0.codexActive = true; $0.codexRealActivity = true; $0.codexTool = .init(name: "exec", isRunning: true)
            $0.codexToolRunningNow = true
        }
        precondition(both.isSimultaneousClaudeCodex && both.sourceLabel == "exec" && both.showsCodexIcon && !both.showsClaudeIcon
                     && both.showsSimultaneousClaudeWing && both.simultaneousClaudeLabel == "Edit", "plan_bothAgents_codexLeftClaudeRight")
        let codexAsks = plan {
            $0.claudeActive = true; $0.claudeRealActivity = true; $0.codexQuestionWait = true
        }
        precondition(codexAsks.showsCodexQuestionOnLeft && codexAsks.leftWingWidth == 58 && codexAsks.isCodexQuestionWait,
                     "plan_codexAsksWhileClaudeWorks_answerOnLeft")

        // 에이전트가 조용할 때만 음악·테더링·배터리가 두 날개를 차지한다.
        let media = plan { $0.mediaShowing = true }
        precondition(media.showsMediaWings && media.leftContentWidth == media.mediaArtSize && media.mediaWingWidth == 30,
                     "plan_mediaWhileIdle_bothWings")
        let mediaWhileWorking = plan { $0.mediaShowing = true; $0.claudeActive = true; $0.claudeTool = bash }
        precondition(!mediaWhileWorking.showsMediaWings && !mediaWhileWorking.showsMediaMini, "plan_mediaWhileWorking_hidden")
        precondition(plan { $0.mediaShowing = true; $0.mediaMiniWhileWorking = true; $0.claudeActive = true; $0.claudeTool = bash }.showsMediaMini,
                     "plan_mediaMiniSetting_showsMiniWhileWorking")
        let tether = plan { $0.tetherPlace = "집"; $0.tetherConnected = "12분" }
        precondition(tether.showsTetherWings && tether.tetherRightLabel == "집 · 12분" && tether.leftContentWidth == 14 + 6 + 3,
                     "plan_tetherWhileIdle_bothWings")
        let tetherWhileWorking = plan { $0.tetherPlace = "집"; $0.claudeActive = true; $0.claudeTool = bash }
        precondition(!tetherWhileWorking.showsTetherWings && tetherWhileWorking.showsTetherIcon, "plan_tetherWhileWorking_icon")
        let battery = plan { $0.lowBattery = true }
        precondition(battery.showsBatteryWings && battery.leftContentWidth == 20 && battery.rightWingWidth == 20, "plan_lowBatteryWhileIdle_bothWings")
        let batteryWithMedia = plan { $0.lowBattery = true; $0.mediaShowing = true }
        precondition(!batteryWithMedia.showsBatteryWings && batteryWithMedia.rightWingWidth == 30 + 30 + 6,
                     "plan_lowBatteryWithMedia_badgeOnly")
        // 오른쪽만 찬 상태(Locked)도 에이전트가 조용한 것이 아니다.
        precondition(!plan { $0.mediaShowing = true; $0.keyboardLocked = true }.showsMediaWings, "plan_mediaWhileLocked_noWings")
        precondition(!plan { $0.tetherPlace = "집"; $0.keyboardLocked = true }.showsTetherWings, "plan_tetherWhileLocked_icon")
        precondition(!plan { $0.lowBattery = true; $0.keyboardLocked = true }.showsBatteryWings, "plan_lowBatteryWhileLocked_badgeOnly")
        // 테더링이 음악·배터리보다 먼저 두 날개를 차지한다.
        let tetherAndMedia = plan { $0.tetherPlace = "집"; $0.mediaShowing = true }
        precondition(tetherAndMedia.showsTetherWings && !tetherAndMedia.showsMediaWings, "plan_tetherWithMedia_tetherWings")
        let tetherAndBattery = plan { $0.tetherPlace = "집"; $0.lowBattery = true }
        precondition(tetherAndBattery.showsTetherWings && !tetherAndBattery.showsBatteryWings, "plan_tetherWithLowBattery_tetherWings")
        // Codex가 작업하는 동안 Claude가 물으면 Codex는 왼쪽에 남고 질문은 오른쪽에 간다.
        let claudeAsks = plan {
            $0.codexActive = true; $0.codexRealActivity = true; $0.codexTool = .init(name: "exec", isRunning: true)
            $0.codexToolRunningNow = true; $0.claudeQuestionWait = true
        }
        precondition(claudeAsks.sourceLabel == "exec" && !claudeAsks.showsQuestionWaitOnLeft && claudeAsks.showsQuestionOnRight,
                     "plan_claudeAsksWhileCodexWorks_codexStaysLeft")
        print("ClosedWingPlanChecks: all passed")
    }
}
