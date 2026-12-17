//
//  ClaudeCodeModels.swift
//  ClangNotch
//
//  Claude Code JSONL 연동용으로 작성
//

import Foundation

// MARK: - 세션 탐색

/// ~/.claude/ide/*.lock 의 활성 Claude Code IDE 세션을 나타낸다
struct ClaudeSession: Identifiable, Codable, Equatable {
    var id: String { "\(ideName):\(workspaceFolders.first ?? "\(pid)")" }

    let pid: Int
    let workspaceFolders: [String]
    let ideName: String

    /// 터미널 세션의 실제 작업 디렉터리. 프로젝트 디렉터리 이름은 손실 인코딩이라
    /// ("/"와 "_"가 모두 "-"가 됨) `workspaceFolders`는 프로젝트 키 조회용으로 손실
    /// 디코딩된 형태를 유지하고, 표시용 실제 경로(JSONL `cwd` 필드)는 여기에 저장한다.
    /// Optional → IDE lock 파일에는 없다.
    var cwd: String? = nil

    /// 원격 서버에서 실행 중인 세션의 SSH 호스트 별칭(로컬 JSONL이 아니라 역방향 터널로
    /// 들어온 훅 이벤트로 채워짐). 로컬 세션은 항상 nil.
    var remoteHost: String? = nil

    /// 워크스페이스 경로에서 파생, 프로젝트 JSONL 조회용
    /// Claude Code는 경로의 "/"를 "-"로 바꾼 것을 프로젝트 디렉터리 이름으로 쓴다
    var projectKey: String? {
        guard let workspace = workspaceFolders.first else { return nil }
        // 세션 프래그먼트가 있으면 제거 (예: /path#sessionId -> /path)
        let cleanPath = workspace.components(separatedBy: "#").first ?? workspace
        // Claude Code는 ASCII 영문자·숫자나 "-"가 아닌 모든 문자를 "-"로 바꿔 경로를 이스케이프한다.
        // 따라서 "/", "_", ".", 공백, "~" 모두 "-"가 된다.
        // 예: /Users/foo/my_app -> -Users-foo-my-app
        return String(cleanPath.map { ch in
            (ch.isASCII && (ch.isLetter || ch.isNumber)) || ch == "-" ? ch : "-"
        })
    }

    /// 표시·그룹화용 폴더 경로: 알고 있으면 실제 `cwd`, 아니면 세션 프래그먼트를 뺀
    /// 워크스페이스 경로 (예: /path#sessionId -> /path).
    var workspacePath: String? {
        if let cwd, !cwd.isEmpty { return cwd }
        guard let workspace = workspaceFolders.first else { return nil }
        return workspace.components(separatedBy: "#").first ?? workspace
    }

    /// UI 표시 이름 (마지막 폴더 구성요소)
    var displayName: String {
        guard let workspacePath else { return L("알 수 없음", "Unknown") }
        return URL(fileURLWithPath: workspacePath).lastPathComponent
    }

    /// 워크스페이스 프래그먼트에서 추출한 터미널 세션 ID (IDE 세션은 nil)
    var terminalSessionId: String? {
        guard let workspace = workspaceFolders.first else { return nil }
        let parts = workspace.components(separatedBy: "#")
        return parts.count > 1 ? parts[1] : nil
    }
}

// MARK: - 토큰 사용량

/// JSONL message.usage 필드의 토큰 사용량 데이터
struct ClaudeTokenUsage: Equatable {
    var inputTokens: Int = 0
    var cacheReadInputTokens: Int = 0
    var cacheCreationInputTokens: Int = 0
}

// MARK: - 도구 실행

/// 진행 중이거나 완료된 도구 호출을 나타낸다
struct ClaudeToolExecution: Identifiable, Equatable {
    let id: String
    let toolName: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var isRunning: Bool { endTime == nil }

    // JSONL의 새 필드
    var description: String?
    /// Edit/Write의 삭제·추가 줄 수, 세션 화면용.
    var change: ToolChange?

    /// 날개와 목록에 보여 주는 이름: "mcp__<server>__" 접두사를 뗀 MCP 도구 이름.
    /// Claude 앱 자체 도구는 전체 이름(mcp__ccd_turn__update_plan)으로 들어와
    /// 날개가 막대처럼 늘어났다 (2026-11-11). 로직에는 `toolName`을 그대로 쓴다.
    var displayName: String {
        guard toolName.hasPrefix("mcp__"), let cut = toolName.range(of: "__", options: .backwards),
              cut.lowerBound > toolName.index(toolName.startIndex, offsetBy: 3) else { return toolName }
        return String(toolName[cut.upperBound...])
    }

    var durationMs: Int? {
        guard let end = endTime else { return nil }
        return Int(end.timeIntervalSince(startTime) * 1000)
    }

    var formattedDuration: String {
        guard let ms = durationMs else {
            let elapsed = Int(Date().timeIntervalSince(startTime) * 1000)
            return formatMs(elapsed)
        }
        return formatMs(ms)
    }

    private func formatMs(_ ms: Int) -> String {
        if ms < 1000 {
            return "\(ms)ms"
        } else if ms < 60000 {
            return String(format: "%.1fs", Double(ms) / 1000.0)
        } else {
            let seconds = ms / 1000
            let minutes = seconds / 60
            let remainingSeconds = seconds % 60
            return "\(minutes)m \(remainingSeconds)s"
        }
    }

    /// 도구 이름 옆에 보여 줄 만한 입력 하나.
    static func argument(from input: Any?) -> String? {
        guard let input = input as? [String: Any] else { return nil }

        if let pattern = input["pattern"] as? String { return pattern }
        if let command = input["command"] as? String { return String(command.prefix(50)) }
        if let filePath = input["file_path"] as? String { return URL(fileURLWithPath: filePath).lastPathComponent }
        if let query = input["query"] as? String { return String(query.prefix(50)) }
        if let prompt = input["prompt"] as? String { return String(prompt.prefix(50)) }

        return nil
    }
}

// MARK: - 서브에이전트

/// 세션이 Agent 도구로 시작한 서브에이전트, 실행되는 동안 (서브에이전트 줄).
struct ClaudeSubagent: Identifiable, Equatable {
    /// 서브에이전트의 에이전트 ID, 트랜스크립트 파일 이름에 쓰인 그대로.
    let id: String
    /// 세션이 붙여 준 짧은 작업 이름.
    let description: String
    /// "general-purpose", "Explore", 프로젝트 에이전트의 이름.
    let agentType: String
    /// 서브에이전트를 기다리는 세션 자신의 Agent 도구 호출; 백그라운드 서브에이전트(그 호출이
    /// 즉시 반환됨)나 다른 서브에이전트가 시작한 것이면 nil.
    let awaitedToolUseId: String?
    /// 실행 중인 도구; 생각 중이면 nil.
    var tool: ClaudeToolExecution?
    /// 시작 시각(트랜스크립트 생성 시점), 그 행의 추적 윤곽선이 여기서부터 시간을 센다.
    var startTime: Date? = nil
}

/// Claude가 백그라운드에서 돌리는 셸: `run_in_background` Bash(또는 타임아웃으로 넘어간 포그라운드 호출)나 Monitor.
/// 호출 결과가 시작하고, 그 task id에 status를 담은 `<task-notification>`이 끝낸다(`ClaudeBackgroundShells`).
struct ClaudeBackgroundShell: Identifiable, Equatable {
    /// 알림이 가리키는 task id(`b…`).
    let id: String
    let isMonitor: Bool
    let startTime: Date
    /// Bash 셸의 출력 파일. 수정 시각이 그 셸의 마지막 출력이다.
    let outputFile: String?
    /// 마지막으로 출력한 때: Monitor 이벤트 줄의 시각, 또는 출력 파일의 수정 시각.
    var lastOutput: Date?
    /// 아직 세션의 끝난 턴을 발표하지 못하게 붙잡고 있는지. 기다림이 다하면 false(`ClaudeBackgroundShells.releasesWait`).
    var holdsDone = true

    /// 세션이 이 셸을 기다리는 동안 닫힌 날개의 라벨: 시작부터 잰 "Shell" 또는 "Monitor".
    var asTool: ClaudeToolExecution {
        ClaudeToolExecution(id: id, toolName: isMonitor ? "Monitor" : "Shell", argument: nil, startTime: startTime)
    }
}

// MARK: - 할 일 항목

/// TodoWrite 도구에서 온 Claude Code 할 일 항목
/// Current Tasks 카드의 한 줄: TodoWrite 항목, 또는 TaskCreate로 만든 작업을
/// TaskUpdate가 `taskId`로 이어서 갱신한 것.
struct ClaudeTodoItem: Identifiable, Equatable {
    let id = UUID()
    var content: String
    var status: TodoStatus
    /// TaskCreate의 tool_use id, 결과가 작업 이름을 알려 줄 때까지.
    var createdBy: String? = nil
    var taskId: String? = nil

    enum TodoStatus: String {
        case pending
        case inProgress = "in_progress"
        case completed
    }
}

// MARK: - 진입점 (입력 환경)

/// Claude Code 입력이 시작된 곳, JSONL 최상위 `entrypoint` 필드 기준.
enum ClaudeEntrypoint: Equatable {
    case terminal   // "cli"
    case desktop    // "claude-desktop"
    case vscode     // "claude-vscode"
    case sdk        // "sdk-ts", "sdk-cli", Orca 봇 자동 실행
    case ssh        // 원격 서버 세션 (JSONL에서는 읽지 않음)
    case unknown

    /// Orca 봇의 자동 실행("Look around" 등)은 entrypoint 가 사람이 쓰는 Orca 터미널과 같은 "orca"라
    /// 봇 폴더(`~/.orca/bots/<봇>`)에서 도는지로 가려 헤드리스 실행으로 친다.
    init(raw: String, cwd: String?) {
        if raw == "orca", cwd?.contains("/.orca/bots/") == true { self = .sdk } else { self.init(raw: raw) }
    }

    init(raw: String) {
        switch raw {
        case "cli": self = .terminal
        case "claude-desktop": self = .desktop
        case "claude-vscode": self = .vscode
        case "sdk-ts", "sdk-cli", "sdk": self = .sdk
        default: self = .unknown
        }
    }
}

// MARK: - 대화 메시지

/// JSONL에서 파싱한 단일 대화 메시지 (사용자 프롬프트 또는 어시스턴트 텍스트)
struct ClaudeMessage: Identifiable, Equatable {
    enum Role: String { case user, assistant }

    let id: UUID
    let role: Role
    let text: String

    init(role: Role, text: String) {
        self.id = UUID()
        self.role = role
        self.text = text
    }
}

// MARK: - 대화형 입력

struct ClaudeInputRequest: Identifiable, Equatable {
    let id: String
    let questions: [AgentInputQuestion]
    /// Claude 데스크톱 앱의 다음 단계 상자(`ask`가 있는 `mcp__ccd_turn__wrap_up`). 도구 결과가
    /// 즉시 돌아오므로 사용자의 다음 메시지만이 이를 끝낸다.
    var isWrapUp = false
    /// 질문 위에 있는 상자의 설명.
    var recap: String?

    /// 사용자에게 무언가를 묻는 상자, 단순 요약이면 nil. 버튼은 앱에서 준비된 메시지를
    /// 보낼 뿐이라 노치는 응답 없이 버튼만 보여 준다.
    static func wrapUp(id: String, input: Any?) -> ClaudeInputRequest? {
        // 질문이 있는 상자는 대부분 `blocked`가 아예 없고, `ask`만 그것을 표시한다.
        guard let raw = input as? [String: Any], let ask = raw["ask"] as? String,
              !ask.isEmpty else { return nil }
        let options = (raw["actions"] as? [[String: Any]] ?? []).compactMap { action -> AgentInputOption? in
            guard let label = action["label"] as? String else { return nil }
            return AgentInputOption(label: label, description: action["message"] as? String ?? "")
        }
        var request = ClaudeInputRequest(id: id, questions: [
            AgentInputQuestion(header: "Next step", question: ask, options: options)
        ])
        request.isWrapUp = true
        request.recap = raw["recap"] as? String
        return request
    }

    private init(id: String, questions: [AgentInputQuestion]) {
        self.id = id
        self.questions = questions
    }

    init(id: String, input: Any?) {
        self.id = id
        let raw = input as? [String: Any]
        questions = (raw?["questions"] as? [[String: Any]] ?? []).compactMap { question in
            guard let text = question["question"] as? String else { return nil }
            let options = (question["options"] as? [[String: Any]] ?? []).compactMap { option -> AgentInputOption? in
                guard let label = option["label"] as? String else { return nil }
                return AgentInputOption(label: label, description: option["description"] as? String ?? "")
            }
            return AgentInputQuestion(header: question["header"] as? String ?? "Question",
                                      question: text, options: options,
                                      multiSelect: question["multiSelect"] as? Bool ?? false)
        }
    }
}

// MARK: - 전체 상태

/// 표시용 전체 Claude Code 상태
struct ClaudeCodeState: Equatable {
    var model: String = ""
    var cwd: String = ""
    var entrypoint: ClaudeEntrypoint = .unknown
    /// 세션 이름: /rename이나 데스크톱 앱에서 설정한 것, 없으면 Claude 자체 이름.
    var title: String?
    /// 트랜스크립트 줄이 담고 있는 git 브랜치(`gitBranch`), 세션 도중 전환도 따라간다.
    var gitBranch: String?

    var tokenUsage: ClaudeTokenUsage = ClaudeTokenUsage()

    var activeTools: [ClaudeToolExecution] = []
    var recentTools: [ClaudeToolExecution] = []
    /// 세션이 시작해 아직 실행 중인 서브에이전트, 오래된 순. 백그라운드 서브에이전트는
    /// 시작한 턴이 끝난 뒤에도 계속 일한다.
    var subagents: [ClaudeSubagent] = []
    /// 세션이 시작해 아직 실행 중인 백그라운드 셸, 오래된 순.
    var backgroundShells: [ClaudeBackgroundShell] = []
    /// 끝난 턴이 백그라운드 셸을 기다리기 시작한 때. 기다리는 것이 없으면 nil. 그동안 세션은 서브에이전트를
    /// 기다릴 때처럼 작업 중으로 친다.
    var shellWaitSince: Date?

    /// 최근 대화 메시지 (사용자 프롬프트 + 어시스턴트 텍스트), 오래된 순
    var recentMessages: [ClaudeMessage] = []

    /// 마지막 사용자 프롬프트. 제목이 없는 세션의 행 이름이다. `recentMessages`는 30개만 들고 있어서 긴 턴이면
    /// 프롬프트가 밀려나므로 따로 둔다.
    var lastUserPrompt: String?

    var todos: [ClaudeTodoItem] = []

    var lastUpdateTime: Date?

    /// 답변을 기다리는 질문, 도구 실행 승인과는 별개.
    var pendingInputRequests: [ClaudeInputRequest] = []
    var isAwaitingInput: Bool { !pendingInputRequests.isEmpty }

    /// 아직 쓰는 중인 턴의 다음 단계 상자. Claude는 마무리 메시지보다 먼저 상자를 만들지만
    /// 앱은 턴이 끝난 뒤에야 그리므로, 그때에야 `pendingInputRequests`에
    /// 합류한다.
    var stagedWrapUp: ClaudeInputRequest?

    mutating func showStagedWrapUp() {
        guard let box = stagedWrapUp else { return }
        stagedWrapUp = nil
        if !pendingInputRequests.contains(where: { $0.id == box.id }) { pendingInputRequests.append(box) }
    }

    /// Claude가 도구 실행 권한을 사용자에게 기다리는 중이면 true
    var needsPermission: Bool = false

    /// Claude가 응답을 적극적으로 생성(생각) 중이면 true
    var isThinking: Bool = false

    /// 현재 턴이 시작된 시각 (사용자/어시스턴트 활동 시 설정, end_turn 시 해제).
    /// nil = 진행 중인 턴 없음. JSONL이 기록되지 않는 조용한 생각 구간
    /// 에서도 활성 표시를 유지한다.
    var turnStartTime: Date?

    // 편의 접근자
    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    /// 세션이 적극적으로 처리 중(생각, 도구 실행, 서브에이전트나 백그라운드 셸 대기)이면 true
    var isActive: Bool {
        turnStartTime != nil || isThinking || hasActiveTools || !subagents.isEmpty || shellWaitSince != nil
    }

    /// `now`에 끝나는 턴: 백그라운드 셸이 그 Done을 붙잡는지, `shellWaitSince`를 시작하거나 유지한다. 기다림은 이 셸들을
    /// 기다린 첫 턴부터 잰다. 그래서 1분마다 Claude를 깨우는 Monitor가 기다림을 늘릴 수 없다. 이미 끝난 셸의 기다림이
    /// 남아 있으면(그 알림이 시작한 턴이 새 셸을 띄운 경우) 새로 시작한다. 안 그러면 새 셸이 옛 시계를 물려받아 날개가
    /// 몇 분 일찍 접힌다.
    mutating func waitOnShells(at now: Date) -> Bool {
        let holding = backgroundShells.filter(\.holdsDone)
        if holding.isEmpty {
            shellWaitSince = nil
        } else if let since = shellWaitSince, holding.contains(where: { $0.startTime <= since }) {
            // 같은 기다림이 이어진다.
        } else {
            shellWaitSince = now
        }
        return !holding.isEmpty
    }
}

// MARK: - 저장소, 워크트리, 브랜치

private let worktreeMarkers = ["/.claude/worktrees/", "/.worktrees/"]
private let jiraKeyPattern = try! NSRegularExpression(pattern: "[A-Z][A-Z0-9]+-[0-9]+")

/// 세션 폴더가 속한 저장소, 워크트리의 세션이 그 저장소의 세션과 함께 놓이게 한다:
/// "/r/notch-app/.claude/worktrees/x" → "/r/notch-app"; 옆에 둔 워크트리
/// "/r/notch-app-APTS-1"(`.git` 파일이 "/r/notch-app/.git/worktrees/"를 가리킴)도 → "/r/notch-app";
/// "/r/notch-app/core" → "/r/notch-app". 저장소에 속하지 않은 폴더는 그대로 반환한다.
func repositoryPath(_ path: String) -> String {
    for marker in worktreeMarkers {
        if let range = path.range(of: marker) { return String(path[..<range.lowerBound]) }
    }
    // 상대 경로("", "Unknown")는 앱 자신의 폴더 기준으로 읽힐 것이다.
    guard path.hasPrefix("/") else { return path }
    if let cached = gitRoots[path] { return cached ?? path }
    let root = gitRoot(of: path)
    gitRoots[path] = .some(root)
    return root ?? path
}

// ponytail: 무효화하지 않고 메인 스레드 전용(세션 목록); 앱이 도는 동안 저장소가 바뀐 폴더는 처음 답을 유지한다
private var gitRoots: [String: String?] = [:]

/// `path`가 속한 저장소의 메인 체크아웃, 트리를 올라가며 가장 가까운 `.git`에서 찾는다.
/// "<main>/.git/worktrees/<name>"을 가리키는 `.git` 파일은 연결된 워크트리이며, 그 메인 체크아웃이
/// 아직 있으면 그것을 돌려준다 (다른 Mac에서 만든 워크트리는 이 Mac에 없는 경로를 가리킨다).
private func gitRoot(of path: String) -> String? {
    let fm = FileManager.default
    var folder = URL(fileURLWithPath: path).standardizedFileURL
    while folder.path != "/" {
        let git = folder.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: git.path, isDirectory: &isDirectory) {
            guard !isDirectory.boolValue,
                  let pointer = try? String(contentsOf: git, encoding: .utf8),
                  let start = pointer.range(of: "gitdir:")?.upperBound,
                  let range = pointer.range(of: "/.git/worktrees/", range: start..<pointer.endIndex) else { return folder.path }
            let named = pointer[start..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            // `worktree.useRelativePaths`는 포인터를 워크트리 기준 상대 경로로 기록한다.
            let main = named.hasPrefix("/") ? named : folder.appendingPathComponent(named).standardizedFileURL.path
            return fm.fileExists(atPath: main) ? main : folder.path
        }
        folder.deleteLastPathComponent()
    }
    return nil
}

/// 폴더별로 모은 표시 순서의 행들, 폴더는 처음 나타난 순서대로:
/// 폴더의 다른 행보다 뒤에 오는 행은 새 그룹을 열지 않고 그 폴더에 합류한다.
struct FolderSection<Row> {
    let folder: String
    var rows: [Row]
}

func sectionedByFolder<Row>(_ rows: [Row], folder: (Row) -> String) -> [FolderSection<Row>] {
    var sections: [FolderSection<Row>] = []
    var index: [String: Int] = [:]
    for row in rows {
        let key = folder(row)
        if let at = index[key] {
            sections[at].rows.append(row)
        } else {
            index[key] = sections.count
            sections.append(FolderSection(folder: key, rows: [row]))
        }
    }
    return sections
}

/// 프로젝트 줄이 펼쳐져 있는가: 사용자가 이번에 직접 펼치거나 접었으면 그대로, 아니면 볼 세션(작업 중·확인 필요)이
/// 있을 때만.
func projectExpanded<Row>(_ rows: [Row], toggled: Bool?, wantsLook: (Row) -> Bool) -> Bool {
    toggled ?? rows.contains(where: wantsLook)
}

/// 경로가 속한 워크트리: "/r/app/.claude/worktrees/x/sub" → "x"; 워크트리 밖이면 nil.
func worktreeName(_ path: String) -> String? {
    for marker in worktreeMarkers {
        if let range = path.range(of: marker) {
            return path[range.upperBound...].split(separator: "/").first.map(String.init)
        }
    }
    return nil
}

/// 보여 줄 만한 브랜치: 없음, "" 또는 분리된 "HEAD"이면 nil.
func gitBranchName(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, raw != "HEAD" else { return nil }
    return raw
}

/// 브랜치 이름이 가리키는 Jira 키, 여러 개면 마지막 것:
/// "feature/_APTS-1190/APTS-1234" → "APTS-1234", "fix/APTS-77-login" → "APTS-77", "main" → nil.
/// 숫자가 붙은 대문자 단어도 키로 읽는다 ("fix/UTF-8-bug" → "UTF-8").
func jiraKey(inBranch branch: String) -> String? {
    guard let match = jiraKeyPattern.matches(in: branch, range: NSRange(branch.startIndex..., in: branch)).last,
          let range = Range(match.range, in: branch) else { return nil }
    return String(branch[range])
}

private let parentKeyPattern = try! NSRegularExpression(pattern: "(?:^|/)_([A-Z][A-Z0-9]+-[0-9]+)(?:/|$)")
private let crewLeadPattern = try! NSRegularExpression(pattern: "^(?:lead|arch)-([A-Z][A-Z0-9]+-[0-9]+)$")
private let crewProbePattern = try! NSRegularExpression(pattern: "^probe-([A-Z][A-Z0-9]+-[0-9]+)-.+$")

/// 세션 목록에서 세션을 묶는 작업. 세션 크루(티켓 하나에 리드·설계 세션과 레포별 하위 작업 세션)가 티켓 하나로 모인다:
/// ⓪ 조사 세션의 이름("probe-APTS-1294-mq-server": 남의 체크아웃이나 브랜치 없는 임시 워크트리에서 뜨므로 브랜치보다 먼저)
/// ① 부모 티켓의 브랜치("feature/_APTS-1294/APTS-1301" → "APTS-1294") ② 리드·설계 세션의 이름("lead-APTS-1294",
/// 그 폴더는 저장소가 아니어서 브랜치가 없다) ③ 브랜치의 Jira 키 ④ 저장소 경로.
func workGroupKey(branch: String?, sessionName: String?, repositoryPath: String) -> String {
    func captured(_ pattern: NSRegularExpression, in text: String) -> String? {
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
    if let sessionName, let key = captured(crewProbePattern, in: sessionName) { return key }
    if let branch, let parent = captured(parentKeyPattern, in: branch) { return parent }
    if let sessionName, let key = captured(crewLeadPattern, in: sessionName) { return key }
    return branch.flatMap(jiraKey(inBranch:)) ?? repositoryPath
}

/// 행에 붙이는 저장소 이름: 티켓으로 묶인 행만. 저장소로 묶인 행은 위의 묶음 줄이 이미 그 저장소를 말한다.
func repositoryLabel(repository: String, groupKey: String) -> String? {
    repository == groupKey ? nil : URL(fileURLWithPath: repository).lastPathComponent
}
