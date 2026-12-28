import Foundation

/// 통계's numbers (`ActivityMetrics`). Days and hours are the device's, so the checks run once in
/// each of a few time zones, each in a process of its own: a zone is read once.
@main
struct ActivityMetricsChecks {
    static let zones = ["Asia/Seoul", "America/New_York", "Asia/Kolkata"]

    static func main() throws {
        if let zone = CommandLine.arguments.dropFirst().first {
            NSTimeZone.default = TimeZone(identifier: zone)!
            projects()
            hours()
            midnight()
            return
        }
        for zone in zones {
            let run = Process()
            run.executableURL = Bundle.main.executableURL
            run.arguments = [zone]
            try run.run()
            run.waitUntilExit()
            guard run.terminationStatus == 0 else { fatalError("Failed in \(zone)") }
        }
        print("ActivityMetricsChecks: all passed")
    }

    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    static func key(_ day: Int) -> String { String(format: "2026-12-%02d", day) }

    static func report(_ days: [String: [String: Int64]], projects: [String: [String: [String: Int64]]] = [:]) -> ActivityReport {
        ActivityReport(days: days, reading: false, events: nil, work: [:], projectTokens: projects)
    }

    static func metrics(_ activity: ActivityReport, _ agent: ActivityAgent? = nil) -> ActivityMetrics {
        ActivityMetrics(activity, asked: at(23, 12), agent: agent, now: at(23, 12))
    }

    static func event(_ session: String, _ agent: ActivityAgent, _ kind: SessionEvent.Kind, _ at: Date) -> SessionEvent {
        SessionEvent(id: "\(session)#\(kind)\(at.timeIntervalSince1970)", session: session, agent: agent, title: "", kind: kind, at: at)
    }

    static let days: [String: [String: Int64]] = [
        "claude": [key(23): 100, key(22): 100, key(20): 50, key(1): 1_000],
        "codex": [key(23): 40, key(21): 10],
    ]

    /// Claude's 22nd is told in part, its 20th and 1st not at all, nor Codex's 21st.
    static let told = report(days, projects: [
        "claude": [key(23): ["a": 60, "b": 40], key(22): ["a": 70]],
        "codex": [key(23): ["b": 40]],
    ])

    static func projects() {
        let week = metrics(told).projects(7)
        precondition(week.named.map(\.name) == ["a", "b"] && week.named.map(\.tokens) == [130, 80], "Added up over days and agents, the most used first")
        precondition(week.named[1].shares.map(\.agent) == [.claude, .codex] && week.named[1].shares.map(\.tokens) == [40, 40], "Each agent's part of a project")
        precondition(week.unsorted == 90 && week.untold.isEmpty, "What a day has beyond its projects is unsorted")
        precondition(week.whole == metrics(told).total(7), "The parts add up to the week's tokens")
        precondition(week.daysUsed == 4 && week.daysTold == 2, "Days with a project among the days used")

        let month = metrics(told).projects(30)
        precondition(month.whole == metrics(told).total(30) && month.unsorted == 1_090, "30 days")

        let codex = metrics(told, .codex).projects(7)
        precondition(codex.named.map(\.name) == ["b"] && codex.whole == 50 && codex.unsorted == 10 && codex.daysTold == 1 && codex.daysUsed == 2,
                     "The picked agent alone")
        let untold = metrics(report(days)).projects(7)
        precondition(untold.named.isEmpty && untold.untold.map(\.agent) == [.claude, .codex] && untold.whole == metrics(told).total(7),
                     "Not told by project yet: each agent stands apart")
        precondition(metrics(report(["claude": [key(1): 5]], projects: ["claude": [:]])).projects(7).whole == 0, "Nothing used in the week")
        precondition(metrics(report([:])).isEmpty && metrics(report([:])).projects(7).whole == 0, "Nothing at all")
    }

    static func hours() {
        var activity = report(days)
        activity.events = [
            event("x", .claude, .started, at(22, 14)), event("x", .claude, .asked, at(22, 14)),
            event("y", .codex, .finished, at(21, 14)), event("y", .codex, .asked, at(21, 15)),
            event("x", .claude, .finished, at(20, 23, 59)), event("x", .claude, .started, at(20, 0)),
        ]
        let hours = metrics(activity).hours!
        precondition(hours.total == 5 && hours.counts.count == 24 && [0, 14, 15, 23].map { hours.counts[$0] } == [1, 2, 1, 1],
                     "One moment of a session counts once")
        precondition(hours.first == at(20, 0), "Since the first event received")
        precondition(hours.busiest == nil, "Too few events for a busiest time")
        precondition(metrics(activity, .codex).hours!.total == 2, "The picked agent's events")

        activity.events = (0..<8).map { event("x", .claude, .started, at(22, 14, $0)) }
            + (0..<4).map { event("x", .claude, .finished, at(22, 15, $0)) } + [event("x", .claude, .asked, at(22, 3))]
        precondition(metrics(activity).hours!.busiest == 14..<16, "The busiest time leaves out its empty hour")
        precondition(metrics(activity, .codex).hours == nil, "An agent without events")
        activity.events = (0..<6).flatMap { [event("x", .claude, .started, at(22, 3, $0)), event("x", .claude, .started, at(22, 14, $0))] }
        precondition(metrics(activity).hours!.busiest == nil, "Two times as busy: neither is named")

        activity.events = []
        precondition(metrics(activity).hours == nil, "No events")
        activity.events = nil
        precondition(metrics(activity).hours == nil, "Not read yet")
    }

    /// Asked for before midnight and drawn after it.
    static func midnight() {
        let late = ActivityMetrics(told, asked: at(22, 23, 59), agent: nil, now: at(24, 0, 1))
        precondition(!late.reachesToday && late.workToday == nil, "Today is missing then, not 0")
    }
}
