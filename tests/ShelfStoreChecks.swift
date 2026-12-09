import Foundation

// Rust 코어의 생성된 바인딩과 앱의 데모 스위치를 대신하는 스텁. 실제 `ShelfStore.swift`가
// 코어 없이 돌도록 한다: 저장을 실패시킬 수 있고 일부 경로를 사라진 것으로 보고하는
// 저장소(그래서 목록이 노치가 추측했을 것과 달라진다).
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

        // init_nonDemo_loadsCoreList: 앞선 실행이 저장한 것이 앱이 시작되자마자 보인다
        savedList = [ShelfEntry(path: "/saved", exists: true)]
        let store = ShelfStore.shared
        func paths() -> [String] { store.entries.map(\.path) }
        precondition(store.entries == savedList, "Starting up reads the saved shelf")

        // reload_nonDemo_readsCore: 선반을 다시 보이면 저장소를 읽는다(사라진 파일은 사라진 것으로 표시된다)
        savedList = [ShelfEntry(path: "/saved", exists: false)]
        let readsBefore = listCalls
        store.reload()
        precondition(listCalls == readsBefore + 1 && store.entries == savedList, "Reloading reads the store again")

        // clear_saveSucceeds_takesCoreList
        let clearsBefore = clearCalls
        store.clear()
        precondition(clearCalls == clearsBefore + 1 && store.entries.isEmpty && savedList.isEmpty, "Clear All empties the saved shelf")

        // update_saveSucceeds_takesCoreList: 코어는 떨어뜨린 경로가 사라졌다고 말하지만, 노치 자신의 추측은 있다고 했을 것이다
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

        // update_saveFails_keepsMemoryChange: 추가, 다시 추가(중복 없음), 제거, 비우기 모두 여전히 보인다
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

        // demo_reload_staysEmpty: 데모는 저장소도 읽지 않는다
        let listsBefore = listCalls
        store.reload()
        precondition(listCalls == listsBefore, "The demo never reads the store")
        DemoMode.isActive = false

        print("ShelfStoreChecks: all passed")
    }
}
