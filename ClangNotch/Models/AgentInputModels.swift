import Foundation

enum ActivityAgent: String, Codable, CaseIterable {
    case claude, codex
}

struct AgentInputOption: Equatable {
    let label: String
    let description: String
}

struct AgentInputQuestion: Equatable {
    let header: String
    let question: String
    let options: [AgentInputOption]
    var multiSelect = false
}


/// 방금 정상적으로 끝난 턴; 완료 드롭다운이 이를 보여 주고 Done 날개가 그 세션을 연다.
struct CompletedTurn: Equatable {
    let id = UUID()
    let sessionId: String
    /// 쓰인 그대로의 최종 답변 텍스트; `headline`은 드롭다운이 보여 주는 것.
    let answer: String
    let elapsed: TimeInterval?

    /// 답변에서 글자가 있는 첫 줄, Markdown 표시는 제거.
    var headline: String? {
        for line in answer.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*>-`_ \t"))
            if !text.isEmpty { return text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") }
        }
        return nil
    }
}

/// 편집 도구가 바꾼 것, 세션 화면의 diff용: 삭제한 줄과 추가한 줄,
/// 도구 자체의 입력에서 가져오며(파일을 읽지 않음) 기록이 작게 유지되도록 상한을 둔다.
struct ToolChange: Equatable {
    enum Kind { case removed, added }

    struct Line: Equatable {
        let kind: Kind
        let text: String
    }

    let file: String
    let lines: [Line]

    static let maxLines = 60
    private static let maxLineLength = 200

    /// Claude의 Edit, MultiEdit, Write.
    static func claude(toolName: String, input: Any?) -> ToolChange? {
        guard let input = input as? [String: Any], let path = input["file_path"] as? String else { return nil }
        var lines: [Line] = []
        switch toolName {
        case "Edit":
            lines = edit(input["old_string"] as? String, input["new_string"] as? String)
        case "MultiEdit":
            for edit in input["edits"] as? [[String: Any]] ?? [] {
                lines += self.edit(edit["old_string"] as? String, edit["new_string"] as? String)
            }
        case "Write":
            lines = split(input["content"] as? String, .added)
        default:
            return nil
        }
        return make(file: path, lines: lines)
    }

    /// Codex의 패치: `*** Update File:` 헤더와 +/- 줄. 최신 Codex는
    /// `exec` 스크립트 안에서(`tools.apply_patch("*** Begin Patch\\n…")`) 호출하며, 문자열 리터럴로 이스케이프되므로
    /// 패치를 잘라내어 먼저 이스케이프를 푼다.
    static func patch(_ text: String) -> ToolChange? {
        guard let start = text.range(of: "*** Begin Patch") else { return nil }
        var body = String(text[start.lowerBound...])
        if let end = body.range(of: "*** End Patch") { body = String(body[..<end.upperBound]) }
        if !body.contains("\n") {
            body = body.replacingOccurrences(of: "\\\\", with: "\u{0}")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\t", with: "\t")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\u{0}", with: "\\")
        }
        var file = ""
        var lines: [Line] = []
        for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            for prefix in ["*** Add File: ", "*** Update File: ", "*** Delete File: "] where line.hasPrefix(prefix) {
                if file.isEmpty { file = String(line.dropFirst(prefix.count)) }
            }
            if line.hasPrefix("+"), !line.hasPrefix("+++") {
                lines.append(Line(kind: .added, text: String(line.dropFirst())))
            } else if line.hasPrefix("-"), !line.hasPrefix("---") {
                lines.append(Line(kind: .removed, text: String(line.dropFirst())))
            }
        }
        return make(file: file, lines: lines)
    }

    private static func edit(_ old: String?, _ new: String?) -> [Line] {
        split(old, .removed) + split(new, .added)
    }

    private static func split(_ text: String?, _ kind: Kind) -> [Line] {
        guard let text, !text.isEmpty else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map {
            Line(kind: kind, text: String($0.prefix(maxLineLength)))
        }
    }

    private static func make(file: String, lines: [Line]) -> ToolChange? {
        guard !lines.isEmpty else { return nil }
        return ToolChange(file: file, lines: Array(lines.prefix(maxLines)))
    }
}
