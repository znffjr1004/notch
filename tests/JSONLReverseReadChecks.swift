import Foundation

@main
struct JSONLReverseReadChecks {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("jsonl-reverse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func lines(_ text: String, chunkSize: UInt64 = 4, limit: UInt64 = .max) -> [String] {
            let file = folder.appendingPathComponent(UUID().uuidString)
            try! Data(text.utf8).write(to: file)
            let handle = try! FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var seen: [String] = []
            let stop: Bool? = handle.lastLine(chunkSize: chunkSize, limit: limit) { line in
                seen.append(String(decoding: line, as: UTF8.self))
                return nil
            }
            precondition(stop == nil, "lastLine_neverFound_nil")
            return seen
        }

        // 4바이트 청크라 거의 모든 줄이 청크 경계에 걸린다: 줄은 잘리지 않고 통째로, 새것부터 온다.
        precondition(lines("첫째\nsecond line\n셋\n") == ["셋", "second line", "첫째"], "lastLine_linesAcrossChunks_wholeNewestFirst")
        precondition(lines("a\nb", chunkSize: 1) == ["b", "a"], "lastLine_noTrailingNewline_lastLineCounts")
        precondition(lines("a\n\n\nb\n") == ["b", "a"], "lastLine_emptyLines_skipped")
        precondition(lines("") == [], "lastLine_emptyFile_nothing")
        precondition(lines("only") == ["only"], "lastLine_singleLine_visited")
        precondition(lines(String(repeating: "긴", count: 40) + "\nb\n", chunkSize: 4) == ["b", String(repeating: "긴", count: 40)],
                     "lastLine_lineLongerThanChunk_whole")
        // `limit` 바이트를 넘게 읽으면 멈춘다: 시작을 아직 못 본 줄(new1)도, 그 앞의 줄도 건네지 않는다.
        precondition(lines("old\nnew1\nnew2\n", chunkSize: 5) == ["new2", "new1", "old"], "lastLine_noLimit_readsAll")
        precondition(lines("old\nnew1\nnew2\n", chunkSize: 5, limit: 10) == ["new2"], "lastLine_limit_stopsReading")

        // 값을 돌려주면 거기서 멈춘다.
        let file = folder.appendingPathComponent("stop")
        try Data("x1\nhit\nx2\n".utf8).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var visited = 0
        let found = handle.lastLine(chunkSize: 3) { line -> String? in
            visited += 1
            return line == Data("hit".utf8) ? "found" : nil
        }
        precondition(found == "found" && visited == 2, "lastLine_bodyReturnsValue_stopsThere")

        // 끝부분: 앞에서 잘렸을 수 있는 첫 줄은 버리고, `upTo` 뒤는 읽지 않는다.
        func tail(_ text: String, maxBytes: UInt64, upTo end: UInt64? = nil) -> String? {
            let file = folder.appendingPathComponent(UUID().uuidString)
            try! Data(text.utf8).write(to: file)
            let handle = try! FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            return handle.tail(maxBytes: maxBytes, upTo: end).map { String(decoding: $0, as: UTF8.self) }
        }
        precondition(tail("aaaa\nbb\ncc\n", maxBytes: 100) == "aaaa\nbb\ncc\n", "tail_smallFile_whole")
        precondition(tail("aaaa\nbb\ncc\n", maxBytes: 8) == "bb\ncc\n", "tail_cutInsideLine_dropsPartialLine")
        precondition(tail("aaaa\nbb\ncc\n", maxBytes: 100, upTo: 8) == "aaaa\nbb\n", "tail_upTo_stopsThere")
        precondition(tail("aaaa\nbb\ncc\n", maxBytes: 5, upTo: 8) == "bb\n", "tail_upToWithCut_dropsPartialLine")
        precondition(tail("aaaaaaaa", maxBytes: 3) == "aaa", "tail_noNewlineAfterCut_keepsWhatItRead")
        print("JSONLReverseReadChecks: all passed")
    }
}
