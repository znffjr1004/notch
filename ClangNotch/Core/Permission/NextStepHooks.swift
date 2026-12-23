import Foundation

/// Claude 앱의 다음 단계 상자에 다음 단계 드롭다운이 답할 수 있게 하는 `Stop` 훅
/// (설정 › 실험 기능). 상자의 버튼은 앱에서 사용자 메시지를 보내는데, 앱 밖에서는 아무것도
/// 할 수 없으므로 답은 다른 방식으로 들어간다: 훅은 턴이 끝난 뒤 백그라운드에서
/// 실행되어(`asyncRewake`) 노치를 기다린다. 선택은 훅의 출력으로 돌아오고,
/// 종료 코드 2가 그 텍스트로 유휴 세션을 깨운다 (2026-11-11 측정,
/// Claude Code 2.1.322, 터미널 세션과 stdin을 열어 둔 stream-json 세션에서).
enum NextStepHooks {
    static let marker = "# ClangNotch next step"

    /// 답할 것이 없거나 ClangNotch가 실행 중이 아니면 curl은 아무것도 출력하지 않고 훅은
    /// 조용히 끝난다.
    static func command(port: UInt16, maxTime: Int) -> String {
        "out=$(curl -sf --connect-timeout 0.2 --max-time \(maxTime) -X POST http://127.0.0.1:\(port)/next-step-hook -H 'Content-Type: application/json' --data-binary @- 2>/dev/null); if [ -n \"$out\" ]; then printf '%s\\n' \"$out\" >&2; exit 2; fi \(marker)"
    }

    /// 훅을 추가하거나, `enabled`가 false면 뺀다. 파일의 나머지는
    /// 그대로 둔다.
    static func sync(in file: URL, port: UInt16, maxTime: Int, enabled: Bool) throws {
        try HookSettingsFile.sync(file, event: "Stop", marker: marker, backupSuffix: "clangnotch-nextstep-bak",
                                  group: enabled ? ["hooks": [[
                                      "type": "command", "command": command(port: port, maxTime: maxTime),
                                      "asyncRewake": true, "timeout": maxTime + 5,
                                  ] as [String: Any]]] : nil)
    }
}

/// 훅 설정 파일(`~/.claude/settings.json`, `~/.codex/hooks.json`)에서 우리 것만 바꾸기(업스트림 2673724).
enum HookSettingsFile {
    /// `event` 의 핸들러 중 `marker` 로 끝나는 것(그리고 그 때문에 비는 그룹)을 빼고, `group` 이 있으면 더한다.
    /// 바뀔 것이 없으면 쓰지 않는다. 처음 바꿀 때 파일 옆에 사본을 남긴다.
    static func sync(_ file: URL, event: String, marker: String, backupSuffix: String, group: [String: Any]?) throws {
        let existing = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        var settings: [String: Any] = [:]
        if let existing {
            guard let parsed = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            settings = parsed
        }

        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        let before = hooks[event] as? [[String: Any]] ?? []
        // 우리 것을 뺀 나머지, 그리고 우리 것이 비워 두는 그룹도 뺀다.
        var groups = before.compactMap { group -> [String: Any]? in
            let handlers = group["hooks"] as? [[String: Any]] ?? []
            let others = handlers.filter { ($0["command"] as? String)?.hasSuffix(marker) != true }
            guard others.count != handlers.count else { return group }
            var group = group
            group["hooks"] = others
            return others.isEmpty ? nil : group
        }
        if let group { groups.append(group) }
        guard !NSArray(array: groups).isEqual(to: before) else { return }
        hooks[event] = groups.isEmpty ? nil : groups
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = file.appendingPathExtension(backupSuffix)
        if let existing, !FileManager.default.fileExists(atPath: backup.path) {
            try existing.write(to: backup, options: .atomic)
        }
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }
}
