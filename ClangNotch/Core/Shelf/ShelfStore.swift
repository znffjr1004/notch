import Foundation

/// 파일 선반: 노치에 떨어뜨린 경로, 최신순. 목록과 그 파일은 Rust 코어(`shelf_*`)에 있고,
/// 여기서는 노치용 사본을 들고 있다가 다시 그린다.
@MainActor
final class ShelfStore: ObservableObject {
    static let shared = ShelfStore()

    @Published private(set) var entries: [ShelfEntry] = []

    /// `~/Library/Application Support/ClangNotch/shelf.txt`, 한 줄에 경로 하나.
    private let store: String = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ClangNotch/shelf.txt").path

    private init() {
        reload()
    }

    /// 목록을 다시 읽고, 각 파일이 아직 있는지도 확인한다.
    func reload() {
        // 데모는 이 Mac의 파일을 읽지 않는다: 녹화에 실제 경로가 보이면 안 된다.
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

    /// 코어가 저장해 돌려준 목록. 데모는 이 Mac의 파일을 건드리지 않으며, 실패한 저장은 선반이
    /// 다시 보일 때까지(그때 디스크에서 다시 읽는다) 변경을 그대로 보여 준다. 둘 다 노치의
    /// 사본만 바꾼다.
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
