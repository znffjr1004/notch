#!/usr/bin/env python3
"""Compiles each stand-alone Swift check with the app sources it exercises and runs it.

The checks need one or two names the rest of the app normally provides (`L`, `DemoMode`,
`debugLog`); those are stood in for here. No network or Keychain is touched: the T world
check answers its own requests.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
L = "func L(_ korean: String, _ english: String) -> String { korean }\n"
DEMO = "enum DemoMode { static let isActive = false }\n"
LOG = "func debugLog(_ message: @autoclosure () -> String) {}\n"



def cut(path, head):
    """한 타입만: 그 파일의 나머지는 앱 싱글턴을 쓴다."""
    source = (root / path).read_text()
    start = source.index(head)
    return source[start:source.index("\n}\n", start) + 3]


FEED = "ClangNotch/Core/AgentActivity/AgentActivityFeed.swift"
SESSION_EVENT = "".join(cut(FEED, "struct " + name) for name in ["SessionEvent", "DayWork", "ActivityReport"])
DAY_KEY = cut("ClangNotch/Core/Usage/StatisticsFeed.swift", "enum DayKey")

checks = [
    ("TWorldChecks", ["ClangNotch/Core/Network/TWorldClient.swift"], L),
    # `debugLog`를 스스로 정의한다.
    ("SessionAppChecks", ["ClangNotch/Core/Coordinators/SessionAppLauncher.swift",
                          "ClangNotch/Core/Coordinators/SessionAppResolver.swift",
                          "ClangNotch/Core/ClaudeCode/SessionLifecycle.swift",
                          "ClangNotch/Models/ClaudeCodeModels.swift",
                          "ClangNotch/Models/AgentInputModels.swift"], L),
    ("ClaudeQuestionHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeQuestionHooks.swift",
                                  "ClangNotch/Core/Permission/NextStepHooks.swift"], ""),
    ("ClaudeNotificationHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeNotificationHooks.swift",
                                      "ClangNotch/Core/Permission/NextStepHooks.swift"], ""),
    ("AgentHookRemovalChecks", ["ClangNotch/Core/ClaudeCode/ClaudeQuestionHooks.swift",
                                "ClangNotch/Core/ClaudeCode/ClaudeNotificationHooks.swift",
                                "ClangNotch/Core/ClaudeCode/StatuslineBridge.swift",
                                "ClangNotch/Core/Permission/PermissionHooks.swift",
                                "ClangNotch/Core/Permission/NextStepHooks.swift"], ""),
    ("NextStepHookChecks", ["ClangNotch/Core/Permission/NextStepHooks.swift"], ""),
    ("NotchDropdownModelChecks", [], ""),
    ("ChatQuestionChecks", ["ClangNotch/Models/ChatQuestionDetector.swift"], ""),
    ("ModelNameChecks", ["ClangNotch/Models/ModelName.swift"], ""),
    ("CodexActivityScanChecks", ["ClangNotch/Models/CodexActivityScan.swift", "ClangNotch/Models/JSONLLineBuffer.swift"], ""),
    ("CodexScanEdgeChecks", ["ClangNotch/Models/CodexActivityScan.swift", "ClangNotch/Models/JSONLLineBuffer.swift"], ""),
    ("ActivityEventsChecks", ["ClangNotch/Core/AgentActivity/ActivityEvents.swift",
                              "ClangNotch/Core/AgentActivity/ConversationLine.swift",
                              "ClangNotch/Models/ClaudeCodeModels.swift",
                              "ClangNotch/Models/AgentInputModels.swift"], L + SESSION_EVENT),
    ("ActivityMetricsChecks", ["ClangNotch/Core/Usage/ActivityMetrics.swift",
                               "ClangNotch/Core/Usage/TokenLedger.swift",
                               "ClangNotch/Models/AgentInputModels.swift"], L + DAY_KEY + SESSION_EVENT),
    ("TokenLedgerChecks", ["ClangNotch/Core/Usage/TokenLedger.swift"], ""),
    ("WingFadeChecks", ["ClangNotch/Views/Notch/WingFade.swift"], ""),
    ("NotchPointerChecks", ["ClangNotch/Views/Notch/NotchPointer.swift"], ""),
    # Rust 코어의 바인딩을 스스로 대신한다(tests/ShelfStoreChecks.swift).
    ("ShelfStoreChecks", ["ClangNotch/Core/Shelf/ShelfStore.swift"], ""),
    ("NotchDisplayChecks", ["ClangNotch/Window/NotchDetector.swift", "ClangNotch/Window/FullScreenDetector.swift"], ""),
    ("UnseenTurnsChecks", ["ClangNotch/Models/UnseenTurns.swift"], ""),
    ("JSONLReverseReadChecks", ["ClangNotch/Models/JSONLLineBuffer.swift"], ""),
    ("ClosedWingPlanChecks", ["ClangNotch/Views/Notch/ClosedWingPlan.swift"], ""),
    ("ClaudeSubagentsChecks", ["ClangNotch/Core/ClaudeCode/ClaudeSubagents.swift",
                               "ClangNotch/Models/JSONLLineBuffer.swift",
                               "ClangNotch/Models/ClaudeCodeModels.swift",
                               "ClangNotch/Models/AgentInputModels.swift"], L),
    ("SessionLifecycleChecks", ["ClangNotch/Core/ClaudeCode/SessionLifecycle.swift",
                                "ClangNotch/Models/ClaudeCodeModels.swift",
                                "ClangNotch/Models/AgentInputModels.swift"], L),
    ("IdleLandingFadeChecks", ["ClangNotch/Views/Notch/IdleLandingFade.swift"], ""),
    ("AppVersionChecks", ["ClangNotch/Core/Update/AppVersion.swift"], ""),
    ("BackgroundShellChecks", ["ClangNotch/Core/ClaudeCode/ClaudeBackgroundShells.swift",
                               "ClangNotch/Core/Settings/ShellWaitTime.swift",
                               "ClangNotch/Models/ClaudeCodeModels.swift",
                               "ClangNotch/Models/AgentInputModels.swift"], L),
    ("SessionBranchChecks", ["ClangNotch/Models/ClaudeCodeModels.swift",
                             "ClangNotch/Models/AgentInputModels.swift"], L),
    ("PermissionHookChecks", ["ClangNotch/Core/Permission/PermissionHooks.swift",
                              "ClangNotch/Core/Permission/NextStepHooks.swift"], ""),
    ("WaitingSessionHotKeyChecks", ["ClangNotch/Core/KeyboardLock/WaitingSessionHotKey.swift"], ""),
    ("HookHTTPServerChecks", ["ClangNotch/Core/Hooks/HookHTTPServer.swift"], LOG),
    ("PermissionRiskChecks", ["ClangNotch/Core/Permission/PermissionRisk.swift",
                              "ClangNotch/Core/Permission/PermissionText.swift"], L),
    ("PermissionTextChecks", ["ClangNotch/Core/Permission/PermissionRisk.swift",
                              "ClangNotch/Core/Permission/PermissionText.swift"], L),
]

with tempfile.TemporaryDirectory(prefix="clangnotch-standalone-checks-") as folder:
    for name, sources, stand_ins in checks:
        stub = Path(folder) / f"{name}StandIns.swift"
        stub.write_text("import Foundation\n" + stand_ins)
        binary = Path(folder) / name
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                        *[str(root / source) for source in sources],
                        str(root / "tests" / f"{name}.swift"), str(stub), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], check=True)

# 프로덕션 코드를 소스에서 잘라 내는 스위트는 각자 스크립트로 실행한다. 이 하나의 명령이
# 모든 검사를 다루도록 그것들도 함께 돌린다.
for runner in sorted((root / "tests").glob("run_*.py")):
    if runner.name != Path(__file__).name:
        subprocess.run([sys.executable, str(runner)], check=True)
