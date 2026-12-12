#!/usr/bin/env python3
"""The volume tab's audio watchers come off when it is turned off (upstream 0c272e8): the real start / stop / callback
cut out of SoftwareVolume, run against CoreAudio. A silent file played at volume 0 changes the audio process list.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import wave

root = Path(__file__).resolve().parents[1]
volume = (root / "ClangNotch/Core/AudioTap/SoftwareVolume.swift").read_text()


def fail(message):
    print("FAIL: " + message)
    sys.exit(1)


def method(source, head):
    start = source.index(head)
    end = source.index("\n    }\n", start) + len("\n    }\n")
    return source[start:end].replace("private func", "func", 1)


def static(source, head, end_marker):
    start = source.index(head)
    return source[start:source.index(end_marker, start) + len(end_marker)]


callback = static(volume, "    private static let devicesChanged", "\n    }\n") if "devicesChanged" in volume else ""
addresses = static(volume, "    private static var defaultOutputAddress", "kAudioObjectPropertyElementMain)\n") \
    + static(volume, "    private static var processListAddress", "kAudioObjectPropertyElementMain)\n")
code = f'''import CoreAudio
import Foundation
@MainActor
final class SoftwareVolume {{
    static let shared = SoftwareVolume()
    var running = false
    var applied = 0
{volume[volume.index("    private var deviceListener"):volume.index(chr(10), volume.index("    private var deviceListener"))] if "private var deviceListener" in volume else ""}
{callback}
{addresses}
    func startKeyTap() {{}}
    func stopKeyTap() {{}}
    func apply() {{ applied += 1 }}
{method(volume, "    func start() {")}
{method(volume, "    func stop() {")}
}}
@MainActor func playSilence(_ file: String) {{
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    p.arguments = [file, "-v", "0"]
    try? p.run()
    RunLoop.main.run(until: Date().addingTimeInterval(2.5))
}}
@main struct Main {{
    @MainActor static func main() {{
        let silence = CommandLine.arguments[1]
        let v = SoftwareVolume.shared
        v.start(); v.stop(); v.start(); v.stop()
        v.applied = 0
        playSilence(silence)
        if v.applied != 0 {{ print("turned off twice, the watchers still called apply \\(v.applied) times"); exit(1) }}
        v.start()
        v.applied = 0
        playSilence(silence)
        let live = v.applied
        v.stop()
        if live < 1 {{ print("while on, an audio change didn't reach apply"); exit(1) }}
    }}
}}
'''
with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    with wave.open(str(tmp / "silent.wav"), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(8000); w.writeframes(b"\x00\x00" * 4000)
    (tmp / "main.swift").write_text(code)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", str(tmp / "main.swift"),
                    "-o", str(tmp / "checks")], check=True)
    result = subprocess.run([str(tmp / "checks"), str(tmp / "silent.wav")], capture_output=True, text=True)
    if result.returncode != 0:
        fail("audio watchers: " + result.stdout.strip())

start = method(volume, "    func start() {")
for kind in ("&address", "&processes"):
    if f"AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), {kind}, Self.devicesChanged, nil)" not in start:
        fail(f"SoftwareVolume.start watches {kind[1:]} with the static callback")
stop = method(volume, "    func stop() {")
for kind in ("&address", "&processes"):
    if f"AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), {kind}, Self.devicesChanged, nil)" not in stop:
        fail(f"SoftwareVolume.stop removes the {kind[1:]} watcher it added")

leftovers = subprocess.run(["grep", "-rln", "AudioObjectRemovePropertyListenerBlock", str(root / "ClangNotch")],
                           capture_output=True, text=True).stdout.strip()
if leftovers:
    fail("AudioObjectRemovePropertyListenerBlock never matches a Swift closure; use a static listener proc: " + leftovers)
print("PASS: audio watchers (off means off, on still hears changes)")
