import SwiftUI

private func normalizedPath(_ path: String) -> String {
    guard !path.isEmpty else { return L("알 수 없음", "Unknown") }
    // 워크트리의 세션은 그 저장소의 세션과 함께 놓이고, 행에 어느 브랜치인지 나온다.
    return repositoryPath(URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path)
}

/// 같은 작업(`workGroupKey`: 티켓, 없으면 저장소)의 세션들.
private struct UnifiedWorkspaceGroup: Identifiable {
    let path: String
    var claude: [ClaudeSession] = []
    var codex: [CodexSession] = []

    var id: String { path }
    /// 세션마다 한 행(폴더 하나에 여러 개가 있을 수 있다).
    var rowID: String { (claude.first?.id ?? codex.first.map { "codex-\($0.id)" }) ?? path }
}

struct ClaudeSessionListView: View {
    @ObservedObject var manager: ClaudeCodeManager
    @ObservedObject var codexManager: CodexManager
    /// 행을 클릭하면 그 세션의 터미널이나 앱으로 간다.
    let onOpen: (SessionDetailTarget) -> Void
    /// 컨텍스트 메뉴 "세션 내용 보기": 세션 화면을 연다.
    let onSelect: (SessionDetailTarget) -> Void
    /// Claude 행의 컨텍스트 메뉴 "세션 종료".
    let onTerminate: (ClaudeSession) -> Void
    @State private var listAppearedAt = Date()
    /// 커서가 목록 위에 있는 동안 고정해 둔 행 순서. 행이 커서 밑에서 움직이지 않도록.
    @State private var frozenOrder: [String]?
    /// 이번에 사용자가 펼치거나 접은 프로젝트 줄. 목록을 다시 열면 기본값으로 돌아간다: 작업 중이거나 확인 필요인 세션이 있으면 펼침, 없으면 접힘.
    @State private var projectToggles: [String: Bool] = [:]
    /// "지난 세션"(이미 확인한 세션)을 펼쳐 둔 프로젝트. 노치를 열 때마다 접힌 채로 시작한다.
    @State private var openQuiet: Set<String> = []

    var body: some View {
        let groups = unifiedGroups

        Group {
            if groups.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "terminal")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(NotchPalette.accent)
                    Text(L("세션 없음", "Ready when you are"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L("작업 폴더에서 Claude Code나 Codex 세션을 시작하면 여기에 활동이 표시됩니다.", "Start a Claude Code or Codex session in your workspace. Its activity will appear here."))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let rows = frozen(groups.flatMap { group in
                    group.claude.map { UnifiedWorkspaceGroup(path: group.path, claude: [$0]) }
                        + group.codex.map { UnifiedWorkspaceGroup(path: group.path, codex: [$0]) }
                })
                let position = Dictionary(rows.enumerated().map { ($1.rowID, $0) }, uniquingKeysWith: { first, _ in first })
                // 프로젝트 줄 아래에 세션들이 매달린 형태, 작업(티켓, 없으면 저장소)마다 한 블록.
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(sectionedByFolder(rows, folder: \.path), id: \.folder) { section in
                        let expanded = projectExpanded(section.rows, toggled: projectToggles[section.folder], wantsLook: needsLook)
                        VStack(alignment: .leading, spacing: 6) {
                            ProjectHeader(path: section.folder, count: section.rows.count, expanded: expanded) {
                                // 화면에 다시 들어오는 행은 새 세션이 아니다: 부풀리는 효과를 주지 않는다.
                                listAppearedAt = Date()
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                    projectToggles[section.folder] = !expanded
                                }
                            }
                            .contextMenu {
                                Button(L("모두 확인함으로 표시", "Mark All as Seen")) { markSeen(section.rows) }
                                    .disabled(!section.rows.contains(where: isUnseen))
                            }
                            if expanded {
                                // 볼 것(작업 중·대기·확인 필요)은 위에, 이미 확인한 세션은 "지난 세션"으로 접는다.
                                let quiet = section.rows.filter { !needsLook($0) }
                                let quietOpen = openQuiet.contains(section.folder)
                                VStack(alignment: .leading, spacing: 6) {
                                    sessionRows(section.rows.filter(needsLook), position: position)
                                    if !quiet.isEmpty {
                                        QuietSessionsFold(count: quiet.count, open: quietOpen) {
                                            listAppearedAt = Date()
                                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                                if quietOpen { openQuiet.remove(section.folder) } else { openQuiet.insert(section.folder) }
                                            }
                                        }
                                        if quietOpen { sessionRows(quiet, position: position).opacity(0.8) }
                                    }
                                }
                                .padding(.leading, 10)
                            }
                        }
                    }
                }
                .onAppear { listAppearedAt = Date() }
                // 세션 화면을 열면 hover-exit 없이 목록이 제거된다.
                .onDisappear { frozenOrder = nil }
                .onHover { inside in
                    if inside {
                        frozenOrder = rows.map(\.rowID)
                    } else {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { frozenOrder = nil }
                    }
                }
            }
        }
    }

    private func sessionRows(_ rows: [UnifiedWorkspaceGroup], position: [String: Int]) -> some View {
        ForEach(rows, id: \.rowID) { row in
            VStack(spacing: 3) {
                UnifiedWorkspaceSessionRow(
                    group: row,
                    onOpen: onOpen, onSelect: onSelect, onTerminate: onTerminate,
                    manager: manager, codexManager: codexManager
                )
                SubagentRows(subagents: row.claude.first.flatMap { manager.sessionStates[$0.id]?.subagents } ?? [])
            }
            // 목록이 열릴 때 행이 차례로 올라온다(처음 여덟 개만: 그 뒤로는 기다림이 눈에 띈다). 목록이 이미 열려 있는 상태에서
            // 나중에 나타난 세션은 새 세션임을 알리려고 한 번 부풀어 오른다.
            .popIn(.rise, delay: Double(min(position[row.rowID] ?? 0, 8)) * 0.035)
            .newHighlight(cornerRadius: 9, active: Date().timeIntervalSince(listAppearedAt) > 0.6)
        }
    }

    /// 확인 필요: 끝난 턴을 아직 안 봤다(`UnseenTurns`).
    private func isUnseen(_ group: UnifiedWorkspaceGroup) -> Bool {
        group.claude.contains { manager.unseenTurns.contains($0.id) } || group.codex.contains { codexManager.isUnseen($0) }
    }

    /// 확인 필요: 사용자를 기다리거나 끝난 결과를 아직 안 봤다.
    private func needsCheck(_ group: UnifiedWorkspaceGroup) -> Bool {
        needsYou(group) || isUnseen(group)
    }

    /// 지금 볼 것이 있는 행: 작업 중이거나 확인 필요.
    private func needsLook(_ group: UnifiedWorkspaceGroup) -> Bool {
        isActive(group) || needsCheck(group)
    }

    private func markSeen(_ rows: [UnifiedWorkspaceGroup]) {
        for row in rows {
            row.claude.filter { manager.unseenTurns.contains($0.id) }.forEach { manager.acknowledge($0.id) }
            row.codex.filter(codexManager.isUnseen).forEach { codexManager.acknowledge($0.id) }
        }
    }

    private var unifiedGroups: [UnifiedWorkspaceGroup] {
        var grouped: [String: UnifiedWorkspaceGroup] = [:]

        for session in manager.availableSessions where AppSettings.shared.showSourceClaudeCode && !manager.isHidden(session.id) {
            let path = workGroupKey(branch: manager.sessionStates[session.id]?.gitBranch,
                                    sessionName: manager.sessionStates[session.id]?.title,
                                    repositoryPath: normalizedPath(session.workspacePath ?? ""))
            grouped[path, default: UnifiedWorkspaceGroup(path: path)].claude.append(session)
        }

        if AppSettings.shared.showSourceCodex {
            for session in codexManager.availableSessions {
                let path = workGroupKey(branch: session.gitBranch, sessionName: codexManager.threadNames[session.id],
                                        repositoryPath: normalizedPath(session.cwd))
                grouped[path, default: UnifiedWorkspaceGroup(path: path)].codex.append(session)
            }
        }

        // 작업 중인 폴더가 먼저, 이름순: 마지막 활동순으로 정렬하면 바쁜 두 행이 어느 쪽이든 한 줄 쓸 때마다 서로 자리를
        // 바꿨다. 유휴 폴더는 가장 최근 것이 먼저이며, 아무것도 쓰지 않으니 가만히 있는다. 동순위는 경로로 가른다.
        return grouped.values.sorted { lhs, rhs in
            // 사용자를 기다리는 세션이 있는 폴더가 먼저, 그다음 작업 중인 폴더.
            let lhsWaiting = needsYou(lhs), rhsWaiting = needsYou(rhs)
            if lhsWaiting != rhsWaiting { return lhsWaiting }
            let lhsActive = isActive(lhs), rhsActive = isActive(rhs)
            if lhsActive != rhsActive { return lhsActive }
            // 그다음 아직 안 본 결과가 있는 폴더.
            let lhsUnseen = isUnseen(lhs), rhsUnseen = isUnseen(rhs)
            if lhsUnseen != rhsUnseen { return lhsUnseen }
            if !lhsActive {
                let lhsActivity = latestActivity(for: lhs)
                let rhsActivity = latestActivity(for: rhs)
                if lhsActivity != rhsActivity { return lhsActivity > rhsActivity }
            }
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
    }

    /// 호버 중에는 고정한 순서를 유지한다. 그 뒤에 나타난 행은 맨 뒤로.
    private func frozen(_ rows: [UnifiedWorkspaceGroup]) -> [UnifiedWorkspaceGroup] {
        guard let frozenOrder else { return rows }
        let rank = Dictionary(frozenOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.enumerated()
            .sorted { (rank[$0.element.rowID] ?? Int.max, $0.offset) < (rank[$1.element.rowID] ?? Int.max, $1.offset) }
            .map(\.element)
    }

    /// 권한 요청이나 진짜 질문이 기다리는 중(남아 있는 다음 단계 박스는 세지 않는다).
    private func needsYou(_ group: UnifiedWorkspaceGroup) -> Bool {
        group.claude.contains { session in
            manager.sessionsNeedingPermission.contains { $0.id == session.id }
                || manager.sessionStates[session.id]?.pendingInputRequests.contains { !$0.isWrapUp } == true
        } || group.codex.contains { codexManager.sessionStates[$0.id]?.pendingInputRequest != nil }
    }

    private func isActive(_ group: UnifiedWorkspaceGroup) -> Bool {
        group.claude.contains { manager.sessionStates[$0.id]?.isActive == true }
            || group.codex.contains { codexManager.sessionStates[$0.id]?.isActive == true }
    }

    private func latestActivity(for group: UnifiedWorkspaceGroup) -> Date {
        var latest = Date.distantPast

        for session in group.claude {
            if let date = manager.sessionStates[session.id]?.lastUpdateTime {
                latest = max(latest, date)
            } else if let index = manager.availableSessions.firstIndex(of: session) {
                // Claude 의 발견 목록은 이미 최신순이며, 이번 실행에서 상태가 이벤트를 내지 않은 세션도 포함한다.
                latest = max(latest, Date.distantPast.addingTimeInterval(
                    Double(manager.availableSessions.count - index)
                ))
            }
        }

        for session in group.codex {
            latest = max(latest, codexManager.sessionStates[session.id]?.lastUpdateTime ?? session.timestamp)
        }
        return latest
    }

}

private struct UnifiedWorkspaceSessionRow: View {
    let group: UnifiedWorkspaceGroup
    let onOpen: (SessionDetailTarget) -> Void
    let onSelect: (SessionDetailTarget) -> Void
    let onTerminate: (ClaudeSession) -> Void
    @ObservedObject var manager: ClaudeCodeManager
    @ObservedObject var codexManager: CodexManager
    @ObservedObject private var settings = AppSettings.shared
    @State private var hovering = false
    /// 세션이 안전모(아이콘 모자)에 이르면 값을 올려 행을 다시 그린다.
    @State private var hatClock = 0

    private var claudeActive: Bool {
        group.claude.contains { manager.sessionStates[$0.id]?.isActive == true }
    }

    /// 설정 › 실험 기능 › "Claude 아이콘에 모자 씌우기": 작업 중인 세션의 모자. 닫힌 윙의 아이콘에서와 같다.
    private var claudeHat: ClaudeIconHat? {
        guard settings.experimentalClaudeIconHats else { return nil }
        _ = hatClock
        let now = Date()
        return group.claude.compactMap { manager.sessionStates[$0.id] }
            .filter(\.isActive)
            .compactMap { ClaudeIconHat.wearing($0, now: now) }
            .first
    }

    private var claudeHardhatDue: Date? {
        guard settings.experimentalClaudeIconHats else { return nil }
        let now = Date()
        return group.claude.compactMap { manager.sessionStates[$0.id] }
            .filter(\.isActive)
            .compactMap { ClaudeIconHat.hardhatDue($0, now: now) }
            .min()
    }

    /// 확인 필요: 끝난 턴을 아직 안 봤다. 작업 중이면 그쪽이 먼저 보인다.
    private var unseen: Bool {
        !claudeActive && !codexActive
            && (group.claude.contains { manager.unseenTurns.contains($0.id) } || group.codex.contains { codexManager.isUnseen($0) })
    }

    private var codexActive: Bool {
        group.codex.contains { codexManager.sessionStates[$0.id]?.isActive == true }
    }

    private var needsPermission: Bool {
        group.claude.contains { manager.sessionStates[$0.id]?.needsPermission == true }
    }

    private var awaitingAnswer: Bool {
        group.claude.contains { manager.sessionStates[$0.id]?.isAwaitingInput == true }
    }

    /// 세션이 지금 실행 중인 서브에이전트. 각각 아래에 자기 서브에이전트 줄도 있다.
    private var subagentCount: Int {
        group.claude.reduce(0) { $0 + (manager.sessionStates[$1.id]?.subagents.count ?? 0) }
    }

    private var preview: String? {
        if awaitingAnswer { return L("Claude: 답변 대기", "Claude: Waiting for your answer") }
        if needsPermission { return L("Claude: 권한 승인 대기", "Claude: Waiting for permission") }
        if let tool = group.claude.compactMap({ manager.sessionStates[$0.id]?.currentToolName }).first {
            return "Claude: \(tool)"
        }
        // 자체로 실행 중인 것이 없다: 세션은 자기가 시작한 서브에이전트를 기다리고 있다.
        if subagentCount > 0 {
            return L("Claude: 서브에이전트 \(subagentCount)개 실행 중",
                     subagentCount == 1 ? "Claude: running 1 subagent" : "Claude: running \(subagentCount) subagents")
        }
        if let tool = group.codex.compactMap({ codexManager.sessionStates[$0.id]?.currentToolName }).first {
            return "Codex: \(tool)"
        }
        if group.codex.contains(where: { codexManager.sessionStates[$0.id]?.isThinking == true }) {
            return L("Codex: 생각 중", "Codex: Thinking")
        }
        return nil
    }

    /// 곧 압축될 수 있음: 행의 세션 중 하나가 자동 압축에 가깝다. 그러면 미리보기 줄이 이것으로 끝나며, 주황색이다
    /// (`ContextCompaction`).
    private var compactionNote: (agent: String, text: String)? {
        for session in group.claude {
            if let use = manager.contextUse(for: session.id),
               ContextCompaction.isNear(.claude, used: use.used, limit: use.limit) {
                return ("Claude", ContextCompaction.note(used: use.used, limit: use.limit))
            }
        }
        for session in group.codex {
            if let usage = codexManager.sessionStates[session.id]?.tokenUsage,
               ContextCompaction.isNear(.codex, used: usage.contextTokens, limit: usage.modelContextWindow) {
                return ("Codex", ContextCompaction.note(used: usage.contextTokens, limit: usage.modelContextWindow))
            }
        }
        return nil
    }

    /// 미리보기 줄: 실행 중인 것, 또는 위 제목이 이미 그것이 아닐 때의 힌트. 압축이 가까우면 그 뒤에 이어지는 안내
    /// (실행 중인 것이 없으면 힌트 대신).
    private var subtitle: (text: String, warns: Bool)? {
        if let note = compactionNote {
            if let preview { return ("\(preview) · \(note.text)", true) }
            return ("\(note.agent): \(note.text)", true)
        }
        // 제목이 없으면 힌트가 이미 행의 이름이다.
        return (preview ?? (sessionTitle == nil ? nil : sessionHint)).map { ($0, needsPermission || awaitingAnswer) }
    }

    /// 아무것도 실행 중이 아닐 때 한 폴더의 행들을 구분한다: 세션의 마지막 프롬프트, 기록 어디에도 프롬프트가
    /// 없으면 그 id.
    private var sessionHint: String? {
        if let session = group.claude.first {
            if let prompt = manager.sessionStates[session.id]?.lastUserPrompt { return prompt }
            return manager.conversationId(for: session).map { String($0.prefix(8)) }
        }
        if let session = group.codex.first {
            return codexManager.sessionStates[session.id]?.lastUserPrompt ?? String(session.id.prefix(8))
        }
        return nil
    }

    /// 작업 중인 세션은 에이전트의 노치 글로우 색으로 윤곽이 그려진다.
    private var activeOutline: Color? {
        if claudeActive { return Color(red: 0.9, green: 0.4, blue: 0.1) }
        if codexActive { return Color(red: 0.2, green: 0.5, blue: 1.0) }
        return nil
    }

    /// 행의 작업이 시작된 때(가장 먼저 작업을 시작한 세션의 턴). 윤곽의 한 바퀴가 여기서부터 세므로, 작업 중인 행들이
    /// 다 같이 한 박자로 돌지 않는다.
    private var workStart: Date? {
        let claude = group.claude.compactMap { manager.sessionStates[$0.id] }.filter(\.isActive)
            .compactMap { $0.turnStartTime ?? $0.activeTools.first?.startTime }
        let codex = group.codex.compactMap { codexManager.sessionStates[$0.id] }.filter(\.isActive)
            .compactMap { $0.turnStartTime ?? $0.activeTools.first?.startTime }
        return (claude + codex).min()
    }

    private var isMuted: Bool {
        (group.claude.map(\.id) + group.codex.map(\.id)).contains(where: NotchSounds.isMuted)
    }

    /// 열린 노치가 할 일, 컨텍스트, 토큰을 보여 주는 세션.
    private var isSelected: Bool {
        group.claude.contains { $0.id == manager.selectedSession?.id }
    }

    var body: some View {
        Button {
            if let session = group.claude.first {
                manager.selectSession(session)
                onOpen(SessionDetailTarget(agent: .claude, sessionId: session.id))
            } else if let session = group.codex.first {
                codexManager.selectSession(session)
                onOpen(SessionDetailTarget(agent: .codex, sessionId: session.id))
            }
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    if !group.claude.isEmpty {
                        sourceIcon("ClaudeIcon", glow: .orange, active: claudeActive)
                            .overlay {
                                if let claudeHat {
                                    ClaudeIconHatView(hat: claudeHat)
                                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                                }
                            }
                            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: claudeHat)
                            // 생각만 하는 턴은 몇 분 동안 아무것도 바꾸지 않는다: 안전모에 이를 때까지 한 번만 잔다.
                            .task(id: claudeHardhatDue) {
                                guard let due = claudeHardhatDue else { return }
                                try? await Task.sleep(for: .seconds(due.timeIntervalSinceNow + 0.2))
                                if !Task.isCancelled { hatClock &+= 1 }
                            }
                    }
                    if !group.codex.isEmpty { sourceIcon("ChatGPTIcon", glow: .blue, active: codexActive) }
                }
                .frame(width: 26, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        // 위의 프로젝트 줄이 폴더 이름을 말하므로: 행은 세션 이름을 말한다.
                        Text(sessionTitle ?? sessionHint ?? displayName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        if unseen {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.green)
                                .help(L("끝난 결과를 아직 안 봤습니다", "You haven't looked at this result yet"))
                                .accessibilityLabel(L("확인 필요", "Not seen yet"))
                        }
                        // 출처 배지는 세션이 쓰는 모델 이름("Opus 5.5"): 에이전트는 아이콘과 색이 이미 말한다.
                        // 응답이 모델을 밝히기 전까지는 에이전트 이름(업스트림 b76fb09).
                        if let session = group.claude.first {
                            SourceBadge(label: manager.sessionStates[session.id].flatMap { ModelName.short($0.model) } ?? "Claude",
                                        color: .orange, active: claudeActive)
                        }
                        if let session = group.codex.first {
                            SourceBadge(label: codexManager.sessionStates[session.id].flatMap { ModelName.short($0.model) } ?? "Codex",
                                        color: .blue, active: codexActive)
                        }
                        if subagentCount > 0 {
                            // 서브에이전트 배지: 이 세션이 서브에이전트를 시작했고 그것들이 작업 중이다.
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.triangle.branch")
                                    .accessibilityHidden(true)
                                Text("\(subagentCount)")
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .fixedSize()
                            .help(L("서브에이전트 \(subagentCount)개 실행 중",
                                    subagentCount == 1 ? "Running 1 subagent" : "Running \(subagentCount) subagents"))
                        }
                        HStack(spacing: 3) {
                            Image(systemName: destination?.iconName ?? "macwindow")
                                .accessibilityHidden(true)
                            Text(destinationLabel)
                        }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.teal)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.teal.opacity(0.15), in: Capsule())
                            .fixedSize()
                    }
                    if let placeLabel {
                        HStack(spacing: 4) {
                            FolderElbow()
                                .stroke(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                                .frame(width: 7, height: 6)
                                // 받침(발)은 행이 아니라 글자의 한가운데에 놓인다.
                                .offset(y: -2.5)
                                .padding(.leading, 3)
                            if let repositoryName {
                                Text(repositoryName)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(.secondary)
                                    .fixedSize()
                            }
                            Text(placeLabel)
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let key = jiraKey(inBranch: placeLabel) {
                                PlanBadge(text: key, tint: .indigo)
                            }
                        }
                    }
                    if let subtitle {
                        Text(subtitle.text)
                            .font(.system(size: 11))
                            .foregroundColor(subtitle.warns ? .orange : .secondary)
                            .lineLimit(1)
                            .padding(.top, placeLabel == nil ? 0 : 3)
                    }
                }
                Spacer(minLength: 0)
                if isMuted {
                    Image(systemName: "bell.slash.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .help(L("소리 꺼둔 세션", "Sounds muted"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .background(NotchPalette.ink.opacity(isSelected ? (hovering ? 0.11 : 0.08) : (hovering ? 0.07 : 0.035)),
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                if let activeOutline {
                    TracingGlowOutline(cornerRadius: 9, color: activeOutline, since: workStart)
                } else if isSelected {
                    RoundedRectangle(cornerRadius: 9).stroke(Color.orange.opacity(0.35), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(L("세션으로 이동", "Go to session"))
        .contextMenu {
            ForEach(group.claude) { session in
                Button(L("세션 내용 보기", "Show Session Details")) {
                    manager.selectSession(session)
                    onSelect(SessionDetailTarget(agent: .claude, sessionId: session.id))
                }
                if let id = manager.conversationId(for: session) {
                    Button(L("Claude 세션 ID 복사 (\(id.prefix(8)))", "Copy Claude Session ID (\(id.prefix(8)))")) { copyToPasteboard(id) }
                }
                if manager.unseenTurns.contains(session.id) {
                    Button(L("확인함으로 표시", "Mark as Seen")) { manager.acknowledge(session.id) }
                }
                muteButton(session.id)
                Button(L("다음 명령까지 숨기기", "Hide Until Next Prompt")) { manager.hideUntilNextPrompt(session.id) }
                Divider()
                Button(L("세션 종료", "End Session"), role: .destructive) { onTerminate(session) }
                    .disabled(!SessionTermination.offersEnd(entrypoint: manager.sessionStates[session.id]?.entrypoint,
                                                            isRemote: session.remoteHost != nil))
            }
            ForEach(group.codex) { session in
                Button(L("세션 내용 보기", "Show Session Details")) {
                    codexManager.selectSession(session)
                    onSelect(SessionDetailTarget(agent: .codex, sessionId: session.id))
                }
                Button(L("Codex 세션 ID 복사 (\(session.id.prefix(8)))", "Copy Codex Session ID (\(session.id.prefix(8)))")) { copyToPasteboard(session.id) }
                if codexManager.isUnseen(session) {
                    Button(L("확인함으로 표시", "Mark as Seen")) { codexManager.acknowledge(session.id) }
                }
                muteButton(session.id)
            }
        }
    }

    private func muteButton(_ sessionId: String) -> some View {
        // `settings` 를 관찰해서 토글 직후 라벨이 바로 바뀐다.
        Button(NotchSounds.isMuted(sessionId) ? L("이 세션 소리 켜기", "Unmute This Session") : L("이 세션 소리 끄기", "Mute This Session")) {
            NotchSounds.toggleMute(sessionId)
        }
    }

    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    private var destination: SessionAppDestination? {
        if let session = group.codex.first {
            return codexManager.appDestination(for: session)
        }
        if let session = group.claude.first {
            return SessionAppDestination.claude(entrypoint: manager.sessionStates[session.id]?.entrypoint ?? .unknown, ideName: session.ideName)
        }
        return nil
    }

    private var destinationLabel: String {
        if let host = group.claude.first?.remoteHost ?? group.codex.first?.remoteHost { return "SSH · \(host)" }
        return destination?.label ?? group.claude.first?.ideName ?? "app"
    }

    /// 세션의 이름, 있으면 행의 제목(위의 프로젝트 줄이 작업이나 저장소를 말한다).
    private var sessionTitle: String? {
        if let session = group.claude.first { return manager.sessionStates[session.id]?.title }
        if let session = group.codex.first { return codexManager.threadNames[session.id] }
        return nil
    }

    private var displayName: String {
        // 티켓으로 묶인 행: 묶음 줄이 이미 티켓을 말하므로 저장소 이름.
        if let repositoryName { return repositoryName }
        let name = URL(fileURLWithPath: group.path).lastPathComponent
        return name.isEmpty ? group.path : name
    }

    private var repositoryName: String? {
        repositoryLabel(repository: normalizedPath(group.claude.first?.workspacePath ?? group.codex.first?.cwd ?? ""),
                        groupKey: group.path)
    }

    /// 세션이 저장소 어디에서 작업하는지: 브랜치, 없으면 워크트리의 폴더 이름(SSH 세션이나 git 정보가 없는 Codex
    /// 세션에는 브랜치가 없다).
    private var placeLabel: String? {
        if let session = group.claude.first {
            return manager.sessionStates[session.id]?.gitBranch ?? worktreeName(session.workspacePath ?? "")
        }
        if let session = group.codex.first {
            return session.gitBranch ?? worktreeName(session.cwd)
        }
        return nil
    }

    private func sourceIcon(_ name: String, glow: Color, active: Bool) -> some View {
        Image(name)
            .resizable()
            .foregroundColor(NotchPalette.ink)
            .frame(width: 12, height: 12)
            .opacity(active ? 1 : 0.55)
            .shadow(color: active ? glow.opacity(0.8) : .clear, radius: 4)
    }
}

/// 서브에이전트 줄: Claude 세션이 실행 중인 서브에이전트들. 세션 줄 아래에 매달린다. 보여 주기만 한다.
/// 어디로 가는 것은 세션의 행이 맡는다.
private struct SubagentRows: View {
    let subagents: [ClaudeSubagent]
    @ObservedObject private var settings = AppSettings.shared
    /// Current Tasks 카드가 "+N개 더" 앞에 나열하는 만큼.
    private let limit = 4

    var body: some View {
        if !subagents.isEmpty {
            VStack(spacing: 3) {
                ForEach(subagents.prefix(limit)) { subagent in
                    // 작은 크기의 작업 중 세션 줄: 켜진 Claude 아이콘, 하는 일 위에 이름, 그리고 윤곽이 도는 효과(서브에이전트가
                    // 작업하는 동안만 행이 보인다).
                    HStack(spacing: 6) {
                        FolderElbow()
                            .stroke(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                            .frame(width: 7, height: 6)
                            .offset(y: -2.5)
                        Image("ClaudeIcon")
                            .resizable()
                            .foregroundColor(NotchPalette.ink)
                            .frame(width: 10, height: 10)
                            .shadow(color: Color.orange.opacity(0.8), radius: 3)
                            // 아이콘 모자: 서브에이전트는 날개의 복사본처럼 프로펠러를 쓴다(업스트림 d72352e).
                            .overlay {
                                if settings.experimentalClaudeIconHats {
                                    ClaudeIconHatView(hat: .propeller, iconSize: 10)
                                }
                            }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(subagent.description.isEmpty ? subagent.agentType : subagent.description)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                if !subagent.description.isEmpty, !subagent.agentType.isEmpty {
                                    Text(subagent.agentType)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundColor(.orange)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1.5)
                                        .background(Color.orange.opacity(0.18), in: Capsule())
                                        .fixedSize()
                                }
                            }
                            Text(activity(of: subagent))
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .padding(.vertical, 6)
                    .background(NotchPalette.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                    .overlay { TracingGlowOutline(cornerRadius: 7, color: Color(red: 0.9, green: 0.4, blue: 0.1),
                                                  since: subagent.startTime) }
                    .help(subagent.agentType)
                }
                if subagents.count > limit {
                    Text(L("+\(subagents.count - limit)개 더", "+\(subagents.count - limit) more"))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // 이름 아래: 행 패딩, 꺾임, 아이콘, 그리고 그 간격.
                        .padding(.leading, 39)
                }
            }
            // 세션 자신의 텍스트 아래로 들여쓴다.
            .padding(.leading, 18)
        }
    }

    /// 서브에이전트가 실행 중인 도구와 대상, 또는 생각 중이라는 것.
    private func activity(of subagent: ClaudeSubagent) -> String {
        guard let tool = subagent.tool else { return L("생각 중", "Thinking") }
        return [tool.displayName, tool.description ?? tool.argument].compactMap { $0 }.joined(separator: " · ")
    }
}

/// 프로젝트 안에서 이미 확인한 세션을 접어 두는 줄: "지난 세션 N개".
private struct QuietSessionsFold: View {
    let count: Int
    let open: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 7, weight: .bold))
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 10)
                    .accessibilityHidden(true)
                Text(L("지난 세션 \(count)개", "\(count) seen session\(count == 1 ? "" : "s")"))
                    .font(.system(size: 10, weight: .medium))
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tertiary)
        .padding(.leading, 2)
        .accessibilityValue(open ? L("펼침", "Expanded") : L("접힘", "Collapsed"))
    }
}

/// 프로젝트 줄: 세션 줄 블록의 작업(티켓, 없으면 저장소), 그리고 세션이 몇 개인지.
private struct ProjectHeader: View {
    let path: String
    let count: Int
    let expanded: Bool
    /// 아래 세션을 접거나 연다.
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 10)
                    .accessibilityHidden(true)
                Image(systemName: "folder.fill")
                    .font(.system(size: 10))
                    .accessibilityHidden(true)
                Text(name)
                    .font(.system(size: 11, weight: .bold))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(NotchPalette.ink.opacity(0.08), in: Capsule())
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.leading, 2)
        .help(path)
        .accessibilityValue(expanded ? L("펼침", "Expanded") : L("접힘", "Collapsed"))
    }

    private var name: String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? path : name
    }
}

/// 세션 제목 아래에 브랜치나 워크트리 줄을 매다는 └.
private struct FolderElbow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return path
    }
}

private struct SourceBadge: View {
    let label: String
    let color: Color
    let active: Bool

    var body: some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 4, height: 4)
            Text(label)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundColor(color.opacity(active ? 1 : 0.75))
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(color.opacity(active ? 0.18 : 0.08), in: Capsule())
    }
}
