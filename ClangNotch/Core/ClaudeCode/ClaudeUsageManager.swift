//
//  ClaudeUsageManager.swift
//  ClangNotch
//
//  구독 사용량을 OAuth 사용량 엔드포인트로 가져온다. Claude Code가 이 머신에 이미 저장해 둔 토큰을 쓰므로
//  로그인도, claude.ai 웹도, Cloudflare도 필요 없다.
//  CodexIsland / CodexBar가 사용량을 읽는 방식을 따른다.
//

import Foundation
import Combine
import os.log

@MainActor
final class ClaudeUsageManager: ObservableObject {
    static let shared = ClaudeUsageManager()

    // MARK: - 로거

    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ClangNotch", category: "ClaudeUsage")

    // MARK: - Published 프로퍼티

    @Published private(set) var usageData: ClaudeUsageData = .empty
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var lastError: ClaudeUsageError?
    /// Claude Code OAuth 토큰을 이 머신에서 찾았으면 true.
    @Published private(set) var isConfigured: Bool = false

    /// Claude Code가 로그인한 플랜. 자격 증명 blob에서 읽는다("pro", "max",
    /// "max_5x"…). 영속화한다: blob은 토큰 캐시가 빗나갈 때만 읽으므로, 재실행 뒤에는
    /// 미러링한 토큰을 쓰고 blob은 건드리지 않는다.
    @Published private(set) var subscriptionPlan: String?

    /// Fable 주간 한도는 Max 전용이다. 사용량 응답으로는 알아낼 수 없다.
    /// Max 5x 계정도 `seven_day_opus`/`seven_day_sonnet`을 null로 받으므로
    /// (2026-09-22 측정), blob의 플랜 필드가 유일한 신호다.
    var isMaxPlan: Bool { subscriptionPlan?.lowercased().hasPrefix("max") ?? false }

    /// blob의 rate-limit tier("default_claude_max_5x"…): Max 5x와 20x가 갈리는 유일한 곳이다.
    /// 플랜과 함께 영속화한다.
    @Published private(set) var rateLimitTier: String?

    /// 사용량 카드 제목 옆의 플랜 배지: "Max 5x", "Max 20x", "Pro"…
    var planLabel: String? {
        guard let plan = subscriptionPlan?.lowercased(), !plan.isEmpty else { return nil }
        let tier = rateLimitTier?.lowercased() ?? ""
        if plan.hasPrefix("max") {
            if plan.contains("20x") || tier.contains("20x") { return "Max 20x" }
            if plan.contains("5x") || tier.contains("5x") { return "Max 5x" }
            return "Max"
        }
        return plan.prefix(1).uppercased() + plan.dropFirst()
    }

    /// 현재 모니터링 모드(스마트 새로고침용)
    @Published private(set) var currentMonitoringMode: UsageMonitoringMode = .active

    /// 다음 자동 새로고침이 실행되도록 예약된 시각(멈춰 있으면 nil).
    /// 스마트 모드에서는 간격이 가변이므로 UI가 이 시각까지 카운트다운한다.
    @Published private(set) var nextRefreshAt: Date?

    // MARK: - 비공개 프로퍼티

    /// Claude Code 자신이 쓰는 OAuth 사용량 엔드포인트(Cloudflare 뒤에 있지 않다).
    private let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    /// Anthropic이 이 엔드포인트를 강하게 rate limit 하므로 이보다 빠르게 폴링하지 않는다.
    private let minInterval: TimeInterval = 300      // 5분
    private let rateLimitBackoff: TimeInterval = 1800 // 429 뒤 30분
    /// 연속된 429는 백오프를 두 배로 늘린다(30 → 60 → 120분). 엔드포인트 자체의 윈도우가
    /// 2026-09-22에 30분 한 번의 대기보다 길었다. 마감 시각과 함께 영속화한다.
    private var rateLimitStreak: Int {
        didSet { UserDefaults.standard.set(rateLimitStreak, forKey: rateLimitStreakKey) }
    }
    private let rateLimitStreakKey = "claudeUsageRateLimitStreak"
    private let rateLimitBackoffCap: TimeInterval = 7200

    private var refreshTimer: Timer?
    private var lastUtilization: Double = 0
    private var unchangedCount: Int = 0
    private var lastManualRefreshTime: Date = .distantPast
    private let manualRefreshDebounce: TimeInterval = 30
    /// 429 백오프가 끝나는 시각. 영속화하므로 재실행(빌드가 많은 날엔 열두 번)해도
    /// 시작 시 fetch를 같은 벽에 곧장 다시 쏘지 않는다.
    private var rateLimitedUntil: Date? {
        didSet { UserDefaults.standard.set(rateLimitedUntil?.timeIntervalSince1970 ?? 0, forKey: rateLimitedUntilKey) }
    }
    private let rateLimitedUntilKey = "claudeUsageRateLimitedUntil"
    private var isRateLimited: Bool { rateLimitedUntil.map { $0 > Date() } ?? false }

    /// 토큰 캐시. Claude Code 자신의 Keychain 항목을 읽으면 매번 접근 권한을 다시 묻는다
    /// (Claude Code가 토큰 갱신 때 그 항목을 다시 만들어 "Always Allow" 허용이 사라진다).
    /// 그래서 최소한만 읽는다: 한 번 읽은 뒤 토큰을 *우리 자신의* Keychain 항목에 미러링하고
    /// — 우리 소유라 재실행 후에도 프롬프트 없이 읽을 수 있다 — 만료 직전(또는 401이 무효화할 때)까지
    /// 재사용한다.
    private var cachedToken: String?
    private var cacheValidUntil: Date = .distantPast
    /// 동시 읽기를 하나로 합쳐, 느린(프롬프트에 막힌) 소스 읽기가 다음 폴링에서 다시 시작되어
    /// 비밀번호 프롬프트가 겹쳐 뜨는 일을 막는다.
    private var inFlightRead: Task<TokenLookup, Never>?
    /// 토큰의 실제 만료보다 이만큼 일찍 캐시를 갱신해 만료와 경합하지 않게 한다.
    private let tokenExpirySafetyMargin: TimeInterval = 600   // 10분
    /// 토큰에 쓸 만한 만료가 없을 때의 캐시 수명 대체값.
    private let tokenCacheFallbackTTL: TimeInterval = 1800    // 30분
    /// 우리 자신의 미러링 토큰 Keychain 항목 키(service = 우리 번들 ID).
    private let mirroredTokenKey = "claudeUsageAccessTokenMirror"
    /// `subscriptionPlan`을 뒷받침하는 UserDefaults 키.
    private let subscriptionPlanKey = "claudeUsageSubscriptionPlan"
    private let rateLimitTierKey = "claudeUsageRateLimitTier"

    private lazy var urlSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    // MARK: - 초기화
    private init() {
        subscriptionPlan = UserDefaults.standard.string(forKey: subscriptionPlanKey)
        rateLimitTier = UserDefaults.standard.string(forKey: rateLimitTierKey)
        rateLimitStreak = UserDefaults.standard.integer(forKey: rateLimitStreakKey)
        let until = UserDefaults.standard.double(forKey: rateLimitedUntilKey)
        if until > Date().timeIntervalSince1970 { rateLimitedUntil = Date(timeIntervalSince1970: until) }
    }

    // MARK: - 공개 메서드

    /// 자동 새로고침 폴링을 시작한다.
    func startRefreshing() {
        guard !DemoMode.isActive else { return }
        stopRefreshing()
        Task { await fetchUsage(interactive: false) }
        // 플랜 배지의 5x / 20x는 blob에만 있는데, 캐시된 토큰으로 도는 폴링은 blob을 읽지 않는다.
        // 아직 tier를 본 적이 없으면 한 번 읽는다.
        if rateLimitTier == nil { Task { await refreshSubscriptionPlan() } }
        scheduleNextRefresh()
    }

    /// 자동 새로고침 폴링을 멈춘다
    func stopRefreshing() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        nextRefreshAt = nil
    }

    /// 수동 새로고침(디바운스 포함). 엔드포인트가 rate limit 되어 있으므로 보수적으로 둔다.
    /// 인증 실패는 예외다: 그 탭은 로컬 토큰을 다시 읽고 새 토큰이 나타났을 때만 네트워크에
    /// 닿으므로, 조용히 삼키면 고장 난 것처럼 보인다.
    func manualRefresh() async {
        let now = Date()
        let isAuthFailure: Bool = {
            switch lastError {
            case .tokenExpired, .needsReauth, .noCredentials: return true
            default: return false
            }
        }()
        guard isAuthFailure || now.timeIntervalSince(lastManualRefreshTime) >= manualRefreshDebounce else {
            logger.debug("Manual refresh debounced")
            return
        }
        lastManualRefreshTime = now
        if AppSettings.shared.claudeUsageRefreshMode == "smart" {
            currentMonitoringMode = .active
            unchangedCount = 0
        }
        // 자격 증명 blob에서 플랜을 다시 읽는다. Claude Code는 로그인 때 blob을 다시 쓰지만
        // 일상 폴링은 캐시된 토큰으로 돌며 blob을 보지 않는다. 그래서 이게 없으면 Max로
        // 업그레이드해도 토큰이 만료될 때까지 Fable 행이 나타나지 않는다.
        await refreshSubscriptionPlan()
        // 사용자가 시작한 경우: 재인증이 필요하면 Keychain 프롬프트를 허용한다.
        await fetchUsage(interactive: true)
    }

    /// Claude Code의 토큰으로 OAuth 엔드포인트에서 사용량을 가져온다.
    /// `interactive` = true는 사용자가 시작한 새로고침에만 쓰며 Keychain 프롬프트를 띄울 수 있다.
    /// 백그라운드 폴링은 조용히 있는다.
    func fetchUsage(interactive: Bool, retryingAfter401: Bool = false) async {
        isLoading = true
        let token: String
        switch await currentToken() {
        case .token(let value):
            token = value
        case .expired:
            // 이 토큰은 Claude Code만 갱신할 수 있다(refresh token을 쥐고 있다). 죽은 토큰을 보내면
            // 영영 401만 받으므로 실제 상태를 알린다. 이 폴링은 네트워크에 닿지 않으므로 429 백오프는
            // 해제해야 한다. 그러지 않으면 30분 간격이 원인보다 오래 살아남아, Claude Code가 새 토큰을
            // 쓴 뒤에도 한참 동안 복구가 늦어진다.
            rateLimitedUntil = nil
            isConfigured = true
            lastError = .tokenExpired
            isLoading = false
            return
        case .missing:
            // Keychain ACL에 막힌 조용한 백그라운드 읽기 → "로그인 안 됨" 오류를 띄우는 대신
            // 사용자에게 새로고침을 누르라고 안내한다.
            lastError = interactive ? .noCredentials : .needsReauth
            if interactive { isConfigured = false }
            isLoading = false
            return
        }
        isConfigured = true
        lastError = nil

        // 429 백오프 중에도 토큰은 위에서 읽지만(카드가 로그인 상태를 알도록) 엔드포인트는 건드리지 않는다.
        // 탭해서 밀고 들어가도 차단만 길어진다.
        if isRateLimited {
            lastError = .rateLimited
            isLoading = false
            return
        }

        var request = URLRequest(url: usageURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "accept")

        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ClaudeUsageError.noData }

            switch http.statusCode {
            case 200...299:
                break
            case 401:
                invalidateTokenCache()   // 오래됨/폐기됨 — 다음에 다시 읽는다(프롬프트가 뜰 수 있음)
                throw ClaudeUsageError.unauthorized
            case 429:
                rateLimitStreak += 1
                // 서버가 답을 주면 그 답이 우선한다. 두 배로 늘리는 것은 서버가 주지 않을 때를 위한 추측일 뿐이다.
                let backoff: TimeInterval
                if let retryAfter = Self.retryAfter(from: http) {
                    backoff = retryAfter + 5
                } else {
                    backoff = min(rateLimitBackoffCap, rateLimitBackoff * pow(2, Double(rateLimitStreak - 1)))
                }
                rateLimitedUntil = Date().addingTimeInterval(backoff)
                let header = http.value(forHTTPHeaderField: "Retry-After") ?? "none"
                logger.error("Usage endpoint 429 — backing off \(Int(backoff / 60)) min (Retry-After: \(header), streak \(self.rateLimitStreak))")
                // 이 응답 전에 걸린 타이머(시작 시, 또는 수동 탭과 경합한 폴링)는 아직 짧은 간격을 쥐고
                // 있으므로 백오프로 옮긴다.
                if refreshTimer != nil { scheduleNextRefresh() }
                throw ClaudeUsageError.rateLimited
            default:
                throw ClaudeUsageError.httpError(statusCode: http.statusCode)
            }

            let usage = try JSONDecoder().decode(ClaudeUsageResponse.self, from: data)
            usageData = ClaudeUsageData(
                fiveHour: parseLimitDataOptional(usage.fiveHour),
                sevenDay: parseLimitDataOptional(usage.sevenDay),
                opus: parseLimitDataOptional(usage.sevenDayOpus),
                sonnet: parseLimitDataOptional(usage.sevenDaySonnet),
                fable: parseLimitEntry(usage.fable)
            )
            rateLimitedUntil = nil
            rateLimitStreak = 0

            if AppSettings.shared.claudeUsageRefreshMode == "smart" {
                updateSmartMonitoringMode(currentUtilization: usageData.fiveHour?.percentage ?? 0)
            }
            logger.info("Usage fetched: 5hr=\(self.usageData.fiveHour?.percentage ?? 0, format: .fixed(precision: 1))%")

        } catch let error as ClaudeUsageError {
            // 401은 대개 우리가 미러링한 뒤 Claude Code가 토큰을 교체했다는 뜻이다. 캐시는 이미 비웠으니
            // 소스에서 조용히 한 번 다시 읽으면 해결된다. 수동 탭이 손으로 하던 바로 그 일이다.
            if case .unauthorized = error, !retryingAfter401 {
                logger.info("Usage endpoint 401 — re-reading token once")
                await fetchUsage(interactive: interactive, retryingAfter401: true)
                return
            }
            lastError = error
            logger.error("Failed to fetch usage: \(error.localizedDescription)")
        } catch {
            lastError = .networkError(error)
            logger.error("Network error: \(error.localizedDescription)")
        }

        isLoading = false
    }

    // MARK: - 비공개 메서드

    /// 액세스 토큰 조회 결과. `expired`와 `missing`은 고치는 방법이 다른 별개의 문제이므로
    /// UI가 둘을 구분할 수 있어야 한다.
    private enum TokenLookup {
        case token(String)
        case expired
        case missing
    }

    /// 쓸 수 있는 액세스 토큰을 돌려준다. 캐시가 비었거나 곧 만료될 때만 Keychain/파일을 읽으므로
    /// 일상 폴링이 Keychain 프롬프트를 다시 띄우지 않는다.
    private func currentToken() async -> TokenLookup {
        // 1) 메모리 캐시(가장 빠름).
        if let token = cachedToken, Date() < cacheValidUntil { return .token(token) }

        // 2) 우리 자신의 미러링 Keychain 항목 — 프롬프트 없고 재실행 후에도 남는다.
        if let mirror = await loadMirroredToken(), Date() < mirror.validUntil {
            cachedToken = mirror.token
            cacheValidUntil = mirror.validUntil
            return .token(mirror.token)
        }

        // 3) Claude Code의 Keychain 항목 읽기(`security`를 거치므로 프롬프트 없음 —
        //    ClaudeOAuthToken.readFromKeychain 참고). 동시 읽기를 합쳐서 느린 읽기가
        //    다음 폴링에서 다시 시작되지 않게 한다.
        if let existing = inFlightRead { return await existing.value }
        let task = Task { [weak self] () -> TokenLookup in
            guard let self else { return .missing }
            return await self.readFromSourceAndMirror()
        }
        inFlightRead = task
        let result = await task.value
        inFlightRead = nil
        return result
    }

    /// Claude Code의 Keychain/파일에서 액세스 토큰을 읽어 메모리에 캐시하고, 프롬프트 없이 재사용하도록
    /// 우리 Keychain 항목에 미러링한다. 만료된 토큰은 실패로 보고하지 않고 여기서 갱신한다:
    /// 이 자격 증명은 터미널 CLI만 갱신해 왔으므로, 사용자가 Claude Desktop / VSCode 확장만 쓰게 되면
    /// 아무도 살려 두지 않아 사용량이 영영 죽은 채로 남는다.
    private func readFromSourceAndMirror() async -> TokenLookup {
        guard let stored = await Task.detached(priority: .utility, operation: { ClaudeOAuthToken.read() }).value,
              !stored.token.isEmpty else {
            invalidateTokenCache()
            return .missing
        }

        let creds: ClaudeOAuthToken.Creds
        if stored.isExpired {
            guard let renewed = await ClaudeOAuthToken.refresh(stored) else {
                logger.error("Token refresh failed — usage stays unavailable until Claude Code re-authenticates")
                invalidateTokenCache()
                return .expired
            }
            logger.info("Refreshed the Claude Code OAuth token and wrote it back to the Keychain")
            creds = renewed
        } else {
            creds = stored
        }

        updateSubscriptionPlan(creds.subscriptionType, tier: creds.rateLimitTier)

        let validUntil: Date = creds.expiresAt > 0
            ? Date(timeIntervalSince1970: creds.expiresAt / 1000).addingTimeInterval(-tokenExpirySafetyMargin)
            : Date().addingTimeInterval(tokenCacheFallbackTTL)
        cachedToken = creds.token
        cacheValidUntil = validUntil
        await saveMirroredToken(token: creds.token, validUntil: validUntil)
        return .token(creds.token)
    }

    private func refreshSubscriptionPlan() async {
        let creds = await Task.detached(priority: .utility, operation: { ClaudeOAuthToken.read() }).value
        updateSubscriptionPlan(creds?.subscriptionType, tier: creds?.rateLimitTier)
    }

    private func updateSubscriptionPlan(_ plan: String?, tier: String?) {
        if let tier, !tier.isEmpty, tier != rateLimitTier {
            rateLimitTier = tier
            UserDefaults.standard.set(tier, forKey: rateLimitTierKey)
        }
        guard let plan, !plan.isEmpty, plan != subscriptionPlan else { return }
        subscriptionPlan = plan
        UserDefaults.standard.set(plan, forKey: subscriptionPlanKey)
    }

    private func invalidateTokenCache() {
        cachedToken = nil
        cacheValidUntil = .distantPast
        KeychainHelper.delete(key: mirroredTokenKey)
    }

    /// 미러링한 토큰은 "<validUntilEpochSeconds>\t<token>" 형식으로 저장한다.
    ///
    /// ⚠️ Keychain 호출은 절대 메인 액터에서 실행하면 안 된다. 앱의 서명이 바뀔 때마다(이 자체 서명 앱을
    /// 다시 빌드할 때마다) macOS가 승인 대화상자를 띄우고 `SecItemCopyMatching`은 사용자가 답할 때까지
    /// 블록되는데, notch 패널이 그 대화상자 위에 있어서 대화상자가 보이지 않을 수 있다. 두 번 측정했다:
    /// 앱 전체가 멈췄고(notch가 Mission Control에서 숨지 않고 타이머가 돌지 않음) 크래시도 로그도 없었다.
    /// `sample <pid>`가 가장 빨리 찾아내는 방법이다.
    private func loadMirroredToken() async -> (token: String, validUntil: Date)? {
        let key = mirroredTokenKey
        guard let raw = await Task.detached(priority: .utility, operation: {
            KeychainHelper.load(key: key)
        }).value else { return nil }
        let parts = raw.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let epoch = Double(parts[0]), !parts[1].isEmpty else { return nil }
        return (String(parts[1]), Date(timeIntervalSince1970: epoch))
    }

    private func saveMirroredToken(token: String, validUntil: Date) async {
        let key = mirroredTokenKey
        let value = "\(validUntil.timeIntervalSince1970)\t\(token)"
        _ = await Task.detached(priority: .utility, operation: {
            KeychainHelper.save(key: key, value: value)
        }).value
    }

    /// `Retry-After`는 초 단위 숫자이거나 HTTP 날짜다.
    private static func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
              !raw.isEmpty else { return nil }
        if let seconds = TimeInterval(raw) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: raw) else { return nil }
        return max(0, date.timeIntervalSinceNow)
    }

    private func scheduleNextRefresh() {
        refreshTimer?.invalidate()
        let interval = nextInterval()
        nextRefreshAt = Date().addingTimeInterval(interval)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.fetchUsage(interactive: false)
                self?.scheduleNextRefresh()
            }
        }
    }

    /// 실효 폴링 간격: 5분 미만으로는 내려가지 않으며, 429 뒤에는 백오프의 남은 시간이다.
    /// 소진된 5시간 또는 주간 윈도우는 리셋될 때까지 모든 요청을 거절하므로 그 전에는 아무것도 바뀔 수
    /// 없고, 폴링은 소진된 윈도우들의 리셋 중 늦은 쪽까지 멈춘다. 수동 탭은 여전히 가져온다.
    private func nextInterval() -> TimeInterval {
        let spentUntil = [usageData.fiveHour, usageData.sevenDay]
            .compactMap { $0 }
            .filter { $0.percentage >= 100 }
            .compactMap(\.resetsAt)
            .max()
        if let spentUntil, spentUntil > Date() {
            return spentUntil.timeIntervalSinceNow + 60
        }
        // 타이머가 마감을 넘겨 착지하도록 +1초. 마감 시각 그 자체에서는 fetchUsage의 guard가
        // 여전히 "limited"로 보고 재시도를 1분 더 미뤘다.
        if let until = rateLimitedUntil, until > Date() { return max(60, until.timeIntervalSinceNow + 1) }
        let settings = AppSettings.shared
        let base = settings.claudeUsageRefreshMode == "smart"
            ? currentMonitoringMode.interval
            : TimeInterval(settings.claudeUsageRefreshInterval)
        return max(minInterval, base)
    }

    private func updateSmartMonitoringMode(currentUtilization: Double) {
        let hasChanged = abs(currentUtilization - lastUtilization) > 0.01
        if hasChanged {
            currentMonitoringMode = .active
            unchangedCount = 0
        } else {
            unchangedCount += 1
            if unchangedCount >= 20 { currentMonitoringMode = .idle }
        }
        lastUtilization = currentUtilization
    }

    private func parseLimitDataOptional(_ limit: ClaudeUsageResponse.LimitUsage?) -> ClaudeUsageData.LimitData? {
        // 필드가 없을(null) 때만 한도를 숨긴다. 예: 쓰지 않은 Opus/Sonnet. 있는 한도는
        // 0%(놀고 있는 5시간 세션)여도 항상 보여 주므로 5시간 행이 세션 사이에 사라지지 않는다.
        guard let limit else { return nil }
        return ClaudeUsageData.LimitData(percentage: limit.utilization, resetsAt: parseResetDate(limit.resetsAt))
    }

    private func parseLimitEntry(_ limit: ClaudeUsageResponse.LimitEntry?) -> ClaudeUsageData.LimitData? {
        guard let limit else { return nil }
        return ClaudeUsageData.LimitData(percentage: limit.percent, resetsAt: parseResetDate(limit.resetsAt))
    }

    private func parseResetDate(_ dateString: String?) -> Date? {
        guard let dateString else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: dateString) {
            return Date(timeIntervalSinceReferenceDate: round(date.timeIntervalSinceReferenceDate))
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: dateString)
    }
}

// MARK: - OAuth 토큰

/// Claude Code가 이 머신에 저장한 OAuth 액세스 토큰을 읽는다.
/// 순서: `~/.claude/.credentials.json`, 그다음 `Claude Code-credentials` Keychain 항목.
/// 메인 액터 밖에서 실행한다(Keychain 읽기는 접근 프롬프트에 막힐 수 있다).
enum ClaudeOAuthToken {
    /// 유효하면 평문 파일을 우선한다(Keychain 프롬프트 없음). 이 파일은 Claude Code가 항상 갱신하지는
    /// 않는 캐시이고 — 많은 머신에는 아예 없다 — 오래됐거나 없으면 CLI가 최신으로 유지하는 Keychain
    /// 항목으로 대체한다. 자격 증명은 만료 시각(epoch ms, 모르면 0)과 함께 돌아오므로 호출자가 캐시해
    /// 폴링마다 Keychain을 다시 읽지 않을 수 있다.
    ///
    /// 모든 소스가 오래됐으면 결과 자체가 만료됐을 수 있다 — 쓰기 전에 `isExpired`를 확인한다.
    /// 토큰은 Claude Code만 갱신할 수 있으므로(refresh token을 쥐고 있다), "만료"는 자격 증명을
    /// 못 찾은 실패가 아니라 조치할 수 있는 별개의 상태다.
    fileprivate static func read() -> Creds? {
        if let creds = readFromFile(), !creds.isExpired { return creds }
        if let creds = readFromKeychain() { return creds }
        return readFromFile()
    }

    fileprivate struct Creds {
        let token: String
        let expiresAt: Double  // epoch 밀리초, 모르면 0
        let refreshToken: String
        /// CLI가 로그인한 플랜("pro", "max", "max_5x"…). 오래된 blob이면 nil.
        let subscriptionType: String?
        /// "default_claude_max_5x" 같은 값. 오래된 blob이면 nil.
        let rateLimitTier: String?
        /// 저장된 blob 전체. 갱신 시 모델링하지 않는 필드(subscriptionType, rateLimitTier, scopes…)를
        /// 잃지 않고 다시 쓸 수 있게 한다.
        let rawJSON: String
        var isExpired: Bool { expiresAt > 0 && expiresAt < Date().timeIntervalSince1970 * 1000 }
    }

    private static func parse(_ data: Data) -> Creds? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else {
            return nil
        }
        let exp = (oauth["expiresAt"] as? Double) ?? Double((oauth["expiresAt"] as? Int) ?? 0)
        return Creds(
            token: token,
            expiresAt: exp,
            refreshToken: (oauth["refreshToken"] as? String) ?? "",
            subscriptionType: oauth["subscriptionType"] as? String,
            rateLimitTier: oauth["rateLimitTier"] as? String,
            rawJSON: String(data: data, encoding: .utf8) ?? ""
        )
    }

    private static func readFromFile() -> Creds? {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/.credentials.json")
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return parse(data)
    }

    /// SecItemCopyMatching 대신 `/usr/bin/security`로 읽는다.
    ///
    /// Claude Code는 `security add-generic-password -U`를 셸로 실행해 항목을 저장하므로 항목의 접근 목록이
    /// `/usr/bin/security`를 신뢰하고, `-U`는 토큰을 갱신할 때마다 그 목록을 다시 쓴다. 그래서 *우리 자신의*
    /// 바이너리에 준 권한은 몇 시간마다 사라진다. `security`를 거치면 그것이 접근 앱이 되므로 읽기는
    /// 항상 허용되고 비밀번호 프롬프트가 뜨지 않는다.
    ///
    /// 블로킹(프로세스를 띄운다) — 메인 액터 밖에서 호출한다.
    private static func readFromKeychain() -> Creds? {
        let account = ProcessInfo.processInfo.environment["USER"] ?? NSUserName()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["find-generic-password", "-a", account, "-s", "Claude Code-credentials", "-w"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0,
                  let output = String(data: data, encoding: .utf8) else { return nil }
            let json = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !json.isEmpty else { return nil }
            return parse(Data(json.utf8))
        } catch {
            return nil
        }
    }

    // MARK: - 갱신

    // Claude Code 2.1.220 바이너리의 OAuth 설정에서 가져왔다. 우리가 보내는 요청이
    // CLI가 보내는 것과 같도록.
    private static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    private static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    private static let scopes = "user:profile user:inference user:sessions:claude_code user:mcp_servers user:file_upload"
    private static let backupKey = "claudeCredentialsBackup"
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ClangNotch", category: "ClaudeOAuth")

    /// refresh token을 새 액세스 토큰으로 교환한 뒤, 결과를 Claude Code가 읽는 Keychain 항목에
    /// 다시 쓴다.
    ///
    /// 다시 쓰기가 더 중요한 절반이다: 서버가 refresh token을 교체할 수 있고, 우리가 새 것을 혼자
    /// 갖고 있으면 CLI는 죽은 것을 쥐게 된다. CLI와 같은 `security add-generic-password -U` 경로로
    /// 쓰면 두 클라이언트가 같은 자격 증명을 유지한다. 원본 blob은 첫 쓰기 전에 한 번 우리 Keychain
    /// 항목에 백업한다.
    /// 그사이 Claude Code 가 같은 항목을 갱신했을 수 있다: 요청 전과 쓰기 전에 그 토큰을 찾아보고, 더 새 것이면
    /// 덮어쓰지 않고 그것을 쓴다(업스트림 61bf29a·47a4382).
    fileprivate static func refresh(_ creds: Creds) async -> Creds? {
        guard !creds.refreshToken.isEmpty, !creds.rawJSON.isEmpty else { return nil }
        if let newer = await newerInKeychain(than: creds) { return newer }

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token",
            "refresh_token": creds.refreshToken,
            "client_id": clientID,
            "scope": scopes
        ])
        guard request.httpBody != nil else { return nil }

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
            // Claude Code 가 refresh token 을 먼저 썼을 수 있다: 그러면 우리 요청도 실패한다.
            return await newerInKeychain(than: creds)
        }

        let nowMillis = Date().timeIntervalSince1970 * 1000
        // 교체하는 서버는 새 refresh token을 돌려주고, 교체하지 않는 서버는 생략한다.
        let refreshToken = (json["refresh_token"] as? String) ?? creds.refreshToken
        let expiresAt = seconds(json["expires_in"]).map { nowMillis + $0 * 1000 } ?? 0
        let refreshExpiresAt = seconds(json["refresh_token_expires_in"]).map { nowMillis + $0 * 1000 }

        guard let updated = merge(
            into: creds.rawJSON,
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            refreshTokenExpiresAt: refreshExpiresAt
        ) else { return nil }

        if let newer = await newerInKeychain(than: creds) {
            logger.info("Claude Code refreshed the token meanwhile; keeping its token, not writing ours")
            return newer
        }
        let original = creds.rawJSON
        let wroteBack = await Task.detached(priority: .utility) { () -> Bool in
            if !KeychainHelper.exists(key: backupKey) {
                _ = KeychainHelper.save(key: backupKey, value: original)
            }
            return writeToKeychain(updated)
        }.value

        if !wroteBack, refreshToken != creds.refreshToken {
            // 서버가 refresh token을 교체했는데 우리가 저장하지 못해 Claude Code가 이제 죽은 토큰을 쥐고 있다.
            // 다시 로그인해야만 고쳐지므로 시끄럽게 알린다.
            logger.error("Refreshed the token but could not write it back — Claude Code may need `claude /login`")
        }

        return Creds(
            token: accessToken,
            expiresAt: expiresAt,
            refreshToken: refreshToken,
            subscriptionType: creds.subscriptionType,
            rateLimitTier: creds.rateLimitTier,
            rawJSON: updated
        )
    }

    /// Claude Code 가 지금 쥔 것: `creds` 와 다른 토큰이고 만료되지 않았을 때만.
    private static func newerInKeychain(than creds: Creds) async -> Creds? {
        let current = await Task.detached(priority: .utility) { readFromKeychain() }.value
        guard let current, current.token != creds.token, !current.isExpired else { return nil }
        return current
    }

    private static func seconds(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        return nil
    }

    /// 우리 소유가 아닌 필드는 건드리지 않고 자격 증명 blob을 제자리에서 다시 쓴다.
    private static func merge(
        into rawJSON: String,
        accessToken: String,
        refreshToken: String,
        expiresAt: Double,
        refreshTokenExpiresAt: Double?
    ) -> String? {
        guard var json = try? JSONSerialization.jsonObject(with: Data(rawJSON.utf8)) as? [String: Any],
              var oauth = json["claudeAiOauth"] as? [String: Any] else { return nil }
        oauth["accessToken"] = accessToken
        oauth["refreshToken"] = refreshToken
        oauth["expiresAt"] = expiresAt
        if let refreshTokenExpiresAt { oauth["refreshTokenExpiresAt"] = refreshTokenExpiresAt }
        json["claudeAiOauth"] = oauth
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 블로킹(프로세스를 띄운다) — 메인 액터 밖에서 호출한다.
    private static func writeToKeychain(_ json: String) -> Bool {
        let account = ProcessInfo.processInfo.environment["USER"] ?? NSUserName()
        let hex = Data(json.utf8).map { String(format: "%02X", $0) }.joined()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["add-generic-password", "-U", "-a", account, "-s", "Claude Code-credentials", "-X", hex]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch {
            return false
        }
    }
}

// MARK: - 데모

extension ClaudeUsageManager {
    /// `--demo`: 지어낸 할당량 수치로, 네트워크 호출 없이 카드를 보여 준다.
    func demoApply(_ usage: ClaudeUsageData) {
        usageData = usage
        isConfigured = true
        lastError = nil
    }
}
