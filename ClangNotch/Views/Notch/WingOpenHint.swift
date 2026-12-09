import SwiftUI

/// 날개 비켜 주기의 툴팁(설정 › 노치 › 툴팁 표시): 윙이 비켜나는 동안 노치 하단 가장자리에서 탭이
/// 자라 나와 어디로 가야 열리는지 알려 주므로, "비켜남"과 "열림"의 경계를 짐작에 맡기지
/// 않는다(사용자, 2026-11-14). 카메라 하우징 자체는 아무것도 보여 주지 않으므로 노치 바로 아래에
/// 놓인다. 탭은 노치처럼 채우고 노치의 글로우가 그 둘레를 돌아서(`NotchShape.tabWidth`)
/// 둘이 하나의 모양으로 읽힌다: 자기 테두리가 있는 탭은 붙여 놓은 것처럼 보였다.
/// 화살표만으로는 무슨 일이 일어나는지 알려 주지 못했다.
struct WingOpenHint: View {
    static let animation = Animation.spring(response: 0.3, dampingFraction: 0.75)

    /// "여기"는 아무것도 열지 않는 탭 자체를 가리켰고, "노치"는 사람들이 윙도 부르는 이름이다:
    /// 가운데가 의도한 유일한 곳이다.
    private static var words: String { L("가운데를 클릭해서 펼치기", "Click the middle to open") }
    private static let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    private static let arrowWidth: CGFloat = 9
    private static let spacing: CGFloat = 4
    private static var measured: (words: String, width: CGFloat)?

    /// 탭의 폭이며 글로우의 외곽선에도 쓴다: 잰 글자 폭, 화살표, 그리고 필렛을 지난
    /// 양쪽 여백.
    static var tabWidth: CGFloat {
        let words = words
        if let measured, measured.words == words { return measured.width }
        let text = ceil(NSAttributedString(string: words, attributes: [.font: font]).size().width)
        let width = text + arrowWidth + spacing + 2 * (NotchShape.tabFillet + 9)
        measured = (words, width)
        return width
    }

    let notchHeight: CGFloat
    let shown: Bool
    /// 노치의 표면.
    var surface: Color = .black

    var body: some View {
        HStack(spacing: Self.spacing) {
            Image(systemName: "chevron.up")
                .font(.system(size: 8, weight: .heavy))
                .frame(width: Self.arrowWidth)
            Text(Self.words)
                .font(Font(Self.font))
                .fixedSize()
        }
        .foregroundStyle(NotchPalette.ink.opacity(0.9))
        .frame(width: Self.tabWidth, height: NotchShape.tabDepth)
        // 글로우 선의 절반 아래가 아니라 그 안쪽에: 채움이 글로우 위에 그려지므로(오버레이 순서와
        // 무관하게 AppKit 레이어 뷰다) 선의 안쪽 절반을 덮으면 탭 둘레에서는 노치를 따라가는 곳의
        // 절반 두께가 되고, 둘이 만나는 곳에서는 뾰족하게 좁아졌다(사용자,
        // 2026-11-14).
        .background { NotchTab(inset: NotchGlowLayerView.lineWidth / 2).fill(surface) }
        .scaleEffect(y: shown ? 1 : 0.01, anchor: .top)
        .padding(.top, notchHeight)
        .opacity(shown ? 1 : 0)
        .animation(Self.animation, value: shown)
        .allowsHitTesting(false)
    }
}

/// `NotchShape`가 외곽선을 두르는 탭을 채운 것: 노치 가장자리를 떠나는 곳은 오목한 필렛,
/// 아래쪽 모서리는 둥글다. `inset`은 둘레 전체에서 외곽선 안쪽으로 그만큼 들여 놓고,
/// 노치 안에서 그만큼 위에서 시작한다.
private struct NotchTab: Shape {
    let inset: CGFloat

    func path(in rect: CGRect) -> Path {
        // 외곽선과 같은 곡선이라 둘이 선의 반폭만큼 떨어져 있게 된다.
        let fillet = NotchShape.tabFillet + inset, r = max(NotchShape.tabCorner - inset, 0)
        let left = rect.minX + fillet, right = rect.maxX - fillet
        let top = rect.minY - inset, mouth = rect.minY + NotchShape.tabFillet, bottom = rect.maxY - inset
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: top))
        path.addQuadCurve(to: CGPoint(x: left, y: mouth), control: CGPoint(x: left, y: top))
        path.addLine(to: CGPoint(x: left, y: bottom - r))
        path.addQuadCurve(to: CGPoint(x: left + r, y: bottom), control: CGPoint(x: left, y: bottom))
        path.addLine(to: CGPoint(x: right - r, y: bottom))
        path.addQuadCurve(to: CGPoint(x: right, y: bottom - r), control: CGPoint(x: right, y: bottom))
        path.addLine(to: CGPoint(x: right, y: mouth))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: top), control: CGPoint(x: right, y: top))
        path.closeSubpath()
        return path
    }
}
