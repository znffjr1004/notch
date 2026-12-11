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

checks = [
    ("TWorldChecks", ["ClangNotch/Core/Network/TWorldClient.swift"], L),
    # Defines `debugLog` itself.
    ("SessionAppChecks", ["ClangNotch/Core/Coordinators/SessionAppLauncher.swift",
                          "ClangNotch/Core/Coordinators/SessionAppResolver.swift",
                          "ClangNotch/Models/ClaudeCodeModels.swift",
                          "ClangNotch/Models/AgentInputModels.swift"], L),
    ("ClaudeQuestionHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeQuestionHooks.swift"], ""),
    ("ClaudeNotificationHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeNotificationHooks.swift"], ""),
    ("NextStepHookChecks", ["ClangNotch/Core/Permission/NextStepHooks.swift"], ""),
    ("WingFadeChecks", ["ClangNotch/Views/Notch/WingFade.swift"], ""),
    ("NotchPointerChecks", ["ClangNotch/Views/Notch/NotchPointer.swift"], ""),
    # Stands in for the Rust core's bindings itself (tests/ShelfStoreChecks.swift).
    ("ShelfStoreChecks", ["ClangNotch/Core/Shelf/ShelfStore.swift"], ""),
    ("NotchDisplayChecks", ["ClangNotch/Window/NotchDetector.swift", "ClangNotch/Window/FullScreenDetector.swift"], ""),
    ("SessionLifecycleChecks", ["ClangNotch/Core/ClaudeCode/SessionLifecycle.swift",
                                "ClangNotch/Models/ClaudeCodeModels.swift",
                                "ClangNotch/Models/AgentInputModels.swift"], L),
    ("IdleLandingFadeChecks", ["ClangNotch/Views/Notch/IdleLandingFade.swift"], ""),
    ("AppVersionChecks", ["ClangNotch/Core/Update/AppVersion.swift"], ""),
    ("SessionBranchChecks", ["ClangNotch/Models/ClaudeCodeModels.swift",
                             "ClangNotch/Models/AgentInputModels.swift"], L),
    ("PermissionHookChecks", ["ClangNotch/Core/Permission/PermissionHooks.swift"], ""),
    ("WaitingSessionHotKeyChecks", ["ClangNotch/Core/KeyboardLock/WaitingSessionHotKey.swift"], ""),
    ("NotchTabShortcutsChecks", ["ClangNotch/Core/KeyboardLock/NotchTabShortcuts.swift"], ""),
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

# Suites that cut production code out of its sources run as scripts of their own; run them
# too, so this one command covers every check.
for runner in sorted((root / "tests").glob("run_*.py")):
    if runner.name != Path(__file__).name:
        subprocess.run([sys.executable, str(runner)], check=True)
