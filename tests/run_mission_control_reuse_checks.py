#!/usr/bin/env python3
"""Mission Control 확인(`MissionControlDetector.isActive`)이 0.25초 안의 재질문에는 창 목록을 다시 읽지 않는다.

원문의 `isActive`·`reuseFor`·`lastRead` 를 잘라 컴파일하고, `readWindowList()` 는 읽은 횟수를 세는 스텁으로 둔다.
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
source = (root / "ClangNotch/Window/MissionControlDetector.swift").read_text()

start = source.index("    @MainActor static func isActive() -> Bool {")
end = source.index("    private static func readWindowList() -> Bool {")
cut = source[start:end]

main = '''
import Foundation

nonisolated(unsafe) var reads = 0
nonisolated(unsafe) var answer = false

enum MissionControlDetector {
''' + cut + '''
    private static func readWindowList() -> Bool { reads += 1; return answer }
}

func expect(_ ok: Bool, _ message: String) {
    if !ok { print("FAIL: mission control read reuse: " + message); exit(1) }
}

@main struct Checks {
    @MainActor static func main() {
        expect(MissionControlDetector.isActive() == false && reads == 1, "the first call reads the window list")
        answer = true
        expect(MissionControlDetector.isActive() == false && reads == 1, "two calls in a row read once")
        Thread.sleep(forTimeInterval: 0.3)
        expect(MissionControlDetector.isActive() == true && reads == 2, "a call 0.3 s later reads again and sees the change")
        print("ok")
    }
}
'''

with tempfile.TemporaryDirectory() as folder:
    tmp = Path(folder)
    (tmp / "main.swift").write_text(main)
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', str(tmp / 'main.swift'),
                            '-o', str(tmp / 'mc')], capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stderr[-3000:])
        print("FAIL: mission control fixture does not compile")
        sys.exit(1)
    result = subprocess.run([str(tmp / 'mc')], capture_output=True, text=True, timeout=30)
    if result.returncode != 0 or result.stdout.strip() != "ok":
        print((result.stdout + result.stderr).strip())
        sys.exit(1)
print("PASS: mission control read reuse (0.25 s)")
