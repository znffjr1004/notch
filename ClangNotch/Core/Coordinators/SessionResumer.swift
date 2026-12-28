import AppKit
import SwiftUI

/// 기록에서 고른 세션으로 돌아간다: 열려 있으면 그 탭이나 앱, 끝났으면 새 터미널에서 이어 간다. 폴더가 이 Mac 에 없으면(SSH)
/// 이어 가는 명령을 복사한다.
@MainActor
final class SessionResumer: ObservableObject {
    struct Note: Equatable {
        let session: String
        let text: String
        let symbol: String
    }

    /// 마지막 클릭이 한 일, 잠깐.
    @Published private(set) var note: Note?
    private var opening: Set<String> = []

    /// `onLeave`: 앱이나 터미널이 앞으로 나왔다.
    func resume(_ session: String, _ place: ResumePlace, onLeave: @escaping () -> Void) {
        // 터미널이 열리는 동안의 두 번째 클릭은 하나를 더 연다.
        guard !DemoMode.isActive, let command = SessionCommand.resume(place.agent, conversation: place.conversation),
              opening.insert(session).inserted else { return }
        let waiting = Note(session: session, text: L("여는 중", "Opening"), symbol: "terminal")
        withAnimation(.easeOut(duration: 0.15)) { note = waiting }
        Task {
            var shown = waiting
            if await open(place, command) {
                onLeave()
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command.line, forType: .string)
                shown = Note(session: session, text: L("재개 명령 복사됨", "Resume command copied"), symbol: "doc.on.doc.fill")
                withAnimation(.easeOut(duration: 0.15)) { note = shown }
            }
            try? await Task.sleep(for: .seconds(1.5))
            opening.remove(session)
            if note == shown { withAnimation(.easeOut(duration: 0.2)) { note = nil } }
        }
    }

    private func open(_ place: ResumePlace, _ command: SessionCommand) async -> Bool {
        await place.open(.init(
            inApp: { [self] in
                guard let link = appLink(place) else { return false }
                SessionAppLauncher.open(place.agent == .claude ? .claude : .codex, at: link)
                return true
            },
            folder: { transcript in await Task.detached(priority: .userInitiated) { SessionArchive.resumeFolder(transcript) }.value },
            held: { folder in
                switch place.agent {
                case .claude: return await ClaudeCodeManager.shared.openHeld(conversation: place.conversation, folder: folder)
                case .codex:
                    guard let transcript = place.transcript else { return false }
                    let terminal = await Task.detached(priority: .userInitiated) {
                        SessionAppResolver.codexTerminal(file: transcript, sessionId: place.conversation, cwd: folder)
                    }.value
                    guard let terminal else { return false }
                    SessionAppLauncher.open(.terminal, in: terminal)
                    return true
                }
            },
            newTerminal: { folder in
                let app = BackgroundSessionApp(rawValue: AppSettings.shared.backgroundSessionApp) ?? .orca
                return await SessionAppLauncher.resume(command, folder: folder, in: app)
            }))
    }

    private func appLink(_ place: ResumePlace) -> URL? {
        switch place.agent {
        case .claude: SessionAppResolver.claudeDesktopSession(conversationId: place.conversation).flatMap { SessionAppLauncher.claudeLink(session: $0) }
        case .codex: SessionAppLauncher.codexLink(thread: place.conversation)
        }
    }
}
