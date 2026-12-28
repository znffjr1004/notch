import Foundation

@main
struct ActivityEventsChecks {
    static func main() async {
        results()
        await claude()
        await codex()
        await pieces()
        await history()
        print("ActivityEventsChecks passed")
    }

    static func results() {
        func check(_ command: String, _ output: String, failed: Bool = false) -> CheckResult? { CheckResult(command: command, output: output, failed: failed) }
        func counts(_ command: String, _ output: String) -> [Int?] { check(command, output).map { [$0.passed, $0.failed] } ?? [] }
        precondition(counts("npm test", "Tests:       1 failed, 14 passed, 15 total\nTime: 2 s") == [14, 1])
        precondition(counts("npx vitest run", " Test Files  2 passed (2)\n      Tests  12 passed (12)\n") == [12, 0])
        precondition(counts("pytest -q | tail -3", "FAILED a.py::b\n1 failed, 12 passed in 0.31s") == [12, 1])
        precondition(counts("pytest", "============ 9 passed in 1.02s ============") == [9, 0])
        precondition(counts("cargo test", "test result: ok. 7 passed; 0 failed; 0 ignored") == [7, 0])
        precondition(counts("swift test", "\t Executed 20 tests, with 2 failures (0 unexpected) in 0.1 (0.2) seconds") == [18, 2])
        let build = check("xcodebuild -scheme A build 2>&1 | grep BUILD", "** BUILD FAILED **")
        precondition(build?.isTest == false && build?.ok == false, "its own words, though the pipe went well")
        precondition(check("xcodebuild -scheme A build | tail -1", "note: done") == nil, "a pipe hides the exit code: nothing is known")
        precondition(check("npm run build", "", failed: true)?.ok == false && check("npm run build 2>&1", "")?.ok == true, "alone, its exit code says it")
        precondition(check("cat build.log", "** BUILD SUCCEEDED **") == nil && check("git commit -m 'fix'", "") == nil, "another command's text is no build")
        precondition(check("xcodebuild -list", "Schemes:") == nil && check("npm install", "") == nil)
    }

    static func write(_ lines: [[String: Any]], to file: URL) {
        let data = lines.map { try! JSONSerialization.data(withJSONObject: $0) + Data("\n".utf8) }.reduce(Data(), +)
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(data)
        } else { try! data.write(to: file) }
    }

    static var tick = 0
    static func stamp() -> String {
        tick += 1
        let format = ISO8601DateFormatter()
        return format.string(from: Date(timeIntervalSinceNow: Double(tick) - 3600))
    }
    static func at(_ date: Date, _ line: [String: Any]) -> [String: Any] {
        line.merging(["timestamp": ISO8601DateFormatter().string(from: date)]) { $1 }
    }
    static func user(_ text: String, _ more: [String: Any] = [:]) -> [String: Any] {
        ["type": "user", "timestamp": stamp(), "message": ["role": "user", "content": text]].merging(more) { $1 }
    }
    static func says(_ blocks: [[String: Any]], stop: String? = nil, id: String = UUID().uuidString, _ more: [String: Any] = [:]) -> [String: Any] {
        var message: [String: Any] = ["role": "assistant", "id": id, "content": blocks]
        message["stop_reason"] = stop
        return ["type": "assistant", "timestamp": stamp(), "message": message].merging(more) { $1 }
    }
    static func text(_ words: String) -> [String: Any] { ["type": "text", "text": words] }
    static func bash(_ id: String, _ command: String) -> [String: Any] { says([["type": "tool_use", "id": id, "name": "Bash", "input": ["command": command]]]) }
    static func result(_ id: String, _ output: String, error: Bool = false, _ facts: [String: Any] = ["stdout": ""]) -> [String: Any] {
        ["type": "user", "timestamp": stamp(), "toolUseResult": facts,
         "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": output, "is_error": error]]]]
    }

    static func claude() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let events = ActivityEvents()
        func read() async -> [SessionEvent] {
            await events.read([.init(id: "claude:a", agent: .claude, title: "orbit", file: file)]).events.reversed()
        }
        write([user("고쳐 줘\n자세히"), bash("1", "ls -la"), result("1", "a"), bash("2", "npm test"), result("2", "Tests: 2 failed, 3 passed, 5 total", error: false),
               bash("3", "npm test"), result("3", "Tests: 5 passed, 5 total"), user("하나 더"),
               says([["type": "tool_use", "id": "q", "name": "AskUserQuestion", "input": ["questions": [["question": "어디에?", "options": []]]]]]),
               says([text("# 끝났어요\n설명")], stop: "end_turn", id: "m1"), says([text("# 끝났어요\n설명")], stop: "end_turn", id: "m1")], to: file)
        var all = await read()
        precondition(all.map(\.kind) == [.started, .test, .asked, .finished], "\(all.map(\.kind))")
        precondition(all[0].text == "고쳐 줘" && all[1].passed == 5 && all[1].failed == 0 && all[2].text == "어디에?" && all[3].text == "끝났어요")
        let ids = all.map(\.id)

        write([says([text("셸도 끝났어요")], stop: "end_turn", id: "m2"), user("이걸 봐 줘"),
               bash("4", "npm run build"), result("4", "started", ["backgroundTaskId": "b1"]),
               bash("5", "npm run build"), result("5", "The user doesn't want to proceed", error: true), user("[Request interrupted by user]"),
               user("다시"), says([text("API Error: 529 overloaded")], stop: "stop_sequence", ["isApiErrorMessage": true]),
               user("<task-notification>x"), user("meta", ["isMeta": true]), says([text("hidden")], stop: "end_turn", ["isSidechain": true])], to: file)
        all = await read()
        precondition(Array(all.map(\.id).prefix(3)) == Array(ids.prefix(3)), "read on, not again")
        precondition(all.map(\.kind) == [.started, .test, .asked, .finished, .started, .stopped, .started, .failed], "\(all.map(\.kind))")
        precondition(all[3].text == "셸도 끝났어요" && all[4].text == "이걸 봐 줘" && all[7].text == "API Error: 529 overloaded")
        precondition(Set(all.map(\.id)).count == all.count)

        // Written anew: nothing of the old one stays.
        try! FileManager.default.removeItem(at: file)
        write([user("새로")], to: file)
        all = await read()
        precondition(all.map(\.text) == ["새로"])
    }

    static func codex() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        func event(_ payload: [String: Any]) -> [String: Any] { ["type": "event_msg", "timestamp": stamp(), "payload": payload] }
        func prompt(_ text: String) -> [String: Any] {
            ["type": "response_item", "timestamp": stamp(), "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]]]
        }
        func ran(_ command: String, _ output: String, _ code: Int) -> [String: Any] {
            event(["type": "item_completed", "item": ["type": "CommandExecution", "command": ["/bin/zsh", "-lc", command], "aggregated_output": output, "exit_code": code]])
        }
        write([prompt("<environment_context>x"), prompt("테스트 돌려"), ran("cargo test", "test result: FAILED. 3 passed; 1 failed; 0 ignored", 101), ran("ls", "", 0),
               event(["type": "task_complete", "last_agent_message": "하나 실패"]), prompt("다시"), event(["type": "turn_aborted"]),
               prompt("또"), event(["type": "task_complete", "error": ["message": "usage limit"]])], to: file)
        let all = await ActivityEvents().read([.init(id: "codex:a", agent: .codex, title: "atlas", file: file)]).events.reversed().map { $0 }
        precondition(all.map(\.kind) == [.started, .test, .finished, .started, .stopped, .started, .failed], "\(all.map(\.kind))")
        precondition(all[1].ok == false && all[1].failed == 1 && all[2].text == "하나 실패" && all[6].text == "usage limit")
    }

    /// A file is read in pieces of 1 MB: a line may lie across them, or be longer than one.
    static func pieces() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        func bytes(_ lines: [[String: Any]]) -> Data { lines.map { try! JSONSerialization.data(withJSONObject: $0) + Data("\n".utf8) }.reduce(Data(), +) }
        func append(_ data: Data) {
            let handle = try! FileHandle(forWritingTo: file)
            handle.seekToEndOfFile()
            handle.write(data)
            try! handle.close()
        }
        func turn(_ name: String) -> [[String: Any]] { [user(name), says([text(name + " 끝")], stop: "end_turn")] }
        func filler(_ count: Int) -> [String: Any] { ["type": "progress", "x": String(repeating: "가", count: count)] }
        let events = ActivityEvents()
        func reading() async -> ActivityEvents.Reading { await events.read([.init(id: "claude:b", agent: .claude, title: "orbit", file: file)]) }
        func texts() async -> [String?] { await reading().events.reversed().map(\.text) }

        write(turn("처음"), to: file)
        var expected: [String?] = ["처음", "처음 끝"]
        var found = await texts()
        precondition(found == expected)

        // Three pieces and more, Korean across every edge, one line of 4 MB in the middle.
        var added = Data()
        for number in 0..<60 {
            added += bytes(turn("한글 \(number)") + [filler(number == 30 ? 1_400_000 : 20_000 + number)])
            expected += ["한글 \(number)", "한글 \(number) 끝"]
        }
        // The last line stops inside a character.
        let last = bytes([user("잘린 줄")]), inside = last.range(of: Data("잘".utf8))!.lowerBound + 1
        append(added + last[..<inside])
        found = await texts()
        precondition(found == expected, "every turn once, the unfinished line left")
        append(last[inside...])
        expected.append("잘린 줄")
        found = await texts()
        precondition(found == expected, "the line whole, nothing again")

        // Emptied and written past where it was read to, the same file.
        let inode = try! FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as! UInt64
        let handle = try! FileHandle(forWritingTo: file)
        try! handle.truncate(atOffset: 0)
        handle.write(bytes(turn("새로") + [filler(2_500_000)] + turn("또")))
        try! handle.close()
        precondition(try! FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as! UInt64 == inode)
        found = await texts()
        precondition(found == ["새로", "새로 끝", "또", "또 끝"])

        // Met past 20 MB: its end, and from when; what is added then is read whole, however much.
        try! FileManager.default.removeItem(at: file)
        write(turn("오래된") + (0..<5).map { _ in filler(1_500_000) } + turn("가까운"), to: file)
        var end = await reading()
        precondition(end.events.reversed().map(\.text) == ["가까운", "가까운 끝"] && end.since["claude:b"]! > .distantPast)
        let since = end.since
        append(bytes(turn("추가") + (0..<5).map { _ in filler(1_500_000) } + turn("맨 끝")))
        end = await reading()
        precondition(end.events.reversed().map(\.text) == ["가까운", "가까운 끝", "추가", "추가 끝", "맨 끝", "맨 끝 끝"] && end.since == since)
    }

    /// 기록은 통계의 7일보다 길게, 한 달을 읽는다.
    static func history() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = folder.appendingPathComponent("one.jsonl"), two = folder.appendingPathComponent("two.jsonl")
        let now = Date(), filler: [String: Any] = ["type": "progress", "x": String(repeating: "x", count: 1_500_000)]
        func turn(_ name: String, daysAgo: Double, second: Double = 0) -> [[String: Any]] {
            let date = now.addingTimeInterval(-daysAgo * 86_400 + second)
            return [at(date, user(name)), at(date, says([text(name + " 끝")], stop: "end_turn"))]
        }
        // The old ones lie before the last 20 MB, which is all that `/activity` reads.
        write(turn("너무 오래됨", daysAgo: 31) + turn("20일 전", daysAgo: 20) + (0..<15).map { _ in filler }
              + (0..<150).flatMap { turn("오늘 \($0)", daysAgo: 0.01, second: Double($0)) }, to: one)
        write(turn("다른 세션", daysAgo: 10), to: two)
        let sessions: [ActivityEvents.Session] = [.init(id: "claude:one", agent: .claude, title: "one", file: one),
                                                  .init(id: "claude:two", agent: .claude, title: "two", file: two)]
        let events = ActivityEvents()
        let recent = await events.read(sessions, now: now)
        precondition(recent.events.count == 300 && recent.since["claude:one"]! > .distantPast, "\(recent.events.count)")
        let all = await events.read(sessions, history: true, now: now)
        precondition(all.events.count == 304 && all.since["claude:one"] == .distantPast, "read anew from its start: \(all.events.count)")
        precondition(Set(all.events.map(\.id)).count == 304 && all.events.suffix(2).allSatisfy { $0.text?.hasPrefix("20일 전") == true })
        let again = await events.read(sessions, now: now)
        precondition(again.events.count == 300, "`/activity` keeps to its 7 days")
        // One endless conversation: what it had to let go is told.
        var turns = ActivityTurns()
        for number in 0..<6_000 {
            turns.prompt("a", at: now.addingTimeInterval(Double(number)))
            turns.ended(.finished, "b", at: now.addingTimeInterval(Double(number) + 0.5))
        }
        precondition(turns.events.count < 12_000 && turns.since == turns.events[0].at)
    }
}
