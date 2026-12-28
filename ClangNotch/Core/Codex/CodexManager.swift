//
//  CodexManager.swift
//  ClangNotch
//
//  OpenAI Codex CLI JSONL 세션 연동을 위해 작성
//

import Foundation
import Combine
import AppKit
import SQLite3

@MainActor
final class CodexManager: ObservableObject {
    static let shared = CodexManager()

    // MARK: - 게시 프로퍼티

    @Published private(set) var availableSessions: [CodexSession] = []
    @Published var selectedSession: CodexSession?
    @Published private(set) var state: CodexState = CodexState()
    @Published private(set) var rateLimits = CodexRateLimits() {
        didSet {
            // 건너뛰게 될 5분 카운트다운 대신 실제 다음 폴링 시각을 보여 준다.
            if let resetsAt = weeklyLimitResetsAt { nextRateLimitRefreshAt = resetsAt.addingTimeInterval(60) }
        }
    }
    /// 주간 윈도우가 소진된 동안 설정된다: 이 시각 전에는 바뀔 수 없다.
    private var weeklyLimitResetsAt: Date? {
        guard let week = rateLimits.secondary, week.usedPercent >= 100,
              let resetsAt = week.resetsAt, resetsAt > Date() else { return nil }
        return resetsAt
    }
    @Published private(set) var isRefreshingRateLimits = false
    /// 마지막 앱 서버 읽기가 한도 없이 끝난 때. 어디서든 더 새 값이 오면 지운다(업스트림 83daa44).
    @Published private(set) var rateLimitReadFailedAt: Date?
    @Published private(set) var nextRateLimitRefreshAt: Date?
    private var primaryRateLimitUpdatedAt = Date.distantPast
    private var secondaryRateLimitUpdatedAt = Date.distantPast

    /// 세션별 상태 추적
    @Published private(set) var sessionStates: [String: CodexState] = [:]

    /// 어느 세션이든 정상적으로 마지막으로 끝낸 턴(task_complete). 닫힌 노치의 Done과 완료 드롭다운을 구동한다.
    @Published private(set) var lastCompletedTurn: CompletedTurn? {
        didSet {
            guard !DemoMode.isActive, let id = lastCompletedTurn?.sessionId,
                  let file = availableSessions.first(where: { $0.id == id })?.jsonlFile else { return }
            unseenTurns.turnEnded(file.path)
        }
    }
    /// 확인 필요: 끝난 턴을 아직 안 본 세션, rollout 파일 경로로. 경로라서 재시작 뒤에도 스캔이 그 파일을
    /// 곧장 다시 찾는다(5분이 지났어도).
    // ponytail: SSH 호스트의 세션은 미러가 비워지면(앱 재시작, 연결 끊김) 표시가 남아도 행이 사라진다. 놓치는 일이 생기면
    // `RemoteCodexManager`가 표시된 파일을 미러에 남기게 한다
    @Published private(set) var unseenTurns = UnseenTurns(key: "codexUnseenTurns")

    /// 사용자가 이 세션의 끝난 턴을 봤다(세션 화면, 완료 알림에서 이동).
    func acknowledge(_ sessionId: String) {
        guard let file = availableSessions.first(where: { $0.id == sessionId })?.jsonlFile else { return }
        unseenTurns.seen(file.path)
    }

    func isUnseen(_ session: CodexSession) -> Bool { unseenTurns.contains(session.jsonlFile.path) }

    var pendingInputRequests: [CodexInputRequest] {
        sessionStates.values.compactMap(\.pendingInputRequest)
    }

    /// 기억해 두어, 기록을 다시 불러와도 닫은 질문이 되살아나지 않게 한다.
    private var dismissedInputRequestIDs: Set<String> = []

    /// 답이 트랜스크립트에 도달하지 못한 질문에 대한 NEEDS YOU 카드의 X.
    func dismissInputRequest(id: String) {
        dismissedInputRequestIDs.insert(id)
        for (sessionId, var sessionState) in sessionStates where sessionState.pendingInputRequest?.id == id {
            sessionState.pendingInputRequest = nil
            sessionStates[sessionId] = sessionState
        }
    }

    /// 답이 Codex 앱으로 가는 중인 질문. 두 번째 탭이 두 번째 메시지를 보내지 못하게 한다.
    private var answeringInputRequestIDs: Set<String> = []

    /// 질문 드롭다운이 이 질문에 직접 답할 수 있는지: 모든 질문에는 고를 옵션이 있고,
    /// 들어갈 길이 있는 두 종류 중 하나여야 한다. 턴보다 오래 사는 Codex 앱 질문
    /// (`request_user_input_async`)은 앱을 거치고, 터미널 세션의
    /// `request_user_input`(Plan 모드)은 공유 데몬을 거친다. 앱 자체의
    /// Plan 모드 질문에는 둘 다 없다.
    func canAnswerFromNotch(_ request: CodexInputRequest, sessionId: String) -> Bool {
        guard request.questions.allSatisfy({ !$0.options.isEmpty }) else { return false }
        // SSH 호스트의 세션: 그곳의 Codex 소켓에는 닿을 수 없다.
        guard !isRemote(sessionId) else { return false }
        // TUI는 스레드마다 이 파일을 남기지만, 앱과 휴대폰의 스레드에는 없다.
        return request.isAsync || FileManager.default.fileExists(
            atPath: NSHomeDirectory() + "/.codex/tui-thread-reference-capabilities/" + sessionId)
    }

    /// Codex 질문에 대한 질문 드롭다운의 답. `answers`는 각 질문의 텍스트를
    /// 고른 레이블에 대응시킨다. Codex가 받을 수 없으면 대신 세션으로 간다.
    func answerInputRequest(_ request: CodexInputRequest, sessionId: String, answers: [String: Any]) {
        // `--demo`: 스크립트가 선택을 받아 Claude 질문처럼 그 질문을 내린다.
        if DemoMode.isActive {
            DemoDriver.shared.answer(sessionId: sessionId)
            return
        }
        let picked = request.questions.enumerated().compactMap { index, question in
            (answers[question.question] as? String).map { (index: index, question: question.question, answer: $0) }
        }
        guard picked.count == request.questions.count, !answeringInputRequestIDs.contains(request.id) else { return }
        // 앱은 답을 사용자의 다음 메시지로 받고, 데몬은 도구의 결과로 받는다.
        let send: @Sendable () -> CodexAppIPC.Outcome
        if request.isAsync {
            guard let text = CodexAppIPC.questionReply(callId: request.id, answers: picked) else { return }
            send = { CodexAppIPC.sendMessage(threadId: sessionId, text: text) }
        } else {
            let labels = picked.map(\.answer)
            send = { CodexDaemonIPC.answerQuestion(threadId: sessionId, callId: request.id, labels: labels) }
        }
        answeringInputRequestIDs.insert(request.id)
        Task.detached(priority: .userInitiated) {
            let outcome = send()
            debugLog("[Codex] Question \(request.id.prefix(13)) answered from the notch: \(outcome)")
            var stillWaiting = true
            if case .unknown = outcome {
                // 앱의 응답이 없다: 기록에 답 줄이 들어와 질문이 사라지는 것만이 도착의 증거다(업스트림 3e61744).
                try? await Task.sleep(for: .seconds(15))
                stillWaiting = await MainActor.run {
                    CodexManager.shared.pendingInputRequests.contains { $0.id == request.id }
                }
            }
            guard Self.opensApp(after: outcome, questionStillWaiting: stillWaiting) else { return }
            await MainActor.run {
                let manager = CodexManager.shared
                manager.answeringInputRequestIDs.remove(request.id)
                if let session = manager.availableSessions.first(where: { $0.id == sessionId }) {
                    manager.focusApp(for: session)
                }
            }
        }
    }

    /// 노치에서 보낸 답 뒤에 Codex 앱을 앞으로 가져올지: 거절이면 늘, 응답이 없었으면 15초 뒤에도 질문이 남았을 때만.
    nonisolated static func opensApp(after outcome: CodexAppIPC.Outcome, questionStillWaiting: Bool) -> Bool {
        switch outcome {
        case .accepted: false
        case .refused: true
        case .unknown: questionStillWaiting
        }
    }

    /// 마지막 활동 시각을 추적한다(유예 기간용)
    private var lastActivityTime: Date = Date.distantPast
    private let activityGracePeriod: TimeInterval = 1.0

    /// 어느 세션이든 활동이 있으면 True
    var hasAnySessionActivity: Bool {
        for sessionState in sessionStates.values {
            if sessionState.isActive {
                lastActivityTime = Date()
                return true
            }
        }
        if state.isActive {
            lastActivityTime = Date()
            return true
        }

        let timeSinceLastActivity = Date().timeIntervalSince(lastActivityTime)
        if timeSinceLastActivity < activityGracePeriod {
            return true
        }

        return false
    }

    // MARK: - 비공개 프로퍼티

    private let codexDir: URL = {
        if let pw = getpwuid(getuid()), let home = pw.pointee.pw_dir {
            let homePath = String(cString: home)
            return URL(fileURLWithPath: homePath).appendingPathComponent(".codex")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }()

    private var sessionsDir: URL { codexDir.appendingPathComponent("sessions") }
    /// SSH 호스트에서 미러링한 세션 파일(`RemoteCodexManager`). `sessionsDir`처럼 스캔한다.
    private var remoteSessionsDir: URL { CodexSession.remoteMirrorRoot }

    /// 세션 id별 스레드 이름: 화면에 있는 세션에 대해서는 `state_5.sqlite`의 앱 스레드 목록이
    /// `session_index.jsonl`보다 우선한다(스레드 이름을 바꾸면 거기에 한 줄이 추가된다).
    @Published private(set) var threadNames: [String: String] = [:]
    private var threadNamesReadAt: Date?
    private var indexThreadNames: [String: String] = [:]
    private var stateThreadNamesKey: String?
    private var stateThreadNames: [String: String] = [:]

    private var sessionScanTimer: Timer?
    private var rateLimitRefreshTimer: Timer?
    private var rateLimitProcess: Process?
    private var rateLimitAnswered = false
    /// 답하지 않는 앱 서버는 이만큼 뒤에 멈춰, 다음 갱신이 시작될 수 있게 한다.
    private static let rateLimitReadLimit: TimeInterval = 20
    /// SIGTERM 뒤 SIGKILL 까지: npm 설치본은 node 래퍼라 SIGTERM 만 네이티브 app-server 에 넘기고,
    /// 바로 SIGKILL 하면 래퍼만 죽어 app-server 가 고아로 남는다.
    private static let rateLimitKillGrace: TimeInterval = 2
    private var rateLimitOutputBuffer = Data()
    private var sessionWatchers: [String: DispatchSourceFileSystemObject] = [:]
    private var sessionFileHandles: [String: FileHandle] = [:]
    private var sessionReadPositions: [String: UInt64] = [:]
    private var sessionLineBuffers: [String: JSONLLineBuffer] = [:]
    private var isLoadingHistoryBySession: [String: Bool] = [:]
    private var externalImportSessions: Set<String> = []
    private var sessionActivityCache: [URL: (modifiedAt: Date, fileSize: UInt64, activity: Date?)] = [:]

    /// 조용한 working 세션마다 살아 있는 기록 프로세스가 있는지 마지막으로 확인한 시각(`clearEndedSessions`).
    private var endedCheckTimes: [String: Date] = [:]

    /// 유휴 상태를 감지하는 타이머
    private var idleCheckTimer: Timer?
    private let idleCheckDelay: TimeInterval = 3.0
    private let staleLineAfter: TimeInterval = 120

    // MARK: - 날짜 포매터

    nonisolated(unsafe) private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plainISO8601Formatter = ISO8601DateFormatter()

    // MARK: - 초기화

    private init() {
        debugLog("[Codex] ========================================")
        debugLog("[Codex] CodexManager initializing...")
        debugLog("[Codex] Codex dir: \(codexDir.path)")
        debugLog("[Codex] Sessions dir: \(sessionsDir.path)")
        debugLog("[Codex] ========================================")
        if AppSettings.shared.showSourceCodex {
            startSessionScanning()
            startRateLimitRefreshing()
        } else {
            removePermissionHook()
        }
    }

    /// Codex 를 끄면 우리 권한 훅을 `~/.codex/hooks.json` 에서 뺀다(업스트림 2673724).
    private func removePermissionHook() {
        guard !DemoMode.isActive else { return }
        do {
            try PermissionHooks.remove(from: codexDir.appendingPathComponent("hooks.json"))
        } catch {
            debugLog("[Codex] Could not remove permission hook: \(error.localizedDescription)")
        }
    }

    /// Codex가 스레드에 붙이는 이름(`session_index.jsonl`). 파일이 바뀌면 다시 읽는다.
    private func loadThreadNames(for sessionIDs: [String]) {
        let file = codexDir.appendingPathComponent("session_index.jsonl")
        if let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           modified != threadNamesReadAt,
           let text = try? String(contentsOf: file, encoding: .utf8) {
            threadNamesReadAt = modified
            var names: [String: String] = [:]
            for line in text.split(separator: "\n") {
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let id = json["id"] as? String,
                      let name = json["thread_name"] as? String, !name.isEmpty else { continue }
                names[id] = name
            }
            indexThreadNames = names
        }
        loadStateThreadNames(for: sessionIDs)
        let names = indexThreadNames.merging(stateThreadNames) { _, state in state }
        if names != threadNames { threadNames = names }
    }

    /// Codex 앱은 대부분의 스레드 이름을 `session_index.jsonl`이 아니라 데이터베이스에만 둔다:
    /// 이름을 바꿨으면 `name`, 아니면 앱이 만든 `title`이다. 데이터베이스나
    /// 화면의 세션이 바뀔 때만 다시 읽는다.
    private func loadStateThreadNames(for sessionIDs: [String]) {
        let db = codexDir.appendingPathComponent("state_5.sqlite")
        let modified = [db, codexDir.appendingPathComponent("state_5.sqlite-wal")].map {
            (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?
                .timeIntervalSince1970 ?? 0
        }
        let ids = sessionIDs.sorted()
        let key = "\(modified)|\(ids)"
        guard key != stateThreadNamesKey else { return }
        stateThreadNamesKey = key
        stateThreadNames = Self.stateNames(of: ids, in: db)
    }

    nonisolated static func stateNames(of ids: [String], in db: URL) -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(db.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [:] }
        sqlite3_busy_timeout(handle, 100)
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let sql = "SELECT id, coalesce(nullif(name, ''), title) FROM threads WHERE id IN (\(placeholders))"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, id) in ids.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), id, -1, transient)
        }
        var names: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let idText = sqlite3_column_text(statement, 0),
                  let nameText = sqlite3_column_text(statement, 1) else { continue }
            // 제목 없는 스레드의 제목은 첫 메시지 전체이므로 첫 줄만 남긴다.
            let name = String(cString: nameText).split(whereSeparator: \.isNewline).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if !name.isEmpty { names[String(cString: idText)] = name }
        }
        return names
    }

    // MARK: - 공개 메서드

    /// 활성 Codex 세션을 스캔한다
    func scanForSessions() {
        let fm = FileManager.default
        var sessions: [CodexSession] = []
        // 알려진 한도가 없고 어느 윈도우도 일주일보다 길지 않을 때만 읽는다.
        let needsRateLimits = !rateLimits.hasData
        let rateLimitThreshold = Date().addingTimeInterval(-7 * 86_400)
        var rateLimitFiles: [URL] = []

        debugLog("[Codex] Scanning for sessions...")

        guard fm.fileExists(atPath: sessionsDir.path) else {
            debugLog("[Codex] Sessions directory does not exist")
            availableSessions = []
            return
        }

        clearEndedSessions()

        // Codex는 세션을 ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl 에 저장한다
        // 최근 세션 파일을 찾는다(최근 5분)
        let recentThreshold = Date().addingTimeInterval(-300)
        let retainedFiles = Set(availableSessions.compactMap { session -> String? in
            guard let state = sessionStates[session.id],
                  state.isActive || state.pendingInputRequest != nil else { return nil }
            return session.jsonlFile.path
        }).union(unseenTurns.marks.keys)

        // 이 Mac 자체의 세션, 그다음 SSH 호스트에서 미러링한 세션(`RemoteCodexManager`).
        for (root, isRemote) in [(sessionsDir, false), (remoteSessionsDir, true)] {
            let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )

            while let fileURL = enumerator?.nextObject() as? URL {
                guard fileURL.pathExtension == "jsonl",
                      fileURL.lastPathComponent.hasPrefix("rollout-") else {
                    continue
                }

                let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                // 호스트의 세션은 다른 계정으로 실행될 수 있다: 그 한도는 이 Mac의 것이 아니다.
                if needsRateLimits, !isRemote, modDate > rateLimitThreshold { rateLimitFiles.append(fileURL) }

                // 조용한 working 세션이나 답하지 않은 질문은 만료되면 안 된다.
                if retainedFiles.contains(fileURL.path)
                    || (modDate > recentThreshold
                        && (latestCodexActivityDate(in: fileURL, modifiedAt: modDate) ?? .distantPast) > recentThreshold) {
                    // 같은 스레드가 여기와 호스트에 모두 있다(동기화된 홈 폴더): 이 Mac의 것이 우선한다.
                    if let session = Self.parseSessionFromFile(fileURL), !sessions.contains(where: { $0.id == session.id }) {
                        debugLog("[Codex] Found session: \(session.displayName) (id: \(session.id.prefix(8))...)")
                        sessions.append(session)
                    }
                }
            }
        }
        sessionActivityCache = sessionActivityCache.filter { $0.value.modifiedAt > recentThreshold }

        // 여러 Codex 작업이 열려 있을 때 파일 수정 순서는 계정 사용량 순서로
        // 믿을 만하지 않다. 각 로더는 JSONL 이벤트의
        // 타임스탬프를 비교하므로, 최근 rollout은 모두 오래된 세션이 이기는 일 없이
        // 자신의 가장 새로운 해당 윈도우를 안전하게 반영할 수 있다.
        for file in rateLimitFiles {
            loadLatestRateLimits(from: file)
        }

        loadThreadNames(for: sessions.map(\.id))

        // 타임스탬프순으로 정렬(최신 우선)
        sessions.sort { $0.timestamp > $1.timestamp }

        debugLog("[Codex] Total sessions found: \(sessions.count)")
        // 같은 세션을 찾은 재스캔은 노치를 다시 게시하거나 다시 만들면 안 된다.
        if availableSessions != sessions { availableSessions = sessions }

        // 선택된 세션이 없으면 첫 번째를 자동 선택
        if selectedSession == nil && sessions.count == 1 {
            selectSession(sessions[0])
        }

        // 더 이상 사용할 수 없는 선택된 세션은 해제
        if let selected = selectedSession,
           !sessions.contains(where: { $0.id == selected.id }) {
            selectedSession = nil
            state = CodexState()
        }

        // 모든 세션을 감시
        let currentSessionIds = Set(sessions.map { $0.id })

        for session in sessions {
            if sessionWatchers[session.id] == nil {
                startWatchingSession(session)
            }
        }

        // 더 이상 활성이 아닌 세션 감시를 중단
        let watchedIds = Array(sessionWatchers.keys)
        for watchedId in watchedIds where !currentSessionIds.contains(watchedId) {
            stopWatchingSession(id: watchedId)
        }
    }

    /// 종료된 Codex 프로세스가 남긴 실행 중 도구나 열린 질문을 정리한다. 그 상태는
    /// 침묵 타임아웃에서 제외되고 출력도 영영 도착하지 않으므로,
    /// 그대로 두면 앱이 재시작될 때까지 working으로 읽힌다. lsof는 메인 액터 밖에서,
    /// 1분간 조용한 뒤에만, 세션당 최대 1분에 한 번 실행한다.
    private func clearEndedSessions() {
        let now = Date()
        let quiet = availableSessions.filter { session in
            guard let state = sessionStates[session.id],
                  !state.activeTools.isEmpty || state.pendingInputRequest != nil,
                  now.timeIntervalSince(state.lastUpdateTime ?? .distantPast) > 60,
                  now.timeIntervalSince(endedCheckTimes[session.id] ?? .distantPast) > 60 else { return false }
            return true
        }
        guard !quiet.isEmpty else { return }
        for session in quiet { endedCheckTimes[session.id] = now }
        // 미러링된 파일은 이 Mac에 기록 프로세스가 없다: Codex가 아직 실행 중인지는 그 호스트가 알려 준다.
        let hostsWithCodex = Set(quiet.compactMap(\.remoteHost).filter(RemoteCodexManager.shared.codexRunning(on:)))

        Task {
            let ended = await Task.detached(priority: .utility) {
                quiet.filter { session in
                    if let host = session.remoteHost { return !hostsWithCodex.contains(host) }
                    return !SessionAppResolver.isOpenByCodex(session.jsonlFile)
                }
            }.value
            for session in ended {
                // lsof가 실행되는 동안 다시 기록한 세션은 건너뛴다.
                guard var sessionState = sessionStates[session.id],
                      Date().timeIntervalSince(sessionState.lastUpdateTime ?? .distantPast) > 60 else { continue }
                debugLog("[Codex] Session \(session.id.prefix(8))... has no live writer; clearing its working state")
                sessionState.activeTools.removeAll()
                sessionState.isThinking = false
                sessionState.isTurnInProgress = false
                sessionState.turnStartTime = nil
                if sessionState.pendingInputRequest?.isAsync != true {
                    sessionState.pendingInputRequest = nil
                }
                sessionStates[session.id] = sessionState
                if selectedSession?.id == session.id { state = sessionState }
            }
        }
    }

    /// SSH 호스트에서 미러링한 세션(`RemoteCodexManager`).
    private func isRemote(_ sessionId: String) -> Bool {
        availableSessions.first { $0.id == sessionId }?.remoteHost != nil
    }

    /// 호스트의 연결이 끝났다: 그 세션은 파일이 삭제되기 전에 즉시 사라진다.
    /// 다음 스캔으로 미루면 워처가 삭제된 파일을 붙들고 있어 행이 그대로 남는다.
    func removeRemoteSessions(host: String) {
        let dropped = availableSessions.filter { $0.remoteHost == host }
        guard !dropped.isEmpty else { return }
        for session in dropped { stopWatchingSession(id: session.id) }
        availableSessions.removeAll { $0.remoteHost == host }
        if let selected = selectedSession, dropped.contains(selected) {
            selectedSession = nil
            state = CodexState()
        }
    }

    /// 모니터링할 세션을 선택한다
    func selectSession(_ session: CodexSession) {
        guard session != selectedSession else { return }

        debugLog("[Codex] Selecting session: \(session.displayName)")
        selectedSession = session

        // 세션 상태를 메인 상태로 복사
        if let sessionState = sessionStates[session.id] {
            state = sessionState
        } else {
            state = CodexState()
        }
    }

    @Published private(set) var sessionAppDestinations: [String: SessionAppDestination] = [:]
    private(set) var sessionTerminals: [String: TerminalLocation] = [:]

    func appDestination(for session: CodexSession) -> SessionAppDestination {
        if session.remoteHost != nil { return .ssh }
        return sessionAppDestinations[session.id] ?? .codex(originator: session.originator, source: session.source)
    }

    func focusApp(for session: CodexSession) {
        resolveApp(for: session, open: true)
    }

    private func resolveApp(for session: CodexSession, open: Bool = false) {
        // SSH 호스트에서 실행 중이다: 그 연결을 어느 터미널이 쥐고 있는지 알 수 없으므로
        // 열려 있는 터미널을 앞으로 가져온다.
        if session.remoteHost != nil {
            if open { SessionAppLauncher.open(.ssh) }
            return
        }
        Task {
            let (destination, terminal) = await Task.detached(priority: .userInitiated) { () -> (SessionAppDestination, TerminalLocation?) in
                if let terminal = SessionAppResolver.codexTerminal(file: session.jsonlFile, sessionId: session.id, cwd: session.cwd) {
                    // 에디터 자체 터미널이면 그 에디터(업스트림 aa4d901).
                    return SessionAppDestination.codexTerminal(terminal)
                }
                return (SessionAppResolver.codexOwner(of: session.jsonlFile)
                    ?? .codex(originator: session.originator, source: session.source), nil)
            }.value
            // 서버 로그는 오래된 연결을 지우므로, 나중에 보면 처음 본 것보다 아는 것이 적을 수 있다.
            let known = terminal?.tab == nil ? sessionTerminals[session.id] ?? terminal : terminal
            if sessionStates[session.id] != nil {
                sessionAppDestinations[session.id] = destination
                sessionTerminals[session.id] = known
            }
            guard open else { return }
            SessionAppLauncher.open(destination, in: known, at: destination == .codex ? SessionAppLauncher.codexLink(thread: session.id) : nil)
        }
    }

    /// 수동으로 상태를 새로고침한다
    func refresh() {
        scanForSessions()
        refreshRateLimitsNow()
    }

    /// JSONL 추적 설정을 즉시 적용한다.
    func setTrackingEnabled(_ enabled: Bool) {
        if enabled {
            startSessionScanning()
            startRateLimitRefreshing()
        } else {
            stopWatching()
            removePermissionHook()
            availableSessions = []
            selectedSession = nil
            state = CodexState()
            sessionStates = [:]
            sessionActivityCache.removeAll()
            lastActivityTime = .distantPast
            rateLimits = CodexRateLimits()
            primaryRateLimitUpdatedAt = .distantPast
            secondaryRateLimitUpdatedAt = .distantPast
            nextRateLimitRefreshAt = nil
        }
    }

    // MARK: - 세션 스캔

    private func startSessionScanning() {
        guard sessionScanTimer == nil, !DemoMode.isActive else { return }
        if let port = UInt16(exactly: AppSettings.shared.hookPort) {
            do {
                try PermissionHooks.install(in: codexDir.appendingPathComponent("hooks.json"), port: port, maxTime: 35)
            } catch {
                debugLog("[Codex] Could not install permission hook: \(error.localizedDescription)")
            }
        }
        scanForSessions()
        sessionScanTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.scanForSessions()
            }
        }
    }

    // MARK: - 계정 사용량 직접 조회

    /// JSONL은 세션별 텔레메트리라서 계정 전체 한도보다 뒤처질 수 있다.
    /// 로컬 Codex App Server는 Codex Desktop이 쓰는 것과 같은 인증된 계정 버킷을
    /// 모델 사용량을 쓰지 않고 돌려준다.
    private func startRateLimitRefreshing() {
        guard rateLimitRefreshTimer == nil, !DemoMode.isActive else { return }
        if AppSettings.shared.showCodexUsage { refreshRateLimitsNow() }
        rateLimitRefreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshRateLimitsIfDue()
            }
        }
    }

    /// 타이머 경로 전용. 소진된 주간 윈도우는 리셋 전에는 바뀔 수 없으므로
    /// 그때까지 app-server 왕복을 건너뛴다. `refresh()`(수동)는 그래도 거친다.
    private func refreshRateLimitsIfDue() {
        // Codex 사용량 카드만 이를 표시한다.
        guard AppSettings.shared.showCodexUsage else { return }
        if let resetsAt = weeklyLimitResetsAt {
            nextRateLimitRefreshAt = resetsAt.addingTimeInterval(60)
            return
        }
        refreshRateLimitsNow()
    }

    private func refreshRateLimitsNow() {
        refreshRateLimitsDirectly()
        nextRateLimitRefreshAt = Date().addingTimeInterval(300)
    }

    private func refreshRateLimitsDirectly() {
        guard rateLimitProcess == nil, let executableURL = codexExecutableURL() else { return }

        let process = Process()
        process.executableURL = executableURL
        process.arguments = ["app-server"]
        // npm 설치본은 `#!/usr/bin/env node` 스크립트이고 Finder 에서 켠 앱은 시스템 PATH 만 갖는다:
        // nvm·fnm 은 node 를 codex 와 같은 폴더에 둔다(업스트림 92ec105).
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = [executableURL.deletingLastPathComponent().path,
                               environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin",
                               "/opt/homebrew/bin", "/usr/local/bin"].joined(separator: ":")
        process.environment = environment

        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        rateLimitProcess = process
        isRefreshingRateLimits = true
        rateLimitAnswered = false
        rateLimitOutputBuffer.removeAll()

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { @MainActor in
                self?.handleRateLimitOutput(data, input: input, process: process)
            }
        }
        process.terminationHandler = { [weak self] _ in
            output.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in self?.rateLimitReadEnded(process) }
        }

        do {
            try process.run()
            sendAppServerMessage([
                "method": "initialize",
                "id": 1,
                "params": [
                    "clientInfo": [
                        "name": "ClangNotch",
                        "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
                    ]
                ]
            ], to: input)
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            rateLimitProcess = nil
            isRefreshingRateLimits = false
            rateLimitReadFailedAt = Date()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rateLimitReadLimit) { [weak self] in
            guard let self, self.rateLimitProcess === process else { return }
            debugLog("[Codex] app-server gave no limits in \(Int(Self.rateLimitReadLimit)) s; stopping it")
            if process.isRunning { process.terminate() }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.rateLimitKillGrace) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            self.rateLimitReadEnded(process)
        }
    }

    /// 읽기 프로세스가 끝났거나 포기했다: 다음 갱신을 위해 자리를 비운다.
    private func rateLimitReadEnded(_ process: Process) {
        guard rateLimitProcess === process else { return }
        rateLimitProcess = nil
        isRefreshingRateLimits = false
        if !rateLimitAnswered { rateLimitReadFailedAt = Date() }
    }

    /// 설치 프로그램이 두는 CLI, 그다음 Node 버전 관리자가 두는 곳(새 Node 먼저), 마지막으로 앱만 있는 Mac 을 위해
    /// ChatGPT 앱 안의 것.
    private func codexExecutableURL() -> URL? {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        var candidates = [home.appendingPathComponent(".local/bin/codex"),
                          URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
                          URL(fileURLWithPath: "/usr/local/bin/codex")]
        candidates += [".volta/bin", ".npm-global/bin", ".bun/bin", "Library/pnpm", ".local/share/mise/shims"]
            .map { home.appendingPathComponent($0).appendingPathComponent("codex") }
        for (root, inside) in [(".nvm/versions/node", "bin"),
                               ("Library/Application Support/fnm/node-versions", "installation/bin"),
                               (".local/share/fnm/node-versions", "installation/bin")] {
            let folder = home.appendingPathComponent(root)
            let versions = (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
            candidates += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .map { folder.appendingPathComponent($0).appendingPathComponent(inside).appendingPathComponent("codex") }
        }
        candidates.append(URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"))
        return candidates.first { files.isExecutableFile(atPath: $0.path) }
    }

    private func handleRateLimitOutput(_ data: Data, input: Pipe, process: Process) {
        // 시간 초과로 자리를 내준 프로세스는 SIGKILL 유예 동안 아직 말할 수 있다: 그사이 새 읽기가 자리를 잡았으면
        // 그 버퍼·답 표시를 건드리거나 새 프로세스를 끄지 않게 버린다. 자리가 비어 있으면 늦은 답이라도 쓴다.
        guard rateLimitProcess == nil || rateLimitProcess === process else { return }
        rateLimitOutputBuffer.append(data)
        let newline = Data([0x0A])

        while let range = rateLimitOutputBuffer.range(of: newline) {
            let line = rateLimitOutputBuffer.subdata(in: rateLimitOutputBuffer.startIndex..<range.lowerBound)
            rateLimitOutputBuffer.removeSubrange(rateLimitOutputBuffer.startIndex...range.lowerBound)

            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = message["id"] as? Int else { continue }

            if id == 1 {
                sendAppServerMessage(["method": "initialized", "params": [:]], to: input)
                sendAppServerMessage(["method": "account/rateLimits/read", "id": 2, "params": [:]], to: input)
            } else if id == 2 {
                if let result = message["result"] as? [String: Any] {
                    rateLimitAnswered = true
                    applyDirectRateLimits(result)
                }
                input.fileHandleForWriting.closeFile()
                rateLimitProcess?.terminate()
            }
        }
    }

    private func sendAppServerMessage(_ message: [String: Any], to input: Pipe) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        input.fileHandleForWriting.write(data)
        input.fileHandleForWriting.write(Data([0x0A]))
    }

    private func applyDirectRateLimits(_ result: [String: Any]) {
        let byLimitId = result["rateLimitsByLimitId"] as? [String: Any]
        guard let raw = (byLimitId?["codex"] as? [String: Any])
            ?? (result["rateLimits"] as? [String: Any]),
            raw["limitId"] as? String == "codex" else { return }

        // JSONL 경로와 같은 이유: primary/secondary 키 이름을 믿지 않고
        // 롤링 윈도우 길이로 분류한다.
        let windows = [
            parseDirectRateLimitWindow(raw["primary"] as? [String: Any]),
            parseDirectRateLimitWindow(raw["secondary"] as? [String: Any])
        ].compactMap { $0 }

        let direct = CodexRateLimits(
            primary: windows.first(where: { $0.windowMinutes < 1_440 }),
            secondary: windows.first(where: { $0.windowMinutes >= 1_440 }),
            planType: raw["planType"] as? String,
            // 계정 전체의 판정은 어느 한 윈도우의 퍼센트로는 알 수 없다.
            limitReached: result["ordinaryUsageAllowed"] as? Bool == false
                || raw["rateLimitReachedType"] as? String != nil
        )
        guard direct.hasData else { return }

        let now = Date()
        rateLimits = direct
        rateLimitReadFailedAt = nil
        // 이 권위 있는 읽기에 없는 윈도우는 존재하지 않는다: 오래된 JSONL
        // 스냅샷이 그것을 되살리지 못하게 한다.
        primaryRateLimitUpdatedAt = now
        secondaryRateLimitUpdatedAt = now
    }

    private func parseDirectRateLimitWindow(_ raw: [String: Any]?) -> CodexRateLimitWindow? {
        guard let raw,
              let usedPercent = (raw["usedPercent"] as? NSNumber)?.doubleValue,
              let windowMinutes = (raw["windowDurationMins"] as? NSNumber)?.intValue else { return nil }

        let resetsAt = (raw["resetsAt"] as? NSNumber).map {
            Date(timeIntervalSince1970: $0.doubleValue)
        }
        return CodexRateLimitWindow(
            usedPercent: usedPercent,
            windowMinutes: windowMinutes,
            resetsAt: resetsAt
        )
    }

    /// 대화를 열거나 설정하거나 가져올 때의 파일 쓰기는 Codex 작업이 아니다
    /// (`CodexActivityScan`; 파일 크기와 수정 시각별로 캐시).
    private func latestCodexActivityDate(in file: URL, modifiedAt: Date) -> Date? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let fileSize = handle.seekToEndOfFile()
        if let cached = sessionActivityCache[file], cached.modifiedAt == modifiedAt, cached.fileSize == fileSize {
            return cached.activity
        }
        let activity = CodexActivityScan.latestActivity(in: handle, fileSize: fileSize, recentAfter: Date().addingTimeInterval(-300))
        sessionActivityCache[file] = (modifiedAt, fileSize, activity)
        return activity
    }

    nonisolated static func parseSessionFromFile(_ file: URL) -> CodexSession? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }

        // Codex Desktop은 session_meta에 base_instructions를 포함하므로, 첫
        // JSONL 레코드가 예전의 고정 10KB 읽기를 크게 넘을 수 있다.
        guard let lineData = readFirstJSONLRecord(from: handle),
              let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let type = json["type"] as? String,
              type == "session_meta",
              let payload = json["payload"] as? [String: Any],
              let sessionId = payload["id"] as? String,
              let cwd = payload["cwd"] as? String else {
            return nil
        }
        // Codex가 스스로 시작한 스레드(`source: {"subagent": …}`), 예컨대 각 명령을 실행 전에
        // 검토하는 "guardian"은 사용자의 대화가 아니며, 그 판정
        // (`{"risk_level":…}`)이 Done으로 올라왔다(2026-11-12에 확인, 휴대폰 → 원격 호스트).
        if let source = payload["source"] as? [String: Any], source["subagent"] != nil { return nil }

        var timestamp = Date()
        if let timestampStr = json["timestamp"] as? String {
            timestamp = iso8601Formatter.date(from: timestampStr) ?? Date()
        } else if let payloadTimestamp = payload["timestamp"] as? String {
            timestamp = iso8601Formatter.date(from: payloadTimestamp) ?? Date()
        }

        return CodexSession(
            id: sessionId,
            // Windows 호스트의 폴더(C:\Users\…): 슬래시이므로 마지막 부분이 이름으로 읽힌다.
            cwd: CodexSession.remoteHost(of: file) == nil ? cwd : cwd.replacingOccurrences(of: "\\", with: "/"),
            timestamp: timestamp,
            jsonlFile: file,
            originator: payload["originator"] as? String ?? "",
            source: payload["source"] as? String ?? "",
            gitBranch: gitBranchName((payload["git"] as? [String: Any])?["branch"] as? String)
        )
    }

    nonisolated private static func readFirstJSONLRecord(from handle: FileHandle) -> Data? {
        let chunkSize = 16 * 1024
        let maximumRecordSize = 1024 * 1024
        var data = Data()

        while data.count < maximumRecordSize {
            let chunk = handle.readData(ofLength: min(chunkSize, maximumRecordSize - data.count))
            guard !chunk.isEmpty else { break }
            data.append(chunk)

            if let newlineIndex = data.firstIndex(of: 0x0A) {
                return data.subdata(in: data.startIndex..<newlineIndex)
            }
        }

        return data.isEmpty ? nil : data
    }

    // MARK: - 세션 감시

    private func startWatchingSession(_ session: CodexSession) {
        debugLog("[Codex] startWatchingSession: \(session.displayName)")
        guard sessionWatchers[session.id] == nil else {
            debugLog("[Codex]   - Already watching")
            return
        }

        let jsonlFile = session.jsonlFile

        sessionStates[session.id] = CodexState()

        do {
            let handle = try FileHandle(forReadingFrom: jsonlFile)
            handle.seekToEndOfFile()
            sessionFileHandles[session.id] = handle
            sessionReadPositions[session.id] = handle.offsetInFile
            loadRecentHistoryForSession(from: jsonlFile, sessionId: session.id)
        } catch {
            debugLog("[Codex] Error opening file: \(error)")
            return
        }

        let fd = open(jsonlFile.path, O_EVTONLY)
        guard fd >= 0 else {
            debugLog("[Codex] Failed to open file descriptor")
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            self?.readNewSessionData(sessionId: session.id)
        }

        source.setCancelHandler {
            close(fd)
        }

        source.resume()
        sessionWatchers[session.id] = source
        readNewSessionData(sessionId: session.id)
        resolveApp(for: session)
    }

    private func stopWatchingSession(id sessionId: String) {
        sessionWatchers[sessionId]?.cancel()
        sessionWatchers.removeValue(forKey: sessionId)
        sessionFileHandles[sessionId]?.closeFile()
        sessionFileHandles.removeValue(forKey: sessionId)
        sessionReadPositions.removeValue(forKey: sessionId)
        sessionLineBuffers.removeValue(forKey: sessionId)
        sessionStates.removeValue(forKey: sessionId)
        sessionAppDestinations.removeValue(forKey: sessionId)
        sessionTerminals.removeValue(forKey: sessionId)
        endedCheckTimes.removeValue(forKey: sessionId)
        isLoadingHistoryBySession.removeValue(forKey: sessionId)
        externalImportSessions.remove(sessionId)
    }

    private func loadRecentHistoryForSession(from file: URL, sessionId: String) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        // 감시가 이미 읽기 시작한 위치까지만: 그 뒤는 감시가 실시간으로 읽는다.
        guard let data = handle.tail(maxBytes: 50 * 1024, upTo: sessionReadPositions[sessionId]) else { return }
        var buffer = JSONLLineBuffer()
        let linesToProcess = buffer.append(data).suffix(100)
        sessionLineBuffers[sessionId] = buffer

        isLoadingHistoryBySession[sessionId] = true
        for line in linesToProcess where !line.isEmpty {
            parseJSONLLine(line, sessionId: sessionId)
        }
        isLoadingHistoryBySession[sessionId] = false

        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if var sessionState = sessionStates[sessionId] {
            let isLive = modified.map { Date().timeIntervalSince($0) < 300 } == true
                && sessionState.lastUpdateTime.map { Date().timeIntervalSince($0) < 300 } == true
            if !isLive {
                sessionState.activeTools.removeAll()
                sessionState.isTurnInProgress = false
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
                sessionState.pendingInputRequest = nil
            }
            sessionStates[sessionId] = sessionState
            if selectedSession?.id == sessionId { state = sessionState }
        }
        resetIdleTimer()
    }

    private func readNewSessionData(sessionId: String) {
        guard let handle = sessionFileHandles[sessionId],
              let lastPosition = sessionReadPositions[sessionId] else { return }

        handle.seek(toFileOffset: lastPosition)
        let newData = handle.readDataToEndOfFile()
        sessionReadPositions[sessionId] = handle.offsetInFile

        guard !newData.isEmpty else { return }
        let lines = sessionLineBuffers[sessionId, default: JSONLLineBuffer()].append(newData)
        for line in lines {
            parseJSONLLine(line, sessionId: sessionId)
        }

        resetIdleTimer()
    }

    private func resetIdleTimer(after delay: TimeInterval? = nil) {
        idleCheckTimer?.invalidate()
        idleCheckTimer = Timer.scheduledTimer(withTimeInterval: delay ?? idleCheckDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.markAllSessionsIdle()
            }
        }
    }

    private func markAllSessionsIdle() {
        let now = Date()
        var nextCheck: TimeInterval?
        objectWillChange.send()
        for sessionId in sessionStates.keys {
            guard var sessionState = sessionStates[sessionId], sessionState.isActive,
                  sessionState.activeTools.isEmpty, sessionState.pendingInputRequest == nil else { continue }
            let remaining = 300 - now.timeIntervalSince(sessionState.lastUpdateTime ?? .distantPast)
            if remaining > 0 {
                nextCheck = min(nextCheck ?? remaining, remaining)
                continue
            }
            sessionState.isThinking = false
            sessionState.isTurnInProgress = false
            if !sessionState.isActive { sessionState.turnStartTime = nil }
            sessionStates[sessionId] = sessionState
        }
        if let id = selectedSession?.id, let sessionState = sessionStates[id] { state = sessionState }
        if let nextCheck { resetIdleTimer(after: nextCheck) }
    }

    // MARK: - JSONL 파싱

    private func parseJSONLLine(_ line: String, sessionId: String) {
        // 거대한 도구 출력(#3 의 46MB)은 앞부분만 본다: 통째로 파싱하면 노치가 멈췄다(`CodexActivityScan.record`).
        guard let json = CodexActivityScan.record(line: line) else { return }

        guard var sessionState = sessionStates[sessionId] else { return }

        let type = json["type"] as? String ?? ""
        let isLoadingHistory = isLoadingHistoryBySession[sessionId] == true
        let eventTimestamp = (json["timestamp"] as? String).flatMap {
            Self.iso8601Formatter.date(from: $0) ?? Self.plainISO8601Formatter.date(from: $0)
        } ?? (isLoadingHistory ? .distantPast : Date())
        // 재개/동기화가 이미 감시 중인 파일에 오래된 레코드를 덧붙일 수 있다.
        let ignoreActivity = (!isLoadingHistory && Date().timeIntervalSince(eventTimestamp) > staleLineAfter)
            || eventTimestamp < (sessionState.lastUpdateTime ?? .distantPast)

        switch type {
        case "turn_context":
            if let payload = json["payload"] as? [String: Any], let model = payload["model"] as? String {
                sessionState.model = model
            }

        case "event_msg":
            if let payload = json["payload"] as? [String: Any] {
                if ignoreActivity, let eventType = payload["type"] as? String,
                   ["task_started", "task_complete", "turn_aborted", "agent_reasoning"].contains(eventType) { return }
                parseEventMsg(
                    payload,
                    sessionState: &sessionState,
                    sessionId: sessionId,
                    rateLimitTimestamp: eventTimestamp
                )
            }

        case "response_item":
            guard !ignoreActivity else { return }
            if let payload = json["payload"] as? [String: Any] {
                parseResponseItem(payload, sessionState: &sessionState, sessionId: sessionId, eventTimestamp: eventTimestamp)
            }

        default:
            break
        }

        // 이번 작업이 시작된 때: 세션 줄의 추적 윤곽용이며, 작업하는 동안 유지된다.
        if !sessionState.isActive {
            sessionState.turnStartTime = nil
        } else if sessionState.turnStartTime == nil, eventTimestamp != .distantPast {
            sessionState.turnStartTime = eventTimestamp
        }

        sessionStates[sessionId] = sessionState

        // 선택된 세션이면 메인 상태로 동기화
        if selectedSession?.id == sessionId {
            state = sessionState
        }
    }

    private func parseEventMsg(
        _ payload: [String: Any],
        sessionState: inout CodexState,
        sessionId: String,
        rateLimitTimestamp: Date
    ) {
        guard let eventType = payload["type"] as? String else { return }

        // 가져온 Claude 대화는 새 쓰기 타임스탬프를 쓰지만 턴 id는 합성된 것이다.
        if let turnId = payload["turn_id"] as? String, turnId.hasPrefix("external-import-turn-") {
            if eventType == "task_started" {
                externalImportSessions.insert(sessionId)
            } else if eventType == "task_complete" || eventType == "turn_aborted" {
                externalImportSessions.remove(sessionId)
                // 한정된 기록 읽기는 가져온 턴의 시작 마커 뒤에서 시작할 수 있다.
                if isLoadingHistoryBySession[sessionId] == true {
                    sessionState.isTurnInProgress = false
                    sessionState.isThinking = false
                    sessionState.activeTools.removeAll()
                    sessionState.pendingInputRequest = nil
                }
            }
            return
        }

        if ["task_started", "task_complete", "turn_aborted", "agent_reasoning"].contains(eventType) {
            sessionState.lastUpdateTime = rateLimitTimestamp
        }
        switch eventType {
        case "task_started":
            externalImportSessions.remove(sessionId)
            // 새 턴을 시작했다: 지난 결과는 본 것이다. 재생된 기록은 사용자의 행동이 아니다.
            if isLoadingHistoryBySession[sessionId] != true { acknowledge(sessionId) }
            // Codex Desktop은 턴이 시작될 때 이것을 내보낸다.
            sessionState.isThinking = true
            sessionState.isTurnInProgress = true

        case "task_complete", "turn_aborted":
            sessionState.isTurnInProgress = false
            sessionState.isThinking = false
            sessionState.activeTools.removeAll()
            if eventType == "turn_aborted" || sessionState.pendingInputRequest?.isAsync != true {
                sessionState.pendingInputRequest = nil
            }
            // 거부된 턴은 100% token_count 한도 스냅샷을 내보내는 대신
            // 여기서 usage_limit_exceeded를 보고한다.
            if let error = payload["error"] as? [String: Any],
               error["codex_error_info"] as? String == "usage_limit_exceeded", !isRemote(sessionId) {
                markUsageLimitExceeded(at: rateLimitTimestamp)
            }
            // 중단되거나 거부된 턴은 끝난 것이 아니다. 재생된 기록은 새 소식이 아니다.
            if eventType == "task_complete", payload["error"] == nil,
               isLoadingHistoryBySession[sessionId] != true {
                let started = payload["started_at"] as? Double, completed = payload["completed_at"] as? Double
                lastCompletedTurn = CompletedTurn(sessionId: sessionId, answer: payload["last_agent_message"] as? String ?? "",
                                                  elapsed: started.flatMap { start in completed.map { $0 - start } })
            }

        case "token_count":
            if let info = payload["info"] as? [String: Any], info["total_token_usage"] != nil {
                if let lastUsage = info["last_token_usage"] as? [String: Any] {
                    sessionState.tokenUsage.contextTokens = lastUsage["total_tokens"] as? Int ?? 0
                }
                if let contextWindow = info["model_context_window"] as? Int {
                    sessionState.tokenUsage.modelContextWindow = contextWindow
                }
            }

            if let rawRateLimits = payload["rate_limits"] as? [String: Any],
               rawRateLimits["limit_id"] as? String == "codex", !isRemote(sessionId) {
                let parsed = parseRateLimits(rawRateLimits)
                if parsed.hasData {
                    mergeRateLimits(parsed, at: rateLimitTimestamp)
                }
            }

        case "agent_reasoning":
            sessionState.isTurnInProgress = true
            sessionState.isThinking = true
            if let text = payload["text"] as? String {
                debugLog("[Codex] Reasoning: \(text.prefix(50))...")
            }

        default:
            break
        }
    }

    private func markUsageLimitExceeded(at timestamp: Date) {
        guard timestamp >= primaryRateLimitUpdatedAt else { return }
        rateLimits.limitReached = true
        if let primary = rateLimits.primary {
            rateLimits.primary = CodexRateLimitWindow(
                usedPercent: 100,
                windowMinutes: primary.windowMinutes,
                resetsAt: primary.resetsAt
            )
            primaryRateLimitUpdatedAt = timestamp
        } else if let secondary = rateLimits.secondary {
            rateLimits.secondary = CodexRateLimitWindow(
                usedPercent: 100,
                windowMinutes: secondary.windowMinutes,
                resetsAt: secondary.resetsAt
            )
            secondaryRateLimitUpdatedAt = timestamp
        }
    }

    private func parseResponseItem(_ payload: [String: Any], sessionState: inout CodexState, sessionId: String, eventTimestamp: Date) {
        guard let itemType = payload["type"] as? String else { return }

        // 가져오는 기록 중에도 마지막 프롬프트를 세션 힌트로 유지한다.
        if itemType == "message", payload["role"] as? String == "user" {
            var prompt = (payload["content"] as? [[String: Any]] ?? [])
                .compactMap { $0["text"] as? String }
                .joined()
            if var request = sessionState.pendingInputRequest, request.isAsync,
               let start = prompt.range(of: "<send_user_message_question_reply>"),
               let end = prompt.range(of: "</send_user_message_question_reply>", range: start.upperBound..<prompt.endIndex),
               let data = String(prompt[start.upperBound..<end.lowerBound]).data(using: .utf8),
               let replies = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for reply in replies {
                    guard let itemId = reply["questionItemId"] as? String,
                          let itemData = itemId.data(using: .utf8),
                          let parts = try? JSONSerialization.jsonObject(with: itemData) as? [Any],
                          parts.count == 3, parts[0] as? String == "request_user_input_async",
                          parts[1] as? String == request.id, let index = parts[2] as? Int,
                          request.questions.indices.contains(index) else { continue }
                    request.answeredQuestionIndices.insert(index)
                }
                sessionState.pendingInputRequest = request.questions.indices.allSatisfy(request.answeredQuestionIndices.contains)
                    ? nil : request
            }
            if let heading = prompt.range(of: "\n## My request") {
                prompt = String(prompt[heading.upperBound...].drop { $0 != "\n" })
            }
            prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !prompt.isEmpty, !prompt.hasPrefix("<"), !prompt.hasPrefix("#") {
                sessionState.lastUserPrompt = prompt
                // 일반 채팅 응답은 이전의 비동기 질문에 답하거나 그것을 대체한다.
                if sessionState.pendingInputRequest?.isAsync == true {
                    sessionState.pendingInputRequest = nil
                }
            }
        }
        guard !externalImportSessions.contains(sessionId) else { return }

        if ["function_call", "custom_tool_call", "function_call_output", "custom_tool_call_output", "reasoning", "message"].contains(itemType) {
            sessionState.lastUpdateTime = eventTimestamp
        }
        switch itemType {
        case "function_call", "custom_tool_call":
            sessionState.isTurnInProgress = true
            sessionState.isThinking = false

            guard let callId = payload["call_id"] as? String,
                  let name = payload["name"] as? String else { return }

            // CLI 세션은 `arguments`를 쓰고, Codex Desktop은 `input`을 쓴다.
            let argumentsJson = payload["arguments"] as? String
                ?? payload["input"] as? String
                ?? ""
            var argument: String?

            // 유용한 정보를 뽑기 위해 인자 JSON을 파싱한다
            if let argsData = argumentsJson.data(using: .utf8),
               let args = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any] {
                if let command = args["command"] as? String {
                    argument = String(command.prefix(80))
                } else if let content = args["content"] as? String {
                    argument = String(content.prefix(80))
                } else if let path = args["path"] as? String {
                    argument = URL(fileURLWithPath: path).lastPathComponent
                }
            } else if !argumentsJson.isEmpty {
                // Codex Desktop의 커스텀 도구는 JSON 인자 객체 대신
                // 평문 입력을 저장할 수 있다.
                argument = String(argumentsJson.prefix(80))
            }

            var tool = CodexToolExecution(
                id: callId,
                toolName: name,
                argument: argument,
                startTime: eventTimestamp
            )
            // apply_patch는 단독으로, 또는 `exec` 스크립트 안에서 온다.
            tool.change = ToolChange.patch(argumentsJson)

            if !sessionState.activeTools.contains(where: { $0.id == callId }) {
                debugLog("[Codex] Tool started: \(name) (id: \(callId.prefix(8))...) arg: \(argument ?? "-")")
                sessionState.activeTools.append(tool)
            }

            if ["request_user_input", "request_user_input_async"].contains(name),
               !dismissedInputRequestIDs.contains(callId),
               let request = parseInputRequest(argumentsJson, callId: callId, isAsync: name == "request_user_input_async") {
                sessionState.pendingInputRequest = request
            }

        case "function_call_output", "custom_tool_call_output":
            guard let callId = payload["call_id"] as? String else { return }

            if sessionState.pendingInputRequest?.id == callId {
                let output = (payload["output"] as? String)?.data(using: .utf8)
                let result = output.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if sessionState.pendingInputRequest?.isAsync != true || result?["accepted"] as? Bool != true {
                    sessionState.pendingInputRequest = nil
                }
            }

            if let index = sessionState.activeTools.firstIndex(where: { $0.id == callId }) {
                var tool = sessionState.activeTools.remove(at: index)
                tool.endTime = eventTimestamp

                // 출력에서 종료 코드를 파싱한다
                if let output = payload["output"] as? String {
                    if output.hasPrefix("Exit code: ") {
                        let codeStr = output.dropFirst("Exit code: ".count).prefix(while: { $0.isNumber })
                        tool.exitCode = Int(codeStr)
                    }
                }

                debugLog("[Codex] Tool completed: \(tool.toolName) (id: \(callId.prefix(8))...) duration: \(tool.formattedDuration)")

                sessionState.recentTools.insert(tool, at: 0)
                if sessionState.recentTools.count > 10 {
                    sessionState.recentTools.removeLast()
                }
            }

            // 도구가 끝나면 모델은 다시 생각 중일 가능성이 높다
            sessionState.isTurnInProgress = true
            sessionState.isThinking = true

        case "reasoning":
            // 현재 Codex Desktop은 추론을 예전 event_msg.agent_reasoning 이벤트가 아니라
            // 응답 항목으로 기록한다.
            sessionState.isTurnInProgress = true
            sessionState.isThinking = true

        case "message":
            if let role = payload["role"] as? String {
                if role == "user" {
                    // 사용자 메시지 = 턴의 시작
                    sessionState.isTurnInProgress = true
                    sessionState.isThinking = true
                } else if role == "assistant" {
                    // Codex Desktop은 진행 중인 해설을 어시스턴트의
                    // output_text로 기록한다. 최종 답이 아니다.
                    if payload["phase"] as? String == "commentary" {
                        sessionState.isTurnInProgress = true
                        sessionState.isThinking = true
                        return
                    }

                    // 내용이 있는 어시스턴트 메시지
                    if let content = payload["content"] as? [[String: Any]] {
                        for item in content {
                            if let type = item["type"] as? String {
                                if type == "output_text" || type == "text" {
                                    // 최종 텍스트 출력 - 생각 끝
                                    sessionState.isThinking = false
                                    sessionState.isTurnInProgress = false
                                    sessionState.activeTools.removeAll()
                                    if sessionState.pendingInputRequest?.isAsync != true {
                                        sessionState.pendingInputRequest = nil
                                    }
                                }
                            }
                        }
                    }
                }
            }

        default:
            break
        }
    }

    private func parseInputRequest(_ input: String, callId: String, isAsync: Bool = false) -> CodexInputRequest? {
        guard let data = input.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawQuestions = object["questions"] as? [[String: Any]] else { return nil }

        let questions = rawQuestions.compactMap { rawQuestion -> AgentInputQuestion? in
            guard let question = rawQuestion["question"] as? String ?? rawQuestion["title"] as? String else { return nil }
            let options = (rawQuestion["options"] as? [String])?.map {
                AgentInputOption(label: $0, description: "")
            } ?? (rawQuestion["options"] as? [[String: Any]] ?? []).compactMap { rawOption -> AgentInputOption? in
                guard let label = rawOption["label"] as? String else { return nil }
                return AgentInputOption(
                    label: label,
                    description: rawOption["description"] as? String ?? ""
                )
            }
            return AgentInputQuestion(
                header: rawQuestion["header"] as? String ?? "Question",
                question: question,
                options: options
            )
        }

        guard !questions.isEmpty else { return nil }
        return CodexInputRequest(id: callId, questions: questions, isAsync: isAsync)
    }

    private func parseRateLimits(_ raw: [String: Any]) -> CodexRateLimits {
        let windows = [
            parseRateLimitWindow(raw["primary"] as? [String: Any]),
            parseRateLimitWindow(raw["secondary"] as? [String: Any])
        ].compactMap { $0 }

        // primary/secondary 키는 의미가 고정되어 있지 않다. 대신 실제
        // 롤링 윈도우 길이로 분류한다(300m = 5h, 10080m = 7d).
        return CodexRateLimits(
            primary: windows.first(where: { $0.windowMinutes < 1_440 }),
            secondary: windows.first(where: { $0.windowMinutes >= 1_440 }),
            planType: raw["plan_type"] as? String
        )
    }

    private func parseRateLimitWindow(_ raw: [String: Any]?) -> CodexRateLimitWindow? {
        guard let raw,
              let usedPercent = (raw["used_percent"] as? NSNumber)?.doubleValue,
              let windowMinutes = (raw["window_minutes"] as? NSNumber)?.intValue else { return nil }

        let resetsAt = (raw["resets_at"] as? NSNumber).map {
            Date(timeIntervalSince1970: $0.doubleValue)
        }
        return CodexRateLimitWindow(
            usedPercent: usedPercent,
            windowMinutes: windowMinutes,
            resetsAt: resetsAt
        )
    }

    /// 같은 계정 전체 쿼터를 여러 Codex 세션이 보고할 수 있다.
    /// 사용률은 롤링 리셋 뒤에 줄어들 수 있으므로, 파일 수정 순서나 퍼센트가 아니라
    /// JSONL의 이벤트 타임스탬프가 권위 있는 기준이다.
    private func mergeRateLimits(_ incoming: CodexRateLimits, at timestamp: Date) {
        var merged = rateLimits

        // 각 스냅샷은 계정 전체의 상태이므로, 더 새 스냅샷에 없는 윈도우는
        // 알 수 없는 것이 아니라 더 이상 존재하지 않는 것이다(예: Plus → Pro에서 5h 윈도우가 사라진다).
        if timestamp >= primaryRateLimitUpdatedAt {
            merged.primary = incoming.primary
            primaryRateLimitUpdatedAt = timestamp
        }
        if timestamp >= secondaryRateLimitUpdatedAt {
            merged.secondary = incoming.secondary
            secondaryRateLimitUpdatedAt = timestamp
        }
        merged.planType = incoming.planType ?? merged.planType
        rateLimits = merged
        if let failed = rateLimitReadFailedAt, timestamp > failed { rateLimitReadFailedAt = nil }
    }

    private func loadLatestRateLimits(from file: URL) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }

        // 끝 256 KB의 줄을 새것부터 모두 훑는다. 줄 단위로 읽으므로 잘린 곳이 한글 글자 가운데여도 나머지 줄은 읽힌다.
        _ = handle.lastLine(limit: 256 * 1024) { lineData -> Bool? in
            guard let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  json["type"] as? String == "event_msg",
                  let payload = json["payload"] as? [String: Any] else { return nil }
            let timestamp = (json["timestamp"] as? String).flatMap {
                Self.iso8601Formatter.date(from: $0)
            } ?? .distantPast

            if payload["type"] as? String == "task_complete",
               let error = payload["error"] as? [String: Any],
               error["codex_error_info"] as? String == "usage_limit_exceeded" {
                markUsageLimitExceeded(at: timestamp)
                return nil
            }

            guard payload["type"] as? String == "token_count",
                  let rawRateLimits = payload["rate_limits"] as? [String: Any],
                  rawRateLimits["limit_id"] as? String == "codex" else { return nil }

            let parsed = parseRateLimits(rawRateLimits)
            if parsed.hasData {
                mergeRateLimits(parsed, at: timestamp)
            }
            return nil
        }
    }

    // MARK: - 정리

    func stopWatching() {
        sessionScanTimer?.invalidate()
        sessionScanTimer = nil
        rateLimitRefreshTimer?.invalidate()
        rateLimitRefreshTimer = nil
        nextRateLimitRefreshAt = nil
        rateLimitProcess?.terminate()
        rateLimitProcess = nil
        isRefreshingRateLimits = false
        rateLimitReadFailedAt = nil
        idleCheckTimer?.invalidate()
        idleCheckTimer = nil

        for sessionId in Array(sessionWatchers.keys) {
            stopWatchingSession(id: sessionId)
        }
    }
}

// MARK: - 데모

extension CodexManager {
    /// `--demo`: 모든 세션이 롤아웃 파일 대신 `DemoDriver`에서 온다.
    func demoApply(sessions: [CodexSession], states: [String: CodexState], rateLimits: CodexRateLimits) {
        availableSessions = sessions
        sessionStates = states
        selectedSession = sessions.first
        state = sessions.first.flatMap { states[$0.id] } ?? CodexState()
        self.rateLimits = rateLimits
    }

    func demoComplete(_ turn: CompletedTurn) {
        lastCompletedTurn = turn
    }
}
