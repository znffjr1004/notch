import Foundation

/// 확인 필요: 턴이 끝났는데 사용자가 아직 그 결과를 보지 않은 세션과, 그렇게 된 시각.
/// 앱을 다시 켜도 남는다. 기간으로 지우지 않는다 — 답하지 않고 잊은 세션이 묻히면 안 된다(사용자, 2026-12-09).
struct UnseenTurns {
    private(set) var marks: [String: Date]
    private let key: String
    private let defaults: UserDefaults

    init(key: String, defaults: UserDefaults = .standard) {
        self.key = key
        self.defaults = defaults
        marks = (defaults.dictionary(forKey: key) as? [String: Double] ?? [:])
            .mapValues(Date.init(timeIntervalSince1970:))
    }

    func contains(_ id: String) -> Bool { marks[id] != nil }

    /// 그 세션이 확인 필요가 된 시각. 그 뒤에 입력된 프롬프트는 결과를 봤다는 뜻이다.
    subscript(id: String) -> Date? { marks[id] }

    // ponytail: 다시 나타나지 않는 세션의 표시는 지우지 않는다. 쌓여서 문제가 되면 목록에 없는 지 오래된 것을 정리한다
    mutating func turnEnded(_ id: String, at date: Date = Date()) {
        marks[id] = date
        save()
    }

    mutating func seen(_ id: String) {
        guard marks.removeValue(forKey: id) != nil else { return }
        save()
    }

    private func save() {
        defaults.set(marks.mapValues(\.timeIntervalSince1970), forKey: key)
    }
}
