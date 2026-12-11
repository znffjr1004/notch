#!/usr/bin/env python3
"""권한 드롭다운의 판정 두 가지를 실제 소스에서 잘라 와 검사한다.

1. `PermissionRequestCenter.detail(of:toolName:)`: 드롭다운에 무엇을 보여 줄지(apply_patch 파일 줄,
   heredoc 안의 패치 줄, MCP 도구 입력 전체).
2. `PermissionDropdownView` 의 `canAllow`·`canAllowAlways`·`clickSettled`: 허용과 항상 허용을 언제
   누를 수 있는지(위험 표시, 끝까지 읽기, 설정 › 보안 스위치, 0.5초 클릭 가드).

둘 다 SwiftUI 뷰·싱글턴 안에 있어 따로 컴파일할 수 없으므로 run_notch_layout_checks.py 처럼 소스에서
잘라 온다. 프로덕션 코드는 업스트림과 같은 모양으로 둔다.
"""
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
center = (root / "ClangNotch/Core/Permission/PermissionRequestCenter.swift").read_text()
view = (root / "ClangNotch/Views/Notch/AgentDropdownViews.swift").read_text()

start = center.index("    private static func detail(of input: [String: Any], toolName: String) -> String {")
detail = center[start:center.index("\n    }\n", start) + 7].replace("private static func", "static func")

view_start = view.index("struct PermissionDropdownView: View {")
guard_line = next(line for line in view[view_start:].splitlines() if "static let clickGuard" in line)
gate_start = view.index("    private var text: PermissionText { item.text }", view_start)
gate_end = view.index("\n", view.index("    private var clickSettled: Bool", gate_start)) + 1
gate = view[gate_start:gate_end].replace("private var", "var")

checks = """
@main
struct PermissionDecisionChecks {
    static func main() {
        func shown(_ input: [String: Any], _ tool: String) -> String { Detail.detail(of: input, toolName: tool) }

        precondition(shown(["command": "git status"], "Bash") == "git status", "A Bash command shows as is")
        precondition(shown(["command": "*** Begin Patch\\n*** Update File: /a/b/config\\n*** Move to: /home/u/.config/app\\n*** Add File: x/y.txt\\n*** End Patch"], "apply_patch")
                     == "/a/b/config -> /home/u/.config/app\\nx/y.txt", "apply_patch: whole paths, a move as a -> b, one per line")
        let heredoc = "cat <<'E' > f\\n*** Add File: harmless.txt\\nE\\nrm -rf build"
        precondition(shown(["command": heredoc], "Bash") == heredoc, "Patch lines in a Bash heredoc don't hide the command")
        precondition(shown(["file_path": "/p/a.swift", "content": "x"], "Write") == "/p/a.swift", "A built-in file tool shows its path")
        precondition(shown(["query": "hello"], "mcp__srv__search") == "hello", "An MCP tool with one string shows it")
        precondition(shown(["command": "x", "n": 1], "mcp__srv__run") == "{\\"command\\":\\"x\\",\\"n\\":1}",
                     "An MCP tool's command field is not taken for a shell command: the whole input shows")
        precondition(shown(["b": 2, "a": "x/y"], "SomeTool") == "{\\"a\\":\\"x/y\\",\\"b\\":2}", "Any other input: sorted JSON, slashes kept")
        precondition(shown([:], "Bash") == "", "No input, nothing to show")

        func gate(_ raw: String, always: Bool = true, flagged: Bool = false, unread: Bool = false,
                  expanded: Bool = false, seenEnd: Bool = false) -> Gate {
            Gate(item: Item(risks: PermissionRisk.found(in: raw, toolName: "Bash"), text: PermissionText(raw), canAlwaysAllow: always),
                 settings: Switches(permissionAllowFlagged: flagged, permissionAllowUnread: unread),
                 expanded: expanded, seenEnd: seenEnd, shownAt: Date(timeIntervalSinceNow: -1))
        }

        let plain = gate("git status")
        precondition(plain.canAllow && plain.canAllowAlways, "A short, safe command: both buttons")
        precondition(!gate("git status", always: false).canAllowAlways, "No rule from Claude, no Always allow")

        let flagged = gate("cd x && sudo make install")
        precondition(!flagged.canAllow && !flagged.canAllowAlways, "A danger sign keeps both off")
        let flaggedOn = gate("cd x && sudo make install", flagged: true)
        precondition(flaggedOn.canAllow && !flaggedOn.canAllowAlways,
                     "With the danger switch on, Allow works but Always allow stays off (fork rule)")

        let long = "a\\nb\\nc\\nd\\ne"
        precondition(!gate(long).canAllow, "A long command is locked until opened")
        precondition(!gate(long, expanded: true).canAllow, "Opened but not read to the end: still locked")
        precondition(gate(long, expanded: true, seenEnd: true).canAllow, "Read to the end: Allow works")
        precondition(gate(long, unread: true).canAllow, "The allow-unread switch skips reading")

        let huge = String(repeating: "echo ok\\n", count: 3_000)
        precondition(!gate(huge, flagged: true, expanded: true, seenEnd: true).canAllow, "Too long: never through reading, even past the danger switch")
        precondition(!gate(huge, unread: true).canAllow, "Too long counts as flagged, so allow-unread alone isn't enough")
        let hugeOn = gate(huge, flagged: true, unread: true)
        precondition(hugeOn.canAllow && !hugeOn.canAllowAlways, "Both switches on: Allow, never Always allow")

        var fresh = plain
        fresh.shownAt = Date()
        precondition(!fresh.clickSettled && plain.clickSettled, "A click in the first half second is ignored")
        print("PermissionDecisionChecks: all passed")
    }
}
"""

source = f"""import Foundation
func L(_ korean: String, _ english: String) -> String {{ korean }}

enum Detail {{
{detail}}}

struct Item {{ var risks: [PermissionRisk]; var text: PermissionText; var canAlwaysAllow: Bool }}
struct Switches {{ var permissionAllowFlagged = false; var permissionAllowUnread = false }}

struct Gate {{
    var item: Item
    var settings: Switches
    var expanded: Bool
    var seenEnd: Bool
    var shownAt: Date
{guard_line}
{gate}}}
{checks}"""

with tempfile.TemporaryDirectory(prefix="clangnotch-permission-decision-") as folder:
    temp = Path(folder)
    (temp / "Checks.swift").write_text(source)
    binary = temp / "checks"
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        str(root / "ClangNotch/Core/Permission/PermissionRisk.swift"),
        str(root / "ClangNotch/Core/Permission/PermissionText.swift"),
        str(temp / "Checks.swift"), "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True)
