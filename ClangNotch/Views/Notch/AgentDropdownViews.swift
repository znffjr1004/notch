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
    /// 날개 헤더에서는 캡슐이 왼쪽으로 열릴 수 없다(카메라가 있다): 대신 X 아래에 매달리고, 창만 닫기가
    /// 오른쪽 끝에 온다(업스트림 1855f27·1155f68).
    var dropsDown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if dropsDown { droppingDown } else { openingLeft }
    }

    private var xButton: some View {
        Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchOpenSpring) { expanded.toggle() }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10 * scale, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(NotchPalette.ink.opacity(expanded ? 0.14 : 0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L("닫기", "Dismiss"))
    }

    private var droppingDown: some View {
        xButton
            .overlay(alignment: .topTrailing) {
                if expanded {
                    // 왼쪽으로 열릴 때의 캡슐을 X 아래에 매단다: 창만 닫기가 X 바로 아래.
                    HStack(spacing: 0) {
                        DismissPillOption(title: L("알림도 지우기", "Clear notice too"), scale: scale, action: onClear)
                        Rectangle()
                            .fill(NotchPalette.ink.opacity(0.14))
                            .frame(width: 1, height: 12 * scale)
                        DismissPillOption(title: L("창만 닫기", "Close only"), scale: scale, action: onCollapse)
                    }
                    .fixedSize()
                    // 아래 본문 글자 위에서 비치지 않게 불투명하게.
                    .background(Capsule().fill(NotchPalette.ink.opacity(0.09)).background(Capsule().fill(NotchPalette.inkInverse)))
                    .overlay(Capsule().stroke(NotchPalette.ink.opacity(0.14)))
                    .clipShape(Capsule())
                    // offset 이 아니라 X 아래에 배치한다: offset 은 hover 영역을 X 위에 남겨, X 에서 캡슐로
                    // 커서를 옮기는 것이 캡슐을 벗어난 것으로 읽혀 접혔다.
                    .alignmentGuide(.top) { $0[.top] - 26 }
                    .onHover { inside in
                        guard !inside else { return }
                        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchCloseAnimation) { expanded = false }
                    }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.4, anchor: .topTrailing).combined(with: .opacity))
                }
            }
    }

    private var openingLeft: some View {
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
    // 판정 체크(run_permission_decision_checks.py)는 위의 text … clickSettled 구간을 Foundation 만으로 잘라
    // 컴파일한다: Color 를 쓰는 줄은 이 아래에 둔다.
    static let warning = Color(red: 1, green: 0.42, blue: 0.36)
    /// 허용의 파랑(업스트림 1855f27 의 사용자 선택): 어느 에이전트가 묻든 같다.
    static let allowBlue = Color(red: 0.04, green: 0.52, blue: 1.0)

    /// 누가 묻는지와 몇 번째인지는 날개 헤더(`PermissionPeekHeader`)에, 남은 시간은 허용 버튼 자체에 있다.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(item.toolName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                Text(item.projectName)
                    .font(.system(size: 12))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .popIn()

            if !item.risks.isEmpty { riskBanner }

            if !text.full.isEmpty {
                VStack(alignment: .leading, spacing: 3) { detailText }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NotchPalette.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .popIn(delay: 0.035)
            }

            HStack(spacing: 6) {
                PeekBarButton(title: inTerminal ? L("터미널에서", "In terminal") : L("GUI에서", "In app"),
                              icon: inTerminal ? "terminal" : "macwindow", style: .ghost) { onDecide(.terminal) }
                    // 네 칸이면 똑같이 나눈 몫으로는 "터미널에서" 가 잘린다: 이때만 글자 폭을 먼저 받는다.
                    .fixedSize(horizontal: canAllowAlways, vertical: false)
                    .help(L("노치에서 답하지 않고 에이전트의 승인 창으로 넘기기", "Leave this one to the agent's own approval prompt"))
                PeekBarButton(title: L("거부", "Deny")) { onDecide(.deny) }
                // 우리 포크: 거부와 허용 사이. 권한 드롭다운 내용 폭 450pt 에 네 버튼이 들어간다.
                if canAllowAlways {
                    PeekBarButton(title: L("항상 허용", "Always allow"), style: .tint(accent)) {
                        if canAllowAlways, clickSettled { onDecide(.allowAlways) }
                    }
                    .help(L("허용하고, Claude Code가 제안한 규칙을 저장해 다음부터 묻지 않음",
                            "Allow, and save the rule Claude Code suggested so it stops asking"))
                }
                allowButton
                    .frame(minWidth: 140)
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 6)
    }

    /// 허용: 남은 시간만큼 채워지고(요청이 에이전트 프롬프트로 돌아갈 때 비워진다), 잠겼으면 그 이유를
    /// 두세 마디로 보인다.
    private var allowButton: some View {
        Button { if canAllow, clickSettled { onDecide(.allow) } } label: {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(canAllow ? Self.allowBlue.opacity(0.35) : NotchPalette.ink.opacity(0.07))
                // 잠겨 있어도 그려 둔다(숨겨서): 끝까지 읽어 풀린 뒤에 넣으면 이미 0 으로 가는 애니메이션의
                // 끝값을 읽어 빈 채로 보인다.
                GeometryReader { geometry in
                    Rectangle().fill(Self.allowBlue).frame(width: geometry.size.width * timeLeft)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(canAllow ? 1 : 0)
                HStack(spacing: 5) {
                    if canAllow {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let left = Int(max(0, PermissionRequestCenter.waitLimit - context.date.timeIntervalSince(item.receivedAt)).rounded(.up))
                            Text(L("허용 (\(left)초)", "Allow (\(left)s)")).monospacedDigit()
                        }
                    } else {
                        Image(systemName: "lock.fill").font(.system(size: 10, weight: .semibold))
                        Text(lockReason)
                    }
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(canAllow ? .white : NotchPalette.ink.opacity(0.4))
                .frame(maxWidth: .infinity)
            }
            .frame(height: 32)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!canAllow)
        .help(canAllow ? "" : blockedByRisk
              ? L("위험 표시가 뜬 요청은 터미널에서 확인해 주세요", "Check a flagged request in the terminal")
              : text.isTooLong
              ? L("명령이 너무 길어 노치에서는 허용할 수 없습니다 (보안)", "The command is too long to allow from the notch (security)")
              : L("전체 보기로 끝까지 본 뒤 허용할 수 있습니다", "Show all of it, to the end, before allowing"))
        .onAppear {
            let remaining = max(0, PermissionRequestCenter.waitLimit - Date().timeIntervalSince(item.receivedAt))
            timeLeft = remaining / PermissionRequestCenter.waitLimit
            withAnimation(.linear(duration: remaining)) { timeLeft = 0 }
        }
    }

    /// 허용이 꺼진 이유, 버튼에 들어가게 짧게. 툴팁이 길게 말한다.
    private var lockReason: String {
        if blockedByRisk { return L("터미널에서 확인", "Check in terminal") }
        if text.isTooLong { return L("너무 길어 불가", "Too long") }
        return L("끝까지 보면 허용", "Read it all first")
    }

    /// 왜 위험한지, 표시마다 빨간 칩 하나.
    private var riskBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(item.risks, id: \.self) { risk in
                Label(risk.reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(Self.warning)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Self.warning.opacity(0.16), in: Capsule())
            }
        }
        .popIn(delay: 0.02)
    }

    @ViewBuilder
    private var detailText: some View {
        let font = Font.system(size: 11.5, design: .monospaced)
        let ink = NotchPalette.ink.opacity(0.9)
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
    let projectName: SessionLabel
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

    /// 에이전트, "다음 단계", 닫기 알약은 날개 헤더(`AskPeekHeader`)에 있다.
    var body: some View {
        let question = request.questions.first
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                if let recap = request.recap, !recap.isEmpty {
                    if !projectName.joined.isEmpty { SessionLabelText(label: projectName, size: 11) }
                    Text(recap)
                        .font(.system(size: 12.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.55))
                        .lineSpacing(2)
                        .lineLimit(3)
                }
                Text(question?.question ?? "")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .popIn(delay: 0.035)

            HStack(spacing: 6) {
                // 앱의 버튼: 가리키면 각 버튼이 보내는 메시지가 보인다. 노치가 답할 수 있을 때까지는
                // 잠긴 모양이고, 그 뒤에는 에이전트 색의 버튼이다.
                ForEach(Array((question?.options ?? []).enumerated()), id: \.offset) { _, option in
                    PeekBarButton(title: option.label, style: onPick == nil ? .locked : .tint(accent)) { onPick?(option) }
                        .disabled(onPick == nil)
                        .help(option.description)
                }
                PeekBarButton(title: openTitle, style: .ghost, action: onOpen)
                    .frame(maxWidth: 96)
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 6)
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

/// 확인 필요 드롭다운: 턴이 훅 질문 없이 채팅으로 묻는 질문으로 끝났을 때(업스트림 5526678). 답은 세션에서
/// 입력하므로 버튼은 그 세션으로 가는 길 하나다.
struct ChatQuestionDropdownView: View {
    let item: ChatQuestionCenter.Item
    let projectName: SessionLabel
    let accent: Color
    let openTitle: String
    let openIcon: String
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    if !projectName.joined.isEmpty {
                        SessionLabelText(label: projectName, size: 15, prominent: true)
                    }
                    ChatQuestionTag(accent: accent, size: 10, height: 18)
                }
                Text(item.question)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(NotchPalette.ink)
                    .lineSpacing(2)
                    .lineLimit(4)
                if !item.choices.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(item.choices.enumerated()), id: \.offset) { _, choice in
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Circle()
                                    .fill(accent.opacity(0.7))
                                    .frame(width: 4, height: 4)
                                Text(choice)
                                    .font(.system(size: 12))
                                    .foregroundColor(NotchPalette.ink.opacity(0.75))
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .popIn()

            PeekBarButton(title: openTitle, icon: openIcon, glass: true, action: onOpen)
                .newHighlight(cornerRadius: 10, delay: 0.25)
                .popIn(delay: 0.07)
        }
        .padding(.top, 8)
        .id(item.id)
    }
}

/// 열린 노치 Agents 탭의 NEEDS YOU 카드에 놓이는 채팅 질문.
struct ChatQuestionCardView: View {
    let item: ChatQuestionCenter.Item
    let projectName: SessionLabel
    let accent: Color
    let openTitle: String
    let openIcon: String
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if !projectName.joined.isEmpty {
                    SessionLabelText(label: projectName, size: 12, prominent: true)
                }
                ChatQuestionTag(accent: accent, size: 9.5, height: 16)
            }
            Text(item.question)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.92))
                .lineLimit(3)
            if !item.choices.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(item.choices.prefix(3).enumerated()), id: \.offset) { _, choice in
                        Text(choice)
                            .font(.system(size: 11.5))
                            .foregroundColor(NotchPalette.ink.opacity(0.7))
                            .lineLimit(1)
                    }
                }
            }
            Button(action: onOpen) {
                Label(openTitle, systemImage: openIcon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
            .buttonStyle(NotchHoverButtonStyle())
        }
    }
}

/// "채팅으로 질문" 꼬리표.
private struct ChatQuestionTag: View {
    let accent: Color
    let size: CGFloat
    let height: CGFloat

    var body: some View {
        Text(L("채팅으로 질문", "Asked in chat"))
            .font(.system(size: size, weight: .semibold))
            .foregroundColor(accent)
            .padding(.horizontal, size * 0.7)
            .frame(height: height)
            .background(accent.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

/// 완료 드롭다운: 한 턴이 어떻게 끝났는지, 그리고 터미널이나 앱으로 돌아가는 길.
struct DoneDropdownView: View {
    let agent: PermissionRequestItem.Agent
    let projectName: SessionLabel
    let turn: CompletedTurn
    let accent: Color
    var openTitle = L("터미널 열기", "Open terminal")
    var openIcon = "terminal"
    let onOpen: () -> Void

    /// 에이전트, 완료, 걸린 시간은 날개 헤더(`DonePeekHeader`)에 있다. 본문은 다른 드롭다운처럼 그린다:
    /// 그린 Done 마크, 어느 세션의 무엇, 돌아가는 길. 카드로 감싸지 않는다(업스트림 1855f27·a017723).
    var body: some View {
        // 헤더 아래와 버튼 위에 여유(업스트림 a017723: 다 붙어 있었다).
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                // 윙의 Done 마크를 크게 그린 것: 링, 체크, 한 번의 팝.
                DoneCheckmarkView(color: accent, size: 34)
                // 머리는 세션 이름(업스트림 fa65540): 체크 마크가 이미 "끝남"을 말한다.
                VStack(alignment: .leading, spacing: 3) {
                    SessionLabelText(label: projectName, size: 15, prominent: true)
                    Text(turn.headline ?? L("작업을 마쳤습니다.", "Finished."))
                        .font(.system(size: 12.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.8))
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .popIn()
            // 다른 드롭다운의 하단 줄처럼 드롭다운 폭 전체로: 완료는 한눈에 읽히고, 돌아가는 길은 누르기 쉬워야 한다.
            PeekBarButton(title: openTitle, icon: openIcon, glass: true, action: onOpen)
                .newHighlight(cornerRadius: 10, delay: 0.25)
                .popIn(delay: 0.07)
        }
        .padding(.top, 14)
        .id(turn.id)
    }
}

// MARK: - 날개 헤더 (업스트림 1855f27)

/// 드롭다운의 첫 줄, 카메라 옆: `left` 는 하드웨어 노치 왼쪽 공간에, `right` 는 오른쪽 공간에, 각각
/// `side` 폭으로. 하우징 위에는 아무것도 두지 않는다.
struct WingHeader<Left: View, Right: View>: View {
    let side: CGFloat
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) { left }
                .frame(width: max(0, side), alignment: .leading)
            Spacer(minLength: 0)
            HStack(spacing: 6) { right }
                .frame(width: max(0, side), alignment: .trailing)
        }
        .lineLimit(1)
    }
}

/// 권한 드롭다운의 날개 헤더: 왼쪽에 에이전트, 권한, 몇 번째인지. 오른쪽에 위험하면 "위험한 명령", 그리고 X.
/// 남은 시간은 허용 버튼에만 있다(두 번 보이지 않게).
struct PermissionPeekHeader: View {
    let item: PermissionRequestItem
    let position: Int
    let total: Int
    let accent: Color
    let side: CGFloat
    /// X: 노치에서 답하지 않는다. 에이전트가 자기 프롬프트에서 묻는다.
    let onClose: () -> Void

    var body: some View {
        WingHeader(side: side) {
            AgentIcon(agent: item.agent)
            Text(L("권한", "Permission"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(accent)
            if total > 1 {
                Text("\(position)/\(total)")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
            }
        } right: {
            // 오른쪽: 왼쪽에는 권한 옆에 들어갈 자리가 없다.
            if !item.risks.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(L("위험한 명령", "Risky"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundColor(PermissionDropdownView.warning)
            }
            PeekCloseButton(help: L("노치에서 답하지 않고 에이전트의 승인 창으로 넘기기", "Leave this one to the agent's own approval prompt"),
                            action: onClose)
        }
        .popIn()
    }
}

/// 질문·다음 단계 드롭다운의 날개 헤더: 에이전트와 무엇인지, 그리고 닫기 알약.
struct AskPeekHeader: View {
    let agent: PermissionRequestItem.Agent
    let title: String
    let accent: Color
    let side: CGFloat
    @Binding var dismissOpen: Bool
    var scale: CGFloat = 1
    let onDismiss: () -> Void
    let onClear: () -> Void

    var body: some View {
        WingHeader(side: side) {
            AgentIcon(agent: agent)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(accent)
        } right: {
            DismissPill(expanded: $dismissOpen, scale: scale, onCollapse: onDismiss, onClear: onClear, dropsDown: true)
                .foregroundColor(NotchPalette.ink.opacity(0.7))
        }
        .popIn()
    }
}

/// 완료 드롭다운의 날개 헤더: 왼쪽에 에이전트와 완료, 오른쪽에 걸린 시간과 X.
struct DonePeekHeader: View {
    let agent: PermissionRequestItem.Agent
    let elapsed: TimeInterval?
    let accent: Color
    let side: CGFloat
    let onClose: () -> Void

    var body: some View {
        WingHeader(side: side) {
            AgentIcon(agent: agent)
            Text(L("완료", "Done"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(accent)
        } right: {
            if let elapsed, elapsed >= 1 {
                let seconds = Int(elapsed.rounded())
                Text(seconds < 60 ? L("\(seconds)초", "\(seconds)s") : L("\(seconds / 60)분 \(seconds % 60)초", "\(seconds / 60)m \(seconds % 60)s"))
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(NotchPalette.ink.opacity(0.55))
            }
            PeekCloseButton(help: L("닫기", "Dismiss"), action: onClose)
        }
        .popIn()
    }
}

/// 날개 헤더의 X(권한·완료). 질문 쪽은 두 선택지가 있는 `DismissPill` 을 쓴다.
private struct PeekCloseButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(NotchPalette.ink.opacity(0.7))
                .frame(width: 22, height: 22)
                .background(Circle().fill(NotchPalette.ink.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// 드롭다운 하단 줄의 버튼: 줄 높이만큼, 폭은 나눠 가진다. 테두리만 있는 ghost 말고는 평면 유리 조각
/// (`notchPiece`, 업스트림 212874c)이다.
struct PeekBarButton: View {
    enum Style { case ghost, grey, tint(Color), locked }
    let title: String
    var icon: String? = nil
    var style: Style = .grey
    var height: CGFloat = 32
    /// 유리 바탕 위에서는 버튼 색을 입힌 노치 재질의 유리(업스트림 66e300f).
    var glass = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.notchGlass) private var surfaceIsGlass
    @Environment(\.notchGlassMaterial) private var material

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            let label = HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 11, weight: .semibold)) }
                Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            }
            .foregroundColor(foreground)
            // 글자에 맞춘 버튼(터미널 열기)도 답답하지 않게 양옆 여유.
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            Group {
                // 테두리뿐이라 아래에 유리를 깔지 않는다.
                if case .ghost = style {
                    label
                        .background(shape.fill(fill))
                        .overlay(shape.stroke(NotchPalette.ink.opacity(0.22)))
                } else if glass, surfaceIsGlass, #available(macOS 26, *) {
                    label
                        .background(shape.fill(fill))
                        .glassEffect(material.glass(tint: fill), in: shape)
                } else {
                    label.notchPiece(shape, fill: fill)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var foreground: Color {
        switch style {
        case .ghost: NotchPalette.ink.opacity(0.75)
        case .grey: NotchPalette.ink
        case .tint(let color): color
        case .locked: NotchPalette.ink.opacity(0.38)
        }
    }

    private var fill: Color {
        switch style {
        case .ghost: NotchPalette.ink.opacity(hovering ? 0.06 : 0)
        case .grey: NotchPalette.ink.opacity(hovering ? 0.18 : 0.12)
        case .tint(let color): color.opacity(hovering ? 0.28 : 0.2)
        case .locked: NotchPalette.ink.opacity(0.07)
        }
    }
}
