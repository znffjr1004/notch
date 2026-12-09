import Foundation
import Network

/// 훅 curl을 위한 127.0.0.1의 평범한 HTTP: 연결당 요청 하나, `Content-Length` 본문.
final class HookHTTPServer {
    enum Route {
        case claudeHook
        case permissionHook
        case nextStepHook
        case other
    }

    struct Request {
        let route: Route
        let body: Data
        /// `.permissionHook`과 `.nextStepHook`에 설정된다: 훅의 curl이 답을 얻으려고 이것을 기다린다.
        var reply: HookReply? = nil
    }

    var onRequest: ((Request) -> Void)?
    var onError: ((String) -> Void)?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.hook.server", qos: .userInitiated)
    private var activeHandlers: [ObjectIdentifier: HTTPConnectionHandler] = [:]

    func start(port: UInt16) throws {
        let params = NWParameters.tcp
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return }
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: endpointPort)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ connection: NWConnection) {
        let handler = HTTPConnectionHandler(connection: connection) { [weak self] request in
            debugLog("[Hooks] Received request: \(request.route), body size: \(request.body.count)")
            self?.onRequest?(request)
        } onError: { [weak self] message in
            self?.onError?(message)
        } onComplete: { [weak self] handler in
            self?.queue.async {
                self?.activeHandlers.removeValue(forKey: ObjectIdentifier(handler))
            }
        }

        activeHandlers[ObjectIdentifier(handler)] = handler
        handler.start()
    }
}

private final class HTTPConnectionHandler {
    private let connection: NWConnection
    private let onRequest: (HookHTTPServer.Request) -> Void
    private let onError: (String) -> Void
    private let onComplete: (HTTPConnectionHandler) -> Void

    private var buffer = Data()
    private var headerParsed = false
    private var contentLength: Int = 0
    private var route: HookHTTPServer.Route = .other
    private var didFinish = false
    private var heldReply: HookReply?

    init(
        connection: NWConnection,
        onRequest: @escaping (HookHTTPServer.Request) -> Void,
        onError: @escaping (String) -> Void,
        onComplete: @escaping (HTTPConnectionHandler) -> Void
    ) {
        self.connection = connection
        self.onRequest = onRequest
        self.onError = onError
        self.onComplete = onComplete
    }

    func start() {
        connection.start(queue: .global())
        receiveNext()
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data {
                self.buffer.append(data)
                self.processBuffer()
            }

            if let error {
                self.onError("Hook HTTP receive error: \(error)")
                self.finish()
                return
            }

            if isComplete {
                self.finish()
                return
            }

            self.receiveNext()
        }
    }

    private func processBuffer() {
        if !headerParsed {
            guard let headerRange = buffer.range(of: Data("\r\n\r\n".utf8)) else { return }
            let headerData = buffer.subdata(in: 0..<headerRange.lowerBound)
            parseHeaders(headerData)
            buffer.removeSubrange(0..<headerRange.upperBound)
            headerParsed = true
        }

        guard headerParsed else { return }
        guard buffer.count >= contentLength else { return }

        let body = Data(buffer.prefix(contentLength))
        buffer.removeSubrange(0..<contentLength)
        if route == .permissionHook || route == .nextStepHook {
            // 열어 둔다: 답은 노치에서 오며, 제한 시간이 지나면 아무것도 오지 않는다.
            let reply = HookReply { [weak self] body in self?.sendResponseAndFinish(status: 200, body: body) }
            heldReply = reply
            onRequest(.init(route: route, body: body, reply: reply))
            return
        }
        onRequest(.init(route: route, body: body))
        sendResponseAndFinish(status: 200)
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        connection.cancel()
        // 훅이 먼저 포기했다(에이전트 타임아웃, 중단된 턴): 요청을 버린다.
        heldReply?.connectionClosed()
        onComplete(self)
    }

    private func parseHeaders(_ data: Data) {
        let headerString = String(decoding: data, as: UTF8.self)
        let lines = headerString.split(separator: "\r\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first else { return }

        let parts = requestLine.split(separator: " ")
        if parts.count >= 2 {
            route = Self.route(for: String(parts[1]))
        }

        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("content-length:") {
                let value = trimmed.split(separator: ":").dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces)
                contentLength = Int(value) ?? 0
            }
        }
    }

    private func sendResponseAndFinish(status: Int, body: Data? = nil) {
        var response = Data("HTTP/1.1 \(status) OK\r\n".utf8)
        if let body {
            response += Data("Content-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
            response += body
        } else {
            response += Data("Content-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        }
        connection.send(content: response, completion: .contentProcessed { [weak self] error in
            if let error {
                self?.onError("Hook HTTP send error: \(error)")
            }
            self?.finish()
        })
    }

    private static func route(for path: String) -> HookHTTPServer.Route {
        if path.hasSuffix("/claude-hook") {
            return .claudeHook
        }
        if path.hasSuffix("/permission-hook") {
            return .permissionHook
        }
        if path.hasSuffix("/next-step-hook") {
            return .nextStepHook
        }
        return .other
    }
}

/// 열려 있는 `/permission-hook` 또는 `/next-step-hook` 요청 하나. `send`(결정 본문, 또는
/// "결정 없음"이면 nil)와 연결 종료 중 정확히 하나가 이기고, 다른 쪽은 아무 일도 하지 않게 된다.
final class HookReply: @unchecked Sendable {
    private let lock = NSLock()
    private let deliver: (Data?) -> Void
    private var isDone = false
    private var closedEarly = false
    private var onClose: (() -> Void)?

    init(deliver: @escaping (Data?) -> Void) {
        self.deliver = deliver
    }

    func send(_ body: Data?) {
        lock.lock()
        guard !isDone else { lock.unlock(); return }
        isDone = true
        // 핸들러가 이 응답을 캡처한다. 답이 나가면 버려서 순환을 끊는다.
        onClose = nil
        lock.unlock()
        deliver(body)
    }

    /// 답이 오기 전에 훅의 연결이 끊어지면 `handler`를 한 번 실행한다. 이미 끊어졌어도 실행한다.
    func setOnClose(_ handler: @escaping () -> Void) {
        lock.lock()
        if closedEarly {
            lock.unlock()
            handler()
            return
        }
        onClose = handler
        lock.unlock()
    }

    fileprivate func connectionClosed() {
        lock.lock()
        guard !isDone else { lock.unlock(); return }
        isDone = true
        closedEarly = true
        let handler = onClose
        onClose = nil
        lock.unlock()
        handler?()
    }
}
