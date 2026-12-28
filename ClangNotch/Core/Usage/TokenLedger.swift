import Foundation

/// 에이전트마다 날짜별 토큰. 에이전트가 스스로 남긴 대화 파일에서 읽어 장부에 둔다: 파일이 지워져도 그날의 수는 남고, 다음에는
/// 더해진 것만 읽는다(업스트림에서 Gemini 를 뺀 것).
///
/// - Claude: assistant 줄의 `message.usage`(입력, 출력, 캐시 읽기, 캐시 쓰기). 한 메시지가 내용 블록마다 한 줄씩 쓰이고, 이어 간
///   세션이나 갈라진 세션은 앞의 메시지를 새 파일로 옮겨 적는다. 그래서 모든 파일을 통틀어 `message.id` + `requestId` 로
///   한 번만 센다(2026-12-04 측정: usage 줄의 절반이 되풀이, 메시지의 3분의 1이 여러 파일에 있다). 스트리밍되는 동안
///   usage 가 줄마다 늘 수 있어, 늘어난 만큼 더한다.
/// - Codex: `state_5.sqlite` 의 스레드별 `tokens_used`(롤아웃의 마지막 `total_tokens`, 캐시된 입력 포함)를 턴이 시작한 날들
///   (`thread_history_1.sqlite`)에 나눈다. 턴이 없는 스레드는 마지막으로 바뀐 날에 둔다. 롤아웃은 대부분 zstd 로 압축돼
///   있어(`.jsonl.zst`, 2026-12-04 에 706개 중 682개) macOS 가 읽지 못한다.
/// - 날짜는 그 줄이 쓰인 시각의 이 Mac 날짜.
/// - 프로젝트: 대화를 시작한 폴더의 이름. 폴더를 모르는 토큰은 `days` 에만 있다.
struct TokenLedger: Codable, Equatable {
    /// 1 은 메시지를 처음 나온 usage 로만 셌다.
    static let version = 2

    struct Count: Codable, Equatable {
        var input: Int64 = 0
        var output: Int64 = 0
        var cacheRead: Int64 = 0
        var cacheWrite: Int64 = 0

        /// 모델이 읽고 쓴 모두.
        var total: Int64 { input + output + cacheRead + cacheWrite }

        static func += (lhs: inout Count, rhs: Count) {
            lhs.input += rhs.input
            lhs.output += rhs.output
            lhs.cacheRead += rhs.cacheRead
            lhs.cacheWrite += rhs.cacheWrite
        }

        /// 항목마다 `other` 보다 많은 만큼. 많지 않으면 0.
        func larger(than other: Count) -> Count {
            Count(input: max(input - other.input, 0), output: max(output - other.output, 0),
                  cacheRead: max(cacheRead - other.cacheRead, 0), cacheWrite: max(cacheWrite - other.cacheWrite, 0))
        }
    }

    struct Mark: Codable, Equatable {
        /// 읽은 바이트: 마지막 온전한 줄의 끝.
        var offset: Int64 = 0
        /// Codex: 스레드의 토큰. 스레드가 늘면 `days` 에 나눈 것을 바꿔 적는다.
        var tokens: Int64?
        /// 이 파일이나 스레드가 장부의 날짜에 더한 전체 토큰.
        var days: [String: Int64]?
        /// 폴더의 이름, 경로가 아니다. 프로젝트가 아닌 폴더면 빈 문자열.
        var project: String?
        /// Claude: 마지막으로 센 메시지. `offset` 뒤의 줄에서 더 늘 수 있다.
        var last: Message?
    }

    struct Message: Codable, Equatable {
        let key: UInt64
        let day: String
        var count: Count
    }

    struct Book: Codable, Equatable {
        /// "yyyy-MM-dd", 이 Mac 의 시간대.
        var days: [String: Count] = [:]
        /// 파일 경로(Claude)나 스레드 id(Codex)별.
        var marks: [String: Mark] = [:]
        /// 표시에 `days` 와 `project` 를 남기기 전에 센 장부면 nil.
        var hasProjects: Bool? = true

        /// 날짜와 프로젝트별 토큰. 하루가 이 합보다 많은 만큼은 프로젝트를 모르는 것이다.
        var projects: [String: [String: Int64]] {
            var result: [String: [String: Int64]] = [:]
            for mark in marks.values {
                guard let project = mark.project, TokenLedgerReader.isProject(project) else { continue }
                for (day, tokens) in mark.days ?? [:] where tokens > 0 {
                    result[day, default: [:]][project, default: 0] += tokens
                }
            }
            return result
        }

        /// 다시 센 뒤: 그 사이 대화 파일이 지워진 날은 전에 센 수를 지킨다.
        mutating func keepLarger(_ before: [String: Count]) {
            days.merge(before) { $0.total >= $1.total ? $0 : $1 }
        }
    }

    var version = TokenLedger.version
    var claude = Book()
    var codex = Book()
}

// MARK: - 읽기

enum TokenLedgerReader {
    /// 이미 센 메시지(메시지 id 와 요청 id)의 해시.
    typealias Seen = Set<UInt64>

    /// Claude 의 대화 파일을 전에 읽은 곳부터 마지막 온전한 줄까지 읽어 `book` 에 더한다. 읽을 것이 없으면 false.
    /// 전보다 짧아진 파일은 새로 쓰인 것이라 처음부터 읽는다(이미 센 메시지는 다시 세지 않는다).
    static func read(_ path: String, into book: inout TokenLedger.Book,
                     seen: inout Seen, calendar: DayKeys) -> Bool {
        var mark = book.marks[path] ?? TokenLedger.Mark(days: [:])
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()).map(Int64.init) ?? 0
        if size == mark.offset { return false }
        if size < mark.offset { mark.offset = 0 }
        try? handle.seek(toOffset: UInt64(mark.offset))

        let needle = Array(#""usage":{"#.utf8)
        var pending = Data()
        var read = mark.offset
        var folder = SessionFolder(transcript: path)
        // 조각마다 풀을 둔다: 조각의 Data 와 줄을 해석한 것은 autorelease 라서, 풀이 없으면 9 GB 를 처음 읽을 때 모두 쥐고 있었다.
        while autoreleasepool(invoking: { () -> Bool in
            let chunk = (try? handle.read(upToCount: 4 << 20)) ?? Data()
            if chunk.isEmpty { return false }
            pending.append(chunk)
            let consumed = pending.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                var start = 0
                while start < raw.count, let hit = memchr(base + start, 0x0A, raw.count - start) {
                    let end = UnsafePointer<UInt8>(hit.assumingMemoryBound(to: UInt8.self)) - base
                    let line = UnsafeBufferPointer(start: base + start, count: end - start)
                    if contains(line, needle) {
                        addClaude(line, mark: &mark, folder: &folder, book: &book, seen: &seen, calendar: calendar)
                    }
                    start = end + 1
                }
                return start
            }
            read += Int64(consumed)
            if consumed > 0 { pending = Data(pending.dropFirst(consumed)) }
            return true
        }) {}
        mark.offset = read
        book.marks[path] = mark
        return true
    }

    /// `paths` 에 더해진 것을 센다. 옛 버전의 장부나 프로젝트가 없던 때의 장부는 다시 센다.
    static func readClaude(_ paths: [String], into ledger: inout TokenLedger, seen: inout Seen, calendar: DayKeys) {
        let anew = ledger.version < TokenLedger.version || ledger.claude.hasProjects == nil
        ledger.version = TokenLedger.version
        count(&ledger.claude, anew: anew, seen: &seen) { book, seen in
            for path in paths { _ = read(path, into: &book, seen: &seen, calendar: calendar) }
        }
    }

    /// 다시 셀 때는 남아 있는 대화 파일을 처음부터 읽는다. 전에 본 메시지는 본 것으로 남긴다: 원래 파일이 지워진 메시지를 다른
    /// 파일이 가지고 있을 수 있다.
    private static func count(_ book: inout TokenLedger.Book, anew: Bool, seen: inout Seen,
                              _ read: (inout TokenLedger.Book, inout Seen) -> Void) {
        guard anew else { return read(&book, &seen) }
        let before = book.days
        var earlier = Seen()
        swap(&earlier, &seen)
        book = TokenLedger.Book()
        read(&book, &seen)
        book.keepLarger(before)
        seen.formUnion(earlier)
    }

    // MARK: 프로젝트

    /// 폴더의 이름. Claude 워크트리면 그 저장소의 이름. 홈 폴더와 `isProject` 가 거르는 것은 nil.
    static func project(at folder: String) -> String? {
        let root = folder.range(of: "/.claude/worktrees/").map { folder[..<$0.lowerBound] } ?? folder[...]
        let parts = root.split(separator: "/")
        guard let name = parts.last.map(String.init), isProject(name),
              !(parts.count == 2 && parts[0].lowercased() == "users") else { return nil }
        return name
    }

    /// 프로젝트 이름으로 보여 줄 만한지: 계정 이름, id, 경로(Claude 가 폴더 이름으로 적은 것까지)는 아니다.
    static func isProject(_ name: String) -> Bool {
        !name.isEmpty && name.caseInsensitiveCompare(account) != .orderedSame && !name.contains("/")
            && !name.hasPrefix("-Users-") && UUID(uuidString: name) == nil
    }

    private static let account = FileManager.default.homeDirectoryForCurrentUser.lastPathComponent

    /// Claude 세션이 시작한 폴더를 나중에 옮겨 간 폴더와 가른다: 대화 파일이 든 폴더의 이름이 시작한 폴더에서 온다
    /// (ASCII 글자와 숫자가 아닌 것은 모두 "-").
    struct SessionFolder {
        private let parts: Set<Substring>
        private var isFound = false
        private var lastMiss: String?

        init(transcript: String) { parts = Set(transcript.split(separator: "/")) }

        mutating func place(_ mark: inout TokenLedger.Mark, _ line: UnsafeBufferPointer<UInt8>) {
            let key = #""cwd":""#
            // 이 줄의 cwd 는 메시지 뒤에 온다. 메시지 안의 도구 입력에도 cwd 가 있을 수 있다.
            guard !isFound, let at = lastIndex(of: Array(key.utf8), in: line),
                  let cwd = string(after: key, in: UnsafeBufferPointer(rebasing: line[at...])), cwd != lastMiss else { return }
            var folder = cwd[...]
            while !folder.isEmpty {
                let name = String(decoding: folder.utf16.map { unit -> UInt8 in
                    switch unit {
                    case 48...57, 65...90, 97...122: UInt8(unit)
                    default: UInt8(ascii: "-")
                    }
                }, as: UTF8.self)
                if parts.contains(name[...]) {
                    isFound = true
                    mark.project = project(at: String(folder)) ?? ""
                    return
                }
                folder = folder[..<(folder.lastIndex(of: "/") ?? folder.startIndex)]
            }
            lastMiss = cwd
            if mark.project == nil { mark.project = project(at: cwd) }
        }
    }

    // MARK: 줄

    static func addClaude(_ line: UnsafeBufferPointer<UInt8>, mark: inout TokenLedger.Mark, folder: inout SessionFolder,
                          book: inout TokenLedger.Book, seen: inout Seen, calendar: DayKeys) {
        guard contains(line, Array(#""type":"assistant""#.utf8)),
              let usageAt = lastIndex(of: Array(#""usage":{"#.utf8), in: line),
              let usage = object(in: line, from: usageAt + 8),
              let id = string(after: #""id":"msg_"#, in: line, keepPrefix: "msg_"),
              let time = string(after: #""timestamp":""#, in: line),
              let day = calendar.day(iso: time) else { return }
        let request = string(after: #""requestId":""#, in: line) ?? ""
        let key = hash(id + ":" + request)
        let isNew = seen.insert(key).inserted
        guard isNew || mark.last?.key == key else { return }
        folder.place(&mark, line)
        var count = TokenLedger.Count()
        count.input = number(usage["input_tokens"])
        count.output = number(usage["output_tokens"])
        count.cacheRead = number(usage["cache_read_input_tokens"])
        count.cacheWrite = number(usage["cache_creation_input_tokens"])
        if !isNew, let known = mark.last {
            let grown = count.larger(than: known.count)
            book.days[known.day, default: .init()] += grown
            mark.days?[known.day, default: 0] += grown.total
            mark.last?.count += grown
            return
        }
        book.days[day, default: .init()] += count
        mark.days?[day, default: 0] += count.total
        mark.last = TokenLedger.Message(key: key, day: day, count: count)
    }

    // MARK: Codex

    struct CodexThread {
        let id: String
        let tokens: Int64
        let updatedAt: TimeInterval
        var folder = ""
    }

    /// 늘어난 스레드의 몫은 바꿔 적고 새 스레드는 더한다. 목록에서 사라진 스레드는 전의 몫을 지킨다.
    static func spreadCodex(_ threads: [CodexThread], turnStarts: [String: [TimeInterval]],
                            into book: inout TokenLedger.Book, calendar: DayKeys) {
        book.hasProjects = true
        for thread in threads where thread.tokens > 0 {
            let old = book.marks[thread.id]
            let project = project(at: thread.folder) ?? old?.project
            guard old?.tokens != thread.tokens else {
                book.marks[thread.id]?.project = project
                continue
            }
            var days: [String: Int64] = [:]
            let starts = turnStarts[thread.id] ?? []
            if starts.isEmpty {
                days[calendar.day(seconds: thread.updatedAt)] = thread.tokens
            } else {
                var turns: [String: Int] = [:]
                for start in starts { turns[calendar.day(seconds: start), default: 0] += 1 }
                var given: Int64 = 0
                let ordered = turns.keys.sorted()
                for (index, day) in ordered.enumerated() {
                    // 나누고 남은 것은 마지막 날에.
                    let share = index == ordered.count - 1 ? thread.tokens - given
                        : thread.tokens * Int64(turns[day]!) / Int64(starts.count)
                    days[day] = share
                    given += share
                }
            }
            // Codex 는 합 하나만 준다: `input` 에 둔다.
            for (day, tokens) in old?.days ?? [:] { book.days[day]?.input -= tokens }
            for (day, tokens) in days { book.days[day, default: .init()].input += tokens }
            book.marks[thread.id] = TokenLedger.Mark(offset: 0, tokens: thread.tokens, days: days, project: project)
        }
    }

    // MARK: 바이트

    static func contains(_ line: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
        guard let base = line.baseAddress, line.count >= needle.count else { return false }
        return needle.withUnsafeBytes { memmem(base, line.count, $0.baseAddress, needle.count) } != nil
    }

    static func lastIndex(of needle: [UInt8], in line: UnsafeBufferPointer<UInt8>) -> Int? {
        guard line.count >= needle.count else { return nil }
        var at = line.count - needle.count
        while at >= 0 {
            if line[at] == needle[0], (0..<needle.count).allSatisfy({ line[at + $0] == needle[$0] }) { return at }
            at -= 1
        }
        return nil
    }

    /// `start`("{")에서 시작하는 JSON 객체 하나만 해석한다.
    static func object(in line: UnsafeBufferPointer<UInt8>, from start: Int) -> [String: Any]? {
        guard start < line.count, line[start] == UInt8(ascii: "{") else { return nil }
        var depth = 0, inString = false, escaped = false
        for at in start..<line.count {
            let byte = line[at]
            if inString {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: "}"):
                depth -= 1
                if depth == 0 {
                    let slice = UnsafeBufferPointer(rebasing: line[start...at])
                    return try? JSONSerialization.jsonObject(with: Data(buffer: slice)) as? [String: Any]
                }
            default: break
            }
        }
        return nil
    }

    /// 처음 나오는 `key`(여는 따옴표로 끝난다) 뒤의 문자열 값.
    static func string(after key: String, in line: UnsafeBufferPointer<UInt8>, keepPrefix: String = "") -> String? {
        let needle = Array(key.utf8)
        guard let base = line.baseAddress,
              let hit = needle.withUnsafeBytes({ memmem(base, line.count, $0.baseAddress, needle.count) }) else { return nil }
        var at = UnsafeRawPointer(hit).assumingMemoryBound(to: UInt8.self) - base + needle.count
        let start = at
        while at < line.count, line[at] != UInt8(ascii: "\"") { at += 1 }
        guard at < line.count else { return nil }
        return keepPrefix + String(decoding: UnsafeBufferPointer(rebasing: line[start..<at]), as: UTF8.self)
    }

    static func number(_ value: Any?) -> Int64 {
        (value as? NSNumber)?.int64Value ?? 0
    }

    /// FNV-1a.
    static func hash(_ text: String) -> UInt64 {
        var value: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x100000001b3
        }
        return value
    }
}

/// ISO 시각을 이 Mac 의 "yyyy-MM-dd" 로. 줄마다 포매터를 쓰지 않는다.
struct DayKeys {
    var timeZone = TimeZone.current

    func day(seconds: TimeInterval) -> String {
        var flat = Int(seconds) + timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: seconds))
        var local = tm()
        gmtime_r(&flat, &local)
        return String(format: "%04d-%02d-%02d", Int(local.tm_year) + 1900, Int(local.tm_mon) + 1, Int(local.tm_mday))
    }

    func day(iso: String) -> String? {
        let bytes = Array(iso.utf8)
        guard bytes.count >= 19 else { return nil }
        func digits(_ from: Int, _ count: Int) -> Int? {
            var value = 0
            for at in from..<from + count {
                let byte = bytes[at]
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard let year = digits(0, 4), let month = digits(5, 2), let dayOfMonth = digits(8, 2),
              let hour = digits(11, 2), let minute = digits(14, 2), let second = digits(17, 2) else { return nil }
        var parts = tm()
        parts.tm_year = Int32(year - 1900)
        parts.tm_mon = Int32(month - 1)
        parts.tm_mday = Int32(dayOfMonth)
        parts.tm_hour = Int32(hour)
        parts.tm_min = Int32(minute)
        parts.tm_sec = Int32(second)
        // 시각은 UTC 다("Z").
        return day(seconds: TimeInterval(timegm(&parts)))
    }
}
