import SwiftUI

/// 설정 › 실험 기능 › "Claude 아이콘에 모자 씌우기": 닫힌 윙의 Claude 아이콘 위에 얹는 작은
/// 모자로, 그 세션이 무엇으로 바쁜지 알려 준다(아이콘 모자).
enum ClaudeIconHat: Equatable {
    case hardhat, wizard, tophat, crown, propeller

    /// 이만큼 오래 돈 턴은 안전모를 쓴다.
    static let longTurn: TimeInterval = 120
    /// 서브에이전트가 동시에 이만큼이면 오케스트라다: 마법사 모자. 그보다 적으면 실크해트를 쓴다.
    static let orchestraSubagents = 3

    /// 작업 중인 세션의 모자로, 가장 말해 주는 것이 먼저다. 왕관은 여기에 없다:
    /// Done 아이콘에 얹는다. 프로펠러도 없다: 서브에이전트 아이콘 복사본마다 쓴다.
    static func wearing(_ state: ClaudeCodeState, now: Date) -> ClaudeIconHat? {
        if state.subagents.count >= orchestraSubagents { return .wizard }
        if !state.subagents.isEmpty { return .tophat }
        if let start = state.turnStartTime, now.timeIntervalSince(start) >= longTurn { return .hardhat }
        return nil
    }

    /// `state`가 안전모를 씌울 때, 아직 앞에 있다면 그 시각.
    static func hardhatDue(_ state: ClaudeCodeState, now: Date) -> Date? {
        guard state.subagents.isEmpty, let start = state.turnStartTime else { return nil }
        let due = start.addingTimeInterval(longTurn)
        return due > now ? due : nil
    }
}

/// `iconSize` 크기의 Claude 아이콘 위에 그리는 모자: 아이콘 위에 가운데 맞춰 얹는다. 레이아웃에서는
/// 아이콘의 크기를 차지하고 그 밖으로 그려진다. 픽셀이 아닌 매끄러운 모양이며, 노치 자체의
/// 어두운/밝은 색의 링이 아이콘에서 도려내는 것은 아이콘 지그재그 테두리와 같다.
struct ClaudeIconHatView: View {
    let hat: ClaudeIconHat
    var iconSize: CGFloat = 12
    /// 테두리가 노치 색을 칠하지 않고 아래를 도려낸다(직접 지정 노치 색에서 검은 외곽선이 안 생긴다).
    /// 합성 그룹 안(닫힌 날개 아이콘 스택·Done 아이콘)에서만 쓴다.
    var cutsOut = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if cutsOut {
                Canvas { context, size in
                    for piece in pieces(in: size) {
                        context.stroke(piece.path, with: .color(.black),
                                       style: StrokeStyle(lineWidth: 1.5 * iconSize / 12, lineJoin: .round))
                    }
                }
                .blendMode(.destinationOut)
            }
            Canvas { context, size in
                let unit = iconSize / 12
                let pieces = pieces(in: size)
                if !cutsOut {
                    let ring = GraphicsContext.Shading.color(colorScheme == .dark ? .black : .white)
                    for piece in pieces {
                        context.stroke(piece.path, with: ring, style: StrokeStyle(lineWidth: 1.5 * unit, lineJoin: .round))
                    }
                }
                for piece in pieces { context.fill(piece.path, with: .color(piece.color)) }
                if hat == .crown, let points = pieces.first {
                    // 왕관의 뾰족한 끝을 둥글린다.
                    context.stroke(points.path, with: .color(points.color),
                                   style: StrokeStyle(lineWidth: 0.45 * unit, lineJoin: .round))
                }
            }
        }
        .frame(width: iconSize * 2, height: iconSize * 2)
        .frame(width: iconSize, height: iconSize)
        .allowsHitTesting(false)
    }

    /// 모양은 아이콘 포인트 단위(12pt 아이콘)이고 모자 밑면의 가운데에서 시작한다.
    /// 밑면은 가운데에서 약간 오른쪽의 윗 광선 위에 기울어져 놓인다.
    private func pieces(in size: CGSize) -> [(path: Path, color: Color)] {
        let unit = iconSize / 12
        let transform = CGAffineTransform(translationX: size.width / 2 + unit, y: size.height / 2 - 3.5 * unit)
            .rotated(by: 13 * .pi / 180)
            .scaledBy(x: unit, y: unit)
        return Self.pieces(hat).map { (path: $0.path.applying(transform), color: $0.color) }
    }

    private static func pieces(_ hat: ClaudeIconHat) -> [(path: Path, color: Color)] {
        func box(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ radius: CGFloat) -> Path {
            Path(roundedRect: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0), cornerRadius: radius)
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
        func rgb(_ hex: UInt32) -> Color {
            Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
        }
        switch hat {
        case .hardhat:
            var dome = Path()
            dome.move(to: CGPoint(x: -3.1, y: 0.2))
            dome.addCurve(to: CGPoint(x: 3.1, y: 0.2), control1: CGPoint(x: -3.1, y: -4.9), control2: CGPoint(x: 3.1, y: -4.9))
            dome.closeSubpath()
            return [(dome, rgb(0xF6C624)),
                    (box(-0.75, -3.75, 0.75, 0.2, 0.7), rgb(0xFFE88A)),
                    (box(-4.1, -0.35, 4.1, 0.95, 0.65), rgb(0xE2A60B))]
        case .wizard:
            var cone = Path()
            cone.move(to: CGPoint(x: -2.7, y: 0.2))
            cone.addCurve(to: CGPoint(x: 1.5, y: -6.3), control1: CGPoint(x: -1.6, y: -2.6), control2: CGPoint(x: -0.6, y: -5.6))
            cone.addCurve(to: CGPoint(x: 2.7, y: 0.2), control1: CGPoint(x: 0.9, y: -4.4), control2: CGPoint(x: 1.9, y: -2.2))
            cone.closeSubpath()
            return [(cone, rgb(0x8A68E6)),
                    (Path(ellipseIn: CGRect(x: -4.1, y: -0.85, width: 8.2, height: 2)), rgb(0x6546C4)),
                    (dot(0.15, -2.2, 0.62), rgb(0xFFD84D))]
        case .tophat:
            // 검정이 아니라 회색: 검은 노치에서도 보여야 한다.
            return [(box(-2.5, -5, 2.5, 0.3, 0.55), rgb(0x5A5A64)),
                    (box(-2.5, -1.75, 2.5, -0.55, 0), rgb(0xF3F1EC)),
                    (box(-4, -0.35, 4, 0.85, 0.6), rgb(0x5A5A64))]
        case .propeller:
            var dome = Path()
            dome.move(to: CGPoint(x: -3.0, y: 0.4))
            dome.addCurve(to: CGPoint(x: 3.0, y: 0.4), control1: CGPoint(x: -3.0, y: -4.4), control2: CGPoint(x: 3.0, y: -4.4))
            dome.closeSubpath()
            var wedge = Path()
            wedge.move(to: CGPoint(x: 0, y: 0.4))
            wedge.addLine(to: CGPoint(x: -1.2, y: -3.2))
            wedge.addCurve(to: CGPoint(x: 1.2, y: -3.2), control1: CGPoint(x: -0.6, y: -3.5), control2: CGPoint(x: 0.6, y: -3.5))
            wedge.closeSubpath()
            let blade = rgb(0x3B82F6)
            return [(dome, rgb(0xF6C624)), (wedge, rgb(0xE5484D)), (box(-0.3, -5, 0.3, -3, 0.2), rgb(0x5A5A64)),
                    (Path(ellipseIn: CGRect(x: -3.6, y: -5.75, width: 3.4, height: 1.1)), blade),
                    (Path(ellipseIn: CGRect(x: 0.2, y: -5.75, width: 3.4, height: 1.1)), blade)]
        case .crown:
            var points = Path()
            points.addLines([CGPoint(x: -3.2, y: 0.5), CGPoint(x: -3.7, y: -3.3), CGPoint(x: -1.75, y: -1.7),
                             CGPoint(x: 0, y: -3.9), CGPoint(x: 1.75, y: -1.7), CGPoint(x: 3.7, y: -3.3),
                             CGPoint(x: 3.2, y: 0.5)])
            points.closeSubpath()
            let gold = rgb(0xF4C430)
            return [(points, gold),
                    (box(-3.2, -0.75, 3.2, 0.5, 0.3), rgb(0xD79C12)),
                    (dot(-3.7, -3.3, 0.5), gold), (dot(0, -3.9, 0.5), gold), (dot(3.7, -3.3, 0.5), gold),
                    (dot(0, -0.12, 0.5), rgb(0xE8554D))]
        }
    }
}
