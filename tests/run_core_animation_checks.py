"""Run the real Core Animation layer views (status dot, swept text, closed tool track, tracing outline) offscreen."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
glow = (root / "ClangNotch/Views/Notch/NotchGlowBorder.swift").read_text()
components = (root / "ClangNotch/Views/Notch/NotchDashboardComponents.swift").read_text()

def block(source, head):
    start = source.index(head)
    return source[start:source.index("\n}\n", start) + 3]

# 레이어 클래스 둘만 가져온다(그 파일의 SwiftUI 쪽은 앱 싱글턴을 쓴다). NotchMotion 은 NotchPalette.ink 를 쓴다.
with tempfile.TemporaryDirectory(prefix="clangnotch-core-animation-checks-") as folder:
    temp = Path(folder)
    extracted = temp / "Layers.swift"
    extracted.write_text("import SwiftUI\nimport AppKit\n" + block(components, "enum NotchPalette {")
                         + block(glow, "final class ClosedToolTrackView: NSView {")
                         + block(glow, "final class TracingGlowOutlineView: NSView {"))
    binary = temp / "checks"
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        str(root / "ClangNotch/Views/Notch/NotchMotion.swift"),
        str(root / "ClangNotch/Views/Notch/WingFade.swift"),
        str(extracted), str(root / "tests/CoreAnimationLayerChecks.swift"),
        "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True, timeout=60)
print("PASS: core animation layers (status dot breathes and cycles, swept band travels, closed track runs, holds and steps aside, outline turns; all stop under reduce motion or hidden, 30 fps cap on battery saver)")
