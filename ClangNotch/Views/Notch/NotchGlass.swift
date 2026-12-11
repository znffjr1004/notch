import SwiftUI

/// 리퀴드 글래스 (`AppSettings.notchLiquidGlass`): 열린 노치의 바탕이 유리가 되고(`NotchGlassSurface`),
/// 그 위의 카드와 선택지도 유리판(slab)이 된다. 노치가 열렸거나 드롭다운이 내려와 있을 때만 켜지므로
/// 닫힌 노치에는 비용이 더 들지 않는다(업스트림 212874c).
enum NotchGlass {
    static var available: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// 카드와 선택지: 글자가 읽히는 어두운 유리판.
    static let slabTint = NotchPalette.inkInverse.opacity(0.55)
    static let slabShade = NotchPalette.inkInverse.opacity(0.6)
    /// 투명도 가운데값: 업스트림 2026-12-04 시안의 유리.
    static let defaultClarity = 0.5
}

private struct NotchGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 뷰 아래 바탕이 유리인 곳에서 켜진다.
    var notchGlass: Bool {
        get { self[NotchGlassKey.self] }
        set { self[NotchGlassKey.self] = newValue }
    }
}

/// 유리 바탕 위에서 글자를 담는 slab(카드·선택지)만 어두운 유리가 되고, 버튼과 칩은 어디서나 평범한
/// `fill` 을 유지한다. 버튼에 유리를 입히면 밝은 테두리·가장자리 선·그림자가 생겨 옆의 평범한 버튼과
/// 어울리지 않았다.
private struct NotchPieceBackground<S: Shape>: ViewModifier {
    let shape: S
    let fill: Color
    let tint: Color?
    let slab: Bool
    @Environment(\.notchGlass) private var glass

    func body(content: Content) -> some View {
        if glass, slab, #available(macOS 26, *) {
            content
                .background { shape.fill(NotchGlass.slabShade) }
                .glassEffect(.regular.tint(tint ?? NotchGlass.slabTint), in: shape)
        } else {
            content.background(fill, in: shape)
        }
    }
}

extension View {
    /// 카드·버튼·칩의 배경: `fill`, 또는 유리 바탕 위의 `slab`(카드·선택지)이면 어두운 유리
    /// (`tint` 가 있으면 그 색을 입힌다).
    func notchPiece<S: Shape>(_ shape: S, fill: Color, tint: Color? = nil, slab: Bool = false) -> some View {
        modifier(NotchPieceBackground(shape: shape, fill: fill, tint: tint, slab: slab))
    }
}

/// 리퀴드 글래스의 열린 노치·드롭다운 바탕: 하드웨어 노치 아래는 노치 색으로 꽉 차고, 아래로 갈수록
/// 서리 낀 유리로 옅어진다. 서리는 복잡한 배경화면 위에서도 글자가 읽히게 한다(흐림이 없으면 배경의
/// 모양이 글자를 가로지른다 — `.clear` 유리도 서리가 있고, 서리 없는 투명 채움은 너무 어지러웠다).
/// 유리처럼 밝은 테두리를 두른다.
///
/// `clarity` 는 설정의 투명도(0…1, 기본 `NotchGlass.defaultClarity`): 가운데보다 낮으면 노치 색이
/// 틴트 쪽으로 짙어지고, 높으면 옅어져 1 에서는 유리만 남는다. `glassEffect` 에는 `.regular` 와
/// `.clear` 뿐이라 서리를 더 줄일 수는 없다.
struct NotchGlassSurface<S: Shape>: View {
    let color: Color
    let shape: S
    var clarity = NotchGlass.defaultClarity
    /// 위쪽 띠: `clarity` 와 상관없이 위쪽 12% 를 노치 색으로 채워 MacBook 카메라 하우징과 잇는다.
    /// 끄면 위쪽도 가운데만큼 맑다.
    var topBand = true

    var body: some View {
        let denser = max(0, 0.5 - clarity) * 2
        let clearer = max(0, clarity - 0.5) * 2
        let middle = (0.55 + 0.35 * denser) * (1 - clearer)
        let top = topBand ? 1 : middle
        let bottom = (0.3 + 0.5 * denser) * (1 - clearer)
        ZStack {
            if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular.tint(color.opacity(0.35 * (1 - clearer))), in: shape)
            }
            LinearGradient(stops: Self.stops(color, top: top, middle: middle, bottom: bottom, clearer: clearer),
                           startPoint: .top, endPoint: .bottom)
                .clipShape(shape)
            // 절반은 노치 마스크 밖에 있다.
            shape.stroke(LinearGradient(colors: [NotchPalette.ink.opacity(0.05), NotchPalette.ink.opacity(0.3)],
                                        startPoint: .top, endPoint: .bottom), lineWidth: 3)
        }
        .allowsHitTesting(false)
    }

    /// 12% 까지는 꽉 차고, smoothstep 으로 `middle` 까지 내려간 뒤 `bottom` 까지. 직선 경사는 시작과 끝에서
    /// 꺾여, 위쪽 띠를 켠 맑은 유리(1 에서 거의 0)에서는 그 꺾임이 헤더 아래 칼자국처럼 보였다. 경사는
    /// 낙차가 클수록 길어진다(투명도 최대에서 0.7, 기본값에서는 0.45).
    private static func stops(_ color: Color, top: Double, middle: Double, bottom: Double, clearer: Double) -> [Gradient.Stop] {
        let start = 0.12, end = 0.45 + 0.25 * clearer
        var stops: [Gradient.Stop] = [.init(color: color.opacity(top), location: 0), .init(color: color.opacity(top), location: start)]
        for step in 1...10 {
            let x = Double(step) / 10
            let eased = x * x * (3 - 2 * x)
            stops.append(.init(color: color.opacity(top + (middle - top) * eased), location: start + (end - start) * x))
        }
        stops.append(.init(color: color.opacity(bottom), location: 1))
        return stops
    }
}
