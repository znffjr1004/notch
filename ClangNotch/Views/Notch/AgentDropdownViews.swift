import SwiftUI

/// 윙 크기의 에이전트 로고: Claude는 고유 색, Codex는 흰색 틴트.
private struct AgentIcon: View {
    let agent: PermissionRequestItem.Agent

    var body: some View {
        Group {
            if agent == .claude {
                Image("ClaudeIcon").resizable()
            } else {
                Image("ChatGPTIcon").resizable().foregroundColor(NotchPalette.ink)
            }
        }
        .frame(width: 13, height: 13)
    }
}

struct DropdownButton: View {
    let title: String
    let tint: Color
    var filled = false
    /// 확대된 질문 드롭다운은 모든 것을 이만큼 크게 그린다.
    var scale: CGFloat = 1
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11 * scale, weight: .semibold))
                .foregroundColor(filled ? .black : tint)
                .padding(.horizontal, 12 * scale)
                .padding(.vertical, 5 * scale)
                .background(Capsule().fill(filled ? tint.opacity(hovering ? 1 : 0.9) : NotchPalette.ink.opacity(hovering ? 0.16 : 0.09)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// 닫기 알약: 드롭다운의 X. 첫 클릭은 아무것도 닫지 않고, 왼쪽으로 열리며 선택지가 둘인
/// 캡슐이 된다. 창만 닫기는 X가 있던 자리에 오므로 같은 자리를 두 번 눌러도
/// 드롭다운이 접힐 뿐이다. 커서가 캡슐을 벗어나면 다시 X로 접힌다.
/// X는 호출한 쪽의 전경색을 쓴다.
struct DismissPill: View {
    @Binding var expanded: Bool
    /// 확대된 질문 드롭다운은 모든 것을 이만큼 크게 그린다.
    var scale: CGFloat = 1
    /// 창만 닫기: 드롭다운을 접고 알림은 남긴다.
    let onCollapse: () -> Void
    /// 알림도 지우기: 알림까지 지운다.
    let onClear: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .trailing) {
            if expanded {
                HStack(spacing: 0) {
                    DismissPillOption(title: L("알림도 지우기", "Clear notice too"), scale: scale, action: onClear)
                        .help(L("알림도 지웁니다 — 다시 뜨지 않습니다", "Clears the notice too — it won't come back"))
                    Rectangle()
                        .fill(NotchPalette.ink.opacity(0.14))
                        .frame(width: 1, height: 12 * scale)
                    DismissPillOption(title: L("창만 닫기", "Close only"), scale: scale, action: onCollapse)
                        .help(L("알림 접기 — 질문 대기는 유지됩니다", "Collapse — the question stays pending"))
                }
                .background(NotchPalette.ink.opacity(0.09))
                .clipShape(Capsule())
                // 고르지 않고 캡슐을 벗어나면 X로 되돌아간다.
                .onHover { inside in
                    guard !inside else { return }
                    withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchCloseAnimation) { expanded = false }
                }
                .transition(reduceMotion ? .opacity : .scale(scale: 0.4, anchor: .trailing).combined(with: .opacity))
            } else {
                Button {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchOpenSpring) { expanded = true }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10 * scale))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("닫기", "Dismiss"))
                .transition(.opacity)
            }
        }
    }
}

/// 열린 닫기 알약의 한쪽 절반. 평소 크기에서는 X의 프레임만큼 높아서
/// 헤더의 높이가 유지된다.
private struct DismissPillOption: View {
    let title: String
    let scale: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10 * scale, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.85))
                .fixedSize()
                .padding(.horizontal, 9 * scale)
                .frame(height: 22 * scale)
                .background(NotchPalette.ink.opacity(hovering ? 0.08 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// 권한 드롭다운에서 펼친 본문의 아래끝이 스크롤 상자 안에서 어디 있는지.
private struct PermissionEndKey: PreferenceKey {
    static let space = "permissionText"
    static let defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
}

/// 권한 드롭다운: 한 번에 도구 승인 하나씩, 오래된 것부터, 요청이 에이전트 자체 대화상자로
/// 돌아가기까지 남은 시간과 함께.
struct PermissionDropdownView: View {
    let item: PermissionRequestItem
    let position: Int
    let total: Int
    let accent: Color
    /// 에이전트 자체 프롬프트가 보이는 곳: 터미널 또는 GUI 앱.
    var inTerminal = true
    /// 전체 보기를 눌렀다: 본문 전체가 보이고, 끝까지 읽어야 허용이 된다.
    var expanded = false
    var onExpand: () -> Void = {}
    let onDecide: (PermissionRequestCenter.Decision) -> Void
    @State private var timeLeft: CGFloat = 1
    @State private var seenEnd = false
    /// 이 요청이 처음 그려진 때. 앞 요청(시간 초과나 터미널에서 답해 사라진)을 누르려던 클릭이
    /// 바뀐 직후의 허용에 떨어질 수 있다(업스트림 1042ffb).
    @State private var shownAt = Date()
    static let clickGuard: TimeInterval = 0.5
    /// 설정 › 에이전트 › 보안: 위험을 아는 사람은 위험 표시나 읽지 않은 명령도 허용할 수 있다.
    @ObservedObject private var settings = AppSettings.shared

    /// 위험 상자 아래에서는 낮춰서, 드롭다운이 `maximumPeekHeight` 안에 들게 한다.
    private var expandedHeight: CGFloat { item.risks.isEmpty ? 150 : 90 }
    private var text: PermissionText { item.text }
    private var blockedByRisk: Bool { !item.risks.isEmpty && !settings.permissionAllowFlagged }
    private var canAllow: Bool {
        !blockedByRisk && (text.isWhole || settings.permissionAllowUnread || (expanded && seenEnd && !text.isTooLong))
    }
    /// 항상 허용은 규칙을 저장해 이후 같은 명령을 묻지 않게 하므로, 위험 표시가 뜬 요청에는 스위치와
    /// 상관없이 내놓지 않는다(우리 포크).
    private var canAllowAlways: Bool { item.canAlwaysAllow && canAllow && item.risks.isEmpty }
    private var clickSettled: Bool { Date().timeIntervalSince(shownAt) >= Self.clickGuard }
    private static let warning = Color(red: 1, green: 0.42, blue: 0.36)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                AgentIcon(agent: item.agent)
                Text("Permission")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                Text(item.projectName)
                    .font(.system(size: 11))
                    .foregroundColor(NotchPalette.ink.opacity(0.55))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if total > 1 {
                    Text("\(position)/\(total)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(NotchPalette.ink.opacity(0.55))
                }
            }
            .popIn()

            if !item.risks.isEmpty { riskBanner }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.toolName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(accent)
                if !text.full.isEmpty { detailText }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NotchPalette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .popIn(delay: 0.035)

            HStack(spacing: 8) {
                Button { onDecide(.terminal) } label: {
                    Label(inTerminal ? L("터미널에서", "In terminal") : L("GUI에서", "In app"),
                          systemImage: inTerminal ? "terminal" : "macwindow")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("노치에서 답하지 않고 에이전트의 승인 창으로 넘기기", "Leave this one to the agent's own approval prompt"))
                Spacer(minLength: 0)
                DropdownButton(title: L("거부", "Deny"), tint: NotchPalette.ink.opacity(0.85)) { onDecide(.deny) }
                if canAllowAlways {
                    DropdownButton(title: L("항상 허용", "Always allow"), tint: accent) {
                        if canAllowAlways, clickSettled { onDecide(.allowAlways) }
                    }
                    .help(L("허용하고, Claude Code가 제안한 규칙을 저장해 다음부터 묻지 않음",
                            "Allow, and save the rule Claude Code suggested so it stops asking"))
                }
                DropdownButton(title: L("허용", "Allow"), tint: accent, filled: true) {
                    if canAllow, clickSettled { onDecide(.allow) }
                }
                .disabled(!canAllow)
                .opacity(canAllow ? 1 : 0.35)
                .help(canAllow ? "" : blockedByRisk
                      ? L("위험 표시가 뜬 요청은 터미널에서 확인해 주세요", "Check a flagged request in the terminal")
                      : text.isTooLong
                      ? L("명령이 너무 길어 노치에서는 허용할 수 없습니다 (보안)", "The command is too long to allow from the notch (security)")
                      : L("전체 보기로 끝까지 본 뒤 허용할 수 있습니다", "Show all of it, to the end, before allowing"))
                .newHighlight(cornerRadius: 12, delay: 0.25)
            }
            .popIn(delay: 0.07)

            // 대기 시간 동안 줄어든다. 비어 있으면 에이전트가 자체 프롬프트에서 대신 묻는다.
            Capsule()
                .fill(accent.opacity(0.55))
                .frame(height: 2)
                .scaleEffect(x: timeLeft, anchor: .leading)
                .onAppear {
                    let remaining = max(0, PermissionRequestCenter.waitLimit - Date().timeIntervalSince(item.receivedAt))
                    timeLeft = remaining / PermissionRequestCenter.waitLimit
                    withAnimation(.linear(duration: remaining)) { timeLeft = 0 }
                }
        }
        .padding(.top, 10)
    }

    /// 여기서 허용할 수 없는 이유를 쉬운 말로.
    private var riskBanner: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(item.risks, id: \.self) { risk in
                Label(risk.reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Self.warning)
            }
            if !settings.permissionAllowFlagged {
                Text(L("노치에서는 허용할 수 없습니다. 터미널에서 확인해 주세요.",
                       "Can't be allowed from the notch. Check it in the terminal."))
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.6))
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .popIn(delay: 0.02)
    }

    @ViewBuilder
    private var detailText: some View {
        let font = Font.system(size: 11, design: .monospaced)
        let ink = NotchPalette.ink.opacity(0.88)
        if text.isWhole {
            // 줄 제한 없음: 줄바꿈은 상자를 키울 뿐 아무것도 숨기지 않는다.
            Text(text.full)
                .font(font)
                .foregroundColor(ink)
                .fixedSize(horizontal: false, vertical: true)
        } else if expanded && !text.isTooLong {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(text.lines.enumerated()), id: \.offset) { number, line in
                        HStack(alignment: .top, spacing: 6) {
                            Text("\(number + 1)")
                                .foregroundColor(NotchPalette.ink.opacity(0.35))
                                .frame(width: 24, alignment: .trailing)
                            Text(line.isEmpty ? " " : line)
                                .foregroundColor(ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(font)
                    }
                    // 이 아래끝이 상자 안에 들어오면 마지막 줄까지 본 것이다.
                    Color.clear.frame(height: 1)
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: PermissionEndKey.self,
                                                   value: proxy.frame(in: .named(PermissionEndKey.space)).maxY)
                        })
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.visible)
            .coordinateSpace(name: PermissionEndKey.space)
            .frame(height: expandedHeight)
            .onPreferenceChange(PermissionEndKey.self) { bottom in
                if bottom <= expandedHeight + 1 { seenEnd = true }
            }
            // 다 읽은 뒤에도 자리를 지켜, 재어 둔 드롭다운 높이가 그대로 맞게 한다.
            Text(L("↓ 끝까지 내려 보면 허용할 수 있습니다", "↓ Scroll to the end to allow"))
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.5))
                .opacity(seenEnd || settings.permissionAllowUnread ? 0 : 1)
        } else {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(text.preview.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(font)
                        .foregroundColor(ink)
                        .lineLimit(1)
                }
                if text.isTooLong, settings.permissionAllowUnread {
                    EmptyView()
                } else if text.isTooLong {
                    Text(L("… 너무 길어 노치에서는 허용할 수 없음(보안) · 터미널에서 확인", "… Too long to allow here (security) · check in the terminal"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                        .padding(.top, 2)
                } else {
                    Button(action: onExpand) {
                        Text(L("… \(text.lines.count > 1 ? "\(text.lines.count)줄" : "\(text.full.count)자") · 전체 보기",
                               "… \(text.lines.count > 1 ? "\(text.lines.count) lines" : "\(text.full.count) chars") · Show all"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(accent)
                            .padding(.top, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// 다음 단계 드롭다운: Claude 데스크톱 앱의 다음 단계 박스로, 권한 드롭다운처럼 그린다.
/// 버튼은 앱에서 준비된 메시지를 보내므로, 여기서는 각 버튼이 무엇을 말할지 보여 줄 뿐이고
/// `onPick`이 설정되지 않은 한 답하는 방법은 앱 자체다.
struct WrapUpDropdownView: View {
    let request: ClaudeInputRequest
    let projectName: String
    let accent: Color
    let openTitle: String
    let onOpen: () -> Void
    /// 닫기 알약: 열려 있는지, 그리고 그 창만 닫기와 알림도 지우기.
    @Binding var dismissOpen: Bool
    let onDismiss: () -> Void
    let onClear: () -> Void
    /// 세션의 다음 단계 훅이 노치에서 기다리는 동안 설정된다(설정 › 실험 기능):
    /// 버튼을 누를 수 있고 선택은 Claude로 간다.
    var onPick: ((AgentInputOption) -> Void)? = nil

    var body: some View {
        let question = request.questions.first
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                AgentIcon(agent: .claude)
                Text("Next step")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                Text(projectName)
                    .font(.system(size: 11))
                    .foregroundColor(NotchPalette.ink.opacity(0.55))
                    .lineLimit(1)
                Spacer(minLength: 0)
                DismissPill(expanded: $dismissOpen, onCollapse: onDismiss, onClear: onClear)
                    .foregroundColor(NotchPalette.ink.opacity(0.55))
            }
            .popIn()

            VStack(alignment: .leading, spacing: 4) {
                if let recap = request.recap, !recap.isEmpty {
                    Text(recap)
                        .font(.system(size: 11))
                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                        .lineLimit(3)
                }
                Text(question?.question ?? "")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.92))
                    .lineLimit(3)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NotchPalette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .popIn(delay: 0.035)

            HStack(spacing: 6) {
                // 앱의 버튼: 가리키면 각 버튼이 보내는 메시지가 보인다. 노치가 답할 수 있을 때까지는
                // 레이블이고, 그 뒤에는 에이전트 색의 버튼이다.
                ForEach(Array((question?.options ?? []).enumerated()), id: \.offset) { _, option in
                    Button { onPick?(option) } label: {
                        Text(option.label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(onPick == nil ? NotchPalette.ink.opacity(0.7) : accent)
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(onPick == nil ? .clear : accent.opacity(0.14)))
                            .overlay(Capsule().stroke(onPick == nil ? NotchPalette.ink.opacity(0.18) : accent.opacity(0.55)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(onPick == nil)
                    .help(option.description)
                }
                Spacer(minLength: 0)
                // 완료 드롭다운처럼 채우되, 옆의 버튼이 눌러야 할 대상이면 그렇지 않다.
                DropdownButton(title: openTitle, tint: accent, filled: onPick == nil, action: onOpen)
                    .newHighlight(cornerRadius: 12, delay: 0.25)
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 10)
        .id(request.id)
    }
}

/// 세션의 이름과 폴더: 드롭다운 머리가 이름을 진하게, 폴더를 옆에 흐리게 그린다(업스트림 71eb58e·fa65540 의 최소판).
struct SessionLabel: Equatable {
    var title: String?
    var folder: String
    /// 한 줄 문자열이 필요한 곳(다음 단계 드롭다운)용 "제목 · 폴더".
    var joined: String { [title, folder].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
}

struct SessionLabelText: View {
    let label: SessionLabel
    var size: CGFloat = 12
    /// 드롭다운의 제목: 세션 이름은 진하게, 옆의 폴더는 덜 흐리게.
    var prominent = false

    var body: some View {
        let hasTitle = !(label.title ?? "").isEmpty
        HStack(spacing: 6) {
            if let title = label.title, hasTitle {
                Text(title).fontWeight(.semibold).foregroundColor(NotchPalette.ink.opacity(prominent ? 1 : 0.75))
            }
            if !label.folder.isEmpty {
                Text(label.folder)
                    .fontWeight(prominent && !hasTitle ? .semibold : .regular)
                    .foregroundColor(NotchPalette.ink.opacity(prominent ? (hasTitle ? 0.7 : 1) : 0.45))
            }
        }
        .font(.system(size: size))
        .lineLimit(1)
    }
}

/// 완료 드롭다운: 한 턴이 어떻게 끝났는지, 그리고 터미널이나 앱으로 돌아가는 길.
struct DoneDropdownView: View {
    let agent: PermissionRequestItem.Agent
    let projectName: SessionLabel
    let turn: CompletedTurn
    let accent: Color
    var openTitle = L("터미널 열기", "Open terminal")
    let onOpen: () -> Void

    private var elapsedText: String? {
        guard let elapsed = turn.elapsed, elapsed >= 1 else { return nil }
        let seconds = Int(elapsed.rounded())
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                // 윙의 Done 마크를 크게 그린 것: 링, 체크, 한 번의 팝.
                DoneCheckmarkView(color: accent, size: 34)
                    .padding(.top, 1)

                // 머리는 세션 이름(업스트림 fa65540): 체크 마크가 이미 "끝남"을 말한다. 세션을 모르면 "Done".
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        AgentIcon(agent: agent)
                        if projectName.joined.isEmpty {
                            Text("Done")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(accent)
                        } else {
                            SessionLabelText(label: projectName, size: 15, prominent: true)
                        }
                        Spacer(minLength: 0)
                        if let elapsedText {
                            Text(elapsedText)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundColor(NotchPalette.ink.opacity(0.55))
                        }
                    }
                    Text(turn.headline ?? L("작업을 마쳤습니다.", "Finished."))
                        .font(.system(size: 12.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.8))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .popIn()

            HStack {
                Spacer(minLength: 0)
                DropdownButton(title: openTitle, tint: accent, filled: true, action: onOpen)
                    .newHighlight(cornerRadius: 12, delay: 0.25)
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 10)
        .id(turn.id)
    }
}
