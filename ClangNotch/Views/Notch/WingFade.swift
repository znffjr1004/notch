import SwiftUI

/// 커서가 올라가 있는 동안 닫힌 윙이 비켜난다(`UICoordinator.hoveredWing`): 물리적 노치 가장자리에서
/// 바깥쪽으로 글로우까지 포함해 메뉴 막대로 녹아들고, 클릭은 그 아래에 있는 것으로 간다. macOS 27.2.1은
/// 메뉴 막대의 `[<<]`를 노치 바로 옆에 두는데, 오른쪽 윙이 그것을 가렸다
/// (2026-11-13 보고).
struct WingFade: Equatable {
    /// 물리적 노치로, 절대 사라지지 않는다.
    var notchWidth: CGFloat
    /// 0 불투명 … 1 비켜남, 양쪽 각각.
    var left: Double = 0
    var right: Double = 0
    /// 윙이 비켜나 있는 동안 노치 아래의 툴팁 탭(`WingOpenHint`). 없으면 0.
    var hintWidth: CGFloat = 0

    /// 윙이 사라지는 데 걸리는 노치 가장자리로부터의 거리와, 그 뒤에 남는 부분.
    static let ramp: CGFloat = 30
    static let floor: Double = 0.07
    static let animation = Animation.easeOut(duration: 0.2)

    var isSolid: Bool { left == 0 && right == 0 }

    /// 노치를 가운데로 한 `width` 구간에 걸친 불투명도 스톱: 그 위에서는 불투명하고, 윙이 비켜나는 쪽에서는
    /// `ramp`에 걸쳐 서서히 내려간다.
    func stops(width: CGFloat) -> [(location: CGFloat, opacity: Double)] {
        guard width > 0 else { return [(0, 1), (1, 1)] }
        let centre = width / 2, half = notchWidth / 2
        // 네 점의 smoothstep으로, 램프가 끝에서 꺾이지 않고 들어가고 나온다.
        let ease: [(t: CGFloat, s: Double)] = [(0, 0), (1.0 / 3, 0.259), (2.0 / 3, 0.741), (1, 1)]
        func opacity(_ side: Double, _ s: Double) -> Double { 1 - side * (1 - Self.floor) * s }
        var stops: [(CGFloat, Double)] = []
        for point in ease.reversed() {       // 왼쪽, 바깥 끝부터
            stops.append(((centre - half - Self.ramp * point.t) / width, opacity(left, point.s)))
        }
        for point in ease {                  // 오른쪽, 노치 가장자리에서 바깥으로
            stops.append(((centre + half + Self.ramp * point.t) / width, opacity(right, point.s)))
        }
        // 램프보다 좁은 윙은 스톱이 구간 밖에 놓이게 된다: 구간 안에 순서대로 둔다.
        var last: CGFloat = 0
        return stops.map { stop in
            last = max(last, min(max(stop.0, 0), 1))
            return (last, stop.1)
        }
    }
}

/// `WingFade`를 마스크로 쓴 것: 노치가 보이는 곳은 흰색. Animatable이라 윙이 튀지 않고
/// `WingFade.animation`에 걸쳐 녹아 사라진다.
struct WingFadeMask: View, Animatable {
    var fade: WingFade

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(fade.left, fade.right) }
        set { (fade.left, fade.right) = (newValue.first, newValue.second) }
    }

    var body: some View {
        if fade.isSolid {
            Rectangle().fill(.white)
        } else {
            GeometryReader { proxy in
                LinearGradient(stops: fade.stops(width: proxy.size.width).map {
                    Gradient.Stop(color: .white.opacity($0.opacity), location: $0.location)
                }, startPoint: .leading, endPoint: .trailing)
            }
        }
    }
}
