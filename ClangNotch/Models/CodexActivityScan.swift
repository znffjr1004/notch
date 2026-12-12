import Foundation

/// Codex rollout 이 마지막으로 실제 작업(턴 이벤트, 도구 호출이나 그 출력, 추론, 어시스턴트 응답)을 보인 때.
/// 스레드를 열거나 설정·가져오기로 생긴 쓰기는 세지 않는다.
///
/// 파일을 청크 단위로 거꾸로 걸으며 줄 경계만 기억하고, 세는 줄이 최근이면 멈춘다. 더 오래된 줄은 지금까지 본 가장 늦은
/// 날짜만 올린다(다시 쓴 레코드가 더 새 작업 뒤에 올 수 있다). 긴 줄은 시각과 타입이 든 앞부분으로 판정한다.
/// `scanBudget` 바이트를 넘게 거슬러 오르면 가진 것으로 끝낸다. 업스트림 5d3a122(GitHub #3, 2026-11-17): 46MB 줄이 든
/// 2GB rollout 이 노치를 90초 멈췄다 — 매번 커지는 꼬리를 다시 쪼갰고, 최근 것이 없으면 파일 첫 줄까지 갔다.
enum CodexActivityScan {
    static let chunkSize = 1 << 20
    /// 이보다 긴 줄은 통째로 파싱하지 않고 앞 `headSize` 바이트로 판정한다.
    static let fullLineLimit = 512 * 1024
    static let headSize = 16 * 1024
    /// 거슬러 오를 거리. 넘으면 지금까지 찾은 가장 늦은 날짜가 답이다.
    static let scanBudget: UInt64 = 64 << 20

    static func latestActivity(in handle: FileHandle, fileSize: UInt64, recentAfter threshold: Date) -> Date? {
        var latest: Date?
        func take(_ date: Date?) -> Bool {
            guard let date else { return false }
            latest = max(latest ?? .distantPast, date)
            return date > threshold
        }
        var lineEnd = fileSize
        var position = fileSize
        while position > 0 {
            if fileSize - position >= scanBudget { return latest }
            let start = position > UInt64(chunkSize) ? position - UInt64(chunkSize) : 0
            handle.seek(toFileOffset: start)
            let chunk = handle.readData(ofLength: Int(position - start))
            var cursor = chunk.count
            while let newline = lastNewline(in: chunk, before: cursor) {
                let lineStart = start + UInt64(newline) + 1
                if take(activityDate(ofLineIn: handle, from: lineStart, to: lineEnd)) { return latest }
                lineEnd = start + UInt64(newline)
                cursor = newline
            }
            position = start
        }
        _ = take(activityDate(ofLineIn: handle, from: 0, to: lineEnd))
        return latest
    }

    private static func lastNewline(in data: Data, before end: Int) -> Int? {
        data.withUnsafeBytes { raw -> Int? in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            var i = end - 1
            while i >= 0 {
                if bytes[i] == 0x0A { return i }
                i -= 1
            }
            return nil
        }
    }

    private static func activityDate(ofLineIn handle: FileHandle, from start: UInt64, to end: UInt64) -> Date? {
        guard end > start else { return nil }
        let length = Int(end - start)
        handle.seek(toFileOffset: start)
        if length <= fullLineLimit {
            let line = handle.readData(ofLength: length)
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
            return activityDate(json: json)
        }
        let head = handle.readData(ofLength: headSize)
        return activityDate(head: String(decoding: head, as: UTF8.self))
    }

    static func activityDate(json: [String: Any]) -> Date? {
        guard let payload = json["payload"] as? [String: Any],
              let type = json["type"] as? String,
              let eventType = payload["type"] as? String,
              counts(type: type, eventType: eventType, turnID: payload["turn_id"] as? String ?? "",
                     assistant: payload["role"] as? String == "assistant", phase: payload["phase"] as? String ?? ""),
              let timestamp = json["timestamp"] as? String else { return nil }
        return date(timestamp)
    }

    /// 파싱하기엔 너무 긴 줄: 앞부분이 `{"timestamp":"…","type":"…","payload":{"type":"…"`.
    static func activityDate(head: String) -> Date? {
        guard let payloadStart = head.range(of: "\"payload\":{"),
              let type = firstString(after: "\"type\":\"", in: head[..<payloadStart.lowerBound]),
              let eventType = firstString(after: "\"type\":\"", in: head[payloadStart.upperBound...]),
              let timestamp = firstString(after: "\"timestamp\":\"", in: head[...]) else { return nil }
        let phase = head.contains("\"phase\":\"final_answer\"") ? "final_answer"
            : head.contains("\"phase\":\"commentary\"") ? "commentary" : ""
        guard counts(type: type, eventType: eventType,
                     turnID: head.contains("\"turn_id\":\"external-import-turn-") ? "external-import-turn-" : "",
                     assistant: head.contains("\"role\":\"assistant\""), phase: phase) else { return nil }
        return date(timestamp)
    }

    /// rollout 한 줄을 JSON 으로: 짧으면 통째로, `fullLineLimit` 보다 길면 앞 `headSize` 바이트로(거대한 도구 출력은
    /// 앞부분만 필요하다. 46MB 를 통째로 파싱하면 노치가 멈췄다, #3). 업스트림 364d273.
    static func record(line: String) -> [String: Any]? {
        if line.utf8.count > fullLineLimit {
            return compactRecord(head: String(line.prefix(headSize)))
        }
        guard let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// 파싱하기엔 너무 긴 레코드를, 앞부분에 든 것만으로 작은 레코드로: 시각, 타입, 도는 도구를 끝내는 call id,
    /// 도구 이름, 출력의 첫 글자들("Exit code: N" 용). 앞부분에 phase 가 없는 메시지는 최종 답으로 읽지 않고 버린다.
    static func compactRecord(head: String) -> [String: Any]? {
        guard let payloadStart = head.range(of: "\"payload\":{"),
              let type = firstString(after: "\"type\":\"", in: head[..<payloadStart.lowerBound]) else { return nil }
        let body = head[payloadStart.upperBound...]
        guard let eventType = firstString(after: "\"type\":\"", in: body) else { return nil }
        var payload: [String: Any] = ["type": eventType]
        for key in ["call_id", "name", "role", "phase", "turn_id"] {
            if let value = firstString(after: "\"\(key)\":\"", in: body) { payload[key] = value }
        }
        if eventType == "message", payload["phase"] == nil, payload["role"] as? String == "assistant" { return nil }
        if let open = body.range(of: "\"output\":\"") {
            payload["output"] = String(body[open.upperBound...].prefix(64).prefix { $0 != "\"" && $0 != "\\" })
        }
        var record: [String: Any] = ["type": type, "payload": payload]
        if let timestamp = firstString(after: "\"timestamp\":\"", in: head[...]) { record["timestamp"] = timestamp }
        return record
    }

    private static func counts(type: String, eventType: String, turnID: String, assistant: Bool, phase: String) -> Bool {
        let isTurn = type == "event_msg"
            && ["task_started", "task_complete", "turn_aborted", "agent_reasoning"].contains(eventType)
            && !turnID.hasPrefix("external-import-turn-")
        let isToolOrReasoning = type == "response_item"
            && ["function_call", "custom_tool_call", "function_call_output", "custom_tool_call_output", "reasoning"].contains(eventType)
        let isResponse = type == "response_item" && eventType == "message" && assistant
            && ["commentary", "final_answer"].contains(phase)
        return isTurn || isToolOrReasoning || isResponse
    }

    private static func firstString(after marker: String, in text: Substring) -> String? {
        guard let open = text.range(of: marker),
              let close = text[open.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(text[open.upperBound..<close])
    }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plain = ISO8601DateFormatter()

    private static func date(_ text: String) -> Date? { fractional.date(from: text) ?? plain.date(from: text) }
}
