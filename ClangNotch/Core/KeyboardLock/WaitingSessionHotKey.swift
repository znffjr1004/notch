import Carbon.HIToolbox
import Foundation

extension Notification.Name {
    /// 어디서든 ⌃⌥⌘J: 나를 기다리는 다음 세션을 연다(`WaitingSessionHotKey`).
    static let jumpToWaitingSession = Notification.Name("jumpToWaitingSession")
}

/// 나를 기다리는 다음 세션을 띄우는 시스템 전역 ⌃⌥⌘J. Carbon 핫키라서 손쉬운 사용 권한이
/// 필요 없고, 다른 앱에서는 이 조합 하나만 가져간다.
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

    /// ⌃⌥⌘J가 순서대로 한 번씩 거치는 경유지: 노치에서 대기 중인 승인(오래된 것부터), 자체
    /// 프롬프트가 권한을 묻는 Claude 세션, Claude 질문, Codex 질문.
    /// 경유지는 "claude:<id>" 또는 "codex:<id>"다.
    static func stops(queued: [(isCodex: Bool, sessionId: String)], claudePermissions: [String],
                      claudeQuestions: [String], codexQuestions: [String]) -> [String] {
        let all = queued.map { ($0.isCodex ? "codex:" : "claude:") + $0.sessionId }
            + claudePermissions.map { "claude:" + $0 }
            + claudeQuestions.map { "claude:" + $0 }
            + codexQuestions.map { "codex:" + $0 }
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted }
    }

    /// 경유지의 세션: "codex:abc" → (true, "abc"). id가 자체적으로 가진 ":"는 그대로 둔다.
    static func session(of stop: String) -> (isCodex: Bool, id: String) {
        (stop.hasPrefix("codex:"), String(stop.drop { $0 != ":" }.dropFirst()))
    }

    /// `last` 다음 경유지로 돌아 넘어간다. `last`가 그 안에 없으면 첫 경유지.
    static func next(after last: String?, in stops: [String]) -> String? {
        guard !stops.isEmpty else { return nil }
        guard let last, let index = stops.firstIndex(of: last) else { return stops[0] }
        return stops[(index + 1) % stops.count]
    }
}
