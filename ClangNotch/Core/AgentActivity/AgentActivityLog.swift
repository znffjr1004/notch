import Foundation

/// 앱이 도는 동안 끝난 턴: 7일 치의 세션 수와 작업 시간, 세션마다 마지막 완료. UserDefaults 에 둔다.
/// 업스트림 `AgentActivityLog` 와 같은 키를 써서, 그 앱이 남긴 것도 이어 읽는다.
@MainActor
final class AgentActivityLog: ObservableObject {
    static let shared = AgentActivityLog()

    struct Day: Codable, Equatable {
        /// 이 Mac 의 시간대로 yyyy-MM-dd.
        var date: String
        /// 그날 턴을 끝낸 세션(`Finish.sessionKey`).
        var sessions: [String] = []
        /// 그 턴들이 걸린 시간의 합(초).
        var seconds: Double = 0
    }

    struct Finish: Codable, Equatable, Identifiable {
        var id = UUID()
        let agent: ActivityAgent
        let sessionId: String
        /// Claude 의 대화 id: 데스크톱 앱과 `claude --resume` 이 받는 것.
        var conversationId: String?
        var title: String
        /// Claude 나 Codex 앱에서 돌았다: 그 앱이 다시 연다. 아니면 터미널이나 에디터.
        var inApp: Bool
        /// 마지막 답의 첫 줄.
        var headline: String?
        var finished: Date
        /// 대화 파일. SSH 호스트의 세션이면 nil.
        var transcript: String?

        /// 기록에서 세션을 가리키는 이름. 대화 파일로 찾은 세션(`SessionArchive.Entry.id`)과 같은 꼴이다.
        var sessionKey: String { "\(agent.rawValue):\(conversationId ?? sessionId)" }
    }

    /// 읽지 못하는 항목(업스트림 앱의 Gemini) 하나 때문에 나머지까지 잃지 않는다.
    private struct Saved: Decodable {
        let finish: Finish?
        init(from decoder: Decoder) { finish = try? Finish(from: decoder) }
    }

    /// 일이 있던 날만, 오래된 것부터.
    @Published private(set) var days: [Day]
    /// 새것부터.
    @Published private(set) var finishes: [Finish]

    private static let daysKey = "agentActivityDays"
    private static let finishesKey = "agentActivityFinishes"
    private static let keptDays = 7
    private static let keptFinishes = 60

    private let defaults: UserDefaults
    private let now: () -> Date

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        // 데모는 실제 기록을 읽지도 쓰지도 않는다: 이 Mac 의 세션 제목이 화면에 나온다.
        if DemoMode.isActive {
            (days, finishes) = Self.demoHistory()
            return
        }
        let decoder = JSONDecoder()
        days = defaults.data(forKey: Self.daysKey).flatMap { try? decoder.decode([Day].self, from: $0) } ?? []
        finishes = defaults.data(forKey: Self.finishesKey).flatMap { try? decoder.decode([Saved].self, from: $0) }?
            .compactMap(\.finish) ?? []
    }

    func record(_ turn: CompletedTurn, agent: ActivityAgent, conversationId: String?, title: String, inApp: Bool, transcript: URL?) {
        guard !DemoMode.isActive else { return }
        let entry = Finish(agent: agent, sessionId: turn.sessionId, conversationId: conversationId, title: title, inApp: inApp,
                           headline: turn.headline, finished: now(), transcript: transcript?.path)
        let date = DayKey.of(now())
        var today = days.last { $0.date == date } ?? Day(date: date)
        if !today.sessions.contains(entry.sessionKey) { today.sessions.append(entry.sessionKey) }
        today.seconds += max(0, turn.elapsed ?? 0)
        let first = DayKey.of(Calendar.current.date(byAdding: .day, value: 1 - Self.keptDays, to: now()) ?? now())
        days = days.filter { $0.date >= first && $0.date != date } + [today]
        finishes = Array(([entry] + finishes.filter { $0.sessionKey != entry.sessionKey }).prefix(Self.keptFinishes))
        let encoder = JSONEncoder()
        defaults.set(try? encoder.encode(days), forKey: Self.daysKey)
        defaults.set(try? encoder.encode(finishes), forKey: Self.finishesKey)
    }

    private static func demoHistory() -> ([Day], [Finish]) {
        let shapes: [(back: Int, sessions: Int, hours: Double)] = [(6, 4, 2.1), (5, 5, 3.4), (4, 2, 0.8), (3, 6, 4.2), (1, 3, 1.6), (0, 6, 3.2)]
        let days = shapes.map { shape in
            Day(date: DayKey.of(Calendar.current.date(byAdding: .day, value: -shape.back, to: Date()) ?? Date()),
                sessions: (0..<shape.sessions).map { "demo:\($0)" }, seconds: shape.hours * 3600)
        }
        let finished: [(ActivityAgent, String, String, Double)] = [
            (.claude, "Fix flaky checkout test", "The checkout test no longer races the cart fetch.", 4),
            (.codex, "Add --json output", "Every command now takes --json.", 18),
            (.claude, "Speed up invoice export", "Export runs in 1.2 s, down from 9 s.", 47),
            (.codex, "Dark mode for settings", "Settings follow the system appearance.", 95),
        ]
        return (days, finished.map { agent, title, headline, minutes in
            Finish(agent: agent, sessionId: "demo-finished-\(title)", title: title, inApp: agent == .claude, headline: headline,
                   finished: Date().addingTimeInterval(-minutes * 60))
        })
    }
}
