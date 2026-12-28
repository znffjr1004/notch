import AppKit
import SwiftUI

/// Agents 탭이 시간, 토큰 수, 날짜를 앱의 언어로 적는 법.
enum AgentFigures {
    /// "8분 전", 시스템이 아니라 앱의 언어로(한국어 노치에 "8 minutes ago" 가 떴다).
    static func ago(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named).locale(Locale(identifier: L("ko_KR", "en_US"))))
    }

    /// "12월 24일"
    static func day(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: date)
        return L("\(parts.month ?? 1)월 \(parts.day ?? 1)일", "\(shortMonthName(parts.month ?? 1)) \(parts.day ?? 1)")
    }

    /// 노치의 모든 토큰 수: "8,421", "3.41만", "34.5만", "340만", "1.09억", 영어로는
    /// "8,421", "34.5K", "3.41M", "1.09B". 유효 숫자 셋으로 반올림한다: 소수 한 자리로 자르면 1.09억이 1억으로 읽힌다.
    static func count(_ value: Int) -> String {
        // 한국어는 만 단위로 끊는다.
        let korean = L("ko", "en") == "ko"
        let units: [(Double, String)] = korean ? [(1e8, "억"), (1e4, "만")] : [(1e9, "B"), (1e6, "M"), (1e3, "K")]
        guard let (size, unit) = units.first(where: { Double(value) >= $0.0 }) else { return value.formatted() }
        let scaled = Double(value) / size
        let digits = scaled < 10 ? 2 : scaled < 100 ? 1 : 0
        return scaled.formatted(.number.precision(.fractionLength(0...digits))) + unit
    }
}

/// 기록을 좁혀 보는 종류.
enum HistoryType: CaseIterable {
    case asked, finished, started, failed, stopped

    var title: String {
        switch self {
        case .asked: L("질문", "Questions")
        case .finished: L("완료", "Done")
        case .started: L("시작", "Started")
        case .failed: L("오류", "Error")
        case .stopped: L("중단", "Stopped")
        }
    }

    var symbol: String {
        switch self {
        case .asked: "bubble.left.fill"
        case .finished: "checkmark.circle.fill"
        case .started: "play.fill"
        case .failed: "exclamationmark.circle.fill"
        case .stopped: "stop.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .asked: NotchPalette.waiting
        case .finished: NotchPalette.done
        case .started: Self.violet
        case .failed: NotchPalette.danger
        case .stopped: NotchPalette.ink.opacity(0.6)
        }
    }

    private static let violet = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.71, green: 0.64, blue: 1, alpha: 1) : NSColor(red: 0.42, green: 0.32, blue: 0.82, alpha: 1)
    })
}

/// 기록의 한 줄: 세션에서 일어난 일.
struct HistoryEntry: Identifiable, Equatable {
    let id: String
    /// 세션의 이름(`AgentActivityLog.Finish.sessionKey`).
    let session: String
    let agent: ActivityAgent
    let title: String
    let line: String
    let type: HistoryType
    /// 종류보다 더 말해 주는 것이 있을 때의 상태.
    var mark: String?
    let at: Date

    init(_ event: SessionEvent) {
        let ok = event.ok == true
        (line, type, mark) = switch event.kind {
        case .started: (event.text ?? L("작업 시작", "Started"), .started, nil)
        case .finished: (event.text ?? L("작업 완료", "Finished"), .finished, nil)
        case .stopped: (L("작업 중단", "Stopped"), .stopped, nil)
        case .failed: (event.text ?? L("오류로 끝남", "Ended with an error"), .failed, nil)
        case .asked: (event.text ?? L("질문", "Question"), .asked, nil)
        case .build: (ok ? L("빌드 성공", "Build succeeded") : L("빌드 실패", "Build failed"), ok ? .finished : .failed, L("빌드", "Build"))
        case .test: (Self.tests(event), ok ? .finished : .failed, L("테스트", "Tests"))
        }
        id = event.id
        session = event.session
        agent = event.agent
        title = event.title
        at = event.at
    }

    private static func tests(_ event: SessionEvent) -> String {
        if let failed = event.failed, failed > 0 {
            let all = failed + (event.passed ?? 0)
            return L("테스트 \(all)개 중 \(failed)개 실패", "\(failed) of \(all) tests failed")
        }
        if let passed = event.passed, passed > 0 { return L("테스트 \(passed)개 통과", "\(passed) tests passed") }
        return event.ok == true ? L("테스트 통과", "Tests passed") : L("테스트 실패", "Tests failed")
    }
}

/// 기록이 늘어놓는 것. 보이는 동안에만 읽고, 다음에 열 때를 위해 남겨 둔다.
@MainActor
final class HistoryFeed: ObservableObject {
    static let shared = HistoryFeed()

    /// 새것부터. 대화 파일을 한 번 읽기 전에는 nil.
    @Published private var read: [HistoryEntry]?

    private init() {}

    /// 그전에는 완료만.
    var entries: [HistoryEntry] { read ?? AgentActivityFeed.shared.finishes().map(HistoryEntry.init) }

    func follow() async {
        while !Task.isCancelled {
            let next = await AgentActivityFeed.shared.history().map(HistoryEntry.init)
            guard !Task.isCancelled else { return }
            if next != read { read = next }
            try? await Task.sleep(for: .seconds(60))
        }
    }
}

/// 기록: 왼쪽에서 날짜와 종류를 고르고, 오른쪽에 그때 일어난 일을 보여 준다.
struct AgentHistoryView: View {
    /// nil 이면 모든 에이전트.
    let agent: ActivityAgent?
    /// 세션 탭에 행이 있는 세션: 여기서 세션 화면이 열린다. 나머지는 자기 앱이나 터미널로 간다.
    let listed: [String: SessionDetailTarget]
    let openSession: (SessionDetailTarget) -> Void
    let onLeave: () -> Void
    @ObservedObject private var feed = HistoryFeed.shared
    @ObservedObject private var log = AgentActivityLog.shared
    @ObservedObject private var settings = AppSettings.shared
    @AppStorage("historyOrder") private var order = "time"
    @StateObject private var resumer = SessionResumer()
    /// nil 이면 오늘, 날짜가 바뀌면 그다음 날.
    @State private var picked: Date?
    /// 넘겨 본 달. 날을 고르면 지운다.
    @State private var browsed: Date?
    @State private var type: HistoryType?

    private func isOn(_ agent: ActivityAgent) -> Bool {
        switch agent {
        case .claude: settings.showSourceClaudeCode
        case .codex: settings.showSourceCodex
        }
    }

    var body: some View {
        let calendar = Calendar.current, today = calendar.startOfDay(for: Date()), day = picked ?? today
        let days = Dictionary(grouping: feed.entries.filter { agent == nil ? isOn($0.agent) : $0.agent == agent }) {
            calendar.startOfDay(for: $0.at)
        }
        let entries = days[day] ?? []
        let shown = entries.filter { type == nil || $0.type == type }
        HStack(alignment: .top, spacing: 14) {
            ScrollView(.vertical) {
                VStack(spacing: 6) {
                    month(days.mapValues(\.count), day: day, today: today)
                    HistoryTypes(counts: Dictionary(grouping: entries, by: \.type).mapValues(\.count), picked: $type)
                        .padding(.top, 3)
                }
                .padding(1)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .padding(-1)
            .frame(width: 232)
            VStack(spacing: 6) {
                NotchHeading(title: title(day, today: today), count: shown.isEmpty ? nil : shown.count) {
                    NotchChoice(options: [("time", L("시간순", "By Time")), ("session", L("세션별", "By Session"))],
                                selection: order) { order = $0 }
                }
                timeline(shown)
            }
        }
        .task(id: log.finishes.first?.id) { await feed.follow() }
    }

    private func title(_ day: Date, today: Date) -> String {
        if day == today { return L("오늘", "Today") }
        if day == Calendar.current.date(byAdding: .day, value: -1, to: today) { return L("어제", "Yesterday") }
        return AgentFigures.day(day)
    }

    // MARK: 달력

    @ViewBuilder
    private func month(_ counts: [Date: Int], day: Date, today: Date) -> some View {
        let first = Self.month(of: min(counts.keys.min() ?? day, day)), last = Self.month(of: today)
        let month = min(max(Self.month(of: browsed ?? day), first), last)
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: month)
        NotchHeading(title: L("\(String(parts.year ?? 0))년 \(parts.month ?? 1)월", "\(shortMonthName(parts.month ?? 1)) \(String(parts.year ?? 0))")) {
            HStack(spacing: 2) {
                if day != today || month != last {
                    Button { show(nil) } label: {
                        Text(L("오늘", "Today"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(NotchPalette.ink.opacity(0.92))
                            .padding(.horizontal, 4)
                            .frame(height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if first < last {
                    step(-1, from: month, enabled: month > first)
                    step(1, from: month, enabled: month < last)
                }
            }
        }
        HistoryCalendar(month: month, counts: counts, picked: day) { show($0 == today ? nil : $0) }
    }

    private static func month(of day: Date) -> Date { Calendar.current.dateInterval(of: .month, for: day)?.start ?? day }

    private func show(_ day: Date?) {
        withAnimation(.smooth(duration: 0.25)) {
            picked = day
            browsed = nil
        }
    }

    private func step(_ months: Int, from month: Date, enabled: Bool) -> some View {
        Button {
            withAnimation(.smooth(duration: 0.25)) { browsed = Calendar.current.date(byAdding: .month, value: months, to: month) }
        } label: {
            Image(systemName: months < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(NotchPalette.ink.opacity(enabled ? 0.7 : 0.25))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(months < 0 ? L("이전 달", "Previous Month") : L("다음 달", "Next Month"))
    }

    // MARK: 타임라인

    private func timeline(_ entries: [HistoryEntry]) -> some View {
        Group {
            if entries.isEmpty {
                Text(L("기록 없음", "No history"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(NotchPalette.ink.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        if order == "session" {
                            ForEach(Self.bySession(entries), id: \.id) { session in
                                NotchHeading(title: session.entries[0].title, count: session.entries.count)
                                    .padding(.horizontal, 6)
                                    .padding(.top, 6)
                                rows(session.entries, named: false)
                            }
                        } else {
                            rows(entries, named: true)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .notchTile()
    }

    /// 마지막으로 일이 있던 세션부터.
    private static func bySession(_ entries: [HistoryEntry]) -> [(id: String, entries: [HistoryEntry])] {
        Dictionary(grouping: entries, by: \.session).map { (id: $0.key, entries: $0.value) }
            .sorted { $0.entries[0].at > $1.entries[0].at }
    }

    private func rows(_ entries: [HistoryEntry], named: Bool) -> some View {
        ForEach(entries) { entry in
            let target = listed[entry.session]
            let place = target == nil ? AgentActivityFeed.shared.place(of: entry.session) : nil
            Button {
                if let target { openSession(target) } else if let place { resumer.resume(entry.session, place, onLeave: onLeave) }
            } label: {
                HistoryRow(entry: entry, named: named, note: resumer.note?.session == entry.session ? resumer.note : nil,
                           first: entry.id == entries.first?.id, last: entry.id == entries.last?.id)
            }
            .buttonStyle(NotchHoverButtonStyle(cornerRadius: 14))
            .allowsHitTesting(target != nil || place != nil)
            .help(place?.help ?? (target == nil ? "" : L("세션 화면 열기", "Open the session")))
        }
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    /// 세션 제목도 적는다. 묶음에서는 제목이 이미 위에 있다.
    let named: Bool
    let note: SessionResumer.Note?
    let first: Bool
    let last: Bool

    private static let height: CGFloat = 44, badge: CGFloat = 24

    var body: some View {
        HStack(spacing: 10) {
            Text(entry.at, format: Self.clock)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(NotchPalette.ink.opacity(0.5))
                .frame(width: 34)
            AgentMark(agent: entry.agent, size: 13)
                .frame(width: Self.badge, height: Self.badge)
                .background(NotchPalette.ink.opacity(0.1), in: Circle())
                .background {
                    VStack(spacing: Self.badge) {
                        Rectangle().opacity(first ? 0 : 1)
                        Rectangle().opacity(last ? 0 : 1)
                    }
                    .foregroundStyle(NotchPalette.ink.opacity(0.16))
                    .frame(width: 1, height: Self.height)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(named ? entry.title : entry.line)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(NotchPalette.ink)
                if named {
                    Text(entry.line)
                        .font(.system(size: 11.5))
                        .foregroundStyle(NotchPalette.ink.opacity(0.6))
                }
            }
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                Image(systemName: note?.symbol ?? entry.type.symbol).font(.system(size: 10))
                Text(note?.text ?? entry.mark ?? entry.type.title).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(note != nil ? NotchPalette.done : entry.type.color)
            .fixedSize()
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .accessibilityElement(children: .combine)
    }

    private static let clock = Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .autoupdatingCurrent, calendar: .autoupdatingCurrent)
}

/// 한 달의 날들, 월요일부터. 일이 있는 날에는 점이 있고 고를 수 있다.
private struct HistoryCalendar: View {
    /// 그 달의 첫날.
    let month: Date
    let counts: [Date: Int]
    let picked: Date
    let pick: (Date) -> Void

    private static let row: CGFloat = 25

    private var weeks: [[Date?]] {
        let calendar = Calendar.current
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        let lead = (calendar.component(.weekday, from: month) + 5) % 7
        let days = [Date?](repeating: nil, count: lead) + (0..<count).map { calendar.date(byAdding: .day, value: $0, to: month) }
        return stride(from: 0, to: days.count, by: 7).map { start in
            (0..<7).map { start + $0 < days.count ? days[start + $0] : nil }
        }
    }

    var body: some View {
        let weeks = weeks, names = Array(L("월화수목금토일", "MTWTFSS"))
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(names.indices, id: \.self) { column in
                    Text(String(names[column]))
                        .font(.system(size: 10))
                        .foregroundStyle(NotchPalette.ink.opacity(0.45))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 20)
            .accessibilityHidden(true)
            ForEach(weeks.indices, id: \.self) { week in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        Group {
                            if let day = weeks[week][column] { cell(day) } else { Color.clear }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.row)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .notchTile()
    }

    private func cell(_ day: Date) -> some View {
        let count = counts[day] ?? 0, isPicked = day == picked
        return Button { pick(day) } label: {
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.system(size: 12, weight: isPicked ? .bold : .regular))
                .monospacedDigit()
                .foregroundStyle(isPicked ? NotchPalette.inkInverse : NotchPalette.ink.opacity(count > 0 ? 1 : 0.4))
                .background { if isPicked { Circle().fill(NotchPalette.ink.opacity(0.92)).frame(width: 23, height: 23) } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if count > 0, !isPicked { Circle().fill(NotchPalette.ink.opacity(0.92)).frame(width: 3, height: 3) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(count > 0)
        .accessibilityLabel(AgentFigures.day(day))
        .accessibilityValue(count > 0 ? L("기록 \(count)건", "History: \(count)") : L("기록 없음", "No history"))
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// 그날 있던 일을 종류마다 센 것. 하나를 고르면 나머지는 빠진다.
private struct HistoryTypes: View {
    let counts: [HistoryType: Int]
    /// nil 이면 모두.
    @Binding var picked: HistoryType?

    var body: some View {
        // 중단 has a row only on a day with one.
        let types = HistoryType.allCases.filter { $0 != .stopped || counts[$0] != nil || picked == $0 }
        VStack(spacing: 0) {
            row(nil, count: counts.values.reduce(0, +))
            ForEach(types, id: \.self) { row($0, count: counts[$0] ?? 0) }
        }
        .padding(5)
        .notchTile()
    }

    private func row(_ type: HistoryType?, count: Int) -> some View {
        let isPicked = picked == type
        return Button { withAnimation(.smooth(duration: 0.25)) { picked = type } } label: {
            HStack(spacing: 8) {
                Image(systemName: type?.symbol ?? "list.bullet")
                    .font(.system(size: 11))
                    .foregroundStyle(type?.color ?? NotchPalette.ink.opacity(0.92))
                    .frame(width: 16)
                Text(type?.title ?? L("전체 활동", "All Activity"))
                    .foregroundStyle(isPicked ? NotchPalette.ink.opacity(0.92) : NotchPalette.ink)
                Spacer(minLength: 0)
                Text("\(count)")
                    .monospacedDigit()
                    .foregroundStyle(NotchPalette.ink.opacity(0.55))
            }
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(height: 25)
            .background { if isPicked { RoundedRectangle(cornerRadius: 11, style: .continuous).fill(NotchPalette.ink.opacity(0.92).opacity(0.16)) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}
