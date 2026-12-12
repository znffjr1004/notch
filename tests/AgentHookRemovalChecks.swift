import Foundation

/// 에이전트를 끄면 ClangNotch 가 넣은 훅이 모두 빠지고 사용자 것은 돌아온다(업스트림 2673724, 포트판).
@main
struct AgentHookRemovalChecks {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("settings.json")
        let port: UInt16 = 4318
        let original = Data(#"{"customSetting":"keep","hooks":{"Notification":[{"matcher":"idle_prompt","hooks":[{"type":"command","command":"echo idle"}]}],"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo custom"}]}],"Stop":[{"hooks":[{"type":"command","command":"echo stop"}]}]},"statusLine":{"type":"command","command":"~/bin/line.sh"}}"#.utf8)
        try original.write(to: file)
        func json() throws -> NSDictionary {
            try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! NSDictionary
        }
        let before = try json()

        try ClaudeQuestionHooks.install(in: directory, port: port)
        try PermissionHooks.install(in: file, port: port, maxTime: 600)
        try ClaudeNotificationHooks.install(in: file, port: port, types: ["permission_prompt"])
        try StatuslineBridge.install(in: file, port: port)
        try NextStepHooks.sync(in: file, port: port, maxTime: 600, enabled: true)
        let installed = try json()
        precondition(installed != before, "install changed nothing")

        // `ClaudeCodeManager.syncHooks()` 가 끌 때 하는 일.
        try ClaudeQuestionHooks.remove(in: directory)
        try PermissionHooks.remove(from: file)
        try ClaudeNotificationHooks.remove(from: file)
        try StatuslineBridge.remove(from: file)
        try NextStepHooks.sync(in: file, port: port, maxTime: 600, enabled: false)
        let removed = try json()
        precondition(removed == before, "removal must leave exactly the user's settings: \(removed)")

        let untouched = try Data(contentsOf: file)
        try ClaudeQuestionHooks.remove(in: directory)
        try PermissionHooks.remove(from: file)
        try ClaudeNotificationHooks.remove(from: file)
        try StatuslineBridge.remove(from: file)
        let again = try Data(contentsOf: file)
        precondition(again == untouched, "removing twice rewrites nothing")

        let handMade = Data(#"{"hooks":{"Notification":[{"hooks":[{"type":"command","command":"curl -s http://127.0.0.1:4318/claude-hook"}]}]}}"#.utf8)
        try handMade.write(to: file)
        try ClaudeNotificationHooks.remove(from: file)
        let kept = try Data(contentsOf: file)
        precondition(kept == handMade, "a hook set up by hand stays")

        let missing = directory.appendingPathComponent("absent/settings.json")
        try PermissionHooks.remove(from: missing)
        try StatuslineBridge.remove(from: missing)
        precondition(!FileManager.default.fileExists(atPath: missing.path), "removing from no file creates none")

        let codex = directory.appendingPathComponent("hooks.json")
        try Data(#"{"hooks":{"PermissionRequest":[{"hooks":[{"type":"command","command":"echo mine"}]}]}}"#.utf8).write(to: codex)
        let codexBefore = try JSONSerialization.jsonObject(with: Data(contentsOf: codex)) as! NSDictionary
        try PermissionHooks.install(in: codex, port: port, maxTime: 35)
        try PermissionHooks.remove(from: codex)
        let codexAfter = try JSONSerialization.jsonObject(with: Data(contentsOf: codex)) as! NSDictionary
        precondition(codexAfter == codexBefore, "Codex keeps only the user's permission hook")

        print("PASS: turning an agent off removes its question, permission, notification, status line and next-step hooks; the user's own stay")
    }
}
