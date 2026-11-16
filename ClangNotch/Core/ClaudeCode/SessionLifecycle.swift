import Foundation

/// Which process "세션 종료" may signal: only a local terminal session's own claude process.
enum SessionTermination {
    /// Registry `entrypoint` values of a claude process running in a terminal (a plain
    /// terminal, or Orca's). The desktop app's and the IDE extensions' stay out.
    static let terminalEntrypoints: Set<String> = ["cli", "orca"]

    static func pid(entrypoint: String?, isRemote: Bool, pid: Int?, ownPid: Int32) -> pid_t? {
        guard let entrypoint, terminalEntrypoints.contains(entrypoint), !isRemote,
              let pid, pid > 1, pid <= Int(Int32.max), pid_t(pid) != ownPid else { return nil }
        return pid_t(pid)
    }

    /// Whether a row's context menu offers "세션 종료" (enabled): a local session whose
    /// transcript says it runs in a terminal ("orca" reads as `.unknown`). `pid` decides for
    /// real, from the registry, once it is picked.
    static func offersEnd(entrypoint: ClaudeEntrypoint?, isRemote: Bool) -> Bool {
        guard !isRemote, let entrypoint else { return false }
        return entrypoint == .terminal || entrypoint == .unknown
    }
}

/// How long a terminal session's 세션 줄 stays: while its claude process runs, and after
/// that until the user has seen how it ended.
enum SessionRowRetention {
    enum Decision: Equatable { case keep, hide, usual }

    /// `alive` nil: the registry has never been read.
    static func decide(alive: Bool?, seenLive: Bool, acknowledged: Bool) -> Decision {
        guard let alive else { return .usual }
        if alive { return .keep }
        // Never seen in the registry: a host that may not register at all, so a missing
        // record proves nothing. Its row keeps the usual rules (working/waiting, 5 minutes).
        guard seenLive else { return .usual }
        // ponytail: no cap on ended rows nobody has looked at yet; add a "clear ended" menu
        // item if headless runs pile up.
        return acknowledged ? .hide : .keep
    }
}

/// "다음 명령까지 숨기기": a hidden session comes back on the first prompt typed after it was hidden.
enum SessionHiding {
    /// `contentIsText`: a typed prompt's `content` is a string; tool results come as an array.
    /// `isPrompt`: `displayableUserPrompt` kept it (slash commands and other internal lines don't count).
    static func revealsHidden(role: String?, contentIsText: Bool, isPrompt: Bool,
                              hiddenAt: Date?, lineDate: Date) -> Bool {
        guard let hiddenAt, role == "user", contentIsText, isPrompt else { return false }
        return lineDate > hiddenAt
    }
}
