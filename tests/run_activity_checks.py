"""Exercise production parsers/history/read/idle methods with isolated fixture state.
Only UI, timers, conversation and quota side effects are stubbed. No real logs touched.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]

def method(source, name):
    found = re.search(r'^    (?:nonisolated |private |static )*func ' + name + r'\(', source, re.M)
    end = source.index('\n    }', found.start()) + len('\n    }')
    return re.sub('nonisolated |private ', '', found.group()) + source[found.end():end]

def formatter(source, name):
    start = source.rindex('\n', 0, source.index('private static let ' + name + ':')) + 1
    end = source.index('\n    }()', start) + len('\n    }()')
    return source[start:end].replace('private static let', 'static let', 1)

claude = (root/'ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift').read_text()
codex = (root/'ClangNotch/Core/Codex/CodexManager.swift').read_text()

# 권한 훅(권한·다음 단계)도 훅보다 먼저 쓰인 줄을 먼저 적용한다(업스트림 a3d51a4). 센터는 앱 싱글턴에 묶여 잘라 돌릴 수
# 없으므로 호출 순서를 소스로 본다.
permission = (root/'ClangNotch/Core/Permission/PermissionRequestCenter.swift').read_text()
def body_of(src, head):
    start = src.index(head)
    return src[start:src.index('\n    }\n', start)]
receive = body_of(permission, '    func receive(_ body: Data, reply: HookReply) {')
if 'if agent == .claude { ClaudeCodeManager.shared.catchUp(transcript: transcript) }' not in receive.split('if toolName == Self.questionTool')[0]:
    print('FAIL: the permission hook catches up a Claude transcript before anything else'); sys.exit(1)
next_step = body_of(permission, '    func receiveNextStep(_ body: Data, reply: HookReply) {')
loop = next_step[next_step.index('for _ in 0..<10 {'):]
if not 0 <= loop.find('ClaudeCodeManager.shared.catchUp(transcript: transcript)') < loop.find('ClaudeCodeManager.shared.showStagedWrapUp(for: sessionId)'):
    print('FAIL: the next-step hook catches up before each look for the box'); sys.exit(1)
common = '''
    let objectWillChange = ObservableObjectPublisher()
    var selectedSession: Selection? = Selection(id: "s")
    var sessionReadPositions: [String: UInt64] = [:]
    var sessionFileHandles: [String: FileHandle] = [:]
    var sessionLineBuffers: [String: JSONLLineBuffer] = [:]
    var isLoadingHistoryBySession: [String: Bool] = [:]
    var nextCheck: TimeInterval?
    func resetIdleTimer(after delay: TimeInterval? = nil) { nextCheck = delay }
'''
swift = '''import Foundation
import Combine
func debugLog(_ value: @autoclosure () -> String) {}
func check(_ condition: @autoclosure () -> Bool, _ message: String = "Check failed") {
    guard condition() else {
        print("FAIL: \\(message)")
        exit(1)
    }
}
func L(_ korean: String, _ english: String) -> String { korean }
enum DemoMode { static var isActive = false }
final class AppSettings { static let shared = AppSettings(); var showClaudeBackgroundShells = true }
struct Selection { let id: String }
let checksDefaults = UserDefaults(suiteName: "clangnotch-activity-checks")!
final class ClaudeFixture {
''' + common + '''
    var state = ClaudeCodeState()
    var sessionStates = ["s": ClaudeCodeState()]
    var claudeDir = FileManager.default.temporaryDirectory
    var sessionScanTimer: Bool? = true
    var remoteSessions: [String: ClaudeSession] = [:]
    var availableSessions: [ClaudeSession] = []
    var sessionJSONLPaths = ["s": "/test.jsonl"]
    var completedQuestionHookIDs: [String: Set<String>] = [:]
    var completedTurnMessageIDs: [String: String] = [:]
    var heldCompletions: [String: CompletedTurn] = [:]
    var seenLiveConversationIds: Set<String> = []
    let idleStatusGrace: TimeInterval = 10
    let endedSessionGrace: TimeInterval = 30
    // 기본은 레지스트리를 읽을 수 없다: 종료 정리와 서브에이전트 검사는 따라잡기만 하고 아무것도 끝내지 않는다.
    var liveRecords: [String: LiveSessionRecord]? = nil
    func liveSessionRecords() -> [String: LiveSessionRecord]? { liveRecords }
    var continuedTranscripts: [String: Date] = [:]
    var dismissedInputRequestIDs: Set<String> = []
    var hiddenSessions: [String: Date] = [:]
    func isHidden(_ id: String) -> Bool { hiddenSessions[id] != nil }
    var acknowledgedSessions: Set<String> = []
    var unseenTurns = UnseenTurns(key: UUID().uuidString, defaults: checksDefaults)
    func selectSession(_ session: ClaudeSession) { selectedSession = Selection(id: session.id) }
    var sessionsNeedingPermission: [ClaudeSession] = []
    var lastActivityTime = Date.distantPast
    let activityGracePeriod: TimeInterval = 1.0
    // What the session's subagents folder would say is still running.
    var runningSubagents: [ClaudeSubagent] = []
    func subagents(inTranscriptAt: String, waitingOn: [ClaudeToolExecution]) -> [ClaudeSubagent] { runningSubagents }
    let questionToolName = "AskUserQuestion"
    let wrapUpToolName = "mcp__ccd_turn__wrap_up"
    let questionWaitStaleAfter: TimeInterval = 300
    let staleLineAfter: TimeInterval = 120
    let turnSafetyTimeout: TimeInterval = 300
    func holdsWrapUpForStopHook(_ sessionId: String) -> Bool { false }
    func updateSessionsNeedingPermission() {}
    var projectsDir = FileManager.default.temporaryDirectory
    var acknowledgedAt: [String: Date] = [:]
    var checkedIdleAt: [String: Date] = [:]
    var launchedAt = Date()
    var sessionWatchers: [String: DispatchSourceFileSystemObject] = [:]
    func findActiveSessionFiles(in: URL) -> [URL] { [] }
    func scanForSessions() { availableSessions = Array(remoteSessions.values) }
'''
swift += formatter(claude, 'lineTimestampFormatters') + '\n'
def observed(source, name):
    start = source.index('    @Published private(set) var ' + name + ':')
    return source[start:source.index('\n    }', start) + len('\n    }')].replace('@Published private(set) var', 'var', 1)
swift += observed(claude, 'lastCompletedTurn') + '\n' + method(claude, 'acknowledge') + '\n'
start = claude.index('    private static let attentionNotificationTypes:')
end = claude.index('\n    ]', start) + len('\n    ]')
swift += claude[start:end].replace('private static let', 'static let', 1) + '\n'
start = claude.index('    private struct LiveSessionRecord {')
swift += claude[start:claude.index('\n    }', start) + len('\n    }')].replace('private struct', 'struct', 1) + '\n'
for name in ['sessionTitle', 'latestTitle', 'newestLineTimestamp', 'isInjected']:
    start = claude.rindex('\n', 0, claude.index('static func ' + name + '(')) + 1
    swift += re.sub('nonisolated |private ', '', claude[start:claude.index('\n    }', start) + len('\n    }')], count=2) + '\n'
for name in ['unattachedJob','captureConversation','displayableUserPrompt','appendConversationMessage','latestPrompt','startWatchingSession','conversationId','markMissedTurnEnds','latestTurnEnd','parseMessageForSession','parseJSONLLineForSession','syncStateIfSelected','clearPermissionCheckForSession','handleLocalQuestionHook','handleNotificationHook','handleRemoteHook','loadRecentHistoryForSession','readNewSessionDataForSession','catchUp','catchUpAll','sessionId','clearEndedSessions','refreshSubagents','trackBackgroundShells','refreshBackgroundShells','markAllSessionsIdle','dismissInputRequest','dismissPermission','applyTodoTool','endContinuedSession','hideUntilNextPrompt','followActiveSession']:
    swift += method(claude, name) + '\n'
start = claude.index('    var hasAnySessionActivity: Bool {')
swift += claude[start:claude.index('\n    }', start) + len('\n    }')] + '\n'
swift += '}\nfinal class CodexFixture {\n' + common + '''
    var state = CodexState()
    var sessionStates = ["s": CodexState()]
    var dismissedInputRequestIDs: Set<String> = []
    var externalImportSessions: Set<String> = []
    var sessionsDir = FileManager.default.temporaryDirectory
    // Not this Mac's real mirror of SSH hosts: a session running there would show up in the checks.
    var remoteSessionsDir = URL(fileURLWithPath: "/nonexistent-clangnotch-remote-codex")
    var availableSessions: [CodexSession] = []
    var sessionWatchers: [String: Bool] = [:]
    var sessionActivityCache: [URL: (modifiedAt: Date, fileSize: UInt64, activity: Date?)] = [:]
    var rateLimits = CodexRateLimits()
    var unseenTurns = UnseenTurns(key: UUID().uuidString, defaults: checksDefaults)
    func clearEndedSessions() {}
    func loadThreadNames(for sessionIDs: [String]) {}
    var primaryRateLimitUpdatedAt = Date.distantPast
    var secondaryRateLimitUpdatedAt = Date.distantPast
    func selectSession(_ session: CodexSession) { selectedSession = Selection(id: session.id) }
    func startWatchingSession(_ session: CodexSession) {
        sessionWatchers[session.id] = true
        sessionStates[session.id] = CodexState()
        loadRecentHistoryForSession(from: session.jsonlFile, sessionId: session.id)
    }
    func stopWatchingSession(id: String) { sessionWatchers.removeValue(forKey: id); sessionStates.removeValue(forKey: id) }
    let staleLineAfter: TimeInterval = 120
    var rateLimitReadFailedAt: Date?
    static let plainISO8601Formatter = ISO8601DateFormatter()
    func markUsageLimitExceeded(at: Date) {}
    func isRemote(_ sessionId: String) -> Bool { false }
'''
swift += formatter(codex, 'iso8601Formatter') + '\n'
swift += observed(codex, 'lastCompletedTurn') + '\n'
for name in ['loadLatestRateLimits','parseRateLimits','parseRateLimitWindow','mergeRateLimits','acknowledge','scanForSessions','parseSessionFromFile','readFirstJSONLRecord','parseResponseItem','parseInputRequest','parseEventMsg','parseJSONLLine','loadRecentHistoryForSession','readNewSessionData','markAllSessionsIdle']:
    swift += method(codex, name) + '\n'
if '    private func latestCodexActivityDate(' in codex:
    swift += method(codex, 'latestCodexActivityDate') + '\n'
swift += '''}
@main struct Checks {
    static func main() throws {
        // 지난 실행이 남긴 확인 필요 표시를 지우고 시작하고, 끝나면 다시 지운다.
        checksDefaults.removePersistentDomain(forName: "clangnotch-activity-checks")
        defer { checksDefaults.removePersistentDomain(forName: "clangnotch-activity-checks") }
        // Every possible split, including the middle of a Korean UTF-8 character.
        let bytes = Data("{\\"text\\":\\"생각중\\"}\\n{\\"end\\":true}\\n".utf8)
        for split in 0...bytes.count {
            var buffer = JSONLLineBuffer()
            let lines = buffer.append(Data(bytes.prefix(split))) + buffer.append(Data(bytes.dropFirst(split)))
            precondition(lines.count == 2)
            precondition(lines.allSatisfy { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) != nil })
        }
        // Claude desktop next-step box: waits past its own tool result, ends on the user's message.
        let w = ClaudeFixture()
        let box: [String: Any] = ["ask": "받아도 될까요?",
                                  "actions": [["label": "받아도 돼", "message": "받아서 조사해"], ["label": "안 받고", "message": "웹으로만"]]]
        w.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        w.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"box"]]], sessionId:"s")
        precondition(!w.state.isAwaitingInput, "The box waits for the turn's closing message, as in the app")
        // The turn's closing message: the box shows from here.
        func close(_ fixture: ClaudeFixture) {
            fixture.parseMessageForSession(["role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"끝"]]], sessionId:"s")
        }
        close(w)
        precondition(w.state.pendingInputRequests.first?.questions.first?.options.map(\.label) == ["받아도 돼", "안 받고"],
                     "A box with a question stays after its tool result, with or without blocked")
        w.parseMessageForSession(["role":"user", "content":"<system-reminder>x</system-reminder>"], sessionId:"s", isMeta: true)
        precondition(w.state.isAwaitingInput, "Meta lines are not the user's answer")
        w.parseMessageForSession(["role":"user", "content":"받아서 조사해"], sessionId:"s")
        precondition(!w.state.isAwaitingInput, "The user's message answers the box")
        let recap: [String: Any] = ["recap": "끝났습니다."]
        w.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"r", "name":"mcp__ccd_turn__wrap_up", "input": recap]]], sessionId:"s")
        precondition(!w.state.isAwaitingInput, "A recap without a question waits for nothing")
        // Current Tasks: TaskCreate adds a task, its result names it, TaskUpdate moves it.
        let tasks = ClaudeFixture()
        tasks.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"c1", "name":"TaskCreate", "input":["subject":"첫 작업"]],
                                                                   ["type":"tool_use", "id":"c2", "name":"TaskCreate", "input":["subject":"둘째 작업"]]]], sessionId:"s")
        tasks.parseJSONLLineForSession(#"{"type":"user","toolUseResult":{"task":{"id":"1","subject":"첫 작업"}},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"c1"}]}}"#, sessionId:"s")
        tasks.parseJSONLLineForSession(#"{"type":"user","toolUseResult":{"task":{"id":"2","subject":"둘째 작업"}},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"c2"}]}}"#, sessionId:"s")
        tasks.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"u1", "name":"TaskUpdate", "input":["taskId":"1", "status":"completed"]],
                                                                   ["type":"tool_use", "id":"u2", "name":"TaskUpdate", "input":["taskId":"2", "status":"in_progress"]]]], sessionId:"s")
        precondition(tasks.state.todos.map(\.content) == ["첫 작업", "둘째 작업"]
                     && tasks.state.todos.map(\.status) == [.completed, .inProgress], "TaskCreate/TaskUpdate fill the Current Tasks list")
        tasks.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"u3", "name":"TaskUpdate", "input":["taskId":"1", "status":"deleted"]]]], sessionId:"s")
        precondition(tasks.state.todos.map(\.content) == ["둘째 작업"], "A deleted task leaves the list")
        let closed = ClaudeFixture()
        closed.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(closed)
        precondition(closed.state.isAwaitingInput)
        closed.dismissInputRequest(id: "box")
        precondition(!closed.state.isAwaitingInput, "The X closes the box")
        closed.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(closed)
        precondition(!closed.state.isAwaitingInput, "Reading the closed box's line again doesn't reopen it")
        let newer = ClaudeFixture()
        newer.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(newer)
        precondition(newer.state.isAwaitingInput)
        newer.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"r2", "name":"mcp__ccd_turn__wrap_up", "input": recap]]], sessionId:"s")
        precondition(!newer.state.isAwaitingInput, "A newer box without a question retires the older one")
        close(newer)
        precondition(!newer.state.isAwaitingInput, "...and brings no box of its own")
        let queued = ClaudeFixture()
        queued.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(queued)
        queued.parseJSONLLineForSession(#"{"type":"attachment","attachment":{"type":"queued_command","prompt":"x","origin":{"kind":"peer"}}}"#, sessionId:"s")
        precondition(queued.state.isAwaitingInput, "A queued message from another session is not the user's answer")
        queued.parseJSONLLineForSession(#"{"type":"attachment","attachment":{"type":"queued_command","prompt":"받아서 조사해","origin":{"kind":"human"}}}"#, sessionId:"s")
        precondition(!queued.state.isAwaitingInput, "A message typed mid-turn answers the box")
        let early = ClaudeFixture()
        early.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        early.parseJSONLLineForSession(#"{"type":"attachment","attachment":{"type":"queued_command","prompt":"그만","origin":{"kind":"human"}}}"#, sessionId:"s")
        close(early)
        precondition(!early.state.isAwaitingInput, "A message typed before the turn ended answers the box it was about to show")
        let c = ClaudeFixture()
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"t", "name":"Bash"]]], sessionId:"s")
        precondition(c.state.isActive && c.state.hasActiveTools)
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"t"]]], sessionId:"s")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"thinking"]]], sessionId:"s")
        precondition(c.state.isThinking && c.state.isActive && !c.state.hasActiveTools)
        c.sessionStates["s"]?.turnStartTime = Date(timeIntervalSinceNow: -600)
        c.markAllSessionsIdle()
        precondition(c.state.isActive && c.nextCheck! > 290, "Recent work must extend an old turn")
        c.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -301)
        c.markAllSessionsIdle()
        precondition(!c.state.isActive, "Missing completion must expire")
        for terminal in ["end_turn", "stop_sequence", "max_tokens"] {
            c.parseMessageForSession(["role":"assistant", "stop_reason":terminal, "content":[["type":"text", "text":"done"]]], sessionId:"s")
            precondition(!c.state.isActive)
        }
        c.lastCompletedTurn = nil
        c.parseMessageForSession(["id":"m1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"thinking"]]], sessionId:"s")
        precondition(c.lastCompletedTurn == nil, "A thinking line of the final message is not the end yet")
        c.parseMessageForSession(["id":"m1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"done"]]], sessionId:"s")
        precondition(c.lastCompletedTurn != nil, "The final answer text closes the turn")
        c.lastCompletedTurn = nil
        c.parseMessageForSession(["id":"m1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"more"]]], sessionId:"s")
        precondition(c.lastCompletedTurn == nil, "One message announces Done once")
        c.isLoadingHistoryBySession["s"] = true
        c.parseMessageForSession(["id":"m2", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"old"]]], sessionId:"s")
        c.isLoadingHistoryBySession["s"] = nil
        precondition(c.lastCompletedTurn == nil, "Replayed history must not announce Done")
        c.parseMessageForSession(["id":"m3", "role":"assistant", "stop_reason":"max_tokens", "content":[["type":"text", "text":"cut"]]], sessionId:"s")
        precondition(c.lastCompletedTurn == nil, "Only end_turn counts as a normal finish")
        // Subagents still at work when the turn ends: the session keeps working and Done waits.
        let agents = ClaudeFixture()
        agents.runningSubagents = [ClaudeSubagent(id: "a1", description: "조사", agentType: "general-purpose", awaitedToolUseId: nil, tool: nil)]
        agents.parseMessageForSession(["id":"e1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"조사 중"]]], sessionId:"s")
        precondition(agents.lastCompletedTurn == nil && agents.heldCompletions["s"] != nil && agents.state.isActive,
                     "A turn that ends with subagents at work holds Done and keeps the session working")
        agents.runningSubagents = []
        agents.parseMessageForSession(["id":"e2", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"끝"]]], sessionId:"s")
        precondition(agents.lastCompletedTurn != nil && agents.heldCompletions["s"] == nil && !agents.state.isActive,
                     "The turn after the subagents finish says Done")
        // 백그라운드 셸(업스트림 ac4f8cb·e8d17fa·f5b0a68): 셸이 끝나거나 기다림이 다할 때까지 Done 을 붙잡는다.
        func shellRecord(changedAt: Date = Date()) -> [String: ClaudeFixture.LiveSessionRecord] {
            ["test": .init(pid: 1, rawEntrypoint: "cli", terminalPid: 1, isIdle: true, statusChangedAt: changedAt, entrypoint: nil,
                           hostSessionId: nil, jobId: nil, waitsOnShells: true)]
        }
        func startShell(_ f: ClaudeFixture, id: String, toolUse: String = "tb", tool: String = "Bash", result: String? = nil) {
            f.parseJSONLLineForSession(#"{"type":"assistant","message":{"id":"a-\\#(toolUse)","role":"assistant","content":[{"type":"tool_use","id":"\\#(toolUse)","name":"\\#(tool)","input":{"command":"npm run build","run_in_background":true}}]}}"#, sessionId:"s")
            let shellResult = result ?? #"{"backgroundTaskId":"\\#(id)","backgroundOutputPath":"/nonexistent-clangnotch/\\#(id).output"}"#
            f.parseJSONLLineForSession(#"{"type":"user","toolUseResult":\\#(shellResult),"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\\#(toolUse)","content":"Command running in background"}]}}"#, sessionId:"s")
        }
        func endTurn(_ f: ClaudeFixture, _ id: String) {
            f.parseMessageForSession(["id":id, "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"돌려 놨어요"]]], sessionId:"s")
        }
        func notify(_ f: ClaudeFixture, _ body: String, shape: String = "queue") {
            let block = "<task-notification>" + body + "</task-notification>"
            switch shape {
            case "attachment": f.parseJSONLLineForSession(#"{"type":"attachment","attachment":{"type":"queued_command","prompt":"\\#(block)"}}"#, sessionId:"s")
            case "user": f.parseJSONLLineForSession(#"{"type":"user","message":{"role":"user","content":"\\#(block)"}}"#, sessionId:"s")
            default: f.parseJSONLLineForSession(#"{"type":"queue-operation","operation":"enqueue","content":"\\#(block)"}"#, sessionId:"s")
            }
        }

        let shHeld = ClaudeFixture()
        startShell(shHeld, id: "bx1")
        precondition(shHeld.state.backgroundShells.map(\\.id) == ["bx1"] && shHeld.state.backgroundShells[0].outputFile == "/nonexistent-clangnotch/bx1.output",
                     "shells_backgroundedBash_startsShell")
        endTurn(shHeld, "h1")
        precondition(shHeld.lastCompletedTurn == nil && shHeld.heldCompletions["s"] != nil && shHeld.state.shellWaitSince != nil && shHeld.state.isActive,
                     "shells_turnEndsWithShellRunning_holdsDone")
        notify(shHeld, "<task-id>other</task-id><status>completed</status>")
        precondition(shHeld.state.backgroundShells.count == 1, "shells_unknownTaskId_noChange")
        notify(shHeld, "<task-id>bx1</task-id><status>completed</status>")
        precondition(shHeld.state.backgroundShells.isEmpty, "shells_notificationEnds_shell")
        notify(shHeld, "<task-id>bx1</task-id><status>completed</status>", shape: "attachment")
        notify(shHeld, "<task-id>bx1</task-id><status>completed</status>", shape: "user")
        precondition(shHeld.state.backgroundShells.isEmpty && shHeld.lastCompletedTurn == nil, "shells_sameNotificationThrice_firstOnly")
        endTurn(shHeld, "h2")
        precondition(shHeld.lastCompletedTurn != nil && shHeld.heldCompletions["s"] == nil && shHeld.state.shellWaitSince == nil && !shHeld.state.isActive,
                     "shells_notificationEnds_nextTurnSaysDone")

        let shWatch = ClaudeFixture()
        startShell(shWatch, id: "m1", toolUse: "tm", tool: "Monitor", result: #"{"taskId":"m1","timeoutMs":1800000,"persistent":false}"#)
        precondition(shWatch.state.backgroundShells.first?.isMonitor == true && shWatch.state.backgroundShells.first?.lastOutput == nil, "shells_monitor_starts")
        notify(shWatch, "<task-id>m1</task-id><event>ok 42</event>")
        precondition(shWatch.state.backgroundShells.count == 1 && shWatch.state.backgroundShells[0].lastOutput != nil, "shells_monitorEvent_isOutputNotEnd")
        notify(shWatch, "<task-id>m1</task-id><event>[Monitor expired after 30m with 6 events delivered.]</event>")
        precondition(shWatch.state.backgroundShells.isEmpty, "shells_monitorExpiry_ends")

        let shStopped = ClaudeFixture()
        startShell(shStopped, id: "bx2")
        shStopped.parseJSONLLineForSession(#"{"type":"assistant","message":{"id":"a-ts","role":"assistant","content":[{"type":"tool_use","id":"ts","name":"TaskStop","input":{"task_id":"bx2"}}]}}"#, sessionId:"s")
        shStopped.parseJSONLLineForSession(#"{"type":"user","toolUseResult":{"message":"Successfully stopped task: bx2 (sleep 300)","task_id":"bx2"},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"ts","content":"stopped"}]}}"#, sessionId:"s")
        precondition(shStopped.state.backgroundShells.isEmpty, "shells_taskStop_ends")
        endTurn(shStopped, "t1")
        precondition(shStopped.lastCompletedTurn != nil && !shStopped.state.isActive, "shells_taskStop_turnSaysDone")

        let shLeftover = ClaudeFixture()
        startShell(shLeftover, id: "b1")
        shLeftover.parseJSONLLineForSession(#"{"type":"user","message":{"role":"user","content":"1 background shell command tasks didn't finish before the previous session ended. Task ids: b1."}}"#, sessionId:"s")
        precondition(shLeftover.state.backgroundShells.isEmpty, "shells_abandonedByPreviousProcess_end")

        // 조용히 10분: 셸은 남고 붙잡지 않으며 보류한 턴이 발표된다.
        let shQuiet = ClaudeFixture()
        startShell(shQuiet, id: "bq")
        endTurn(shQuiet, "q1")
        shQuiet.liveRecords = shellRecord()
        shQuiet.sessionStates["s"]?.shellWaitSince = Date(timeIntervalSinceNow: -601)
        shQuiet.refreshBackgroundShells()
        shQuiet.refreshSubagents()
        precondition(shQuiet.lastCompletedTurn != nil && shQuiet.state.backgroundShells.count == 1 && shQuiet.state.backgroundShells[0].holdsDone == false
                     && shQuiet.state.shellWaitSince == nil && shQuiet.heldCompletions["s"] == nil, "shells_quietTenMinutes_releasesDone")
        let shFresh = ClaudeFixture()
        startShell(shFresh, id: "bf")
        endTurn(shFresh, "f1")
        shFresh.liveRecords = shellRecord()
        shFresh.refreshBackgroundShells()
        precondition(shFresh.state.shellWaitSince != nil && shFresh.state.backgroundShells[0].holdsDone, "shells_withinLimits_keepsWaiting")

        // 등록 상태 shell 은 idle 로 읽히지만, 셸을 기다리는 동안은 끝이 아니다.
        let shRegistry = ClaudeFixture()
        startShell(shRegistry, id: "br")
        endTurn(shRegistry, "r1")
        shRegistry.liveRecords = shellRecord()
        shRegistry.refreshSubagents()
        precondition(shRegistry.lastCompletedTurn == nil && shRegistry.heldCompletions["s"] != nil, "refreshSubagents_shellStatusWhileWaiting_keepsHeld")
        let shEnding = ClaudeFixture()
        startShell(shEnding, id: "be")
        endTurn(shEnding, "c1")
        shEnding.sessionStates["s"]?.activeTools = [ClaudeToolExecution(id: "lost", toolName: "Bash", argument: nil, startTime: Date())]
        shEnding.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -11)
        shEnding.liveRecords = shellRecord(changedAt: Date())
        shEnding.clearEndedSessions()
        let endingState = shEnding.sessionStates["s"]!
        precondition(endingState.isActive && endingState.shellWaitSince != nil && endingState.activeTools.count == 1,
                     "clearEndedSessions_shellStatusWhileWaiting_staysActive")

        // 프로세스가 끝났다(레지스트리는 읽히는데 레코드가 없고, 전에 본 대화): 셸과 기다림이 사라지고 Done.
        let shExited = ClaudeFixture()
        startShell(shExited, id: "bx")
        endTurn(shExited, "x1")
        shExited.liveRecords = [:]
        shExited.seenLiveConversationIds.insert("test")
        shExited.refreshBackgroundShells()
        shExited.refreshSubagents()
        precondition(shExited.lastCompletedTurn != nil && shExited.state.backgroundShells.isEmpty && !shExited.state.isActive, "shells_processExited_releases")

        // 설정에서 끔: 추적하지 않고 바로 Done(지금 동작).
        AppSettings.shared.showClaudeBackgroundShells = false
        let shOff = ClaudeFixture()
        startShell(shOff, id: "bo")
        endTurn(shOff, "o1")
        precondition(shOff.state.backgroundShells.isEmpty && shOff.lastCompletedTurn != nil && !shOff.state.isActive, "shells_settingOff_doneAtOnce")
        AppSettings.shared.showClaudeBackgroundShells = true

        // 마지막 셸이 끝났는데 다음 턴이 오지 않으면: 유예(10초) 안에는 붙잡고, 지나면 보류한 턴을 발표한다.
        let shGrace = ClaudeFixture()
        startShell(shGrace, id: "bg")
        endTurn(shGrace, "g1")
        shGrace.liveRecords = shellRecord()
        notify(shGrace, "<task-id>bg</task-id><status>completed</status>")
        shGrace.refreshBackgroundShells()
        shGrace.refreshSubagents()
        precondition(shGrace.lastCompletedTurn == nil && shGrace.state.shellWaitSince != nil && shGrace.state.isActive,
                     "refreshBackgroundShells_lastShellEnded_withinGrace_keepsHeld")
        shGrace.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -11)
        shGrace.refreshBackgroundShells()
        shGrace.refreshSubagents()
        precondition(shGrace.lastCompletedTurn != nil && shGrace.state.shellWaitSince == nil && !shGrace.state.isActive,
                     "refreshBackgroundShells_lastShellEnded_noNextTurn_releasesDone")

        // 추적하는 중에 설정을 끄면 다음 스캔이 셸을 비운다.
        let shToggle = ClaudeFixture()
        startShell(shToggle, id: "bt")
        endTurn(shToggle, "o2")
        shToggle.liveRecords = shellRecord()
        AppSettings.shared.showClaudeBackgroundShells = false
        shToggle.refreshBackgroundShells()
        AppSettings.shared.showClaudeBackgroundShells = true
        precondition(shToggle.state.backgroundShells.isEmpty, "refreshBackgroundShells_settingTurnedOffWhileTracking_clearsShells")

        // 출력 파일이 방금 바뀌었으면 조용하지 않다: 600초가 지났어도 계속 기다린다(떠드는 셸은 총 30분까지).
        let shOutFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".output")
        try! Data("building\\n".utf8).write(to: shOutFile)
        defer { try? FileManager.default.removeItem(at: shOutFile) }
        let shTouched = ClaudeFixture()
        startShell(shTouched, id: "bm", result: #"{"backgroundTaskId":"bm","backgroundOutputPath":"\\#(shOutFile.path)"}"#)
        endTurn(shTouched, "m2")
        shTouched.liveRecords = shellRecord()
        shTouched.sessionStates["s"]?.shellWaitSince = Date(timeIntervalSinceNow: -601)
        shTouched.refreshBackgroundShells()
        precondition(shTouched.state.backgroundShells.first?.lastOutput.map { abs($0.timeIntervalSinceNow) < 60 } == true
                     && shTouched.state.shellWaitSince != nil, "refreshBackgroundShells_outputFileTouched_updatesLastOutputAndKeepsWaiting")

        // 다른 곳에서 이어졌다(continued-in): 셸과 기다림도 함께 끝난다.
        let shMoved = ClaudeFixture()
        startShell(shMoved, id: "bc")
        endTurn(shMoved, "c2")
        shMoved.parseJSONLLineForSession(#"{"type":"continued-in","timestamp":"2026-11-10T05:04:17.251Z","sessionId":"s","continuedInSessionId":"n"}"#, sessionId:"s")
        precondition(shMoved.state.backgroundShells.isEmpty && shMoved.state.shellWaitSince == nil, "endContinuedSession_withShell_clearsShellsAndWait")

        // 같은 결과 줄이 다시 와도 셸은 하나.
        let shTwice = ClaudeFixture()
        startShell(shTwice, id: "bd")
        shTwice.parseJSONLLineForSession(#"{"type":"user","toolUseResult":{"backgroundTaskId":"bd"},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"tb","content":"again"}]}}"#, sessionId:"s")
        precondition(shTwice.state.backgroundShells.count == 1, "shells_sameResultLineTwice_addsOnce")

        // 큐에 들어온 완료 알림(message 없는 queue-operation)도 유예를 시작한다: 다음 스캔에 바로 풀리면 Done 이 두 번 뜬다.
        let shQueued = ClaudeFixture()
        startShell(shQueued, id: "bq2")
        endTurn(shQueued, "q2")
        shQueued.liveRecords = shellRecord()
        shQueued.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -60)
        notify(shQueued, "<task-id>bq2</task-id><status>completed</status>")
        shQueued.refreshBackgroundShells()
        shQueued.refreshSubagents()
        precondition(shQueued.lastCompletedTurn == nil && shQueued.state.shellWaitSince != nil, "refreshBackgroundShells_queuedNotification_startsGrace")

        // 레지스트리를 못 읽은 순간: 전에 본 세션이라도 셸과 기다림을 그대로 둔다.
        let shBlind = ClaudeFixture()
        startShell(shBlind, id: "bb")
        endTurn(shBlind, "b1")
        shBlind.seenLiveConversationIds.insert("test")
        shBlind.refreshBackgroundShells()
        precondition(shBlind.state.backgroundShells.count == 1 && shBlind.state.shellWaitSince != nil, "refreshBackgroundShells_unreadableRegistry_leavesWait")

        // 앞 기다림이 오래됐어도(조용히 10분 넘김) 다음 턴이 새로 띄운 셸은 그 턴이 도는 동안 놓지 않는다: 턴이 끝나면 Done을 붙잡는다.
        let shTurn = ClaudeFixture()
        startShell(shTurn, id: "bt1", toolUse: "tt1")
        endTurn(shTurn, "t1")
        shTurn.liveRecords = shellRecord()
        shTurn.sessionStates["s"]?.shellWaitSince = Date(timeIntervalSinceNow: -700)
        notify(shTurn, "<task-id>bt1</task-id><status>completed</status>", shape: "user")
        startShell(shTurn, id: "bt2", toolUse: "tt2")
        shTurn.refreshBackgroundShells()
        precondition(shTurn.sessionStates["s"]!.backgroundShells.first { $0.id == "bt2" }?.holdsDone == true, "refreshBackgroundShells_turnRunning_newShellStillHolds")
        endTurn(shTurn, "t2")
        shTurn.refreshBackgroundShells()
        shTurn.refreshSubagents()
        precondition(shTurn.lastCompletedTurn == nil && shTurn.sessionStates["s"]!.shellWaitSince != nil, "shells_newShellAfterLongWait_holdsDone")

        // 기록 읽기(재시작): 기다림이 돌아오되 프로세스가 있을 때만.
        let shellStamp = ISO8601DateFormatter(); shellStamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let shellFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: shellFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shellFolder) }
        let shellHistory = shellFolder.appendingPathComponent("conv.jsonl")
        let shAt = shellStamp.string(from: Date(timeIntervalSinceNow: -30))
        let shHistoryLines = [
            #"{"type":"user","timestamp":"\\#(shAt)","message":{"role":"user","content":"빌드 돌려 줘"}}"#,
            #"{"type":"assistant","timestamp":"\\#(shAt)","message":{"id":"a-hb","role":"assistant","content":[{"type":"tool_use","id":"hb","name":"Bash","input":{"command":"npm run build"}}]}}"#,
            #"{"type":"user","timestamp":"\\#(shAt)","toolUseResult":{"backgroundTaskId":"bh"},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"hb","content":"running"}]}}"#,
            #"{"type":"assistant","timestamp":"\\#(shAt)","message":{"id":"hm","role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"돌려 놨어요"}]}}"#,
        ]
        try! Data((shHistoryLines.joined(separator: "\\n") + "\\n").utf8).write(to: shellHistory)
        let shRestored = ClaudeFixture()
        shRestored.liveRecords = ["conv": shellRecord()["test"]!]
        shRestored.loadRecentHistoryForSession(from: shellHistory, sessionId: "s")
        precondition(shRestored.state.backgroundShells.map(\\.id) == ["bh"] && shRestored.state.shellWaitSince != nil && shRestored.lastCompletedTurn == nil,
                     "shells_historyLoad_restoresWait")
        let shGone = ClaudeFixture()
        shGone.loadRecentHistoryForSession(from: shellHistory, sessionId: "s")
        precondition(shGone.state.shellWaitSince == nil, "shells_historyLoadWithoutProcess_noWait")
        // Sent to the background: the transcript closes mid-turn with continued-in.
        let moved = ClaudeFixture()
        moved.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"t", "name":"Bash"]]], sessionId:"s")
        moved.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"t"]]], sessionId:"s")
        precondition(moved.state.isActive)
        moved.parseJSONLLineForSession(#"{"type":"continued-in","timestamp":"2026-11-10T05:04:17.251Z","sessionId":"s","continuedInSessionId":"n"}"#, sessionId:"s")
        precondition(!moved.state.isActive && moved.continuedTranscripts["/test.jsonl"] != nil,
                     "A transcript continued elsewhere ends at once and leaves the list")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"t2", "name":"Bash"]]], sessionId:"s")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"t2"]]], sessionId:"s")
        c.parseJSONLLineForSession(#"{"type":"api-request-blob","message":{"role":"assistant","content":[{"type":"tool_use","id":"t2","name":"Bash"}]}}"#, sessionId:"s")
        precondition(!c.state.hasActiveTools, "A request blob replaying the prompt must not re-run a finished tool")
        c.parseMessageForSession(["id":"m4", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"done"]]], sessionId:"s")
        precondition(!c.state.isActive, "The turn ends with no ghost tool left running")
        c.parseJSONLLineForSession("{\\"type\\":\\"system\\"}", sessionId:"s")
        precondition(!c.state.isActive, "Metadata must not restart a finished turn")
        c.parseJSONLLineForSession(#"{"type":"ai-title","aiTitle":"자동 이름","sessionId":"s"}"#, sessionId:"s")
        c.parseJSONLLineForSession(#"{"type":"custom-title","customTitle":"내 이름","sessionId":"s"}"#, sessionId:"s")
        precondition(c.sessionStates["s"]?.title == "내 이름" && !c.state.isActive, "A title line names the session and nothing else")
        // A line's gitBranch is the session's branch; a line without it keeps it; "HEAD" is none.
        let branched = ClaudeFixture()
        branched.parseJSONLLineForSession(#"{"type":"system","gitBranch":"feature/APTS-1-x"}"#, sessionId:"s")
        precondition(branched.sessionStates["s"]?.gitBranch == "feature/APTS-1-x", "A line's gitBranch names the session's branch")
        branched.parseJSONLLineForSession(#"{"type":"system"}"#, sessionId:"s")
        precondition(branched.sessionStates["s"]?.gitBranch == "feature/APTS-1-x", "A line without gitBranch keeps it")
        branched.parseJSONLLineForSession(#"{"type":"system","gitBranch":"HEAD"}"#, sessionId:"s")
        precondition(branched.sessionStates["s"]?.gitBranch == nil, "A detached HEAD shows no branch")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"q", "name":"AskUserQuestion"]]], sessionId:"s")
        precondition(!c.state.needsPermission, "Questions must not be classified as tool approvals")
        c.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -600)
        c.markAllSessionsIdle()
        precondition(c.state.isAwaitingInput && !c.state.needsPermission && c.state.isActive)
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"q"]]], sessionId:"s")
        precondition(!c.state.isAwaitingInput && !c.state.needsPermission && c.state.isThinking)

        let questionInput: [String: Any] = ["questions": [["header": "선택", "question": "어떤 방식을 사용할까요?", "multiSelect": true, "options": [["label": "첫 방식", "description": "긴 선택지 설명"], ["label": "둘째 방식", "description": "다른 설명"]]]]]
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"details", "name":"AskUserQuestion", "input": questionInput]]], sessionId:"s")
        let question = c.state.pendingInputRequests.first!.questions.first!
        precondition(question.header == "선택" && question.question == "어떤 방식을 사용할까요?" && question.multiSelect)
        precondition(question.options.first?.description == "긴 선택지 설명")
        c.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "permission_prompt")
        precondition(c.state.isAwaitingInput && !c.state.needsPermission, "A question notification must not become a tool approval")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"parallel", "name":"Bash"]]], sessionId:"s")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"parallel"]]], sessionId:"s")
        precondition(c.state.isAwaitingInput, "An unrelated tool result must not dismiss a question")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"details"]]], sessionId:"s")
        precondition(!c.state.isAwaitingInput && !c.state.needsPermission)
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"approval", "name":"Bash"]]], sessionId:"s")
        c.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "permission_prompt")
        precondition(c.state.needsPermission && !c.state.isAwaitingInput, "Real tool approvals must stay separate")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"approval"]]], sessionId:"s")
        precondition(!c.state.needsPermission)
        c.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "elicitation_dialog")
        precondition(c.state.isAwaitingInput && !c.state.needsPermission, "MCP input is a question rather than an approval")
        precondition(c.state.pendingInputRequests.first?.questions.isEmpty == true, "A notification without question text must not invent content")
        c.parseMessageForSession(["role":"user", "content":"답변"], sessionId:"s")
        precondition(!c.state.isAwaitingInput)

        // A hook must show the complete question even before any tool_use JSONL exists.
        let local = ClaudeFixture()
        let questionHook: [String: Any] = ["transcript_path":"/test.jsonl", "hook_event_name":"PreToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"hook-q", "tool_input":questionInput]
        local.handleLocalQuestionHook(json: questionHook)
        precondition(local.state.pendingInputRequests.first?.questions.first == question)
        precondition(!local.state.needsPermission && local.state.isAwaitingInput)
        local.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "permission_prompt")
        precondition(!local.state.needsPermission, "A native question notification must stay an answer wait")
        local.handleLocalQuestionHook(json: questionHook)
        local.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"hook-q", "name":"AskUserQuestion", "input":questionInput]]], sessionId:"s")
        precondition(local.state.pendingInputRequests.count == 1, "Hook and JSONL must identify the same question")
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PostToolUse", "tool_name":"Bash", "tool_use_id":"unrelated"])
        precondition(local.state.isAwaitingInput, "Other hooks must not close the question")
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PostToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"hook-q"])
        precondition(!local.state.isAwaitingInput, "A real answer hook must close the question before JSONL is written")
        local.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"hook-q", "name":"AskUserQuestion", "input":questionInput]]], sessionId:"s")
        precondition(!local.state.isAwaitingInput && !local.state.hasActiveTools, "Late JSONL must not reopen an answered question")
        local.handleLocalQuestionHook(json: questionHook)
        precondition(!local.state.isAwaitingInput, "A duplicate start arriving after completion must be ignored")
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PreToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"failed-q", "tool_input":questionInput])
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PostToolUseFailure", "tool_name":"AskUserQuestion", "tool_use_id":"failed-q"])
        precondition(!local.state.isAwaitingInput, "Failed questions must not remain pending")
        local.sessionScanTimer = nil
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PreToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"tracking-off", "tool_input":questionInput])
        precondition(!local.state.isAwaitingInput, "Hooks must respect disabled tracking")

        // "다음 명령까지 숨기기": a prompt typed after hiding brings the session back; a tool result doesn't.
        let hiding = ClaudeFixture()
        hiding.hiddenSessions["s"] = Date(timeIntervalSinceNow: -60)
        hiding.parseJSONLLineForSession(#"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1"}]}}"#, sessionId:"s")
        precondition(hiding.hiddenSessions["s"] != nil, "parseJSONLLineForSession_toolResultAfterHide_staysHidden")
        hiding.parseJSONLLineForSession(#"{"type":"user","message":{"role":"user","content":"다음 할 일"}}"#, sessionId:"s")
        precondition(hiding.hiddenSessions["s"] == nil, "parseJSONLLineForSession_promptAfterHide_reveals")
        let hiddenRemote = ClaudeFixture()
        hiddenRemote.handleRemoteHook(host: "fixture", json: ["session_id":"r2", "cwd":"/example", "hook_event_name":"UserPromptSubmit", "prompt":"첫 질문"])
        let hiddenRemoteId = hiddenRemote.remoteSessions["r2"]!.id
        hiddenRemote.hiddenSessions[hiddenRemoteId] = Date()
        hiddenRemote.handleRemoteHook(host: "fixture", json: ["session_id":"r2", "cwd":"/example", "hook_event_name":"UserPromptSubmit", "prompt":"다음 질문"])
        precondition(hiddenRemote.hiddenSessions[hiddenRemoteId] == nil, "handleRemoteHook_userPromptSubmit_reveals")
        precondition(hiddenRemote.sessionStates[hiddenRemoteId]?.lastUserPrompt == "다음 질문", "handleRemoteHook_userPromptSubmit_setsLastUserPrompt")
        // 확인 필요: 결과가 나온 뒤 입력한 프롬프트만 본 것으로 친다. tool result나 그 전 줄은 아니다.
        let unseen = ClaudeFixture()
        unseen.unseenTurns.turnEnded("s", at: Date(timeIntervalSinceNow: -60))
        unseen.parseJSONLLineForSession(#"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1"}]}}"#, sessionId:"s")
        precondition(unseen.unseenTurns.contains("s"), "parseJSONLLineForSession_toolResultAfterTurn_staysUnseen")
        unseen.parseJSONLLineForSession(#"{"type":"user","message":{"role":"user","content":"다음 할 일"}}"#, sessionId:"s")
        precondition(!unseen.unseenTurns.contains("s"), "parseJSONLLineForSession_promptAfterTurn_seen")
        // 재시작 뒤 기록 재생: 턴이 끝나기 전의 프롬프트는 그대로, 앱이 꺼진 사이 그 뒤에 입력한 것은 본 것이다.
        let stamp = ISO8601DateFormatter(); stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let turnEndedAt = Date(timeIntervalSinceNow: -600)
        let replay = ClaudeFixture()
        replay.unseenTurns.turnEnded("s", at: turnEndedAt)
        replay.isLoadingHistoryBySession["s"] = true
        let before = stamp.string(from: turnEndedAt.addingTimeInterval(-30)), after = stamp.string(from: turnEndedAt.addingTimeInterval(30))
        replay.parseJSONLLineForSession(#"{"type":"user","timestamp":"\\#(before)","message":{"role":"user","content":"옛 질문"}}"#, sessionId:"s")
        precondition(replay.unseenTurns.contains("s"), "parseJSONLLineForSession_replayedPromptBeforeTurnEnded_staysUnseen")
        replay.parseJSONLLineForSession(#"{"type":"user","timestamp":"\\#(after)","message":{"role":"user","content":"그 뒤 질문"}}"#, sessionId:"s")
        precondition(!replay.unseenTurns.contains("s"), "parseJSONLLineForSession_replayedPromptAfterTurnEnded_seen")
        replay.isLoadingHistoryBySession["s"] = nil
        // 끝난 턴은 확인 필요가 되고, 확인하면 빠진다. 데모의 턴은 사용자의 기록에 남지 않는다.
        let ended = ClaudeFixture()
        ended.acknowledgedSessions = ["s"]
        ended.lastCompletedTurn = CompletedTurn(sessionId: "s", answer: "", elapsed: nil)
        precondition(ended.unseenTurns.contains("s") && ended.acknowledgedSessions.isEmpty, "lastCompletedTurn_live_marksUnseen")
        ended.acknowledge("s")
        precondition(!ended.unseenTurns.contains("s") && ended.acknowledgedSessions == ["s"], "acknowledge_clearsUnseen")
        DemoMode.isActive = true
        let demo = ClaudeFixture()
        demo.lastCompletedTurn = CompletedTurn(sessionId: "s", answer: "", elapsed: nil)
        DemoMode.isActive = false
        precondition(!demo.unseenTurns.contains("s"), "lastCompletedTurn_demo_doesNotMark")
        hiddenRemote.unseenTurns.turnEnded(hiddenRemoteId)
        hiddenRemote.handleRemoteHook(host: "fixture", json: ["session_id":"r2", "cwd":"/example", "hook_event_name":"UserPromptSubmit", "prompt":"또 질문"])
        precondition(!hiddenRemote.unseenTurns.contains(hiddenRemoteId), "handleRemoteHook_userPromptSubmit_seen")
        // A hidden session's work doesn't light the wing; its permission prompt still does.
        let activity = ClaudeFixture()
        activity.sessionStates["s"]?.turnStartTime = Date()
        activity.hiddenSessions["s"] = Date()
        precondition(!activity.hasAnySessionActivity, "hasAnySessionActivity_hiddenWorking_notActivity")
        activity.sessionStates["s"]?.needsPermission = true
        precondition(activity.hasAnySessionActivity, "hasAnySessionActivity_hiddenNeedsPermission_activity")
        // Hiding the selected session clears the selection and its mirror; hiding another keeps both.
        let hider = ClaudeFixture()
        hider.state.isThinking = true
        hider.hideUntilNextPrompt("s")
        precondition(hider.hiddenSessions["s"] != nil && hider.selectedSession == nil && !hider.state.isActive
                     && hider.acknowledgedSessions == ["s"], "hideUntilNextPrompt_selected_clearsSelectionAndState")
        let other = ClaudeFixture()
        other.hideUntilNextPrompt("other")
        precondition(other.hiddenSessions["other"] != nil && other.selectedSession?.id == "s", "hideUntilNextPrompt_other_keepsSelection")
        // The automatic selection never lands on a hidden session.
        var working = ClaudeCodeState()
        working.isThinking = true
        let first = ClaudeSession(pid: 0, workspaceFolders: ["/a#1"], ideName: "Terminal")
        let second = ClaudeSession(pid: 0, workspaceFolders: ["/b#2"], ideName: "Terminal")
        let follow = ClaudeFixture()
        follow.availableSessions = [first, second]
        follow.sessionStates = [first.id: working, second.id: working]
        follow.selectedSession = Selection(id: first.id)
        follow.hiddenSessions[first.id] = Date()
        follow.followActiveSession()
        precondition(follow.selectedSession?.id == second.id, "followActiveSession_selectedHiddenWorking_movesToVisibleWorking")
        let newest = ClaudeFixture()
        newest.availableSessions = [first, second]
        newest.sessionStates = [first.id: ClaudeCodeState(), second.id: ClaudeCodeState()]
        newest.selectedSession = nil
        newest.hiddenSessions[first.id] = Date()
        newest.followActiveSession()
        precondition(newest.selectedSession?.id == second.id, "followActiveSession_noneWorking_picksNewestVisible")
        let lone = ClaudeFixture()
        lone.availableSessions = [first]
        lone.sessionStates = [first.id: working]
        lone.selectedSession = nil
        lone.hiddenSessions[first.id] = Date()
        lone.followActiveSession()
        precondition(lone.selectedSession == nil, "followActiveSession_onlyHidden_selectsNothing")

        let remote = ClaudeFixture()
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "cwd":"/example", "hook_event_name":"PreToolUse", "tool_use_id":"remote-q", "tool_name":"AskUserQuestion", "tool_input":questionInput])
        let remoteId = remote.remoteSessions["remote"]!.id
        precondition(remote.sessionStates[remoteId]?.pendingInputRequests.first?.questions.first == question)
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"Notification", "notification_type":"permission_prompt"])
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == true && remote.sessionStates[remoteId]?.needsPermission == false)
        remote.sessionStates[remoteId]?.lastUpdateTime = Date(timeIntervalSinceNow: -600)
        remote.markAllSessionsIdle()
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == true, "Known SSH questions must wait for the answer instead of expiring")
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"PostToolUse", "tool_use_id":"remote-q", "tool_name":"AskUserQuestion"])
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == false)
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"PreToolUse", "tool_use_id":"cancel-q", "tool_name":"AskUserQuestion", "tool_input":questionInput])
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"Stop"])
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == false)

        let x = CodexFixture()
        var xs = CodexState()
        x.parseResponseItem(["type":"reasoning"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.isTurnInProgress && xs.isThinking, "No task_started required")
        x.sessionStates["s"] = xs
        x.markAllSessionsIdle()
        precondition(x.state.isActive && x.state.isThinking && x.nextCheck! > 290)
        x.parseResponseItem(["type":"message", "role":"assistant", "phase":"commentary", "content":[["type":"output_text", "text":"working"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.isActive)
        x.parseResponseItem(["type":"custom_tool_call", "call_id":"t", "name":"exec_command", "input":"{}"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.hasActiveTools && xs.isActive)
        x.parseResponseItem(["type":"custom_tool_call_output", "call_id":"t", "output":"ok"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.isThinking && !xs.hasActiveTools)
        x.parseResponseItem(["type":"message", "role":"assistant", "phase":"final_answer", "content":[["type":"output_text", "text":"done"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(!xs.isActive)

        let asyncInput = #"{"questions":[{"title":"색상과 폭은 어떤가요?","options":["정상","아직 좁음"]},{"title":"추가 의견"}]}"#
        x.parseResponseItem(["type":"function_call", "call_id":"async-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest?.questions.first?.question == "색상과 폭은 어떤가요?", "Desktop async questions must be detected")
        precondition(xs.pendingInputRequest?.questions.first?.options.map(\\.label) == ["정상", "아직 좁음"])
        x.parseResponseItem(["type":"function_call_output", "call_id":"async-q", "output":#"{"accepted":true}"#], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest != nil && xs.activeTools.isEmpty, "Acceptance is not an answer")
        x.parseResponseItem(["type":"message", "role":"assistant", "phase":"final_answer", "content":[["type":"output_text", "text":"waiting"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        x.parseEventMsg(["type":"task_complete"], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
        precondition(xs.pendingInputRequest != nil && !xs.isActive, "Async questions outlive the sending turn")
        precondition(x.lastCompletedTurn != nil, "task_complete announces Done")
        x.lastCompletedTurn = nil
        var aborted = CodexState()
        x.parseEventMsg(["type":"turn_aborted"], sessionState:&aborted, sessionId:"s", rateLimitTimestamp:Date())
        x.parseEventMsg(["type":"task_complete", "error":["codex_error_info":"usage_limit_exceeded"]], sessionState:&aborted, sessionId:"s", rateLimitTimestamp:Date())
        precondition(x.lastCompletedTurn == nil, "Aborted or rejected turns are not Done")
        func reply(_ call: String, indices: [Int]) throws -> [String: Any] {
            let answers: [[String: Any]] = try indices.map { index in
                let key = String(data: try JSONSerialization.data(withJSONObject: ["request_user_input_async", call, index]), encoding: .utf8)!
                return ["questionItemId": key, "answer": "정상"]
            }
            let body = String(data: try JSONSerialization.data(withJSONObject: answers), encoding: .utf8)!
            return ["type":"message", "role":"user", "content":[["type":"input_text", "text":"<send_user_message_question_reply>\\n" + body + "\\n</send_user_message_question_reply>"]]]
        }
        x.parseResponseItem(try reply("other-q", indices: [0, 1]), sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest != nil, "Another request's answer must not dismiss this question")
        x.parseResponseItem(try reply("async-q", indices: [0]), sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest != nil, "Keep waiting for unanswered questions")
        x.parseResponseItem(try reply("async-q", indices: [1]), sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "The matching answers must dismiss the dropdown")
        x.parseResponseItem(["type":"function_call", "call_id":"notch-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        let notchReply = CodexAppIPC.questionReply(callId: "notch-q", answers: [(index: 0, question: "색상과 폭은 어떤가요?", answer: "정상"), (index: 1, question: "추가 의견", answer: "a/b")])!
        precondition(notchReply.contains(#""questionItemId":"[\\"request_user_input_async\\",\\"notch-q\\",0]""#) && notchReply.contains("a/b"), "The id is the app's JSON.stringify form, and slashes stay as typed")
        x.parseResponseItem(["type":"message", "role":"user", "content":[["type":"input_text", "text":notchReply]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "The answer the notch sends through the Codex app must dismiss the dropdown")
        for prompt in ["켜놨어", "그냥 냅둬라 언제오는지만"] {
            x.parseResponseItem(["type":"function_call", "call_id":"text-reply-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            x.parseResponseItem(["type":"function_call_output", "call_id":"text-reply-q", "output":#"{"accepted":true}"#], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            x.parseEventMsg(["type":"task_complete"], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
            x.parseResponseItem(["type":"message", "role":"user", "content":[["type":"input_text", "text":"<external_context>updated</external_context>"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            precondition(xs.pendingInputRequest != nil, "Context updates must not dismiss an unanswered question")
            x.parseResponseItem(["type":"message", "role":"user", "content":[["type":"input_text", "text":prompt]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            precondition(xs.pendingInputRequest == nil && xs.lastUserPrompt == prompt, "A normal chat reply or new instruction must retire the previous async question")
        }
        x.parseResponseItem(["type":"function_call", "call_id":"rejected-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        x.parseResponseItem(["type":"function_call_output", "call_id":"rejected-q", "output":#"{"accepted":false}"#], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "A rejected question must not remain pending")
        let syncInput = #"{"questions":[{"header":"Test","question":"질문","options":[{"label":"선택","description":"설명"}]}]}"#
        x.parseResponseItem(["type":"custom_tool_call", "call_id":"sync-q", "name":"request_user_input", "input":syncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest?.questions.first?.options.first?.description == "설명")
        x.parseResponseItem(["type":"custom_tool_call_output", "call_id":"sync-q", "output":"answer"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "Existing blocking questions must still end on tool output")
        x.parseEventMsg(["type":"task_started"], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
        precondition(xs.isActive)
        x.parseEventMsg(["type":"turn_aborted"], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
        precondition(!xs.isActive)
        xs.isTurnInProgress = true; xs.lastUpdateTime = Date(timeIntervalSinceNow: -301)
        x.sessionStates["s"] = xs; x.markAllSessionsIdle()
        precondition(!x.state.isActive)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let oldDate = Date(timeIntervalSinceNow: -3600)
        // 끝에서부터 4 MB 안에서 찾는다. 청크(256 KB)보다 긴 줄도 쪼개지 않고 통째로 읽는다.
        let reverseFile = folder.appendingPathComponent("reverse.jsonl")
        func writeReverse(_ lines: [String]) { try! Data((lines.joined(separator: "\\n") + "\\n").utf8).write(to: reverseFile) }
        let olderStamp = timestamp.string(from: oldDate), newerDate = oldDate.addingTimeInterval(60)
        let newerStamp = timestamp.string(from: newerDate)
        let longText = String(repeating: "가", count: 240_000)  // 720 KB: 가운데 청크에 줄바꿈이 없다
        writeReverse([#"{"timestamp":"\\#(olderStamp)","type":"user"}"#,
                      #"{"timestamp":"\\#(newerStamp)","type":"assistant","text":"\\#(longText)"}"#])
        precondition(ClaudeFixture.newestLineTimestamp(in: reverseFile).map { abs($0.timeIntervalSince(newerDate)) < 0.01 } == true,
                     "newestLineTimestamp_newestLineLongerThanChunk_returnsItsTimestamp")
        writeReverse([#"{"type":"ai-title","aiTitle":"옛 제목"}"#, #"{"type":"custom-title","customTitle":"새 제목"}"#,
                      #"{"timestamp":"\\#(newerStamp)","type":"assistant","text":"\\#(longText)"}"#])
        precondition(ClaudeFixture.latestTitle(in: reverseFile) == "새 제목", "latestTitle_titleBehindLongLine_newestTitleWins")
        writeReverse([#"{"timestamp":"\\#(olderStamp)","type":"user"}"#,
                      #"{"type":"x","text":"\\#(String(repeating: "a", count: 4_500_000))"}"#])
        precondition(ClaudeFixture.newestLineTimestamp(in: reverseFile) == nil, "newestLineTimestamp_onlyBeyondFourMegabytes_nil")
        // 행 이름이 되는 마지막 프롬프트: 긴 도구 결과와 메타 줄 뒤에 있어도 찾는다.
        writeReverse([#"{"type":"user","message":{"role":"user","content":"첫 프롬프트"}}"#,
                      #"{"type":"user","message":{"role":"user","content":"마지막 프롬프트"}}"#,
                      #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"\\#(longText)"}]}}"#,
                      #"{"type":"user","isMeta":true,"message":{"role":"user","content":"메타 줄"}}"#,
                      #"{"type":"user","isCompactSummary":true,"message":{"role":"user","content":"This session is being continued"}}"#,
                      #"{"type":"user","message":{"role":"user","content":"<command-name>/clear</command-name>"}}"#,
                      #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"답"}]}}"#])
        precondition(ClaudeFixture().latestPrompt(in: reverseFile) == "마지막 프롬프트", "latestPrompt_behindToolResultAndMeta_newestPromptWins")
        writeReverse([#"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"답"}]}}"#])
        precondition(ClaudeFixture().latestPrompt(in: reverseFile) == nil, "latestPrompt_noPrompt_nil")
        // 다시 켠 직후: 50 KB 재생 밖에 있는 프롬프트도 감시를 시작할 때 찾는다.
        let watching = ClaudeFixture()
        watching.projectsDir = folder
        let farProject = folder.appendingPathComponent("-w")
        try FileManager.default.createDirectory(at: farProject, withIntermediateDirectories: true)
        let toolResultLine = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"\\#(String(repeating: "x", count: 1_000))"}]}}"#
        let farLines = [#"{"type":"user","message":{"role":"user","content":"멀리 있는 프롬프트"}}"#] + Array(repeating: toolResultLine, count: 200)
        try Data((farLines.joined(separator: "\\n") + "\\n").utf8).write(to: farProject.appendingPathComponent("conv.jsonl"))
        let farSession = ClaudeSession(pid: 0, workspaceFolders: ["/w#conv"], ideName: "t")
        watching.startWatchingSession(farSession)
        watching.sessionWatchers[farSession.id]?.cancel()
        precondition(watching.sessionStates[farSession.id]?.lastUserPrompt == "멀리 있는 프롬프트", "startWatchingSession_promptBeyondReplay_found")
        // 다른 세션의 메시지와 압축 요약은 대화에 남아도 행 이름이 되지 않는다: 실시간 줄도, 지난(stale) 줄도.
        for (age, name) in [(0.0, "parseJSONLLineForSession_injectedLive_keepsTypedPrompt"), (-3600.0, "parseJSONLLineForSession_injectedStale_keepsTypedPrompt")] {
            let named = ClaudeFixture()
            let stamp = timestamp.string(from: Date().addingTimeInterval(age))
            named.parseJSONLLineForSession(#"{"type":"user","timestamp":"\\#(stamp)","message":{"role":"user","content":"직접 쓴 프롬프트"}}"#, sessionId: "s")
            named.parseJSONLLineForSession(#"{"type":"user","isMeta":true,"timestamp":"\\#(stamp)","message":{"role":"user","content":"Another Claude session sent a message: 끝"}}"#, sessionId: "s")
            named.parseJSONLLineForSession(#"{"type":"user","isCompactSummary":true,"timestamp":"\\#(stamp)","message":{"role":"user","content":"This session is being continued"}}"#, sessionId: "s")
            precondition(named.sessionStates["s"]?.lastUserPrompt == "직접 쓴 프롬프트"
                         && named.sessionStates["s"]?.recentMessages.contains { $0.text.hasPrefix("Another Claude") } == true, name)
        }

        // 실시간으로 못 읽은 턴 종료: 레지스트리가 앱이 켜진 뒤 idle이 됐고 기록의 마지막이 끝난 답이면 확인 필요.
        let missedFile = folder.appendingPathComponent("missed.jsonl")
        func writeMissed(_ lines: [String]) { try! Data((lines.joined(separator: "\\n") + "\\n").utf8).write(to: missedFile) }
        let missedSession = ClaudeSession(pid: 0, workspaceFolders: ["/m#missed"], ideName: "Terminal")
        let answerDate = Date().addingTimeInterval(-5)
        let promptLine = #"{"type":"user","message":{"role":"user","content":"해 줘"}}"#
        let answerLine = #"{"type":"assistant","timestamp":"\\#(timestamp.string(from: answerDate))","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"다 했어"}]}}"#
        let injectedLine = #"{"type":"user","isMeta":true,"message":{"role":"user","content":"Another Claude session sent a message: 끝"}}"#
        func missedFixture() -> ClaudeFixture {
            let fixture = ClaudeFixture()
            fixture.launchedAt = Date().addingTimeInterval(-60)
            fixture.sessionJSONLPaths[missedSession.id] = missedFile.path
            return fixture
        }
        func idle(at date: Date) -> [String: ClaudeFixture.LiveSessionRecord] {
            ["missed": .init(pid: 1, rawEntrypoint: "cli", terminalPid: 1, isIdle: true, statusChangedAt: date, entrypoint: nil, hostSessionId: nil, jobId: nil)]
        }
        writeMissed([promptLine, answerLine, injectedLine])
        let missed = missedFixture()
        let firstIdle = idle(at: Date())
        missed.markMissedTurnEnds([missedSession], live: firstIdle)
        precondition(missed.unseenTurns[missedSession.id].map { abs($0.timeIntervalSince(answerDate)) < 0.01 } == true,
                     "markMissedTurnEnds_idleAfterAnswer_marksUnseen")
        missed.unseenTurns.seen(missedSession.id)
        missed.markMissedTurnEnds([missedSession], live: firstIdle)
        precondition(!missed.unseenTurns.contains(missedSession.id), "markMissedTurnEnds_sameIdleTwice_checkedOnce")
        let beforeLaunch = missedFixture()
        beforeLaunch.markMissedTurnEnds([missedSession], live: idle(at: Date().addingTimeInterval(-120)))
        precondition(!beforeLaunch.unseenTurns.contains(missedSession.id), "markMissedTurnEnds_idleBeforeLaunch_ignored")
        let busy = missedFixture()
        busy.markMissedTurnEnds([missedSession], live: ["missed": .init(pid: 1, rawEntrypoint: "cli", terminalPid: 1, isIdle: false, statusChangedAt: Date(), entrypoint: nil, hostSessionId: nil, jobId: nil)])
        precondition(!busy.unseenTurns.contains(missedSession.id), "markMissedTurnEnds_busy_ignored")
        let acknowledged = missedFixture()
        acknowledged.acknowledge(missedSession.id)
        acknowledged.markMissedTurnEnds([missedSession], live: idle(at: Date()))
        precondition(!acknowledged.unseenTurns.contains(missedSession.id), "markMissedTurnEnds_acknowledgedAfterAnswer_ignored")
        let held = missedFixture()
        held.heldCompletions[missedSession.id] = CompletedTurn(sessionId: missedSession.id, answer: "다 했어", elapsed: nil)
        held.markMissedTurnEnds([missedSession], live: idle(at: Date()))
        precondition(!held.unseenTurns.contains(missedSession.id), "markMissedTurnEnds_heldForSubagents_ignored")
        writeMissed([answerLine, promptLine])
        let newTurn = missedFixture()
        newTurn.markMissedTurnEnds([missedSession], live: idle(at: Date()))
        precondition(!newTurn.unseenTurns.contains(missedSession.id), "markMissedTurnEnds_promptAfterAnswer_ignored")
        // 셸 명령(!)이나 슬래시 명령 줄은 프롬프트가 아니다: 그 앞의 답이 끝이다.
        writeMissed([promptLine, answerLine, #"{"type":"user","message":{"role":"user","content":"<bash-input>ls</bash-input>"}}"#])
        let command = missedFixture()
        command.markMissedTurnEnds([missedSession], live: idle(at: Date()))
        precondition(command.unseenTurns.contains(missedSession.id), "markMissedTurnEnds_commandAfterAnswer_marksUnseen")
        // 생각만 있는 end_turn 줄은 답이 아니다.
        writeMissed([promptLine, #"{"type":"assistant","timestamp":"\\#(timestamp.string(from: answerDate))","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"thinking","thinking":"음"}]}}"#])
        let thinkingOnly = missedFixture()
        thinkingOnly.markMissedTurnEnds([missedSession], live: idle(at: Date()))
        precondition(!thinkingOnly.unseenTurns.contains(missedSession.id), "markMissedTurnEnds_thinkingOnlyEndTurn_ignored")
        // 앱을 켜기 전에 끝난 답: resume·셸·/compact로 켠 뒤에 idle이 돼도 표시하지 않는다.
        writeMissed([promptLine, answerLine])
        let resumed = missedFixture()
        resumed.launchedAt = answerDate.addingTimeInterval(1)
        resumed.markMissedTurnEnds([missedSession], live: idle(at: Date()))
        precondition(!resumed.unseenTurns.contains(missedSession.id), "markMissedTurnEnds_answerBeforeLaunch_ignored")
        // 이미 확인 필요면 처음 표시한 시각을 그대로 둔다.
        let alreadyUnseen = missedFixture()
        let firstMark = answerDate.addingTimeInterval(-30)
        alreadyUnseen.unseenTurns.turnEnded(missedSession.id, at: firstMark)
        alreadyUnseen.markMissedTurnEnds([missedSession], live: idle(at: Date()))
        precondition(alreadyUnseen.unseenTurns[missedSession.id] == firstMark, "markMissedTurnEnds_alreadyUnseen_keepsMark")

        // 백그라운드 세션 열기: 붙은 터미널이 없을 때만 새로 붙는다.
        func record(pid: Int, terminalPid: Int, jobId: String?) -> ClaudeFixture.LiveSessionRecord {
            .init(pid: pid, rawEntrypoint: "cli", terminalPid: terminalPid, isIdle: true, statusChangedAt: nil, entrypoint: nil, hostSessionId: nil, jobId: jobId)
        }
        let jobsHome = ClaudeFixture()
        jobsHome.claudeDir = folder.appendingPathComponent("claude-home")
        try FileManager.default.createDirectory(at: jobsHome.claudeDir.appendingPathComponent("jobs/6958c411"), withIntermediateDirectories: true)
        let bgConversation = "6958c411-22a3-4ae3-a0ba-da1482770a75"
        precondition(jobsHome.unattachedJob(bgConversation, live: record(pid: 7, terminalPid: 7, jobId: "6958c411")) == "6958c411",
                     "unattachedJob_runningAlone_job")
        precondition(jobsHome.unattachedJob(bgConversation, live: record(pid: 7, terminalPid: 9, jobId: "6958c411")) == nil,
                     "unattachedJob_terminalAttached_nil")
        precondition(jobsHome.unattachedJob(bgConversation, live: nil) == "6958c411", "unattachedJob_stopped_jobFromFolder")
        precondition(jobsHome.unattachedJob("aaaaaaaa-0000", live: nil) == nil, "unattachedJob_stoppedNeverBackground_nil")
        precondition(jobsHome.unattachedJob(bgConversation, live: record(pid: 7, terminalPid: 7, jobId: nil)) == nil,
                     "unattachedJob_interactiveSession_nil")

        // Codex 사용량 한도: 끝 256 KB가 한글 글자 가운데서 잘려도 읽힌다. 잘리는 자리를 한 바이트씩 옮겨 세 경우를 다 본다.
        let koreanLine = #"{"type":"event_msg","payload":{"type":"agent_message","message":"\\#(String(repeating: "가", count: 100_000))"}}"#
        func limitsLine(pad: Int) -> String {
            #"{"timestamp":"2026-12-09T05:00:00.000Z","type":"event_msg","payload":{"type":"token_count","pad":"\\#(String(repeating: " ", count: pad))","rate_limits":{"limit_id":"codex","primary":{"used_percent":42,"window_minutes":300}}}}"#
        }
        let limitsFile = folder.appendingPathComponent("limits.jsonl")
        for shift in 0..<3 {
            try Data((koreanLine + "\\n" + limitsLine(pad: shift) + "\\n").utf8).write(to: limitsFile)
            let reader = CodexFixture()
            reader.loadLatestRateLimits(from: limitsFile)
            precondition(reader.rateLimits.primary?.usedPercent == 42, "loadLatestRateLimits_cutInsideKorean_readsLimits")
        }
        try Data((limitsLine(pad: 0) + "\\n" + koreanLine + "\\n").utf8).write(to: limitsFile)
        let farLimits = CodexFixture()
        farLimits.loadLatestRateLimits(from: limitsFile)
        precondition(farLimits.rateLimits.primary == nil, "loadLatestRateLimits_beyondTail_ignored")
        // 한도 줄 뒤에 다른 줄(사용량 초과 알림, 답, 응답 항목)이 더 있어도 계속 거슬러 올라가 한도를 읽는다.
        let newerLines = [
            limitsLine(pad: 0),
            #"{"timestamp":"2026-12-09T05:01:00.000Z","type":"event_msg","payload":{"type":"task_complete","error":{"codex_error_info":"usage_limit_exceeded"}}}"#,
            #"{"timestamp":"2026-12-09T05:02:00.000Z","type":"event_msg","payload":{"type":"agent_message","message":"답"}}"#,
            #"{"timestamp":"2026-12-09T05:03:00.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[]}}"#,
        ]
        try Data((newerLines.joined(separator: "\\n") + "\\n").utf8).write(to: limitsFile)
        let walking = CodexFixture()
        walking.loadLatestRateLimits(from: limitsFile)
        precondition(walking.rateLimits.primary?.usedPercent == 42, "loadLatestRateLimits_newerOtherLines_keepsWalking")

        // 히스토리는 감시가 읽기 시작한 위치까지만 다시 읽는다: 그 뒤 줄은 감시가 실시간으로 읽는다.
        let historyFile = folder.appendingPathComponent("history.jsonl")
        func writeHistory(_ earlier: String, _ later: String) -> UInt64 {
            try! Data((earlier + "\\n" + later + "\\n").utf8).write(to: historyFile)
            return UInt64(Data((earlier + "\\n").utf8).count)
        }
        func claudePrompt(_ text: String) -> String { #"{"type":"user","timestamp":"\\#(olderStamp)","message":{"role":"user","content":"\\#(text)"}}"# }
        func codexPrompt(_ text: String) -> String {
            #"{"timestamp":"\\#(olderStamp)","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"\\#(text)"}]}}"#
        }
        // 훅 순서(업스트림 a3d51a4): 권한 훅 직전에 쓰인 줄(t1 의 결과, 새 도구 t2)이 훅보다 먼저 적용된다. 감시자 이벤트는
        // 훅 뒤에 온다 — 그때 다시 읽어도 "승인 필요"가 꺼지지 않는다.
        let hookFile = folder.appendingPathComponent("hook-order.jsonl")
        let toolUse = { (id: String) in #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"\\#(id)","name":"Bash","input":{}}]}}"# }
        let toolResult = { (id: String) in #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\\#(id)"}]}}"# }
        try! Data((toolUse("t1") + "\\n").utf8).write(to: hookFile)
        let ordered = ClaudeFixture()
        ordered.sessionJSONLPaths["s"] = hookFile.path
        ordered.sessionFileHandles["s"] = try! FileHandle(forReadingFrom: hookFile)
        ordered.sessionReadPositions["s"] = 0
        ordered.readNewSessionDataForSession(sessionId: "s")
        precondition(ordered.sessionStates["s"]?.activeTools.map(\\.id) == ["t1"], "hookOrder_firstToolRunning")
        let writer = try! FileHandle(forWritingTo: hookFile)
        writer.seekToEndOfFile()
        writer.write(Data((toolResult("t1") + "\\n" + toolUse("t2") + "\\n").utf8))
        try! writer.close()
        ordered.handleNotificationHook(transcriptPath: hookFile.path, notificationType: "permission_prompt")
        let hooked = ordered.sessionStates["s"]
        precondition(hooked?.activeTools.map(\\.id) == ["t2"], "hookOrder_linesBeforeHookApplied")
        precondition(hooked?.recentTools.first?.id == "t1", "hookOrder_finishedToolRecorded")
        precondition(hooked?.needsPermission == true, "hookOrder_permissionShown")
        ordered.readNewSessionDataForSession(sessionId: "s")
        precondition(ordered.sessionStates["s"]?.needsPermission == true, "hookOrder_lateWatcherEvent_keepsPermission")
        // 질문 훅과 idle 검사도 먼저 따라잡는다.
        let more = try! FileHandle(forWritingTo: hookFile)
        more.seekToEndOfFile()
        more.write(Data((toolResult("t2") + "\\n" + toolUse("t3") + "\\n").utf8))
        try! more.close()
        ordered.handleLocalQuestionHook(json: ["transcript_path": hookFile.path, "hook_event_name": "PreToolUse", "tool_name": "AskUserQuestion", "tool_use_id": "q1", "tool_input": [:]])
        precondition(ordered.sessionStates["s"]?.activeTools.map(\\.id).contains("t2") == false, "hookOrder_questionHook_catchesUp")
        let last = try! FileHandle(forWritingTo: hookFile)
        last.seekToEndOfFile()
        last.write(Data((toolResult("t3") + "\\n").utf8))
        try! last.close()
        ordered.markAllSessionsIdle()
        precondition(ordered.sessionStates["s"]?.activeTools.map(\\.id).contains("t3") == false, "hookOrder_idleCheck_catchesUp")
        // 레지스트리 검사(종료 정리, 서브에이전트)도 먼저 따라잡는다.
        for (id, registryCheck) in [("t4", { ordered.clearEndedSessions() }), ("t5", { ordered.refreshSubagents() })] as [(String, () -> Void)] {
            let started = try! FileHandle(forWritingTo: hookFile)
            started.seekToEndOfFile()
            started.write(Data((toolUse(id) + "\\n").utf8))
            try! started.close()
            ordered.readNewSessionDataForSession(sessionId: "s")
            precondition(ordered.sessionStates["s"]?.activeTools.map(\\.id).contains(id) == true, "hookOrder_registryCheck_toolRunning_\\(id)")
            let finished = try! FileHandle(forWritingTo: hookFile)
            finished.seekToEndOfFile()
            finished.write(Data((toolResult(id) + "\\n").utf8))
            try! finished.close()
            registryCheck()
            precondition(ordered.sessionStates["s"]?.activeTools.map(\\.id).contains(id) == false, "hookOrder_registryCheck_catchesUp_\\(id)")
        }

        let replayClaude = ClaudeFixture()
        replayClaude.sessionReadPositions["s"] = writeHistory(claudePrompt("앞 프롬프트"), claudePrompt("뒤 프롬프트"))
        replayClaude.loadRecentHistoryForSession(from: historyFile, sessionId: "s")
        precondition(replayClaude.sessionStates["s"]?.lastUserPrompt == "앞 프롬프트", "loadRecentHistoryForSession_claude_stopsAtReadPosition")
        let replayCodex = CodexFixture()
        replayCodex.sessionReadPositions["s"] = writeHistory(codexPrompt("앞 프롬프트"), codexPrompt("뒤 프롬프트"))
        replayCodex.loadRecentHistoryForSession(from: historyFile, sessionId: "s")
        precondition(replayCodex.sessionStates["s"]?.lastUserPrompt == "앞 프롬프트", "loadRecentHistoryForSession_codex_stopsAtReadPosition")
        // 답이 30개를 넘어 최근 메시지에서 프롬프트가 밀려나도 행 이름은 남는다.
        var longTurn = ClaudeCodeState()
        let capture = ClaudeFixture()
        capture.captureConversation(from: ["role": "user", "content": "긴 작업 해 줘"], into: &longTurn)
        for index in 0..<31 {
            capture.captureConversation(from: ["role": "assistant", "content": [["type": "text", "text": "진행 \\(index)"]]], into: &longTurn)
        }
        precondition(!longTurn.recentMessages.contains { $0.role == .user } && longTurn.lastUserPrompt == "긴 작업 해 줘",
                     "lastUserPrompt_moreThanThirtyAnswers_kept")
        let oldTimestamp = timestamp.string(from: oldDate)
        let imported = folder.appendingPathComponent("imported.jsonl")
        let oldCodexLine = "{\\"timestamp\\":\\"\\(oldTimestamp)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"reasoning\\"}}\\n"
        try Data(oldCodexLine.utf8).write(to: imported)
        let importedCodex = CodexFixture()
        importedCodex.loadRecentHistoryForSession(from: imported, sessionId: "s")
        precondition(!importedCodex.state.isActive, "Fresh file mtime must not revive old imported reasoning")
        precondition(abs(importedCodex.state.lastUpdateTime!.timeIntervalSince(oldDate)) < 1)
        let appendedCodex = CodexFixture()
        appendedCodex.parseJSONLLine(oldCodexLine, sessionId: "s")
        precondition(!appendedCodex.state.isActive, "Re-appended old reasoning must not start a turn")
        let oldClaudeLine = "{\\"timestamp\\":\\"\\(oldTimestamp)\\",\\"message\\":{\\"role\\":\\"assistant\\",\\"content\\":[{\\"type\\":\\"thinking\\"}]}}\\n"
        try Data(oldClaudeLine.utf8).write(to: imported)
        let importedClaude = ClaudeFixture()
        importedClaude.loadRecentHistoryForSession(from: imported, sessionId: "s")
        precondition(!importedClaude.state.isActive)
        precondition(abs(importedClaude.state.lastUpdateTime!.timeIntervalSince(oldDate)) < 1, "Sync mtime must not replace Claude activity time")
        let importing = CodexFixture()
        let importTimestamp = timestamp.string(from: Date())
        let importStart = "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"event_msg\\",\\"payload\\":{\\"type\\":\\"task_started\\",\\"turn_id\\":\\"external-import-turn-1\\"}}"
        importing.parseJSONLLine(importStart, sessionId: "s")
        precondition(!importing.state.isActive, "External import must not start live activity")
        let importMessage = "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"message\\",\\"role\\":\\"user\\",\\"content\\":[{\\"type\\":\\"input_text\\",\\"text\\":\\"Imported prompt\\"}]}}"
        importing.parseJSONLLine(importMessage, sessionId: "s")
        precondition(!importing.state.isActive && importing.state.lastUserPrompt == "Imported prompt")
        importing.parseJSONLLine(importStart.replacingOccurrences(of: "task_started", with: "task_complete"), sessionId: "s")
        importing.parseJSONLLine(importStart.replacingOccurrences(of: "external-import-turn-1", with: "live-turn"), sessionId: "s")
        precondition(importing.state.isActive, "A real turn after import must still start")
        let liveUpdate = importing.state.lastUpdateTime
        importing.parseJSONLLine(oldCodexLine, sessionId: "s")
        precondition(importing.state.isActive && importing.state.lastUpdateTime == liveUpdate)
        importing.parseJSONLLine(importStart, sessionId: "s")
        importing.parseJSONLLine(importMessage.replacingOccurrences(of: "user", with: "assistant"), sessionId: "s")
        importing.parseJSONLLine(importStart.replacingOccurrences(of: "task_started", with: "task_complete"), sessionId: "s")
        precondition(importing.state.isActive && importing.state.lastUpdateTime == liveUpdate, "Import must not end a running turn")
        let truncatedImport = CodexFixture()
        let importEnd = importStart.replacingOccurrences(of: "task_started", with: "task_complete")
        let discoveryFolder = folder.appendingPathComponent("discovery")
        try FileManager.default.createDirectory(at: discoveryFolder, withIntermediateDirectories: true)
        func sessionFile(_ id: String, _ body: String) throws -> URL {
            let file = discoveryFolder.appendingPathComponent("rollout-" + id + ".jsonl")
            let meta = "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"session_meta\\",\\"payload\\":{\\"id\\":\\"\\(id)\\",\\"cwd\\":\\"/example\\",\\"originator\\":\\"Codex Desktop\\"}}\\n"
            try Data((meta + body + "\\n").utf8).write(to: file)
            return file
        }
        let importedOnly = try sessionFile("claude-only", importStart + "\\n" + importMessage + "\\n" + importEnd)
        let discovery = CodexFixture(); discovery.sessionsDir = discoveryFolder
        discovery.scanForSessions()
        precondition(discovery.availableSessions.isEmpty, "Claude-only imports must not appear as recent Codex sessions")
        let realStart = importStart.replacingOccurrences(of: "external-import-turn-1", with: "real-turn")
        _ = try sessionFile("real", realStart)
        _ = try sessionFile("opened-old", realStart.replacingOccurrences(of: importTimestamp, with: oldTimestamp))
        _ = try sessionFile("metadata-only", "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"event_msg\\",\\"payload\\":{\\"type\\":\\"thread_settings_applied\\"}}")
        discovery.scanForSessions()
        precondition(Set(discovery.availableSessions.map(\\.id)) == ["real"], "Opening old conversations or settings must not count as Codex activity")
        let append = try FileHandle(forWritingTo: importedOnly)
        append.seekToEndOfFile(); append.write(Data((realStart + "\\n").utf8)); try append.close()
        discovery.scanForSessions()
        precondition(Set(discovery.availableSessions.map(\\.id)) == ["real", "claude-only"], "Imported conversation must appear after genuine Codex work starts")
        let largeMetadata = "{\\"type\\":\\"event_msg\\",\\"payload\\":{\\"type\\":\\"thread_settings_applied\\",\\"padding\\":\\"" + String(repeating: "동기화", count: 80_000) + "\\"}}"
        _ = try sessionFile("large-tail", realStart + "\\n" + largeMetadata)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "large-tail" }, "A large metadata record must not hide actual work")
        _ = try sessionFile("replayed-history", realStart + "\\n" + oldCodexLine)
        let restarted = CodexFixture(); restarted.sessionsDir = discoveryFolder; restarted.scanForSessions()
        precondition(restarted.availableSessions.contains { $0.id == "replayed-history" }, "Older replayed records must not hide recent real work after restart")
        let guardian = discoveryFolder.appendingPathComponent("rollout-guardian.jsonl")
        try Data(("{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"session_meta\\",\\"payload\\":{\\"id\\":\\"guardian\\",\\"cwd\\":\\"/example\\",\\"originator\\":\\"codex_chatgpt_ios_remote\\",\\"source\\":{\\"subagent\\":{\\"other\\":\\"guardian\\"}}}}\\n" + realStart + "\\n").utf8).write(to: guardian)
        restarted.scanForSessions()
        precondition(!restarted.availableSessions.contains { $0.id == "guardian" }, "A thread Codex starts for itself (the command reviewer) is not a session")
        try FileManager.default.removeItem(at: guardian)
        // session_meta's git.branch is the session's branch; one without git info has none.
        let branchedFile = folder.appendingPathComponent("rollout-branched.jsonl")
        try Data((#"{"type":"session_meta","payload":{"id":"b","cwd":"/example","git":{"branch":"feature/y"}}}"# + "\\n").utf8).write(to: branchedFile)
        precondition(CodexFixture.parseSessionFromFile(branchedFile)?.gitBranch == "feature/y", "session_meta's git.branch is the session's branch")
        try Data((#"{"type":"session_meta","payload":{"id":"n","cwd":"/example"}}"# + "\\n").utf8).write(to: branchedFile)
        precondition(CodexFixture.parseSessionFromFile(branchedFile).map { $0.gitBranch == nil } == true, "No git info, no branch")
        try FileManager.default.removeItem(at: branchedFile)
        let retained = discovery.availableSessions.first { $0.id == "real" }!
        var running = CodexState()
        running.activeTools = [CodexToolExecution(id: "tool", toolName: "Bash", argument: nil, startTime: oldDate)]
        discovery.sessionStates[retained.id] = running
        discovery.sessionWatchers[retained.id] = true
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: retained.jsonlFile.path)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == retained.id }, "Quiet running tools must stay listed")
        // 확인 필요인 세션은 5분이 지나도, 앱을 다시 켜도 목록에 남는다. 새 턴을 시작하면 본 것이다.
        let quiet = CodexFixture(); quiet.sessionsDir = discoveryFolder; quiet.scanForSessions()
        precondition(!quiet.availableSessions.contains { $0.id == retained.id }, "scanForSessions_quietSeen_expires")
        quiet.unseenTurns.turnEnded(retained.jsonlFile.path)
        quiet.scanForSessions()
        precondition(quiet.availableSessions.contains { $0.id == retained.id }, "scanForSessions_quietUnseen_staysListed")
        quiet.isLoadingHistoryBySession[retained.id] = true
        quiet.parseJSONLLine(realStart, sessionId: retained.id)
        precondition(quiet.unseenTurns.contains(retained.jsonlFile.path), "parseJSONLLine_replayedTaskStarted_staysUnseen")
        quiet.isLoadingHistoryBySession[retained.id] = nil
        quiet.parseJSONLLine(realStart, sessionId: retained.id)
        precondition(!quiet.unseenTurns.contains(retained.jsonlFile.path), "parseJSONLLine_taskStarted_seen")
        quiet.lastCompletedTurn = CompletedTurn(sessionId: "not-listed", answer: "", elapsed: nil)
        precondition(quiet.unseenTurns.marks.isEmpty, "lastCompletedTurn_unlistedCodexSession_noMark")
        DemoMode.isActive = true
        quiet.lastCompletedTurn = CompletedTurn(sessionId: retained.id, answer: "", elapsed: nil)
        DemoMode.isActive = false
        precondition(quiet.unseenTurns.marks.isEmpty, "lastCompletedTurn_codexDemo_doesNotMark")
        quiet.lastCompletedTurn = CompletedTurn(sessionId: retained.id, answer: "", elapsed: nil)
        precondition(quiet.unseenTurns.contains(retained.jsonlFile.path), "lastCompletedTurn_codex_marksRolloutPath")
        try Data((importMessage + "\\n" + importEnd + "\\n").utf8).write(to: imported)
        truncatedImport.loadRecentHistoryForSession(from: imported, sessionId: "s")
        precondition(!truncatedImport.state.isActive, "History without the import start marker must finish idle")
        for agent in ["claude", "codex"] {
            let past = timestamp.string(from: Date(timeIntervalSinceNow: -180))
            let tool = agent == "claude" ? "{\\"timestamp\\":\\"\\(past)\\",\\"message\\":{\\"role\\":\\"assistant\\",\\"content\\":[{\\"type\\":\\"tool_use\\",\\"id\\":\\"q\\",\\"name\\":\\"AskUserQuestion\\"}]}}\\n" : "{\\"timestamp\\":\\"\\(past)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"custom_tool_call\\",\\"call_id\\":\\"q\\",\\"name\\":\\"exec_command\\",\\"input\\":\\"{}\\"}}\\n"
            try Data(tool.utf8).write(to: imported)
            if agent == "claude" {
                let f = ClaudeFixture(); f.loadRecentHistoryForSession(from: imported, sessionId: "s")
                precondition(f.state.isActive && f.state.isAwaitingInput && !f.state.needsPermission, "Recent unanswered question must survive restart")
                let last = f.state.lastUpdateTime
                f.parseJSONLLineForSession(oldClaudeLine, sessionId: "s")
                precondition(f.state.isActive && f.state.isAwaitingInput && !f.state.needsPermission && f.state.lastUpdateTime == last)
            } else {
                let f = CodexFixture(); f.loadRecentHistoryForSession(from: imported, sessionId: "s")
                precondition(f.state.isActive && f.state.hasActiveTools, "Recent running tool must survive restart")
            }
        }
        for agent in ["claude", "codex"] {
            let file = folder.appendingPathComponent(agent + ".jsonl")
            let nowTimestamp = timestamp.string(from: Date())
            let record = agent == "claude" ? "{\\"timestamp\\":\\"\\(nowTimestamp)\\",\\"message\\":{\\"role\\":\\"assistant\\",\\"content\\":[{\\"type\\":\\"thinking\\"}]}}\\n" : "{\\"timestamp\\":\\"\\(nowTimestamp)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"reasoning\\"}}\\n"
            let full = Data(record.utf8)
            let cut = full.count - 5
            try full.prefix(cut).write(to:file)
            if agent == "claude" {
                let f = ClaudeFixture()
                let h = try FileHandle(forReadingFrom:file)
                f.sessionReadPositions["s"] = h.seekToEndOfFile(); f.sessionFileHandles["s"] = h
                f.loadRecentHistoryForSession(from:file, sessionId:"s")
                precondition(!f.state.isActive)
                let w = try FileHandle(forWritingTo:file); w.seekToEndOfFile(); w.write(full.suffix(5)); try w.close()
                f.readNewSessionDataForSession(sessionId:"s")
                precondition(f.state.isActive, "History partial line must survive watcher startup")
                try h.close()
                let fresh = ClaudeFixture(); fresh.loadRecentHistoryForSession(from:file, sessionId:"s")
                precondition(fresh.state.isActive, "Restart must retain fresh thinking")
                try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow: -301)], ofItemAtPath:file.path)
                let stale = ClaudeFixture(); stale.loadRecentHistoryForSession(from:URL(fileURLWithPath:file.path), sessionId:"s")
                precondition(!stale.state.isActive)
            } else {
                let f = CodexFixture()
                let h = try FileHandle(forReadingFrom:file)
                f.sessionReadPositions["s"] = h.seekToEndOfFile(); f.sessionFileHandles["s"] = h
                f.loadRecentHistoryForSession(from:file, sessionId:"s")
                precondition(!f.state.isActive)
                let w = try FileHandle(forWritingTo:file); w.seekToEndOfFile(); w.write(full.suffix(5)); try w.close()
                f.readNewSessionData(sessionId:"s")
                precondition(f.state.isActive)
                try h.close()
                let fresh = CodexFixture(); fresh.loadRecentHistoryForSession(from:file, sessionId:"s")
                precondition(fresh.state.isActive)
                try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow: -301)], ofItemAtPath:file.path)
                let stale = CodexFixture(); stale.loadRecentHistoryForSession(from:URL(fileURLWithPath:file.path), sessionId:"s")
                precondition(!stale.state.isActive)
            }
        }
        for path in CommandLine.arguments.dropFirst() {
            let file = URL(fileURLWithPath: path)
            if file.lastPathComponent.hasPrefix("rollout-") {
                let f = CodexFixture(); f.loadRecentHistoryForSession(from: file, sessionId: "s")
                print("LIVE SNAPSHOT: \\(file.lastPathComponent) active=\\(f.state.isActive) tools=\\(f.state.activeTools.count)")
                // Copy only for the test: fresh mtime reproduces opening/importing without changing the user's log.
                let snapshotFolder = folder.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: snapshotFolder, withIntermediateDirectories: true)
                let snapshot = snapshotFolder.appendingPathComponent(file.lastPathComponent)
                try FileManager.default.copyItem(at: file, to: snapshot)
                try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: snapshot.path)
                let d = CodexFixture(); d.sessionsDir = snapshotFolder; d.scanForSessions()
                print("LIVE DISCOVERY WITH FRESH MTIME: \\(file.lastPathComponent) listed=\\(!d.availableSessions.isEmpty)")
            } else {
                let f = ClaudeFixture(); f.loadRecentHistoryForSession(from: file, sessionId: "s")
                print("LIVE SNAPSHOT: \\(file.lastPathComponent) active=\\(f.state.isActive) tools=\\(f.state.activeTools.count)")
            }
        }
        print("PASS: discovery excludes import/open/settings-only sessions; real Codex work, tools and questions preserved; restart and split JSONL/UTF-8")
    }
}
'''
swift = swift.replace('precondition(', 'check(')
with tempfile.TemporaryDirectory(prefix='clangnotch-activity-checks-') as folder:
    temp = Path(folder)
    (temp/'Checks.swift').write_text(swift)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    str(root/'ClangNotch/Models/AgentInputModels.swift'),
                    str(root/'ClangNotch/Models/ClaudeCodeModels.swift'),
                    str(root/'ClangNotch/Models/CodexModels.swift'),
                    str(root/'ClangNotch/Models/JSONLLineBuffer.swift'),
                    str(root/'ClangNotch/Models/CodexActivityScan.swift'),
                    str(root/'ClangNotch/Core/ClaudeCode/SessionLifecycle.swift'),
                    str(root/'ClangNotch/Core/ClaudeCode/ClaudeBackgroundShells.swift'),
                    str(root/'ClangNotch/Core/Settings/ShellWaitTime.swift'),
                    str(root/'ClangNotch/Models/UnseenTurns.swift'),
                    str(root/'ClangNotch/Core/Codex/CodexAppIPC.swift'),
                    str(temp/'Checks.swift'), '-o', str(temp/'checks')], check=True)
    subprocess.run([str(temp/'checks'), *sys.argv[1:]], check=True)
