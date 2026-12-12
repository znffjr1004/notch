// Claude 와 Codex 사용량 카드가 공유하는 사용량 막대와 페이스 줄, Claude 사용량 카드 자체, Claude 사용량 설정,
// 그리고 파일 끝에 있는 Codex 사용량 카드(`CodexUsageNotchSection`).

import SwiftUI

/// 현재 속도로 사용량이 어디로 향하는지를 CodeIsland 의 사용량 카드처럼 보여 준다: 리셋 전에 창이 바닥나는 때,
/// 아니면 대략 어디쯤에서 끝나는지.
///
/// 속도는 창 전체의 평균과 최근 측정값(창의 마지막 15%: 5시간 중 45분, 일주일 중 약 하루)을 섞어 구한다. 그래서 창 초반의
/// 급증이 몇 시간이나 "빠름"으로 읽히는 일이 없고, 지금 막 시작된 급증은 평균이 따라잡기 전에 드러난다. 측정값이
/// 10분어치가 쌓이기 전에는 단순 평균이다.
/// 하루 이하의 창에서는 10분 동안 변하지 않은 퍼센트는 지금 아무도 쓰지 않는다는 뜻이므로 그 자리에 둔다: 평균만 쓰면
/// 5시간 창의 첫 26분에 4% 였던 것이 에이전트가 놀고 있는데도 "리셋 때 약 49%"가 됐다. 주간 창에는 이 규칙을 적용하지
/// 않는다: 꾸준히 써도 한 시간 남짓에 1포인트씩 움직이는 데다, 이 규칙이 예측을 ~100% 와 현재 값 사이에서 뒤집었다.
/// 측정값은 실행을 넘어 보관된다.
@MainActor
enum UsagePace {
    private static let recentShare = 0.15
    private static let minimumSpan: TimeInterval = 10 * 60
    /// 한 구간 전체를 본 뒤 최근 속도에 두는 가중치. 나머지는 평균에 둔다.
    private static let recentWeight = 0.7
    private static let storageKey = "usagePaceHistory2"
    /// series 이전의 기록: 주간 한도와 모델별 한도의 측정값이 섞여 고칠 수 없다(업스트림 fba1652).
    private static let oldStorageKey = "usagePaceHistory"

    private struct Reading: Codable {
        let at: Date
        let percent: Double
    }

    /// 창별 측정값(series·창의 길이·리셋 시각 기준). 퍼센트가 움직였을 때만 보관한다.
    /// series 는 에이전트와 한도("claude.10080", "claude.Fable"): Claude 의 주간 한도와 모델별 한도는 길이와 리셋이 같아
    /// 그것만으로 키를 만들면 측정값이 섞여(58, 28, 58…) 최근 속도가 하루 30포인트쯤 빠르게 나왔다(업스트림 fba1652).
    /// 데모는 지어낸 창을 저장하지도 읽지도 않는다: 저장되면 진짜 창을 밀어냈다(업스트림 baeac87).
    private static var history: [String: [Reading]] = {
        UserDefaults.standard.removeObject(forKey: oldStorageKey)
        guard !DemoMode.isActive, let data = UserDefaults.standard.data(forKey: storageKey) else { return [:] }
        return (try? JSONDecoder().decode([String: [Reading]].self, from: data)) ?? [:]
    }()
    /// 보관하는 창의 최대 개수. 넘으면 리셋이 지난 창부터, 그다음 마지막 측정이 가장 오래된 창부터 지운다.
    private static let historyLimit = 16

    /// 리셋이 지난 창을 지우고, 그래도 `historyLimit` 를 넘으면 마지막 측정이 가장 오래된 창부터 지운다.
    /// 예전에는 8개를 넘으면 "아무" 창이나 지웠다: 화면에 보이는 창이 지워지면 예측이 평균으로 떨어지고, 다음 redraw 에
    /// 다시 더해지며 다른 창을 밀어내 매번 기록 전체를 다시 저장했다(업스트림 baeac87, 2026-11-16).
    private static func prune(keeping key: String, now: Date) {
        for other in history.keys where other != key {
            // "<series>|<window>-<reset / 300>": 리셋이 한 칸 지나면 끝난 창.
            guard let bucket = other.split(separator: "-").last.flatMap({ Double($0) }) else { continue }
            if (bucket + 1) * 300 < now.timeIntervalSince1970 { history[other] = nil }
        }
        while history.count > historyLimit,
              let oldest = history.filter({ $0.key != key })
                .min(by: { ($0.value.last?.at ?? .distantPast) < ($1.value.last?.at ?? .distantPast) })?.key {
            history[oldest] = nil
        }
    }

    /// 초당 퍼센트.
    private static func rate(series: String, percent: Double, resetsAt: Date, window: TimeInterval, elapsed: TimeInterval) -> Double {
        let average = percent / elapsed
        // 리셋 시각은 측정 사이에 몇 초씩 흔들린다. 5분이면 창을 구분하기에 충분하다.
        // 내림이 아닌 반올림: Claude 의 주간 리셋은 한 번은 23:59:59.5, 다음엔 00:00:00 으로 읽히는데, 내림하면 경계에서
        // 서로 다른 두 키로 갈라졌다.
        let key = "\(series)|\(Int(window))-\(Int((resetsAt.timeIntervalSince1970 / 300).rounded()))"
        let now = Date()
        var readings = history[key] ?? []
        if readings.last?.percent != percent {
            readings.append(Reading(at: now, percent: percent))
            readings.removeAll { now.timeIntervalSince($0.at) > window }
            history[key] = readings
            prune(keeping: key, now: now)
            if !DemoMode.isActive, let data = try? JSONEncoder().encode(history) {
                UserDefaults.standard.set(data, forKey: storageKey)
            }
        }

        guard let first = readings.first, now.timeIntervalSince(first.at) >= minimumSpan else { return average }
        if window <= 86_400, let last = readings.last, now.timeIntervalSince(last.at) >= minimumSpan { return 0 }
        let recentSpan = window * recentShare
        let span = min(recentSpan, now.timeIntervalSince(first.at))
        // `span` 전 시점의 퍼센트: 그 시각 이전(또는 같은 시각)의 마지막 측정값.
        let then = readings.last { $0.at <= now.addingTimeInterval(-span) }?.percent ?? first.percent
        let recent = max(0, percent - then) / span
        let weight = recentWeight * span / recentSpan
        return weight * recent + (1 - weight) * average
    }

    /// 리셋 때 현재 속도로 사용량이 도달할 막대 위 0–1 지점(먼저 바닥나면 끝). 눈금용이다. 예측이 있을 때만: 막 시작된
    /// 창이나 쓰지 않은 한도는 평범한 막대를 보여 준다.
    static func projectedFraction(series: String, percent: Double, resetsAt: Date?, window: TimeInterval) -> Double? {
        guard let resetsAt, summary(series: series, percent: percent, resetsAt: resetsAt, window: window) != nil else { return nil }
        let remaining = resetsAt.timeIntervalSinceNow
        let rate = rate(series: series, percent: percent, resetsAt: resetsAt, window: window, elapsed: window - remaining)
        return min(percent + rate * remaining, 100) / 100
    }

    /// 리셋 때 80% 미만이면 여유, 80% 부터는 약간 빠름, 리셋 전에 한도에 닿으면 빠름.
    enum Tier {
        case easy, brisk, fast

        var label: String {
            switch self {
            case .easy: return L("여유", "Easy")
            case .brisk: return L("약간 빠름", "A bit fast")
            case .fast: return L("빠름", "Fast")
            }
        }

        var color: Color {
            switch self {
            case .easy: return .green
            case .brisk: return .yellow
            case .fast: return .red
            }
        }
    }

    static func summary(series: String, percent: Double, resetsAt: Date?, window: TimeInterval) -> (tier: Tier, detail: String)? {
        guard let resetsAt, percent >= 1, percent < 100 else { return nil }
        let remaining = resetsAt.timeIntervalSinceNow
        let elapsed = window - remaining
        // 창 초반에는 속도가 잡음이다.
        guard remaining > 0, elapsed > window * 0.05 else { return nil }
        let rate = rate(series: series, percent: percent, resetsAt: resetsAt, window: window, elapsed: elapsed)
        // 리셋 직전에야 한도에 닿는 것은 경고가 아니라 "리셋 때 약 100%"이다: 5d 9h 뒤에 리셋되는데 옆에 "5d 9h 뒤 한도 도달"이라고
        // 써 봐야 아무 말도 되지 않았다. 창의 5%(5시간 중 15분, 일주일 중 8시간) 이상 일찍 닿아야 한다.
        if rate > 0, (100 - percent) / rate < remaining - window * 0.05 {
            let timeToFull = (100 - percent) / rate
            return (.fast, L("\(duration(timeToFull)) 뒤 한도 도달", "limit in \(duration(timeToFull))"))
        }
        let projected = min(100, Int((percent + rate * remaining).rounded()))
        return (projected >= 80 ? .brisk : .easy, L("리셋 때 약 \(projected)%", "about \(projected)% at reset"))
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(seconds / 60))
        if minutes < 60 { return L("\(minutes)분", "\(minutes)m") }
        if minutes < 1_440 { return L("\(minutes / 60)시간 \(minutes % 60)분", "\(minutes / 60)h \(minutes % 60)m") }
        return L("\(minutes / 1_440)일 \(minutes % 1_440 / 60)시간", "\(minutes / 1_440)d \(minutes % 1_440 / 60)h")
    }
}

/// 10pt 짜리 사용량 막대. 작은 회색 눈금이 리셋 때 사용량이 닿을 것으로 예측되는 지점을 표시한다.
/// 노치가 리퀴드 글래스면 바탕 홈과 쓴 부분이 노치 재질의 유리다(업스트림 bbc89dc).
struct UsageBar: View {
    let percent: Double
    let color: Color
    var projectedFraction: Double? = nil
    @Environment(\.notchGlass) private var glass
    @Environment(\.notchGlassMaterial) private var material

    private static let shape = RoundedRectangle(cornerRadius: 3)

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                track
                used
                    .frame(width: geometry.size.width * CGFloat(min(percent, 100) / 100))
            }
            // 오버레이라서, 더 큰 눈금이 막대 자체의 높이를 바꾸는 일은 없다.
            .overlay(alignment: .leading) {
                if let projectedFraction {
                    Capsule()
                        .fill(Color(white: 0.62))
                        .frame(width: 2.5, height: 14)
                        .offset(x: min(max(0, geometry.size.width * projectedFraction - 1.25), geometry.size.width - 2.5))
                }
            }
            .animation(.smooth(duration: 0.5), value: percent)
        }
        .frame(height: 10)
    }

    @ViewBuilder
    private var track: some View {
        if glass, #available(macOS 26, *) {
            Self.shape.fill(NotchPalette.inkInverse.opacity(0.22))
                .glassEffect(material.glass(tint: NotchPalette.inkInverse.opacity(0.2)), in: Self.shape)
        } else {
            Self.shape.fill(NotchPalette.ink.opacity(0.1))
        }
    }

    @ViewBuilder
    private var used: some View {
        if glass, #available(macOS 26, *) {
            Self.shape.fill(color.opacity(0.6))
                .glassEffect(material.glass(tint: color.opacity(0.75)), in: Self.shape)
        } else {
            Self.shape.fill(color)
        }
    }
}

/// 마지막 읽기가 실패한 사용량 카드의 헤더에: 그 숫자들은 `dim` 으로 흐리게 그린다(업스트림 83daa44).
struct UsageStalePill: View {
    static let dim = 0.45

    var body: some View {
        Label(L("갱신 실패", "Update failed"), systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.orange)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.16), in: Capsule())
    }
}

/// 사용량 막대 아래의 페이스 줄. 창이 리셋 전에 바닥나면 주황색.
struct UsagePaceLine: View {
    /// `UsagePace` 의 series: 에이전트와 한도("claude.10080", "codex.300").
    let series: String
    let percent: Double
    let resetsAt: Date?
    let window: TimeInterval

    var body: some View {
        if let pace = UsagePace.summary(series: series, percent: percent, resetsAt: resetsAt, window: window) {
            // 등급 단어는 제 색을 받고, 나머지는 주황(한도) 또는 회색을 유지한다.
            (Text(pace.tier.label).foregroundColor(pace.tier.color)
                + Text(" · \(pace.detail)").foregroundColor(pace.tier == .fast ? .orange : NotchPalette.ink.opacity(0.4)))
                .font(.system(size: 10, weight: pace.tier == .fast ? .semibold : .regular))
        }
    }
}

/// 사용량 막대 한 줄
struct UsageBarRow: View {
    /// `UsagePace` 의 series, "claude.10080" 또는 "claude.Fable".
    let series: String
    let label: String
    let data: ClaudeUsageData.LimitData
    let icon: String
    /// 이 창의 길이: 5시간, 주간 한도와 모델별 한도는 7일.
    var window: TimeInterval = 7 * 86_400
    @AppStorage("usagePaceEnabled") private var paceEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)

                Text(label)
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()

                Text(data.formattedPercentage)
                    .font(.caption.monospacedDigit())
                    .foregroundColor(colorForLevel(data.usageLevel))
                    .contentTransition(.numericText(value: data.percentage))
                    .animation(.smooth, value: data.percentage)

                if let resetsAt = data.resetsAt {
                    Text("• \(data.formattedRemaining) · \(resetsAt, format: .dateTime.hour().minute())")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            UsageBar(percent: data.percentage, color: colorForLevel(data.usageLevel),
                     projectedFraction: paceEnabled
                        ? UsagePace.projectedFraction(series: series, percent: data.percentage, resetsAt: data.resetsAt, window: window) : nil)
            if paceEnabled {
                UsagePaceLine(series: series, percent: data.percentage, resetsAt: data.resetsAt, window: window)
            }
        }
    }

    private func colorForLevel(_ level: UsageLevel) -> Color {
        switch level {
        case .low: return .green
        case .medium: return .orange
        case .high: return .red
        }
    }
}

/// 열린 노치의 AI 탭과 메뉴 막대 팝오버에 늘 보이는 사용량 패널. 데이터가 있으면 5시간·7일 구독 사용량을 막대로
/// 분명하게 보여 주고, 없으면 불러오는 중 / 로그인 필요 / 재시도 중 상태를 명시해서, 첫 조회가 성공하기 전에도
/// 사용자에게 늘 *무언가*가 보이게 한다.
struct ClaudeUsageNotchSection: View {
    @ObservedObject var usageManager = ClaudeUsageManager.shared
    @AppStorage("showClaudePlan") private var showPlan = true

    private var hasData: Bool {
        usageManager.usageData.fiveHour != nil || usageManager.usageData.sevenDay != nil
    }

    private var needsReauth: Bool {
        if case .needsReauth = usageManager.lastError { return true }
        return false
    }

    private func refreshNow() {
        Task { await usageManager.manualRefresh() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 헤더: 왼쪽에 제목, 오른쪽에 다음 폴링까지 카운트다운.
            HStack(spacing: 4) {
                Text(L("Claude 사용량", "Claude usage"))
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundColor(NotchPalette.ink.opacity(0.4))
                if showPlan, let plan = usageManager.planLabel {
                    PlanBadge(text: plan, tint: Color(red: 0.9, green: 0.4, blue: 0.1))
                }
                if usageManager.usageData.limitReached {
                    // 한 창이 100% 에 한참 못 미쳐도 다른 창이 실제로 막고 있을 수 있으므로, 그렇다고 분명히 알린다.
                    Text(L("한도 도달", "Limit reached"))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.red)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.18), in: Capsule())
                }
                Spacer(minLength: 0)
                nextPollCountdown
                Button(action: refreshNow) {
                    // 심볼 이름을 하나로 유지한다. 로딩이 시작될 때 바꾸면 심볼의 교체 전환에 아래의 repeatForever 가 걸려 끝나지
                    // 않는다: 메뉴 막대 팝오버가 닫혀 있는 동안에도 120 Hz 로 계속 다시 그렸다.
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10))
                        .foregroundColor(NotchPalette.ink.opacity(0.55))
                        .rotationEffect(.degrees(usageManager.isLoading ? 360 : 0))
                        .animation(usageManager.isLoading ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: usageManager.isLoading)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(usageManager.isLoading)
            }

            content
        }
    }

    /// 헤더 오른쪽 끝에 보이는 실시간 "다음 폴링까지 남은 시간". 스마트 모드에서는 간격이 가변이라서, 매니저가 예약한
    /// 시각까지 카운트다운한다.
    @ViewBuilder
    private var nextPollCountdown: some View {
        if needsReauth {
            Button(action: refreshNow) {
                HStack(spacing: 3) {
                    Image(systemName: "lock.fill")
                    Text(L("인증 필요 · 인증하기", "Sign-in needed · Sign in"))
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.orange)
            }
            .buttonStyle(.plain)
        } else if usageManager.isLoading {
            HStack(spacing: 3) {
                Image(systemName: "arrow.clockwise")
                Text(L("갱신 중", "Refreshing"))
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(NotchPalette.ink.opacity(0.5))
        } else if usageManager.lastError != nil {
            UsageStalePill()
        } else if let next = usageManager.nextRefreshAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, next.timeIntervalSince(context.date))
                HStack(spacing: 3) {
                    Image(systemName: "timer")
                    Text(remaining >= 1 ? Self.formatCountdown(remaining) : L("곧", "soon"))
                }
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundColor(NotchPalette.ink.opacity(0.5))
            }
        }
    }

    /// Codex 카드와 공유한다. 그쪽의 일시 중지도 며칠로 늘어날 수 있다.
    static func formatCountdown(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        // 주간 창을 다 쓰면 폴링이 며칠씩 멈춘다. 그때 mm:ss 는 말이 안 된다.
        if total >= 86_400 { return L("\(total / 86_400)일 \(total % 86_400 / 3600)시간", "\(total / 86_400)d \(total % 86_400 / 3600)h") }
        if total >= 3_600 { return L("\(total / 3_600)시간 \(total % 3_600 / 60)분", "\(total / 3_600)h \(total % 3_600 / 60)m") }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hasData {
                Group {
                if let fiveHour = usageManager.usageData.fiveHour {
                    UsageBarRow(series: "claude.300", label: L("5시간", "5h"), data: fiveHour, icon: "clock", window: 5 * 3_600)
                }
                if let sevenDay = usageManager.usageData.sevenDay {
                    UsageBarRow(series: "claude.10080", label: L("7일", "7d"), data: sevenDay, icon: "calendar")
                }
                // 모델별 주간 한도는 따로 막는다: 전체 7일 창은 낮게 읽혀도 Opus 는 소진될 수 있다.
                if let opus = usageManager.usageData.opus {
                    UsageBarRow(series: "claude.Opus", label: "Opus", data: opus, icon: "sparkles")
                }
                if let sonnet = usageManager.usageData.sonnet {
                    UsageBarRow(series: "claude.Sonnet", label: "Sonnet", data: sonnet, icon: "wand.and.stars")
                }
                // Max 전용 행. 플랜은 응답에서 읽을 수 없다: Max 5x 계정도 `seven_day_opus`/`seven_day_sonnet` 이 null 로 오므로,
                // 자격 증명 blob 의 `subscriptionType` 이 유일한 신호다.
                if usageManager.isMaxPlan, let fable = usageManager.usageData.fable {
                    UsageBarRow(series: "claude.Fable", label: "Fable", data: fable, icon: "book.pages")
                }
                }
                // 마지막 읽기가 실패했다: 숫자가 보이는 것보다 오래됐다.
                .opacity(usageManager.lastError != nil ? UsageStalePill.dim : 1)
            } else {
                Button(action: refreshNow) {
                    HStack(spacing: 6) {
                        Image(systemName: statusIcon)
                            .font(.system(size: 10))
                            .foregroundColor(statusTint)
                            .rotationEffect(.degrees(usageManager.isLoading ? 360 : 0))
                            .animation(usageManager.isLoading ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                                       value: usageManager.isLoading)
                        Text(statusText)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var statusText: String {
        if needsReauth { return L("눌러서 인증하기 (사용량 새로고침)", "Click to sign in (refreshes usage)") }
        if !usageManager.isConfigured { return L("Claude Code 로그인이 필요해요", "Sign in to Claude Code first") }
        if let error = usageManager.lastError {
            switch error {
            case .tokenExpired: return L("토큰 만료 — Claude Code 실행 후 누르기", "Token expired — run Claude Code, then click")
            case .unauthorized: return L("인증이 거부됐어요 — 눌러서 재시도", "Sign-in rejected — click to retry")
            case .rateLimited: return L("요청 한도 도달 — 잠시 후 재시도", "Rate limited — retrying shortly")
            default: return L("사용량을 불러오지 못했어요", "Couldn't load usage")
            }
        }
        return L("사용량 불러오는 중…", "Loading usage…")
    }

    private var statusIcon: String {
        if needsReauth { return "lock.fill" }
        if !usageManager.isConfigured { return "person.crop.circle.badge.questionmark" }
        if usageManager.lastError != nil { return "exclamationmark.triangle.fill" }
        return "arrow.clockwise"
    }

    private var statusTint: Color {
        usageManager.lastError != nil ? .orange : .secondary
    }
}

// MARK: - 설정 화면

/// Claude 사용량을 설정하는 설정 화면
struct ClaudeUsageSettingsView: View {
    @ObservedObject var usageManager = ClaudeUsageManager.shared
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Claude Code 계정(자동 감지)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L("Claude Code 계정", "Claude Code Account"))
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Spacer()

                    // 상태 표시
                    HStack(spacing: 4) {
                        Circle()
                            .fill(usageManager.isConfigured ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(usageManager.isConfigured ? L("감지됨", "Detected") : L("감지 안 됨", "Not detected"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Text(L("Claude Code가 이 Mac에 저장한 토큰 사용 · 따로 로그인이나 API 키 필요 없음 · 감지 안 되면 Claude Code에서 로그인", "Uses the token Claude Code stored on this Mac · no login or API key needed · sign in with Claude Code if not detected"))
                    .font(.caption2)
                    .foregroundColor(.secondary.opacity(0.7))
            }

            Divider()

            // 새로고침 설정
            VStack(alignment: .leading, spacing: 8) {
                Picker(L("새로고침 방식", "Refresh Mode"), selection: $settings.claudeUsageRefreshMode) {
                    Text(L("자동", "Smart")).tag("smart")
                    Text(L("고정", "Fixed")).tag("fixed")
                }
                .pickerStyle(.segmented)

                if settings.claudeUsageRefreshMode == "fixed" {
                    Picker(L("간격", "Interval"), selection: $settings.claudeUsageRefreshInterval) {
                        ForEach([5, 10, 15, 30], id: \.self) { minutes in
                            Text(L("\(minutes)분", "\(minutes) minutes")).tag(minutes * 60)
                        }
                    }
                } else {
                    HStack {
                        Text(L("현재 모드", "Current Mode"))
                            .font(.caption)
                        Spacer()
                        Text(monitoringModeText)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            // 오류 표시
            if let error = usageManager.lastError {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(error.localizedDescription)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }
        }
        .onChange(of: settings.enableClaudeUsage) { _, newValue in
            if newValue {
                usageManager.startRefreshing()
            } else {
                usageManager.stopRefreshing()
            }
        }
    }

    private var monitoringModeText: String {
        let minutes = Int(usageManager.currentMonitoringMode.interval / 60)
        return usageManager.currentMonitoringMode == .active
            ? L("활성 · \(minutes)분마다", "Active · every \(minutes) min")
            : L("대기 · \(minutes)분마다", "Idle · every \(minutes) min")
    }
}

/// 사용량 카드 제목 옆의 플랜("Max 5x", "Plus"…). 에이전트 자신의 로그인에서 가져온다.
struct PlanBadge: View {
    let text: String
    /// 에이전트의 색: Claude 는 주황, Codex 는 파랑. 윙과 세션 행에서와 같다.
    let tint: Color

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundColor(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(tint.opacity(0.18)))
    }
}

struct CodexUsageNotchSection: View {
    let rateLimits: CodexRateLimits
    @ObservedObject private var codexManager = CodexManager.shared
    @AppStorage("usagePaceEnabled") private var paceEnabled = true
    @AppStorage("showCodexPlan") private var showPlan = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("Codex 사용량", "Codex usage"))
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundColor(NotchPalette.ink.opacity(0.4))
                // "plus", "pro"… 는 Codex 가 한도와 함께 보고하는 그대로다.
                if showPlan, let plan = rateLimits.planType, !plan.isEmpty {
                    PlanBadge(text: plan.prefix(1).uppercased() + plan.dropFirst(),
                              tint: Color(red: 0.2, green: 0.5, blue: 1.0))
                }
                if rateLimits.limitReached {
                    // 한 창이 100% 에 한참 못 미쳐도 다른 창이 실제로 막고 있을 수 있으므로, 그렇다고 분명히 알린다.
                    Text(L("한도 도달", "Limit reached"))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.red)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.18), in: Capsule())
                }
                Spacer()
                if codexManager.isRefreshingRateLimits {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                        Text(L("갱신 중", "Refreshing"))
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                } else if codexManager.rateLimitReadFailedAt != nil {
                    UsageStalePill()
                } else if let nextRefreshAt = codexManager.nextRateLimitRefreshAt {
                    // 주간 창을 다 쓰면 폴링이 며칠씩 멈춘다. "138:54:03" 은 말이 안 되므로 Claude 카드와 같은 일/시간 표기를
                    // 쓴다.
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = max(0, nextRefreshAt.timeIntervalSince(context.date))
                        HStack(spacing: 3) {
                            Image(systemName: "timer")
                            Text(remaining >= 1 ? ClaudeUsageNotchSection.formatCountdown(remaining) : L("곧", "soon"))
                        }
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                    }
                }
                Button(action: codexManager.refresh) {
                    // Claude 카드처럼 심볼 이름은 하나만: repeatForever 아래에서 바꾸면 교체 전환이 영원히 반복된다, 닫힌 팝오버에서도.
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10))
                        .foregroundColor(NotchPalette.ink.opacity(0.55))
                        .rotationEffect(.degrees(codexManager.isRefreshingRateLimits ? 360 : 0))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                        .animation(
                            codexManager.isRefreshingRateLimits
                                ? .linear(duration: 1).repeatForever(autoreverses: false)
                                : .default,
                            value: codexManager.isRefreshingRateLimits
                        )
                }
                .buttonStyle(.plain)
                .disabled(codexManager.isRefreshingRateLimits)
            }
            Group {
                if let primary = rateLimits.primary {
                    rateLimitRow(primary)
                }
                if let secondary = rateLimits.secondary {
                    rateLimitRow(secondary)
                }
            }
            .opacity(codexManager.rateLimitReadFailedAt != nil ? UsageStalePill.dim : 1)
        }
    }

    private func rateLimitRow(_ window: CodexRateLimitWindow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: window.windowMinutes >= 1_440 ? "calendar" : "clock")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Text(windowLabel(window.windowMinutes))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(Int(window.usedPercent.rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(levelColor(window.usedPercent))
                    .contentTransition(.numericText(value: window.usedPercent))
                    .animation(.smooth, value: window.usedPercent)
                if let resetsAt = window.resetsAt {
                    Text("• \(relativeResetText(resetsAt)) · \(resetsAt, format: .dateTime.hour().minute())")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            let length = TimeInterval(window.windowMinutes * 60)
            UsageBar(percent: window.usedPercent, color: levelColor(window.usedPercent),
                     projectedFraction: paceEnabled
                        ? UsagePace.projectedFraction(series: "codex.\(window.windowMinutes)", percent: window.usedPercent,
                                                      resetsAt: window.resetsAt, window: length) : nil)
            if paceEnabled {
                UsagePaceLine(series: "codex.\(window.windowMinutes)", percent: window.usedPercent, resetsAt: window.resetsAt, window: length)
            }
        }
    }

    private func relativeResetText(_ date: Date) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: L("ko_KR", "en_US"))
        formatter.calendar = calendar
        return formatter.string(from: max(0, date.timeIntervalSinceNow)) ?? L("0분", "0m")
    }

    private func windowLabel(_ minutes: Int) -> String {
        if minutes % 1_440 == 0 { return L("\(minutes / 1_440)일", "\(minutes / 1_440)d") }
        if minutes % 60 == 0 { return L("\(minutes / 60)시간", "\(minutes / 60)h") }
        return L("\(minutes)분", "\(minutes)m")
    }

    private func levelColor(_ percentage: Double) -> Color {
        if percentage >= 80 { return .red }
        if percentage >= 50 { return .orange }
        return .green
    }
}
