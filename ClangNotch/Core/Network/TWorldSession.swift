import Combine
import Foundation

@MainActor
final class TWorldSession: ObservableObject {
    static let shared = TWorldSession()

    @Published private(set) var balance: TWorldBalance?
    @Published private(set) var isRefreshing = false
    @Published private(set) var requiresLogin = true
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastAttempt: Date?
    @Published private(set) var hasCredentials = false

    private let vault = TWorldCookieVault()
    private let client = TWorldClient()
    private var cookies: [HTTPCookie] = []
    /// T world 페이지에서 가로챈 요청 헤더와 URL(`TWorldHeaderCapture` 참고).
    private var headers: [String: String] = [:]
    private var endpoint: URL?
    private var lastCaptureAt: Date?
    private var credentials: TWorldCredentials?
    private var restoreTask: Task<Void, Never>?
    private var generation = 0
    private var loginWindow: TWorldLoginWindow?
    private var silentLogins: [Date] = []
    private var refreshTask: Task<Void, Never>?
    private var keepAliveTimer: Timer?

    var canRefresh: Bool {
        !requiresLogin && !isRefreshing && (lastAttempt.map { Date().timeIntervalSince($0) >= 180 } ?? true)
    }

    /// 10분 루프가 다시 조회할 수 있는 때. 뒤따르는 틱은 최대 30초 늦을 수 있다.
    var nextAutoRefresh: Date? { lastAttempt?.addingTimeInterval(600) }

    /// `--demo --demo-scene tether`: 지어낸 잔여량. 계정에는 묻지 않는다.
    func demoApply(_ balance: TWorldBalance) {
        self.balance = balance
        requiresLogin = false
        errorMessage = nil
    }

    func prepare() async {
        // 데모는 `demoApply` 의 숫자만 보여 준다: 실제 새로고침은 이 계정의 잔여량을 녹화물에 넣게 된다.
        guard AppSettings.shared.enableTWorld, !DemoMode.isActive else { return }
        if let restoreTask { await restoreTask.value; return }
        let task = Task {
            do {
                let stored = try await vault.load()
                cookies = stored.cookies
                headers = stored.headers
                endpoint = stored.endpoint
                credentials = try await vault.loadCredentials()
                hasCredentials = credentials != nil
                requiresLogin = cookies.isEmpty && credentials == nil
                if !requiresLogin { startKeepAlive() }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        restoreTask = task
        await task.value
    }

    /// BFF 의 회선 컨텍스트(서버 쪽에서 T-SvcMgmtNum/T-DubScrbInfo 를 채우는 것)는 약 30분 유휴하면 만료되고, 새 T ID
    /// 인계로만 다시 만들어진다. 10분마다 한 번 조회하면 어떤 카드가 보이는지와 상관없이 살아 있으므로, WebView 경로는
    /// 예외로 남는다. 첫 조회는 실행 직후에 돈다.
    private func startKeepAlive() {
        guard keepAliveTimer == nil else { return }
        let timer = Timer(timeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        keepAliveTimer = timer
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            await self?.refresh()
        }
    }

    private func stopKeepAlive() {
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
    }

    /// SKT 공유 데이터 스위치: 끄면 조회와 자동 로그인이 즉시 멈춘다.
    func syncWithSettings() async {
        guard AppSettings.shared.enableTWorld else { stopKeepAlive(); return }
        await prepare()
        if !requiresLogin { startKeepAlive() }
    }

    /// 자체 태스크로 실행된다: 새로고침을 요청한 카드는 팝오버나 속도 탭이 열려 있는 동안만 살아 있고, 닫는다고 해서
    /// 로그인 도중을 취소하면 안 된다.
    func refresh(force: Bool = false) async {
        guard AppSettings.shared.enableTWorld, !DemoMode.isActive else { return }
        if let refreshTask { await refreshTask.value; return }
        let task = Task { [self] in
            await performRefresh(force: force)
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func performRefresh(force: Bool) async {
        await prepare()
        guard !requiresLogin, !isRefreshing else { return }
        // 수동 새로고침에도 쿨다운이 있다: T world 는 120분에 50회 조회를 허용한다. 600 이 아니라 570: 유지 틱은 600초마다
        // 돌고 그 조회는 틱 직후에 시작하므로, 정확히 600 이면 틱 하나걸러 하나씩 건너뛰었다(10분이 아니라 10~20분 간격).
        guard lastAttempt.map({ Date().timeIntervalSince($0) >= (force ? 180 : 570) }) ?? true else { return }
        isRefreshing = true
        lastAttempt = Date()
        let currentGeneration = generation
        defer { isRefreshing = false }
        do {
            let (newBalance, updatedCookies) = try await fetchRecoveringSession()
            guard currentGeneration == generation else { return }
            try await vault.save(updatedCookies, headers: headers, endpoint: endpoint)
            guard currentGeneration == generation else { return }
            cookies = updatedCookies
            balance = newBalance
            errorMessage = nil
        } catch {
            guard currentGeneration == generation else { return }
            if case TWorldError.loginRequired = error { requiresLogin = true }
            errorMessage = error.localizedDescription
        }
    }

    /// T world 는 하루 로그인 횟수를 제한하므로, 조용한 복구에는 상한이 있다. 그 너머는 사용자가 로그인한다.
    private func fetchRecoveringSession() async throws -> (TWorldBalance, [HTTPCookie]) {
        do { return try await client.fetch(cookies: cookies, headers: headers, endpoint: endpoint) }
        catch let error as TWorldError { return try await recover(after: error) }
    }

    private func recover(after error: TWorldError) async throws -> (TWorldBalance, [HTTPCookie]) {
        // 서버 오류는 한 번의 재캡처가 가치가 있다: 2026-09-23 에 API 가 요구하는 헤더(T-SvcMgmtNum, T-DubScrbInfo)가
        // 바뀌었고, 현재 값 집합을 얻을 곳은 페이지 자신의 요청뿐이다. 그래도 30분에 한 번을 넘기지 않는다.
        let staleCapture = lastCaptureAt.map { Date().timeIntervalSince($0) > 1_800 } ?? true
        guard error == .loginRequired || (error == .serviceUnavailable && (headers.isEmpty || staleCapture)) else { throw error }
        silentLogins.removeAll { Date().timeIntervalSince($0) > 86_400 }
        guard silentLogins.count < 12 else { throw TWorldError.loginRequired }
        silentLogins.append(Date())
        let recovered = try await TWorldSilentLogin.recover(credentials: credentials)
        adopt(recovered.capture)
        return try await client.fetch(cookies: recovered.cookies, headers: headers, endpoint: endpoint)
    }

    private func adopt(_ capture: TWorldHeaderCapture.Capture) {
        lastCaptureAt = Date()
        guard !capture.isEmpty else { return }
        headers = capture.headers
        endpoint = capture.endpoint
    }

    /// 키체인에만 저장한다. 다음 새로고침이 바로 그것으로 로그인한다.
    func saveCredentials(id: String, password: String) async {
        await prepare()
        let trimmed = TWorldCredentials(id: id.trimmingCharacters(in: .whitespaces), password: password)
        do {
            try await vault.saveCredentials(trimmed)
            credentials = trimmed
            hasCredentials = true
            requiresLogin = false
            errorMessage = nil
            lastAttempt = nil
            startKeepAlive()
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func showLogin() {
        if let loginWindow { loginWindow.show(); return }
        Task { [self] in
            await prepare()
            if let loginWindow { loginWindow.show(); return }
            let window = TWorldLoginWindow(cookies: cookies) { [weak self] newCookies, capture in
                guard let self else { return }
                guard !self.isRefreshing else { throw TWorldError.serviceUnavailable }
                self.isRefreshing = true
                defer { self.isRefreshing = false }
                self.generation += 1
                self.adopt(capture)
                let (newBalance, updatedCookies) = try await self.client.fetch(cookies: newCookies, headers: self.headers, endpoint: self.endpoint)
                try await self.vault.save(updatedCookies, headers: self.headers, endpoint: self.endpoint)
                self.cookies = updatedCookies
                self.balance = newBalance
                self.requiresLogin = false
                self.errorMessage = nil
                self.lastAttempt = Date()
                self.startKeepAlive()
            } onClosed: { [weak self] in
                self?.loginWindow = nil
            }
            loginWindow = window
            window.show()
        }
    }

    func disconnect() async {
        await prepare()
        generation += 1
        loginWindow?.close()
        stopKeepAlive()
        do {
            try await vault.clear()
            requiresLogin = true
            cookies = []
            headers = [:]
            endpoint = nil
            lastCaptureAt = nil
            credentials = nil
            hasCredentials = false
            await TWorldLoginWindow.clearWebsiteData()
            balance = nil
            lastAttempt = nil
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
