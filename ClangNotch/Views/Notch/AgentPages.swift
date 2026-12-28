import SwiftUI

extension ActivityAgent {
    var notchName: String { self == .claude ? "Claude" : "Codex" }
}

struct AgentMark: View {
    let agent: ActivityAgent
    let size: CGFloat

    var body: some View {
        Group {
            switch agent {
            case .claude: Image("ClaudeIcon").resizable()
            case .codex: Image("ChatGPTIcon").resizable().foregroundColor(NotchPalette.ink)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Agents 탭의 화면: 지금 열린 것, 끝난 것, 숫자.
enum AgentsTab: String, CaseIterable, Identifiable {
    case sessions, history, statistics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessions: L("세션", "Sessions")
        case .history: L("기록", "History")
        case .statistics: L("통계", "Statistics")
        }
    }
}

struct AgentsTabBar: View {
    let selection: AgentsTab
    let pick: (AgentsTab) -> Void
    @Namespace private var line

    var body: some View {
        HStack(spacing: 22) {
            ForEach(AgentsTab.allCases) { tab in
                let picked = tab == selection
                Button { pick(tab) } label: {
                    Text(tab.title)
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(NotchPalette.ink.opacity(picked ? 1 : 0.5))
                        .frame(height: 36)
                        .overlay(alignment: .bottom) {
                            if picked {
                                Capsule().fill(NotchPalette.ink.opacity(0.92)).frame(height: 3)
                                    .matchedGeometryEffect(id: "line", in: line)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
        .fixedSize()
    }
}

/// 아래 것의 제목. 섹션 제목(`NotchSection`)보다 크다.
struct NotchHeading<Trailing: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(NotchPalette.ink)
            if let count {
                Text("\(count)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(NotchPalette.ink.opacity(0.45))
            }
            Spacer(minLength: 0)
            trailing
        }
        .lineLimit(1)
        .padding(.leading, 6)
        .frame(height: 24)
    }
}

extension NotchHeading where Trailing == EmptyView {
    init(title: String, count: Int? = nil) {
        self.init(title: title, count: count) { EmptyView() }
    }
}

/// 제목 줄의 작은 선택지 두셋(시간순 · 세션별, 7일 · 30일).
struct NotchChoice: View {
    let options: [(id: String, title: String)]
    let selection: String
    let pick: (String) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.id) { option in
                let picked = option.id == selection
                Button { pick(option.id) } label: {
                    Text(option.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(picked ? NotchPalette.inkInverse : NotchPalette.ink.opacity(0.5))
                        .padding(.horizontal, 8)
                        .frame(height: 18)
                        .background { if picked { Capsule().fill(NotchPalette.ink.opacity(0.92)) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
        .padding(2)
        .background(NotchPalette.ink.opacity(0.08), in: Capsule())
        .overlay(Capsule().strokeBorder(NotchPalette.ink.opacity(0.1), lineWidth: 1))
    }
}
