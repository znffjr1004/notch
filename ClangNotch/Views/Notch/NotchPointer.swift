import Foundation

/// What the cursor and a click do to the notch. Hovering never opens it — `NotchHoverAction`
/// has no open case — and only a click does. The open panel folds only on a click outside it.
/// Pure, so `tests/NotchPointerChecks.swift` pins it.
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
    /// Reading the 완료 드롭다운 holds it open; it doesn't turn into the full panel.
    case holdDoneNotice
    case ignore
}

enum NotchTapAction: Equatable {
    case open
    /// A done flash on the closed notch jumps to that session instead of opening.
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
    // A question or permission dropdown is answered in place; a click must not replace it.
    guard c.isPeeking, !c.showsQuestionOrPermission else { return .ignore }
    return c.showsDoneNotice || c.showsTetherNotice ? .open : .ignore
}

enum NotchExitAction: Equatable {
    case stay
    /// The 완료 드롭다운 folds a moment after the cursor leaves it.
    case dismissDoneNoticeSoon
    case closeAfterDelay
}

/// The cursor leaving the notch. The open panel stays: a click outside closes it
/// (`notchOutsideClickCloses`).
func notchExitAction(_ c: NotchPointerContext) -> NotchExitAction {
    guard c.isPeeking else { return .stay }
    if c.showsQuestionOrPermission { return .stay }
    return c.showsDoneNotice ? .dismissDoneNoticeSoon : .closeAfterDelay
}

/// A click anywhere outside ClangNotch closes the open panel; a menu being tracked gets it instead.
func notchOutsideClickCloses(_ c: NotchPointerContext, isMenuTracking: Bool) -> Bool {
    !isMenuTracking && !c.isClosed && !c.isPeeking
}

enum NotchFileDragAction: Equatable {
    case openShelf
    case switchToShelf
    case none
}

/// A file dragged over the notch: the closed notch opens on the shelf, the open one turns to it.
/// A question or permission dropdown keeps its place.
func notchFileDragAction(_ c: NotchPointerContext, isTargeted: Bool, isShelf: Bool) -> NotchFileDragAction {
    guard isTargeted, !c.isPeeking else { return .none }
    if c.isClosed { return .openShelf }
    return isShelf ? .none : .switchToShelf
}

/// How far a press may move and still count as a click: past it, it is a drag (a file on its
/// way to the shelf, say), which leaves the open notch open.
let outsideClickSlop: CGFloat = 5

/// A press and release in another app that close the open notch: a click, not a drag.
func outsidePressIsClick(from down: CGPoint, to up: CGPoint) -> Bool {
    hypot(up.x - down.x, up.y - down.y) <= outsideClickSlop
}
