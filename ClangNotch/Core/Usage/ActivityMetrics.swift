import Foundation

/// 통계가 보여 주는 것: `ActivityReport` 에서 한 에이전트, 또는 모두의 것을 계산한다.
/// (업스트림 `ClangNotchMobile/Sources/ActivityMetrics.swift`)
struct ActivityMetrics {
    struct Day {
        let date: Date
        let tokens: Int64
        /// 기록이 있는 날이다: 토큰이 없으면 쓰지 않은 것이다.
        let recorded: Bool

        init(_ date: Date, _ tokens: [String: Int64], in record: ClosedRange<String>?) {
            let key = DayKey.of(date)
            self.date = date
            self.tokens = tokens[key] ?? 0
            recorded = record?.contains(key) ?? false
        }
    }

    struct Share: Identifiable {
        let agent: ActivityAgent
        let tokens: Int64
        var id: ActivityAgent { agent }
    }

    struct Change {
        /// 늘면 1, 줄면 -1, 같으면 0.
        let sign: Int
        let amount: String

        init(_ difference: Int, _ text: (Int) -> String) {
            sign = difference.signum()
            amount = text(abs(difference))
        }

        /// 퍼센트. 견줄 것이 없으면 nil.
        init?(_ now: Int64, against before: Int64) {
            guard before > 0 else { return nil }
            let percent = (Double(now - before) / Double(before) * 100).rounded()
            self.init(Int(percent)) { "\($0.formatted())%" }
        }
    }

    /// 며칠 동안의 프로젝트별 토큰. 모두 더하면 `whole` 이다.
    struct Projects {
        struct Project: Identifiable {
            let name: String
            let tokens: Int64
            /// 이 프로젝트의 에이전트별 토큰, `ActivityAgent.allCases` 순서.
            var shares: [Share] = []
            var id: String { name }
        }

        /// 많이 쓴 것부터.
        var named: [Project] = []
        /// 프로젝트를 모르는 토큰.
        var unsorted: Int64 = 0
        /// 프로젝트로 나누지 못한(또는 아직 못 한) 에이전트의 토큰.
        var untold: [Share] = []
        /// 프로젝트로 나뉜 에이전트가 토큰을 쓴 날 수와, 그중 프로젝트가 있는 날 수.
        var daysUsed = 0
        var daysTold = 0

        var whole: Int64 {
            named.reduce(unsorted) { $0 + $1.tokens } + untold.reduce(Int64(0)) { $0 + $1.tokens }
        }
    }

    /// 일어난 일을 이 Mac 의 시각으로 시간대마다 센 것.
    struct Hours {
        /// 24개.
        let counts: [Int]
        let first: Date
        /// 가장 많았던 이어진 세 시간, 양 끝의 빈 시간은 뺀다. 같은 만큼인 때가 또 있거나
        /// 가릴 만큼 일이 많지 않으면 nil.
        let busiest: Range<Int>?

        var total: Int { counts.reduce(0, +) }
    }

    let today: Date
    /// 월요일부터, 오래된 주부터. 이번 주는 오늘로 끝난다.
    let weeks: [[Day]]
    /// `weeks` 에서 가장 많이 쓴 날. 토큰이 없으면 nil.
    let peak: Day?
    /// 7일의 세션 수와 작업 시간, 오늘이 마지막. 기록이 없는 날은 nil.
    let work: [DayWork?]
    /// 자정을 넘겨 어제 받은 것이면 거짓: 그때 오늘은 0 이 아니라 없는 것이다.
    let reachesToday: Bool
    /// 일이 없으면 nil.
    let hours: Hours?

    private let calendar: Calendar
    private let picked: ActivityAgent?
    private let agents: [String: [String: Int64]]
    private let byDay: [String: Int64]
    /// 어느 에이전트든 토큰을 쓴 첫날부터 마지막으로 읽은 날까지.
    private let record: ClosedRange<String>?
    private let projectTokens: [String: [String: [String: Int64]]]

    /// `asked`: `activity` 를 받은 때. 모르면 nil.
    init(_ activity: ActivityReport, asked: Date?, agent: ActivityAgent?, now: Date, weekCount: Int = 26) {
        let calendar = Self.mondayFirst
        let today = calendar.startOfDay(for: now)
        let sources: [[String: Int64]] = agent.map { [activity.days[$0.rawValue] ?? [:]] } ?? Array(activity.days.values)
        let byDay = sources.reduce(into: [String: Int64]()) { sum, days in sum.merge(days, uniquingKeysWith: +) }
        let used = activity.days.values.flatMap { days in days.filter { $0.value > 0 }.keys }
        let last = max(asked.map { DayKey.of($0) } ?? "", used.max() ?? "")
        let record = used.min().map { $0...last }
        let monday = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let weeks: [[Day]] = (0..<weekCount).reversed().map { back in
            (0..<7).compactMap { weekday -> Day? in
                guard let date = calendar.date(byAdding: .day, value: weekday - 7 * back, to: monday), date <= today else { return nil }
                return Day(date, byDay, in: record)
            }
        }
        func key(_ back: Int) -> String { DayKey.of(calendar.date(byAdding: .day, value: -back, to: today) ?? today) }

        self.calendar = calendar
        picked = agent
        self.today = today
        self.byDay = byDay
        self.weeks = weeks
        peak = weeks.joined().filter { $0.tokens > 0 }.max { $0.tokens < $1.tokens }
        work = (0..<7).reversed().map { activity.work[key($0)] }
        agents = activity.days
        self.record = record
        reachesToday = last >= DayKey.of(today)
        projectTokens = activity.projectTokens
        hours = Self.hours(activity, agent: agent, calendar: calendar)
    }

    private static var mondayFirst: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }

    /// 어느 에이전트도 토큰 기록이 없다.
    var isEmpty: Bool { record == nil }
    var allTime: Int64 { byDay.values.reduce(0, +) }

    func day(_ back: Int) -> Date { calendar.date(byAdding: .day, value: -back, to: today) ?? today }
    func tokens(on date: Date) -> Int64 { byDay[DayKey.of(date)] ?? 0 }
    /// 무엇을 골랐든 한 에이전트의 것.
    func tokens(on date: Date, of agent: ActivityAgent) -> Int64 { agents[agent.rawValue]?[DayKey.of(date)] ?? 0 }

    /// `count` 일, 오래된 날부터. 마지막 날은 오늘보다 `back` 일 앞이다.
    func days(_ count: Int, back: Int = 0) -> [Day] {
        (back..<(back + count)).reversed().map { Day(day($0), byDay, in: record) }
    }

    func total(_ count: Int, back: Int = 0) -> Int64 {
        days(count, back: back).reduce(Int64(0)) { $0 + $1.tokens }
    }

    /// 그 앞의 같은 날 수와 견준다. 온전한 날만: 아직 안 끝난 오늘을 넣으면
    /// 늘 적게 나온다. 기록이 그만큼 오래되지 않았거나 어제가 끝나기 전에 멈췄으면
    /// nil.
    func change(_ count: Int) -> Change? {
        guard reachesToday, let record, record.lowerBound <= DayKey.of(day(2 * count)) else { return nil }
        return Change(total(count, back: 1), against: total(count, back: count + 1))
    }

    /// 무엇을 골랐든 모든 에이전트의 것.
    func shares(_ count: Int) -> [Share] {
        let keys = (0..<count).map { DayKey.of(day($0)) }
        return ActivityAgent.allCases.compactMap { agent -> Share? in
            guard let days = agents[agent.rawValue] else { return nil }
            return Share(agent: agent, tokens: keys.reduce(Int64(0)) { $0 + (days[$1] ?? 0) })
        }
    }

    /// 고른 에이전트의 것, 없으면 모두.
    func projects(_ count: Int) -> Projects {
        let keys = (0..<count).map { DayKey.of(day($0)) }
        var result = Projects(), named: [String: Int64] = [:], byAgent: [String: [ActivityAgent: Int64]] = [:], used: Set<String> = [], told: Set<String> = []
        for agent in ActivityAgent.allCases where picked == nil || picked == agent {
            guard let days = agents[agent.rawValue] else { continue }
            guard let byDay = projectTokens[agent.rawValue] else {
                let tokens = keys.reduce(Int64(0)) { $0 + (days[$1] ?? 0) }
                if tokens > 0 { result.untold.append(Share(agent: agent, tokens: tokens)) }
                continue
            }
            for key in keys {
                let tokens = days[key] ?? 0
                let parts = (byDay[key] ?? [:]).filter { $0.value > 0 }
                if tokens > 0 || !parts.isEmpty { used.insert(key) }
                if !parts.isEmpty { told.insert(key) }
                named.merge(parts, uniquingKeysWith: +)
                for (project, amount) in parts {
                    byAgent[project, default: [:]][agent, default: 0] += amount
                }
                result.unsorted += max(tokens - parts.values.reduce(0, +), 0)
            }
        }
        result.named = named.map { project, total in
            let shares = ActivityAgent.allCases.compactMap { agent -> Share? in
                guard let amount = byAgent[project]?[agent], amount > 0 else { return nil }
                return Share(agent: agent, tokens: amount)
            }
            return Projects.Project(name: project, tokens: total, shares: shares)
        }
            .sorted { $0.tokens == $1.tokens ? $0.name < $1.name : $0.tokens > $1.tokens }
        result.daysUsed = used.count
        result.daysTold = told.count
        return result
    }

    private static func hours(_ activity: ActivityReport, agent: ActivityAgent?, calendar: Calendar) -> Hours? {
        /// 대화의 한 줄에서 나온 두 가지 일은 한순간으로 센다.
        struct Moment: Hashable {
            let session: String
            let at: Date
        }
        let moments = Set((activity.events ?? []).filter { agent == nil || $0.agent == agent }
            .map { Moment(session: $0.session, at: $0.at) })
        guard let first = moments.map(\.at).min() else { return nil }
        var counts = Array(repeating: 0, count: 24)
        for moment in moments { counts[calendar.component(.hour, from: moment.at)] += 1 }
        return Hours(counts: counts, first: first, busiest: busiest(counts))
    }

    private static func busiest(_ counts: [Int]) -> Range<Int>? {
        let spans = (0...(counts.count - 3)).map { $0..<($0 + 3) }
        let sums = spans.map { counts[$0].reduce(0, +) }
        guard counts.reduce(0, +) >= 10, let most = sums.max() else { return nil }
        let best = Set(zip(spans, sums).filter { $0.1 == most }.compactMap { span, _ -> Range<Int>? in
            let used = span.filter { counts[$0] > 0 }
            guard let from = used.first, let to = used.last else { return nil }
            return from..<(to + 1)
        })
        return best.count == 1 ? best.first : nil
    }

    /// 토큰을 쓴 날이 이어진 수, 오늘까지. 오늘 아직 안 썼으면 어제까지. 아직 읽지 못한 어제가
    /// 있을 수 있으면 nil.
    var streak: (count: Int, since: Date, today: Bool)? {
        let usedToday = tokens(on: today) > 0
        let start = usedToday ? 0 : 1
        var back = start
        while tokens(on: day(back)) > 0 { back += 1 }
        guard back > start || reachesToday else { return nil }
        return (back - start, day(back - 1), usedToday)
    }

    /// 토큰이 없으면 0, 있으면 1~4. 제곱근이라 많이 쓴 하루가 나머지를 지우지 않는다.
    func level(_ day: Day) -> Int {
        guard day.tokens > 0, let peak else { return 0 }
        return min(4, 1 + Int((Double(day.tokens) / Double(peak.tokens)).squareRoot() * 4))
    }

    var workToday: DayWork? {
        if let recorded = work.last.flatMap({ $0 }) { return recorded }
        guard reachesToday else { return nil }
        return DayWork(sessions: 0, seconds: 0)
    }

    var workYesterday: DayWork? { work.count > 1 ? work[work.count - 2] : nil }

    static func percent(_ part: Int64, of whole: Int64) -> String {
        guard part > 0, whole > 0 else { return "0%" }
        let percent = Double(part) / Double(whole) * 100
        if percent < 1 { return "<1%" }
        if percent > 99, part < whole { return ">99%" }
        return "\(Int(percent.rounded()))%"
    }

    static func duration(_ minutes: Int) -> String {
        let hours = minutes / 60
        return hours > 0 ? L("\(hours)시간 \(minutes % 60)분", "\(hours)h \(minutes % 60)m") : L("\(minutes)분", "\(minutes)m")
    }
}
