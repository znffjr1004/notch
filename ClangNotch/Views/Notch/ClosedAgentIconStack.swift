import SwiftUI

/// 닫힌 노치 윙의 에이전트 아이콘으로, 그 에이전트의 작업 중인 세션이 하나 늘 때마다 복사본
/// 하나가 뒤에서 지그재그로 따라온다(아이콘 지그재그). 바깥쪽으로 한 열마다 위쪽과 아래쪽 복사본이
/// 하나씩 있고, 남는 홀수 하나는 가장 바깥 열의 가운데에 놓여 위아래 모양이 대칭으로 유지된다.
/// 받침 원반은 없다: 모든 아이콘의 테두리가 뒤쪽 복사본을 도려내 노치 자기 바탕(검정·흰색·직접 지정 색)이 비친다.
struct ClosedAgentIconStack: View {
    enum Agent { case claude, codex }

    let agent: Agent
    /// 이 에이전트의 작업 중인 세션 수. 1이면 기본 아이콘만 그린다.
    let count: Int
    /// 아이콘 모자: 맨 앞 아이콘의 모자, 이어서 복사본마다 순서대로 하나씩. 비어 있으면 그리지 않는다.
    var hats: [ClaudeIconHat?] = []
    /// 복사본이 앞쪽 가장자리(왼쪽 윙) 또는 뒤쪽 가장자리(오른쪽 윙) 쪽으로 퍼진다.
    let spreadsLeading: Bool
    let glowColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let iconSize: CGFloat = 12
    static let maxIcons = 9
    private static let columnStep: CGFloat = 9
    private static let rowOffset: CGFloat = 5

    /// `count`개 세션에 이 스택이 차지하는 폭. 복사본이 추가될 때만 커진다.
    static func width(for count: Int) -> CGFloat {
        iconSize + columnStep * CGFloat(columns(for: count))
    }

    private static func columns(for count: Int) -> Int {
        let back = min(max(count, 1), maxIcons) - 1
        return (back + 1) / 2
    }

    private struct Copy: Identifiable {
        let id: Int
        let column: Int
        let row: CGFloat  // -1 위, 0 가운데, 1 아래
    }

    private var copies: [Copy] {
        let back = min(max(count, 1), Self.maxIcons) - 1
        guard back > 0 else { return [] }
        return (1...back).map { i in
            let row: CGFloat = (i == back && back % 2 == 1) ? 0 : (i % 2 == 1 ? -1 : 1)
            return Copy(id: i, column: (i + 1) / 2, row: row)
        }
    }

    var body: some View {
        let width = Self.width(for: count)
        ZStack(alignment: spreadsLeading ? .trailing : .leading) {
            // 바깥쪽부터 그려서 더 가까운 아이콘이 뒤쪽 아이콘들 위에 놓인다. 각 아이콘은 먼저 자기 테두리로
            // 뒤쪽 아이콘들을 도려낸다.
            ForEach(copies.reversed()) { copy in
                let column = CGFloat(copy.column)
                ring
                    .scaleEffect(max(0.6, 1 - 0.1 * column))
                    .offset(x: (spreadsLeading ? -1 : 1) * Self.columnStep * column,
                            y: copy.row * Self.rowOffset)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.1).combined(with: .opacity))
                icon
                    .scaleEffect(max(0.6, 1 - 0.1 * column))
                    .opacity(max(0.45, 1 - 0.15 * column))
                    .offset(x: (spreadsLeading ? -1 : 1) * Self.columnStep * column,
                            y: copy.row * Self.rowOffset)
                    // 맨 앞 아이콘을 기준으로 스케일한다(오프셋은 프레임이 거기를 떠나게 한다). 그래서
                    // 새 세션의 복사본은 그 뒤에서 튀어나오고 끝난 세션의 복사본은 그 안으로
                    // 줄어든다.
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.1).combined(with: .opacity))
            }
            // 모자는 모든 복사본이 자리 잡은 뒤에 얹는다: 한 열에서는 위쪽 아이콘이 아래쪽 아이콘 위에
            // 그려져 그 모자를 덮어 버린다. 아이콘보다 덜 흐려지게 해서
            // 읽을 수 있게 한다.
            ForEach(copies.reversed()) { copy in
                if let hat = hat(at: copy.id) {
                    let column = CGFloat(copy.column)
                    ClaudeIconHatView(hat: hat, iconSize: Self.iconSize, cutsOut: true)
                        .scaleEffect(max(0.6, 1 - 0.1 * column))
                        .opacity(max(0.75, 1 - 0.15 * column))
                        .offset(x: (spreadsLeading ? -1 : 1) * Self.columnStep * column,
                                y: copy.row * Self.rowOffset)
                        .transition(hatTransition)
                }
            }
            if count > 1 { ring }
            // 단독 아이콘은 부드러운 글로우를 유지한다. 스택에서는 맨 앞 아이콘 뒤에서 주황색 덩어리로
            // 부풀어 오른다.
            icon
                .shadow(color: glowColor.opacity(count > 1 ? 0 : 0.6), radius: 3)
            if let hat = hat(at: 0) {
                ClaudeIconHatView(hat: hat, iconSize: Self.iconSize, cutsOut: true)
                    .transition(hatTransition)
            }
        }
        // 테두리의 도려내기를 스택 안에 가둔다.
        .compositingGroup()
        .frame(width: width, height: Self.iconSize + Self.rowOffset * 2,
               alignment: spreadsLeading ? .trailing : .leading)
        // 세션이 들어오거나 나갈 때 탄성 있게 튄다. 줄이 바뀌는 복사본(가운데 홀수 하나가
        // 한 쌍으로 갈라지는 경우)도 새 자리로 튀며 간다.
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.5),
                   value: count)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.6),
                   value: hats)
    }

    private func hat(at index: Int) -> ClaudeIconHat? {
        hats.indices.contains(index) ? hats[index] : nil
    }

    private var hatTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity)
    }

    /// 실루엣 둘레의 틈으로, 뒤쪽 아이콘들을 도려내 노치 자기 바탕(검정이든 직접 지정 색이든)이 보이게 한다:
    /// 오프셋 복사본 여덟 개, 텍스트 스트로크처럼.
    private var ring: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { step in
                let angle = Double(step) * .pi / 4
                base.renderingMode(.template)
                    .foregroundColor(.black)
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .offset(x: cos(angle) * 1.2, y: sin(angle) * 1.2)
            }
        }
        .blendMode(.destinationOut)
    }

    @ViewBuilder
    private var icon: some View {
        switch agent {
        case .claude:
            base.frame(width: Self.iconSize, height: Self.iconSize)
        case .codex:
            base.renderingMode(.template)
                .foregroundColor(NotchPalette.ink)
                .frame(width: Self.iconSize, height: Self.iconSize)
        }
    }

    private var base: Image {
        Image(agent == .claude ? "ClaudeIcon" : "ChatGPTIcon").resizable()
    }
}
