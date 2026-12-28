import Foundation

/// 세션에서 일어난 일 하나.
struct SessionEvent: Equatable, Identifiable {
    enum Kind: String {
        case started, finished, stopped, failed, asked, build, test
    }

    let id: String
    /// `AgentActivityLog.Finish.sessionKey`
    let session: String
    let agent: ActivityAgent
    let title: String
    let kind: Kind
    var text: String?
    /// 빌드나 테스트의 결과.
    var ok: Bool?
    var passed: Int?
    var failed: Int?
    let at: Date
}

/// 하루에 턴을 끝낸 세션 수와 그 턴들이 걸린 시간.
struct DayWork: Equatable {
    var sessions: Int
    var seconds: Double

    var minutes: Int { Int(seconds / 60) }
}

/// 통계가 그리는 숫자의 재료(`ActivityMetrics`).
struct ActivityReport {
    /// 에이전트(`ActivityAgent.rawValue`)마다 날짜별("yyyy-MM-dd") 토큰.
    var days: [String: [String: Int64]]
    /// 토큰을 읽는 중이다.
    var reading: Bool
    /// 최근 7일의 일, 새것부터. 대화 파일을 아직 안 읽었으면 nil.
    var events: [SessionEvent]?
    /// `days` 와 같은 날짜 키. 기록이 없는 날은 없다.
    var work: [String: DayWork]
    /// 최근 30일의 토큰: 에이전트, 날짜, 프로젝트 이름.
    var projectTokens: [String: [String: [String: Int64]]]
}

/// 기록과 통계가 읽는 것. 두 화면이 보이는 동안에만 부른다.
@MainActor
final class AgentActivityFeed {
    static let shared = AgentActivityFeed()

    /// 이 Mac 의 대화 파일, `Entry.id` 별.
    private var archived: [String: SessionArchive.Entry] = [:]

    private init() {}

    private var shownAgents: [ActivityAgent] {
        let settings = AppSettings.shared
        return (settings.showSourceClaudeCode ? [.claude] : []) + (settings.showSourceCodex ? [.codex] : [])
    }

    /// 대화 파일을 읽기 전에 보여 줄 것, 그리고 파일이 없는 세션(SSH)의 것.
    func finishes() -> [SessionEvent] {
        AgentActivityLog.shared.finishes.map {
            SessionEvent(id: "\($0.sessionKey)@\($0.finished.timeIntervalSince1970)", session: $0.sessionKey, agent: $0.agent,
                         title: $0.title, kind: .finished, text: $0.headline, at: $0.finished)
        }
    }

    /// 최근 30일, 새것부터.
    func history() async -> [SessionEvent] {
        // 데모에는 읽을 파일이 없고, 이 Mac 의 것은 화면에 나오면 안 된다.
        DemoMode.isActive ? finishes() : await events(history: true)
    }

    /// 토큰 장부를 더 읽게 하고(많아야 1분에 한 번) 지금 있는 것을 준다. `events` 가 거짓이면 대화 파일을 기다리지 않는다.
    func report(events: Bool) async -> ActivityReport {
        let store = TokenLedgerStore.shared
        store.refresh()
        func dayKey(_ back: Int) -> String { DayKey.of(Calendar.current.date(byAdding: .day, value: -back, to: Date()) ?? Date()) }
        let weekAgo = dayKey(6), monthAgo = dayKey(29)
        var days: [String: [String: Int64]] = [:], projects: [String: [String: [String: Int64]]] = [:]
        for agent in shownAgents {
            days[agent.rawValue] = store.days[agent] ?? [:]
            projects[agent.rawValue] = store.projectTokens[agent]?.filter { $0.key >= monthAgo }.mapValues { projects in
                projects.filter { $0.value > 0 && TokenLedgerReader.isProject($0.key) }
            }
        }
        var work: [String: DayWork] = [:]
        for day in AgentActivityLog.shared.days where day.date >= weekAgo {
            work[day.date] = DayWork(sessions: day.sessions.count, seconds: day.seconds)
        }
        return ActivityReport(days: days, reading: store.isReading,
                              events: events ? (DemoMode.isActive ? finishes() : await self.events(history: false)) : nil,
                              work: work, projectTokens: projects)
    }

    private func events(history: Bool) async -> [SessionEvent] {
        let oldest = Date().addingTimeInterval(-(history ? ActivityEvents.historyKept : ActivityEvents.kept))
        let entries = await SessionArchive.shared.entries(Set(shownAgents), since: oldest)
        if history { archived = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        let claude = ClaudeCodeManager.shared, codex = CodexManager.shared
        // 목록에 있거나 이 앱이 끝난 것을 본 세션은 처음부터, 나머지는 끝부분만 읽는다.
        let listed = claude.availableSessions.compactMap { claude.conversationId(for: $0) } + codex.availableSessions.map(\.id)
        let finished = finishes()
        let known = Set(listed + AgentActivityLog.shared.finishes.map { $0.conversationId ?? $0.sessionId })
        var reading = await ActivityEvents.shared.read(entries.map {
            .init(id: $0.id, agent: $0.agent, title: $0.title ?? $0.folderName, file: $0.file, endOnly: !known.contains($0.conversation))
        }, history: history)
        reading.events += finished.filter { finish in reading.since[finish.session].map { finish.at < $0 } ?? true }
        return reading.events.sorted(by: ActivityEvents.newer)
    }

    /// 기록의 줄을 눌러 갈 곳. 이 Mac 에서 이어 갈 수 없으면 nil.
    func place(of session: String) -> ResumePlace? {
        ResumePlace(entry: archived[session], finish: AgentActivityLog.shared.finishes.first { $0.sessionKey == session })
    }
}
