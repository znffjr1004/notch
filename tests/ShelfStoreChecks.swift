import Foundation

// Stand-ins for the Rust core's generated bindings and the app's demo switch, so the real
// `ShelfStore.swift` runs without the core: a store that can be told to fail its saves, and
// that reports some paths as gone (so its list differs from what the notch would guess).
struct ShelfEntry: Equatable {
    var path: String
    var exists: Bool
}
enum FakeShelfError: Error { case io }
enum DemoMode { static var isActive = false }
func debugLog(_ message: @autoclosure () -> String) {}

var savedList: [ShelfEntry] = []
var failSaves = false
var missingPaths: Set<String> = []
var listCalls = 0
var addCalls = 0
var removeCalls = 0
var clearCalls = 0

func shelfList(store: String) -> [ShelfEntry] {
    listCalls += 1
    return savedList
}

func shelfAdd(store: String, paths: [String]) throws -> [ShelfEntry] {
    addCalls += 1
    guard !failSaves else { throw FakeShelfError.io }
    savedList = paths.map { ShelfEntry(path: $0, exists: !missingPaths.contains($0)) }
        + savedList.filter { !paths.contains($0.path) }
    return savedList
}

func shelfRemove(store: String, path: String) throws -> [ShelfEntry] {
    removeCalls += 1
    guard !failSaves else { throw FakeShelfError.io }
    savedList.removeAll { $0.path == path }
    return savedList
}

func shelfClear(store: String) throws -> [ShelfEntry] {
    clearCalls += 1
    guard !failSaves else { throw FakeShelfError.io }
    savedList = []
    return savedList
}

@main
struct ShelfStoreChecks {
    @MainActor static func main() {
        func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

        // init_nonDemo_loadsCoreList: what an earlier run saved shows as soon as the app starts
        savedList = [ShelfEntry(path: "/saved", exists: true)]
        let store = ShelfStore.shared
        func paths() -> [String] { store.entries.map(\.path) }
        precondition(store.entries == savedList, "Starting up reads the saved shelf")

        // reload_nonDemo_readsCore: showing the shelf again reads the store (a file that went away shows as gone)
        savedList = [ShelfEntry(path: "/saved", exists: false)]
        let readsBefore = listCalls
        store.reload()
        precondition(listCalls == readsBefore + 1 && store.entries == savedList, "Reloading reads the store again")

        // clear_saveSucceeds_takesCoreList
        let clearsBefore = clearCalls
        store.clear()
        precondition(clearCalls == clearsBefore + 1 && store.entries.isEmpty && savedList.isEmpty, "Clear All empties the saved shelf")

        // update_saveSucceeds_takesCoreList: the core says the dropped path is gone; the notch's own guess would say it is there
        missingPaths = ["/gone"]
        store.add([url("/gone")])
        precondition(store.entries == [ShelfEntry(path: "/gone", exists: false)], "A saved add shows the core's list, not a guess")
        store.add([url("/a")])
        precondition(paths() == ["/a", "/gone"], "A saved add goes to the front")

        // remove_saveSucceeds_takesCoreList
        let removesBefore = removeCalls
        store.remove("/gone")
        precondition(removeCalls == removesBefore + 1 && store.entries == savedList && paths() == ["/a"], "Remove from Shelf takes it out of the saved shelf")

        // add_empty_skipsCore
        let callsBefore = addCalls
        store.add([])
        precondition(addCalls == callsBefore, "Nothing dropped: the core isn't asked")

        // update_saveFails_keepsMemoryChange: add, re-add (no duplicate), remove and clear all still show
        failSaves = true
        store.add([url("/b")])
        precondition(paths() == ["/b", "/a"] && savedList.map(\.path) == ["/a"], "A failed save still shows the drop")
        store.add([url("/a")])
        precondition(paths() == ["/a", "/b"], "A failed save moves a path to the front without a duplicate")
        store.remove("/b")
        precondition(paths() == ["/a"], "A failed remove still takes it off the shelf")
        store.clear()
        precondition(store.entries.isEmpty, "A failed clear still empties the shelf")
        failSaves = false

        // demo_add_skipsCore
        DemoMode.isActive = true
        let savedBefore = savedList
        store.add([url("/c")])
        precondition(paths().first == "/c" && savedList == savedBefore, "The demo never writes the store")

        // demo_reload_staysEmpty: the demo never reads the store either
        let listsBefore = listCalls
        store.reload()
        precondition(listCalls == listsBefore, "The demo never reads the store")
        DemoMode.isActive = false

        print("ShelfStoreChecks: all passed")
    }
}
