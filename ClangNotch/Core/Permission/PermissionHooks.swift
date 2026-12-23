import Foundation

/// 승인을 권한 드롭다운으로 보내는 `PermissionRequest` 훅을 추가한다. Claude Code
/// (`~/.claude/settings.json`)와 Codex(`~/.codex/hooks.json`)는 파일 형태가 같다;
/// 파일의 나머지는 그대로 둔다.
enum PermissionHooks {
    static let marker = "# ClangNotch PermissionRequest"

    /// curl이 결정을 stdout으로 에이전트에 출력한다; ClangNotch가 실행 중이 아니면 즉시
    /// 실패하고 에이전트는 자체 대화상자로 묻는다. `maxTime`은 가장 긴
    /// 대기보다 길다: 35초는 Codex의 30초 권한 대기에 맞고, Claude는 질문이
    /// 자체 선택기가 함께 뜬 채 몇 분씩 열려 있을 수 있어 600초를 받는다.
    static func command(port: UInt16, maxTime: Int) -> String {
        "curl -sf --connect-timeout 0.2 --max-time \(maxTime) -X POST http://127.0.0.1:\(port)/permission-hook -H 'Content-Type: application/json' --data-binary @- 2>/dev/null || true \(marker)"
    }

    /// 훅의 "allow" 응답. `updatedPermissions`(요청 자체 `permission_suggestions`의 규칙)가
    /// 있으면 Claude Code는 "don't ask again"처럼 그것도 저장한다.
    /// 쓸 수 없는 응답은 빈 채로 나온다: 결정 없음, 그래서 에이전트가 직접 묻는다.
    static func allowBody(updatedPermissions: [Any]? = nil) -> String {
        var decision: [String: Any] = ["behavior": "allow"]
        if let updatedPermissions, !updatedPermissions.isEmpty { decision["updatedPermissions"] = updatedPermissions }
        let body: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
        guard JSONSerialization.isValidJSONObject(body),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// "항상 허용"의 규칙: Claude 요청 `permission_suggestions` 중 `addRules` 항목.
    /// 제안은 세션 모드를 바꿀 수도 있는데(예: 모든 편집 수락)
    /// "항상 허용"은 그것을 약속하지 않는다; Codex는 우리가 아는 한 아무것도 보내지 않는다.
    static func alwaysAllowRules(in request: [String: Any], fromClaude: Bool) -> [Any] {
        guard fromClaude else { return [] }
        return (request["permission_suggestions"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "addRules" }
    }

    static func install(in file: URL, port: UInt16, maxTime: Int) throws {
        let existing = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        var settings: [String: Any] = [:]
        if let existing {
            guard let parsed = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            settings = parsed
        }

        let command = command(port: port, maxTime: maxTime)
        let timeout = maxTime + 5
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        var groups = hooks["PermissionRequest"] as? [[String: Any]] ?? []
        var installed = false
        var changed = false
        for index in groups.indices {
            var handlers = groups[index]["hooks"] as? [[String: Any]] ?? []
            for handler in handlers.indices {
                guard let current = handlers[handler]["command"] as? String, current.hasSuffix(marker) else { continue }
                installed = true
                if current != command || handlers[handler]["timeout"] as? Int != timeout {
                    handlers[handler]["command"] = command
                    handlers[handler]["timeout"] = timeout
                    groups[index]["hooks"] = handlers
                    changed = true
                }
            }
        }
        if !installed {
            groups.append(["hooks": [["type": "command", "command": command, "timeout": timeout]]])
            changed = true
        }
        guard changed else { return }
        hooks["PermissionRequest"] = groups
        settings["hooks"] = hooks
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = file.appendingPathExtension("clangnotch-permission-bak")
        if let existing, !FileManager.default.fileExists(atPath: backup.path) {
            try existing.write(to: backup, options: .atomic)
        }
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }

    /// 우리 것만 뺀다. 손으로 넣은 훅은 남는다.
    static func remove(from file: URL) throws {
        try HookSettingsFile.sync(file, event: "PermissionRequest", marker: marker,
                                  backupSuffix: "clangnotch-permission-bak", group: nil)
    }
}
