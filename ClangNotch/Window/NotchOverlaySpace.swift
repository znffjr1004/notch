import AppKit

/// 노치 패널을 데스크탑 Spaces 밖으로 꺼내 비공개 SkyLight space로 옮긴다. Dock이 그 밖에
/// 있는 것과 같은 방식이다.
///
/// Stage Manager는 데스크탑 Space에 있는 모든 창을 현재 스테이지의 일부로 취급한다. 큰 창을
/// 재배치할 때(띠에서 앱 아이콘을 클릭) 노치가 그 창과 함께 밀려갔다가 띠 쪽으로 사라졌다
/// (2026-10-30). 어떤 데스크탑 Space에도 없는 창은 그대로 둔다. selector 0x7을 쓴
/// `SLSSpaceAddWindowsAndRemoveFromSpaces`는 창을 데스크탑 Spaces에서도 제거한다. 이전의
/// `CGSAddWindowsToSpaces`는 추가만 하고 거기에 남겨 두었다.
///
/// 절대 레벨 0은 일반 창 레벨을 유지한다. 앱 자체의 메뉴와 툴팁은 여전히 패널 위에 그려진다
/// (확인함). 멤버십은 마스크 0xF로 다시 읽는다. 비공개 space를 나열하는 유일한 마스크다.
/// 심볼이 없으면 패널은 있던 자리에 남는다.
enum NotchOverlaySpace {
    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias CreateFn = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SetLevelFn = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowFn = @convention(c) (Int32, CFArray) -> Int32
    private typealias MoveWindowsFn = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32
    private typealias CopySpacesFn = @convention(c) (Int32, Int32, CFArray) -> CFArray?

    private struct SkyLight {
        let connection: Int32
        let create: CreateFn
        let setLevel: SetLevelFn
        let show: ShowFn
        let moveWindows: MoveWindowsFn
        let copySpaces: CopySpacesFn
    }

    private static let skyLight: SkyLight? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else {
            return nil
        }
        func load<T>(_ name: String, as _: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let connection = load("SLSMainConnectionID", as: ConnectionFn.self),
              let create = load("SLSSpaceCreate", as: CreateFn.self),
              let setLevel = load("SLSSpaceSetAbsoluteLevel", as: SetLevelFn.self),
              let show = load("SLSShowSpaces", as: ShowFn.self),
              let moveWindows = load("SLSSpaceAddWindowsAndRemoveFromSpaces", as: MoveWindowsFn.self),
              let copySpaces = load("SLSCopySpacesForWindows", as: CopySpacesFn.self)
        else { return nil }
        return SkyLight(connection: connection(), create: create, setLevel: setLevel, show: show,
                        moveWindows: moveWindows, copySpaces: copySpaces)
    }()

    private static var spaceID: UInt64?

    /// 여러 번 호출해도 안전하다. 창이 이미 space에 있으면 아무 일도 하지 않는다.
    static func pin(_ window: NSWindow) {
        guard let skyLight, window.windowNumber > 0, let space = space(skyLight) else { return }
        guard !contains(window, space: space, skyLight) else { return }
        _ = skyLight.moveWindows(skyLight.connection, space, [NSNumber(value: window.windowNumber)] as CFArray, 0x7)
        debugLog("[NotchSpace] pinned: \(contains(window, space: space, skyLight))")
    }

    private static func space(_ skyLight: SkyLight) -> UInt64? {
        if let spaceID { return spaceID }
        let space = skyLight.create(skyLight.connection, 1, nil)
        guard space != 0 else { return nil }
        _ = skyLight.setLevel(skyLight.connection, space, 0)
        _ = skyLight.show(skyLight.connection, [NSNumber(value: space)] as CFArray)
        spaceID = space
        return space
    }

    private static func contains(_ window: NSWindow, space: UInt64, _ skyLight: SkyLight) -> Bool {
        let spaces = skyLight.copySpaces(skyLight.connection, 0xF, [NSNumber(value: window.windowNumber)] as CFArray)
        return (spaces as? [NSNumber])?.contains { $0.uint64Value == space } == true
    }
}
