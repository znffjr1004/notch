//
//  CodexModels.swift
//  ClangNotch
//
//  OpenAI Codex CLI JSONL 연동용으로 작성
//

import Foundation

// MARK: - 세션 탐색

/// ~/.codex/sessions/의 활성 Codex CLI 세션을 나타낸다
struct CodexSession: Identifiable, Equatable {
    let id: String  // session_meta의 session_id
    let cwd: String
    let timestamp: Date
    let jsonlFile: URL
    var originator: String = ""
    var source: String = ""
    /// `session_meta`의 git 브랜치 (`payload.git.branch`); Codex Desktop은 없는 경우가 많다.
    var gitBranch: String? = nil

    /// UI 표시 이름 (cwd의 마지막 폴더 구성요소)
    var displayName: String {
        URL(fileURLWithPath: cwd).lastPathComponent
    }

    /// `RemoteCodexManager`가 SSH 호스트에서 미러링한 세션 파일을 두는 곳: 호스트마다 폴더 하나,
    /// 호스트 연결이 끝날 때와 실행 시 비운다.
    static let remoteMirrorRoot: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.clangerror.ClangNotch", isDirectory: true)
        .appendingPathComponent("RemoteCodex", isDirectory: true)

    /// 미러링된 세션 파일이 온 SSH 호스트; 이 Mac의 것이면 nil.
    static func remoteHost(of file: URL) -> String? {
        let root = remoteMirrorRoot.path + "/"
        guard file.path.hasPrefix(root) else { return nil }
        return file.path.dropFirst(root.count).split(separator: "/").first.map(String.init)
    }

    /// 파일이 미러일 때 이 세션이 실행되는 SSH 호스트.
    var remoteHost: String? { Self.remoteHost(of: jsonlFile) }
}

// MARK: - 토큰 사용량

/// Codex token_count 이벤트의 토큰 사용량 데이터
struct CodexTokenUsage: Equatable {
    /// 마지막 턴이 보내고 받은 것(`last_token_usage`) — 컨텍스트 윈도우를 차지하는 부분.
    /// `total_token_usage`는 모든 턴을 합산하므로 윈도우보다 커진다.
    var contextTokens: Int = 0
    var modelContextWindow: Int = 200_000
}

// MARK: - 도구 실행

/// 진행 중이거나 완료된 Codex 함수 호출을 나타낸다
struct CodexToolExecution: Identifiable, Equatable {
    let id: String  // function_call의 call_id
    let toolName: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var isRunning: Bool { endTime == nil }

    // 추가 정보
    /// apply_patch가 지운 줄과 추가한 줄, 세션 화면용.
    var change: ToolChange?
    var exitCode: Int?

    var durationMs: Int? {
        guard let end = endTime else { return nil }
        return Int(end.timeIntervalSince(startTime) * 1000)
    }

    var formattedDuration: String {
        guard let ms = durationMs else {
            let elapsed = Int(Date().timeIntervalSince(startTime) * 1000)
            return formatMs(elapsed)
        }
        return formatMs(ms)
    }

    private func formatMs(_ ms: Int) -> String {
        if ms < 1000 {
            return "\(ms)ms"
        } else if ms < 60000 {
            return String(format: "%.1fs", Double(ms) / 1000.0)
        } else {
            let seconds = ms / 1000
            let minutes = seconds / 60
            let remainingSeconds = seconds % 60
            return "\(minutes)m \(remainingSeconds)s"
        }
    }
}

// MARK: - 대화형 입력

struct CodexInputRequest: Identifiable, Equatable {
    let id: String  // 입력 요청의 call_id
    let questions: [AgentInputQuestion]
    var isAsync = false
    var answeredQuestionIndices: Set<Int> = []
}

// MARK: - 사용량 한도

struct CodexRateLimitWindow: Equatable {
    let usedPercent: Double
    let windowMinutes: Int
    let resetsAt: Date?
}

struct CodexRateLimits: Equatable {
    var primary: CodexRateLimitWindow?
    var secondary: CodexRateLimitWindow?
    var planType: String?
    /// 계정이 지금 일반 쿼터를 다 썼는지 여부. 윈도우
    /// 퍼센트만으로는 알 수 없다: 5h 윈도우가 100%보다 한참 낮게 읽혀도
    /// 실제로 막고 있는 것은 소진된 주간 윈도우일 수 있다.
    var limitReached = false

    var hasData: Bool { primary != nil || secondary != nil }
}

// MARK: - 전체 상태

/// 표시용 전체 Codex 세션 상태
struct CodexState: Equatable {
    var model: String = ""

    var tokenUsage: CodexTokenUsage = CodexTokenUsage()

    var activeTools: [CodexToolExecution] = []
    var recentTools: [CodexToolExecution] = []

    var lastUpdateTime: Date?

    /// Codex가 적극적으로 생각/추론 중이면 true
    var isThinking: Bool = false

    /// 시작된 턴은 JSONL 출력이 끊겨도 활성으로 남는다.
    var isTurnInProgress: Bool = false

    /// 이 작업 구간이 시작된 시점(활성으로 만든 줄); 유휴 중에는 nil. 세션 줄의
    /// 추적 윤곽선이 여기서부터 한 바퀴를 센다.
    var turnStartTime: Date?

    /// Codex에서 답을 기다리는 대화형 질문
    var pendingInputRequest: CodexInputRequest?

    /// 사용자가 마지막으로 입력한 프롬프트, 목록에서 한 폴더의 유휴 세션을 구별하기 위함
    var lastUserPrompt: String?

    // 편의 접근자
    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    /// 적극적으로 처리 중이면 true
    var isActive: Bool { isTurnInProgress || isThinking || hasActiveTools }
}
