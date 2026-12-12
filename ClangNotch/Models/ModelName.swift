import Foundation

/// 세션이 쓰는 모델의 짧은 이름. 세션 줄의 배지와 세션 화면용(업스트림 b76fb09):
/// "claude-opus-5-5" → "Opus 5.5", "claude-3-5-sonnet-20241022" → "Sonnet 3.5",
/// "gpt-6.1-sol" → "GPT-6.1 Sol", "gpt-5-codex" → "GPT-5 Codex". 계열과 번호만 쓰고
/// 컨텍스트 크기나 날짜는 뺀다. 그 밖의 것은 들어온 그대로 보여 준다.
enum ModelName {
    static func short(_ id: String) -> String? {
        var id = id.lowercased()
        if let bracket = id.firstIndex(of: "[") { id = String(id[..<bracket]) }
        // "<synthetic>": Claude Code 자신의 메시지(API 오류)라 모델이 없다.
        guard !id.isEmpty, !id.hasPrefix("<") else { return nil }
        let parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" {
            // 날짜("20241022")는 버린다. 계열은 첫 단어, 번호는 그 앞뒤의 숫자.
            let rest = parts.dropFirst().filter { !($0.count == 8 && $0.allSatisfy(\.isNumber)) }
            guard let family = rest.first(where: { $0.first?.isLetter == true }) else { return id }
            let number = rest.filter { $0.allSatisfy(\.isNumber) }.joined(separator: ".")
            return number.isEmpty ? family.capitalized : "\(family.capitalized) \(number)"
        }
        if parts.first == "gpt", parts.count >= 2 {
            return (["GPT-" + parts[1]] + parts.dropFirst(2).map(\.capitalized)).joined(separator: " ")
        }
        return id
    }
}
