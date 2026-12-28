//
//  ClaudeCodeManager.swift
//  ClangNotch
//
//  Claude Code JSONL 세션 연동을 위해 만들었다
//

import Foundation
import Combine
import AppKit

@MainActor
final class ClaudeCodeManager: ObservableObject {
    static let shared = ClaudeCodeManager()

    // MARK: - Published 프로퍼티

    @Published private(set) var availableSessions: [ClaudeSession] = []
    @Published var selectedSession: ClaudeSession?
    @Published private(set) var state: ClaudeCodeState = ClaudeCodeState()

    // MARK: - 다중 세션 권한 추적

    /// 권한 감지를 위한 세션별 상태 추적
    @Published private(set) var sessionStates: [String: ClaudeCodeState] = [:]

    /// 사용자의 권한 승인을 기다리는 세션
    @Published private(set) var sessionsNeedingPermission: [ClaudeSession] = []

    /// 어느 세션이든 마지막으로 정상 종료한(end_turn) 턴. 닫힌 notch의 Done과 완료 드롭다운을 구동한다.
    @Published private(set) var lastCompletedTurn: CompletedTurn? {
        // 새 결과는 종료된 세션이 목록에서 빠지기 전에 다시 확인되어야 한다.
        didSet {
            guard let id = lastCompletedTurn?.sessionId else { return }
            acknowledgedSessions.remove(id)
            // 데모의 가짜 세션은 사용자의 확인 기록에 남기지 않는다. 헤드리스 실행도: 숨어 있어 확인할 길이 없는데
            // 확인 안 한 턴은 목록에 영구히 붙잡힌다(`SessionRowRetention`).
            if !DemoMode.isActive, sessionStates[id]?.entrypoint != .sdk { unseenTurns.turnEnded(id) }
        }
    }

    var sessionsAwaitingInput: [ClaudeSession] {
        availableSessions.filter { sessionStates[$0.id]?.isAwaitingInput == true }
    }

    var pendingInputRequests: [ClaudeInputRequest] {
        availableSessions.flatMap { sessionStates[$0.id]?.pendingInputRequests ?? [] }
    }

    /// 마지막 활동 시각을 추적(notch가 접히기 전 유예 기간용)
    private var lastActivityTime: Date = Date.distantPast
    /// 활동이 멈춘 뒤 notch를 계속 보이게 하는 유예 기간(초)
    private let activityGracePeriod: TimeInterval = 1.0

    /// 어느 세션이든 활동(thinking, 활성 도구, 권한 필요)이 있으면 true
    var hasAnySessionActivity: Bool {
        for (id, sessionState) in sessionStates {
            // 숨긴 세션의 작업은 wing을 켜지 않는다. 질문은 여전히 켠다.
            if (sessionState.isActive && !isHidden(id)) || sessionState.needsPermission || sessionState.isAwaitingInput {
                lastActivityTime = Date()
                return true
            }
        }
        if state.isActive || state.needsPermission || state.isAwaitingInput {
            lastActivityTime = Date()
            return true
        }
        if !sessionsNeedingPermission.isEmpty {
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

    private let claudeDir: URL = {
        if let pw = getpwuid(getuid()), let home = pw.pointee.pw_dir {
            let homePath = String(cString: home)
            return URL(fileURLWithPath: homePath).appendingPathComponent(".claude")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }()
    private var ideDir: URL { claudeDir.appendingPathComponent("ide") }
    private var projectsDir: URL { claudeDir.appendingPathComponent("projects") }

    private var sessionScanTimer: Timer?

    /// idle인 최근 세션에만 상한을 둔다. working과 waiting 세션은 항상 유지한다.
    private let maxRetainedSessions = 5

    /// 최상위 projects 디렉터리의 watcher(새 프로젝트 폴더를 감지)
    private var projectsDirWatcher: DispatchSourceFileSystemObject?
    /// `~/.claude/sessions`: Claude Code 프로세스의 시작(재개된 세션 포함)이나 종료가 여기에 가장 먼저
    /// 나타나므로, 다음 tick을 기다리지 않고 곧바로 스캔한다.
    private var registryDirWatcher: DispatchSourceFileSystemObject?
    private var lastWatcherScan = Date.distantPast
    private var watcherScanPending = false
    /// 프로세스가 시작되었거나 transcript가 나타났다: 그때까지 짧은 tick으로 스캔한다. 새 세션의 파일은
    /// 빈 채로 만들어지고 잠시 뒤에 프롬프트가 들어오는데, 조용한 15초 tick에서는 짧은 첫 턴이 보이기 전에
    /// 끝나 버렸다(사용자, 2026-11-13).
    private var fastScanUntil = Date.distantPast
    private static let fastScanWindow: TimeInterval = 60
    /// 스캔 tick: 뭔가 작동하는 동안 3초, 모두 조용하면 15초(2026-11-12: 아무것도 돌지 않을 때
    /// 모든 프로젝트 폴더를 3초마다 스캔하는 것이 가장 큰 고정 비용이었다).
    private static let busyScanInterval: TimeInterval = 3
    private static let quietScanInterval: TimeInterval = 15
    /// 각 프로젝트 하위 디렉터리의 watcher(새 세션 JSONL 파일을 즉시 감지)
    private var projectDirWatchers: [String: DispatchSourceFileSystemObject] = [:]

    /// 실행 중인 것 자체가 사용자 대기인 유일한 도구. 나머지(Bash, Task, WebFetch, mcp__*)는 권한 프롬프트에
    /// 막혔든 단지 느리든 JSONL에서 똑같아 보이므로, 타이밍으로 추측하지 않고 전적으로
    /// `permission_prompt` Notification 훅(`handleNotificationHook` 참고)에 맡긴다.
    private let questionToolName = "AskUserQuestion"
    private let wrapUpToolName = "mcp__ccd_turn__wrap_up"
    /// 히스토리 로드 중 발견한 질문이 여전히 대기 중인 것으로 치려면 transcript가 얼마나 최근에
    /// 쓰였어야 하는가(초).
    private let questionWaitStaleAfter: TimeInterval = 300
    /// 이보다 오래된 메시지 줄은 활동이 아니라 히스토리다. Claude Code는 옛 줄을(재개/동기화 때) 원래
    /// 타임스탬프로 다시 덧붙이는데, 이를 "지금 thinking 중"으로 취급하면 파일이 건드려질 때마다
    /// 되살아나는 유령 세션이 생겼다(2026-09-22).
    private let staleLineAfter: TimeInterval = 120
    private static let lineTimestampFormatters: [ISO8601DateFormatter] = {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return [fractional, plain]
    }()

    // MARK: - 다중 세션 감시

    private var sessionWatchers: [String: DispatchSourceFileSystemObject] = [:]
    private var sessionFileHandles: [String: FileHandle] = [:]
    private var sessionReadPositions: [String: UInt64] = [:]
    private var sessionLineBuffers: [String: JSONLLineBuffer] = [:]
    /// 감시 중인 세션의 id를 그 세션이 tail하는 JSONL 파일의 절대 경로에 매핑한다. Notification 훅
    /// payload(`transcript_path`를 담고 있다)를 알맞은 세션과 맞춰 볼 수 있게 하려는 것이다.
    /// `handleNotificationHook` 참고.
    private var sessionJSONLPaths: [String: String] = [:]
    /// 답변 훅은 해당 JSONL tool_use가 쓰이기 전에 도착할 수 있다.
    private var completedQuestionHookIDs: [String: Set<String>] = [:]
    /// 세션별로 마지막에 알린 end_turn 메시지. 그 줄들이 모두 stop reason을 반복한다.
    private var completedTurnMessageIDs: [String: String] = [:]
    /// 아직 알리지 않은 끝난 턴: 세션의 서브에이전트가 아직 실행 중이었기 때문이다.
    private var heldCompletions: [String: CompletedTurn] = [:]
    /// "continued-in"으로 끝난 transcript(대화가 다른 프로세스와 파일에서 이어진 경우, 세션을 백그라운드로
    /// 보낼 때처럼)와 그때의 파일 수정 일시. 이어진 세션으로 목록에 오른다.
    private var continuedTranscripts: [String: Date] = [:]
    /// 다음 단계 드롭다운의 X로 닫은 다음 단계 상자. 히스토리 리로드가 되살리지 못하게 한다.
    private var dismissedInputRequestIDs: Set<String> = []
    private var isLoadingHistoryBySession: [String: Bool] = [:]

    /// SSH 호스트에서 도는 세션, Claude 자신의 세션 id로 키잉. 여기에는 JSONL이 없다.
    /// `handleRemoteHook`이 전달된 훅 이벤트로 만들고 갱신한다.
    private var remoteSessions: [String: ClaudeSession] = [:]

    /// Claude Code의 세션 레지스트리에서 실행 중인 프로세스가 쥐고 있는 것으로 확인된 대화 id.
    private var seenLiveConversationIds: Set<String> = []
    /// 사용자가 끝을 확인한 세션(`acknowledge`): 프로세스가 사라지면 그 행이 목록에서 빠진다.
    private var acknowledgedSessions: Set<String> = []
    /// 확인 필요: 끝난 턴을 아직 안 본 세션. 세션 목록이 확인함과 갈라 보여 준다.
    @Published private(set) var unseenTurns = UnseenTurns(key: "claudeUnseenTurns")
    /// 마지막으로 읽은 레지스트리. 레코드가 다시 쓰이는 도중에 걸린 스캔을 위한 것이다.
    private var lastLiveRecords: [String: LiveSessionRecord]?
    /// 새 탭을 막 띄운 백그라운드 작업. attach 프로세스가 뜨기 전에 다시 클릭해도 탭을 하나 더 열지 않는다.
    private var openingJobs: Set<String> = []

    /// CLI 세션 프로세스(`terminalPid`)별 터미널. tmux 조회는 프로세스를 띄우므로 메인 스레드 밖에서 찾는다: 스캔은 새 프로세스마다
    /// 한 번, 클릭은 매번(그 결과로 갱신한다).
    private var terminalsByPid: [Int: TerminalLocation] = [:]
    /// 세션 프로세스를 품은 에디터(`SessionAppResolver.editor(hosting:)`). 터미널과 같이 백그라운드에서 한 번 찾는다.
    @Published private(set) var editorsByPid: [Int: SessionAppDestination] = [:]
    private var terminalLookups: Set<Int> = []
    /// "다음 명령까지 숨기기"로 숨긴 세션과 그 시각: 목록, wing, 완료 드롭다운에서 빠지며 그 세션에
    /// 프롬프트가 다시 입력될 때까지 간다. 질문은 여전히 표시된다.
    @Published private(set) var hiddenSessions: [String: Date] = [:]
    /// 각 transcript 앞부분에서 읽은 실제 `cwd`(파일마다 바뀌지 않는다).
    private var cwdByFile: [String: String] = [:]
    /// 앞부분에 아직 `cwd` 가 없던 transcript 와 그때의 수정 시각: 파일이 바뀐 뒤에만 다시 읽는다(매 스캔이 아니라).
    private var cwdMissByFile: [String: Date] = [:]
    /// transcript별 가장 새로운 줄 타임스탬프. 파일의 mtime이 그대로인 동안 유효하다.
    private var lastEntryByFile: [String: (modified: Date, entry: Date)] = [:]
    /// 레지스트리 레코드가 없다고 해서 세션을 끝내려면 이만큼 조용해야 한다. 새 세션이나 /clear한 세션이
    /// 레코드가 다시 쓰이기 직전에 끝난 것으로 처리되지 않게 한다.
    private let endedSessionGrace: TimeInterval = 30
    /// working 세션은 레지스트리 상태를 참고하기 전에 이만큼 조용해야 한다. 레코드는 턴이 시작된 직후에
    /// 다시 쓰인다.
    private let idleStatusGrace: TimeInterval = 10

    /// idle 상태를 감지하는 타이머(thinking용)
    private var idleCheckTimer: Timer?
    /// 최초 idle 확인. 진행 중인 턴은 만료 시점에 이를 한 번 다시 예약한다.
    private let idleCheckDelay: TimeInterval = 1.0

    /// 도구/질문이 대기 중이 아닌 한, 마지막 의미 있는 활동 이후의 침묵 한도.
    private let turnSafetyTimeout: TimeInterval = 300.0

    /// transcript가 이만큼 조용한 서브에이전트는 더는 실행 중으로 치지 않는다. 중단된 것은 finished로
    /// 표시되지 않으며, 도구는 10분 동안 돌 수도 있다.
    private let subagentQuietLimit: TimeInterval = 660

    // MARK: - 초기화

    private init() {
        debugLog("[ClaudeCode] ========================================")
        debugLog("[ClaudeCode] ClaudeCodeManager initializing...")
        debugLog("[ClaudeCode] Claude dir: \(claudeDir.path)")
        debugLog("[ClaudeCode] IDE dir: \(ideDir.path)")
        debugLog("[ClaudeCode] Projects dir: \(projectsDir.path)")
        debugLog("[ClaudeCode] ========================================")
        startSessionScanning()
    }

    // MARK: - 공개 메서드

    /// 활성 Claude Code 세션을 스캔한다.
    /// `listing`: 메인 밖에서 미리 읽은 프로젝트 폴더와 transcript(`scanInBackground`). 없으면(폴더 감시자, 모르는
    /// transcript 의 훅) 여기서 읽어 새 파일을 바로 잡는다(업스트림 227b1dd).
    func scanForSessions(listing: [ProjectFolder]? = nil) {
        scanGeneration += 1
        let fm = FileManager.default
        var sessions: [ClaudeSession] = []

        debugLog("[ClaudeCode] Scanning for sessions...")

        clearEndedSessions()
        let recentThreshold = Date().addingTimeInterval(-300)
        let live = liveSessionRecords() ?? lastLiveRecords
        if let live {
            lastLiveRecords = live
            seenLiveConversationIds.formUnion(live.keys)
            lookUpTerminals(for: live)
        }
        // 5분의 idle을 넘겨 남는 행: 실행 중인 프로세스, 또는 아직 보지 못한 종료.
        var keptIds: Set<String> = []

        // 먼저 IDE lock 파일을 시도한다(VS Code/Cursor 확장용)
        if fm.fileExists(atPath: ideDir.path) {
            debugLog("[ClaudeCode] Checking IDE dir: \(ideDir.path)")

            do {
                let allFiles = try fm.contentsOfDirectory(at: ideDir, includingPropertiesForKeys: nil)
                let lockFiles = allFiles.filter { $0.pathExtension == "lock" }
                debugLog("[ClaudeCode] Found \(lockFiles.count) IDE lock files")

                for lockFile in lockFiles {
                    guard let data = fm.contents(atPath: lockFile.path) else { continue }

                    do {
                        let session = try JSONDecoder().decode(ClaudeSession.self, from: data)
                        if isProcessRunning(pid: session.pid) {
                            debugLog("[ClaudeCode] IDE session: \(session.displayName) (pid \(session.pid))")
                            sessions.append(session)
                        }
                    } catch {
                        debugLog("[ClaudeCode] Failed to decode lock file: \(error)")
                    }
                }
            } catch {
                debugLog("[ClaudeCode] Error reading IDE dir: \(error)")
            }
        } else {
            debugLog("[ClaudeCode] No IDE dir - checking for terminal sessions")
        }

        // 최근에 활동한 프로젝트 JSONL 파일에서도 찾는다(터미널 세션)
        if fm.fileExists(atPath: projectsDir.path) {
            debugLog("[ClaudeCode] Scanning projects dir for active terminal sessions...")

            do {
                let folders = listing ?? Self.projectFolders(in: projectsDir)
                var listed: Set<String> = []

                // IDE lock 세션이 이미 나타내는 프로젝트(같은 JSONL). 한 세션이 IDE 행과 터미널 행으로 두 번
                // 보이지 않게 여기서는 건너뛴다.
                let ideProjectKeys = Set(sessions.compactMap { $0.projectKey })

                // 최근 JSONL마다 합성 세션 하나. 한 폴더에서 여러 Claude 세션이 도는 일이 흔한데, 가장 새 파일만
                // 고르면 나머지가 가려졌다. 권한 프롬프트를 기다리느라 쓰기를 멈춘 세션도 그랬다. 조용해진 파일은
                // 세션이 아직 working이나 waiting일 때만 유지한다.
                for folder in folders {
                    let projectDir = folder.dir
                    if ideProjectKeys.contains(projectDir.lastPathComponent) {
                        debugLog("[ClaudeCode] Skipping terminal scan for \(projectDir.lastPathComponent) (covered by IDE session)")
                        continue
                    }

                    // `workspaceFolders`에는 손실이 있는 디렉터리 이름 디코딩을 그대로 쓴다. 그래야 project-key가
                    // 파일 조회를 위해 같은 디렉터리로 왕복된다.
                    let workspacePath = projectDir.lastPathComponent
                        .replacingOccurrences(of: "-", with: "/")

                    for transcript in folder.transcripts {
                        let jsonlFile = transcript.url
                        let sessionId = transcript.id
                        var session = ClaudeSession(
                            pid: 0,  // 터미널 세션에는 단일 PID가 없다
                            workspaceFolders: ["\(workspacePath)#\(sessionId)"],
                            ideName: "Terminal"
                        )
                        let modified = transcript.modified
                        // 다른 곳에서 이어졌다: 그 행은 이어진 세션이다. 그 뒤 다시 쓰였다면 예외다.
                        if let ended = continuedTranscripts[jsonlFile.path] {
                            if modified <= ended { continue }
                            continuedTranscripts[jsonlFile.path] = nil
                        }
                        // 방금 만들어진 파일은 아직 날짜가 있는 줄이 없을 수 있다: 처음부터 감시해서 첫 프롬프트를
                        // 실시간으로 읽는다.
                        let born = transcript.born
                        switch SessionRowRetention.decide(alive: live.map { $0[sessionId] != nil },
                                                          seenLive: seenLiveConversationIds.contains(sessionId),
                                                          acknowledged: acknowledgedSessions.contains(session.id),
                                                          unseen: unseenTurns.contains(session.id)) {
                        case .hide:
                            continue
                        case .keep:
                            keptIds.insert(session.id)
                        case .usual:
                            guard (modified > recentThreshold && lastEntryDate(of: jsonlFile, modified: modified) > recentThreshold)
                                    || born > Date().addingTimeInterval(-60)
                                    || sessionStates[session.id].map({ $0.isActive || $0.needsPermission || $0.isAwaitingInput }) == true
                            else { continue }
                        }

                        // JSONL `cwd` 필드의 실제 경로(디렉터리 이름 인코딩은 손실이 있다: 예컨대 "-Users-clang-error"는
                        // "_"와 "/"를 구분하지 못한다). 새 파일에는 첫 `cwd` 줄이 아직 없을 수 있으므로 찾은 것만 캐시한다.
                        if let cwd = cachedCwd(of: jsonlFile, modified: modified) { session.cwd = cwd }
                        listed.insert(jsonlFile.path)
                        debugLog("[ClaudeCode] Terminal session: \(session.displayName) [id: \(sessionId.prefix(8))...]")
                        sessions.append(session)
                    }
                }
                // 목록에서 빠진 파일의 미스는 잊는다: 다시 보이면 한 번 더 읽는다.
                cwdMissByFile = cwdMissByFile.filter { listed.contains($0.key) }
            }
        }

        sessions.append(contentsOf: remoteSessions.values)

        // working/waiting 세션과 5분의 idle 활동을 유지한다.
        var activity: [String: Date] = [:]
        for s in sessions { activity[s.id] = lastActivityDate(for: s) }
        let ranked = sessions.sorted { (activity[$0.id] ?? .distantPast) > (activity[$1.id] ?? .distantPast) }
        var retainedIdleCount = 0
        sessions = ranked.filter { session in
            // 확인 필요는 원격·IDE 세션도 5분이나 개수 상한에 밀려나지 않는다.
            if keptIds.contains(session.id) || unseenTurns.contains(session.id) { return true }
            if let state = sessionStates[session.id], state.isActive || state.needsPermission || state.isAwaitingInput {
                return true
            }
            guard (activity[session.id] ?? .distantPast) > recentThreshold,
                  retainedIdleCount < maxRetainedSessions else { return false }
            retainedIdleCount += 1
            return true
        }

        let retainedIds = Set(sessions.map { $0.id })
        for (conversationId, remote) in remoteSessions where !retainedIds.contains(remote.id) {
            remoteSessions.removeValue(forKey: conversationId)
            sessionStates.removeValue(forKey: remote.id)
        }

        debugLog("[ClaudeCode] Total sessions found: \(sessions.count)")
        // 같은 세션을 찾은 재스캔은 publish하거나 notch를 다시 만들면 안 된다.
        if availableSessions != sessions { availableSessions = sessions }

        if let selected = selectedSession {
            if let current = sessions.first(where: { $0.id == selected.id }) {
                // 세션은 스캔마다 다시 만들어진다. 새 복사본을 유지한다. 그 `cwd`는 이제야 읽힐 수 있게 된 것일 수 있다.
                if current != selected { selectedSession = current }
            } else {
                selectedSession = nil
                state = ClaudeCodeState()
            }
        }

        // 권한 감지를 위해 모든 세션을 감시한다
        let currentSessionIds = Set(sessions.map { $0.id })

        var startedWatching = false
        for session in sessions where session.remoteHost == nil {
            if sessionWatchers[session.id] == nil {
                startWatchingSession(session)
                startedWatching = true
            }
        }
        // 처음 보는 새 세션 중 살아 있는 것을 기록해 두면, 나중의 종료를 등록하지 않는 호스트와 구별할 수
        // 있다(`clearEndedSessions` 참고).
        if startedWatching, let live = liveSessionRecords() {
            seenLiveConversationIds.formUnion(live.keys)
        }

        let watchedIds = Array(sessionWatchers.keys)
        for watchedId in watchedIds where !currentSessionIds.contains(watchedId) {
            stopWatchingSession(id: watchedId)
        }

        if let live { markMissedTurnEnds(sessions, live: live) }
        refreshBackgroundShells()
        refreshSubagents()
        followActiveSession()
    }

    /// 사용자가 세션을 마지막으로 확인한 때(`acknowledge`).
    private var acknowledgedAt: [String: Date] = [:]
    /// 레지스트리가 idle로 바뀐 시각 중 이미 살펴본 것, 세션별.
    private var checkedIdleAt: [String: Date] = [:]
    private let launchedAt = Date()

    /// 대화 기록을 실시간으로 읽지 못해 놓친 턴 종료를 레지스트리로 잡는다. 앱이 켜진 뒤 idle이 됐고, 기록의 마지막이
    /// 프롬프트가 아니라 끝난 답이며, 그 답이 앱을 켠 뒤이고 그 뒤로 확인한 적이 없으면 확인 필요로 표시한다. 켜기 전에
    /// 끝난 답은 표시하지 않는다(그때 봤는지 알 수 없다): resume, `!` 셸, /compact도 답 없이 idle을 다시 쓴다.
    private func markMissedTurnEnds(_ sessions: [ClaudeSession], live: [String: LiveSessionRecord]) {
        guard !DemoMode.isActive else { return }
        for session in sessions {
            guard let conversationId = conversationId(for: session), let record = live[conversationId], record.isIdle,
                  let idleAt = record.statusChangedAt, idleAt > launchedAt, checkedIdleAt[session.id] != idleAt
            else { continue }
            checkedIdleAt[session.id] = idleAt
            // 서브에이전트를 기다리며 보류한 턴은 `refreshSubagents`가 끝을 알린다.
            guard !unseenTurns.contains(session.id), heldCompletions[session.id] == nil,
                  sessionStates[session.id]?.entrypoint != .sdk,
                  let path = sessionJSONLPaths[session.id],
                  let ended = latestTurnEnd(in: URL(fileURLWithPath: path)),
                  ended > max(launchedAt, acknowledgedAt[session.id] ?? .distantPast) else { continue }
            unseenTurns.turnEnded(session.id, at: ended)
        }
    }

    /// 기록에서 가장 새 끝난 답(end_turn 텍스트)의 시각. 그보다 새 프롬프트가 있으면(새 턴이 시작됐거나 끊겼다) nil.
    private func latestTurnEnd(in file: URL) -> Date? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let userMarker = Data(#""type":"user""#.utf8), endMarker = Data(#""stop_reason":"end_turn""#.utf8)
        let found = handle.lastLine(limit: 4 * 1024 * 1024) { line -> Date?? in
            let isUser = line.range(of: userMarker) != nil
            guard isUser || line.range(of: endMarker) != nil,
                  let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let message = json["message"] as? [String: Any] else { return nil }
            if isUser {
                guard !Self.isInjected(json), let text = message["content"] as? String,
                      displayableUserPrompt(text) != nil else { return nil }
                return .some(nil)
            }
            let content = message["content"] as? [[String: Any]] ?? []
            guard message["stop_reason"] as? String == "end_turn",
                  content.contains(where: { $0["type"] as? String == "text" }),
                  let raw = json["timestamp"] as? String else { return nil }
            return .some(Self.lineTimestampFormatters.lazy.compactMap { $0.date(from: raw) }.first)
        }
        return found ?? nil
    }

    // MARK: - 서브에이전트

    /// 감시 중인 모든 세션의 서브에이전트 줄, 스캔마다 다시 읽는다. 백그라운드 서브에이전트는 그것을 시작한 턴보다
    /// 오래 산다: transcript는 end_turn이라 하지만 프로세스는 레지스트리 레코드에서 `busy`로 남는다(2026-11-10 측정).
    /// 그래서 그 레코드가 실행 중인 서브에이전트와 중단된 서브에이전트를 가른다.
    private func refreshSubagents() {
        catchUpAll()
        var live: [String: LiveSessionRecord]?
        var changed = false
        for (sessionId, path) in sessionJSONLPaths {
            guard let state = sessionStates[sessionId] else { continue }
            let shown = state.subagents
            var running = subagents(inTranscriptAt: path, waitingOn: state.activeTools)
            let held = heldCompletions[sessionId]
            if !running.isEmpty || held != nil {
                if live == nil { live = liveSessionRecords() }
                // 지금은 레지스트리를 읽을 수 없다: 이 세션은 그대로 둔다.
                guard let live else { continue }
                let conversation = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                if live[conversation].map({ !$0.isIdle }) != true {
                    running = []
                    // 프로세스가 결국 멈췄다: 보류했던 턴이 끝이었다. 백그라운드 셸을 기다리는 중이면 아니다
                    // (`shell`은 여기서 idle로 읽힌다).
                    if let held, sessionStates[sessionId]?.shellWaitSince == nil {
                        heldCompletions[sessionId] = nil
                        lastCompletedTurn = held
                    }
                }
            }
            guard running != shown else { continue }
            sessionStates[sessionId]?.subagents = running
            syncStateIfSelected(sessionId)
            changed = true
        }
        if changed { objectWillChange.send() }
    }

    // MARK: - 백그라운드 셸

    /// 줄 하나에서 셸을 시작하고 끝낸다: 셸을 남긴 Bash·Monitor 결과, TaskStop 결과, 셸을 가리키는 알림.
    /// 기록 읽기도 목록을 만든다.
    private func trackBackgroundShells(_ json: [String: Any], sessionId: String, lineDate: Date) {
        guard AppSettings.shared.showClaudeBackgroundShells, var state = sessionStates[sessionId] else { return }
        let before = state.backgroundShells
        if let result = json["toolUseResult"] as? [String: Any],
           let block = ((json["message"] as? [String: Any])?["content"] as? [[String: Any]])?
               .first(where: { $0["type"] as? String == "tool_result" }),
           let toolUseId = block["tool_use_id"] as? String {
            let tool = state.recentTools.first { $0.id == toolUseId } ?? state.activeTools.first { $0.id == toolUseId }
            let text = block["content"] as? String
                ?? (block["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n")
            if let shell = ClaudeBackgroundShells.started(by: result, tool: tool, resultText: text, at: lineDate),
               !state.backgroundShells.contains(where: { $0.id == shell.id }) {
                state.backgroundShells.append(shell)
            }
            // Claude가 자기 턴에서 껐다: 알릴 것이 없다.
            if let id = ClaudeBackgroundShells.stopped(by: result) { state.backgroundShells.removeAll { $0.id == id } }
        }
        if let text = ClaudeBackgroundShells.notificationText(in: json) {
            let abandoned = Set(ClaudeBackgroundShells.abandoned(in: text))
            state.backgroundShells.removeAll { abandoned.contains($0.id) }
            // 한 블록이 최대 세 번 온다(큐에 넣을 때, 꺼낼 때, 턴의 프롬프트로): 첫 번째만 셸을 찾는다.
            for notice in ClaudeBackgroundShells.notices(in: text) {
                guard let index = state.backgroundShells.firstIndex(where: { $0.id == notice.taskId }) else { continue }
                if notice.status != nil {
                    state.backgroundShells.remove(at: index)
                    // Claude가 이것으로 다음 턴을 시작한다: 레지스트리가 그렇다고 말할 틈을 기다림이 준다
                    // (`refreshBackgroundShells`).
                    if isLoadingHistoryBySession[sessionId] != true { state.lastUpdateTime = max(state.lastUpdateTime ?? lineDate, lineDate) }
                } else if notice.event != nil {
                    state.backgroundShells[index].lastOutput = lineDate
                }
            }
        }
        guard state.backgroundShells != before else { return }
        sessionStates[sessionId] = state
        syncStateIfSelected(sessionId)
        objectWillChange.send()
    }

    /// 셸의 마지막 출력과 그것이 붙잡은 기다림, 스캔마다 `refreshSubagents` 앞에서. 아무것도 붙잡지 않으면
    /// `refreshSubagents`가 보류한 턴을 발표한다. 끝난 프로세스는 셸도 데려간다.
    private func refreshBackgroundShells() {
        var live: [String: LiveSessionRecord]?
        var changed = false
        let now = Date()
        for (sessionId, path) in sessionJSONLPaths {
            guard var state = sessionStates[sessionId],
                  !state.backgroundShells.isEmpty || state.shellWaitSince != nil else { continue }
            let before = state
            if !AppSettings.shared.showClaudeBackgroundShells {
                state.backgroundShells.removeAll()
            } else {
                if live == nil { live = liveSessionRecords() }
                // 지금은 레지스트리를 읽을 수 없다: 이 세션은 그대로 둔다.
                guard let live else { continue }
                let conversation = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                if live[conversation] == nil,
                   seenLiveConversationIds.contains(conversation) || state.entrypoint == .terminal {
                    state.backgroundShells.removeAll()
                    state.shellWaitSince = nil
                }
                for index in state.backgroundShells.indices {
                    guard let file = state.backgroundShells[index].outputFile,
                          let modified = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date,
                          modified > (state.backgroundShells[index].lastOutput ?? .distantPast) else { continue }
                    state.backgroundShells[index].lastOutput = modified
                }
            }
            if let since = state.shellWaitSince {
                let holding = state.backgroundShells.filter(\.holdsDone)
                // 마지막 셸이 끝났다: 그 알림이 시작한 Claude의 다음 턴이 Done을 말한다. 보류한 턴까지 발표하면 두 번
                // 말하게 되므로, 유예 안에 턴이 오지 않았을 때만(또는 그 턴이 텍스트 없이 끝났을 때만) 발표한다.
                // 턴이 도는 동안에는 놓지 않는다: 앞 기다림의 시계로 재면 이 턴이 새로 띄운 셸까지 놓아, 턴이 끝나자마자
                // Done이 뜬다(앞 셸이 10분 넘게 돌았거나 직접 지정 시간이 지났을 때). 턴이 끝날 때 `waitOnShells`가 시계를 정한다.
                let releases = state.turnStartTime == nil && (holding.isEmpty
                    ? now.timeIntervalSince(state.lastUpdateTime ?? .distantPast) > idleStatusGrace
                    : ClaudeBackgroundShells.releasesWait(since: since, holding: holding, now: now, limits: ShellWaitTime.limits))
                if releases {
                    state.shellWaitSince = nil
                    for index in state.backgroundShells.indices { state.backgroundShells[index].holdsDone = false }
                }
            }
            guard state != before else { continue }
            sessionStates[sessionId] = state
            syncStateIfSelected(sessionId)
            changed = true
        }
        if changed { objectWillChange.send() }
    }

    /// `path`의 transcript를 가진 대화의 끝나지 않은 서브에이전트. 세션이 기다리는 것은 그 Agent 도구 호출
    /// (`activeTools`)이 도는 동안만큼 돈다: 중단된 호출은 서브에이전트를 영영 끝나지 않은 채로 남긴다.
    private func subagents(inTranscriptAt path: String, waitingOn activeTools: [ClaudeToolExecution]) -> [ClaudeSubagent] {
        ClaudeSubagents.unfinished(
            in: URL(fileURLWithPath: path).deletingPathExtension().appendingPathComponent("subagents"),
            quietLimit: subagentQuietLimit
        ).filter { subagent in
            subagent.awaitedToolUseId.map { id in activeTools.contains { $0.id == id } } ?? true
        }
    }

    /// 열린 notch의 상세(todo, 컨텍스트, 토큰)는 `selectedSession`을 보여 준다. 사용자의 선택은 working인
    /// 동안 유지하고, 아니면 가장 새로운 working 세션을 따라가서 상세가 비거나 오래전에 조용해진 세션에
    /// 붙어 있지 않게 한다.
    private func followActiveSession() {
        let isWorking = { (id: String) in
            self.sessionStates[id].map { $0.isActive || $0.needsPermission || $0.isAwaitingInput } ?? false
        }
        if let selected = selectedSession, isWorking(selected.id), !isHidden(selected.id) { return }
        if let working = availableSessions.first(where: { isWorking($0.id) && !isHidden($0.id) }) {
            selectSession(working)
        } else if selectedSession == nil, let newest = availableSessions.first(where: { !isHidden($0.id) }) {
            selectSession(newest)
        }
    }

    /// 모니터링할 세션을 선택한다
    func selectSession(_ session: ClaudeSession) {
        guard session != selectedSession else { return }

        debugLog("[ClaudeCode] Selecting session: \(session.displayName)")
        selectedSession = session
        if let sessionState = sessionStates[session.id] {
            state = sessionState
        } else {
            state = ClaudeCodeState()
            // 원시 폴더가 아니라 `workspacePath`: 터미널 세션의 것은 "path#sessionId"이다.
            state.cwd = session.workspacePath ?? ""
        }
    }

    /// Claude Code를 실행 중인 IDE를 앞으로 가져온다
    func focusIDE(for session: ClaudeSession? = nil) {
        guard let targetSession = session ?? selectedSession else {
            debugLog("[ClaudeCode] No session to focus")
            return
        }

        let conversation = conversationId(for: targetSession)
        let live = conversation.flatMap { liveSessionRecords()?[$0] }
        // 대화를 쥐고 있는 프로세스가 그 줄보다 우선한다: 다른 앱에서 포크하거나 재개한 세션은 거기서의
        // 다음 턴까지 첫 앱의 줄로 끝난다.
        let entrypoint = live?.entrypoint ?? sessionStates[targetSession.id]?.entrypoint ?? .unknown
        // 프로세스가 에디터 안에 있으면(확장, 에디터 터미널의 CLI) 그 에디터(업스트림 aa4d901). 백그라운드에서 이미 찾아 둔 것.
        let editor = live.flatMap { editorsByPid[$0.terminalPid] }
        if var destination = SessionAppDestination.claude(entrypoint: entrypoint, ideName: targetSession.ideName,
                                                          editor: editor) {
            let job = destination == .terminal ? conversation.flatMap { unattachedJob($0, live: live) } : nil
            let terminalPid = destination == .terminal ? live?.terminalPid : nil
            var link: URL?
            // 데스크톱 앱의 세션: 그 프로세스가 시작될 때의 id, 없으면 그 store. store는 어떤 프로세스도 더는
            // 쥐고 있지 않은 "terminal" 세션도 자기 것으로 주장한다.
            if destination == .claude || (destination == .terminal && live == nil) {
                link = (live?.hostSessionId ?? conversation.flatMap { SessionAppResolver.claudeDesktopSession(conversationId: $0) })
                    .flatMap { SessionAppLauncher.claudeLink(session: $0) }
                if link != nil { destination = .claude }
            }
            Task { [destination, link] in
                if let job, await openBackgroundJob(job, folder: targetSession.workspacePath ?? "") { return }
                var terminal: TerminalLocation?
                // 클릭할 때는 늘 새로 찾는다: tmux를 다른 터미널에서 다시 붙였을 수 있다. 메인 스레드는 막지 않는다.
                if let terminalPid {
                    terminal = await Task.detached(priority: .userInitiated) { SessionAppResolver.terminal(pid: pid_t(terminalPid)) }.value
                    if terminalLookups.contains(terminalPid) { terminalsByPid[terminalPid] = terminal }
                }
                SessionAppLauncher.open(destination, in: terminal, at: link)
            }
            return
        }
        // 알려진 애플리케이션 PID가 있는 인식되지 않는 IDE도 계속 지원한다.
        if let app = NSRunningApplication(processIdentifier: pid_t(targetSession.pid)) {
            app.activate(options: [.activateIgnoringOtherApps])
        }
    }

    /// 백그라운드 세션을 보인다: `claude attach` 로 이미 붙은 터미널이 있으면 그 탭, 없으면 설정에서 고른 앱(Orca, Herdr)의 새
    /// 터미널에서 붙는다. 정지한 세션도 attach 가 되살린다. 열 앱이 없으면 false.
    private func openBackgroundJob(_ job: String, folder: String) async -> Bool {
        guard openingJobs.insert(job).inserted else { return true }
        let attached = await Task.detached(priority: .userInitiated) {
            SessionAppResolver.attachedProcess(job: job).map { SessionAppResolver.terminal(pid: $0) ?? TerminalLocation() }
        }.value
        if let attached {
            openingJobs.remove(job)
            SessionAppLauncher.open(.terminal, in: attached)
            return true
        }
        let app = BackgroundSessionApp(rawValue: AppSettings.shared.backgroundSessionApp) ?? .orca
        guard SessionAppLauncher.attach(job: job, folder: folder, in: app) else {
            openingJobs.remove(job)
            return false
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            openingJobs.remove(job)
        }
        return true
    }

    /// 목록에 없는 대화를 아직 누가 쥐고 있으면 그리로 간다: 도는 프로세스의 터미널이나 앱, 정지한 백그라운드 작업(attach 가 되살린다).
    /// 아무도 없으면 false.
    func openHeld(conversation: String, folder: String) async -> Bool {
        let live = liveSessionRecords()?[conversation]
        switch HeldPlace(job: unattachedJob(conversation, live: live),
                         appLink: live?.hostSessionId.flatMap { SessionAppLauncher.claudeLink(session: $0) }, pid: live?.terminalPid) {
        case nil: return false
        case .job(let job): return await openBackgroundJob(job, folder: folder)
        case .app(let link): SessionAppLauncher.open(.claude, at: link)
        case .terminal(let pid):
            let terminal = await Task.detached(priority: .userInitiated) { SessionAppResolver.terminal(pid: pid_t(pid)) }.value
            SessionAppLauncher.open(SessionAppDestination.claude(entrypoint: live?.entrypoint ?? .terminal, ideName: "", editor: editorsByPid[pid]) ?? .terminal,
                                    in: terminal)
        }
        return true
    }

    /// CLI 세션의 프로세스가 도는 터미널. 그 프로세스가 끝났거나 아직 찾는 중이면 nil.
    func terminalLocation(for session: ClaudeSession) -> TerminalLocation? {
        guard let conversationId = conversationId(for: session),
              let pid = lastLiveRecords?[conversationId]?.terminalPid else { return nil }
        return terminalsByPid[pid]
    }

    /// 세션이 도는 앱: 줄의 entrypoint 로 정하되, 프로세스가 에디터 안에 있으면 그 에디터(업스트림 aa4d901).
    func appDestination(for session: ClaudeSession) -> SessionAppDestination? {
        let destination = SessionAppDestination.claude(entrypoint: sessionStates[session.id]?.entrypoint ?? .unknown,
                                                       ideName: session.ideName)
        guard destination != .claude, let conversation = conversationId(for: session),
              let pid = lastLiveRecords?[conversation]?.terminalPid, let editor = editorsByPid[pid] else { return destination }
        return editor
    }

    /// 새로 보인 세션 프로세스의 터미널과 그것을 품은 에디터를 백그라운드에서 찾는다. 끝난 프로세스의 것은 잊는다(pid는
    /// 재사용된다).
    private func lookUpTerminals(for live: [String: LiveSessionRecord]) {
        let pids = Set(live.values.map(\.terminalPid))
        terminalLookups.formIntersection(pids)
        terminalsByPid = terminalsByPid.filter { pids.contains($0.key) }
        // 바뀔 때만 발행한다: 스캔마다 같은 값을 넣으면 노치가 다시 그려진다.
        let editors = editorsByPid.filter { pids.contains($0.key) }
        if editors.count != editorsByPid.count { editorsByPid = editors }
        for pid in pids.subtracting(terminalLookups) {
            terminalLookups.insert(pid)
            Task {
                let (terminal, editor) = await Task.detached(priority: .utility) {
                    (SessionAppResolver.terminal(pid: pid_t(pid)), SessionAppResolver.editor(hosting: pid_t(pid)))
                }.value
                // 찾는 사이에 프로세스가 끝났으면 버린다.
                guard terminalLookups.contains(pid) else { return }
                terminalsByPid[pid] = terminal
                if let editor { editorsByPid[pid] = editor }
            }
        }
    }

    /// notch가 다음 단계 상자에 답하면(설정 › 실험 기능), 상자는 세션의 `Stop` 훅을 기다린다. 훅은 마무리
    /// 메시지 직후에 오며, 그래야 상자가 뜰 때 버튼이 켜져 있다. `showStagedWrapUp(for:)`는 훅이 들어왔을 때
    /// 상자를 보여 주고, 이 타이머는 훅이 오지 않을 때(훅이 생기기 전의 세션, 원격 세션) 보여 준다.
    private func holdsWrapUpForStopHook(_ sessionId: String) -> Bool {
        guard AppSettings.shared.experimentalClaudeNextStepAnswers else { return false }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.showStagedWrapUp(for: sessionId)
        }
        return true
    }

    func showStagedWrapUp(for sessionId: String) {
        guard var state = sessionStates[sessionId], state.stagedWrapUp != nil else { return }
        state.showStagedWrapUp()
        sessionStates[sessionId] = state
        syncStateIfSelected(sessionId)
        objectWillChange.send()
    }

    /// 다음 단계 `Stop` 훅을 그 실험 기능 스위치가 켜져 있는 동안 `~/.claude/settings.json`에 넣고,
    /// 꺼져 있으면 뺀다.
    func syncNextStepHook() {
        guard !DemoMode.isActive, let port = UInt16(exactly: AppSettings.shared.hookPort) else { return }
        let settings = AppSettings.shared
        do {
            try NextStepHooks.sync(in: claudeDir.appendingPathComponent("settings.json"), port: port, maxTime: 600,
                                   enabled: settings.showSourceClaudeCode && settings.experimentalClaudeNextStepAnswers)
        } catch {
            debugLog("[ClaudeCode] Could not update the next-step hook: \(error.localizedDescription)")
        }
    }

    // MARK: - 세션 스캔

    /// Claude Code 의 노치 훅은 켜져 있는 동안 들어가고 끄면 빠진다(업스트림 2673724).
    func syncHooks() {
        // 데모는 ~/.claude/settings.json을 건드리지 않는다.
        guard !DemoMode.isActive, let port = UInt16(exactly: AppSettings.shared.hookPort) else { return }
        let on = AppSettings.shared.showSourceClaudeCode
        let file = claudeDir.appendingPathComponent("settings.json")
        do {
            if on { try ClaudeQuestionHooks.install(in: claudeDir, port: port) } else { try ClaudeQuestionHooks.remove(in: claudeDir) }
        } catch {
            debugLog("[ClaudeCode] Could not update question hooks: \(error.localizedDescription)")
        }
        do {
            if on { try PermissionHooks.install(in: file, port: port, maxTime: 600) } else { try PermissionHooks.remove(from: file) }
        } catch {
            debugLog("[ClaudeCode] Could not update permission hook: \(error.localizedDescription)")
        }
        do {
            if on {
                try ClaudeNotificationHooks.install(in: file, port: port, types: Self.attentionNotificationTypes.sorted())
            } else {
                try ClaudeNotificationHooks.remove(from: file)
            }
        } catch {
            debugLog("[ClaudeCode] Could not update notification hook: \(error.localizedDescription)")
        }
        do {
            if on { try StatuslineBridge.install(in: file, port: port) } else { try StatuslineBridge.remove(from: file) }
        } catch {
            debugLog("[ClaudeCode] Could not update the status line: \(error.localizedDescription)")
        }
        // 다음 단계 훅도 showSourceClaudeCode 를 따른다.
        syncNextStepHook()
    }

    private func startSessionScanning() {
        // 데모는 실제 transcript를 읽지도, ~/.claude/settings.json을 건드리지도 않는다.
        guard !DemoMode.isActive else { return }
        syncHooks()
        scanForSessions()
        startWatchingProjectsDirectory()
        startWatchingRegistryDirectory()
        // 폴더 watcher는 새 세션 파일은 즉시 잡지만, 이미 있는(재개된) 세션 파일에 덧붙이는 것은 디렉터리 vnode를
        // 울리지 않는다. 레지스트리 watcher는 재개된 세션의 프로세스를 잡고, 이 tick이 나머지를 잡는다.
        // 작업이 계속되는 중인 경우가 많다.
        scheduleNextScan()
    }

    /// 스캔마다 올린다: 백그라운드에서 읽은 목록이 그사이 돈 스캔(더 새 파일을 봤을 수 있는 폴더 감시자의 것) 위에
    /// 덮이지 않게.
    private var scanGeneration = 0

    /// 타이머의 스캔: 폴더 목록은 메인 밖에서 읽고, 무엇을 보일지는 여기서 현재 상태로 정한다(업스트림 227b1dd).
    private func scanInBackground() async {
        let generation = scanGeneration
        let dir = projectsDir
        let listing = await Task.detached(priority: .utility) { Self.projectFolders(in: dir) }.value
        guard generation == scanGeneration else { return }
        scanForSessions(listing: listing)
    }

    private func scheduleNextScan() {
        sessionScanTimer?.invalidate()
        let interval = hasAnySessionActivity || Date() < fastScanUntil ? Self.busyScanInterval : Self.quietScanInterval
        sessionScanTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.sessionScanTimer != nil else { return }
                await self.scanInBackground()
                self.scheduleNextScan()
            }
        }
    }

    private func startWatchingRegistryDirectory() {
        guard registryDirWatcher == nil else { return }
        let dir = claudeDir.appendingPathComponent("sessions")
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.registryChanged() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        registryDirWatcher = source
    }

    /// 여기서부터 2초에 스캔 한 번까지만: 세션이 작업하는 동안 레코드가 자주 다시 쓰인다.
    private func registryChanged() {
        guard sessionScanTimer != nil, !watcherScanPending else { return }
        let wait = max(0.3, 2 - Date().timeIntervalSince(lastWatcherScan))
        watcherScanPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            self.watcherScanPending = false
            guard self.sessionScanTimer != nil else { return }
            self.lastWatcherScan = Date()
            self.fastScanUntil = Date().addingTimeInterval(Self.fastScanWindow)
            self.scanForSessions()
            // 무언가 시작됐다: 곧바로 짧은 tick으로 돌아간다.
            self.scheduleNextScan()
        }
    }

    // MARK: - 디렉터리 감시(새 세션 즉시 감지)

    /// 프로젝트 디렉터리와 모든 프로젝트 하위 디렉터리를 감시해서 새 세션을 다음 스캔 tick(작업 중 3초,
    /// idle 15초)을 기다리지 않고 즉시 잡는다.
    private func startWatchingProjectsDirectory() {
        refreshProjectDirWatchers()

        guard projectsDirWatcher == nil else { return }
        let fd = open(projectsDir.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            // 새 프로젝트 폴더: 첫 transcript가 오는 중이다.
            self.fastScanUntil = Date().addingTimeInterval(Self.fastScanWindow)
            self.scanForSessions()
            self.refreshProjectDirWatchers()
            if self.sessionScanTimer != nil { self.scheduleNextScan() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        projectsDirWatcher = source
    }

    /// 아직 감시하지 않는 모든 프로젝트 하위 디렉터리에 watcher를 붙인다. 하위 디렉터리 안에 새 .jsonl 파일이
    /// 생기면 그 vnode가 울려 즉시 스캔이 일어난다.
    private func refreshProjectDirWatchers() {
        let fm = FileManager.default
        guard let subdirs = try? fm.contentsOfDirectory(
            at: projectsDir,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return }

        for dir in subdirs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let key = dir.path
            guard projectDirWatchers[key] == nil else { continue }

            let fd = open(dir.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .extend],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                guard let self else { return }
                // 파일이 나타났다(아직 비어 있을 수도 있음): 한동안 가까이 계속 지켜본다.
                self.fastScanUntil = Date().addingTimeInterval(Self.fastScanWindow)
                self.scanForSessions()
                if self.sessionScanTimer != nil { self.scheduleNextScan() }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            projectDirWatchers[key] = source
        }
    }

    private func isProcessRunning(pid: Int) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        let result = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        return result == 0 && size > 0
    }

    // MARK: - 다중 세션 감시

    /// 세션의 대화 파일. SSH 호스트의 것은 이 Mac 에 복사본만 있으므로 nil.
    func transcript(of session: ClaudeSession) -> URL? {
        session.remoteHost == nil ? sessionJSONLPaths[session.id].map { URL(fileURLWithPath: $0) } : nil
    }

    /// Claude Code 자신의 세션 UUID(tail하는 JSONL의 파일 이름), `claude --resume`이 쓰는 것.
    /// 훅의 `transcript_path`가 속한 감시 중인 세션.
    func sessionId(forTranscript path: String) -> String? {
        sessionJSONLPaths.first(where: { $0.value == path })?.key
    }

    /// SSH 호스트에 있는 대화의 세션. 그 훅 이벤트 하나가 세션을 만든 뒤에야 존재한다.
    func remoteSessionId(conversation: String) -> String? {
        remoteSessions[conversation]?.id
    }

    func conversationId(for session: ClaudeSession) -> String? {
        session.terminalSessionId ?? sessionJSONLPaths[session.id].map {
            URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
        }
    }

    /// 숨김: "다음 명령까지 숨기기"로 뺀 세션, 그리고 헤드리스 실행(`claude -p`·Agent SDK, 줄의 entrypoint 가 `sdk-*`, Orca 봇 자동 실행 — `ClaudeEntrypoint(raw:cwd:)`).
    /// 헤드리스 실행은 돌아갈 터미널이 없고, 스크립트·도구가 수십 개씩 띄워 목록과 완료 알림을 덮었다(사용자, 2026-12-12).
    /// 질문·권한은 숨긴 세션도 여전히 날개를 켠다(`hasAnySessionActivity`).
    /// ponytail: SDK 로 직접 만든 에이전트를 노치에서 보고 싶어지면 설정 스위치로 승격한다.
    func isHidden(_ sessionId: String) -> Bool {
        hiddenSessions[sessionId] != nil || sessionStates[sessionId]?.entrypoint == .sdk
    }

    /// "다음 명령까지 숨기기": 세션에 프롬프트가 다시 입력될 때까지 notch에서 뺀다. 확인한 것으로도 친다.
    /// 숨겨진 동안 종료되면 계속 사라진 채로 둔다.
    func hideUntilNextPrompt(_ sessionId: String) {
        guard !DemoMode.isActive else { return }
        hiddenSessions[sessionId] = Date()   // ponytail: 메모리에만 둔다. 재시작을 넘어 숨기는 게 중요해지면 영속화한다
        // notch는 선택된 세션을 `state`에 비춘다(wing, 도구 이름, Current Tasks): 숨긴 세션이 선택된 채로
        // 남으면 안 된다.
        if selectedSession?.id == sessionId {
            selectedSession = nil
            state = ClaudeCodeState()
        }
        acknowledge(sessionId)   // 스캔하고, 스캔의 followActiveSession이 보이는 세션을 고른다
    }

    /// 사용자가 이 세션이 어떻게 끝났는지(또는 끝날지) 확인했다: 프로세스가 사라지면 다음 스캔에서 그 행이
    /// 목록에서 빠진다. 새로 끝난 턴이 이를 되돌린다.
    func acknowledge(_ sessionId: String) {
        // 데모는 실제 transcript를 읽지 않는다: 여기서 스캔하면 그것들이 들어온다.
        guard !DemoMode.isActive else { return }
        acknowledgedSessions.insert(sessionId)
        acknowledgedAt[sessionId] = Date()
        unseenTurns.seen(sessionId)
        scanForSessions()
    }

    /// 로컬 터미널 세션의 claude 프로세스를 끝낸다: 백그라운드 세션은 `claude stop`(실패하면 SIGTERM, 결과는 기다리지
    /// 않는다), 나머지는 SIGTERM. 세션이 그런 것이 아니거나(또는 더는 실행 중이 아니거나) SIGTERM이 실패하면 false.
    func terminateSession(_ session: ClaudeSession) -> Bool {
        guard !DemoMode.isActive else { return false }
        let record = conversationId(for: session).flatMap { liveSessionRecords()?[$0] }
        guard let pid = SessionTermination.pid(entrypoint: record?.rawEntrypoint,
                                               isRemote: session.remoteHost != nil,
                                               pid: record?.pid, ownPid: getpid()) else { return false }
        // ponytail: 네이티브 설치 위치(~/.local/bin/claude)만 본다. 다른 곳에 설치했으면 SIGTERM으로 끝난다.
        let claude = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude").path
        if let job = record?.jobId, let command = SessionTermination.stopCommand(claude: claude, job: job, pid: pid) {
            SessionAppLauncher.run([command])
        } else {
            guard kill(pid, SIGTERM) == 0 else { return false }
        }
        acknowledge(session.id)
        return true
    }

    /// 붙은 터미널이 없는 백그라운드 세션의 작업 id. 터미널이 붙으면 그 터미널 프로세스가 `terminalPid`가 된다.
    private func unattachedJob(_ conversationId: String, live: LiveSessionRecord?) -> String? {
        guard live.map({ $0.terminalPid == $0.pid }) ?? true else { return nil }
        let jobs = claudeDir.appendingPathComponent("jobs")
        return SessionTermination.backgroundJob(conversationId: conversationId, isLive: live != nil, liveJobId: live?.jobId) {
            FileManager.default.fileExists(atPath: jobs.appendingPathComponent($0).path)
        }
    }

    private func startWatchingSession(_ session: ClaudeSession) {
        debugLog("[ClaudeCode] startWatchingSession: \(session.displayName)")
        guard sessionWatchers[session.id] == nil else {
            debugLog("[ClaudeCode]   - Already watching")
            return
        }

        var jsonlFile: URL?

        if let projectKey = session.projectKey {
            debugLog("[ClaudeCode]   - Project key: \(projectKey)")
            let directPath = projectsDir.appendingPathComponent(projectKey)

            // 터미널 세션에는 해당 세션 파일을 쓴다
            if let terminalId = session.terminalSessionId {
                let specificFile = directPath.appendingPathComponent("\(terminalId).jsonl")
                if FileManager.default.fileExists(atPath: specificFile.path) {
                    jsonlFile = specificFile
                    debugLog("[ClaudeCode]   - Found terminal session file: \(terminalId).jsonl")
                }
            } else if let file = findActiveSessionFiles(in: directPath).first {
                jsonlFile = file
                debugLog("[ClaudeCode]   - Found via direct match: \(directPath.path)")
            }
        }

        guard let jsonlFile = jsonlFile else {
            debugLog("[ClaudeCode]   - No JSONL file found!")
            return
        }

        debugLog("[ClaudeCode]   - Found JSONL: \(jsonlFile.lastPathComponent)")

        var sessionState = ClaudeCodeState()
        sessionState.cwd = session.workspacePath ?? ""
        sessionStates[session.id] = sessionState

        do {
            let handle = try FileHandle(forReadingFrom: jsonlFile)
            handle.seekToEndOfFile()
            sessionFileHandles[session.id] = handle
            sessionReadPositions[session.id] = handle.offsetInFile
            sessionJSONLPaths[session.id] = jsonlFile.path
            loadRecentHistoryForSession(from: jsonlFile, sessionId: session.id)
            if sessionStates[session.id]?.title == nil {
                sessionStates[session.id]?.title = Self.latestTitle(in: jsonlFile)
            }
            if sessionStates[session.id]?.lastUserPrompt == nil {
                sessionStates[session.id]?.lastUserPrompt = latestPrompt(in: jsonlFile)
            }
        } catch {
            return
        }

        let fd = open(jsonlFile.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            self?.readNewSessionDataForSession(sessionId: session.id)
        }

        source.setCancelHandler {
            close(fd)
        }

        source.resume()
        sessionWatchers[session.id] = source
        readNewSessionDataForSession(sessionId: session.id)
    }

    private func stopWatchingSession(id sessionId: String) {
        debugLog("[ClaudeCode] [\(Date())] stopWatchingSession: \(sessionId.prefix(8))...")
        sessionWatchers[sessionId]?.cancel()
        sessionWatchers.removeValue(forKey: sessionId)
        sessionFileHandles[sessionId]?.closeFile()
        sessionFileHandles.removeValue(forKey: sessionId)
        sessionReadPositions.removeValue(forKey: sessionId)
        sessionLineBuffers.removeValue(forKey: sessionId)
        sessionJSONLPaths.removeValue(forKey: sessionId)
        completedQuestionHookIDs.removeValue(forKey: sessionId)
        completedTurnMessageIDs.removeValue(forKey: sessionId)
        heldCompletions.removeValue(forKey: sessionId)
        sessionStates.removeValue(forKey: sessionId)
        isLoadingHistoryBySession.removeValue(forKey: sessionId)
        sessionsNeedingPermission.removeAll { $0.id == sessionId }
    }

    private func loadRecentHistoryForSession(from file: URL, sessionId: String) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        // 감시가 이미 읽기 시작한 위치까지만: 그 뒤는 감시가 실시간으로 읽는다.
        guard let data = handle.tail(maxBytes: 50 * 1024, upTo: sessionReadPositions[sessionId]) else { return }
        var buffer = JSONLLineBuffer()
        let linesToProcess = buffer.append(data).suffix(50)
        sessionLineBuffers[sessionId] = buffer

        isLoadingHistoryBySession[sessionId] = true
        for line in linesToProcess where !line.isEmpty {
            parseJSONLLineForSession(line, sessionId: sessionId)
        }
        isLoadingHistoryBySession[sessionId] = false

        // transcript가 최근일 때만 최신 상태를 복원한다.
        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let lastActivity = sessionStates[sessionId]?.lastUpdateTime
        let isLive = modified.map { Date().timeIntervalSince($0) < questionWaitStaleAfter } == true
            && lastActivity.map { Date().timeIntervalSince($0) < questionWaitStaleAfter } == true
        if var sessionState = sessionStates[sessionId] {
            if !isLive {
                sessionState.activeTools.removeAll()
                // 다음 단계 상자는 시간이 얼마가 걸리든 사용자를 기다린다.
                sessionState.pendingInputRequests.removeAll { !$0.isWrapUp }
                sessionState.showStagedWrapUp()
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
            } else if sessionState.turnStartTime != nil {
                sessionState.turnStartTime = lastActivity
            }
            // 다시 읽은 기다림은 프로세스가 도는 동안만 유효하다: 끝난 프로세스(또는 읽을 수 없는 레지스트리)의
            // transcript는 끝낼 것 없이 계속 작업 중으로 남긴다.
            if sessionState.shellWaitSince != nil,
               liveSessionRecords()?[file.deletingPathExtension().lastPathComponent] == nil {
                sessionState.shellWaitSince = nil
            }
            sessionStates[sessionId] = sessionState

            // 선택된 세션이면 메인 state에도 동기화한다
            if selectedSession?.id == sessionId {
                state = sessionState
            }
        }
        updateSessionsNeedingPermission()

        // UI 갱신을 보장하도록 idle 타이머를 시작한다
        resetIdleTimer()
    }

    private func readNewSessionDataForSession(sessionId: String) {
        guard let handle = sessionFileHandles[sessionId],
              let lastPosition = sessionReadPositions[sessionId] else { return }

        handle.seek(toFileOffset: lastPosition)
        let newData = handle.readDataToEndOfFile()
        sessionReadPositions[sessionId] = handle.offsetInFile

        guard !newData.isEmpty else { return }
        let lines = sessionLineBuffers[sessionId, default: JSONLLineBuffer()].append(newData)
        for line in lines {
            parseJSONLLineForSession(line, sessionId: sessionId)
        }

        resetIdleTimer()
    }

    /// 훅이나 레지스트리 검사를 처리하기 전에: 그보다 먼저 쓰인 줄이 먼저 적용돼 있어야 한다. 감시자 이벤트가 메인 큐에서
    /// 훅 뒤에 있을 수 있다 — 권한 훅이 켠 "승인 필요"를 늦게 처리된 직전 줄의 tool_result 가 다시 껐다(업스트림 a3d51a4).
    func catchUp(transcript path: String) {
        if let sessionId = sessionId(forTranscript: path) { readNewSessionDataForSession(sessionId: sessionId) }
    }

    private func catchUpAll() {
        for sessionId in Array(sessionFileHandles.keys) { readNewSessionDataForSession(sessionId: sessionId) }
    }

    /// `state`는 선택된 세션의 `sessionStates[id]`를 비춘다 — 항상 구조체 전체 복사이며 필드별 동기화가
    /// 아니므로 둘이 어긋날 수 없다.
    private func syncStateIfSelected(_ sessionId: String) {
        guard selectedSession?.id == sessionId, let sessionState = sessionStates[sessionId] else { return }
        state = sessionState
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
        catchUpAll()
        let now = Date()
        var nextCheck: TimeInterval?
        objectWillChange.send()
        for sessionId in sessionStates.keys {
            guard var sessionState = sessionStates[sessionId] else { continue }
            // 원격 세션에는 Esc로 중단된 턴(PostToolUse도 Stop도 보내지 않음)을 알려 줄 JSONL이 없으므로,
            // 그 도구와 프롬프트도 시간 초과로 처리한다.
            guard !sessionState.isAwaitingInput else { continue }
            let isRemote = sessionState.entrypoint == .ssh
            guard isRemote || (!sessionState.needsPermission && sessionState.activeTools.isEmpty),
                  sessionState.isActive || sessionState.needsPermission || sessionState.isAwaitingInput else { continue }
            let lastActivity = sessionState.lastUpdateTime ?? sessionState.turnStartTime ?? .distantPast
            let remaining = turnSafetyTimeout - now.timeIntervalSince(lastActivity)
            if remaining > 0 {
                nextCheck = min(nextCheck ?? remaining, remaining)
                continue
            }
            sessionState.isThinking = false
            sessionState.turnStartTime = nil
            sessionState.showStagedWrapUp()
            if isRemote {
                sessionState.activeTools.removeAll()
                sessionState.pendingInputRequests.removeAll()
                sessionState.needsPermission = false
            }
            sessionStates[sessionId] = sessionState
        }
        updateSessionsNeedingPermission()
        if let selectedId = selectedSession?.id { syncStateIfSelected(selectedId) }
        if let nextCheck { resetIdleTimer(after: nextCheck) }
    }

    nonisolated private static func sessionTitle(in json: [String: Any]) -> String? {
        switch json["type"] as? String {
        case "custom-title": json["customTitle"] as? String
        case "ai-title": json["aiTitle"] as? String
        default: nil
        }
    }

    /// 가장 새 title 줄, 끝에서부터 거꾸로 읽는다. Claude는 몇 턴마다 다시 덧붙이므로 대개 마지막 몇 줄
    /// 안에 있다. `limit`를 넘으면 포기한다.
    nonisolated static func latestTitle(in file: URL, limit: UInt64 = 4 * 1024 * 1024) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let markers = [Data(#""type":"custom-title""#.utf8), Data(#""type":"ai-title""#.utf8)]
        return handle.lastLine(limit: limit) { line in
            guard markers.contains(where: { line.range(of: $0) != nil }),
                  let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
            return sessionTitle(in: json)
        }
    }

    /// Claude Code가 사용자 대신 끼워 넣은 user 줄: 다른 세션의 메시지·알림(`isMeta`), 대화 압축 요약.
    private static func isInjected(_ json: [String: Any]) -> Bool {
        json["isMeta"] as? Bool == true || json["isCompactSummary"] as? Bool == true
    }

    /// 가장 새 사용자 프롬프트, 끝에서부터 거꾸로 읽는다. 도구 결과가 길게 이어지면 위의 50 KB 히스토리 밖, 끝에서
    /// 1 MB 넘게 떨어져 있기도 하다. 4 MB를 넘으면 포기한다.
    private func latestPrompt(in file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let marker = Data(#""type":"user""#.utf8)
        return handle.lastLine(limit: 4 * 1024 * 1024) { line in
            // 도구 결과는 `content`가 배열이라 여기서 걸러진다.
            guard line.range(of: marker) != nil,
                  let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  !Self.isInjected(json),
                  let text = (json["message"] as? [String: Any])?["content"] as? String else { return nil }
            return displayableUserPrompt(text)
        }
    }

    private func parseJSONLLineForSession(_ line: String, sessionId: String) {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        // transcript 이벤트가 아니다: 이전 tool_use 블록을 포함한 나가는 프롬프트 전체이며 타임스탬프가 없다.
        // 이를 파싱하면 끝난 도구가 턴이 끝난 뒤 다시 실행 중으로 추가됐다.
        guard json["type"] as? String != "api-request-blob" else { return }
        // 대화가 다른 프로세스와 transcript에서 이어졌다(백그라운드로 보낸 세션). 마지막 줄이 무엇이라 했든
        // 이것은 끝났고, 이를 보류시킨 프로세스는 레지스트리에서 계속 `busy`로 남으므로 다른 어떤 것도
        // 이것을 끝내지 못한다.
        if json["type"] as? String == "continued-in" {
            endContinuedSession(sessionId)
            return
        }
        if let title = Self.sessionTitle(in: json) {
            if sessionStates[sessionId]?.title != title {
                sessionStates[sessionId]?.title = title
                syncStateIfSelected(sessionId)
                objectWillChange.send()
            }
            return
        }

        let isLoadingHistory = isLoadingHistoryBySession[sessionId] == true
        let lineDate = (json["timestamp"] as? String).flatMap { raw in
            Self.lineTimestampFormatters.lazy.compactMap { $0.date(from: raw) }.first
        } ?? (isLoadingHistory ? .distantPast : Date())
        let isStale = (!isLoadingHistory && Date().timeIntervalSince(lineDate) > staleLineAfter)
            || lineDate < (sessionStates[sessionId]?.lastUpdateTime ?? .distantPast)
        if isStale {
            // 재생된 히스토리는 미리보기를 갱신할 수 있지만 진행 중인 턴을 바꾸면 안 된다.
            if let message = json["message"] as? [String: Any], var sessionState = sessionStates[sessionId] {
                captureConversation(from: message, injected: Self.isInjected(json), into: &sessionState)
                sessionStates[sessionId] = sessionState
                syncStateIfSelected(sessionId)
                objectWillChange.send()
            }
            return
        }

        if let message = json["message"] as? [String: Any],
           SessionHiding.revealsHidden(role: message["role"] as? String, contentIsText: message["content"] is String,
                                       isPrompt: (message["content"] as? String).flatMap(displayableUserPrompt) != nil,
                                       hiddenAt: hiddenSessions[sessionId], lineDate: lineDate) {
            hiddenSessions[sessionId] = nil
        }
        // 결과가 나온 뒤 그 세션에 프롬프트를 입력했다: 결과를 본 것이다.
        if let message = json["message"] as? [String: Any],
           SessionHiding.revealsHidden(role: message["role"] as? String, contentIsText: message["content"] is String,
                                       isPrompt: (message["content"] as? String).flatMap(displayableUserPrompt) != nil,
                                       hiddenAt: unseenTurns[sessionId], lineDate: lineDate) {
            unseenTurns.seen(sessionId)
        }

        // 컴팩트됨(auto 또는 /compact): 컨텍스트는 남은 만큼이며, 다음 메시지의 usage가 더 말해 줄 때까지
        // 그렇다. 전에는 그때까지 막대가 옛 크기를 유지했고, 수동 /compact 뒤에는 사용자가 다음에 쓸 때까지
        // 였다(사용자, 2026-11-13).
        if json["type"] as? String == "system", json["subtype"] as? String == "compact_boundary",
           let post = (json["compactMetadata"] as? [String: Any])?["postTokens"] as? Int,
           var sessionState = sessionStates[sessionId] {
            sessionState.tokenUsage.inputTokens = post
            sessionState.tokenUsage.cacheReadInputTokens = 0
            sessionState.tokenUsage.cacheCreationInputTokens = 0
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
            return
        }

        // toolUseResult에서 중단 여부를 확인한다
        if let toolUseResult = json["toolUseResult"] {
            let resultStr = "\(toolUseResult)"
            if resultStr.contains("interrupted by user") || resultStr.contains("Request interrupted") {
                debugLog("[ClaudeCode] Detected user interruption in toolUseResult for session \(sessionId.prefix(8))...")
                if var sessionState = sessionStates[sessionId] {
                    sessionState.isThinking = false
                    sessionState.activeTools.removeAll()
                    sessionState.pendingInputRequests.removeAll()
                    sessionState.stagedWrapUp = nil
                    sessionState.turnStartTime = nil
                    sessionStates[sessionId] = sessionState
                    syncStateIfSelected(sessionId)
                }
                // 대기 중인 권한 확인을 모두 지운다
                updateSessionsNeedingPermission()
            }
        }

        if let entrypoint = json["entrypoint"] as? String, var sessionState = sessionStates[sessionId] {
            sessionState.entrypoint = ClaudeEntrypoint(raw: entrypoint, cwd: json["cwd"] as? String)
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            // 줄을 읽기 전에 끝났거나 이전 실행이 남긴 헤드리스 실행의 확인 안 한 턴은 지운다(숨어서 확인할 수 없다).
            if sessionState.entrypoint == .sdk, unseenTurns.contains(sessionId) { unseenTurns.seen(sessionId) }
        }

        // 세션이 작업하는 브랜치(워크트리 자신의 것, 또는 세션 도중 전환한 것). 바뀔 때만 쓴다:
        // 쓸 때마다 세션 상태가 다시 publish되기 때문이다.
        if json.keys.contains("gitBranch"), var sessionState = sessionStates[sessionId] {
            let branch = gitBranchName(json["gitBranch"] as? String)
            if sessionState.gitBranch != branch {
                sessionState.gitBranch = branch
                sessionStates[sessionId] = sessionState
                syncStateIfSelected(sessionId)
            }
        }

        // 턴이 아직 실행 중일 때 입력한 메시지는 user 줄이 아니라 queued_command attachment로 들어오며,
        // 그래도 상자에 대한 답이다.
        if json["type"] as? String == "attachment",
           let attachment = json["attachment"] as? [String: Any],
           attachment["type"] as? String == "queued_command",
           (attachment["origin"] as? [String: Any])?["kind"] as? String == "human",
           var sessionState = sessionStates[sessionId],
           sessionState.pendingInputRequests.contains(where: \.isWrapUp) || sessionState.stagedWrapUp != nil {
            sessionState.pendingInputRequests.removeAll { $0.isWrapUp }
            sessionState.stagedWrapUp = nil
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
        }

        // TaskCreate의 결과에는 이후 TaskUpdate가 가리키는 id가 들어 있다.
        if let task = (json["toolUseResult"] as? [String: Any])?["task"] as? [String: Any],
           let taskId = task["id"] as? String,
           let toolUseId = ((json["message"] as? [String: Any])?["content"] as? [[String: Any]])?
               .first(where: { $0["type"] as? String == "tool_result" })?["tool_use_id"] as? String,
           var sessionState = sessionStates[sessionId],
           let index = sessionState.todos.firstIndex(where: { $0.createdBy == toolUseId }) {
            sessionState.todos[index].taskId = taskId
            sessionStates[sessionId] = sessionState
        }

        if let message = json["message"] as? [String: Any] {
            parseMessageForSession(message, sessionId: sessionId, lineDate: lineDate,
                                   isMeta: json["isMeta"] as? Bool == true, injected: Self.isInjected(json))
        }
        trackBackgroundShells(json, sessionId: sessionId, lineDate: lineDate)
    }

    /// 대화 텍스트(사용자 프롬프트 + assistant 응답)를 세션 상태에 담는다. `injected`(Claude Code가 끼워 넣은 줄)는
    /// 대화에는 남기되 행 이름(`lastUserPrompt`)은 바꾸지 않는다.
    private func captureConversation(from message: [String: Any], injected: Bool = false,
                                     into sessionState: inout ClaudeCodeState) {
        let role = message["role"] as? String

        // 사용자 프롬프트: `content`가 평범한 String이다. tool result 피드백은 대신 배열로 오므로 자연히
        // 건너뛴다.
        if role == "user", let text = message["content"] as? String {
            if let prompt = displayableUserPrompt(text) {
                appendConversationMessage(ClaudeMessage(role: .user, text: prompt), into: &sessionState)
                if !injected { sessionState.lastUserPrompt = prompt }
            }
            return
        }

        // assistant 응답: 모든 "text" content 블록을 한 메시지로 합친다.
        if role == "assistant", let content = message["content"] as? [[String: Any]] {
            var parts: [String] = []
            for item in content {
                guard (item["type"] as? String) == "text",
                      let text = item["text"] as? String,
                      !text.contains("[Request interrupted") else { continue }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { parts.append(trimmed) }
            }
            let joined = parts.joined(separator: "\n")
            if !joined.isEmpty {
                appendConversationMessage(ClaudeMessage(role: .assistant, text: joined), into: &sessionState)
            }
        }
    }

    /// 정리된 사용자 프롬프트를 돌려주고, 보여선 안 되는 명령/시스템 래퍼면 nil.
    private func displayableUserPrompt(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("<") { return nil }          // system-reminder / 명령 태그
        if t.hasPrefix("Caveat:") { return nil }
        if t.contains("[Request interrupted") { return nil }
        return t
    }

    private func appendConversationMessage(_ message: ClaudeMessage, into sessionState: inout ClaudeCodeState) {
        // 연속된 동일 항목은 중복 제거(같은 role + text)
        if let last = sessionState.recentMessages.last,
           last.role == message.role, last.text == message.text {
            return
        }
        sessionState.recentMessages.append(message)
        let maxMessages = 30
        if sessionState.recentMessages.count > maxMessages {
            sessionState.recentMessages.removeFirst(sessionState.recentMessages.count - maxMessages)
        }
    }

    private func parseMessageForSession(_ message: [String: Any], sessionId: String, lineDate: Date? = nil,
                                        isMeta: Bool = false, injected: Bool = false) {
        guard var sessionState = sessionStates[sessionId] else { return }

        // "<synthetic>" 은 Claude Code 자신의 메시지(API 오류)다: 세션의 진짜 모델을 지킨다. 그 모델이 세션 줄에
        // 이름을 보여 주고 컨텍스트 창을 찾는다(업스트림 b76fb09).
        if let model = message["model"] as? String, !model.hasPrefix("<") {
            sessionState.model = model
        }

        if let role = message["role"] as? String {
            if role == "user" || role == "assistant" {
                sessionState.pendingInputRequests.removeAll { $0.id == "notification" }
                // 활동은 줄 자신의 시각으로 날짜가 매겨지므로, 재생된 옛 줄이 idle 타임아웃을 늘릴 수 없고 턴을
                // 시작하지도 않는다.
                sessionState.lastUpdateTime = lineDate ?? Date()
                sessionState.isThinking = true
                if sessionState.turnStartTime == nil { sessionState.turnStartTime = lineDate ?? Date() }
            }
        }

        if let content = message["content"] as? [[String: Any]] {
            for item in content {
                if let type = item["type"] as? String {
                    switch type {
                    case "thinking":
                        sessionState.isThinking = true

                    case "text":
                        // text와 thinking은 tool result 뒤에도 이어질 수 있다.
                        // 중단 메시지를 확인한다
                        if let text = item["text"] as? String,
                           text.contains("[Request interrupted by user") {
                            debugLog("[ClaudeCode] Detected user interruption for session \(sessionId.prefix(8))...")
                            sessionState.isThinking = false
                            sessionState.activeTools.removeAll()
                            sessionState.pendingInputRequests.removeAll()
                            sessionState.stagedWrapUp = nil
                            sessionState.turnStartTime = nil
                        }

                    case "tool_use":
                        // tool use는 thinking이 끝나고 이제 행동한다는 뜻이다
                        sessionState.isThinking = false

                        if let toolId = item["id"] as? String,
                           let toolName = item["name"] as? String {
                            if toolName == questionToolName,
                               completedQuestionHookIDs[sessionId]?.contains(toolId) == true { continue }

                            var toolDescription: String?

                            if let input = item["input"] as? [String: Any] {
                                toolDescription = input["description"] as? String
                            }

                            // TodoWrite는 목록 전체를 보내고, TaskCreate와 TaskUpdate는 작업 하나를 바꾼다.
                            if let input = item["input"] as? [String: Any] {
                                applyTodoTool(toolName, toolId: toolId, input: input, to: &sessionState)
                            }

                            var tool = ClaudeToolExecution(
                                id: toolId,
                                toolName: toolName,
                                argument: ClaudeToolExecution.argument(from: item["input"]),
                                // 줄 자신의 시각: 빠른 Bash의 tool_use와 result는 한 번의 읽기에 함께 오는 일이 많다.
                                startTime: lineDate ?? Date()
                            )
                            tool.description = toolDescription
                            tool.change = ToolChange.claude(toolName: toolName, input: item["input"])

                            // 턴이 끝날 때부터 사용자의 다음 메시지까지 표시한다. 히스토리에서 불러온 경우도
                            // 마찬가지다.
                            if toolName == wrapUpToolName {
                                // 더 새로운 상자는 질문이 없더라도 더 오래된 상자를 물러나게 한다.
                                sessionState.pendingInputRequests.removeAll { $0.isWrapUp && $0.id != toolId }
                                sessionState.stagedWrapUp = nil
                                if !dismissedInputRequestIDs.contains(toolId),
                                   !sessionState.pendingInputRequests.contains(where: { $0.id == toolId }) {
                                    sessionState.stagedWrapUp = ClaudeInputRequest.wrapUp(id: toolId, input: item["input"])
                                }
                            }

                            if !sessionState.activeTools.contains(where: { $0.id == toolId }) {
                                debugLog("[ClaudeCode] Tool started: \(toolName) (id: \(toolId.prefix(8))...) desc: \(toolDescription ?? "-")")
                                sessionState.activeTools.append(tool)
                                if toolName == questionToolName, !dismissedInputRequestIDs.contains(toolId) {
                                    sessionState.pendingInputRequests.append(ClaudeInputRequest(id: toolId, input: item["input"]))
                                }
                            }
                        }
                    default:
                        break
                    }
                }
            }
        }

        // 토큰 추적을 위한 usage 파싱
        if let usage = message["usage"] as? [String: Any] {
            sessionState.tokenUsage.inputTokens = usage["input_tokens"] as? Int ?? sessionState.tokenUsage.inputTokens
            sessionState.tokenUsage.cacheReadInputTokens = usage["cache_read_input_tokens"] as? Int ?? sessionState.tokenUsage.cacheReadInputTokens
            sessionState.tokenUsage.cacheCreationInputTokens = usage["cache_creation_input_tokens"] as? Int ?? sessionState.tokenUsage.cacheCreationInputTokens
        }

        // 사용자가 썼다(또는 상자 버튼을 눌러 그 메시지가 전송됐다): 상자는 답해졌다.
        if message["role"] as? String == "user", !isMeta,
           message["content"] is String
            || (message["content"] as? [[String: Any]])?.contains(where: { $0["type"] as? String == "text" }) == true {
            sessionState.pendingInputRequests.removeAll { $0.isWrapUp }
            sessionState.stagedWrapUp = nil
        }

        if let role = message["role"] as? String, role == "user",
           let content = message["content"] as? [[String: Any]] {
            for item in content {
                if let type = item["type"] as? String, type == "tool_result",
                   let toolUseId = item["tool_use_id"] as? String {
                    sessionState.pendingInputRequests.removeAll { $0.id == toolUseId && !$0.isWrapUp }
                    clearPermissionCheckForSession(sessionId: sessionId)
                    // dict에서 다시 동기화한다: 여기서 `sessionState`는 이 함수 맨 위에서 가져온 로컬 복사본이라, 위의 쓰기
                    // (clearPermissionCheckForSession 안)가 보이지 않는다. 이게 없으면 이 함수 끝의
                    // `sessionStates[sessionId] = sessionState` 맹목 쓰기가, 리셋된 직후의 낡은(여전히 "true"인) 권한
                    // 필드를 가진 이 복사본으로 지움을 덮어쓴다.
                    if let refreshed = sessionStates[sessionId] {
                        sessionState.needsPermission = refreshed.needsPermission
                    }

                    // 도구를 그냥 제거하지 않고 recentTools로 옮긴다
                    if let index = sessionState.activeTools.firstIndex(where: { $0.id == toolUseId }) {
                        var tool = sessionState.activeTools.remove(at: index)
                        tool.endTime = max(lineDate ?? Date(), tool.startTime)
                        debugLog("[ClaudeCode] Tool completed: \(tool.toolName) (id: \(toolUseId.prefix(8))...)")
                        sessionState.recentTools.insert(tool, at: 0)
                        if sessionState.recentTools.count > 10 {
                            sessionState.recentTools.removeLast()
                        }
                    }

                    sessionState.isThinking = true
                }
            }
        }

        // 마무리 메시지는 여러 줄(thinking, server tools, text)로 쓰이며 각 줄이 이미 end_turn을 달고 있고,
        // 몇 초 또는 몇 분 간격이다. 그 text 줄이 끝이다. thinking 줄에서 턴을 끝내면 wing이 접히고, text 줄의
        // Done이 표면을 시간 표시 없이 전체 크기로 다시 던져 올렸다(사용자, 2026-11-13: 트레이스에서 7초 간격).
        let content = message["content"] as? [[String: Any]] ?? []
        let hasAnswerText = content.contains { $0["type"] as? String == "text" }

        // 터미널 stop reason은 thinking과 턴 마커를 권위 있게 지우며, 위의 role/content 분기에서 일어난
        // 재활성화를 덮어쓴다.
        if let stopReason = message["stop_reason"] as? String,
           ["end_turn", "stop_sequence", "max_tokens"].contains(stopReason),
           stopReason != "end_turn" || hasAnswerText {
            sessionState.isThinking = false
            let turnStart = sessionState.turnStartTime
            sessionState.turnStartTime = nil
            // 마무리 메시지가 나왔다: 앱이 이제 다음 단계 상자를 그리고, notch도 그렇게 한다. 상자의 버튼을 켜 주는
            // 훅을 잠깐 기다리는 경우는 예외다.
            if hasAnswerText, sessionState.stagedWrapUp != nil,
               isLoadingHistoryBySession[sessionId] == true || !holdsWrapUpForStopHook(sessionId) {
                sessionState.showStagedWrapUp()
            }
            if stopReason == "end_turn", hasAnswerText,
               isLoadingHistoryBySession[sessionId] != true,
               let messageId = message["id"] as? String,
               completedTurnMessageIDs[sessionId] != messageId {
                completedTurnMessageIDs[sessionId] = messageId
                let answer = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                let turn = CompletedTurn(sessionId: sessionId, answer: answer.joined(separator: "\n"),
                                         elapsed: turnStart.map { Date().timeIntervalSince($0) })
                // 서브에이전트가 아직 작업 중이면 이것은 끝이 아니다: 세션은 계속 working이고 그 결과 뒤에 이어지는
                // 턴이 Done을 말한다. 프로세스가 실제로 멈췄을 수 있으니(중단된 서브에이전트도 끝나지 않은 것으로
                // 보인다) 턴은 버리지 않고 보류하며, `refreshSubagents`가 정리한다.
                sessionState.subagents = sessionJSONLPaths[sessionId]
                    .map { subagents(inTranscriptAt: $0, waitingOn: sessionState.activeTools) } ?? []
                // 백그라운드 셸도 정해진 시간 안에서 같은 식으로 붙잡는다(`refreshBackgroundShells`).
                let shellsHold = sessionState.waitOnShells(at: Date())
                if sessionState.subagents.isEmpty, !shellsHold {
                    heldCompletions[sessionId] = nil
                    lastCompletedTurn = turn
                } else {
                    heldCompletions[sessionId] = turn
                }
            } else if stopReason == "end_turn", hasAnswerText, isLoadingHistoryBySession[sessionId] == true {
                // 재시작 뒤 다시 읽었다: 기다림이 돌아오고 시계는 그 줄부터 잰다(다시 읽은 턴의 Done은 발표하지 않는다.
                // 다음 턴이 말한다).
                _ = sessionState.waitOnShells(at: lineDate ?? Date())
            }
        }

        // 대화 텍스트(사용자 프롬프트 + assistant 응답)를 담는다
        captureConversation(from: message, injected: injected, into: &sessionState)

        sessionStates[sessionId] = sessionState
        syncStateIfSelected(sessionId)

        objectWillChange.send()
    }

    /// Current Tasks 카드의 목록. Claude Code는 예전엔 TodoWrite로 통째로 다시 썼는데, 지금은 TaskCreate마다
    /// 작업 하나를 만들고 TaskUpdate(상태, 또는 "deleted")로 옮긴다.
    private func applyTodoTool(_ toolName: String, toolId: String, input: [String: Any],
                               to sessionState: inout ClaudeCodeState) {
        switch toolName {
        case "TodoWrite":
            guard let todos = input["todos"] as? [[String: Any]] else { return }
            sessionState.todos = todos.compactMap { todo in
                guard let content = todo["content"] as? String else { return nil }
                return ClaudeTodoItem(content: content,
                                      status: ClaudeTodoItem.TodoStatus(rawValue: todo["status"] as? String ?? "") ?? .pending)
            }
        case "TaskCreate":
            guard let subject = input["subject"] as? String,
                  !sessionState.todos.contains(where: { $0.createdBy == toolId }) else { return }
            sessionState.todos.append(ClaudeTodoItem(content: subject, status: .pending, createdBy: toolId))
        case "TaskUpdate":
            guard let taskId = input["taskId"] as? String,
                  let index = sessionState.todos.firstIndex(where: { $0.taskId == taskId }) else { return }
            if input["status"] as? String == "deleted" {
                sessionState.todos.remove(at: index)
                return
            }
            if let status = (input["status"] as? String).flatMap(ClaudeTodoItem.TodoStatus.init(rawValue:)) {
                sessionState.todos[index].status = status
            }
            if let subject = input["subject"] as? String {
                sessionState.todos[index].content = subject
            }
        case "mcp__ccd_turn__update_plan":
            // Claude 앱의 플랜(그 세션은 위 둘 다 쓰지 않는다, 2026-11-11): "items"는 TodoWrite처럼 다시 쓴다.
            // "done"과 "start"는 1부터 시작하는 단계 번호다. "advance"는 진행 중인 단계를 끝내고 다음을
            // 시작한다.
            if let items = input["items"] as? [[String: Any]] {
                sessionState.todos = items.compactMap { item in
                    guard let content = item["content"] as? String else { return nil }
                    return ClaudeTodoItem(content: content,
                                          status: ClaudeTodoItem.TodoStatus(rawValue: item["status"] as? String ?? "") ?? .pending)
                }
                return
            }
            if input["advance"] as? Bool == true {
                if let current = sessionState.todos.firstIndex(where: { $0.status == .inProgress }) {
                    sessionState.todos[current].status = .completed
                }
                if let next = sessionState.todos.firstIndex(where: { $0.status == .pending }) {
                    sessionState.todos[next].status = .inProgress
                }
                return
            }
            for step in input["done"] as? [Int] ?? [] where sessionState.todos.indices.contains(step - 1) {
                sessionState.todos[step - 1].status = .completed
            }
            if let step = input["start"] as? Int, sessionState.todos.indices.contains(step - 1) {
                sessionState.todos[step - 1].status = .inProgress
            }
        default:
            break
        }
    }

    /// notch가 끝을 볼 수 없는 도구 승인에 대한 NEEDS YOU 카드의 X.
    func dismissPermission(sessionId: String) {
        clearPermissionCheckForSession(sessionId: sessionId)
    }

    private func clearPermissionCheckForSession(sessionId: String) {
        if var sessionState = sessionStates[sessionId], sessionState.needsPermission {
            sessionState.needsPermission = false
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
        }
        updateSessionsNeedingPermission()
    }

    /// 질문 훅은 Claude가 지연된 transcript를 쓰기 전에 본문을 싣는다.
    func handleLocalQuestionHook(json: [String: Any]) {
        guard sessionScanTimer != nil,
              json["tool_name"] as? String == questionToolName,
              let event = json["hook_event_name"] as? String,
              ["PreToolUse", "PostToolUse", "PostToolUseFailure"].contains(event),
              let toolId = json["tool_use_id"] as? String,
              let transcriptPath = json["transcript_path"] as? String else { return }

        // 첫 질문이 새 세션의 디렉터리 watcher보다 앞설 수 있다.
        if !sessionJSONLPaths.values.contains(transcriptPath) { scanForSessions() }
        guard let sessionId = sessionJSONLPaths.first(where: { $0.value == transcriptPath })?.key else { return }
        readNewSessionDataForSession(sessionId: sessionId)

        if event == "PreToolUse" {
            guard completedQuestionHookIDs[sessionId]?.contains(toolId) != true else { return }
            clearPermissionCheckForSession(sessionId: sessionId)
            parseMessageForSession(["role": "assistant", "content": [[
                "type": "tool_use", "id": toolId, "name": questionToolName,
                "input": json["tool_input"] ?? [:]
            ]]], sessionId: sessionId)
        } else {
            completedQuestionHookIDs[sessionId, default: []].insert(toolId)
            parseMessageForSession(["role": "user", "content": [[
                "type": "tool_result", "tool_use_id": toolId
            ]]], sessionId: sessionId)
        }
        updateSessionsNeedingPermission()
        resetIdleTimer()
    }

    /// Claude Code가 POST한 `Notification` 훅 이벤트를 처리한다(`ClaudeNotificationHooks`가 훅을
    /// `~/.claude/settings.json`에 넣는다). Claude가 사용자를 기다린다는 결정적 신호이며, tool_use/tool_result
    /// 타이밍으로 추론하는 불안정한 대체 휴리스틱을 대신한다.
    func handleNotificationHook(transcriptPath: String, notificationType: String) {
        debugLog("[ClaudeCode] [\(Date())] Notification hook received: \(notificationType) for \(transcriptPath)")
        // `idle_prompt`는 의도적으로 여기 없다: Claude Code는 프롬프트가 임계값을 넘어 놀았다는 이유만으로
        // 이를 낸다("Claude is waiting for your input"). 그래서 사용자가 아직 답하지 않은 끝난 세션이 모두
        // 권한 요청처럼 잘못 켜지고 notch 드롭다운이 튀어나온다.
        guard Self.attentionNotificationTypes.contains(notificationType) else { return }
        catchUp(transcript: transcriptPath)
        guard let sessionId = sessionJSONLPaths.first(where: { $0.value == transcriptPath })?.key,
              var sessionState = sessionStates[sessionId] else {
            debugLog("[ClaudeCode] Notification hook: no matching watched session for \(transcriptPath)")
            return
        }

        guard !sessionState.isAwaitingInput else { return }

        if notificationType != "permission_prompt" {
            let id = sessionState.activeTools.first?.id ?? "notification"
            sessionState.pendingInputRequests.append(ClaudeInputRequest(id: id, input: nil))
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
            return
        }

        debugLog("[ClaudeCode] [\(Date())] Notification hook: session \(sessionId.prefix(8))... needs permission (\(notificationType))")
        sessionState.needsPermission = true
        sessionStates[sessionId] = sessionState
        syncStateIfSelected(sessionId)
        updateSessionsNeedingPermission()
        objectWillChange.send()
    }

    private static let attentionNotificationTypes: Set<String> = [
        "permission_prompt",       // 도구 권한 대화상자
        "elicitation_dialog",      // MCP elicitation 대화상자("Claude Code needs your input")
        "elicitation_url_dialog",
        "agent_needs_input"        // 입력에 막힌 백그라운드 에이전트
    ]

    // MARK: - 종료된 세션

    /// transcript는 그렇다고 말하지 않았지만 턴이 끝난 로컬 세션의 working/waiting 상태를 지운다: Claude Code가
    /// 스스로 idle이라고 보고하거나(API 오류로 끝난 턴, 예컨대 오프라인일 때는 줄을 쓰지 않는다), 프로세스가
    /// 종료됐다(도구나 질문 도중에 닫힌 transcript는 tool_result를 받지 못한다). 도구와 질문은 침묵
    /// 타임아웃에서 제외되고, 일반 턴도 그러지 않으면 5분 내내 working으로 읽힌다.
    private func clearEndedSessions() {
        catchUpAll()
        let now = Date()
        let candidates = sessionStates.compactMap { id, state -> (id: String, conversationId: String)? in
            guard state.isActive || state.needsPermission || state.isAwaitingInput,
                  now.timeIntervalSince(state.lastUpdateTime ?? .distantPast) > idleStatusGrace,
                  let path = sessionJSONLPaths[id] else { return nil }
            return (id, URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
        }
        guard !candidates.isEmpty, let live = liveSessionRecords() else { return }
        seenLiveConversationIds.formUnion(live.keys)

        var changed = false
        for candidate in candidates {
            guard var state = sessionStates[candidate.id] else { continue }
            let lastActivity = state.lastUpdateTime ?? .distantPast
            if let record = live[candidate.conversationId] {
                // Busy(실행 중 또는 재시도 중)와 waiting(권한 프롬프트나 질문이 열려 있음)은 실제 상태다.
                // 우리의 마지막 활동 이후에 들어간 idle 상태만 이를 끝낸다.
                guard record.isIdle, let changedAt = record.statusChangedAt,
                      changedAt >= lastActivity.addingTimeInterval(-1) else { continue }
                // 끝난 턴이 백그라운드 셸을 기다리는 동안의 `shell`: 그 기다림은 `refreshBackgroundShells`가 끝낸다.
                if record.waitsOnShells, state.shellWaitSince != nil { continue }
                // 메시지에 끝을 표시할 텍스트가 없었더라도 턴은 끝났다.
                if state.stagedWrapUp != nil {
                    state.showStagedWrapUp()
                    sessionStates[candidate.id] = state
                    syncStateIfSelected(candidate.id)
                    changed = true
                }
                // Idle은 세션이 다음 단계 상자를 기다리는 바로 그 상태다: 지울 것이 없다.
                if !state.isActive, !state.needsPermission,
                   state.pendingInputRequests.allSatisfy(\.isWrapUp) { continue }
                debugLog("[ClaudeCode] Session \(candidate.conversationId.prefix(8))... reports idle; clearing its working state")
            } else {
                // 레코드가 없다는 것은 등록하는 것으로 알려진 세션의 종료만 증명한다: 전에 살아 있는 것을 본 세션
                // (/clear나 /resume으로 프로세스가 새 id로 옮겨 간 경우도 포함) 또는 CLI 세션. 다른 호스트는
                // 아예 등록하지 않을 수 있다.
                guard now.timeIntervalSince(lastActivity) > endedSessionGrace,
                      seenLiveConversationIds.contains(candidate.conversationId) || state.entrypoint == .terminal
                else { continue }
                debugLog("[ClaudeCode] Session \(candidate.conversationId.prefix(8))... has no live process; clearing its working state")
            }
            state.activeTools.removeAll()
            // idle이거나 종료된 프로세스는 서브에이전트를 돌리지 않는다.
            state.subagents.removeAll()
            // 다음 단계 상자는 idle보다 오래 살고, 종료만 이를 버린다.
            let exited = live[candidate.conversationId] == nil
            state.pendingInputRequests.removeAll { exited || !$0.isWrapUp }
            if exited {
                state.stagedWrapUp = nil
                state.backgroundShells.removeAll()
                state.shellWaitSince = nil
            }
            state.isThinking = false
            state.turnStartTime = nil
            state.needsPermission = false
            sessionStates[candidate.id] = state
            syncStateIfSelected(candidate.id)
            changed = true
        }
        if changed { updateSessionsNeedingPermission() }
    }

    /// "continued-in"으로 닫힌 transcript의 세션을 끝내고 목록에서 뺀다: 그 작업은 이제 이어진 세션으로
    /// 보인다.
    private func endContinuedSession(_ sessionId: String) {
        guard var state = sessionStates[sessionId] else { return }
        state.isThinking = false
        state.turnStartTime = nil
        state.activeTools.removeAll()
        state.subagents.removeAll()
        state.backgroundShells.removeAll()
        state.shellWaitSince = nil
        state.pendingInputRequests.removeAll()
        state.stagedWrapUp = nil
        state.needsPermission = false
        sessionStates[sessionId] = state
        heldCompletions[sessionId] = nil
        if let path = sessionJSONLPaths[sessionId] {
            continuedTranscripts[path] = (try? URL(fileURLWithPath: path)
                .resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
        }
        syncStateIfSelected(sessionId)
        updateSessionsNeedingPermission()
        objectWillChange.send()
    }

    /// 레지스트리 레코드가 설명하는 실행 중인 Claude Code 프로세스.
    private struct LiveSessionRecord {
        /// 세션 자체를 쥐고 있는 프로세스(백그라운드 작업이면 그 작업). "세션 종료"가 이것에 신호를 보낸다(백그라운드 작업이면 `claude stop`이 실패했을 때).
        let pid: Int
        /// 기록된 그대로의 레코드 `entrypoint`("cli", "orca", "claude-desktop", ...).
        let rawEntrypoint: String?
        /// 세션을 보여 주는 터미널의 프로세스: 자기 자신, 또는 백그라운드 작업이면 그것을 보류시키고
        /// 계속 붙어 있는 터미널 프로세스.
        var terminalPid: Int
        /// 턴을 실행하지 않음: `idle`, 또는 `shell`(사용자의 `!` 명령이 도는 동안의 idle).
        /// 나머지는 `busy`(실행 중, API 재시도 포함)와 `waiting`(프롬프트가 열려 있음)이다.
        let isIdle: Bool
        let statusChangedAt: Date?
        /// 프로세스가 도는 곳, transcript 줄의 `entrypoint` 값으로 표현. 인식되지 않으면 nil.
        let entrypoint: ClaudeEntrypoint?
        /// 그 앱이 프로세스를 시작했을 때 Claude 데스크톱 앱이 이 세션에 쓰는 id.
        let hostSessionId: String?
        /// 백그라운드 세션(`claude --bg`)의 작업 id. 일반 세션에는 없다.
        let jobId: String?
        /// 상태가 `shell`: 백그라운드 셸만 도는 동안도 이렇다. 끝난 턴이 셸을 기다리는 중이면 끝으로 읽지 않는다.
        var waitsOnShells: Bool = false
    }

    /// 실행 중인 Claude Code 프로세스가 쥐고 있는 대화 id, Claude Code 자신의 레지스트리
    /// (`~/.claude/sessions/<pid>.json`, /clear와 /resume 때와 턴 상태가 바뀔 때마다 다시 쓰임)에서.
    /// 레지스트리가 없거나 살아 있는 프로세스의 레코드를 읽을 수 없으면 nil,
    /// 실행 중인 Claude Code 프로세스가 없으면 비어 있다.
    private func liveSessionRecords() -> [String: LiveSessionRecord]? {
        let registryDir = claudeDir.appendingPathComponent("sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(at: registryDir, includingPropertiesForKeys: nil) else {
            return nil
        }
        var live: [String: LiveSessionRecord] = [:]
        // 백그라운드로 보낸 세션은 터미널이 없는 프로세스에서 작업(`jobId`)으로 돈다.
        // 그것이 나온 터미널 프로세스는 `parkedJobId`를 갖고 있다.
        var jobs: [String: String] = [:]
        var parkedBy: [String: Int] = [:]
        for file in files where file.pathExtension == "json" {
            guard let filePid = Int(file.deletingPathExtension().lastPathComponent) else { continue }
            guard let data = try? Data(contentsOf: file),
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = record["pid"] as? Int else {
                // 다시 쓰이는 도중에 걸린 살아 있는 프로세스의 레코드는 사라진 세션처럼 읽힌다: 다음 스캔에서 판단한다.
                // 죽은 프로세스의 깨진 잔재는 절대 낫지 않는다: 건너뛴다.
                if isProcessRunning(pid: filePid) { return nil }
                continue
            }
            guard let conversationId = record["sessionId"] as? String, isProcessRunning(pid: pid) else { continue }
            if let job = record["jobId"] as? String { jobs[conversationId] = job }
            if let job = record["parkedJobId"] as? String { parkedBy[job] = pid }
            let status = record["status"] as? String
            let entrypoint = (record["entrypoint"] as? String).map(ClaudeEntrypoint.init(raw:))
            live[conversationId] = LiveSessionRecord(
                pid: pid,
                rawEntrypoint: record["entrypoint"] as? String,
                terminalPid: pid,
                isIdle: status == "idle" || status == "shell",
                statusChangedAt: (record["statusUpdatedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) },
                entrypoint: entrypoint == .unknown ? nil : entrypoint,
                hostSessionId: record["hostSessionId"] as? String,
                jobId: record["jobId"] as? String,
                waitsOnShells: status == "shell"
            )
        }
        for (conversationId, job) in jobs {
            if let terminal = parkedBy[job] { live[conversationId]?.terminalPid = terminal }
        }
        return live
    }

    // MARK: - 원격(SSH) 세션

    /// 각 세션의 실제 컨텍스트 윈도우, 상태 줄(`StatuslineBridge`)에서.
    @Published private(set) var contextWindowSizes: [String: Int] = [:]

    func receiveStatusline(sessionId: String, contextWindowSize: Int, model: String?) {
        if let model {
            let key = Self.baseModel(model)
            if Self.windowByModel[key] != contextWindowSize {
                var known = Self.windowByModel
                known[key] = contextWindowSize
                UserDefaults.standard.set(known, forKey: Self.windowByModelKey)
            }
        }
        guard contextWindowSizes[sessionId] != contextWindowSize else { return }
        contextWindowSizes[sessionId] = contextWindowSize
    }

    /// 세션을 재는 기준 컨텍스트 윈도우: 자기 상태 줄의 값, 없으면 그 모델에 대해 상태 줄이 마지막으로 보고한
    /// 값(실행 간에 유지된다. Claude 앱은 상태 줄을 돌리지 않고, 재실행하면 모든 세션의 것을 잊었다), 그것도
    /// 없으면 usage가 넘기 전까지 200k. 추측만으로는 대부분의 세션을 잘못 읽었다(사용자, 2026-11-13).
    func contextWindow(for sessionId: String, used: Int) -> Int {
        if let size = contextWindowSizes[sessionId] { return size }
        if let model = sessionStates[sessionId]?.model, !model.isEmpty,
           let size = Self.windowByModel[Self.baseModel(model)], size >= used { return size }
        return used > 200_000 ? 1_000_000 : 200_000
    }

    /// 세션의 마지막 메시지가 윈도우를 얼마나 썼는지(컨텍스트 막대의 수치).
    func contextUse(for sessionId: String) -> (used: Int, limit: Int)? {
        guard let usage = sessionStates[sessionId]?.tokenUsage else { return nil }
        // Claude Code 자신의 used_percentage가 쓰는 것과 같은, 입력만의 합.
        let used = usage.inputTokens + usage.cacheCreationInputTokens + usage.cacheReadInputTokens
        guard used > 0 else { return nil }
        // 모델 창 전체가 아니라 자동 압축 창 기준이다(업스트림 7304741). 그것을 넘었으면 이 앱이 못 읽는 창으로 도는
        // 세션이다(CLAUDE_CODE_AUTO_COMPACT_WINDOW, 프로젝트 설정): 그때는 모델 창 전체.
        let window = contextWindow(for: sessionId, used: used)
        let compact = ClaudeAutoCompact.window(model: sessionStates[sessionId]?.model, contextWindow: window)
        return (used, used > compact ? window : compact)
    }

    private static let windowByModelKey = "claudeContextWindowByModel"
    private static var windowByModel: [String: Int] {
        UserDefaults.standard.dictionary(forKey: windowByModelKey) as? [String: Int] ?? [:]
    }

    /// "claude-opus-5-5[1m]"과 transcript의 "claude-opus-5-5"는 여기서 같은 모델이다.
    private static func baseModel(_ id: String) -> String {
        String(id.prefix { $0 != "[" }).lowercased()
    }

    /// 다음 단계 드롭다운과 NEEDS YOU 카드의 X. 요청이 답보다 오래 살 수 있다: 데스크톱 앱은 SSH 세션의
    /// transcript를 턴이 끝날 때만 여기로 복사하므로 답이 몇 분 늦게 나타나고, 놓친 tool_result는 질문을
    /// 영영 띄워 둔다.
    func dismissInputRequest(id: String) {
        dismissedInputRequestIDs.insert(id)
        for (sessionId, var sessionState) in sessionStates
        where sessionState.pendingInputRequests.contains(where: { $0.id == id }) {
            sessionState.pendingInputRequests.removeAll { $0.id == id }
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
        }
        objectWillChange.send()
    }

    /// SSH 호스트에서 그곳에 RemoteClaudeManager가 설치한 훅 스크립트로 전달된 Claude Code 훅 이벤트 하나를
    /// 적용한다. 원격 세션에는 tail할 JSONL이 없으므로 상태는 이 이벤트로만 구동된다:
    /// 프롬프트 → 도구 시작/끝 → 중지.
    func handleRemoteHook(host: String, json: [String: Any]) {
        guard sessionScanTimer != nil,
              let conversationId = json["session_id"] as? String,
              let event = json["hook_event_name"] as? String else { return }
        debugLog("[ClaudeCode] Remote \(host) \(event) \(json["tool_name"] as? String ?? "") \(json["notification_type"] as? String ?? "") interrupt=\(json["is_interrupt"] as? Bool == true)")

        if event == "SessionEnd" {
            if let session = remoteSessions.removeValue(forKey: conversationId) {
                sessionStates.removeValue(forKey: session.id)
                scanForSessions()
                updateSessionsNeedingPermission()
            }
            return
        }

        // 대화로 키잉하므로 세션 안의 `cd`가 두 번째 행을 만들지 않는다.
        let session = remoteSessions[conversationId] ?? ClaudeSession(
            pid: 0,
            workspaceFolders: ["\(json["cwd"] as? String ?? "")#\(conversationId)"],
            ideName: "SSH \(host)",
            remoteHost: host
        )
        var sessionState = sessionStates[session.id] ?? ClaudeCodeState()
        sessionState.cwd = json["cwd"] as? String ?? sessionState.cwd
        sessionState.entrypoint = .ssh

        let now = Date()
        // 프롬프트 뒤의 어떤 이벤트든 사용자가 답했다는 뜻이다(거부된 권한은 PostToolUse를 절대 보내지 않으므로
        // 도구 자신의 종료를 기다릴 수 없다).
        if event != "Notification" {
            sessionState.pendingInputRequests.removeAll { $0.id == "notification" }
            sessionState.needsPermission = false
        }

        switch event {
        case "UserPromptSubmit":
            hiddenSessions[session.id] = nil
            unseenTurns.seen(session.id)
            sessionState.activeTools.removeAll()
            sessionState.pendingInputRequests.removeAll()
            sessionState.isThinking = true
            sessionState.turnStartTime = now
            if let prompt = json["prompt"] as? String, let text = displayableUserPrompt(prompt) {
                appendConversationMessage(ClaudeMessage(role: .user, text: text), into: &sessionState)
                sessionState.lastUserPrompt = text
            }
        case "PreToolUse":
            let toolName = json["tool_name"] as? String ?? "Tool"
            var tool = ClaudeToolExecution(
                id: json["tool_use_id"] as? String ?? UUID().uuidString,
                toolName: toolName,
                argument: ClaudeToolExecution.argument(from: json["tool_input"]),
                startTime: now
            )
            tool.description = (json["tool_input"] as? [String: Any])?["description"] as? String
            tool.change = ToolChange.claude(toolName: toolName, input: json["tool_input"])
            sessionState.activeTools.append(tool)
            sessionState.isThinking = false
            if sessionState.turnStartTime == nil { sessionState.turnStartTime = now }
            if toolName == questionToolName, !dismissedInputRequestIDs.contains(tool.id) {
                sessionState.pendingInputRequests.append(ClaudeInputRequest(id: tool.id, input: json["tool_input"]))
            }
        case "PostToolUse", "PostToolUseFailure":
            let toolId = json["tool_use_id"] as? String
            let toolName = json["tool_name"] as? String
            if let index = sessionState.activeTools.firstIndex(where: { toolId != nil ? $0.id == toolId : $0.toolName == toolName }) {
                var tool = sessionState.activeTools.remove(at: index)
                sessionState.pendingInputRequests.removeAll { $0.id == tool.id }
                tool.endTime = now
                sessionState.recentTools.insert(tool, at: 0)
                if sessionState.recentTools.count > 10 { sessionState.recentTools.removeLast() }
            }
            // 아직 "thinking"이 아니다: wing은 로컬 세션과 같게 끝난 도구를 몇 초 보여 주고 다음 도구가 그 자리를
            // 차지한다. 곧바로 thinking이라 하면 Bash 명령이 이어질 때 Bash ↔ Thinking이 깜박였다(사용자, 2026-11-12,
            // 원격 호스트). 턴은 여전히 working으로 친다(`turnStartTime`). 5초 동안 도구가 없으면 wing은 어차피
            // Thinking이라 한다.
            // Esc: 도구는 중단된 것으로 실패하고 턴은 거기서 끝나며, 이를 알려 줄 Stop은 오지 않는다.
            if event == "PostToolUseFailure", json["is_interrupt"] as? Bool == true {
                sessionState.activeTools.removeAll()
                sessionState.pendingInputRequests.removeAll()
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
            }
        case "Resumed":
            // 호스트의 레지스트리 레코드가 더는 `waiting`이라 하지 않는다(`handleRemoteRegistry`): 질문이나 승인에
            // 거기서 답했거나 Esc로 취소됐고, 어느 훅도 이를 보고하지 않는다. 곧바로 idle이면 취소이며 턴도 끝난 것이다.
            sessionState.pendingInputRequests.removeAll { !$0.isWrapUp }
            if json["idle"] as? Bool == true {
                sessionState.activeTools.removeAll()
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
            }
        case "Interrupted":
            // 호스트의 transcript에서 읽은 Esc(`handleRemoteTranscript`): 훅에는 이를 위한 이벤트가 없다.
            sessionState.activeTools.removeAll()
            sessionState.pendingInputRequests.removeAll()
            sessionState.isThinking = false
            sessionState.turnStartTime = nil
        case "Stop":
            sessionState.activeTools.removeAll()
            sessionState.pendingInputRequests.removeAll()
            sessionState.isThinking = false
            let turnStart = sessionState.turnStartTime
            sessionState.turnStartTime = nil
            // transcript 히스토리에서 다시 만든 턴(`handleRemoteTranscript`)은 이 Mac이 듣기 전에 끝났으므로
            // Done을 내지 않는다.
            if json["clangnotch_history"] as? Bool != true {
                lastCompletedTurn = CompletedTurn(sessionId: session.id, answer: json["last_assistant_message"] as? String ?? "",
                                                  elapsed: turnStart.map { now.timeIntervalSince($0) })
            }
        case "Notification":
            guard let type = json["notification_type"] as? String,
                  Self.attentionNotificationTypes.contains(type) else { return }
            if sessionState.isAwaitingInput { break }
            if type != "permission_prompt" {
                let id = sessionState.activeTools.first?.id ?? "notification"
                sessionState.pendingInputRequests.append(ClaudeInputRequest(id: id, input: nil))
                break
            }
            sessionState.needsPermission = true
        default:
            return
        }

        sessionState.lastUpdateTime = now
        remoteSessions[conversationId] = session
        sessionStates[session.id] = sessionState
        if !availableSessions.contains(session) { scanForSessions() }
        syncStateIfSelected(session.id)
        updateSessionsNeedingPermission()
        objectWillChange.send()
        resetIdleTimer()
    }

    /// 대화별로 마지막에 알린 end_turn 메시지와 이미 시작된 도구, 호스트의 transcript에서 읽은 것:
    /// 그 줄들이 둘 다 반복한다.
    private var remoteTranscriptTurns: [String: String] = [:]
    private var remoteTranscriptTools: [String: Set<String>] = [:]

    /// 훅을 받을 수 없는 SSH 호스트(Windows: `RemoteClaudeManager.read`)의 Claude Code transcript 새 줄을,
    /// `handleRemoteHook`을 구동하는 훅 이벤트로 바꾼다: 프롬프트, 각 도구의 시작과 끝, 중단, 턴의 끝.
    /// 훅만 말하는 것은 빠진다: 승인 프롬프트.
    /// `skew`는 이 Mac의 시계에서 호스트의 시계를 뺀 값이다. 2분보다 오래된 줄(재개된 대화의 재생, 오래된
    /// 꼬리)은 건너뛴다. `history` 줄, 즉 연결이 열릴 때 파일이 담고 있던 것은 세션이 어디까지 왔는지만
    /// 다시 만든다: 이 Mac이 듣기 전에 끝난 턴은 Done으로 알리지 않는다(Done 뒤 2분 안의 재실행이나
    /// 다시 연결이 Done을 한 번 더 띄웠다).
    func handleRemoteTranscript(host: String, file: String, lines: Data, skew: TimeInterval, history: Bool) {
        let fileConversation = file.hasSuffix(".jsonl") ? String(file.dropLast(6)) : file
        for line in lines.split(separator: 0x0A) {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  json["isSidechain"] as? Bool != true,
                  let type = json["type"] as? String, type == "user" || type == "assistant",
                  let message = json["message"] as? [String: Any],
                  let stamp = (json["timestamp"] as? String).flatMap({ raw in
                      Self.lineTimestampFormatters.lazy.compactMap { $0.date(from: raw) }.first
                  }),
                  Date().timeIntervalSince(stamp.addingTimeInterval(skew)) < 120 else { continue }
            let conversation = json["sessionId"] as? String ?? fileConversation
            // Windows 폴더(C:\Users\…): 슬래시로 바꿔 마지막 부분이 이름으로 읽히게 한다.
            let cwd = (json["cwd"] as? String ?? "").replacingOccurrences(of: "\\", with: "/")
            func send(_ event: String, _ fields: [String: Any] = [:]) {
                var hook = fields
                hook["session_id"] = conversation
                hook["cwd"] = cwd
                hook["hook_event_name"] = event
                // `handleRemoteHook`의 Stop에서 다시 읽는다.
                if history { hook["clangnotch_history"] = true }
                handleRemoteHook(host: host, json: hook)
            }
            let blocks = message["content"] as? [[String: Any]] ?? []
            let texts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                + [message["content"] as? String].compactMap { $0 }

            if type == "user" {
                guard json["isMeta"] as? Bool != true else { continue }
                let results = blocks.filter { $0["type"] as? String == "tool_result" }
                for result in results {
                    send("PostToolUse", ["tool_use_id": result["tool_use_id"] as? String ?? ""])
                }
                if texts.contains(where: { $0.contains("[Request interrupted") }) {
                    send("Interrupted")
                } else if results.isEmpty, let prompt = texts.first(where: { displayableUserPrompt($0) != nil }) {
                    remoteTranscriptTools[conversation] = nil
                    send("UserPromptSubmit", ["prompt": prompt])
                }
            } else {
                for block in blocks where block["type"] as? String == "tool_use" {
                    guard let id = block["id"] as? String,
                          remoteTranscriptTools[conversation, default: []].insert(id).inserted else { continue }
                    send("PreToolUse", ["tool_name": block["name"] as? String ?? "Tool", "tool_use_id": id,
                                        "tool_input": block["input"] ?? [String: Any]()])
                }
                if texts.contains(where: { $0.contains("[Request interrupted") }) {
                    send("Interrupted")
                } else if message["stop_reason"] as? String == "end_turn", !texts.isEmpty,
                          let id = message["id"] as? String, remoteTranscriptTurns[conversation] != id {
                    // 마무리 메시지는 모두 end_turn이라 하는 여러 줄로 온다. 그 text 줄이 끝이다.
                    remoteTranscriptTurns[conversation] = id
                    send("Stop", ["last_assistant_message": texts.joined(separator: "\n")])
                }
            }
        }
    }

    /// 읽는 호스트의 각 레지스트리 레코드가 마지막으로 말한 것: 그 대화와 기다리던 것(기다리지 않았으면 nil).
    /// 호스트와 파일 이름으로 키잉.
    private var remoteRegistry: [String: (conversation: String, waiting: String?)] = [:]

    /// SSH 호스트의 레지스트리 레코드(`~/.claude/sessions/<pid>.json`)로, 바뀔 때마다 통째로 전송된다. 읽는 호스트의
    /// follower와 훅을 쓰는 호스트의 터널이 보낸다. content가 nil이면 레코드가 사라진 것이고, 그 프로세스도
    /// 사라진 것이다. Claude Code는 질문(AskUserQuestion)이나 승인을 기다리는 도구를 답이 나온 뒤에야
    /// transcript에 쓰므로(Windows에서 확인, 2026-11-12: 질문이 몇 분 동안 열려 있었는데 파일의 프롬프트 뒤에는
    /// 아무것도 없었다), 레코드의 `status: waiting`이 그 유일한 징후다: `waitingFor`는 "input needed",
    /// "dialog open" 또는 승인을 가리키는 이름이다. 질문의 본문은 어디에서도 읽을 수 없다.
    func handleRemoteRegistry(host: String, file: String, content: Data?) {
        let key = host + "/" + file
        guard let content, let json = try? JSONSerialization.jsonObject(with: content) as? [String: Any],
              let conversation = json["sessionId"] as? String else {
            if content == nil, let last = remoteRegistry.removeValue(forKey: key) {
                handleRemoteHook(host: host, json: ["session_id": last.conversation, "hook_event_name": "SessionEnd"])
            }
            return
        }
        let waiting = json["status"] as? String == "waiting" ? json["waitingFor"] as? String ?? "" : nil
        let last = remoteRegistry[key]
        debugLog("[ClaudeCode] Remote registry \(key): \(json["status"] as? String ?? "?") waiting=\(waiting ?? "-") was=\(last?.waiting ?? "-")")
        remoteRegistry[key] = (conversation, waiting)
        guard last?.conversation != conversation || last?.waiting != waiting else { return }
        var hook: [String: Any] = [
            "session_id": conversation,
            "cwd": (json["cwd"] as? String ?? "").replacingOccurrences(of: "\\", with: "/"),
        ]
        if let waiting {
            let words = waiting.lowercased()
            let approval = words.contains("approv") || words.contains("permission") || words.contains("sandbox")
            hook["hook_event_name"] = "Notification"
            hook["notification_type"] = approval ? "permission_prompt" : "agent_needs_input"
        } else if last?.waiting != nil {
            hook["hook_event_name"] = "Resumed"
            // Waiting 뒤 중간 답 없이 idle: 프롬프트가 취소됐다(Esc).
            hook["idle"] = json["status"] as? String == "idle"
        } else {
            return
        }
        handleRemoteHook(host: host, json: hook)
    }

    /// `host`의 모든 세션을 버린다 — 그 터널이 닫힐 때 호출되며, 더는 이벤트(Stop도)가 올 수 없고
    /// 행이 영영 working으로 읽히기 때문이다.
    func removeRemoteSessions(host: String) {
        // 재연결은 모든 레지스트리 레코드를 다시 보낸다: 그것들이 말한 것은 처음부터 다시 시작한다.
        remoteRegistry = remoteRegistry.filter { !$0.key.hasPrefix(host + "/") }
        let dropped = remoteSessions.filter { $0.value.remoteHost == host }
        guard !dropped.isEmpty else { return }
        for (conversationId, session) in dropped {
            remoteSessions.removeValue(forKey: conversationId)
            sessionStates.removeValue(forKey: session.id)
            // 재연결은 transcript의 꼬리를 재생한다: 실행 중인 도구가 다시 보여야 한다.
            remoteTranscriptTools[conversationId] = nil
            remoteTranscriptTurns[conversationId] = nil
        }
        scanForSessions()
        updateSessionsNeedingPermission()
        objectWillChange.send()
    }

    private func updateSessionsNeedingPermission() {
        let needingPermission = availableSessions.filter { sessionStates[$0.id]?.needsPermission == true }
        if needingPermission != sessionsNeedingPermission { sessionsNeedingPermission = needingPermission }
    }

    /// transcript 의 실제 `cwd`. 찾은 것은 캐시하고, 앞부분에 아직 없으면 그때의 수정 시각을 적어 두어 파일이 바뀐
    /// 뒤에만 다시 읽는다(매 스캔이 아니라. 업스트림 a416cc5).
    private func cachedCwd(of file: URL, modified: Date) -> String? {
        if let cwd = cwdByFile[file.path] { return cwd }
        guard cwdMissByFile[file.path] != modified else { return nil }
        guard let cwd = Self.extractCwd(from: file) else {
            cwdMissByFile[file.path] = modified
            return nil
        }
        cwdByFile[file.path] = cwd
        cwdMissByFile[file.path] = nil
        return cwd
    }

    /// 세션 JSONL의 최상위 `cwd` 필드에서 실제 작업 디렉터리를 읽는다. `cwd`는 줄의 메시지 뒤에 오고 첫 메시지가 긴
    /// 붙여넣기나 그림일 수 있어, 나올 때까지 16 MB 안에서 찾는다. 못 찾으면 nil.
    nonisolated static func extractCwd(from jsonlFile: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: jsonlFile) else { return nil }
        defer { try? handle.close() }
        let marker = Data(#""cwd":""#.utf8)
        var head = Data()
        var searched = 0
        while head.count < 16 * 1024 * 1024, let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            head.append(chunk)
            guard let key = head.range(of: marker, in: searched..<head.count) else {
                searched = max(0, head.count - marker.count)
                continue
            }
            guard let end = head[key.upperBound...].firstIndex(of: UInt8(ascii: "\"")) else {
                searched = key.lowerBound
                continue
            }
            let path = String(decoding: head[key.upperBound..<end], as: UTF8.self)
            return path.isEmpty ? nil : path
        }
        return nil
    }

    /// 순위를 매기기 위한 마지막 활동 시각: 세션 자신의 JSONL의 mtime(터미널 세션) 또는 프로젝트의 가장 최근
    /// JSONL의 mtime(IDE lock). JSONL이 없으면(예: Claude 히스토리가 없는 IDE lock) `.distantPast`를 돌려주어
    /// 한정된 자리를 빈 에디터 창보다 실제 세션이 차지하게 한다.
    private func lastActivityDate(for session: ClaudeSession) -> Date {
        if session.remoteHost != nil { return sessionStates[session.id]?.lastUpdateTime ?? .distantPast }
        guard let key = session.projectKey else { return .distantPast }
        let dir = projectsDir.appendingPathComponent(key)
        guard let file = session.terminalSessionId.map({ dir.appendingPathComponent("\($0).jsonl") })
                ?? findActiveSessionFiles(in: dir).first,
              let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey]),
              let mod = values.contentModificationDate
        else { return .distantPast }
        let entry = lastEntryDate(of: file, modified: mod)
        // 방금 만들어져 아직 날짜가 없다: 생성 시각만큼 새롭다.
        if entry == .distantPast, let born = values.creationDate, born > Date().addingTimeInterval(-60) { return born }
        return entry
    }

    /// transcript가 마지막으로 실제 이벤트를 가진 시각: `timestamp`가 있는 가장 새 줄. mtime만으로는
    /// 거짓말이 된다 — 데스크톱 앱은 며칠째 idle인 세션에 시각 없는 장부 줄(`cost-state`, `last-prompt`,
    /// `bridge-session`, `tools-used`…)을 한꺼번에 여러 파일에 덧붙여 5분 동안 목록에 올렸다(2026-11-06).
    private func lastEntryDate(of file: URL, modified: Date) -> Date {
        if let cached = lastEntryByFile[file.path], cached.modified == modified { return cached.entry }
        let entry = Self.newestLineTimestamp(in: file) ?? .distantPast
        lastEntryByFile[file.path] = (modified, entry)
        return entry
    }

    /// `latestTitle(in:)`처럼 거꾸로 읽는다. 4 MB를 넘으면 포기한다.
    private static func newestLineTimestamp(in file: URL) -> Date? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let marker = Data(#""timestamp":""#.utf8)
        return handle.lastLine(limit: 4 * 1024 * 1024) { line in
            guard line.range(of: marker) != nil,
                  let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let raw = json["timestamp"] as? String else { return nil }
            return lineTimestampFormatters.lazy.compactMap { $0.date(from: raw) }.first
        }
    }

    /// 프로젝트 폴더와 그 transcript.
    struct ProjectFolder: Sendable {
        let dir: URL
        let transcripts: [Transcript]
    }

    /// 모든 프로젝트 폴더와 transcript: 스캔의 파일 시스템 부분, 메인 밖에서 돌려도 된다. 폴더인지는 목록과 같이
    /// 오고, 심볼릭 링크만 따로 본다(폴더마다 매 스캔 stat 하던 것이 낭비였다). 업스트림 227b1dd.
    nonisolated static func projectFolders(in projectsDir: URL) -> [ProjectFolder] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: projectsDir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return [] }
        return entries
            .filter { url in
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isDirectory == true { return true }
                guard values?.isSymbolicLink != false else { return false }
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
            .map { ProjectFolder(dir: $0, transcripts: transcripts(in: $0)) }
    }

    /// 스캔에 필요한 두 날짜를 가진 transcript.
    struct Transcript: Sendable {
        let url: URL
        /// ".jsonl" 을 뗀 파일 이름: 대화 id.
        let id: String
        let modified: Date
        let born: Date
    }

    /// 폴더의 transcript, 새것부터. 날짜는 목록과 같이 파일마다 한 번 읽는다: 정렬 비교 안에서 날짜를 읽고 파일마다
    /// 생성일을 또 읽던 것이 스캔의 대부분이었다(업스트림 a416cc5).
    nonisolated private static func transcripts(in projectDir: URL) -> [Transcript] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey]
        guard let allFiles = try? FileManager.default.contentsOfDirectory(
            at: projectDir, includingPropertiesForKeys: Array(keys)) else { return [] }
        return allFiles
            .compactMap { url -> Transcript? in
                // "<id>.jsonl", 서브에이전트의 "agent-…" 는 아니다.
                let name = url.lastPathComponent
                guard name.count > 6, name.hasSuffix(".jsonl"), !name.hasPrefix("agent-") else { return nil }
                let values = try? url.resourceValues(forKeys: keys)
                return Transcript(url: url, id: String(name.dropLast(6)),
                                  modified: values?.contentModificationDate ?? .distantPast,
                                  born: values?.creationDate ?? .distantPast)
            }
            .sorted { $0.modified > $1.modified }
    }

    private func findActiveSessionFiles(in projectDir: URL) -> [URL] {
        Self.transcripts(in: projectDir).map(\.url)
    }
}

// MARK: - 데모

extension ClaudeCodeManager {
    /// `--demo`: 모든 세션이 transcript 대신 `DemoDriver`에서 온다.
    func demoApply(sessions: [ClaudeSession], states: [String: ClaudeCodeState]) {
        availableSessions = sessions
        sessionStates = states
        selectedSession = sessions.first
        state = sessions.first.flatMap { states[$0.id] } ?? ClaudeCodeState()
    }

    func demoComplete(_ turn: CompletedTurn) {
        lastCompletedTurn = turn
    }
}
