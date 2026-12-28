import Foundation

@main
struct SessionArchiveChecks {
    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try checkResumeFolder(home)
        await checkActivityLog()
        await checkResumePlace()
        let now = Date(), format = ISO8601DateFormatter()
        func write(_ path: String, daysAgo: Double, _ lines: [[String: Any]]) throws {
            let file = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try lines.map { try JSONSerialization.data(withJSONObject: $0, options: .withoutEscapingSlashes) + Data("\n".utf8) }.reduce(Data(), +).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: file.path)
        }
        func turn(_ name: String, daysAgo: Double) -> [[String: Any]] {
            let at = format.string(from: now.addingTimeInterval(-daysAgo * 86_400))
            return [["type": "user", "timestamp": at, "cwd": "/w/my_app", "message": ["role": "user", "content": name]],
                    ["type": "assistant", "timestamp": at, "message": ["role": "assistant", "stop_reason": "end_turn",
                                                                       "content": [["type": "text", "text": name + " 끝"]]]]]
        }
        let filler: [String: Any] = ["type": "progress", "x": String(repeating: "x", count: 300_000)]
        // `AgentActivityLog` 가 남기는 60개보다 많이.
        for number in 0..<100 {
            try write(".claude/projects/-w-my-app/c\(number).jsonl", daysAgo: 10, turn("일 \(number)", daysAgo: 10))
        }
        try write(".claude/projects/-w-my-app/long.jsonl", daysAgo: 5,
                  turn("처음", daysAgo: 8) + [filler] + turn("마지막", daysAgo: 5) + [["type": "ai-title", "aiTitle": "긴 대화"]])
        try write(".claude/projects/-w-my-app/old.jsonl", daysAgo: 40, turn("오래됨", daysAgo: 40))
        try write(".claude/projects/-w-my-app/agent-x.jsonl", daysAgo: 1, turn("하위", daysAgo: 1))
        func meta(_ id: String, _ source: Any) -> [String: Any] {
            ["type": "session_meta", "timestamp": "2026-12-20T00:00:00.000Z", "payload": ["id": id, "cwd": "/w/tool", "source": source]]
        }
        try write(".codex/sessions/2026/12/20/rollout-a.jsonl", daysAgo: 5, [meta("thread", "cli")])
        try write(".codex/sessions/2026/12/20/rollout-b.jsonl", daysAgo: 5, [meta("child", ["subagent": "x"])])
        // 헤드리스 실행은 세션 목록에서처럼 빠지고, 데스크톱 앱의 것은 그 앱이 연다.
        func entrypoint(_ name: String) -> [[String: Any]] { [["type": "user", "cwd": "/w/my_app", "entrypoint": name]] }
        try write(".claude/projects/-w-my-app/headless.jsonl", daysAgo: 5, entrypoint("sdk-cli"))
        try write(".claude/projects/-w-my-app/desktop.jsonl", daysAgo: 5, entrypoint("claude-desktop"))

        let archive = SessionArchive(), monthAgo = now.addingTimeInterval(-ActivityEvents.historyKept)
        let found = await archive.entries([.claude, .codex], since: monthAgo, home: home)
        precondition(found.count == 103, "a month, no subagent, no headless run, nothing older: \(found.count)")
        let long = found.first { $0.id == "claude:long" }
        precondition(long?.title == "긴 대화" && long?.folder == "/w/my_app" && long?.conversation == "long" && long?.inApp == false, "its own name and folder")
        precondition(found.contains { $0.id == "codex:thread" && $0.folder == "/w/tool" })
        let claudeOnly = await archive.entries([.claude], since: monthAgo, home: home)
        precondition(claudeOnly.count == 102 && claudeOnly.contains { $0.id == "claude:desktop" && $0.inApp }, "the desktop app's own")
        let cleared = await archive.entries([.claude], since: now.addingTimeInterval(-6 * 86_400), home: home)
        precondition(Set(cleared.map(\.id)) == ["claude:long", "claude:desktop"], "only what was written since")

        let sessions = claudeOnly.map {
            ActivityEvents.Session(id: $0.id, agent: .claude, title: $0.title ?? "", file: $0.file, endOnly: true)
        }
        let events = ActivityEvents()
        let all = await events.read(sessions, history: true, now: now)
        precondition(all.events.count == 202, "\(all.events.count)")
        precondition(!all.events.contains { $0.text == "처음" } && all.since["claude:long"]! > .distantPast, "only its end")
        let whole = await events.read([.init(id: "claude:long", agent: .claude, title: "", file: long!.file)], history: true, now: now)
        precondition(whole.events.count == 4 && whole.since["claude:long"] == .distantPast, "asked for whole, it is read from its start")
        print("SessionArchiveChecks passed")
    }

    /// 끝난 대화는 폴더를 알고, 그 폴더가 이 Mac 에 있을 때만 터미널에서 이어진다.
    static func checkResumeFolder(_ home: URL) throws {
        let project = home.appendingPathComponent("two words").path
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        func transcript(_ name: String, _ line: String) throws -> URL {
            let file = home.appendingPathComponent(name)
            try Data((line + "\n").utf8).write(to: file)
            return file
        }
        let claude = try transcript("claude.jsonl", #"{"type":"user","cwd":"\#(project)"}"#)
        let codex = try transcript("codex.jsonl", #"{"type":"session_meta","payload":{"id":"a","cwd":"\#(project)"}}"#)
        let gone = try transcript("gone.jsonl", #"{"type":"user","cwd":"\#(project)/gone"}"#)
        precondition(SessionArchive.resumeFolder(claude) == project && SessionArchive.resumeFolder(codex) == project, "its transcript's folder")
        precondition(SessionArchive.resumeFolder(gone) == nil && SessionArchive.resumeFolder(home.appendingPathComponent("none.jsonl")) == nil,
                     "no folder, or no transcript")
        // SSH 호스트의 기록이 여기 복사돼 있다: 같은 경로가 이 Mac 에 있어도 스레드는 그 호스트에만 있다.
        let mirrored = CodexSession.remoteMirrorRoot.appendingPathComponent("host/rollout.jsonl")
        precondition(CodexSession.remoteHost(of: mirrored) != nil && SessionArchive.resumeFolder(mirrored) == nil, "an SSH host's never opens here")
    }

    @MainActor static func checkActivityLog() {
        let suite = "clangnotch-checks-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 12))!
        var now = start
        func turn(_ session: String, _ seconds: Double?) -> CompletedTurn { CompletedTurn(sessionId: session, answer: "## 끝\n나머지", elapsed: seconds) }
        // 업스트림 앱이 남긴 Gemini 완료 하나가 나머지를 지우지 않는다.
        defaults.set(Data(#"[{"agent":"gemini"},{"id":"0B7B8A52-6F0E-4B52-9A57-6D1C2F3E4A5B","agent":"codex","sessionId":"old","title":"t","inApp":false,"finished":0}]"#.utf8),
                     forKey: "agentActivityFinishes")
        let log = AgentActivityLog(defaults: defaults, now: { now })
        precondition(log.finishes.map(\.sessionKey) == ["codex:old"], "log_unknownAgent_skipped")
        // 같은 세션은 하루에 한 번 세고 시간은 더한다. 완료는 마지막 것만 맨 앞에 남는다.
        log.record(turn("a", 60), agent: .claude, conversationId: "talk", title: "1", inApp: false, transcript: nil)
        log.record(turn("b", nil), agent: .codex, conversationId: nil, title: "2", inApp: false, transcript: nil)
        log.record(turn("a", 30), agent: .claude, conversationId: "talk", title: "3", inApp: true, transcript: URL(fileURLWithPath: "/t.jsonl"))
        precondition(log.days == [.init(date: "2026-12-01", sessions: ["claude:talk", "codex:b"], seconds: 90)], "log_sameSession_countedOnce \(log.days)")
        precondition(log.finishes.map(\.title) == ["3", "2", "t"] && log.finishes[0].headline == "끝" && log.finishes[0].transcript == "/t.jsonl", "log_sameSession_lastFinishFirst")
        let again = AgentActivityLog(defaults: defaults, now: { now })
        precondition(again.days == log.days && again.finishes == log.finishes, "log_readBack_same")
        // 이레째까지 남고 여드레째에 빠진다.
        now = Calendar.current.date(byAdding: .day, value: 6, to: start)!
        log.record(turn("c", 1), agent: .claude, conversationId: nil, title: "4", inApp: false, transcript: nil)
        precondition(log.days.map(\.date) == ["2026-12-01", "2026-12-07"], "log_seventhDay_kept \(log.days)")
        now = Calendar.current.date(byAdding: .day, value: 7, to: start)!
        for number in 0..<70 { log.record(turn("n\(number)", 1), agent: .codex, conversationId: nil, title: "n", inApp: false, transcript: nil) }
        precondition(log.days.map(\.date) == ["2026-12-07", "2026-12-08"], "log_eighthDay_dropped \(log.days)")
        precondition(log.finishes.count == 60 && log.finishes[0].sessionId == "n69", "log_finishes_newest60")
    }

    @MainActor static func checkResumePlace() async {
        let file = URL(fileURLWithPath: "/p/talk.jsonl")
        let entry = SessionArchive.Entry(agent: .claude, conversation: "talk", title: nil, folder: "/w", file: file, inApp: false)
        func finish(_ conversation: String?, inApp: Bool, _ transcript: String?) -> AgentActivityLog.Finish {
            .init(agent: .codex, sessionId: "row", conversationId: conversation, title: "", inApp: inApp, headline: nil, finished: Date(), transcript: transcript)
        }
        precondition(ResumePlace(entry: nil, finish: nil) == nil, "place_unknown_nil")
        let found = ResumePlace(entry: entry, finish: finish("other", inApp: true, "/other.jsonl"))!
        precondition(found.agent == .claude && found.conversation == "talk" && found.transcript == file && found.inApp, "place_fileFirst_appFromFinish")
        precondition(ResumePlace(entry: entry, finish: nil)?.inApp == false, "place_fileOnly")
        let remote = ResumePlace(entry: nil, finish: finish(nil, inApp: false, nil))!
        precondition(remote.conversation == "row" && remote.transcript == nil, "place_finishOnly_sessionId")
        let seen = ResumePlace(entry: nil, finish: finish("talk", inApp: false, "/f.jsonl"))!
        precondition(seen.conversation == "talk" && seen.transcript?.path == "/f.jsonl", "place_finishOnly_itsFile")

        /// 할 수 있는 것이 `can` 뿐일 때 거친 순서와 결과.
        func went(_ place: ResumePlace, can: Set<String>) async -> [String] {
            var steps: [String] = []
            func step(_ name: String) -> Bool { steps.append(name); return can.contains(name) }
            let opened = await place.open(.init(inApp: { step("app") }, folder: { _ in await MainActor.run { step("folder") ? "/w" : nil } },
                                                held: { step("held " + $0) }, newTerminal: { step("new " + $0) }))
            return steps + [opened ? "opened" : "copy"]
        }
        let ended = ResumePlace(entry: entry, finish: nil)!, everything: Set = ["app", "folder", "held /w", "new /w"]
        var way = await went(found, can: everything)
        precondition(way == ["app", "opened"], "open_appSession_app \(way)")
        way = await went(found, can: ["folder", "new /w"])
        precondition(way == ["app", "folder", "held /w", "new /w", "opened"], "open_appSessionWithoutLink_terminal \(way)")
        way = await went(remote, can: everything)
        precondition(way == ["copy"], "open_ssh_copiesAndOpensNothing \(way)")
        way = await went(ended, can: ["held /w", "new /w"])
        precondition(way == ["folder", "copy"], "open_folderMissing_copies \(way)")
        way = await went(ended, can: everything)
        precondition(way == ["folder", "held /w", "opened"], "open_stillOpen_noSecondTerminal \(way)")
        way = await went(ended, can: ["folder", "new /w"])
        precondition(way == ["folder", "held /w", "new /w", "opened"], "open_ended_newTerminal \(way)")
        way = await went(ended, can: ["folder"])
        precondition(way == ["folder", "held /w", "new /w", "copy"], "open_noTerminal_copies \(way)")

        let link = URL(string: "claude://x")!
        precondition(HeldPlace(job: "6958c411", appLink: link, pid: 7) == .job("6958c411") && HeldPlace(job: "6958c411", appLink: nil, pid: nil) == .job("6958c411"), "held_job_first")
        precondition(HeldPlace(job: nil, appLink: link, pid: 7) == .app(link), "held_desktopApp")
        precondition(HeldPlace(job: nil, appLink: nil, pid: 7) == .terminal(pid: 7), "held_terminal")
        precondition(HeldPlace(job: nil, appLink: link, pid: nil) == nil, "held_nobody_nil")
    }
}
