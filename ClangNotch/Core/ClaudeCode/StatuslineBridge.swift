import Foundation

/// Claude Code가 사용자의 상태 줄에 넘기는 JSON을 `/claude-hook`으로 복사한다. JSONL이 알려주지
/// 않는 단 하나, 세션의 실제 컨텍스트 윈도우(`context_window_size`, 200k 또는 1M)를 얻기 위해서다.
/// 사용자의 상태 줄 명령은 그 뒤에 변경 없이 계속 실행된다. 상태 줄이 없으면 아무것도 설치하지
/// 않는다. 새로 추가하면 Claude의 푸터 힌트를 대체하게 되기 때문이다.
enum StatuslineBridge {
    static let marker = ": ClangNotch statusline;"

    static func prefix(port: UInt16) -> String {
        "\(marker) input=$(cat); printf '%s' \"$input\" | curl -s --connect-timeout 0.2 --max-time 1 -X POST http://127.0.0.1:\(port)/claude-hook -H 'Content-Type: application/json' --data-binary @- >/dev/null 2>&1 & printf '%s' \"$input\" | "
    }

    static func install(in file: URL, port: UInt16) throws {
        guard let existing = FileManager.default.contents(atPath: file.path),
              var settings = try JSONSerialization.jsonObject(with: existing) as? [String: Any],
              var statusLine = settings["statusLine"] as? [String: Any],
              statusLine["type"] as? String == "command",
              var command = statusLine["command"] as? String else { return }

        // 이미 감싸져 있음(다른 포트용일 수 있음): 먼저 사용자의 명령으로 되돌려 푼다.
        if let own = unwrapped(command) { command = own }
        let wrapped = prefix(port: port) + command
        guard wrapped != statusLine["command"] as? String else { return }
        statusLine["command"] = wrapped
        settings["statusLine"] = statusLine
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let backup = file.appendingPathExtension("clangnotch-statusline-bak")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try existing.write(to: backup, options: .atomic)
        }
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }

    /// 사용자의 상태 줄에 원래 명령을 돌려준다(Claude Code 를 끌 때).
    static func remove(from file: URL) throws {
        guard let existing = FileManager.default.contents(atPath: file.path),
              var settings = try JSONSerialization.jsonObject(with: existing) as? [String: Any],
              var statusLine = settings["statusLine"] as? [String: Any],
              let command = statusLine["command"] as? String,
              let own = unwrapped(command) else { return }
        statusLine["command"] = own
        settings["statusLine"] = statusLine
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }

    private static func unwrapped(_ command: String) -> String? {
        guard command.hasPrefix(marker), let range = command.range(of: "& printf '%s' \"$input\" | ") else { return nil }
        return String(command[range.upperBound...])
    }
}
