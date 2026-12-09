//
//  ClaudeUsageModels.swift
//  ClangNotch
//
//  Claude API 사용량 쿼터 추적용 모델
//

import Foundation

// MARK: - API 응답 모델

/// OAuth 사용량 엔드포인트(`api.anthropic.com/api/oauth/usage`)의 응답.
///
/// 같은 내용이 두 표현으로 나란히 온다: 레거시 최상위 윈도우
/// (`five_hour`, `seven_day_opus`, …)와 `limits` 배열. 모델별 상한은
/// `limits`에서만 쓸 만한 이름을 가진다 — 최상위에서는 순환하는 코드명
/// (`nimbus_quill`, `tangelo`, `cedar_ember`, …)으로 와서 어느 모델의 것인지
/// 알 수 없지만, `limits`는 서버 자신의 `display_name`을 담는다.
struct ClaudeUsageResponse: Codable {
    let fiveHour: LimitUsage?
    let sevenDay: LimitUsage?
    let sevenDayOpus: LimitUsage?
    let sevenDaySonnet: LimitUsage?
    let limits: [LimitEntry]?

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case sevenDayOpus = "seven_day_opus"
        case sevenDaySonnet = "seven_day_sonnet"
        case limits
    }

    /// Fable의 주간 상한, 서버가 직접 표시하는 이름으로 매칭.
    var fable: LimitEntry? {
        limits?.first { $0.scope?.model?.displayName == "Fable" }
    }

    struct LimitUsage: Codable {
        let utilization: Double  // 0-100 퍼센트
        let resetsAt: String?    // ISO 8601 형식

        enum CodingKeys: String, CodingKey {
            case utilization
            case resetsAt = "resets_at"
        }
    }

    /// `limits`의 항목 하나. `kind`는 "session", "weekly_all" 또는 "weekly_scoped";
    /// scoped 항목은 상한을 거는 모델의 이름을 담는다.
    struct LimitEntry: Codable {
        let percent: Double
        let resetsAt: String?
        let scope: Scope?

        enum CodingKeys: String, CodingKey {
            case percent, scope
            case resetsAt = "resets_at"
        }

        struct Scope: Codable {
            let model: Model?

            struct Model: Codable {
                let displayName: String?

                enum CodingKeys: String, CodingKey {
                    case displayName = "display_name"
                }
            }
        }
    }
}

// MARK: - 앱 데이터 모델

/// 표시용으로 파싱한 사용량 데이터
struct ClaudeUsageData: Equatable {
    let fiveHour: LimitData?
    let sevenDay: LimitData?
    let opus: LimitData?
    let sonnet: LimitData?
    let fable: LimitData?

    /// 어느 윈도우든 소진되면 true. 엔드포인트에는 명시적 "blocked"
    /// 플래그가 없고, 5시간 값이 낮다고 해서 소진된 주간 또는
    /// 모델별 상한이 없다는 뜻은 아니다 — 실제로 요청을 막는 것은 그쪽이다.
    var limitReached: Bool {
        [fiveHour, sevenDay, opus, sonnet, fable].contains { ($0?.percentage ?? 0) >= 100 }
    }

    static let empty = ClaudeUsageData(
        fiveHour: nil,
        sevenDay: nil,
        opus: nil,
        sonnet: nil,
        fable: nil
    )

    struct LimitData: Equatable {
        let percentage: Double       // 0-100
        let resetsAt: Date?

        /// 리셋까지 남은 시간
        var resetsIn: TimeInterval? {
            guard let resetsAt = resetsAt else { return nil }
            return resetsAt.timeIntervalSinceNow
        }

        /// 포맷된 남은 시간 (예: "2h 30m", "3d 12h")
        var formattedRemaining: String {
            guard let seconds = resetsIn, seconds > 0 else { return "—" }

            let hours = Int(seconds) / 3600
            let minutes = (Int(seconds) % 3600) / 60

            if hours >= 24 {
                let days = hours / 24
                let remainingHours = hours % 24
                return L("\(days)일 \(remainingHours)시간", "\(days)d \(remainingHours)h")
            } else if hours > 0 {
                return L("\(hours)시간 \(minutes)분", "\(hours)h \(minutes)m")
            } else {
                return L("\(minutes)분", "\(minutes)m")
            }
        }

        /// 간결한 퍼센트 문자열
        var formattedPercentage: String {
            return "\(Int(percentage.rounded()))%"
        }

        /// 사용 수준에 따른 색
        var usageLevel: UsageLevel {
            switch percentage {
            case 0..<50: return .low
            case 50..<80: return .medium
            default: return .high
            }
        }
    }
}

// MARK: - 사용 수준

enum UsageLevel {
    case low      // 0-50%: 초록
    case medium   // 50-80%: 주황
    case high     // 80-100%: 빨강
}

// MARK: - 갱신 모드

/// 스마트 갱신: 5분마다(엔드포인트는 그보다 빠르면 요청을 제한한다), 사용량이
/// 한동안 움직이지 않으면 10분마다.
enum UsageMonitoringMode: String {
    case active
    case idle

    var interval: TimeInterval {
        switch self {
        case .active: return 300
        case .idle: return 600
        }
    }
}

// MARK: - 오류

enum ClaudeUsageError: LocalizedError {
    case noData
    case noCredentials
    case networkError(Error)
    case unauthorized
    case rateLimited
    case httpError(statusCode: Int)
    /// 백그라운드 읽기가 Keychain 프롬프트 없이는 토큰에 접근하지 못했다; 사용자가
    /// 새로 고침을 눌러 대화형으로 승인해야 한다.
    case needsReauth
    /// 저장된 액세스 토큰이 만료됐다. Claude Code만 갱신할 수 있으므로(리프레시 토큰을 가짐)
    /// 해결책은 CLI를 실행하는 것이다 — 요청을 재시도하는 것이 아니다.
    case tokenExpired

    var errorDescription: String? {
        switch self {
        case .noData:
            return L("사용량 응답이 비어 있습니다", "No usage data received")
        case .noCredentials:
            return L("Claude Code 로그인을 찾지 못했습니다. 먼저 Claude Code에 로그인하세요.", "Claude Code login not found. Sign in with Claude Code first.")
        case .networkError(let error):
            return L("네트워크 오류: ", "Network error: ") + error.localizedDescription
        case .unauthorized:
            return L("Claude Code 로그인이 거부되었습니다. Claude Code에서 다시 로그인하세요.",
                     "Claude Code's login was refused. Sign in again in Claude Code.")
        case .rateLimited:
            return L("요청이 너무 많습니다. 잠시 후 다시 시도합니다.", "Too many requests. Trying again shortly.")
        case .httpError(let code):
            return L("HTTP 오류 \(code)", "HTTP error \(code)")
        case .needsReauth:
            return L("눌러서 사용량 읽기를 허용하세요", "Tap to authorize usage access")
        case .tokenExpired:
            return L("Claude Code 토큰이 만료되었습니다. Claude Code를 실행하면 갱신됩니다.", "Claude Code token expired. Run Claude Code to renew it.")
        }
    }
}
