import Foundation

/// "곧 압축될 수 있음": 자동 압축이 가까운 세션, 세션 줄의 미리보기
/// 줄과 세션 화면의 컨텍스트 막대용 (사용자, 2026-11-13).
///
/// Claude Code는 자동 압축 창(`ClaudeAutoCompact`, 여기의 limit)보다 약 33k 모자란 지점에서 압축한다: 이 Mac에서
/// 93번의 압축에서 1M 중 967k, "auto" 의 400k 에서는 366k·367k.
/// 또한 백그라운드에서 준비한 요약을 200k 이후 아무 곳에서나 적용하는데, 이는
/// 아무 알림이 없으므로 안내는 넘길 수 없는 지점만 다룬다. Codex는
/// 윈도우의 89%와 95%에서 압축했다 (두 번 관찰). 안내는 둘 중 어느 쪽보다 조금 앞서 시작한다.
enum ContextCompaction {
    enum Agent { case claude, codex }

    static func isNear(_ agent: Agent, used: Int, limit: Int) -> Bool {
        guard limit > 0, used > 0 else { return false }
        switch agent {
        case .claude: return Double(used) >= Double(max(limit - 33_000, 0)) * 0.9
        case .codex: return Double(used) >= Double(limit) * 0.85
        }
    }

    static func percent(used: Int, limit: Int) -> Int {
        limit > 0 ? min(100, Int((Double(used) / Double(limit) * 100).rounded())) : 0
    }

    static func note(used: Int, limit: Int) -> String {
        let p = percent(used: used, limit: limit)
        return L("컨텍스트 \(p)% · 곧 압축될 수 있음", "Context \(p)% · may compact soon")
    }
}
