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

        print("NotchPointerChecks: all passed")
    }
}
