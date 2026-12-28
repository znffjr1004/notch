import SwiftUI

/// 확장된 노치의 탭 칩을 드래그로 순서를 바꾸는 목록. `AppSettings.notchModeOrder` 에 `NotchMode` rawValue 를 쉼표로
/// 이어 저장한다. 탭이 있는지는 설정 › 기능 › 노치 탭의 해당 기능 스위치로만 정해지며, 기능이 꺼진 탭은 여기서 흐리게
/// 보인다. 눈 아이콘은 켜진 탭을 독의 ⋯ 안으로 옮길 뿐이다.
struct NotchTabOrderView: View {
    @ObservedObject private var settings = AppSettings.shared

    private var modes: [NotchMode] { NotchMode.order(from: settings.notchModeOrder) }

    private var hidden: Set<NotchMode> { NotchMode.hidden(from: settings.notchHiddenModes) }

    var body: some View {
        Text(L("드래그로 순서 변경. 눈 아이콘을 끄면 하단 바의 ⋯ 안으로 숨김.",
               "Drag to reorder. Turn off the eye to keep a tab behind ⋯ in the bar."))
            .font(.caption)
            .foregroundStyle(.secondary)
        List {
            ForEach(modes) { mode in
                let on = isOn(mode)
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Text(mode.label)
                        .font(.system(size: 12))
                        .foregroundStyle(on ? .primary : .secondary)
                    Spacer()
                    if !on {
                        Text(L("기능 꺼짐", "Feature off"))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    if mode != .ai { eye(mode) }
                }
                .padding(.vertical, 1)
            }
            .onMove { source, destination in
                var reordered = modes
                reordered.move(fromOffsets: source, toOffset: destination)
                settings.notchModeOrder = reordered.map(\.rawValue).joined(separator: ",")
            }
        }
        // 행 수에 맞춘 크기 — 고정 높이는 안 맞는 탭을 조용히 가리고, 그러면 "그 탭은 추가된 적이 없다"로 읽힌다.
        .frame(height: CGFloat(modes.count) * 26 + 16)
    }

    private func eye(_ mode: NotchMode) -> some View {
        let isHidden = hidden.contains(mode)
        let title = isHidden ? L("하단 바에 표시", "Show in the bar") : L("하단 바에서 숨기기", "Hide from the bar")
        return Button {
            settings.notchHiddenModes = hidden.symmetricDifference([mode]).map(\.rawValue).sorted().joined(separator: ",")
        } label: {
            Image(systemName: isHidden ? "eye.slash" : "eye")
                .font(.system(size: 11))
                .foregroundStyle(isHidden ? .tertiary : .secondary)
                .frame(width: 24, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(mode.label), \(title)")
        .help(title)
    }

    /// 각 탭 뒤의 설정 › 기능 스위치(Agents 는 없다).
    private func isOn(_ mode: NotchMode) -> Bool {
        switch mode {
        case .ai:           return true
        case .volume:       return settings.enableAudioMixer
        case .keyboardLock: return settings.enableKeyboardLock
        case .battery:      return settings.enableBattery
        case .shelf:        return true
        }
    }
}
