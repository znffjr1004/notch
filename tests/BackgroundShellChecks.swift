import Foundation

// 백그라운드 셸 파서와 기다림 판정(업스트림 ac4f8cb·e8d17fa·f5b0a68). 줄 모양은 실제 transcript 그대로.
@main
struct BackgroundShellChecks {
    static func main() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let bash = ClaudeToolExecution(id: "tu1", toolName: "Bash", argument: "npm run build", startTime: t0)
        let monitor = ClaudeToolExecution(id: "tu2", toolName: "Monitor", argument: nil, startTime: t0)

        // started_backgroundedBash_takesTaskIdAndOutputFile
        let fromText = ClaudeBackgroundShells.started(by: ["backgroundTaskId": "bx1"], tool: bash,
            resultText: "Command running in background with ID: bx1. Output is being written to: /private/tmp/claude-501/p/tasks/bx1.output.", at: t0)
        precondition(fromText?.id == "bx1" && fromText?.isMonitor == false && fromText?.startTime == t0
                     && fromText?.outputFile == "/private/tmp/claude-501/p/tasks/bx1.output",
                     "started_backgroundedBash_takesTaskIdAndOutputFile")
        let fromField = ClaudeBackgroundShells.started(by: ["backgroundTaskId": "bx2", "backgroundOutputPath": "/x/tasks/bx2.output"],
                                                       tool: bash, resultText: "Output is being written to: /y/tasks/other.output", at: t0)
        precondition(fromField?.outputFile == "/x/tasks/bx2.output", "started_outputPathField_winsOverText")
        let noFile = ClaudeBackgroundShells.started(by: ["backgroundTaskId": "bx3"], tool: bash, resultText: "written to: /z/log.txt", at: t0)
        precondition(noFile?.id == "bx3" && noFile?.outputFile == nil, "started_noOutputLine_hasNoFile")
        precondition(ClaudeBackgroundShells.started(by: ["stdout": "hi"], tool: bash, resultText: "hi", at: t0) == nil,
                     "started_plainResult_isNoShell")

        // started_monitor_needsMonitorTool
        let watch = ClaudeBackgroundShells.started(by: ["taskId": "m1", "timeoutMs": 1_800_000, "persistent": false],
                                                   tool: monitor, resultText: nil, at: t0)
        precondition(watch?.id == "m1" && watch?.isMonitor == true && watch?.outputFile == nil, "started_monitor_isMonitor")
        precondition(ClaudeBackgroundShells.started(by: ["taskId": "m1", "timeoutMs": 1_800_000], tool: bash, resultText: nil, at: t0) == nil,
                     "started_taskIdFromOtherTool_isNoShell")
        precondition(watch?.asTool.toolName == "Monitor" && fromText?.asTool.toolName == "Shell"
                     && fromText?.asTool.startTime == t0 && fromText?.asTool.isRunning == true, "asTool_labelsAndStart")

        // stopped_taskStopResult_givesId
        precondition(ClaudeBackgroundShells.stopped(by: ["message": "Successfully stopped task: bx2 (sleep 9)", "task_id": "bx2"]) == "bx2",
                     "stopped_taskStopResult_givesId")
        precondition(ClaudeBackgroundShells.stopped(by: ["message": "No task found", "task_id": "bx2"]) == nil, "stopped_otherMessage_nil")

        // notices_threeShapes_sameBlock
        let block = "<task-notification>\n<task-id>bx1</task-id>\n<tool-use-id>tu1</tool-use-id>\n<status>completed</status>\n<summary>Background command \"build\" completed (exit code 0)</summary>\n</task-notification>"
        let shapes: [[String: Any]] = [
            ["type": "queue-operation", "operation": "enqueue", "content": block],
            ["type": "attachment", "attachment": ["type": "queued_command", "prompt": block]],
            ["type": "user", "message": ["role": "user", "content": block]],
        ]
        for json in shapes {
            let text = ClaudeBackgroundShells.notificationText(in: json)
            precondition(text.map(ClaudeBackgroundShells.notices(in:)) == [.init(taskId: "bx1", status: "completed", event: nil)],
                         "notices_threeShapes_sameBlock: \(json["type"]!)")
        }
        precondition(ClaudeBackgroundShells.notificationText(in: ["type": "user", "message": ["role": "user", "content": "그냥 질문"]]) == nil,
                     "notificationText_plainPrompt_nil")
        precondition(ClaudeBackgroundShells.notificationText(in: ["type": "assistant", "message": ["content": block]]) == nil,
                     "notificationText_assistantLine_nil")

        // notices_monitorExpiry_isEnd · 일반 이벤트는 끝이 아니다
        let event = "<task-notification>\n<task-id>m1</task-id>\n<event>first\n\n  ok 42  </event>\n</task-notification>"
        precondition(ClaudeBackgroundShells.notices(in: event) == [.init(taskId: "m1", status: nil, event: "ok 42")], "notices_monitorEvent_noStatus")
        let expiry = "<task-notification>\n<task-id>m1</task-id>\n<event>[Monitor expired after 30m with 6 events delivered. Re-arm it if you still need it.]</event>\n</task-notification>"
        precondition(ClaudeBackgroundShells.notices(in: expiry).first?.status == "expired", "notices_monitorExpiry_isEnd")
        precondition(ClaudeBackgroundShells.notices(in: block + "\n" + event).map(\.taskId) == ["bx1", "m1"], "notices_twoBlocks_both")
        precondition(ClaudeBackgroundShells.notices(in: "<task-notification><summary>Stop hook feedback</summary></task-notification>").isEmpty,
                     "notices_noTaskId_skipped")

        // abandoned_listsIds
        let leftover = "2 background shell command tasks didn't finish before the previous session ended. Task ids: b1, b2."
        precondition(ClaudeBackgroundShells.abandoned(in: leftover) == ["b1", "b2"], "abandoned_listsIds")
        precondition(ClaudeBackgroundShells.notificationText(in: ["type": "user", "message": ["content": leftover]]) == leftover,
                     "notificationText_abandonedNotice")
        precondition(ClaudeBackgroundShells.abandoned(in: block).isEmpty, "abandoned_otherText_empty")

        // releasesWait_*
        let quiet = ClaudeBackgroundShell(id: "q", isMonitor: false, startTime: t0, outputFile: nil)
        var chatty = quiet
        let wait = ClaudeBackgroundShells.releasesWait
        precondition(!wait(t0, [quiet], t0.addingTimeInterval(599), ClaudeBackgroundShells.standardLimits)
                     && wait(t0, [quiet], t0.addingTimeInterval(600), ClaudeBackgroundShells.standardLimits), "releasesWait_quiet600")
        chatty.lastOutput = t0.addingTimeInterval(1790)
        precondition(!wait(t0, [chatty], t0.addingTimeInterval(1799), ClaudeBackgroundShells.standardLimits)
                     && wait(t0, [chatty], t0.addingTimeInterval(1800), ClaudeBackgroundShells.standardLimits), "releasesWait_total1800")
        precondition(wait(t0, [], t0, ClaudeBackgroundShells.standardLimits), "releasesWait_noShell_releases")
        let custom = ClaudeBackgroundShells.WaitLimits(quiet: nil, total: 2700)
        precondition(!wait(t0, [quiet], t0.addingTimeInterval(2699), custom) && wait(t0, [quiet], t0.addingTimeInterval(2700), custom),
                     "releasesWait_custom45")
        precondition(!wait(t0, [quiet], t0.addingTimeInterval(86_400), .init(quiet: nil, total: nil)), "releasesWait_untilEnd_holds")
        if UserDefaults.standard.object(forKey: ShellWaitTime.modeKey) == nil {
            precondition(ShellWaitTime.limits == ClaudeBackgroundShells.standardLimits, "shellWaitTime_unset_isStandard")
        }
        // 등록 도메인(메모리에만 있음)으로 설정값을 흉내 낸다: 디스크의 설정에는 쓰지 않는다.
        UserDefaults.standard.register(defaults: [ShellWaitTime.modeKey: "custom", ShellWaitTime.minutesKey: 45])
        precondition(ShellWaitTime.limits == .init(quiet: nil, total: 2700), "shellWaitTime_custom_isTotalMinutes")
        UserDefaults.standard.register(defaults: [ShellWaitTime.modeKey: "custom", ShellWaitTime.minutesKey: 999])
        precondition(ShellWaitTime.limits == .init(quiet: nil, total: 14_400), "shellWaitTime_customOutOfRange_isClamped")
        UserDefaults.standard.register(defaults: [ShellWaitTime.modeKey: "custom", ShellWaitTime.minutesKey: 0])
        precondition(ShellWaitTime.limits == .init(quiet: nil, total: 60), "shellWaitTime_customBelowRange_isClamped")
        UserDefaults.standard.register(defaults: [ShellWaitTime.modeKey: "untilEnd"])
        precondition(ShellWaitTime.limits == .init(quiet: nil, total: nil), "shellWaitTime_untilEnd_hasNoLimit")
        UserDefaults.standard.register(defaults: [ShellWaitTime.modeKey: "standard"])
        precondition(ShellWaitTime.limits == ClaudeBackgroundShells.standardLimits, "shellWaitTime_standard_isStandard")

        // waitOnShells: 같은 기다림은 시계를 유지하고, 끝난 셸의 기다림은 새로 시작한다.
        var state = ClaudeCodeState()
        precondition(!state.waitOnShells(at: t0) && state.shellWaitSince == nil && !state.isActive, "waitOnShells_none_noWait")
        state.backgroundShells = [quiet]
        precondition(state.waitOnShells(at: t0.addingTimeInterval(5)) && state.shellWaitSince == t0.addingTimeInterval(5) && state.isActive,
                     "waitOnShells_starts")
        precondition(state.waitOnShells(at: t0.addingTimeInterval(65)) && state.shellWaitSince == t0.addingTimeInterval(5),
                     "waitOnShells_sameShells_keepsClock")
        state.backgroundShells = [ClaudeBackgroundShell(id: "n", isMonitor: false, startTime: t0.addingTimeInterval(100), outputFile: nil)]
        precondition(state.waitOnShells(at: t0.addingTimeInterval(110)) && state.shellWaitSince == t0.addingTimeInterval(110),
                     "waitOnShells_newShellsAfterOldEnded_restarts")
        state.backgroundShells[0].holdsDone = false
        precondition(!state.waitOnShells(at: t0.addingTimeInterval(120)) && state.shellWaitSince == nil, "waitOnShells_released_noWait")

        print("BackgroundShellChecks: all passed")
    }
}
