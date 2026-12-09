import SwiftUI

/// 유휴 노치에 내려앉는 접힘은 보여 줄 것이 남지 않는다: 닫힌 표면이 카메라 하우징보다 조금 커서,
/// 내려앉기 전에 사라져서 거기에 검은 테두리가 남지 않게 한다. 페이드는 시계가 아니라 표면의
/// 높이를 따라가므로 노치는 접히는 동안 불투명하게 있다가 마지막 몇 포인트에서만 녹는다. 시작부터
/// 시간으로 페이드하면 패널이 절반 높이에서 비쳐 보였다(2026-11-14 보고: "흐려지면서 들어감").
struct IdleLandingFade: ViewModifier, Animatable {
    /// 표면의 높이로, 접힘 자체의 곡선으로 애니메이션된다.
    var height: CGFloat
    let closedHeight: CGFloat
    let isLanding: Bool

    /// 닫힌 노치 위 얼마나 높은 곳에서부터 표면이 흐려지기 시작하는지.
    static let reach: CGFloat = 14

    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    static func opacity(height: CGFloat, closedHeight: CGFloat) -> Double {
        Double(min(1, max(0, (height - closedHeight) / reach)))
    }

    func body(content: Content) -> some View {
        content.opacity(isLanding ? Self.opacity(height: height, closedHeight: closedHeight) : 1)
    }
}
