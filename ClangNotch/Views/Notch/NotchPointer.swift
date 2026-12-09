import Foundation

/// 커서와 클릭이 노치에 하는 일. 가리키는 것만으로는 노치가 열리지 않고 — `NotchHoverAction`에
/// 열기 케이스가 없다 — 클릭만 연다. 열린 패널은 바깥을 클릭할 때만 접힌다.
/// 순수 로직이라 `tests/NotchPointerChecks.swift`가 고정한다.
struct NotchPointerContext {
    var isClosed: Bool
    var isPeeking: Bool
    var hasDoneFlashTurn: Bool
    var showsDoneNotice: Bool
    var showsTetherNotice: Bool
    var showsQuestionOrPermission: Bool
}

enum NotchHoverAction: Equatable {
    case grow
    /// 완료 드롭다운을 읽는 동안은 열린 채로 있고, 전체 패널로 바뀌지 않는다.
    case holdDoneNotice
    case ignore
}

enum NotchTapAction: Equatable {
    case open
    /// 닫힌 노치의 완료 플래시는 열지 않고 그 세션으로 이동한다.
    case focusDoneSession
    case ignore
}

func notchHoverAction(_ c: NotchPointerContext) -> NotchHoverAction {
    if c.isPeeking && c.showsQuestionOrPermission { return .ignore }
    if c.isPeeking && c.showsDoneNotice { return .holdDoneNotice }
    return c.isClosed ? .grow : .ignore
}

func notchTapAction(_ c: NotchPointerContext) -> NotchTapAction {
    if c.isClosed { return c.hasDoneFlashTurn ? .focusDoneSession : .open }
    // 질문이나 권한 드롭다운은 그 자리에서 답한다: 클릭이 그것을 대체해서는 안 된다.
    guard c.isPeeking, !c.showsQuestionOrPermission else { return .ignore }
    return c.showsDoneNotice || c.showsTetherNotice ? .open : .ignore
}

enum NotchExitAction: Equatable {
    case stay
    /// 완료 드롭다운은 커서가 벗어난 잠시 뒤에 접힌다.
    case dismissDoneNoticeSoon
    case closeAfterDelay
}

/// 커서가 노치를 벗어남. 열린 패널은 그대로 있다: 바깥을 클릭하면 닫힌다
/// (`notchOutsideClickCloses`).
func notchExitAction(_ c: NotchPointerContext) -> NotchExitAction {
    guard c.isPeeking else { return .stay }
    if c.showsQuestionOrPermission { return .stay }
    return c.showsDoneNotice ? .dismissDoneNoticeSoon : .closeAfterDelay
}

/// ClangNotch 바깥 어디를 클릭해도 열린 패널이 닫힌다. 추적 중인 메뉴가 있으면 클릭은 그쪽으로 간다.
func notchOutsideClickCloses(_ c: NotchPointerContext, isMenuTracking: Bool) -> Bool {
    !isMenuTracking && !c.isClosed && !c.isPeeking
}

enum NotchFileDragAction: Equatable {
    case openShelf
    case switchToShelf
    case none
}

/// 노치 위로 끌려온 파일: 닫힌 노치는 선반이 열린 상태로 열리고, 열린 노치는 선반으로 전환된다.
/// 질문이나 권한 드롭다운은 제자리를 지킨다.
func notchFileDragAction(_ c: NotchPointerContext, isTargeted: Bool, isShelf: Bool) -> NotchFileDragAction {
    guard isTargeted, !c.isPeeking else { return .none }
    if c.isClosed { return .openShelf }
    return isShelf ? .none : .switchToShelf
}

/// 눌렀을 때 클릭으로 치는 이동 한계: 그 이상이면 드래그(예컨대 선반으로 가는 파일)이며,
/// 열린 노치는 열린 채로 둔다.
let outsideClickSlop: CGFloat = 5

/// 다른 앱에서 열린 노치를 닫는 누름과 뗌: 드래그가 아니라 클릭.
func outsidePressIsClick(from down: CGPoint, to up: CGPoint) -> Bool {
    hypot(up.x - down.x, up.y - down.y) <= outsideClickSlop
}
