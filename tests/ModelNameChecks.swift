import Foundation

// ModelName.short: 세션 줄 배지와 세션 화면의 모델 이름(업스트림 b76fb09).
@main
struct ModelNameChecks {
    static func main() {
        let cases: [(String, String?)] = [
            ("claude-opus-5-5", "Opus 5.5"),
            ("claude-opus-5-5[1m]", "Opus 5.5"),
            ("claude-3-5-sonnet-20241022", "Sonnet 3.5"),
            ("claude-haiku-5-5", "Haiku 5.5"),
            ("<synthetic>", nil),
            ("", nil),
            ("gpt-6.1-sol", "GPT-6.1 Sol"),
            ("gpt-5-codex", "GPT-5 Codex"),
            ("gpt-6", "GPT-6"),
            ("o3", "o3"),
            ("claude-opus", "Opus"),
            ("claude-3-5", "claude-3-5"),
            ("gpt", "gpt"),
        ]
        for (id, expected) in cases where ModelName.short(id) != expected {
            print("FAIL: short(\"\(id)\") = \(ModelName.short(id) ?? "nil"), expected \(expected ?? "nil")")
            exit(1)
        }
        print("PASS: model names (family and number only, no context size or date, <synthetic> and empty are none)")
    }
}
