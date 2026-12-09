import SwiftUI

/// 노치 실루엣: 위쪽 가장자리에서 매달리고, 위쪽 모서리에서 메뉴 막대 쪽으로 퍼지며,
/// 아래쪽에서 둥글게 마무리된다. 두 반경이 모두 애니메이션되고, 그렇게 닫힌 노치가
/// 열린 패널로 자란다.
struct NotchShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    /// 외곽선은 이것을 꺼서 스트로크가 화면 위쪽 가장자리를 따라 선을 그리지 않게 한다.
    var drawsTopEdge: Bool
    /// 열리는 곳 표시(`WingOpenHint`): 아래쪽 가장자리 가운데에서 매달린 탭으로, 외곽선이 그
    /// 둘레를 돌아서 글로우도 탭을 지나치지 않고 따라 흐른다. 0이면 없음.
    /// `tabProgress` 0…1은 탭이 가장자리에서 얼마나 자라 나왔는지다.
    var tabWidth: CGFloat = 0
    var tabProgress: CGFloat = 0
    static let tabDepth: CGFloat = 19
    /// 탭이 가장자리를 떠나는 곳의 오목한 곡선과 탭 자신의 아래쪽 모서리. 곡선은 작다:
    /// 7이면 밝은 창에서 탭의 윗부분이 귀처럼 퍼졌고, 없으면
    /// 가장자리에서 직각으로 끊겼다(사용자, 2026-11-14).
    static let tabFillet: CGFloat = 4
    static let tabCorner: CGFloat = 7

    init(topCornerRadius: CGFloat = 6, bottomCornerRadius: CGFloat = 14, drawsTopEdge: Bool = true) {
        self.topCornerRadius = topCornerRadius
        self.bottomCornerRadius = bottomCornerRadius
        self.drawsTopEdge = drawsTopEdge
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set { (topCornerRadius, bottomCornerRadius) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        let top = topCornerRadius, bottom = bottomCornerRadius
        // 몸통의 옆면은 프레임에서 `top`만큼 안쪽에 있고, 퍼진 부분이 위쪽의 틈을 채운다.
        let left = rect.minX + top, right = rect.maxX - top
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.minY + top), control: CGPoint(x: left, y: rect.minY))
        path.addLine(to: CGPoint(x: left, y: rect.maxY - bottom))
        path.addQuadCurve(to: CGPoint(x: left + bottom, y: rect.maxY), control: CGPoint(x: left, y: rect.maxY))
        if tabWidth > 0 {
            let from = rect.midX - tabWidth / 2, to = rect.midX + tabWidth / 2
            let fillet = Self.tabFillet, corner = Self.tabCorner, depth = Self.tabDepth
            func y(_ down: CGFloat) -> CGFloat { rect.maxY + down * tabProgress }
            path.addLine(to: CGPoint(x: from, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: from + fillet, y: y(fillet)), control: CGPoint(x: from + fillet, y: rect.maxY))
            path.addLine(to: CGPoint(x: from + fillet, y: y(depth - corner)))
            path.addQuadCurve(to: CGPoint(x: from + fillet + corner, y: y(depth)), control: CGPoint(x: from + fillet, y: y(depth)))
            path.addLine(to: CGPoint(x: to - fillet - corner, y: y(depth)))
            path.addQuadCurve(to: CGPoint(x: to - fillet, y: y(depth - corner)), control: CGPoint(x: to - fillet, y: y(depth)))
            path.addLine(to: CGPoint(x: to - fillet, y: y(fillet)))
            path.addQuadCurve(to: CGPoint(x: to, y: rect.maxY), control: CGPoint(x: to - fillet, y: rect.maxY))
        }
        path.addLine(to: CGPoint(x: right - bottom, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: right, y: rect.maxY - bottom), control: CGPoint(x: right, y: rect.maxY))
        path.addLine(to: CGPoint(x: right, y: rect.minY + top))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        if drawsTopEdge {
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        }
        return path
    }
}
