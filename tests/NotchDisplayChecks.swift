import AppKit

@main
struct NotchDisplayChecks {
    static func main() {
        func screen(_ uuid: String?, notch: Bool = false) -> NotchScreenCandidate {
            NotchScreenCandidate(uuid: uuid, hasNotch: notch)
        }
        let externalA = screen("A"), builtInB = screen("B", notch: true), externalC = screen("C")

        // choose_autoWithExternalPrimary_picksBuiltInNotch
        precondition(NotchDetector.choose([externalA, builtInB], saved: "") == 1, "Automatic picks the MacBook notch even when an external display is primary")
        // choose_savedConnected_picksSaved
        precondition(NotchDetector.choose([externalA, builtInB], saved: "A") == 0, "A picked display that is connected wins")
        // choose_savedMissing_fallsBackToNotch
        precondition(NotchDetector.choose([builtInB], saved: "A") == 0, "A picked display that went away falls back to the notch")
        // choose_noNotch_picksPrimary
        precondition(NotchDetector.choose([externalA, externalC], saved: "") == 0, "Lid closed: the primary display")
        // choose_savedSecondary_picksIt
        precondition(NotchDetector.choose([externalA, externalC], saved: "C") == 1, "A picked secondary display is used")
        // choose_noScreens_nil
        precondition(NotchDetector.choose([], saved: "A") == nil, "No screens: nothing to pick")
        // choose_emptySaved_nilUUIDNotMatched
        precondition(NotchDetector.choose([screen(nil), builtInB], saved: "") == 1, "Automatic never matches a screen without a UUID")

        let main: [String: Any] = ["Display Identifier": "Main"]
        let b: [String: Any] = ["Display Identifier": "B"]
        let x: [String: Any] = ["Display Identifier": "X"]
        func id(_ entry: [String: Any]?) -> String? { entry?["Display Identifier"] as? String }

        // notchSpaceEntry_matchesUUID
        precondition(id(FullScreenDetector.notchSpaceEntry([main, b], uuid: "B", isPrimary: false)) == "B", "The notch display's own Space")
        // notchSpaceEntry_noUUIDEntry_usesMain
        precondition(id(FullScreenDetector.notchSpaceEntry([main], uuid: "B", isPrimary: false)) == "Main", "Displays sharing Spaces: the one Main entry")
        // notchSpaceEntry_none_nil
        precondition(FullScreenDetector.notchSpaceEntry([x], uuid: "B", isPrimary: false) == nil, "No entry for the notch display")
        // notchSpaceEntry_nilUUID_primary_usesMain
        precondition(id(FullScreenDetector.notchSpaceEntry([main], uuid: nil, isPrimary: true)) == "Main", "Unknown UUID on the primary: Main")
        // notchSpaceEntry_nilUUID_secondary_nil
        precondition(FullScreenDetector.notchSpaceEntry([main], uuid: nil, isPrimary: false) == nil, "Unknown UUID on a secondary display must not borrow the primary's Space")

        print("NotchDisplayChecks: all passed")
    }
}
