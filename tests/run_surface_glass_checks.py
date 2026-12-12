#!/usr/bin/env python3
"""노치 유리 바탕(`NotchGlassSurface`)이 SwiftUI `glassEffect` 대신 AppKit `NSGlassEffectView` 를 쓰는지 원문 모양으로 본다.

SwiftUI `glassEffect` 는 노치 창 안에서 창 크기의 그래픽 버퍼를 잡았다(드롭다운 동안 약 170MB, 업스트림 2647d0a).
유리 뷰는 클릭을 받지 않고(`hitTest → nil`), 재질 대응은 `NotchGlassMaterial.glass(tint:)` 와 같아야 한다.
"""
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
source = (root / "ClangNotch/Views/Notch/NotchGlass.swift").read_text()


def fail(message):
    print("FAIL: surface glass: " + message)
    sys.exit(1)


start = source.index("struct NotchGlassSurface<S: Shape>: View")
body = source[start:source.index("    private static func stops(", start)]
if "glassEffect(" in body:
    fail("NotchGlassSurface draws SwiftUI glassEffect (window-sized buffers)")
if "SurfaceGlass(material: material" not in body:
    fail("NotchGlassSurface doesn't draw the AppKit SurfaceGlass")
if ".clipShape(RaisedTop(base: shape, lift: raisedTop))" not in body:
    fail("the AppKit glass is clipped to the notch's shape")

glass = source[source.index("private struct SurfaceGlass: NSViewRepresentable"):source.index("/// 리퀴드 글래스의 열린 노치·드롭다운 바탕:")]
for name, needle in [
    ("frosted is regular, the others clear", "glass.style = material == .frosted ? .regular : .clear"),
    ("dark glass is tinted black 50%", "material == .dark ? NSColor.black.withAlphaComponent(0.5) : NSColor(tint)"),
    ("the glass view lets clicks through", "override func hitTest(_ point: NSPoint) -> NSView? { nil }"),
    ("the representable makes the pass-through view", "let glass = PassThroughGlassView()"),
    # SwiftUI's glassEffect took the notch's scheme from the environment; an AppKit view needs it said.
    ("the glass follows the notch's light or dark scheme",
     "glass.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)"),
    ("square corners: the clip shapes the glass", "glass.cornerRadius = 0"),
]:
    if needle not in glass:
        fail(name)
print("PASS: surface glass is AppKit (no window-sized glassEffect)")
