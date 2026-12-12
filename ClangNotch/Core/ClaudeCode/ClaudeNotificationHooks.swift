import Foundation

/// 세션이 승인이나 입력을 기다린다고 notch에 알리는 `Notification` 훅을 추가한다
/// (`ClaudeCodeManager.handleNotificationHook`): "Needs OK" 윙과 NEEDS YOU 카드가 이것으로 뜬다.
/// `~/.claude/settings.json`의 나머지는 그대로 둔다.
///
/// 2026-11-13까지 이 훅은 사람이 직접 넣어야만 들어갔기 때문에, 새로 설치하면 승인 시 둘 다
/// 표시되지 않았다.
enum ClaudeNotificationHooks {
    static let marker = "# ClangNotch Notification"

    /// `types`는 notch가 반응하는 알림 종류이며 matcher가 된다. 그래서 Claude Code는 이 종류에
    /// 대해서만 훅을 실행한다.
    static func install(in file: URL, port: UInt16, types: [String]) throws {
        let existing = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        var settings: [String: Any] = [:]
        if let existing {
            guard let parsed = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            settings = parsed
        }

        let command = "curl -s --connect-timeout 0.2 --max-time 1 -X POST http://127.0.0.1:\(port)/claude-hook -H 'Content-Type: application/json' --data-binary @- >/dev/null 2>&1 || true \(marker)"
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        var groups = hooks["Notification"] as? [[String: Any]] ?? []
        var installed = false
        var changed = false
        for index in groups.indices {
            var handlers = groups[index]["hooks"] as? [[String: Any]] ?? []
            for handler in handlers.indices {
                guard let current = handlers[handler]["command"] as? String else { continue }
                if current.hasSuffix(marker) {
                    installed = true
                    if current != command {
                        handlers[handler]["command"] = command
                        groups[index]["hooks"] = handlers
                        changed = true
                    }
                } else if current.contains("/claude-hook") {
                    // 직접 만든 훅이 이미 여기로 보내고 있다. 두 번째 훅을 넣으면 프롬프트마다 두 번 보고된다.
                    // 사용자의 것이므로 그대로 둔다.
                    installed = true
                }
            }
        }
        if !installed {
            groups.append(["matcher": types.joined(separator: "|"), "hooks": [["type": "command", "command": command]]])
            changed = true
        }
        guard changed else { return }
        hooks["Notification"] = groups
        settings["hooks"] = hooks
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = file.appendingPathExtension("clangnotch-notification-bak")
        if let existing, !FileManager.default.fileExists(atPath: backup.path) {
            try existing.write(to: backup, options: .atomic)
        }
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }

    /// 우리 것만 뺀다. 손으로 넣은 훅은 남는다.
    static func remove(from file: URL) throws {
        try HookSettingsFile.sync(file, event: "Notification", marker: marker,
                                  backupSuffix: "clangnotch-notification-bak", group: nil)
    }
}
