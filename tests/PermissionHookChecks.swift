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

        // 포트를 다른 서버(예: OTel 수집기)가 쓰고 있으면 그 에러 본문은 훅 출력이 되지 않는다.
        func runHook(status: Int, body: String, command: (UInt16) -> String) -> (code: Int32, out: String, err: String) {
            let server = Process()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            server.arguments = ["-c", """
            import http.server, sys
            status, body = int(sys.argv[1]), sys.argv[2].encode()
            class H(http.server.BaseHTTPRequestHandler):
                def do_POST(self):
                    self.rfile.read(int(self.headers.get('Content-Length', 0)))
                    self.send_response(status); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
                def log_message(self, *a): pass
            s = http.server.HTTPServer(('127.0.0.1', 0), H)
            print(s.server_address[1], flush=True)
            s.serve_forever()
            """, String(status), body]
            let portPipe = Pipe()
            server.standardOutput = portPipe
            try! server.run()
            defer { server.terminate(); server.waitUntilExit() }
            var line = Data()
            while !line.contains(UInt8(ascii: "\n")) {
                let chunk = portPipe.fileHandleForReading.availableData
                precondition(!chunk.isEmpty, "the fake server prints its port")
                line += chunk
            }
            let port = UInt16(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))!
            let hook = Process()
            hook.executableURL = URL(fileURLWithPath: "/bin/sh")
            hook.arguments = ["-c", command(port)]
            let input = Pipe(), out = Pipe(), err = Pipe()
            hook.standardInput = input; hook.standardOutput = out; hook.standardError = err
            try! hook.run()
            input.fileHandleForWriting.write(Data(#"{"session_id":"s"}"#.utf8))
            try! input.fileHandleForWriting.close()
            hook.waitUntilExit()
            return (hook.terminationStatus,
                    String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                    String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        let nextStep = { (port: UInt16) in NextStepHooks.command(port: port, maxTime: 5) }
        let permission = { (port: UInt16) in PermissionHooks.command(port: port, maxTime: 5) }
        let foreign = runHook(status: 404, body: "404 page not found", command: nextStep)
        precondition(foreign.code == 0 && foreign.err.isEmpty, "A foreign 404 must not wake the session (exit 2) with its body")
        let answer = runHook(status: 200, body: "Run the tests", command: nextStep)
        precondition(answer.code == 2 && answer.err == "Run the tests\n", "A chosen next step still wakes the session")
        let foreignDecision = runHook(status: 404, body: "404 page not found", command: permission)
        precondition(foreignDecision.code == 0 && foreignDecision.out.isEmpty, "A foreign 404 body is not a decision")
        let realDecision = runHook(status: 200, body: #"{"ok":1}"#, command: permission)
        precondition(realDecision.code == 0 && realDecision.out == #"{"ok":1}"#, "The notch's decision still reaches the agent")
        print("PermissionHookChecks: all passed")
    }
}
