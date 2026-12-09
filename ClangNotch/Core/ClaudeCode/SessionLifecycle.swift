import Foundation

/// "세션 종료"가 신호를 보낼 수 있는 프로세스: 로컬 터미널 세션 자신의 claude 프로세스뿐이다.
enum SessionTermination {
    /// 터미널에서 도는 claude 프로세스의 레지스트리 `entrypoint` 값(일반 터미널 또는 Orca).
    /// 데스크톱 앱과 IDE 확장은 제외한다.
    static let terminalEntrypoints: Set<String> = ["cli", "orca"]

    static func pid(entrypoint: String?, isRemote: Bool, pid: Int?, ownPid: Int32) -> pid_t? {
        guard let entrypoint, terminalEntrypoints.contains(entrypoint), !isRemote,
              let pid, pid > 1, pid <= Int(Int32.max), pid_t(pid) != ownPid else { return nil }
        return pid_t(pid)
    }

    /// 백그라운드 세션(`claude --bg`)의 작업 id 로 받는 값: 터미널에 타이핑되는 명령에 들어가므로 영문자·숫자·`-`·`_`만.
    static func isJobId(_ job: String) -> Bool {
        !job.isEmpty && job.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// 대화의 백그라운드 작업 id. 살아 있는 세션은 레지스트리 레코드의 `jobId`(일반 세션에는 없다). 정지한 작업은 프로세스도
    /// 레코드도 없지만 `~/.claude/jobs/<작업 id>`가 남고, 작업 id 는 대화 id 의 앞 8자다(Claude Code 2.1.340, 2026-12-09).
    static func backgroundJob(conversationId: String, isLive: Bool, liveJobId: String?,
                              jobFolderExists: (String) -> Bool) -> String? {
        guard let job = isLive ? liveJobId : String(conversationId.prefix(8)),
              isJobId(job), isLive || jobFolderExists(job) else { return nil }
        return job
    }

    /// 백그라운드 세션 종료: `claude stop`(감독 기록에 정상 정지로 남고 `claude attach`로 다시 열 수 있다), 그것이 실패하거나
    /// `claude`가 없으면 예전처럼 SIGTERM. 값은 셸에 인자로만 넘긴다.
    static func stopCommand(claude: String, job: String, pid: pid_t) -> [String]? {
        guard isJobId(job) else { return nil }
        return ["/bin/sh", "-c", #""$0" stop "$1" >/dev/null 2>&1 || kill -TERM "$2""#, claude, job, String(pid)]
    }

    /// 행의 컨텍스트 메뉴가 "세션 종료"를 제공하는지(활성): transcript상 터미널에서 도는 로컬 세션
    /// ("orca"는 `.unknown`으로 읽힌다). 실제 판정은 대상을 고른 뒤 레지스트리의 `pid`로 한다.
    static func offersEnd(entrypoint: ClaudeEntrypoint?, isRemote: Bool) -> Bool {
        guard !isRemote, let entrypoint else { return false }
        return entrypoint == .terminal || entrypoint == .unknown
    }
}

/// 터미널 세션의 세션 줄이 유지되는 기간: claude 프로세스가 도는 동안, 그리고 끝난 뒤
/// 사용자가 어떻게 끝났는지 확인할 때까지.
enum SessionRowRetention {
    enum Decision: Equatable { case keep, hide, usual }

    /// `alive`가 nil: 레지스트리를 한 번도 읽지 못했다. `unseen`: 끝난 턴을 아직 안 봤다(`UnseenTurns`).
    static func decide(alive: Bool?, seenLive: Bool, acknowledged: Bool, unseen: Bool = false) -> Decision {
        // 확인 필요는 기간이나 프로세스와 상관없이 남는다: 답하지 않고 잊은 세션이 묻히면 안 된다.
        if unseen { return .keep }
        guard let alive else { return .usual }
        if alive { return .keep }
        // 레지스트리에서 본 적 없음: 아예 등록하지 않을 수도 있는 호스트이므로, 기록이 없다는 것이
        // 아무것도 증명하지 않는다. 그 행은 평소 규칙(working/waiting, 5분)을 따른다.
        guard seenLive else { return .usual }
        // ponytail: 아직 아무도 보지 않은 종료 행에는 상한이 없다. headless 실행이 쌓이면 "종료 항목 지우기"
        // 메뉴 항목을 추가한다.
        return acknowledged ? .hide : .keep
    }
}

/// "다음 명령까지 숨기기": 숨겨진 세션은 숨긴 뒤 처음 입력된 프롬프트에서 돌아온다.
enum SessionHiding {
    /// `contentIsText`: 입력된 프롬프트의 `content`는 문자열이고, tool result는 배열로 온다.
    /// `isPrompt`: `displayableUserPrompt`가 남긴 것(슬래시 명령과 그 밖의 내부 줄은 세지 않는다).
    static func revealsHidden(role: String?, contentIsText: Bool, isPrompt: Bool,
                              hiddenAt: Date?, lineDate: Date) -> Bool {
        guard let hiddenAt, role == "user", contentIsText, isPrompt else { return false }
        return lineDate > hiddenAt
    }
}
