import Foundation

/// 날짜 키("yyyy-MM-dd"). 토큰 장부와 완료 기록이 같이 쓴다.
enum DayKey {
    static func of(_ date: Date) -> String { DayKeys().day(seconds: date.timeIntervalSince1970) }
}

/// 통계가 그리는 것. 통계가 보이는 동안에만 읽고, 다음에 열 때를 위해 남겨 둔다.
@MainActor
final class StatisticsFeed: ObservableObject {
    static let shared = StatisticsFeed()

    @Published private(set) var metrics: ActivityMetrics?
    @Published private(set) var isReading = false
    private var activity: ActivityReport?
    private var asked = Date()
    private var agent: ActivityAgent?

    private init() {}

    func show(_ agent: ActivityAgent?) {
        self.agent = agent
        rebuild()
    }

    /// 장부가 읽기 시작하고 끝날 때마다 다시 부른다.
    func follow() async {
        while !Task.isCancelled {
            if activity?.events == nil {
                // 처음에는 대화 파일이 더 오래 걸린다: 토큰은 기다리지 않는다.
                take(await AgentActivityFeed.shared.report(events: false))
            }
            take(await AgentActivityFeed.shared.report(events: true))
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func take(_ next: ActivityReport) {
        guard !Task.isCancelled else { return }
        activity = next
        asked = Date()
        isReading = next.reading
        rebuild()
    }

    private func rebuild() {
        metrics = activity.map { ActivityMetrics($0, asked: asked, agent: agent, now: Date(), weekCount: 52) }
    }
}
