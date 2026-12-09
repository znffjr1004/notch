import Foundation

/// 릴리스가 번호를 매기는 방식의 ClangNotch 버전: "1.4.0", "1.4.1-beta.3"이며, 태그의 "v"는
/// 있어도 없어도 된다. 베타는 자기 번호 이전의 모든 것보다 뒤, 그 번호의 릴리스보다 앞에 온다:
/// 1.4.0 < 1.4.1-beta.2 < 1.4.1-beta.3 < 1.4.1. 빠진 부분은 0으로 센다("1.4" = "1.4.0").
struct AppVersion: Comparable, CustomStringConvertible {
    let core: [Int]
    /// 베타의 번호. 릴리스이면 nil.
    let beta: Int?
    let description: String

    init(_ text: String) {
        description = text
        let trimmed = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let parts = trimmed.split(separator: "-", maxSplits: 1)
        core = parts.first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? [0]
        // "beta.3", "beta3", "rc.1": 끝에 있는 숫자이며, 없으면 0.
        beta = parts.count > 1 ? Int(parts[1].reversed().prefix { $0.isNumber }.reversed().map(String.init).joined()) ?? 0 : nil
    }

    static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.core.count, b.core.count) {
            let l = i < a.core.count ? a.core[i] : 0, r = i < b.core.count ? b.core[i] : 0
            if l != r { return l < r }
        }
        switch (a.beta, b.beta) {
        case let (x?, y?): return x < y
        case (_?, nil): return true      // 베타는 그 릴리스보다 앞선다
        default: return false
        }
    }

    static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
}
