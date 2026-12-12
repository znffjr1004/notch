#!/usr/bin/env python3
"""볼륨 탭 줄 막대의 계산(`VolumeRowMath`)을 실제 소스에서 잘라 와 검사한다.

막대 위치 → 게인, 스피커 누름 판정, 스피커 누름의 음소거·되돌리기. 뷰(`AppVolumeRow`)는 SwiftUI 라 따로
컴파일하지 않고, 계산만 Foundation 으로 컴파일한다.
"""
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
source = (root / "ClangNotch/Views/AudioMixer/AudioMixerView.swift").read_text()
start = source.index("enum VolumeRowMath {")
math = source[start:source.index("\n}\n", start) + 3]

checks = r'''
func expect(_ ok: Bool, _ message: String) {
    if !ok { print("FAIL: " + message); exit(1) }
}
func same(_ a: (gain: Float, before: Float?), _ b: (gain: Float, before: Float?)) -> Bool {
    abs(a.gain - b.gain) < 0.0001 && a.before == b.before
}

expect(VolumeRowMath.gain(atX: 3, width: 206) == 0, "x=3 → 0")
expect(abs(VolumeRowMath.gain(atX: 103, width: 206) - 0.5) < 0.0001, "x=103 → 0.5")
expect(VolumeRowMath.gain(atX: 300, width: 206) == 1, "x past the end → 1")
expect(VolumeRowMath.gain(atX: -10, width: 206) == 0, "x before the start → 0")

expect(VolumeRowMath.pressesSpeaker(startX: 20, movedX: 0), "press on the speaker")
expect(!VolumeRowMath.pressesSpeaker(startX: 20, movedX: 5), "drag from the speaker slides")
expect(!VolumeRowMath.pressesSpeaker(startX: 40, movedX: 0), "press past the speaker sets the level")
expect(VolumeRowMath.pressesSpeaker(startX: 33.9, movedX: -3.9), "edge of the speaker, small jitter")

expect(same(VolumeRowMath.muteToggled(gain: 0.6, before: nil), (0, 0.6)), "60% mutes and remembers 60%")
expect(same(VolumeRowMath.muteToggled(gain: 0, before: 0.6), (0.6, nil)), "muted comes back to 60%")
expect(same(VolumeRowMath.muteToggled(gain: 0, before: nil), (1, nil)), "0 with nothing remembered → 100%")
expect(same(VolumeRowMath.muteToggled(gain: 0.005, before: nil), (1, nil)), "under 1% counts as muted")

print("PASS: volume row math")
'''

with tempfile.TemporaryDirectory() as work:
    path = Path(work) / "main.swift"
    path.write_text("import Foundation\n\n" + math + checks)
    binary = Path(work) / "check"
    subprocess.run(["xcrun", "swiftc", str(path), "-o", str(binary)], check=True)
    result = subprocess.run([str(binary)], capture_output=True, text=True)
    print(result.stdout, end="")
    raise SystemExit(result.returncode)
