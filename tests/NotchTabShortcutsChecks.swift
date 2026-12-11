import Carbon.HIToolbox
import CoreGraphics

@main
struct NotchTabShortcutsChecks {
    static func main() {
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5].map { Int64($0) }
        for (index, code) in digits.enumerated() {
            precondition(NotchTabShortcuts.tabIndex(keyCode: code, flags: .maskCommand) == index, "⌘\(index + 1) picks tab \(index + 1)")
        }
        precondition(NotchTabShortcuts.tabIndex(keyCode: Int64(kVK_ANSI_6), flags: .maskCommand) == nil, "⌘6 passes on: there are five tabs")
        precondition(NotchTabShortcuts.tabIndex(keyCode: Int64(kVK_ANSI_7), flags: .maskCommand) == nil, "⌘7 passes on")
        precondition(NotchTabShortcuts.tabIndex(keyCode: Int64(kVK_ANSI_1), flags: [.maskCommand, .maskShift]) == nil, "⌘⇧1 passes on")
        precondition(NotchTabShortcuts.tabIndex(keyCode: Int64(kVK_ANSI_1), flags: []) == nil, "A bare 1 passes on")
        precondition(NotchTabShortcuts.tabIndex(keyCode: Int64(kVK_ANSI_1), flags: [.maskCommand, .maskAlphaShift]) == 0, "Caps lock doesn't count")
        print("NotchTabShortcutsChecks: all passed")
    }
}
