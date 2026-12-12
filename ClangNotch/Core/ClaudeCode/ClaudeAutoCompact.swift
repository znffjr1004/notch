import Foundation

/// Claude 세션의 자동 압축 창. 컨텍스트 막대와 "곧 압축될 수 있음"은 모델 창 전체가 아니라 이 크기까지 찬다
/// (업스트림 7304741).
///
/// Claude Code 2.1.335 부터 이 크기는 자체 설정 `autoCompactWindow`(토큰, 100k 이상)다: `~/.claude/settings.json`
/// 최상위, 또는 `models.<name>` 아래 모델별, 또는 "auto" — Claude Code 가 모델마다 정하는 권장 크기로 1M 모델이면 400k.
/// 세션은 그보다 약 33k 모자란 지점에서 압축한다(`ContextCompaction`). `CLAUDE_CODE_AUTO_COMPACT_WINDOW` 와
/// 프로젝트 설정은 읽지 않는다: 사용량이 이 창을 넘으면 `contextUse` 가 모델 창 전체로 돌아간다.
@MainActor
enum ClaudeAutoCompact {
    /// 설정 파일의 값. 파일이 바뀌면 다시 읽는다. "auto" 로 둔 모델은 0.
    private static var settingsRead: (date: Date, top: Int?, byModel: [String: Int])?
    /// 1M 모델의 "auto".
    static let autoForMillion = 400_000

    /// 컨텍스트 창이 `window` 인 `model` 세션의 자동 압축 창.
    static func window(model: String?, contextWindow window: Int) -> Int {
        let settings = readSettings()
        // 모델 자신의 값("auto" 포함)이 최상위 값을 대신한다.
        let set: Int? = model.flatMap { settings.byModel[baseModel($0)] } ?? settings.top
        if let set, set > 0 { return min(set, window) }
        return window >= 1_000_000 ? autoForMillion : window
    }

    /// "claude-opus-5-5[1m]" 와 기록의 "claude-opus-5-5" 는 여기서 같은 모델이다.
    private static func baseModel(_ id: String) -> String {
        String(id.prefix { $0 != "[" }).lowercased()
    }

    private static func readSettings() -> (top: Int?, byModel: [String: Int]) {
        let path = NSHomeDirectory() + "/.claude/settings.json"
        let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
        if let read = settingsRead, read.date == date { return (read.top, read.byModel) }
        var top: Int?
        var byModel: [String: Int] = [:]
        if let data = FileManager.default.contents(atPath: path),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            top = tokens(json["autoCompactWindow"])
            for (name, value) in json["models"] as? [String: Any] ?? [:] {
                let own = (value as? [String: Any])?["autoCompactWindow"]
                if own as? String == "auto" { byModel[baseModel(name)] = 0 }
                else if let set = tokens(own) { byModel[baseModel(name)] = set }
            }
        }
        settingsRead = (date, top, byModel)
        return (top, byModel)
    }

    /// 토큰 수. "auto" 나 그 밖의 것은 설정이 아니다.
    private static func tokens(_ value: Any?) -> Int? {
        (value as? NSNumber).map(\.intValue).flatMap { $0 >= 100_000 ? $0 : nil }
    }
}
