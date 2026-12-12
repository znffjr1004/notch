#!/usr/bin/env python3
"""Run the real decision cut out of CodexManager: after an answer sent from the notch, does the Codex app come to the
front. Upstream 3e61744.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
codex = (root / "ClangNotch/Core/Codex/CodexManager.swift").read_text()
ipc = (root / "ClangNotch/Core/Codex/CodexAppIPC.swift").read_text()

start = codex.index("    nonisolated static func opensApp(")
decision = codex[start:codex.index("\n    }\n", start) + len("\n    }\n")]
start = ipc.index("    enum Outcome {")
outcome = ipc[start:ipc.index("\n    }\n", start) + len("\n    }\n")]

code = f'''enum CodexAppIPC {{
{outcome}}}
enum CodexManager {{
{decision}}}
@main struct Main {{
    static func main() {{
        let cases: [(CodexAppIPC.Outcome, Bool, Bool, String)] = [
            (.accepted, true, false, "the app took the answer"),
            (.refused, false, true, "the app refused: answer it there"),
            (.unknown, false, false, "no reply but the question went away: it arrived"),
            (.unknown, true, true, "no reply and the question still waits after 15 s"),
        ]
        for (outcome, waiting, opens, name) in cases where CodexManager.opensApp(after: outcome, questionStillWaiting: waiting) != opens {{
            print(name)
            exit(1)
        }}
    }}
}}
'''
with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    (tmp / "main.swift").write_text("import Foundation\n" + code)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", str(tmp / "main.swift"),
                    "-o", str(tmp / "checks")], check=True)
    result = subprocess.run([str(tmp / "checks")], capture_output=True, text=True)
    if result.returncode != 0:
        print("FAIL: codex answer: " + result.stdout.strip())
        sys.exit(1)
print("PASS: codex answer from the notch (accepted, refused, no reply)")
