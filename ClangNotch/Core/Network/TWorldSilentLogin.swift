import WebKit

/// T world 자신의 페이지가 잔여량 엔드포인트로 보내는 요청 헤더를 기록해서, 네이티브 클라이언트가 그대로 반복할 수
/// 있게 한다. 헤더 집합은 사이트가 바꾸는 것인데, 실제 요청에서 읽어 오면 다시 리버스 엔지니어링하지 않고도 그 변화를
/// 따라간다.
@MainActor
enum TWorldHeaderCapture {
    static let userScript = WKUserScript(source: """
        (function () {
          if (window.__cnHooked) return;
          window.__cnHooked = true;
          window.__cnBalanceRequest = null;
          var target = '/core-balance/v1/balances';
          var open = XMLHttpRequest.prototype.open, setH = XMLHttpRequest.prototype.setRequestHeader, send = XMLHttpRequest.prototype.send;
          XMLHttpRequest.prototype.open = function (m, u) { this.__cnUrl = String(u); this.__cnMethod = String(m || 'GET'); this.__cnHeaders = {}; return open.apply(this, arguments); };
          XMLHttpRequest.prototype.setRequestHeader = function (k, v) { if (this.__cnHeaders) this.__cnHeaders[k] = String(v); return setH.apply(this, arguments); };
          XMLHttpRequest.prototype.send = function () { if (this.__cnUrl && this.__cnUrl.indexOf(target) !== -1) window.__cnBalanceRequest = { url: this.__cnUrl, method: this.__cnMethod, headers: this.__cnHeaders }; return send.apply(this, arguments); };
          var f = window.fetch;
          if (f) window.fetch = function (input, init) {
            try {
              var u = typeof input === 'string' ? input : (input && input.url);
              if (u && u.indexOf(target) !== -1) {
                var h = {}, hh = (init && init.headers) || (input && input.headers);
                if (hh) { if (typeof hh.forEach === 'function') hh.forEach(function (v, k) { h[k] = String(v); }); else for (var k in hh) h[k] = String(hh[k]); }
                window.__cnBalanceRequest = { url: String(u), method: String((init && init.method) || (input && input.method) || 'GET'), headers: h };
              }
            } catch (e) {}
            return f.apply(this, arguments);
          };
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false)

    struct Capture: Equatable {
        var endpoint: URL?
        var headers: [String: String] = [:]
        var isEmpty: Bool { headers.isEmpty && endpoint == nil }
    }

    private struct Raw: Decodable {
        let url: String
        let headers: [String: String]
    }

    /// `timeout` 초까지 폴링한다. 페이지는 로드 직후 잔여량 요청을 보낸다.
    static func read(from webView: WKWebView, timeout: TimeInterval = 8) async -> Capture {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let raw = try? await webView.evaluateJavaScript("JSON.stringify(window.__cnBalanceRequest)") as? String,
               raw != "null", let data = raw.data(using: .utf8),
               let request = try? JSONDecoder().decode(Raw.self, from: data) {
                let endpoint = URL(string: request.url, relativeTo: webView.url)?.absoluteURL
                let headers = request.headers.filter { !TWorldClient.reservedHeaders.contains($0.key.lowercased()) }
                return Capture(endpoint: endpoint, headers: headers)
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return Capture()
    }
}

/// 창을 보이지 않고 만료된 T world 세션을 복구한다. T world 는 T ID 의 "로그인 정보 유지" 옵션을 숨기므로, 돌아갈
/// 유일한 길은 저장된 T ID 자격 증명을 T ID 자신의 폼에 입력하는 것이다. 비밀번호 암호화와 reCAPTCHA 토큰은 그 페이지의
/// 스크립트가 처리한다.
@MainActor
final class TWorldSilentLogin: NSObject, WKNavigationDelegate {
    private static let loginHost = "auth.skt-id.co.kr"
    private let webView: WKWebView
    private let credentials: TWorldCredentials?
    typealias Recovered = (cookies: [HTTPCookie], capture: TWorldHeaderCapture.Capture)
    private var continuation: CheckedContinuation<Recovered, Error>?
    private var submitted = false
    private var mainFrameStatus = 200
    private var forcedSignIn = false
    /// 세션에 회선 컨텍스트가 없을 때 T world 가 직접 리디렉트하는 인계 페이지.
    private static let signInURL = URL(string: "https://www.tworld.co.kr/web/login/login-popup?isPopup=N&popup_request_yn=N&returnURL=/web/myt-data/balance")!

    private init(credentials: TWorldCredentials?) {
        self.credentials = credentials
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: TWorldLoginWindow.profileID)
        configuration.userContentController.addUserScript(TWorldHeaderCapture.userScript)
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        super.init()
        webView.customUserAgent = TWorldClient.userAgent
        webView.navigationDelegate = self
    }

    /// 로그인 흐름 밖의 페이지가 로드되면 T world 쿠키와 페이지의 잔여량 요청 헤더, 또는 45초 뒤에도 T ID 가 폼을 보여
    /// 주면 `loginRequired`.
    static func recover(credentials: TWorldCredentials?) async throws -> Recovered {
        try await TWorldSilentLogin(credentials: credentials).run()
    }

    private func run() async throws -> Recovered {
        let deadline = Task { [weak self] in
            try await Task.sleep(for: .seconds(45))
            self?.finish(.failure(TWorldError.loginRequired))
        }
        defer {
            deadline.cancel()
            webView.stopLoading()
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            webView.load(URLRequest(url: TWorldClient.pageURL))
        }
    }

    private func finish(_ result: Result<Recovered, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url else { return }
        if url.host == Self.loginHost {
            // 복구당 제출은 한 번: 틀린 비밀번호를 재시도해서 계정이 잠기면 안 된다.
            guard let credentials, !submitted else { return }
            submitted = true
            webView.evaluateJavaScript(Self.fillScript(credentials))
            return
        }
        // 만료된 세션은 먼저 /web/login/login-popup 에 도착하고, 그것이 T ID 로 인계한다.
        guard url.host == TWorldClient.pageURL.host, !url.path.hasPrefix("/web/login") else { return }
        // 서버 쪽 회선 컨텍스트가 만료된 로그인 세션은 잔여량 페이지를 500 오류 페이지로 렌더한다(2026-09-23). 그 컨텍스트는
        // T ID 인계로만 다시 만들어지고, T world 는 스스로 거기로 리디렉트하지 않으므로, 그 경로를 우리가 한 번 탄다.
        if mainFrameStatus != 200 {
            guard !forcedSignIn else { finish(.failure(TWorldError.serviceUnavailable)); return }
            forcedSignIn = true
            webView.load(URLRequest(url: Self.signInURL))
            return
        }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        Task { [weak self] in
            // 페이지 자신의 잔여량 요청이 API 가 현재 요구하는 헤더를 싣고 있다.
            let capture = await TWorldHeaderCapture.read(from: webView)
            let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
                store.getAllCookies { continuation.resume(returning: $0) }
            }
            self?.finish(.success((cookies.filter(TWorldClient.isTWorldCookie), capture)))
        }
    }

    /// T ID 의 Vue 폼을 기다려서, v-model 이 입력 이벤트를 보도록 네이티브 setter 로 두 필드를 채우고 로그인 버튼을 누른다.
    private static func fillScript(_ credentials: TWorldCredentials) -> String {
        let literal = { (value: String) -> String in
            let data = try! JSONSerialization.data(withJSONObject: [value])
            return String(decoding: data.dropFirst().dropLast(), as: UTF8.self)
        }
        return """
        (function () {
          var tries = 0;
          var timer = setInterval(function () {
            var id = document.querySelector('#inputId');
            var pw = document.querySelector('#inputPassword');
            var button = document.querySelector('button[data-click-id="login"]');
            if (!id || !pw || !button) { if (++tries > 150) clearInterval(timer); return; }
            clearInterval(timer);
            var set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
            set.call(id, \(literal(credentials.id)));
            id.dispatchEvent(new Event('input', { bubbles: true }));
            set.call(pw, \(literal(credentials.password)));
            pw.dispatchEvent(new Event('input', { bubbles: true }));
            setTimeout(function () { button.click(); }, 1500);
          }, 100);
        })();
        """
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = navigationAction.request.url?.scheme
        decisionHandler(scheme == "https" || scheme == "about" ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            mainFrameStatus = http.statusCode
        }
        decisionHandler(.allow)
    }
}
