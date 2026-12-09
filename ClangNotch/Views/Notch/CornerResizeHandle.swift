import SwiftUI

/// iPadOS의 창 크기 조절 그립: 둥근 오른쪽 아래 모서리 안쪽에 붙는 짧고 굵은 호. 여기서는
/// 드래그가 아니라 토글이다: 질문 드롭다운이 한 단계 더 큰 크기로 커졌다가 돌아온다.
struct CornerResizeHandle: View {
    let cornerRadius: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            CornerArc()
                .stroke(NotchPalette.ink.opacity(hovering ? 1 : 0.75),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: cornerRadius, height: cornerRadius)
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 패딩은 대상을 넓히고, 호 자체는 모서리에 그대로 있다.
        .padding(-8)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

/// 모서리 자체의 곡선(`NotchShape`가 그리는 대로)을 몇 포인트 안으로 당기고 양 끝을 잘라서
/// 외곽선이 아니라 그립으로 읽히게 한다.
private struct CornerArc: Shape {
    private let inset: CGFloat = 7

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 6, y: rect.maxY - inset))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - inset, y: rect.minY + 6),
                          control: CGPoint(x: rect.maxX - inset, y: rect.maxY - inset))
        return path
    }
}
