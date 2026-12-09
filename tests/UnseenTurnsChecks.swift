import Foundation

@main
struct UnseenTurnsChecks {
    static func main() {
        let suite = "unseen-turns-checks-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var turns = UnseenTurns(key: "claude", defaults: defaults)
        precondition(!turns.contains("a") && turns["a"] == nil, "unseen_nothingStored_none")

        let ended = Date(timeIntervalSince1970: 1_000)
        turns.turnEnded("a", at: ended)
        turns.turnEnded("b")
        precondition(turns.contains("a") && turns["a"] == ended, "turnEnded_marksWithItsTime")

        let reopened = UnseenTurns(key: "claude", defaults: defaults)
        precondition(reopened.contains("a") && reopened.contains("b") && reopened["a"] == ended,
                     "unseen_survivesRestart")
        precondition(!UnseenTurns(key: "codex", defaults: defaults).contains("a"), "unseen_keysKeptApart")

        turns.seen("a")
        turns.seen("never-marked")
        precondition(!turns.contains("a") && turns.contains("b"), "seen_clearsOnlyThatSession")
        precondition(!UnseenTurns(key: "claude", defaults: defaults).contains("a"), "seen_survivesRestart")

        turns.turnEnded("b", at: ended)
        precondition(turns["b"] == ended, "turnEnded_again_movesTheMark")
        print("UnseenTurnsChecks: all passed")
    }
}
