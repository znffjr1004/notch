import Foundation

// CodexActivityScanChecks(업스트림)는 시간으로만 재서 빠른 Mac 에서는 놓치는 것이 있다. 여기서는 결과로 가른다.
@main
struct CodexScanEdgeChecks {
    static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func work(_ date: Date, padding: String = "") -> String {
        "{\"timestamp\":\"\(stamp(date))\",\"type\":\"response_item\",\"payload\":{\"type\":\"function_call_output\",\"call_id\":\"c1\",\"output\":\"Exit code: 0\(padding)\"}}"
    }

    static func check(_ ok: Bool, _ what: String) {
        guard ok else { print("FAIL: \(what)"); exit(1) }
    }

    static func scan(_ lines: [String], recentAfter threshold: Date) -> Date? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("clangnotch-scan-edge-\(UUID().uuidString).jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data((lines.joined(separator: "\n") + "\n").utf8))
        let handle = try! FileHandle(forReadingFrom: file)
        defer { try? handle.close(); try? FileManager.default.removeItem(at: file) }
        return CodexActivityScan.latestActivity(in: handle, fileSize: handle.seekToEndOfFile(), recentAfter: threshold)
    }

    static func main() {
        let now = Date()
        let threshold = now.addingTimeInterval(-300)
        // 거꾸로 걷다 최근 줄을 만나면 멈춘다: 그보다 앞에 있는 (다시 쓴) 더 늦은 시각은 보지 않는다.
        let stop = scan([work(now.addingTimeInterval(-10)), work(now.addingTimeInterval(-60))], recentAfter: threshold)
        check(stop.map { abs($0.timeIntervalSince(now.addingTimeInterval(-60))) < 0.01 } == true,
              "the walk stops at the first recent line from the end")

        // 512KB 를 넘는 줄은 앞부분으로 판정한다: 뒤에 JSON 이 깨져 있어도(제어 문자) 센다.
        let broken = String(repeating: "\u{01}", count: 600 * 1024)
        check(scan([work(now.addingTimeInterval(-30), padding: broken)], recentAfter: threshold) != nil,
              "a line over 512 KB is judged by its start, not parsed whole")
        check(scan([work(now.addingTimeInterval(-30), padding: "\u{01}")], recentAfter: threshold) == nil,
              "a short broken line is parsed whole and doesn't count")
        // 앞부분 판정의 갈래: 답(phase 있는 assistant 메시지)은 세고, phase 없는 메시지와 가져온 대화의 턴은 세지 않는다.
        func long(_ type: String, _ payload: String) -> String {
            "{\"timestamp\":\"\(stamp(now.addingTimeInterval(-30)))\",\"type\":\"\(type)\",\"payload\":{\(payload),\"text\":\"\(broken)\"}}"
        }
        check(scan([long("response_item", "\"type\":\"message\",\"role\":\"assistant\",\"phase\":\"final_answer\"")], recentAfter: threshold) != nil,
              "a long final answer counts")
        check(scan([long("response_item", "\"type\":\"message\",\"role\":\"assistant\",\"phase\":\"commentary\"")], recentAfter: threshold) != nil,
              "a long commentary message counts")
        check(scan([long("response_item", "\"type\":\"message\",\"role\":\"assistant\"")], recentAfter: threshold) == nil,
              "a long assistant message without a phase doesn't count")
        check(scan([long("response_item", "\"type\":\"message\",\"role\":\"user\",\"phase\":\"final_answer\"")], recentAfter: threshold) == nil,
              "a long user message doesn't count")
        check(scan([long("event_msg", "\"type\":\"task_started\",\"turn_id\":\"live-turn\"")], recentAfter: threshold) != nil,
              "a long live turn counts")
        check(scan([long("event_msg", "\"type\":\"task_started\",\"turn_id\":\"external-import-turn-1\"")], recentAfter: threshold) == nil,
              "a long imported turn doesn't count")

        // 라이브 파싱도 같다(`record(line:)`).
        let huge = CodexActivityScan.record(line: work(now, padding: broken))
        check((huge?["payload"] as? [String: Any])?["call_id"] as? String == "c1", "a live record over 512 KB is read from its start")
        check(CodexActivityScan.record(line: work(now))?["type"] as? String == "response_item", "a short live record is parsed whole")
        check(CodexActivityScan.record(line: "not json") == nil, "a broken short line is no record")

        // 줄 버퍼는 새 바이트만 찾는다: 16MB 줄이 512B 조각으로 오면 처음부터 찾을 때 수백 GB 를 훑는다.
        var buffer = JSONLLineBuffer()
        let line = Data((String(repeating: "a", count: 16 << 20) + "\n").utf8)
        let began = Date()
        var lines: [String] = []
        var offset = 0
        while offset < line.count {
            let end = min(offset + 512, line.count)
            lines += buffer.append(line.subdata(in: offset..<end))
            offset = end
        }
        let took = Date().timeIntervalSince(began)
        check(lines.count == 1 && lines[0].utf8.count == 16 << 20, "a 16 MB line in 512 B pieces comes out once")
        check(took < 1, "the buffer searches only new bytes (took \(took) s)")
        check(buffer.append(Data("x\n\ny\n".utf8)) == ["x", "y"], "empty lines are skipped")

        print("PASS: Codex scan stops at the first recent line, judges long lines by their start (answers, phases, imported turns), live records too, line buffer searches only new bytes")
    }
}
