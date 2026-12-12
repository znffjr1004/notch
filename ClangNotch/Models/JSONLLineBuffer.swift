import Foundation

/// 파일 시스템 이벤트는 JSON이나 UTF-8 문자 중간에서 멈출 수 있다.
/// 전에 보지 않은 바이트만 찾고, 쓴 줄은 한 번에 잘라 낸다: 처음부터 찾고 줄마다 잘라 내면 조각으로 들어오는 긴 줄의
/// 비용이 길이의 제곱이 됐다(업스트림 5d3a122, GitHub #3).
struct JSONLLineBuffer {
    private var pending = Data()
    /// `pending` 앞에서 이미 개행이 없다고 아는 바이트 수.
    private var searched = 0

    mutating func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        var lineStart = 0
        let from = searched
        // memchr 와 String(data:) 는 최적화 없는(Debug) 빌드에서도 빠르다. Swift 바이트 루프는 그렇지 않았다.
        var ends: [Int] = []
        pending.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var at = from
            while at < raw.count, let hit = memchr(base + at, 0x0A, raw.count - at) {
                let index = base.distance(to: UnsafeRawPointer(hit))
                ends.append(index)
                at = index + 1
            }
        }
        for end in ends {
            if end > lineStart, let line = String(data: pending.subdata(in: lineStart..<end), encoding: .utf8) {
                lines.append(line)
            }
            lineStart = end + 1
        }
        if lineStart > 0 { pending = Data(pending.dropFirst(lineStart)) }
        searched = pending.count
        return lines
    }
}

extension FileHandle {
    /// `end`(없으면 파일 끝)까지의 마지막 `maxBytes` 바이트. 앞에서 잘렸을 수 있는 첫 줄은 버린다.
    func tail(maxBytes: UInt64, upTo end: UInt64? = nil) -> Data? {
        let end = end ?? seekToEndOfFile()
        let start = end > maxBytes ? end - maxBytes : 0
        seek(toFileOffset: start)
        guard var data = try? read(upToCount: Int(end - start)) else { return nil }
        if start > 0, let newline = data.firstIndex(of: 0x0A) { data.removeSubrange(...newline) }
        return data
    }

    /// 파일 끝에서부터 완성된 줄을 하나씩 거꾸로 건넨다(빈 줄은 건너뛴다). `body`가 값을 돌려주면 거기서 멈추고 그 값을
    /// 돌려준다. 끝에서 `limit` 바이트 넘게 거슬러 올라가면(청크 단위로) 그만 읽고 nil.
    func lastLine<T>(chunkSize: UInt64 = 256 * 1024, limit: UInt64 = .max, where body: (Data) -> T?) -> T? {
        let end = seekToEndOfFile()
        var position = end
        var head = Data()  // 청크 경계에서 잘린 줄의 앞부분
        while position > 0, end - position < limit {
            let start = position > chunkSize ? position - chunkSize : 0
            seek(toFileOffset: start)
            guard let data = try? read(upToCount: Int(position - start)) else { return nil }
            var block = data + head
            position = start
            head = Data()
            if start > 0 {
                // 청크보다 긴 줄: 시작을 아직 못 봤으니 통째로 다음 청크에 넘긴다.
                guard let newline = block.firstIndex(of: 0x0A) else { head = block; continue }
                head = Data(block[..<newline])
                block = Data(block[newline...])
            }
            for line in block.split(separator: 0x0A).reversed() {
                if let found = body(line) { return found }
            }
        }
        return nil
    }
}
