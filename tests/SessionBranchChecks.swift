import Foundation

@main
struct SessionBranchChecks {
    static func main() {
        precondition(repositoryPath("/u/p/notch-app/.claude/worktrees/x") == "/u/p/notch-app", "A worktree sits with its repository")
        precondition(repositoryPath("/u/p/notch-app/.claude/worktrees/x/sub") == "/u/p/notch-app", "So does a folder inside it")
        precondition(repositoryPath("/u/p/app/.worktrees/y") == "/u/p/app", "The plain .worktrees layout too")
        precondition(repositoryPath("/u/p/notch-app") == "/u/p/notch-app" && repositoryPath("") == "", "A path in no repository stays")

        // 디스크상: 저장소, 그 옆의 워크트리, 상대 포인터로 그 안에 있는 워크트리, 저장소가 다른 Mac에
        // 있는 것, 어떤 저장소에도 속하지 않은 폴더.
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("session-branch-\(UUID().uuidString)").standardizedFileURL
        defer { try? fm.removeItem(at: base) }
        func folder(_ name: String) -> String {
            let url = base.appendingPathComponent(name)
            try! fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url.path
        }
        let main = folder("app"), sub = folder("app/core/src")
        _ = folder("app/.git/worktrees/app-APTS-1")
        let beside = folder("app-APTS-1"), relative = folder("app-rel"), stale = folder("app-old"), plain = folder("loose")
        try! "gitdir: \(main)/.git/worktrees/app-APTS-1\n".write(toFile: beside + "/.git", atomically: true, encoding: .utf8)
        try! "gitdir: ../app/.git/worktrees/app-rel\n".write(toFile: relative + "/.git", atomically: true, encoding: .utf8)
        try! "gitdir: /Users/someone-else/app/.git/worktrees/app-old\n".write(toFile: stale + "/.git", atomically: true, encoding: .utf8)
        precondition(repositoryPath(main) == main, "repositoryPath_mainCheckout_isItself")
        precondition(repositoryPath(sub) == main, "repositoryPath_folderInside_isItsRepository")
        precondition(repositoryPath(beside) == main, "repositoryPath_worktreeBeside_joinsItsRepository")
        precondition(repositoryPath(relative) == main, "repositoryPath_relativePointer_joinsItsRepository")
        precondition(repositoryPath(stale) == stale, "repositoryPath_repositoryMissing_keepsWorktree")
        precondition(repositoryPath(plain) == plain, "repositoryPath_noRepository_unchanged")
        precondition(repositoryPath(beside) == main && repositoryPath(plain) == plain, "repositoryPath_cachedLookup_sameAnswer")
        let module = folder("app/vendor/lib"), odd = folder("odd")
        try! "gitdir: ../../.git/modules/lib\n".write(toFile: module + "/.git", atomically: true, encoding: .utf8)
        try! "/x/.git/worktrees/y\ngitdir: nowhere\n".write(toFile: odd + "/.git", atomically: true, encoding: .utf8)
        precondition(repositoryPath(module) == module, "repositoryPath_otherGitfile_isThatFolder")
        precondition(repositoryPath(odd) == odd, "repositoryPath_markerBeforeGitdir_doesNotTrap")

        let sections = sectionedByFolder(["a@x", "b@y", "c@x"]) { String($0.split(separator: "@")[1]) }
        precondition(sections.map(\.folder) == ["x", "y"] && sections.map(\.rows) == [["a@x", "c@x"], ["b@y"]],
                     "sectioned_lateRow_joinsItsFolder")
        precondition(sectionedByFolder([String]()) { $0 }.isEmpty, "sectioned_noRows_empty")

        // 볼 세션: 작업 중이거나 확인 필요.
        let wanted = { (row: String) in row == "작업 중" || row == "확인 필요" }
        precondition(projectExpanded(["확인함", "작업 중"], toggled: nil, wantsLook: wanted), "projectExpanded_workingRow_expanded")
        precondition(projectExpanded(["확인함", "확인 필요"], toggled: nil, wantsLook: wanted), "projectExpanded_needsCheckRow_expanded")
        precondition(!projectExpanded(["확인함", "확인함"], toggled: nil, wantsLook: wanted), "projectExpanded_noWantedRow_collapsed")
        precondition(!projectExpanded(["확인 필요"], toggled: false, wantsLook: wanted), "projectExpanded_toggledClosed_overridesDefault")
        precondition(projectExpanded(["확인함"], toggled: true, wantsLook: wanted), "projectExpanded_toggledOpen_overridesDefault")

        precondition(worktreeName("/r/app/.claude/worktrees/x/sub") == "x", "The worktree's own folder")
        precondition(worktreeName("/r/app/.worktrees/APTS-9") == "APTS-9", "Under .worktrees too")
        precondition(worktreeName("/r/app") == nil, "Not in a worktree")

        precondition(jiraKey(inBranch: "feature/_APTS-1190/APTS-1234") == "APTS-1234", "The ticket, not its parent")
        precondition(jiraKey(inBranch: "feature/APTS-1-a/APTS-2-b") == "APTS-2", "The last key")
        precondition(jiraKey(inBranch: "fix/APTS-77-login") == "APTS-77", "A key with words after it")
        precondition(jiraKey(inBranch: "main") == nil && jiraKey(inBranch: "feature/abc-123") == nil, "No key")
        precondition(jiraKey(inBranch: "fix/UTF-8-bug") == "UTF-8", "An all-caps word with a number reads as a key (accepted)")

        precondition(gitBranchName("") == nil && gitBranchName("HEAD") == nil && gitBranchName(nil) == nil, "Nothing to show")
        precondition(gitBranchName("feature/x") == "feature/x", "A branch")
        print("SessionBranchChecks: all passed")
    }
}
