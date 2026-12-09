import Foundation

/// Claude 세션이 실행 중인 서브에이전트를 그들 자신의 파일에서 읽는다. Agent 도구 호출의 작업은
/// 세션 transcript에 없고 `<conversation>/subagents/agent-<id>.jsonl`로 간다. 옆에
/// `agent-<id>.meta.json`이 있다(`description`, `agentType`, 끝나면 `finished`).
enum ClaudeSubagents {
    /// `directory` 안에서 아직 끝나지 않은 서브에이전트, 오래된 순. transcript가 `quietLimit` 동안
    /// 조용했던 것은 뺀다. 중단된 서브에이전트는 `finished`가 절대 붙지 않아서, 그대로 두면
    /// 영영 목록에 남기 때문이다.
    static func unfinished(in directory: URL, quietLimit: TimeInterval) -> [ClaudeSubagent] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys)) else { return [] }

        let now = Date()
        var found: [(started: Date, subagent: ClaudeSubagent)] = []
        for transcript in files where transcript.pathExtension == "jsonl" {
            let name = transcript.deletingPathExtension().lastPathComponent
            guard let values = try? transcript.resourceValues(forKeys: keys),
                  let modified = values.contentModificationDate, now.timeIntervalSince(modified) < quietLimit,
                  let data = try? Data(contentsOf: directory.appendingPathComponent(name + ".meta.json")),
                  let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  meta["finished"] as? Bool != true else { continue }
            let awaited = meta["requestShape"] as? String == "foreground" && meta["spawnDepth"] as? Int == 1
            let started = values.creationDate ?? modified
            found.append((started, ClaudeSubagent(
                id: name.hasPrefix("agent-") ? String(name.dropFirst(6)) : name,
                description: meta["description"] as? String ?? "",
                agentType: meta["agentType"] as? String ?? "",
                awaitedToolUseId: awaited ? meta["toolUseId"] as? String : nil,
                tool: runningTool(in: transcript),
                startTime: started
            )))
        }
        return found.sorted { ($0.started, $0.subagent.id) < ($1.started, $1.subagent.id) }.map(\.subagent)
    }

    /// 서브에이전트가 실행 중인 도구: transcript 끝부분에서 아직 결과가 없는 마지막 tool_use.
    /// 도구가 도는 동안에는 아무것도 기록되지 않으므로 끝부분이면 충분하다.
    private static func runningTool(in transcript: URL) -> ClaudeToolExecution? {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return nil }
        defer { try? handle.close() }
        let size = handle.seekToEndOfFile()
        let start = size > tailBytes ? size - tailBytes : 0
        handle.seek(toFileOffset: start)
        guard var data = try? handle.readToEnd() else { return nil }
        if start > 0, let newline = data.firstIndex(of: 0x0A) { data.removeSubrange(...newline) }

        var running: [ClaudeToolExecution] = []
        for line in data.split(separator: 0x0A) {
            // tool 블록이 있는 transcript 메시지만 본다. 큰 줄은 요청 덤프이고 앞선 tool_use 블록을
            // 다시 재생하는데, 파싱 없이 줄의 시작 모양으로 가려낸다.
            guard !line.starts(with: requestDump), line.range(of: toolBlock) != nil,
                  let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let type = json["type"] as? String, type == "assistant" || type == "user",
                  let content = (json["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for block in content {
                switch block["type"] as? String {
                case "tool_use":
                    guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                    // 줄 자신의 시각을 쓴다. 그래야 같은 도구가 스캔마다 똑같이 읽힌다.
                    let started = (json["timestamp"] as? String).flatMap { timestamps.date(from: $0) } ?? .distantPast
                    var tool = ClaudeToolExecution(id: id, toolName: name,
                                                   argument: ClaudeToolExecution.argument(from: block["input"]),
                                                   startTime: started)
                    tool.description = (block["input"] as? [String: Any])?["description"] as? String
                    running.append(tool)
                case "tool_result":
                    running.removeAll { $0.id == block["tool_use_id"] as? String }
                default:
                    break
                }
            }
        }
        return running.last
    }

    private static let tailBytes: UInt64 = 128 * 1024
    private static let requestDump = Data(#"{"type":"api-request"#.utf8)
    private static let toolBlock = Data(#""type":"tool_"#.utf8)

    private static let timestamps: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
