import Foundation

/// 파일 시스템 이벤트는 JSON이나 UTF-8 문자 중간에서 멈출 수 있다.
struct JSONLLineBuffer {
    private var pending = Data()

    mutating func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            if let line = String(data: pending[..<newline], encoding: .utf8), !line.isEmpty {
                lines.append(line)
            }
            pending.removeSubrange(...newline)
        }
        return lines
    }
}
