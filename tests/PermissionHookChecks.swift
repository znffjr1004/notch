import Foundation

@main
struct PermissionHookChecks {
    static func main() {
        func decision(_ body: String) -> NSDictionary {
            let json = try! JSONSerialization.jsonObject(with: Data(body.utf8)) as! [String: Any]
            let output = json["hookSpecificOutput"] as! [String: Any]
            precondition(output["hookEventName"] as? String == "PermissionRequest", "The event the hook answers")
            return output["decision"] as! NSDictionary
        }

        precondition(decision(PermissionHooks.allowBody()) == ["behavior": "allow"] as NSDictionary,
                     "Allow is exactly the old reply")
        precondition(decision(PermissionHooks.allowBody(updatedPermissions: [])) == ["behavior": "allow"] as NSDictionary,
                     "No rules, no updatedPermissions")

        let rule: [String: Any] = [
            "type": "addRules",
            "rules": [["toolName": "Bash", "ruleContent": "npm test"]],
            "behavior": "allow",
            "destination": "localSettings",
        ]
        let always = decision(PermissionHooks.allowBody(updatedPermissions: [rule]))
        precondition(always["behavior"] as? String == "allow", "Always allow still allows")
        precondition((always["updatedPermissions"] as? NSArray) == [rule] as NSArray, "The suggested rule goes back as it came")
        let setMode: [String: Any] = ["type": "setMode", "mode": "acceptEdits", "destination": "session"]
        let addDirectories: [String: Any] = ["type": "addDirectories", "directories": ["/tmp"], "destination": "session"]
        let kept = PermissionHooks.alwaysAllowRules(in: ["permission_suggestions": [rule, setMode, addDirectories]], fromClaude: true)
        precondition(kept as NSArray == [rule] as NSArray, "Only addRules go back; a mode switch never does")
        precondition(PermissionHooks.alwaysAllowRules(in: ["permission_suggestions": [setMode]], fromClaude: true).isEmpty,
                     "Nothing to save, no 항상 허용")
        precondition(PermissionHooks.alwaysAllowRules(in: [:], fromClaude: true).isEmpty
                     && PermissionHooks.alwaysAllowRules(in: ["permission_suggestions": "x"], fromClaude: true).isEmpty,
                     "No suggestions, or not a list")
        precondition(PermissionHooks.alwaysAllowRules(in: ["permission_suggestions": [rule]], fromClaude: false).isEmpty,
                     "Codex requests get none")
        print("PermissionHookChecks: all passed")
    }
}
