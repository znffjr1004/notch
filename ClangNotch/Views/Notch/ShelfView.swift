import SwiftUI
import AppKit

/// The Shelf tab: files dropped on the notch. Drag one out to another app, click it to show it
/// in Finder; a file that has since gone shows dimmed.
struct ShelfView: View {
    @ObservedObject var store: ShelfStore

    var body: some View {
        Group {
            if store.entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(L("파일을 노치로 끌어다 놓으세요", "Drag files onto the notch"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 6) {
                    HStack {
                        Spacer()
                        Button(L("모두 비우기", "Clear All")) { store.clear() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    ScrollView(.vertical) {
                        VStack(spacing: 4) {
                            ForEach(store.entries, id: \.path) { entry in
                                ShelfRow(entry: entry, onRemove: { store.remove(entry.path) })
                            }
                        }
                    }
                }
            }
        }
        .onAppear { store.reload() }
    }
}

private struct ShelfRow: View {
    let entry: ShelfEntry
    let onRemove: () -> Void
    @State private var hovering = false

    private var url: URL { URL(fileURLWithPath: entry.path) }

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: entry.path))
                .resizable()
                .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(entry.exists ? url.deletingLastPathComponent().lastPathComponent : L("없음", "Missing"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(NotchPalette.ink.opacity(hovering ? 0.07 : 0.035), in: RoundedRectangle(cornerRadius: 8))
        .opacity(entry.exists ? 1 : 0.45)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            guard entry.exists else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        .onDrag {
            entry.exists ? (NSItemProvider(contentsOf: url) ?? NSItemProvider()) : NSItemProvider()
        }
        .contextMenu {
            Button(L("Finder에서 보기", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .disabled(!entry.exists)
            Button(L("선반에서 빼기", "Remove from Shelf"), action: onRemove)
        }
        .help(entry.path)
    }
}
