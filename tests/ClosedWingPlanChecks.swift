import AppKit

@main
struct ClosedWingPlanChecks {
    static func main() {
        // 글자 폭은 글자 수로 친다: 기대 폭을 손으로 셀 수 있다.
        let metrics = ClosedWingPlan.Metrics(
            elapsed: 40, doneCheckmark: 14,
            iconStack: { CGFloat(10 + 4 * ($0 - 1)) },
            mediaWing: 30, mediaMini: 12,
            batteryBadge: { $0 ? 30 : 20 }, batteryWingIcon: 20,
            tetheringLabel: "테더링",
            text: { text, _, _ in CGFloat(text.count) })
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
        let start = Date(timeIntervalSince1970: 1_000), codexStart = Date(timeIntervalSince1970: 2_000)

        let idle = plan()
        precondition(!idle.hasAnyContent && idle.totalWidth == 200, "plan_idle_noWings")

        // 일하는 에이전트는 왼쪽 아이콘과 오른쪽 시간뿐이다: 폭은 시간이 흘러도, 무슨 도구를 쓰든 같다.
        let working = plan { $0.claudeActive = true; $0.claudeRealActivity = true; $0.claudeStart = start; $0.claudeWorking = 1 }
        precondition(working.showLeftWing && working.showsClaudeIcon && working.leftWingWidth == 10 && working.leftTime == nil,
                     "plan_claudeWorks_iconAlone")
        precondition(working.rightTime == start && working.agentRightWingWidth == 40 && working.totalWidth == 200 + 2 * 48,
                     "plan_claudeWorks_timeOnRight")
        precondition(plan { $0.claudeActive = true; $0.claudeStart = start; $0.claudeWorking = 3 }.leftWingWidth == 18,
                     "plan_threeSessions_stackedIcons")
        // 끝난 직후의 유예에는 시간이 없다: 아이콘만 남는다.
        let grace = plan { $0.claudeActive = true; $0.claudeWorking = 1 }
        precondition(grace.showsClaudeIcon && grace.agentRightWingWidth == 0 && grace.rightSlot == 0, "plan_grace_iconWithoutTime")
        let codexWorks = plan { $0.codexActive = true; $0.codexRealActivity = true; $0.codexStart = codexStart; $0.codexWorking = 1 }
        precondition(codexWorks.showsCodexIcon && !codexWorks.showsClaudeIcon && codexWorks.leftTime == nil && codexWorks.rightTime == codexStart,
                     "plan_codexWorks_sameLayout")
        // 방금 끝난 Codex 의 유예가 일하는 Claude 의 자리를 잡고 있지 않는다.
        let codexFading = plan { $0.codexActive = true; $0.claudeActive = true; $0.claudeRealActivity = true; $0.claudeStart = start }
        precondition(codexFading.showsClaudeIcon && !codexFading.showsCodexIcon && codexFading.rightTime == start,
                     "plan_codexGraceWhileClaudeWorks_claudeLeads")

        // Done은 두 날개를 차지하지만 사용자를 기다리는 것 위로 오지 않는다.
        let done = plan { $0.done = true }
        precondition(done.showsDone && done.leftWingWidth == 12 + 6 + 4 && done.agentRightWingWidth == 14, "plan_done_bothWings")
        let locked = plan { $0.done = true; $0.keyboardLocked = true }
        precondition(!locked.showsDone && locked.agentRightWingWidth == 6 + 18, "plan_keyboardLocked_beatsDone")
        let asking = plan { $0.done = true; $0.claudeQuestionWait = true }
        precondition(!asking.showsDone && asking.showsQuestionWaitOnLeft && asking.leftWingWidth == 12
                     && asking.showsQuestionOnRight && asking.agentRightWingWidth == 58, "plan_question_beatsDone")
        let permission = plan { $0.done = true; $0.permissionNeeded = true }
        precondition(!permission.showsDone && permission.agentRightWingWidth == 58, "plan_permission_beatsDone")

        // 둘 다 작업하면 Codex는 왼쪽, Claude는 오른쪽.
        let both = plan {
            $0.claudeActive = true; $0.claudeRealActivity = true; $0.claudeStart = start; $0.claudeWorking = 1
            $0.codexActive = true; $0.codexRealActivity = true; $0.codexStart = codexStart; $0.codexWorking = 1
        }
        precondition(both.isSimultaneousClaudeCodex && both.showsCodexIcon && !both.showsClaudeIcon && both.showsSimultaneousClaudeWing,
                     "plan_bothAgents_codexLeftClaudeRight")
        precondition(both.leftTime == codexStart && both.rightTime == start && both.leftWingWidth == 10 + 6 + 40
                     && both.agentRightWingWidth == 10 + 6 + 40, "plan_bothAgents_eachItsOwnTime")
        let codexAsks = plan {
            $0.claudeActive = true; $0.claudeRealActivity = true; $0.codexQuestionWait = true
        }
        precondition(codexAsks.showsCodexQuestionOnLeft && codexAsks.leftWingWidth == 58 && codexAsks.isCodexQuestionWait,
                     "plan_codexAsksWhileClaudeWorks_answerOnLeft")

        // 에이전트가 조용할 때만 음악·테더링·배터리가 두 날개를 차지한다.
        let media = plan { $0.mediaShowing = true }
        precondition(media.showsMediaWings && media.leftContentWidth == media.mediaArtSize && media.mediaWingWidth == 30,
                     "plan_mediaWhileIdle_bothWings")
        let mediaWhileWorking = plan { $0.mediaShowing = true; $0.claudeActive = true; $0.claudeStart = start }
        precondition(!mediaWhileWorking.showsMediaWings && !mediaWhileWorking.showsMediaMini, "plan_mediaWhileWorking_hidden")
        precondition(plan { $0.mediaShowing = true; $0.mediaMiniWhileWorking = true; $0.claudeActive = true; $0.claudeStart = start }.showsMediaMini,
                     "plan_mediaMiniSetting_showsMiniWhileWorking")
        let tether = plan { $0.tetherPlace = "집"; $0.tetherConnected = "12분" }
        precondition(tether.showsTetherWings && tether.tetherRightLabel == "집 · 12분" && tether.leftContentWidth == 14 + 6 + 3,
                     "plan_tetherWhileIdle_bothWings")
        let tetherWhileWorking = plan { $0.tetherPlace = "집"; $0.claudeActive = true; $0.claudeStart = start }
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
            $0.codexActive = true; $0.codexRealActivity = true; $0.codexStart = codexStart; $0.codexWorking = 1; $0.claudeQuestionWait = true
        }
        precondition(claudeAsks.showsCodexIcon && claudeAsks.leftTime == codexStart && !claudeAsks.showsQuestionWaitOnLeft
                     && claudeAsks.showsQuestionOnRight && claudeAsks.agentRightWingWidth == 58, "plan_claudeAsksWhileCodexWorks_codexStaysLeft")
        print("ClosedWingPlanChecks: all passed")
    }
}
