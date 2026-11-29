import Carbon.HIToolbox
import Foundation

extension Notification.Name {
    /// ⌃⌥⌘J from anywhere: open the next session waiting on you (`WaitingSessionHotKey`).
    static let jumpToWaitingSession = Notification.Name("jumpToWaitingSession")
}

/// A system-wide ⌃⌥⌘J that brings up the next session waiting on you. A Carbon hot key: it
/// needs no Accessibility permission and takes only this one combination from other apps.
enum WaitingSessionHotKey {
    private static var hotKey: EventHotKeyRef?
    private static var eventHandler: EventHandlerRef?

    static func setEnabled(_ enabled: Bool) {
        if enabled, hotKey == nil {
            if eventHandler == nil {
                var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
                InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                    NotificationCenter.default.post(name: .jumpToWaitingSession, object: nil)
                    return noErr
                }, 1, &spec, nil, &eventHandler)
            }
            let status = RegisterEventHotKey(UInt32(kVK_ANSI_J), UInt32(cmdKey | optionKey | controlKey),
                                             EventHotKeyID(signature: OSType(0x434E_4A50), id: 1),  // "CNJP"
                                             GetApplicationEventTarget(), 0, &hotKey)
            if status != noErr {
                NSLog("ClangNotch: ⌃⌥⌘J is taken by another app (\(status))")
                hotKey = nil
            }
        } else if !enabled, let key = hotKey {
            UnregisterEventHotKey(key)
            hotKey = nil
        }
    }

    /// ⌃⌥⌘J's stops, in order and each once: approvals waiting in the notch (oldest first),
    /// Claude sessions whose own prompt asks for permission, Claude questions, Codex questions.
    /// A stop is "claude:<id>" or "codex:<id>".
    static func stops(queued: [(isCodex: Bool, sessionId: String)], claudePermissions: [String],
                      claudeQuestions: [String], codexQuestions: [String]) -> [String] {
        let all = queued.map { ($0.isCodex ? "codex:" : "claude:") + $0.sessionId }
            + claudePermissions.map { "claude:" + $0 }
            + claudeQuestions.map { "claude:" + $0 }
            + codexQuestions.map { "codex:" + $0 }
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted }
    }

    /// A stop's session: "codex:abc" → (true, "abc"); an id keeps any ":" of its own.
    static func session(of stop: String) -> (isCodex: Bool, id: String) {
        (stop.hasPrefix("codex:"), String(stop.drop { $0 != ":" }.dropFirst()))
    }

    /// The stop after `last`, wrapping around; the first when `last` isn't among them.
    static func next(after last: String?, in stops: [String]) -> String? {
        guard !stops.isEmpty else { return nil }
        guard let last, let index = stops.firstIndex(of: last) else { return stops[0] }
        return stops[(index + 1) % stops.count]
    }
}
