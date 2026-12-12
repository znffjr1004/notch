import Foundation

/// 질문 생애주기 훅만 설치한다. 기존 Claude 설정은 그대로 둔다.
enum ClaudeQuestionHooks {
    static let marker = "# ClangNotch AskUserQuestion"
    static let events = ["PreToolUse", "PostToolUse", "PostToolUseFailure"]

    static func install(in directory: URL, port: UInt16) throws {
        let file = directory.appendingPathComponent("settings.json")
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
        var changed = false
        for event in events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            var installed = false
            for index in groups.indices where groups[index]["matcher"] as? String == "AskUserQuestion" {
                var handlers = groups[index]["hooks"] as? [[String: Any]] ?? []
                for handler in handlers.indices {
                    guard let current = handlers[handler]["command"] as? String, current.hasSuffix(marker) else { continue }
                    installed = true
                    if current != command {
                        handlers[handler]["command"] = command
                        groups[index]["hooks"] = handlers
                        changed = true
                    }
                }
            }
            if !installed {
                groups.append(["matcher": "AskUserQuestion", "hooks": [["type": "command", "command": command]]])
                changed = true
            }
            hooks[event] = groups
        }
        guard changed else { return }
        settings["hooks"] = hooks
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let backup = file.appendingPathExtension("clangnotch-question-bak")
        if let existing, !FileManager.default.fileExists(atPath: backup.path) {
            try existing.write(to: backup, options: .atomic)
        }
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }

    /// 우리 것만 뺀다(Claude Code 를 끌 때).
    static func remove(in directory: URL) throws {
        let file = directory.appendingPathComponent("settings.json")
        for event in events {
            try HookSettingsFile.sync(file, event: event, marker: marker,
                                      backupSuffix: "clangnotch-question-bak", group: nil)
        }
    }
}
