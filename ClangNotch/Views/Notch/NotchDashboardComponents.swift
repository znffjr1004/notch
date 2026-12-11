import SwiftUI

enum NotchPalette {
    static let accent = Color(red: 0.57, green: 0.88, blue: 0.77)
    static let background = Color(red: 0.045, green: 0.055, blue: 0.065)
    /// 노치 안의 글자와 선 색: 어두운 노치에서는 흰색, 밝은 노치에서는 검정.
    /// 설정 › 노치 › 노치 색에서 노치가 정하는 `colorScheme`을 따른다.
    static let ink = dynamic(dark: .white, light: .black)
    /// `ink`의 반대로, ink로 채운 모양 위의 글자에 쓴다.
    static let inkInverse = dynamic(dark: .black, light: .white)

    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

extension View {
    /// 섹션(기본값)은 상자 없이 위쪽 헤어라인만 두고 글자를 노치의 글자와 줄 맞춘다: 섹션마다 상자를
    /// 두르면 어지러웠다(업스트림 4be8b20). `rail`(NEEDS YOU, 왼쪽 3pt 막대 — 기다리는 에이전트의 색)이
    /// 있는 것과 목록 행(`cornerRadius` 12 미만)은 상자를 유지한다.
    @ViewBuilder
    func notchCard(cornerRadius: CGFloat = 14, rail: Color? = nil) -> some View {
        if rail == nil && cornerRadius >= 12 {
            overlay(alignment: .top) {
                Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 1)
            }
        } else {
            notchBox(cornerRadius: cornerRadius, rail: rail)
        }
    }

    private func notchBox(cornerRadius: CGFloat, rail: Color?) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return modifier(NotchCardEdge(shape: shape))
            .notchPiece(shape, fill: NotchPalette.ink.opacity(0.05), slab: true)
            .overlay(alignment: .leading) {
                if let rail {
                    Capsule()
                        .fill(rail)
                        .frame(width: 3)
                        .padding(.vertical, 10)
                        .padding(.leading, 4)
                }
            }
    }
}

/// 카드의 헤어라인: 유리는 자기 가장자리를 그린다.
private struct NotchCardEdge: ViewModifier {
    let shape: RoundedRectangle
    @Environment(\.notchGlass) private var glass

    func body(content: Content) -> some View {
        content.overlay { if !glass { shape.strokeBorder(NotchPalette.ink.opacity(0.08), lineWidth: 1) } }
    }
}

extension NotchMode {
    var icon: String {
        switch self {
        case .ai: return "sparkles"
        case .volume: return "slider.horizontal.3"
        case .keyboardLock: return "keyboard"
        case .battery: return "battery.75percent"
        case .shelf: return "tray.full"
        }
    }

    var title: String {
        switch self {
        case .ai: return "Agent overview"
        case .volume: return "Audio mixer"
        case .keyboardLock: return "Keyboard lock"
        case .battery: return "Device batteries"
        case .shelf: return "File shelf"
        }
    }

    var subtitle: String {
        switch self {
        case .ai: return L("실시간 활동, 열린 세션, 응답을 기다리는 결정.", "Live activity, open sessions, and decisions waiting for you.")
        case .volume: return L("앱마다 볼륨을 맞춥니다.", "Find the right balance for each app.")
        case .keyboardLock: return L("키보드를 닦는 동안 입력을 막습니다.", "A moment to clean your keyboard.")
        case .battery: return L("주변 기기의 배터리를 확인합니다.", "A quick check on the devices around you.")
        case .shelf: return L("노치로 끌어다 놓은 파일을 잠시 둡니다.", "Drop files on the notch to keep them at hand.")
        }
    }
}

/// 누르는 동안 0.9로 눌리는 평범한 버튼(boring.notch의 ScaleButtonStyle).
struct NotchPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// 탭 칩처럼 가리키거나 누르면 배경이 밝아지는 평범한 버튼.
/// `base`는 이미 배경이 있는 행의 평소 채움이다.
struct NotchHoverButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 8
    var base: Double = 0

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, cornerRadius: cornerRadius, base: base)
    }

    private struct HoverBody: View {
        let configuration: ButtonStyleConfiguration
        let cornerRadius: CGFloat
        let base: Double
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(NotchPalette.ink.opacity(base + (configuration.isPressed ? 0.07 : hovering ? 0.035 : 0)),
                            in: RoundedRectangle(cornerRadius: cornerRadius))
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
                .onHover { hovering = $0 }
        }
    }
}

struct NotchNavigationButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let mode: NotchMode
    let selected: Bool
    let needsAttention: Bool
    /// 모든 칩이 공유해서 선택된 캡슐이 탭에서 탭으로 미끄러진다.
    let namespace: Namespace.ID
    var matchID = "selectedChip"
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: mode.icon)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .scaleEffect(selected && !reduceMotion ? 1.08 : 1)
                if selected {
                    Text(mode.label)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }
                if needsAttention {
                    Circle().fill(.red).frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(selected ? NotchPalette.ink : NotchPalette.ink.opacity(hovering ? 0.85 : 0.5))
            .padding(.horizontal, 10)
            .frame(height: 37)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(NotchPalette.ink.opacity(0.12))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(NotchPalette.ink.opacity(0.08), lineWidth: 1))
                        .matchedGeometryEffect(id: matchID, in: namespace)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(NotchPalette.ink.opacity(0.06))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .interactiveSpring(response: 0.3, dampingFraction: 0.86),
                   value: selected)
        .accessibilityLabel(mode.title)
        .accessibilityValue(selected ? L("선택됨", "Selected") : "")
        .help(mode.subtitle)
    }
}

struct NotchSection<Content: View>: View {
    let title: String?
    var rail: Color? = nil
    var onDismiss: (() -> Void)? = nil
    let content: Content

    init(title: String? = nil, rail: Color? = nil,
         onDismiss: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.rail = rail
        self.onDismiss = onDismiss
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(spacing: 0) {
                    // 작고 자간이 넓은 레이블로, cyclop/Sapphire가 카드 머리를 다는 방식이다.
                    Text(title)
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundColor(NotchPalette.ink.opacity(0.4))
                        .lineLimit(1)
                    if let onDismiss {
                        Spacer(minLength: 0)
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10))
                                .foregroundColor(NotchPalette.ink.opacity(0.55))
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("닫기", "Dismiss"))
                        .padding(.vertical, -5)
                    }
                }
            }

            content
        }
        .padding(.horizontal, rail == nil ? 0 : 14)
        .padding(.vertical, rail == nil ? 12 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchCard(rail: rail)
    }
}

struct NotchControlButton: View {
    let systemName: String
    var tint: Color? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        // 패딩과 원이 레이블 안에 있어서 원 전체를 클릭할 수 있다.
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(tint ?? NotchPalette.ink.opacity(0.75))
                .padding(6)
                .background(Circle().fill(NotchPalette.ink.opacity(hovering ? 0.16 : 0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(NotchPressButtonStyle())
        .onHover { hovering = $0 }
    }
}
