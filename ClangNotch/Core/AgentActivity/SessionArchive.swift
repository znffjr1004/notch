import Foundation

/// 이 Mac 에 있는 대화 파일, 세션 목록에서 빠진 것까지: 기록은 파일로 찾으므로 목록이 줄어도 사라지지 않는다.
/// 헤드리스 실행(`claude -p`, Agent SDK, Orca 봇)은 목록에서처럼 뺀다.
actor SessionArchive {
    static let shared = SessionArchive()

    struct Entry: Sendable {
        let agent: ActivityAgent
        /// `claude --resume`, `codex resume` 이 받는 id.
        let conversation: String
        /// 자기 이름이 없으면 nil.
        let title: String?
        let folder: String
        let file: URL
        /// Claude 나 Codex 앱의 세션.
        let inApp: Bool

        /// `AgentActivityLog.Finish.sessionKey` 와 같은 꼴.
        var id: String { "\(agent.rawValue):\(conversation)" }
        var folderName: String { folder.isEmpty ? L("알 수 없음", "Unknown") : URL(fileURLWithPath: folder).lastPathComponent }
    }

    private struct Head {
        let modified: Date
        var title: String?
        var folder: String?
        /// Codex 의 스레드. Codex 가 스스로 시작한 것이면 nil.
        var thread: String?
        var inApp = false
        var isHeadless = false
    }

    /// 제목과 entrypoint 는 몇 줄마다 다시 쓰인다. 끝에서 이보다 먼 것은 없는 셈 친다.
    private static let endBytes: UInt64 = 256 << 10

    /// 바뀌지 않은 파일은 다시 열지 않는다.
    private var heads: [URL: Head] = [:]

    func entries(_ agents: Set<ActivityAgent>, since: Date, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Entry] {
        var found: [Entry] = []
        func head(_ file: URL, _ modified: Date, _ read: () -> Head) -> Head {
            if let known = heads[file], known.modified == modified { return known }
            let head = read()
            heads[file] = head
            return head
        }
        if agents.contains(.claude) {
            for folder in ClaudeCodeManager.projectFolders(in: home.appendingPathComponent(".claude/projects")) {
                for transcript in folder.transcripts where transcript.modified > since {
                    let head = head(transcript.url, transcript.modified) { Self.claude(transcript.url, transcript.modified) }
                    guard !head.isHeadless else { continue }
                    found.append(Entry(agent: .claude, conversation: transcript.id, title: head.title, folder: head.folder ?? "",
                                       file: transcript.url, inApp: head.inApp))
                }
            }
        }
        if agents.contains(.codex) {
            var threads: [(id: String, head: Head, file: URL)] = []
            let files = FileManager.default.enumerator(at: home.appendingPathComponent(".codex/sessions"),
                                                       includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
            while let file = files?.nextObject() as? URL {
                guard file.lastPathComponent.hasPrefix("rollout-"), file.pathExtension == "jsonl",
                      let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      modified > since else { continue }
                let head = head(file, modified) { Self.codex(file, modified) }
                if let thread = head.thread { threads.append((thread, head, file)) }
            }
            let titles = CodexManager.stateNames(of: threads.map(\.id), in: home.appendingPathComponent(".codex/state_5.sqlite"))
            found += threads.map {
                Entry(agent: .codex, conversation: $0.id, title: titles[$0.id], folder: $0.head.folder ?? "", file: $0.file, inApp: $0.head.inApp)
            }
        }
        return found
    }

    private static func claude(_ file: URL, _ modified: Date) -> Head {
        var head = Head(modified: modified, title: ClaudeCodeManager.latestTitle(in: file, limit: endBytes),
                        folder: ClaudeCodeManager.extractCwd(from: file))
        if let handle = try? FileHandle(forReadingFrom: file) {
            defer { try? handle.close() }
            let marker = Data(#""entrypoint":""#.utf8)
            let raw: String? = handle.lastLine(limit: endBytes) { line in
                guard line.range(of: marker) != nil else { return nil }
                return (try? JSONSerialization.jsonObject(with: line) as? [String: Any])?["entrypoint"] as? String
            }
            let entrypoint = raw.map { ClaudeEntrypoint(raw: $0, cwd: head.folder) }
            head.inApp = entrypoint == .desktop
            head.isHeadless = entrypoint == .sdk
        }
        return head
    }

    private static func codex(_ file: URL, _ modified: Date) -> Head {
        guard let session = CodexManager.parseSessionFromFile(file) else { return Head(modified: modified) }
        return Head(modified: modified, folder: session.cwd, thread: session.id,
                    inApp: SessionAppDestination.codex(originator: session.originator, source: session.source) == .codex)
    }

    /// 끝난 대화를 이어 갈 폴더. 이 Mac 의 폴더라고 확인되지 않으면 nil: SSH 호스트의 Codex 기록은 여기 복사돼 있어도 폴더는
    /// 그 호스트의 것이다.
    static func resumeFolder(_ transcript: URL) -> String? {
        guard CodexSession.remoteHost(of: transcript) == nil, let folder = ClaudeCodeManager.extractCwd(from: transcript),
              folder.hasPrefix("/") else { return nil }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder) && isFolder.boolValue ? folder : nil
    }
}
