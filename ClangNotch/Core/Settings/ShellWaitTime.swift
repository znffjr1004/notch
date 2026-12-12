import Foundation

/// 끝난 턴이 백그라운드 셸을 얼마나 기다린 뒤 그래도 Done을 말하는지. 그동안 날개는 기다림을 보여 준다
/// (설정 › 에이전트 › Claude Code › "셸 기다리는 시간"). 매니저의 스캔이 설정 객체 없이 컴파일되도록
/// UserDefaults에서 바로 읽는다(`tests/run_activity_checks.py`).
enum ShellWaitTime {
    enum Mode: String, CaseIterable {
        /// 조용히 10분 또는 모두 합쳐 30분(`ClaudeBackgroundShells.standardLimits`).
        case standard
        /// 셸이 무엇을 출력하든 모두 합쳐 `minutes`.
        case custom
        /// 셸이(또는 그 프로세스가) 끝날 때까지.
        case untilEnd
    }

    static let modeKey = "shellWaitMode"
    static let minutesKey = "shellWaitMinutes"
    static let defaultMinutes = 30
    static let minutesRange = 1...240

    static var limits: ClaudeBackgroundShells.WaitLimits {
        switch Mode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .standard {
        case .standard:
            return ClaudeBackgroundShells.standardLimits
        case .custom:
            let minutes = UserDefaults.standard.object(forKey: minutesKey) as? Int ?? defaultMinutes
            return .init(quiet: nil, total: TimeInterval(min(max(minutes, minutesRange.lowerBound), minutesRange.upperBound) * 60))
        case .untilEnd:
            return .init(quiet: nil, total: nil)
        }
    }
}
