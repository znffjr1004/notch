import Foundation

/// Claude Code transcript에서 백그라운드 셸을 읽고, 그 셸을 기다리는 턴을 언제 발표해도 되는지 정한다.
/// 상태가 없어서 `tests/BackgroundShellChecks.swift`가 실제 줄 모양으로 돌린다.
///
/// 측정(업스트림 2026-11-26·11-28·12-01, 이 Mac 2026-12-12):
/// - 셸이 백그라운드에서 계속 돌면 Bash 결과에 `toolUseResult.backgroundTaskId`가 붙는다(`run_in_background`로
///   요청했거나 타임아웃으로 넘어간 경우). 같은 객체의 `backgroundOutputPath`나 결과 텍스트가 출력 파일을 말한다.
///   Monitor 결과에는 `taskId`와 `timeoutMs`가 붙는다.
/// - 끝은 그 `<task-id>`와 `<status>`(completed, failed, killed, stopped)를 담은 `<task-notification>`이다.
///   같은 블록이 `queue-operation`, 턴 중의 `queued_command` attachment, 턴을 시작하는 user 줄로 최대 세 번 온다.
///   Monitor 출력은 status 없이 `<event>`만 있는 블록으로 온다. 이 태그는 Stop 훅 피드백 같은 다른 알림도
///   싣는데, 그것은 추적 중인 task를 가리키지 않는다.
/// - `timeoutMs`가 다한 Monitor에도 status가 없다: "[Monitor expired after 30m with 6 events delivered…]"
///   이벤트 한 줄이 그 끝이다.
/// - Claude가 TaskStop으로 끈 Bash 셸에는 알림이 오지 않는다: TaskStop 결과가 그 끝이다.
/// - 셸만 돌 때 세션의 레지스트리 레코드는 `status: shell`이다.
enum ClaudeBackgroundShells {
    /// task 하나에 대한 알림 블록.
    struct Notice: Equatable {
        let taskId: String
        /// Monitor 출력 줄이면 nil.
        let status: String?
        /// Monitor 이벤트의 마지막 비지 않은 줄.
        let event: String?
    }

    /// 셸을 기다리는 턴을 그래도 발표하는 때(설정 › 에이전트 › Claude Code › "셸 기다리는 시간", `ShellWaitTime`):
    /// 셸이 `quiet` 동안 아무것도 출력하지 않았거나, 모두 합쳐 `total`을 기다렸을 때. nil이면 그 기준은 없다.
    struct WaitLimits: Equatable {
        var quiet: TimeInterval?
        var total: TimeInterval?
    }
    /// 기본: 조용히 10분, 모두 합쳐 30분.
    static let standardLimits = WaitLimits(quiet: 600, total: 1800)

    /// 결과 줄이 시작한 셸. `tool`은 그 결과가 답하는 호출(Monitor인지 보려고), `resultText`는 결과 텍스트(출력 파일).
    static func started(by toolUseResult: [String: Any], tool: ClaudeToolExecution?,
                        resultText: String?, at date: Date) -> ClaudeBackgroundShell? {
        if let id = toolUseResult["backgroundTaskId"] as? String {
            let outputFile = (toolUseResult["backgroundOutputPath"] as? String) ?? resultText.flatMap(outputFile(in:))
            return ClaudeBackgroundShell(id: id, isMonitor: false, startTime: date, outputFile: outputFile)
        }
        if tool?.toolName == "Monitor", let id = toolUseResult["taskId"] as? String {
            return ClaudeBackgroundShell(id: id, isMonitor: true, startTime: date, outputFile: nil)
        }
        return nil
    }

    private static func outputFile(in text: String) -> String? {
        guard let range = text.range(of: "Output is being written to: ") else { return nil }
        var path = String(text[range.upperBound...].prefix { !$0.isWhitespace })
        if path.hasSuffix(".") { path.removeLast() }
        return path.hasSuffix(".output") ? path : nil
    }

    /// TaskStop 결과 줄이 끈 task: `toolUseResult`에 `task_id`와 "Successfully stopped task: <id> (<command>)".
    static func stopped(by toolUseResult: [String: Any]) -> String? {
        guard let message = toolUseResult["message"] as? String, message.hasPrefix("Successfully stopped task") else { return nil }
        return toolUseResult["task_id"] as? String
    }

    /// 줄이 어떤 모양이든 알림을 싣고 있는 텍스트.
    static func notificationText(in json: [String: Any]) -> String? {
        let text: String?
        switch json["type"] as? String {
        case "queue-operation": text = json["content"] as? String
        case "attachment": text = (json["attachment"] as? [String: Any])?["prompt"] as? String
        case "user": text = (json["message"] as? [String: Any])?["content"] as? String
        default: text = nil
        }
        guard let text, text.contains("<task-notification>") || text.contains("didn't finish before") else { return nil }
        return text
    }

    private static let expiryEvent = "[Monitor expired after "

    /// `text`의 모든 task 알림 블록. Monitor의 만료는 끝으로 친다(status "expired").
    static func notices(in text: String) -> [Notice] {
        var notices: [Notice] = []
        var rest = text[...]
        while let open = rest.range(of: "<task-notification>") {
            let after = rest[open.upperBound...]
            let close = after.range(of: "</task-notification>")
            let block = close.map { after[..<$0.lowerBound] } ?? after
            rest = close.map { after[$0.upperBound...] } ?? ""
            guard let taskId = tag("task-id", in: block) else { continue }
            let eventLines = (tag("event", in: block) ?? "").split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let expired = eventLines.first?.hasPrefix(expiryEvent) == true
            notices.append(Notice(taskId: taskId, status: tag("status", in: block) ?? (expired ? "expired" : nil),
                                  event: eventLines.last))
        }
        return notices
    }

    /// 새 프로세스가 앞 프로세스가 끝내지 못했다고 알리는 task id들("N background shell command tasks didn't finish
    /// before the previous session ended. Task ids: b…, b…").
    static func abandoned(in text: String) -> [String] {
        guard text.contains("didn't finish before"), let range = text.range(of: "Task ids: ") else { return [] }
        return text[range.upperBound...].prefix { $0 != "\n" && $0 != "<" }
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "."))) }
            .filter { !$0.isEmpty }
    }

    /// `since`부터 `holding`(아직 붙잡고 있는 셸)을 기다린 턴을 지금 발표해도 되는지: 남은 셸이 없거나,
    /// `limits.quiet` 동안 조용했거나, 모두 합쳐 `limits.total`을 기다렸다.
    static func releasesWait(since: Date, holding: [ClaudeBackgroundShell], now: Date,
                             limits: WaitLimits = standardLimits) -> Bool {
        guard !holding.isEmpty else { return true }
        let quietSince = max(since, holding.compactMap(\.lastOutput).max() ?? since)
        if let quiet = limits.quiet, now.timeIntervalSince(quietSince) >= quiet { return true }
        if let total = limits.total, now.timeIntervalSince(since) >= total { return true }
        return false
    }

    private static func tag(_ name: String, in block: Substring) -> String? {
        guard let open = block.range(of: "<\(name)>"),
              let close = block[open.upperBound...].range(of: "</\(name)>") else { return nil }
        let value = block[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
