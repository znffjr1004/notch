import Foundation

/// 대화 파일의 줄에서 사용자가 쓴 말과 Claude Code · Codex 가 끼워 넣은 것을 가른다. 화면 없이 백그라운드에서 쓴다.
enum ConversationLine {
    /// 사용자가 쓴 줄. `isMeta` 줄(다른 세션의 메시지, 알림)과 앱이 스스로 시작한 턴은 아니다.
    static func isFromPerson(_ json: [String: Any]) -> Bool {
        guard json["isMeta"] as? Bool != true else { return false }
        let origin = json["turnOrigin"] as? String
        return origin == nil || origin == "human" || origin == "sdk"
    }

    /// 사용자가 턴을 멈추면 Claude Code 가 쓰는 줄. 다른 곳에 있는 같은 말은 누가 인용한 것이다.
    static func isInterruption(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[Request interrupted by user")
    }

    /// 보여 줄 프롬프트. 빈 것, Claude Code 가 붙인 태그와 주의문, 중단은 nil. 붙여넣은 글은 감싼 태그만 떼고 사용자의 말로 친다.
    static func claudePrompt(_ raw: String) -> String? {
        let whole = NSRange(raw.startIndex..., in: raw)
        let typed = pasted.stringByReplacingMatches(in: raw, range: whole, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.hasPrefix("<"), !typed.hasPrefix("Caveat:"), !isInterruption(typed) else { return nil }
        let prompt = pasted.stringByReplacingMatches(in: raw, range: whole, withTemplate: "$2")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return prompt.isEmpty ? nil : prompt
    }

    /// Claude Code 는 긴 붙여넣기를 같은 id 를 단 태그 사이에 넣는다.
    private static let pasted = try! NSRegularExpression(
        pattern: #"<pasted_content id="(\w+)">\n?(.*?)\n?</pasted_content id="\1">"#, options: .dotMatchesLineSeparators)

    /// Codex 의 user 메시지에서 사용자의 말. Codex 가 user 로 쓰는 문맥(AGENTS.md, 환경)은 nil.
    static func codexPrompt(_ text: String) -> String? {
        var prompt = Substring(text)
        // 앱은 프롬프트를 문맥으로 감싼다: 사용자의 말은 이 제목 다음이다.
        if let heading = prompt.range(of: "\n## My request") {
            prompt = prompt[heading.upperBound...].drop { $0 != "\n" }
        }
        let shown = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let context = ["<", "# AGENTS.md", "# Files mentioned by the user", "# Context from my IDE"]
        return shown.isEmpty || context.contains(where: shown.hasPrefix) ? nil : shown
    }

    static func date(_ text: String) -> Date? { withFraction.date(from: text) ?? withoutFraction.date(from: text) }

    nonisolated(unsafe) private static let withFraction: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions.insert(.withFractionalSeconds)
        return parser
    }()
    nonisolated(unsafe) private static let withoutFraction = ISO8601DateFormatter()
}
