//
//  ClaudeCodeModels.swift
//  ClangNotch
//
//  Created for Claude Code JSONL integration
//

import Foundation

// MARK: - Session Discovery

/// Represents an active Claude Code IDE session from ~/.claude/ide/*.lock
struct ClaudeSession: Identifiable, Codable, Equatable {
    var id: String { "\(ideName):\(workspaceFolders.first ?? "\(pid)")" }

    let pid: Int
    let workspaceFolders: [String]
    let ideName: String

    /// Real working directory of a terminal session. The project-dir name is a lossy
    /// encoding (both "/" and "_" become "-"), so `workspaceFolders` is kept in its
    /// lossy-decoded form for project-key lookup while the real path (from the JSONL
    /// `cwd` field) is stored here for display. Optional → absent in IDE lock files.
    var cwd: String? = nil

    /// SSH host alias for a session running on a remote server (fed by hook events over
    /// the reverse tunnel, not by a local JSONL). nil for every local session.
    var remoteHost: String? = nil

    /// Derived from workspace path for project JSONL lookup
    /// Claude Code uses path with "/" replaced by "-" as the project directory name
    var projectKey: String? {
        guard let workspace = workspaceFolders.first else { return nil }
        // Strip session fragment if present (e.g., /path#sessionId -> /path)
        let cleanPath = workspace.components(separatedBy: "#").first ?? workspace
        // Claude Code escapes the path by replacing every character that isn't an ASCII
        // letter/digit or "-" with "-". So "/", "_", ".", spaces, "~" all become "-".
        // e.g. /Users/foo/my_app -> -Users-foo-my-app
        return String(cleanPath.map { ch in
            (ch.isASCII && (ch.isLetter || ch.isNumber)) || ch == "-" ? ch : "-"
        })
    }

    /// Folder path for display and grouping: the real `cwd` when known, otherwise the
    /// workspace path with any session fragment stripped (e.g., /path#sessionId -> /path).
    var workspacePath: String? {
        if let cwd, !cwd.isEmpty { return cwd }
        guard let workspace = workspaceFolders.first else { return nil }
        return workspace.components(separatedBy: "#").first ?? workspace
    }

    /// Display name for UI (last folder component)
    var displayName: String {
        guard let workspacePath else { return L("알 수 없음", "Unknown") }
        return URL(fileURLWithPath: workspacePath).lastPathComponent
    }

    /// Terminal session ID extracted from workspace fragment (nil for IDE sessions)
    var terminalSessionId: String? {
        guard let workspace = workspaceFolders.first else { return nil }
        let parts = workspace.components(separatedBy: "#")
        return parts.count > 1 ? parts[1] : nil
    }
}

// MARK: - Token Usage

/// Token usage data from JSONL message.usage field
struct ClaudeTokenUsage: Equatable {
    var inputTokens: Int = 0
    var cacheReadInputTokens: Int = 0
    var cacheCreationInputTokens: Int = 0
}

// MARK: - Tool Execution

/// Represents a tool call in progress or completed
struct ClaudeToolExecution: Identifiable, Equatable {
    let id: String
    let toolName: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var isRunning: Bool { endTime == nil }

    // New fields from JSONL
    var description: String?
    /// Edit/Write's removed and added lines, for the 세션 화면.
    var change: ToolChange?

    /// The name the wings and lists show: an MCP tool without its "mcp__<server>__" prefix.
    /// The Claude app's own tools came through whole (mcp__ccd_turn__update_plan) and
    /// stretched the wings into a bar (2026-11-11). `toolName` stays whole for the logic.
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

    /// The one input worth showing next to a tool's name.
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

// MARK: - Subagent

/// A subagent a session started with its Agent tool, while it runs (서브에이전트 줄).
struct ClaudeSubagent: Identifiable, Equatable {
    /// Its agent id, as in its transcript's file name.
    let id: String
    /// The short task name the session gave it.
    let description: String
    /// "general-purpose", "Explore", a project agent's name.
    let agentType: String
    /// The session's own Agent tool call that waits for it; nil for one in the background
    /// (that call returned at once) or one started by another subagent.
    let awaitedToolUseId: String?
    /// The tool it is running; nil while it thinks.
    var tool: ClaudeToolExecution?
    /// When it started (its transcript's creation), where its row's tracing outline counts from.
    var startTime: Date? = nil
}

// MARK: - Todo Item

/// Claude Code todo item from TodoWrite tool
/// One line of the Current Tasks 카드: a TodoWrite entry, or a task from TaskCreate that
/// TaskUpdate then moves along by `taskId`.
struct ClaudeTodoItem: Identifiable, Equatable {
    let id = UUID()
    var content: String
    var status: TodoStatus
    /// TaskCreate's tool_use id, until its result names the task.
    var createdBy: String? = nil
    var taskId: String? = nil

    enum TodoStatus: String {
        case pending
        case inProgress = "in_progress"
        case completed
    }
}

// MARK: - Entrypoint (input environment)

/// Where the Claude Code input originated, from the JSONL top-level `entrypoint` field.
enum ClaudeEntrypoint: Equatable {
    case terminal   // "cli"
    case desktop    // "claude-desktop"
    case vscode     // "claude-vscode"
    case sdk        // "sdk-ts", "sdk-cli"
    case ssh        // remote server session (never read from JSONL)
    case unknown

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

// MARK: - Conversation Message

/// A single conversation message parsed from JSONL (user prompt or assistant text)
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

// MARK: - Interactive Input

struct ClaudeInputRequest: Identifiable, Equatable {
    let id: String
    let questions: [AgentInputQuestion]
    /// The Claude desktop app's next-step box (`mcp__ccd_turn__wrap_up` with an `ask`). Its
    /// tool result comes back at once, so only the user's next message ends it.
    var isWrapUp = false
    /// The box's explanation above its question.
    var recap: String?

    /// A box asking the user something, or nil for a plain recap. Its buttons only send a
    /// prepared message in the app, so the notch shows them without answering.
    static func wrapUp(id: String, input: Any?) -> ClaudeInputRequest? {
        // Most boxes with a question carry no `blocked` at all; only `ask` marks one.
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

// MARK: - Complete State

/// Complete Claude Code state for display
struct ClaudeCodeState: Equatable {
    var model: String = ""
    var cwd: String = ""
    var entrypoint: ClaudeEntrypoint = .unknown
    /// The session's name: one set with /rename or in the desktop app, else Claude's own.
    var title: String?
    /// The git branch its transcript lines carry (`gitBranch`), following a switch mid-session.
    var gitBranch: String?

    var tokenUsage: ClaudeTokenUsage = ClaudeTokenUsage()

    var activeTools: [ClaudeToolExecution] = []
    var recentTools: [ClaudeToolExecution] = []
    /// Subagents the session started that are still running, oldest first. A background one
    /// keeps working after the turn that started it has ended.
    var subagents: [ClaudeSubagent] = []

    /// Recent conversation messages (user prompts + assistant text), oldest first
    var recentMessages: [ClaudeMessage] = []

    var todos: [ClaudeTodoItem] = []

    var lastUpdateTime: Date?

    /// Questions waiting for answers, separate from tool execution approval.
    var pendingInputRequests: [ClaudeInputRequest] = []
    var isAwaitingInput: Bool { !pendingInputRequests.isEmpty }

    /// The next-step box of a turn that is still being written. Claude makes the box before
    /// its closing message, but the app draws it once the turn has ended, so it joins
    /// `pendingInputRequests` only then.
    var stagedWrapUp: ClaudeInputRequest?

    mutating func showStagedWrapUp() {
        guard let box = stagedWrapUp else { return }
        stagedWrapUp = nil
        if !pendingInputRequests.contains(where: { $0.id == box.id }) { pendingInputRequests.append(box) }
    }

    /// True when Claude is waiting for user permission to execute a tool
    var needsPermission: Bool = false

    /// True when Claude is actively generating a response (thinking)
    var isThinking: Bool = false

    /// When the current turn started (set on user/assistant activity, cleared on end_turn).
    /// nil = no turn in progress. Keeps the active indicator alive across silent
    /// thinking gaps where no JSONL is written.
    var turnStartTime: Date?

    // Convenience accessors
    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    /// True when the session is actively processing (thinking, running tools, or waiting
    /// on its subagents)
    var isActive: Bool { turnStartTime != nil || isThinking || hasActiveTools || !subagents.isEmpty }
}

// MARK: - Repository, worktree and branch

private let worktreeMarkers = ["/.claude/worktrees/", "/.worktrees/"]
private let jiraKeyPattern = try! NSRegularExpression(pattern: "[A-Z][A-Z0-9]+-[0-9]+")

/// The repository a session's folder belongs to, so a worktree's sessions sit with their
/// repository's: "/r/notch-app/.claude/worktrees/x" → "/r/notch-app"; a worktree beside it,
/// "/r/notch-app-APTS-1" (its `.git` file points into "/r/notch-app/.git/worktrees/"), → "/r/notch-app";
/// "/r/notch-app/core" → "/r/notch-app". A folder in no repository comes back unchanged.
func repositoryPath(_ path: String) -> String {
    for marker in worktreeMarkers {
        if let range = path.range(of: marker) { return String(path[..<range.lowerBound]) }
    }
    // A relative path ("", "Unknown") would be read against the app's own folder.
    guard path.hasPrefix("/") else { return path }
    if let cached = gitRoots[path] { return cached ?? path }
    let root = gitRoot(of: path)
    gitRoots[path] = .some(root)
    return root ?? path
}

// ponytail: never invalidated and main thread only (the session list); a folder that changes repository while the app runs keeps its first answer
private var gitRoots: [String: String?] = [:]

/// The main checkout of the repository holding `path`, from the nearest `.git` up the tree. A
/// `.git` file naming "<main>/.git/worktrees/<name>" is a linked worktree: its main checkout, if
/// that is still there (a worktree made on another Mac points at a path this one hasn't).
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
            // `worktree.useRelativePaths` writes the pointer relative to the worktree.
            let main = named.hasPrefix("/") ? named : folder.appendingPathComponent(named).standardizedFileURL.path
            return fm.fileExists(atPath: main) ? main : folder.path
        }
        folder.deleteLastPathComponent()
    }
    return nil
}

/// Rows in display order gathered under their folder, folders in the order they first appear:
/// a row that comes later than its folder's others joins them instead of opening a second one.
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

/// The folders the session list keeps folded, stored one path per line.
func collapsedFolders(_ stored: String) -> Set<String> {
    Set(stored.split(separator: "\n").map(String.init))
}

/// `stored` with `folder` folded if it was open, opened if it was folded.
// ponytail: a folder that never comes back stays listed; a few dozen paths at most
func togglingFolder(_ folder: String, in stored: String) -> String {
    var folders = collapsedFolders(stored)
    if folders.remove(folder) == nil { folders.insert(folder) }
    return folders.sorted().joined(separator: "\n")
}

/// The worktree a path is in: "/r/app/.claude/worktrees/x/sub" → "x"; nil outside a worktree.
func worktreeName(_ path: String) -> String? {
    for marker in worktreeMarkers {
        if let range = path.range(of: marker) {
            return path[range.upperBound...].split(separator: "/").first.map(String.init)
        }
    }
    return nil
}

/// A branch worth showing: nil for none, "" or a detached "HEAD".
func gitBranchName(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, raw != "HEAD" else { return nil }
    return raw
}

/// The Jira key a branch names, the last when it names several:
/// "feature/_APTS-1190/APTS-1234" → "APTS-1234", "fix/APTS-77-login" → "APTS-77", "main" → nil.
/// An all-caps word with a number reads as one too ("fix/UTF-8-bug" → "UTF-8").
func jiraKey(inBranch branch: String) -> String? {
    guard let match = jiraKeyPattern.matches(in: branch, range: NSRange(branch.startIndex..., in: branch)).last,
          let range = Range(match.range, in: branch) else { return nil }
    return String(branch[range])
}
