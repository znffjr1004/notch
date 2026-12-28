import Foundation

/// 기록의 재료: 세션에서 일어난 일을 대화 파일에서 읽는다. 기록이나 통계를 보는 동안에만 읽고, 파일마다 전에 읽은
/// 곳부터 이어 읽는다. 도구 호출은 적지 않는다. 빌드와 테스트의 결과만, 한 턴에서 종류마다 마지막 것 하나.
/// (업스트림 `Core/Mobile/ActivityEvents.swift` 에서 Gemini, 휴대폰, 디스크 캐시를 뺀 것)
actor ActivityEvents {
    static let shared = ActivityEvents()

    struct Session: Sendable {
        let id: String
        let agent: ActivityAgent
        let title: String
        let file: URL
        /// 목록에서 빠진 지 오래된 세션: 끝부분만 읽는다.
        var endOnly = false
    }

    struct Reading: Sendable {
        var events: [SessionEvent] = []
        /// 세션마다 언제부터의 일이 모두 있는지.
        var since: [String: Date] = [:]
    }

    static let kept: TimeInterval = 7 * 86_400
    static let most = 200
    /// 기록이 거슬러 보는 기간.
    static let historyKept: TimeInterval = 30 * 86_400
    /// 처음 만난 파일에서 읽는 양.
    private static let firstRead: UInt64 = 20 << 20
    private static let historyRead: UInt64 = 256 << 20
    private static let endRead: UInt64 = 256 << 10
    /// 한 번에 메모리에 두는 양. 줄이 더 길면 그 줄만큼.
    private static let chunk: UInt64 = 1 << 20

    private var logs: [URL: Log] = [:]

    private struct Log {
        var reader: any ActivityReader
        var offset: UInt64 = 0
        /// `offset` 바로 앞의 바이트. 지금 다르면 그 자리에서 새로 쓰인 파일이다.
        var end = Data()
        /// 파일을 가리킨다: 새로 만들어진 파일은 처음부터 읽는다.
        var inode: UInt64
        /// 처음 읽은 양. 더 멀리 보려 하면, 앞을 잘라 읽은 파일은 다시 읽는다.
        var limit: UInt64
        var since: Date

        func reaches(_ other: UInt64) -> Bool { since == .distantPast || limit >= other }
    }

    /// Newest first. `history`: as far back as 기록 by day goes. `only`: one of `sessions`, the others' logs kept.
    func read(_ sessions: [Session], history: Bool = false, now: Date = Date()) -> Reading {
        var reading = Reading()
        let kept = history ? Self.historyKept : Self.kept
        for session in sessions {
            let limit = session.endOnly ? Self.endRead : history ? Self.historyRead : Self.firstRead
            guard let log = advance(session, kept: kept, limit: limit, now: now) else { continue }
            reading.since[session.id] = max(log.since, log.reader.since)
            reading.events += log.reader.events.filter { now.timeIntervalSince($0.at) < kept }.map {
                SessionEvent(id: "\(session.id)#\($0.id)", session: session.id, agent: session.agent, title: session.title,
                            kind: $0.kind, text: $0.text, ok: $0.check?.ok, passed: $0.check?.passed, failed: $0.check?.failed, at: $0.at)
            }
        }
        // 통계가 묻는 것은 최근 7일뿐이다: 기록이 읽은 나머지는 그대로 둔다.
        if history {
            let files = Set(sessions.map(\.file))
            logs = logs.filter { files.contains($0.key) }
        }
        reading.events.sort(by: Self.newer)
        return reading
    }

    static func newer(_ one: SessionEvent, _ other: SessionEvent) -> Bool {
        one.at == other.at ? one.id > other.id : one.at > other.at
    }

    private func advance(_ session: Session, kept: TimeInterval, limit: UInt64, now: Date) -> Log? {
        let file = session.file
        guard let facts = try? FileManager.default.attributesOfItem(atPath: file.path), let size = facts[.size] as? UInt64,
              let inode = facts[.systemFileNumber] as? UInt64, let changed = facts[.modificationDate] as? Date,
              now.timeIntervalSince(changed) < kept else { return nil }
        let known = logs[file].flatMap { $0.inode == inode && $0.offset <= size && $0.reaches(limit) ? $0 : nil }
        if let known, known.offset == size { return known }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var log: Log
        var cut = false
        if let known, Self.bytes(handle, before: known.offset) == known.end {
            log = known
        } else {
            let reader: any ActivityReader = session.agent == .claude ? ClaudeActivityReader() : CodexActivityReader()
            log = Log(reader: reader, inode: inode, limit: limit, since: .distantPast)
            cut = size > limit
            log.offset = cut ? size - limit : 0
        }
        let from = log.offset
        var first = cut
        log.offset = Self.lines(handle, from: from, to: size) { line in
            if first {
                first = false
                return
            }
            guard log.reader.wants(line), let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let at = (json["timestamp"] as? String).flatMap(ConversationLine.date) else { return }
            if cut, log.since == .distantPast { log.since = at }
            log.reader.read(json, at: at)
        }
        if cut, log.since == .distantPast { log.since = now }
        if log.offset > from {
            log.end = Self.bytes(handle, before: log.offset)
            logs[file] = log
        }
        return log
    }

    private static func bytes(_ handle: FileHandle, before end: UInt64) -> Data {
        let start = end - min(end, 256)
        guard (try? handle.seek(toOffset: start)) != nil else { return Data() }
        return (try? handle.read(upToCount: Int(end - start))) ?? Data()
    }

    /// 온전한 줄만 조각마다 넘기고, 덜 쓰인 줄이 시작하는 곳을 돌려준다.
    private static func lines(_ handle: FileHandle, from start: UInt64, to end: UInt64, _ body: (Data) -> Void) -> UInt64 {
        guard (try? handle.seek(toOffset: start)) != nil else { return start }
        var read = start, done = start, unfinished = Data()
        while read < end {
            let more = autoreleasepool { () -> Bool in
                guard let piece = try? handle.read(upToCount: Int(min(chunk, end - read))), !piece.isEmpty else { return false }
                read += UInt64(piece.count)
                guard let newline = piece.lastIndex(of: UInt8(ascii: "\n")) else {
                    unfinished.append(piece)
                    return true
                }
                let rest = piece[piece.index(after: newline)...]
                unfinished.append(piece[...newline])
                for line in unfinished.split(separator: UInt8(ascii: "\n")) { autoreleasepool { body(line) } }
                unfinished = Data(rest)
                done = read - UInt64(rest.count)
                return true
            }
            guard more else { break }
        }
        return done
    }

}

struct ActivityEvent: Equatable {
    let id: String
    let kind: SessionEvent.Kind
    var text: String?
    var check: CheckResult?
    var at: Date
}

protocol ActivityReader: Sendable {
    var events: [ActivityEvent] { get }
    /// 이때부터의 일은 `events` 에 모두 있다.
    var since: Date { get }
    /// 해석하기 전에 바이트만 보고 고른다.
    func wants(_ line: Data) -> Bool
    mutating func read(_ json: [String: Any], at: Date)
}

/// 세션의 턴을 일로 바꾼다: 시작하고, 질문을 받고, 한 가지로 끝난다.
struct ActivityTurns {
    private(set) var events: [ActivityEvent] = []
    private(set) var since = Date.distantPast
    private static let most = 10_000
    private var open = false
    private var count = 0

    private mutating func add(_ kind: SessionEvent.Kind, _ text: String?, _ check: CheckResult? = nil, at: Date) {
        count += 1
        events.append(ActivityEvent(id: "\(Int(at.timeIntervalSince1970 * 1000)).\(count)", kind: kind, text: text.flatMap(Self.line), check: check, at: at))
        if events.count > Self.most {
            events.removeFirst(Self.most / 2)
            since = events[0].at
        }
    }

    /// 사용자가 쓴 말. 일하는 동안 더 쓴 것은 새로 시작하는 것이 아니다.
    mutating func prompt(_ text: String, at: Date) {
        guard !open else { return }
        open = true
        add(.started, text, at: at)
    }

    mutating func asked(_ question: String, at: Date) { add(.asked, question, at: at) }

    mutating func checked(_ check: CheckResult, at: Date) {
        let kind: SessionEvent.Kind = check.isTest ? .test : .build
        let begun = events.lastIndex { $0.kind == .started } ?? 0
        if let old = events.lastIndex(where: { $0.kind == kind }), old > begun { events.remove(at: old) }
        add(kind, nil, check, at: at)
    }

    /// 시작한 것 없이 다시 `finished`: 답한 뒤에 셸이나 서브에이전트가 에이전트를 깨웠다.
    mutating func ended(_ kind: SessionEvent.Kind, _ text: String?, at: Date) {
        if !open {
            guard kind == .finished else { return }
            // 둘 사이에 백그라운드 빌드의 결과가 있을 수 있다.
            if let old = events.lastIndex(where: { $0.kind == .finished || $0.kind == .started }), events[old].kind == .finished { events.remove(at: old) }
        }
        open = false
        add(kind, text, at: at)
    }

    private static func line(_ text: String) -> String? {
        let first = text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return first.map { $0.count > 120 ? $0.prefix(120) + "…" : $0 }
    }
}

struct ClaudeActivityReader: ActivityReader {
    private var turns = ActivityTurns()
    private var commands: [String: String] = [:]
    private var answered: String?
    var events: [ActivityEvent] { turns.events }
    var since: Date { turns.since }

    private static let wanted = [#""type":"user""#, #""type":"assistant""#].map { Data($0.utf8) }

    func wants(_ line: Data) -> Bool {
        let head = line.prefix(4096)
        return Self.wanted.contains { head.range(of: $0) != nil } || Self.wanted.contains { line.suffix(4096).range(of: $0) != nil }
    }

    mutating func read(_ json: [String: Any], at: Date) {
        guard json["isSidechain"] as? Bool != true, json["isCompactSummary"] as? Bool != true,
              let message = json["message"] as? [String: Any] else { return }
        let blocks = message["content"] as? [[String: Any]] ?? []
        let texts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        switch json["type"] as? String {
        case "user":
            for block in blocks where block["type"] as? String == "tool_result" {
                guard let id = block["tool_use_id"] as? String, let command = commands.removeValue(forKey: id) else { continue }
                let result = json["toolUseResult"] as? [String: Any]
                guard result?["backgroundTaskId"] == nil, result?["interrupted"] as? Bool != true else { continue }
                let output = block["content"] as? String
                    ?? (block["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? ""
                let failed = block["is_error"] as? Bool == true
                // 사용자가 거절한 호출도 오류로 온다.
                guard !failed || output.hasPrefix("Exit code") || output.hasPrefix("Error: Exit code") else { continue }
                if let check = CheckResult(command: command, output: output, failed: failed) { turns.checked(check, at: at) }
            }
            let text = message["content"] as? String ?? texts.joined(separator: "\n")
            if ConversationLine.isInterruption(text) { return turns.ended(.stopped, nil, at: at) }
            guard ConversationLine.isFromPerson(json), let shown = ConversationLine.claudePrompt(text) else { return }
            turns.prompt(shown, at: at)
        case "assistant":
            if json["isApiErrorMessage"] as? Bool == true { return turns.ended(.failed, texts.first, at: at) }
            for block in blocks where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                if name == "AskUserQuestion" {
                    if let question = ClaudeInputRequest(id: id, input: block["input"]).questions.first { turns.asked(question.question, at: at) }
                } else if let command = (block["input"] as? [String: Any])?["command"] as? String, CheckResult.runs(command) != nil {
                    commands[id] = command
                }
            }
            guard message["stop_reason"] as? String == "end_turn", !texts.isEmpty else { return }
            let id = message["id"] as? String
            guard id == nil || id != answered else { return }
            answered = id
            turns.ended(.finished, CompletedTurn(sessionId: "", answer: texts.joined(separator: "\n"), elapsed: nil).headline, at: at)
        default: break
        }
    }
}

struct CodexActivityReader: ActivityReader {
    private var turns = ActivityTurns()
    var events: [ActivityEvent] { turns.events }
    var since: Date { turns.since }

    private static let wanted = [#""type":"message""#, #""type":"task_complete""#, #""type":"turn_aborted""#, #""type":"CommandExecution""#,
                                 #""name":"request_user_input"#].map { Data($0.utf8) }

    func wants(_ line: Data) -> Bool {
        let head = line.prefix(4096)
        return Self.wanted.contains { head.range(of: $0) != nil }
    }

    mutating func read(_ json: [String: Any], at: Date) {
        guard let payload = json["payload"] as? [String: Any] else { return }
        if payload["type"] as? String == "item_completed" {
            guard let item = payload["item"] as? [String: Any], item["type"] as? String == "CommandExecution",
                  let command = (item["command"] as? [String])?.last, let code = item["exit_code"] as? Int,
                  let check = CheckResult(command: command, output: item["aggregated_output"] as? String ?? "", failed: code != 0) else { return }
            return turns.checked(check, at: at)
        }
        switch (json["type"] as? String, payload["type"] as? String) {
        case ("response_item", "message") where payload["role"] as? String == "user":
            let text = (payload["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
            if let shown = ConversationLine.codexPrompt(text) { turns.prompt(shown, at: at) }
        case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
            guard (payload["name"] as? String)?.hasPrefix("request_user_input") == true,
                  // CLI 는 `arguments`, 앱은 `input` 에 적는다.
                  let input = payload["arguments"] as? String ?? payload["input"] as? String,
                  let object = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any],
                  let question = (object["questions"] as? [[String: Any]])?.first,
                  let text = question["question"] as? String ?? question["title"] as? String else { return }
            turns.asked(text, at: at)
        case ("event_msg", "turn_aborted"):
            turns.ended(.stopped, nil, at: at)
        case ("event_msg", "task_complete"):
            if let error = payload["error"] {
                return turns.ended(.failed, (error as? [String: Any])?["message"] as? String, at: at)
            }
            turns.ended(.finished, CompletedTurn(sessionId: "", answer: payload["last_agent_message"] as? String ?? "", elapsed: nil).headline, at: at)
        default: break
        }
    }
}

/// 빌드나 테스트가 스스로 말한 결과. 파이프나 이어진 명령은 종료 코드를 가리므로
/// 거기서는 그 요약만 믿는다.
struct CheckResult: Equatable {
    let isTest: Bool
    let ok: Bool
    var passed: Int?
    var failed: Int?

    enum Run { case build, test }

    private static let tests = #"(?:swift|cargo|go|dotnet|npm|pnpm|yarn|bun|gradlew?|mvn|make|deno|rake)\s+(?:run\s+)?(?:\S+\s+)??test\b|\b(?:pytest|jest|vitest|rspec|ctest|playwright test|phpunit)\b|\bxcodebuild\b[^;&|\n]*\btest(?:-without-building)?\b"#
    private static let builds = #"\bxcodebuild\b|(?:swift|cargo|go|dotnet|npm|pnpm|yarn|bun|vite|next|gradlew?)\s+(?:run\s+)?build\b|\bmvn\s+(?:\S+\s+)*package\b"#
    private static let asks = #"\bxcodebuild\b[^;&|\n]*\s-(?:list|showBuildSettings|showdestinations|showsdks|version|exportArchive|help)\b|\s--(?:help|version)\b"#

    static func runs(_ command: String) -> Run? {
        func has(_ pattern: String) -> Bool { command.range(of: pattern, options: .regularExpression) != nil }
        if has(tests) { return .test }
        return has(builds) ? .build : nil
    }

    init?(command: String, output: String, failed code: Bool) {
        guard let run = Self.runs(command) else { return nil }
        // 요약은 끝에 온다.
        let tail = String(output.suffix(6000))
        if let (passed, failed) = Self.counts(tail) {
            self.init(isTest: true, ok: failed == 0, passed: passed, failed: failed)
            return
        }
        let said = [("** TEST SUCCEEDED **", true, true), ("** TEST FAILED **", true, false),
                    ("** BUILD SUCCEEDED **", false, true), ("** BUILD FAILED **", false, false)]
            .compactMap { mark, isTest, ok in tail.range(of: mark, options: .backwards).map { (at: $0.lowerBound, isTest: isTest, ok: ok) } }
            .max { $0.at < $1.at }
        if let said {
            self.init(isTest: said.isTest, ok: said.ok)
            return
        }
        let alone = command.trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"[;|\n]|&(?!>)(?<!>&)"#, options: .regularExpression) == nil
        guard alone, command.range(of: Self.asks, options: .regularExpression) == nil else { return nil }
        self.init(isTest: run == .test, ok: !code)
    }

    private init(isTest: Bool, ok: Bool, passed: Int? = nil, failed: Int? = nil) {
        self.isTest = isTest
        self.ok = ok
        self.passed = passed
        self.failed = failed
    }

    /// 여기서 아는 테스트 도구가 마지막에 쓴 요약.
    private static func counts(_ text: String) -> (passed: Int, failed: Int)? {
        let whole = NSRange(text.startIndex..., in: text)
        func last(_ pattern: String) -> [Int?]? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines),
                  let match = regex.matches(in: text, range: whole).last else { return nil }
            return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).flatMap { Int(text[$0]) } }
        }
        // XCTest, 그다음 Swift Testing.
        if let found = last(#"Executed (\d+) tests?, with (?:\d+ tests? skipped and )?(\d+) failures?"#), let all = found[0], let bad = found[1], all > 0 {
            return (all - bad, bad)
        }
        if let found = last(#"Test run with (\d+) tests?.* passed"#), let all = found[0], all > 0 { return (all, 0) }
        // Jest 와 Vitest: "Tests: 1 failed, 14 passed, 15 total", "Tests  1 failed | 14 passed (15)".
        if let found = last(#"^\s*Tests:?\s+(?:(\d+) failed[,|]?\s*\|?\s*)?(?:\d+ (?:skipped|todo)[,|]?\s*\|?\s*)*(?:(\d+) passed)?"#), found[0] != nil || found[1] != nil {
            return (found[1] ?? 0, found[0] ?? 0)
        }
        // cargo
        if let found = last(#"test result: \w+\. (\d+) passed; (\d+) failed"#), let good = found[0], let bad = found[1], good + bad > 0 { return (good, bad) }
        // pytest: "== 1 failed, 12 passed in 0.31s =="
        if let found = last(#"^=*\s*(?:(\d+) failed,? ?)?(?:(\d+) passed)?[^\n]* in [\d.]+s"#), found[0] != nil || found[1] != nil {
            return (found[1] ?? 0, found[0] ?? 0)
        }
        return nil
    }
}
