"""ClaudeCodeManager 의 스캔 목록(업스트림 227b1dd·a416cc5)을 소스에서 잘라 임시 폴더로 돌린다.

1. projectFolders/transcripts: 폴더와 폴더 링크만, `agent-` 와 `.jsonl` 아닌 것은 빼고, 새 파일부터, 날짜는 목록과 같이.
2. scanInBackground: 백그라운드 목록을 읽는 사이 다른 스캔이 돌면 그 목록은 버린다.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift').read_text()

def cut(head, end='\n    }\n'):
    start = source.index(head)
    return source[start:source.index(end, start) + len(end)]

listing = cut('    /// 프로젝트 폴더와 그 transcript.\n    struct ProjectFolder') + cut('    nonisolated static func projectFolders(') \
    + cut('    /// 스캔에 필요한 두 날짜를 가진 transcript.\n    struct Transcript') + cut('    nonisolated private static func transcripts(')
background = cut('    private func scanInBackground()')
cwd_cache = cut('    private func cachedCwd(') + cut('    nonisolated static func extractCwd(')
# 스캔은 캐시가 준 cwd 를 세션에 단다(그래야 행 묶기·워크트리 이름이 디렉터리 이름 디코딩이 아니라 실제 경로를 쓴다).
if 'if let cwd = cachedCwd(of: jsonlFile, modified: modified) { session.cwd = cwd }' not in source:
    print('FAIL: the scan puts the cached cwd on the session'); sys.exit(1)
# 가짜 scanForSessions 는 스스로 세대를 올린다: 진짜도 모든 스캔(감시자·훅의 것 포함)에서 먼저 올리는지 소스로 본다.
scan_head = source[source.index('    func scanForSessions(listing: [ProjectFolder]? = nil) {'):]
if not scan_head.split('\n', 2)[1].strip() == 'scanGeneration += 1':
    print('FAIL: every scan bumps scanGeneration first'); sys.exit(1)

listing_swift = '''import Foundation
@MainActor final class ClaudeCodeManager {
''' + listing + '''}
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); exit(1) } }
@main struct Main {
    static func main() throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: CommandLine.arguments[1])
        let projects = base.appendingPathComponent("projects")
        let real = projects.appendingPathComponent("-Users-a-real")
        let elsewhere = base.appendingPathComponent("elsewhere")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: projects.appendingPathComponent("-Users-a-linked"), withDestinationURL: elsewhere)
        try fm.createSymbolicLink(at: projects.appendingPathComponent("dangling"), withDestinationURL: base.appendingPathComponent("missing"))
        fm.createFile(atPath: projects.appendingPathComponent("stray.jsonl").path, contents: Data())
        let now = Date()
        for (name, age) in [("old.jsonl", 600.0), ("new.jsonl", 10.0), ("agent-x.jsonl", 1.0), ("notes.txt", 1.0), (".jsonl", 1.0)] {
            let url = real.appendingPathComponent(name)
            fm.createFile(atPath: url.path, contents: Data("{}\\n".utf8))
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        fm.createFile(atPath: elsewhere.appendingPathComponent("linked.jsonl").path, contents: Data())

        let folders = ClaudeCodeManager.projectFolders(in: projects)
        let names = Set(folders.map(\\.dir.lastPathComponent))
        check(names == ["-Users-a-real", "-Users-a-linked"], "folders and links to folders only, got \\(names)")
        let realFolder = folders.first { $0.dir.lastPathComponent == "-Users-a-real" }!
        check(realFolder.transcripts.map(\\.id) == ["new", "old"], "transcripts newest first, agent- and non-jsonl left out, got \\(realFolder.transcripts.map(\\.id))")
        check(abs(realFolder.transcripts[1].modified.timeIntervalSince(now.addingTimeInterval(-600))) < 1, "modification date read with the listing")
        check(realFolder.transcripts[0].born > .distantPast, "creation date read with the listing")
        check(ClaudeCodeManager.projectFolders(in: base.appendingPathComponent("none")).isEmpty, "a missing projects folder lists nothing")
        print("PASS: scan listing (folders and folder links only, transcripts newest first without agent- files, dates read with the listing)")
    }
}
'''

background_swift = '''import Foundation
struct ProjectFolder: Sendable { let name: String }
/// 가짜 목록: `hold` 하면 `release` 까지 기다린다.
enum Gate {
    static let lock = NSLock()
    nonisolated(unsafe) static var entered = false
    nonisolated(unsafe) static var gate: DispatchSemaphore?
}
@MainActor final class Manager {
    var scanGeneration = 0
    var projectsDir: URL { URL(fileURLWithPath: "/nonexistent") }
    var applied: [[ProjectFolder]?] = []
    func scanForSessions(listing: [ProjectFolder]? = nil) {
        scanGeneration += 1
        applied.append(listing)
    }
    nonisolated static func projectFolders(in dir: URL) -> [ProjectFolder] {
        let gate = Gate.lock.withLock { Gate.entered = true; return Gate.gate }
        gate?.wait()
        return [ProjectFolder(name: "listed")]
    }
''' + background.replace('private func', 'func', 1) + '''}
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); exit(1) } }
@MainActor func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<300 { if condition() { return true }; try? await Task.sleep(nanoseconds: 10_000_000) }
    return condition()
}
@main struct Main {
    @MainActor static func main() async {
        let m = Manager()
        await m.scanInBackground()
        check(m.applied.count == 1 && m.applied[0]?.map(\\.name) == ["listed"], "a quiet background listing is applied")

        // 목록을 읽는 사이 폴더 감시자의 스캔이 돌았다: 그 목록은 버린다.
        Gate.lock.withLock { Gate.entered = false; Gate.gate = DispatchSemaphore(value: 0) }
        let task = Task { await m.scanInBackground() }
        let entered = await eventually { Gate.lock.withLock { Gate.entered } }
        check(entered, "the background listing started")
        m.scanForSessions()
        Gate.lock.withLock { Gate.gate }?.signal()
        await task.value
        check(m.applied.count == 2 && m.applied[1] == nil, "the stale background listing is dropped, got \\(m.applied.count) scans")
        print("PASS: background scan listing is dropped when another scan ran meanwhile")
    }
}
'''

# 읽기 횟수는 extractCwd 의 첫 줄에 카운터를 끼워 센다. 첫 줄이 바뀌어 못 끼우면 "다시 안 읽는다" 단언이 공허해지니 멈춘다.
read_line = 'guard let handle = try? FileHandle(forReadingFrom: jsonlFile)'
if cwd_cache.count(read_line) != 1:
    print('FAIL: extractCwd no longer opens the file the way the read counter expects'); sys.exit(1)
counted = cwd_cache.replace('private func', 'func').replace(read_line, 'reads += 1\n        ' + read_line)

cwd_swift = '''import Foundation
final class Manager {
    var cwdByFile: [String: String] = [:]
    var cwdMissByFile: [String: Date] = [:]
    nonisolated(unsafe) static var reads = 0
    var reads: Int { Self.reads }
''' + counted + '''}
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); exit(1) } }
@main struct Main {
    static func main() throws {
        let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("cwd.jsonl")
        let m = Manager()
        let first = Date(timeIntervalSinceReferenceDate: 800_000_000)
        try Data("{\\"type\\":\\"summary\\"}\\n".utf8).write(to: file)
        check(m.cachedCwd(of: file, modified: first) == nil && m.reads == 1 && m.cwdMissByFile[file.path] == first, "a head without cwd is a miss, remembered with its date")
        try Data("{\\"type\\":\\"summary\\"}\\n{\\"cwd\\":\\"/Users/a/b_c\\"}\\n".utf8).write(to: file)
        let reads = m.reads
        check(m.cachedCwd(of: file, modified: first) == nil && m.reads == reads, "an unchanged file is not read again after a miss")
        check(m.cachedCwd(of: file, modified: first.addingTimeInterval(5)) == "/Users/a/b_c", "a changed file is read again and its cwd found")
        check(m.cwdByFile[file.path] == "/Users/a/b_c" && m.cwdMissByFile[file.path] == nil, "a hit is cached and the miss forgotten")
        let hits = m.reads
        check(m.cachedCwd(of: file, modified: first.addingTimeInterval(9)) == "/Users/a/b_c" && m.reads == hits, "a cached cwd is not read again")
        print("PASS: transcript cwd (a miss is re-read only once the file changes, a hit is cached)")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='clangnotch-scan-listing-') as folder:
    folder = Path(folder)
    for name, swift in [('listing', listing_swift), ('background', background_swift), ('cwd', cwd_swift)]:
        (folder / f'{name}.swift').write_text(swift)
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', str(folder / f'{name}.swift'),
                        '-o', str(folder / name)], check=True)
    work = folder / 'fixture'
    work.mkdir()
    for name in ['listing', 'background', 'cwd']:
        result = subprocess.run([str(folder / name), str(work)], capture_output=True, text=True, timeout=60)
        print((result.stdout + result.stderr).strip())
        if result.returncode:
            sys.exit(result.returncode)
