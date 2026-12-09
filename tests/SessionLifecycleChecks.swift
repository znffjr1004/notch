import Foundation

@main
struct SessionLifecycleChecks {
    static func main() {
        func pid(_ entrypoint: String?, remote: Bool = false, _ pid: Int?, own: Int32 = 100) -> pid_t? {
            SessionTermination.pid(entrypoint: entrypoint, isRemote: remote, pid: pid, ownPid: own)
        }

        // pid_cliLocal_returnsPid
        precondition(pid("cli", 4242) == 4242, "A local terminal session's own process is signalled")
        // pid_orcaLocal_returnsPid
        precondition(pid("orca", 60383) == 60383, "A session in Orca's terminal is signalled")
        // pid_desktop_nil
        precondition(pid("claude-desktop", 5000) == nil, "The desktop app's sessions are left alone")
        // pid_vscode_nil
        precondition(pid("claude-vscode", 6000) == nil, "VS Code's sessions are left alone")
        // pid_sdkCli_nil
        precondition(pid("sdk-cli", 6100) == nil, "An SDK run is not a terminal session")
        // pid_noEntrypoint_nil
        precondition(pid(nil, 4243) == nil, "A record without an entrypoint is left alone")
        // pid_remote_nil
        precondition(pid("cli", remote: true, 7000) == nil, "An SSH host's session is left alone")
        // pid_noRecord_nil
        precondition(pid("cli", nil) == nil, "No record, no signal")
        // pid_zeroOneNegative_nil
        for bad in [0, 1, -1] {
            precondition(pid("cli", bad) == nil, "pid \(bad) would signal a process group, launchd or everything")
        }
        // pid_ownProcess_nil
        precondition(pid("cli", 100, own: 100) == nil, "The app never signals itself")
        // pid_overflow_nil
        precondition(pid("cli", Int(Int32.max) + 1) == nil, "A pid past Int32 is refused, not wrapped")

        func offers(_ entrypoint: ClaudeEntrypoint?, remote: Bool = false) -> Bool {
            SessionTermination.offersEnd(entrypoint: entrypoint, isRemote: remote)
        }
        // offersEnd_terminal_enabled
        precondition(offers(.terminal), "A plain terminal session offers End Session")
        // offersEnd_unknownOrca_enabled
        precondition(offers(.unknown), "An Orca session (read as .unknown) offers End Session")
        // offersEnd_desktop_disabled
        precondition(!offers(.desktop), "The desktop app's sessions don't offer it")
        // offersEnd_vscode_disabled
        precondition(!offers(.vscode), "VS Code's sessions don't offer it")
        // offersEnd_sdk_disabled
        precondition(!offers(.sdk), "SDK runs don't offer it")
        // offersEnd_ssh_disabled
        precondition(!offers(.ssh), "SSH sessions don't offer it")
        // offersEnd_noState_disabled
        precondition(!offers(nil), "A row with no state yet doesn't offer it")
        // offersEnd_remoteTerminal_disabled
        precondition(!offers(.terminal, remote: true), "A remote host's session doesn't offer it")

        func decide(_ alive: Bool?, _ seenLive: Bool, _ acknowledged: Bool) -> SessionRowRetention.Decision {
            SessionRowRetention.decide(alive: alive, seenLive: seenLive, acknowledged: acknowledged)
        }
        // decide_aliveUnacknowledged_keep
        precondition(decide(true, true, false) == .keep, "A running session's row stays, idle or not")
        // decide_aliveAcknowledged_keep
        precondition(decide(true, true, true) == .keep, "A running session stays even once seen")
        // decide_endedUnacknowledged_keep
        precondition(decide(false, true, false) == .keep, "An ended session stays until it is seen")
        // decide_endedAcknowledged_hide
        precondition(decide(false, true, true) == .hide, "An ended session leaves once seen")
        // decide_neverSeenLiveAcknowledged_usual
        precondition(decide(false, false, true) == .usual, "Seeing a never-registered session doesn't hide it")
        // decide_neverSeenLive_usual
        precondition(decide(false, false, false) == .usual, "A session never seen running keeps the usual rules")
        // decide_registryUnknown_usual
        precondition(decide(nil, true, false) == .usual, "No registry yet: the usual rules")
        // decide_registryUnknownAcknowledged_usual
        precondition(decide(nil, false, true) == .usual, "No registry yet: seeing a session doesn't hide it")
        // decide_unseen_keep: 끝난 턴을 안 봤으면 종료됐든, 레지스트리가 없든, 등록된 적 없든 남는다.
        for (alive, seenLive) in [(false, true), (nil, false), (false, false), (true, true)] as [(Bool?, Bool)] {
            precondition(SessionRowRetention.decide(alive: alive, seenLive: seenLive, acknowledged: false, unseen: true) == .keep,
                         "decide_unseen_keep \(String(describing: alive)) \(seenLive)")
        }

        let hiddenAt = Date(timeIntervalSince1970: 1000)
        func reveals(role: String? = "user", text: Bool = true, prompt: Bool = true,
                     hidden: Date? = hiddenAt, at line: Date = hiddenAt.addingTimeInterval(300)) -> Bool {
            SessionHiding.revealsHidden(role: role, contentIsText: text, isPrompt: prompt, hiddenAt: hidden, lineDate: line)
        }
        // reveals_promptAfterHide_true
        precondition(reveals(), "A prompt typed after hiding brings the session back")
        // reveals_toolResult_false
        precondition(!reveals(text: false), "A tool result mid-turn isn't a new prompt")
        // reveals_assistant_false
        precondition(!reveals(role: "assistant"), "The assistant's own lines don't bring it back")
        // reveals_replayedOldPrompt_false
        precondition(!reveals(at: hiddenAt.addingTimeInterval(-60)), "A prompt from before hiding doesn't count")
        // reveals_internalLine_false
        precondition(!reveals(prompt: false), "Slash commands and internal lines don't count")
        // reveals_notHidden_false
        precondition(!reveals(hidden: nil), "Nothing to reveal when the session isn't hidden")

        // 백그라운드 작업 id: 살아 있으면 레코드의 것, 정지했으면 남은 작업 폴더(대화 id 의 앞 8자).
        let conversation = "6958c411-22a3-4ae3-a0ba-da1482770a75"
        precondition(SessionTermination.backgroundJob(conversationId: conversation, isLive: true, liveJobId: "6958c411") { _ in false } == "6958c411",
                     "backgroundJob_liveWithJob_recordJob")
        precondition(SessionTermination.backgroundJob(conversationId: conversation, isLive: true, liveJobId: nil) { _ in true } == nil,
                     "backgroundJob_liveWithoutJob_nil")
        precondition(SessionTermination.backgroundJob(conversationId: conversation, isLive: false, liveJobId: nil) { $0 == "6958c411" } == "6958c411",
                     "backgroundJob_stoppedWithJobFolder_prefix")
        precondition(SessionTermination.backgroundJob(conversationId: conversation, isLive: false, liveJobId: nil) { _ in false } == nil,
                     "backgroundJob_stoppedWithoutJobFolder_nil")
        precondition(SessionTermination.backgroundJob(conversationId: conversation, isLive: true, liveJobId: "a;rm -rf ~") { _ in true } == nil,
                     "backgroundJob_unsafeJob_nil")
        precondition(SessionTermination.isJobId("work-APTS_1") && !SessionTermination.isJobId("") && !SessionTermination.isJobId("a b")
                     && !SessionTermination.isJobId("$(x)") && !SessionTermination.isJobId("가"), "isJobId_onlyPlainCharacters")

        // 백그라운드 세션 종료: 가짜 claude 가 정지에 성공하면 프로세스는 그대로(감독이 정지시킨다), 실패하거나 claude 가 없으면 SIGTERM.
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("stop-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        func fakeClaude(_ name: String, exit code: Int) -> String {
            let path = bin.appendingPathComponent(name).path
            try! Data("#!/bin/sh\n[ \"$1\" = stop ] && [ \"$2\" = 6958c411 ] && exit \(code)\nexit 9\n".utf8).write(to: URL(fileURLWithPath: path))
            try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
            return path
        }
        func stop(claude: String) -> Bool {
            let session = Process()
            session.executableURL = URL(fileURLWithPath: "/bin/sleep")
            session.arguments = ["30"]
            try! session.run()
            defer { if session.isRunning { session.terminate() } }
            let command = SessionTermination.stopCommand(claude: claude, job: "6958c411", pid: session.processIdentifier)!
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: command[0])
            shell.arguments = Array(command.dropFirst())
            try! shell.run()
            shell.waitUntilExit()
            for _ in 0..<50 where session.isRunning { usleep(20_000) }
            return session.isRunning
        }
        precondition(stop(claude: fakeClaude("ok", exit: 0)), "stopCommand_stopSucceeds_processKept")
        precondition(!stop(claude: fakeClaude("fails", exit: 1)), "stopCommand_stopFails_sigterm")
        precondition(!stop(claude: bin.appendingPathComponent("missing").path), "stopCommand_claudeMissing_sigterm")
        precondition(SessionTermination.stopCommand(claude: "/bin/true", job: "x; kill 1", pid: 123) == nil, "stopCommand_unsafeJob_nil")

        print("SessionLifecycleChecks: all passed")
    }
}
