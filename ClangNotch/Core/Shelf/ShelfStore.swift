import Foundation

/// The file shelf: paths dropped on the notch, newest first. The list and its file live in the
/// Rust core (`shelf_*`); this keeps the notch's copy and redraws it.
@MainActor
final class ShelfStore: ObservableObject {
    static let shared = ShelfStore()

    @Published private(set) var entries: [ShelfEntry] = []

    /// `~/Library/Application Support/ClangNotch/shelf.txt`, one path per line.
    private let store: String = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ClangNotch/shelf.txt").path

    private init() {
        reload()
    }

    /// Reads the list again, and whether each file is still there.
    func reload() {
        // The demo never reads this Mac's files: a recording must not show real paths.
        guard !DemoMode.isActive else { return }
        entries = shelfList(store: store)
    }

    func add(_ urls: [URL]) {
        let paths = urls.map(\.path)
        guard !paths.isEmpty else { return }
        update("add", inMemory: { list in
            paths.map { ShelfEntry(path: $0, exists: true) } + list.filter { !paths.contains($0.path) }
        }) { try shelfAdd(store: store, paths: paths) }
    }

    func remove(_ path: String) {
        update("remove", inMemory: { $0.filter { $0.path != path } }) { try shelfRemove(store: store, path: path) }
    }

    func clear() {
        update("clear", inMemory: { _ in [] }) { try shelfClear(store: store) }
    }

    /// The list the core saved and returns. The demo never touches this Mac's files, and a save
    /// that fails still shows the change until the shelf is shown again (it then reloads from
    /// disk): both change the notch's copy only.
    private func update(_ action: String, inMemory: ([ShelfEntry]) -> [ShelfEntry], _ save: () throws -> [ShelfEntry]) {
        guard !DemoMode.isActive else { entries = inMemory(entries); return }
        do {
            entries = try save()
        } catch {
            debugLog("[Shelf] Could not \(action): \(error)")
            entries = inMemory(entries)
        }
    }
}
