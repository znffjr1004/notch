import Foundation

/// 셸을 읽지 않는 사람을 위한, 요청이 위험하다는 뚜렷한 신호. 하나라도 있으면 권한 드롭다운에서는
/// 허용할 수 없고 에이전트 자체 프롬프트에서만 된다. 목록은 일부러 짧다: 흔한 수법을 잡을 뿐 전부는
/// 아니며, 일상 명령이 걸려서는 안 된다(업스트림 b6782ea·1042ffb).
enum PermissionRisk: CaseIterable, Equatable {
    case runsDownload, runsEncoded, admin, secrets, wipes, loginConfig
    /// `PermissionText.maxCharacters`를 넘으면 아무것도 훑지 않으므로(메인 스레드에서 32MB 본문) 위험으로
    /// 친다. 이게 없으면 "긴 명령도 펼치지 않고 허용"을 켠 상태에서 위험한 명령을 한도 너머로 부풀려
    /// 위험 잠금까지 통과했다(업스트림 2026-11-21).
    case tooLongToCheck

    /// 드롭다운에 보이는 말: 프로그래머가 아니어도 알아듣는 말로.
    var reason: String {
        switch self {
        case .runsDownload: L("인터넷에서 받은 스크립트를 바로 실행합니다", "Runs a script straight from the internet")
        case .runsEncoded: L("알아볼 수 없게 감춘 명령을 디코드하여 실행합니다", "Decodes a hidden command and runs it")
        case .admin: L("관리자 권한으로 실행합니다", "Runs with administrator rights")
        case .secrets: L("SSH 키나 비밀번호 같은 비밀 정보에 접근합니다", "Touches secrets such as SSH keys or passwords")
        case .wipes: L("홈 폴더나 디스크 전체를 지웁니다", "Deletes the home folder or the whole disk")
        case .loginConfig: L("로그인할 때마다 실행되는 설정을 바꿉니다", "Changes what runs every time you log in")
        case .tooLongToCheck: L("너무 길어서 위험한 부분이 숨어 있는지 확인할 수 없습니다", "Too long to check for anything dangerous hidden in it")
        }
    }

    private static let shell = #"(sudo\s+)?(ba|z|da|k|fi)?sh\b|python3?\b|perl\b|ruby\b|node\b"#
    private static let loginFiles = #"\.(zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|bash_login|profile)\b|Library/LaunchAgents|Library/LaunchDaemons"#

    private var patterns: [String] {
        switch self {
        case .runsDownload:
            [#"\b(curl|wget)\b[^|;&\n]*\|\s*"# + Self.shell,
             #"\$\(\s*(curl|wget)\b"#, #"<\(\s*(curl|wget)\b"#, #"`\s*(curl|wget)\b"#]
        case .runsEncoded:
            [#"base64\s+(-d|-D|--decode)\b[^;&\n]*\|\s*"# + Self.shell,
             #"\beval\b[^\n]*base64\s+(-d|-D|--decode)"#]
        case .admin:
            [#"(^|[\s;&|(`])sudo\s"#]
        case .secrets:
            [#"(^|[\s'"=/~])\.ssh(/|\b)"#, #"\bid_(rsa|ed25519|ecdsa|dsa)\b"#,
             #"\bsecurity\s+(find|dump|export)-"#,
             #"(^|[\s'"/])\.env(\.(local|production|development))?($|[\s'";|&)])"#,
             #"\.aws/credentials|\.gnupg\b|\.netrc\b"#]
        case .wipes:
            [#"\brm\s+(-[a-zA-Z]+\s+)*-[a-zA-Z]*[rR][a-zA-Z]*\s+(-[a-zA-Z]+\s+)*(["']?(~|\$HOME|\$\{HOME\})["']?/?\*?|/\*?)(\s|$|;|&)"#]
        case .loginConfig:
            [#"(>>?|\btee\b(\s+-a)?|\bcp\b[^\n]*|\bmv\b[^\n]*|\bsed\s+-i[^\n]*)\s*\S*("# + Self.loginFiles + ")"]
        case .tooLongToCheck:
            []
        }
    }

    /// 드롭다운이 보여 주는 것(명령, 경로, MCP 도구 입력)에서 찾은 신호.
    static func found(in text: String, toolName: String) -> [PermissionRisk] {
        guard text.utf8.count <= PermissionText.maxCharacters else { return [.tooLongToCheck] }
        let range = NSRange(text.startIndex..., in: text)
        func matches(_ pattern: String) -> Bool {
            (try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]))?
                .firstMatch(in: text, range: range) != nil
        }
        // 파일 도구가 로그인 파일 경로에 쓰는 것은 리다이렉트가 없어도 친다.
        let writesFile = ["Write", "Edit", "MultiEdit", "NotebookEdit", "apply_patch"].contains(toolName)
        return allCases.filter { risk in
            if risk == .loginConfig, writesFile, matches(loginFiles) { return true }
            return risk.patterns.contains(where: matches)
        }
    }
}
