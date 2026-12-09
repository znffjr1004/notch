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
