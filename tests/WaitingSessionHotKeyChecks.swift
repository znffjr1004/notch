import Foundation

@main
struct WaitingSessionHotKeyChecks {
    static func main() {
        let stops = ["claude:a", "codex:b", "claude:c"]
        precondition(WaitingSessionHotKey.next(after: nil, in: stops) == "claude:a", "Starts at the first")
        precondition(WaitingSessionHotKey.next(after: "claude:a", in: stops) == "codex:b", "Then the next")
        precondition(WaitingSessionHotKey.next(after: "claude:c", in: stops) == "claude:a", "Wraps around")
        precondition(WaitingSessionHotKey.next(after: "claude:x", in: stops) == "claude:a", "A stop that's gone: from the first")
        precondition(WaitingSessionHotKey.next(after: "claude:a", in: []) == nil, "Nothing waiting")
        precondition(WaitingSessionHotKey.stops(queued: [(false, "a")], claudePermissions: ["a", "b"],
                                                claudeQuestions: ["c"], codexQuestions: ["d"])
                     == ["claude:a", "claude:b", "claude:c", "codex:d"],
                     "A session both queued and waiting in its own prompt comes once, where it's queued")
        precondition(WaitingSessionHotKey.stops(queued: [(true, "q")], claudePermissions: ["p"],
                                                claudeQuestions: ["c"], codexQuestions: ["q", "r"])
                     == ["codex:q", "claude:p", "claude:c", "codex:r"],
                     "Queue, then Claude permissions, Claude questions, Codex questions")
        precondition(WaitingSessionHotKey.session(of: "codex:abc") == (true, "abc"), "A Codex stop")
        precondition(WaitingSessionHotKey.session(of: "claude:a:b") == (false, "a:b"), "An id keeps its own colons")
        print("WaitingSessionHotKeyChecks: all passed")
    }
}
