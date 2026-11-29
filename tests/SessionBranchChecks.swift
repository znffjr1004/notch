import Foundation

@main
struct SessionBranchChecks {
    static func main() {
        precondition(repositoryPath("/u/p/notch-app/.claude/worktrees/x") == "/u/p/notch-app", "A worktree sits with its repository")
        precondition(repositoryPath("/u/p/notch-app/.claude/worktrees/x/sub") == "/u/p/notch-app", "So does a folder inside it")
        precondition(repositoryPath("/u/p/app/.worktrees/y") == "/u/p/app", "The plain .worktrees layout too")
        precondition(repositoryPath("/u/p/notch-app") == "/u/p/notch-app" && repositoryPath("") == "", "Any other path stays")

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
