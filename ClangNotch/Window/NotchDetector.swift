import AppKit

extension NSScreen {
    /// The display's UUID as CoreGraphics reports it; a monitor keeps it across reconnects.
    var displayUUID: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(CGDirectDisplayID(number.uint32Value))?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

/// A connected screen as `NotchDetector.choose` sees it.
struct NotchScreenCandidate {
    let uuid: String?
    let hasNotch: Bool
}

extension Notification.Name {
    /// 설정 › 노치 › 표시 › "노치를 띄울 화면" changed: place and size the notch again.
    static let notchDisplayDidChange = Notification.Name("ClangNotch.notchDisplayDidChange")
}

struct NotchDetector {

    // MARK: - Display resolution

    /// The screen picked in 설정 › 노치 › 표시 (`notchDisplayUUID`) while it is connected;
    /// otherwise the MacBook's notched screen, and without one the primary display.
    static var notchScreen: NSScreen? {
        let screens = NSScreen.screens
        let saved = UserDefaults.standard.string(forKey: "notchDisplayUUID") ?? ""
        // UUIDs only matter for a saved pick; skip reading them on the automatic choice.
        let candidates = screens.map {
            NotchScreenCandidate(uuid: saved.isEmpty ? nil : $0.displayUUID, hasNotch: $0.safeAreaInsets.top > 0)
        }
        guard let index = choose(candidates, saved: saved) else { return NSScreen.main }
        return screens[index]
    }

    /// Index of the screen for the notch among `candidates` (in `NSScreen.screens` order, the
    /// primary first): the saved one if connected, else the first with a notch, else the primary.
    /// The primary is `screens.first`, not `NSScreen.main`: `main` follows keyboard focus, which a
    /// Sidecar iPad can briefly take, and an iPad is never primary.
    static func choose(_ candidates: [NotchScreenCandidate], saved: String) -> Int? {
        guard !candidates.isEmpty else { return nil }
        if !saved.isEmpty, let index = candidates.firstIndex(where: { $0.uuid == saved }) {
            return index
        }
        return candidates.firstIndex(where: \.hasNotch) ?? 0
    }
}
