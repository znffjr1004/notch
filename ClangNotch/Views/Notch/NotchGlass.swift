import AppKit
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
    /// 화면 맨 위에 붙은 유리 바탕이 그 위로 더 뻗는 길이(`NotchGlassSurface.raisedTop`).
    static let raisedTop: CGFloat = 60
}

/// 리퀴드 글래스의 재질(`AppSettings.notchGlassMaterial`, 업스트림 3b5ab48). 간유리는 `.regular`(서리),
/// 맑은 유리는 `.clear`(뒤를 휘게 보이고 가장자리가 빛난다), 진한 유리는 그것을 글자용으로 어둡게 한 것.
/// 셋 다 제 모습은 `ActiveLookingPanel` 안에서만 나온다.
enum NotchGlassMaterial: String {
    case frosted, clear, dark

    /// 간유리만 따로 밝은 테두리를 두른다: 나머지 둘은 유리 자체의 가장자리 빛이 있다.
    var rimmed: Bool { self == .frosted }

    @available(macOS 26, *)
    func glass(tint: Color? = nil) -> Glass {
        switch self {
        case .frosted: return tint.map { Glass.regular.tint($0) } ?? .regular
        case .clear: return tint.map { Glass.clear.tint($0) } ?? .clear
        case .dark: return .clear.tint(.black.opacity(0.5))
        }
    }
}

private struct NotchGlassMaterialKey: EnvironmentKey {
    static let defaultValue = NotchGlassMaterial.frosted
}

extension EnvironmentValues {
    var notchGlassMaterial: NotchGlassMaterial {
        get { self[NotchGlassMaterialKey.self] }
        set { self[NotchGlassMaterialKey.self] = newValue }
    }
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
    @Environment(\.notchGlassMaterial) private var material

    func body(content: Content) -> some View {
        if glass, slab, #available(macOS 26, *) {
            content
                .background { shape.fill(NotchGlass.slabShade) }
                .glassEffect(material.glass(tint: tint ?? NotchGlass.slabTint), in: shape)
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

/// 노치 밖에 따로 뜨는 판(조절창)의 노치 유리: 노치 색을 투명도만큼 깔고 그 위에 노치 재질의 유리(업스트림
/// 3b5ab48·f9fa93f).
struct NotchDropGlass: Equatable {
    let color: Color
    let clarity: Double
    /// 노치 색의 scheme: 유리는 그려지는 scheme 을 따른다(검은 글자 아래에는 밝은 유리).
    let scheme: ColorScheme
    var material = NotchGlassMaterial.frosted

    var shade: Double {
        let denser = max(0, 0.5 - clarity) * 2, clearer = max(0, clarity - 0.5) * 2
        return (0.55 + 0.35 * denser) * (1 - clearer)
    }
}

extension View {
    @ViewBuilder
    func notchDropGlass<S: Shape>(_ glass: NotchDropGlass, in shape: S) -> some View {
        if #available(macOS 26, *) {
            background(shape.fill(glass.color.opacity(glass.shade))).glassEffect(glass.material.glass(), in: shape)
                .environment(\.colorScheme, glass.scheme)
        } else {
            background(shape.fill(glass.color))
        }
    }
}

/// `lift` 높이의 전체 폭 띠 아래에 놓인 `base`.
private struct RaisedTop<S: Shape>: Shape {
    let base: S
    let lift: CGFloat

    func path(in rect: CGRect) -> Path {
        let body = base.path(in: CGRect(x: rect.minX, y: rect.minY + lift, width: rect.width, height: rect.height - lift))
        guard lift > 0 else { return body }
        return body.union(Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: lift + 1)))
    }
}

/// 바탕의 유리를 AppKit 뷰로: 노치 창 안의 SwiftUI `glassEffect` 는 드롭다운이 떠 있는 동안 창 크기의 그래픽 버퍼를
/// 잡아 앱 메모리의 몇 배(약 170MB)가 됐다(업스트림 2647d0a).
@available(macOS 26, *)
private struct SurfaceGlass: NSViewRepresentable {
    let material: NotchGlassMaterial
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> PassThroughGlassView {
        let glass = PassThroughGlassView()
        glass.cornerRadius = 0
        return glass
    }

    func updateNSView(_ glass: PassThroughGlassView, context: Context) {
        glass.style = material == .frosted ? .regular : .clear
        glass.tintColor = material == .dark ? NSColor.black.withAlphaComponent(0.5) : NSColor(tint)
        glass.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    }
}

/// 노치 안의 다른 AppKit 뷰처럼 클릭을 받지 않는다: 바탕은 그 위의 SwiftUI 가 클릭을 받는다.
@available(macOS 26, *)
private final class PassThroughGlassView: NSGlassEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
    /// 화면 맨 위에 붙은 바탕: 유리가 이만큼 위로 더 뻗어, 빛나고 휘는 가장자리가 위쪽을 따라 들쭉날쭉한
    /// 선으로 보이지 않고 화면 밖에 놓인다.
    var raisedTop: CGFloat = 0
    @Environment(\.notchGlassMaterial) private var material

    var body: some View {
        let denser = max(0, 0.5 - clarity) * 2
        let clearer = max(0, clarity - 0.5) * 2
        let middle = (0.55 + 0.35 * denser) * (1 - clearer)
        let top = topBand ? 1 : middle
        let bottom = (0.3 + 0.5 * denser) * (1 - clearer)
        ZStack {
            if #available(macOS 26, *) {
                SurfaceGlass(material: material, tint: color.opacity(0.35 * (1 - clearer)))
                    .clipShape(RaisedTop(base: shape, lift: raisedTop))
                    .padding(.top, -raisedTop)
            }
            LinearGradient(stops: Self.stops(color, top: top, middle: middle, bottom: bottom, clearer: clearer),
                           startPoint: .top, endPoint: .bottom)
                .clipShape(shape)
            // 절반은 노치 마스크 밖에 있다.
            if material.rimmed {
                shape.stroke(LinearGradient(colors: [NotchPalette.ink.opacity(0.05), NotchPalette.ink.opacity(0.3)],
                                            startPoint: .top, endPoint: .bottom), lineWidth: 3)
            }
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
