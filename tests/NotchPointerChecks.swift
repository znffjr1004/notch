import Foundation

@main
struct NotchPointerChecks {
    static func main() {
        func ctx(closed: Bool = false, peeking: Bool = false, doneFlashTurn: Bool = false,
                 done: Bool = false, tether: Bool = false, question: Bool = false) -> NotchPointerContext {
            NotchPointerContext(isClosed: closed, isPeeking: peeking, hasDoneFlashTurn: doneFlashTurn,
                                showsDoneNotice: done, showsTetherNotice: tether, showsQuestionOrPermission: question)
        }

        // handleHover_closedEnter_growsWithoutOpening
        precondition(notchHoverAction(ctx(closed: true)) == .grow, "Hovering the closed notch only grows it")
        // handleHover_questionPeekEnter_staysUngrown
        precondition(notchHoverAction(ctx(peeking: true, question: true)) == .ignore, "A question dropdown ignores hover")
        // handleHover_donePeekEnter_holdsNotice
        precondition(notchHoverAction(ctx(peeking: true, done: true)) == .holdDoneNotice, "Hover holds the done dropdown")
        // handleHover_tetherPeekEnter_staysUngrown
        precondition(notchHoverAction(ctx(peeking: true, tether: true)) == .ignore, "A tether dropdown doesn't grow on hover")
        // handleHover_openEnter_ignored
        precondition(notchHoverAction(ctx()) == .ignore, "The open panel ignores hover")

        // notchTap_closed_opensPanel
        precondition(notchTapAction(ctx(closed: true)) == .open, "A click opens the closed notch")
        // notchTap_closedWithDoneFlash_focusesSessionInsteadOfOpening
        precondition(notchTapAction(ctx(closed: true, doneFlashTurn: true)) == .focusDoneSession, "A done flash jumps to its session")
        // notchTap_donePeek_opensPanel
        precondition(notchTapAction(ctx(peeking: true, done: true)) == .open, "A click on the done dropdown opens the notch")
        // notchTap_tetherPeek_opensPanel
        precondition(notchTapAction(ctx(peeking: true, tether: true)) == .open, "A click on the tether dropdown opens the notch")
        // notchTap_questionPeek_doesNothing
        precondition(notchTapAction(ctx(peeking: true, tether: true, question: true)) == .ignore, "A question dropdown keeps its place")
        // notchTap_bareShrinkingPeek_doesNothing
        precondition(notchTapAction(ctx(peeking: true)) == .ignore, "A dropdown with nothing left in it doesn't open on a click")
        // notchTap_open_doesNothing
        precondition(notchTapAction(ctx()) == .ignore, "A click inside the open panel doesn't reopen it")

        // notchExit_openPanel_stays
        precondition(notchExitAction(ctx()) == .stay, "Leaving the open panel keeps it open")
        // notchExit_closed_stays
        precondition(notchExitAction(ctx(closed: true)) == .stay, "Leaving the closed notch has nothing to close")
        // notchExit_questionPeek_stays
        precondition(notchExitAction(ctx(peeking: true, question: true)) == .stay, "A question dropdown waits for its answer")
        // notchExit_donePeek_dismissesSoon
        precondition(notchExitAction(ctx(peeking: true, done: true)) == .dismissDoneNoticeSoon, "The done dropdown folds soon after")
        // notchExit_tetherPeek_closesAfterDelay
        precondition(notchExitAction(ctx(peeking: true, tether: true)) == .closeAfterDelay, "Other dropdowns fold after the delay")

        // outsideClick_openPanel_closes
        precondition(notchOutsideClickCloses(ctx(), isMenuTracking: false), "A click outside folds the open panel")
        // outsideClick_menuTracking_ignored
        precondition(!notchOutsideClickCloses(ctx(), isMenuTracking: true), "A click that closes a menu leaves the panel open")
        // outsideClick_closed_ignored
        precondition(!notchOutsideClickCloses(ctx(closed: true), isMenuTracking: false), "A click outside the closed notch does nothing")
        // outsideClick_peeking_ignored
        precondition(!notchOutsideClickCloses(ctx(peeking: true, done: true), isMenuTracking: false), "Dropdowns keep their own timing")

        // fileDrag_closedTargeted_opensShelf
        precondition(notchFileDragAction(ctx(closed: true), isTargeted: true, isShelf: false) == .openShelf, "A file over the closed notch opens the shelf")
        // fileDrag_openOtherTab_switchesToShelf
        precondition(notchFileDragAction(ctx(), isTargeted: true, isShelf: false) == .switchToShelf, "A file over another tab turns to the shelf")
        // fileDrag_openShelf_none
        precondition(notchFileDragAction(ctx(), isTargeted: true, isShelf: true) == .none, "Already on the shelf: nothing to do")
        // fileDrag_peeking_none
        precondition(notchFileDragAction(ctx(peeking: true, question: true), isTargeted: true, isShelf: false) == .none, "A question dropdown keeps its place")
        // fileDrag_notTargeted_none
        precondition(notchFileDragAction(ctx(closed: true), isTargeted: false, isShelf: false) == .none, "A drag leaving the notch does nothing")

        // outsidePress_withinSlop_isClick
        precondition(outsidePressIsClick(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 103, y: 104)), "A press that barely moves is a click")
        // outsidePress_pastSlop_isDrag
        precondition(!outsidePressIsClick(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 100, y: 106)), "A press that moves away is a drag and keeps the notch open")

        print("NotchPointerChecks: all passed")
    }
}
