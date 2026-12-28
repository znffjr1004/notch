import Foundation

/// 기록의 한 줄이 가리키는 세션과, 누르면 갈 곳을 고르는 순서. 찾고 여는 일은 `SessionResumer` 가 넘긴다.
struct ResumePlace: Equatable {
    let agent: ActivityAgent
    let conversation: String
    /// Claude 나 Codex 앱의 세션.
    let inApp: Bool
    /// SSH 호스트의 세션이면 nil.
    let transcript: URL?

    /// 대화 파일로 찾은 세션이 먼저, 없으면 이 앱이 본 완료. 둘 다 없으면 갈 곳이 없다. 어디서 돌았는지는 완료가 더 잘 안다.
    init?(entry: SessionArchive.Entry?, finish: AgentActivityLog.Finish?) {
        if let entry {
            (agent, conversation, inApp, transcript) = (entry.agent, entry.conversation, finish?.inApp ?? entry.inApp, entry.file)
        } else if let finish {
            (agent, conversation, inApp) = (finish.agent, finish.conversationId ?? finish.sessionId, finish.inApp)
            transcript = finish.transcript.map { URL(fileURLWithPath: $0) }
        } else {
            return nil
        }
    }

    var help: String {
        inApp ? L("앱에서 이어 가기", "Continue in the app")
            : transcript == nil ? L("재개 명령 복사", "Copy the command that resumes it")
            : L("터미널에서 이어 가기", "Continue in the terminal")
    }

    /// 저마다 열었으면 true.
    struct Steps {
        let inApp: @MainActor () -> Bool
        /// 대화를 이어 갈 폴더. 이 Mac 에 없으면 nil.
        let folder: (URL) async -> String?
        /// 대화가 아직 열려 있는 터미널이나 앱.
        let held: @MainActor (_ folder: String) async -> Bool
        let newTerminal: @MainActor (_ folder: String) async -> Bool
    }

    /// 그 앱, 아직 열려 있는 곳, 새 터미널 순서로 연다. 열려 있는 대화를 새 터미널에서 또 열지 않는다. 아무 데도 못 열면 false.
    @MainActor
    func open(_ steps: Steps) async -> Bool {
        if inApp, steps.inApp() { return true }
        guard let transcript, let folder = await steps.folder(transcript) else { return false }
        if await steps.held(folder) { return true }
        return await steps.newTerminal(folder)
    }
}

/// 목록에 없는 Claude 대화를 아직 쥐고 있는 곳.
enum HeldPlace: Equatable {
    /// 붙은 터미널이 없는 백그라운드 작업. 정지했어도 `claude attach` 가 되살린다.
    case job(String)
    case app(URL)
    case terminal(pid: Int)

    /// `pid`: 대화를 쥔 프로세스의 터미널 쪽 pid, 도는 것이 없으면 nil.
    init?(job: String?, appLink: URL?, pid: Int?) {
        if let job { self = .job(job) } else if let pid { self = appLink.map(Self.app) ?? .terminal(pid: pid) } else { return nil }
    }
}
