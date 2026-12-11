import Foundation

/// 권한 드롭다운이 요청에서 보여 주는 것. 다 보이지 않는 것은 전체 보기로 열어 끝까지 읽어야 허용이
/// 되고, 아무것도 그리지 않는 글자는 코드 번호로 적는다. 그래서 실제로 돌아갈 것이 빈 줄, 잘린 가운데,
/// 보이지 않는 글자 뒤에 숨지 못한다(업스트림 b6782ea).
struct PermissionText: Equatable {
    static let wholeLines = 3
    static let wholeCharacters = 180
    static let previewLines = 2
    static let lineCut = 70
    /// 이걸 넘으면 노치는 에이전트 자체 프롬프트만 권한다. 전부 그리면 노치가 멈춘다.
    static let maxCharacters = 20_000

    /// 앞뒤 공백을 다듬고 보이지 않는 글자를 `⟨U+XXXX⟩`로 바꾼 본문(너무 길면 앞부분만).
    let full: String
    /// 그 줄들. 연달은 빈 줄은 `⟨빈 줄 N개⟩` 하나로 접는다.
    let lines: [String]
    let isTooLong: Bool

    init(_ raw: String) {
        isTooLong = raw.utf8.count > Self.maxCharacters
        full = Self.visible(isTooLong ? String(raw.prefix(2_000)) : raw).trimmingCharacters(in: .whitespacesAndNewlines)
        lines = Self.foldingBlankRuns(full.components(separatedBy: "\n"))
    }

    /// 드롭다운에 그대로 들어간다. 줄 제한 없이 보여 주므로 줄바꿈이 아무것도 숨기지 않는다.
    var isWhole: Bool { !isTooLong && lines.count <= Self.wholeLines && full.count <= Self.wholeCharacters }

    /// 다 들어가지 않는 것의 앞 줄들. 레이아웃이 아니라 여기서 자른다.
    var preview: [String] {
        lines.prefix(Self.previewLines).map { $0.count > Self.lineCut ? $0.prefix(Self.lineCut) + "…" : $0 }
    }

    /// 제어 문자(줄바꿈·탭 제외), 서식 문자(폭 없는 문자, 방향 바꾸기), 줄·문단 구분자, 기본 무시
    /// 문자(한글 채움 문자, 변형 선택자), 빈 점자 패턴을 보이게 바꾼다.
    static func visible(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let hidden: Bool
            switch scalar.properties.generalCategory {
            case .control: hidden = scalar != "\n" && scalar != "\t"
            case .format, .lineSeparator, .paragraphSeparator: hidden = true
            default: hidden = scalar.properties.isDefaultIgnorableCodePoint || scalar == "\u{2800}"
            }
            if hidden {
                out.append(contentsOf: String(format: "⟨U+%04X⟩", scalar.value).unicodeScalars)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    private static func foldingBlankRuns(_ lines: [String]) -> [String] {
        var out: [String] = []
        var blanks = 0
        func flush() {
            if blanks == 1 { out.append("") }
            if blanks > 1 { out.append(L("⟨빈 줄 \(blanks)개⟩", "⟨\(blanks) blank lines⟩")) }
            blanks = 0
        }
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                blanks += 1
            } else {
                flush()
                out.append(line)
            }
        }
        flush()
        return out
    }
}
