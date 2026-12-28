import Combine
import Foundation
import SQLite3

/// 디스크의 장부(`TokenLedger`)와 뷰가 쓸 날짜별 토큰. 에이전트 화면이 열려 있는 동안에만
/// (`refresh()`) 백그라운드 큐에서 많아야 1분에 한 번 읽는다. 모든 대화 파일을 처음 읽을 때는
/// 몇 초 걸리고, 그 뒤에는 더해진 것만 읽는다.
@MainActor
final class TokenLedgerStore: ObservableObject {
    static let shared = TokenLedgerStore()

    /// 에이전트마다 "yyyy-MM-dd" 별 전체 토큰.
    @Published private(set) var days: [ActivityAgent: [String: Int64]] = [:]
    /// 에이전트마다 "yyyy-MM-dd" 와 프로젝트 이름별 토큰. 아직 프로젝트로 세지 않은 에이전트는 없다.
    /// `days` 의 하루가 프로젝트 합보다 많은 만큼은 프로젝트를 모르는 것이다.
    @Published private(set) var projectTokens: [ActivityAgent: [String: [String: Int64]]] = [:]
    @Published private(set) var isReading = false

    private static let refreshGap: TimeInterval = 60
    private var lastRead = Date.distantPast
    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.token-ledger", qos: .utility)

    nonisolated private static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClangNotch", isDirectory: true)
    }
    nonisolated private static var ledgerURL: URL { folder.appendingPathComponent("token-ledger.json") }
    nonisolated private static var seenURL: URL { folder.appendingPathComponent("token-ledger-seen.bin") }

    func refresh() {
        guard !isReading, Date().timeIntervalSince(lastRead) > Self.refreshGap else { return }
        if DemoMode.isActive {
            days = Self.demoDays()
            lastRead = Date()
            return
        }
        isReading = true
        let showsClaude = AppSettings.shared.showSourceClaudeCode
        let showsCodex = AppSettings.shared.showSourceCodex
        queue.async {
            Self.publish(Self.update(claude: showsClaude, codex: showsCodex), isDone: true)
        }
    }

    nonisolated private static func publish(_ ledger: TokenLedger, isDone: Bool) {
        let books: [(ActivityAgent, TokenLedger.Book)] = [(.claude, ledger.claude), (.codex, ledger.codex)]
        let totals = Dictionary(uniqueKeysWithValues: books.map { ($0, $1.days.mapValues(\.total)) })
        let projects = Dictionary(uniqueKeysWithValues: books.filter { $1.hasProjects == true }.map { ($0, $1.projects) })
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let store = TokenLedgerStore.shared
                store.days = totals
                store.projectTokens = projects
                guard isDone else { return }
                store.isReading = false
                store.lastRead = Date()
            }
        }
    }

    // MARK: 읽기(메인 밖)

    nonisolated private static func update(claude: Bool, codex: Bool) -> TokenLedger {
        // 장부를 새로 시작하면(없거나 읽지 못하면) 모든 메시지를 다시 센다:
        // 전에 본 id 가 남아 있으면 모두 건너뛴다.
        var (ledger, fresh) = load()
        var seen = fresh ? [] : loadSeen()
        let before = ledger
        let calendar = DayKeys()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if codex, let threads = codexThreads(home: home) {
            TokenLedgerReader.spreadCodex(threads, turnStarts: codexTurnStarts(home: home), into: &ledger.codex,
                                          calendar: calendar)
        }
        if claude {
            // 프로젝트로 다시 세려면 모든 대화 파일을 한 번 읽는다. 많으면 몇 분: 그동안 나머지를 보여 준다.
            if ledger.claude.hasProjects == nil { publish(ledger, isDone: false) }
            TokenLedgerReader.readClaude(files(under: home + "/.claude/projects"), into: &ledger, seen: &seen, calendar: calendar)
        }
        // 새로 본 id 는 장부의 표시도 옮겼다.
        if fresh || ledger != before { save(ledger, seen: seen) }
        return ledger
    }

    nonisolated private static func files(under root: String) -> [String] {
        guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
        var paths: [String] = []
        while let relative = walker.nextObject() as? String {
            if relative.hasSuffix(".jsonl") { paths.append(root + "/" + relative) }
        }
        return paths
    }

    nonisolated private static func codexThreads(home: String) -> [TokenLedgerReader.CodexThread]? {
        var threads: [TokenLedgerReader.CodexThread] = []
        let read = query(home + "/.codex/state_5.sqlite", "SELECT id, tokens_used, updated_at, cwd FROM threads") { row in
            guard let id = sqlite3_column_text(row, 0) else { return }
            threads.append(.init(id: String(cString: id), tokens: sqlite3_column_int64(row, 1),
                                 updatedAt: TimeInterval(sqlite3_column_int64(row, 2)),
                                 folder: sqlite3_column_text(row, 3).map { String(cString: $0) } ?? ""))
        }
        return read ? threads : nil
    }

    nonisolated private static func codexTurnStarts(home: String) -> [String: [TimeInterval]] {
        var starts: [String: [TimeInterval]] = [:]
        _ = query(home + "/.codex/thread_history_1.sqlite",
                  "SELECT thread_id, started_at FROM thread_turns WHERE started_at IS NOT NULL") { row in
            guard let id = sqlite3_column_text(row, 0) else { return }
            starts[String(cString: id), default: []].append(TimeInterval(sqlite3_column_int64(row, 1)))
        }
        return starts
    }

    /// `CodexManager` 가 같은 데이터베이스를 읽듯 읽기 전용으로. 못 읽으면 false.
    nonisolated private static func query(_ path: String, _ sql: String, row: (OpaquePointer) -> Void) -> Bool {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return false }
        sqlite3_busy_timeout(handle, 200)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        while sqlite3_step(statement) == SQLITE_ROW { row(statement) }
        return true
    }

    // MARK: 디스크

    nonisolated private static func load() -> (TokenLedger, fresh: Bool) {
        guard let data = try? Data(contentsOf: ledgerURL),
              let ledger = try? JSONDecoder().decode(TokenLedger.self, from: data),
              ledger.version <= TokenLedger.version else { return (TokenLedger(), true) }
        return (ledger, false)
    }

    nonisolated private static func loadSeen() -> TokenLedgerReader.Seen {
        guard let data = try? Data(contentsOf: seenURL), data.count % 8 == 0 else { return [] }
        return data.withUnsafeBytes { Set($0.bindMemory(to: UInt64.self)) }
    }

    nonisolated private static func save(_ ledger: TokenLedger, seen: TokenLedgerReader.Seen) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(ledger) { try? data.write(to: ledgerURL, options: .atomic) }
        let ids = Array(seen)
        try? ids.withUnsafeBytes { Data($0) }.write(to: seenURL, options: .atomic)
    }

    // MARK: 데모

    private static func demoDays() -> [ActivityAgent: [String: Int64]] {
        let calendar = DayKeys()
        var result: [ActivityAgent: [String: Int64]] = [:]
        for (agent, scale) in [(ActivityAgent.claude, Int64(300_000_000)), (.codex, 40_000_000)] {
            var days: [String: Int64] = [:]
            for back in 0..<150 {
                let step = (back * 37 + 11) % 67
                guard back < 7 || step % 9 != 0 else { continue }
                let seed = 30 + step
                days[calendar.day(seconds: Date().timeIntervalSince1970 - Double(back) * 86_400)] = scale * Int64(seed) / 97
            }
            result[agent] = days
        }
        return result
    }
}
