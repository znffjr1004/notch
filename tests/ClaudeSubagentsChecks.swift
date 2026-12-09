import Foundation

@main
struct ClaudeSubagentsChecks {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("subagents-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func toolUse(_ id: String, _ name: String) -> String {
            #"{"type":"assistant","timestamp":"2026-12-09T05:00:00.000Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":{}}]}}"#
        }
        func toolResult(_ id: String) -> String {
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)"}]}}"#
        }
        func runningTool(_ lines: [String]) -> String? {
            try! Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent("agent-a.jsonl"))
            try! Data(#"{"description":"찾기","agentType":"Explore"}"#.utf8).write(to: folder.appendingPathComponent("agent-a.meta.json"))
            return ClaudeSubagents.unfinished(in: folder, quietLimit: 60).first?.tool?.toolName
        }
        // 끝 128 KB만 본다: 그보다 앞에서 결과 없이 남은 도구는 실행 중으로 치지 않는다.
        let padding = #"{"type":"progress","text":"\#(String(repeating: "가", count: 50_000))"}"#  // 150 KB
        precondition(runningTool([toolUse("old", "Old"), padding, toolUse("t1", "Read"), toolResult("t1")]) == nil,
                     "runningTool_unmatchedBeyondTail_ignored")
        precondition(runningTool([toolUse("old", "Old"), padding, toolUse("t1", "Read"), toolResult("t1"), toolUse("t2", "Grep")]) == "Grep",
                     "runningTool_lastUnmatchedInTail_running")
        print("ClaudeSubagentsChecks: all passed")
    }
}
