#!/usr/bin/env python3
"""The AirPods / now-playing dropdown under 리퀴드 글래스: the real timing decision cut out of AirPodsDropdown, and the
container's real drop / settle / rise run on CAShapeLayers without a screen. Upstream 3b5ab48.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
model = (root / "ClangNotch/Core/Battery/AirPodsDropdown.swift").read_text()
view = (root / "ClangNotch/Views/Battery/AirPodsDropdownView.swift").read_text()


def fail(message):
    print("FAIL: " + message)
    sys.exit(1)


def method(source, head):
    start = source.index(head)
    end = source.index("\n    }\n", start) + len("\n    }\n")
    return source[start:end].replace("private func", "func", 1).replace("private static func", "static func", 1)


def constant(source, name):
    return source.split(f"static let {name}: TimeInterval = ")[1].split("\n")[0]


code = f'''import AppKit
struct AirPodsBlobGeometry {{}}
enum AirPodsDropdown {{
    static let margin: CGFloat = {model.split("static let margin: CGFloat = ")[1].split(chr(10))[0]}
    {model.split("    static func shadowRoom(glass: Bool)")[1].split(chr(10))[0].join(["static func shadowRoom(glass: Bool)", ""])}
    static let dropDuration: TimeInterval = {constant(model, "dropDuration")}
    static let riseDuration: TimeInterval = {constant(model, "riseDuration")}
{method(model, "    static func timing(glass: Bool)")}}}
final class Keepalive {{ func presentClearFrame() {{}} }}
final class Container {{
    let keepalive = Keepalive()
    var keepalivePresented = false
    var geometry: AirPodsBlobGeometry?
    var settled = false
    var glass = false
    let cardLayer = CAShapeLayer(), neckLayer = CAShapeLayer()
    let blobLayer = CALayer(), blobMask = CAShapeLayer()
    let bounds = CGRect(x: 0, y: 0, width: 340, height: 192)
    static let corner: CGFloat = 26
    var needsLayout = false
    var animations = 0
    func animate(from: Double, to: Double, duration: Double, easeOut: Bool) {{ animations += 1 }}
    func layoutSubtreeIfNeeded() {{}}
{method(view, "    func drop(")}
{method(view, "    private func clearShapes(")}
{method(view, "    func settle(")}
{method(view, "    func rise(")}
}}
func check(_ ok: Bool, _ message: String) {{ if !ok {{ print(message); exit(1) }} }}
@main struct Main {{
    static func main() {{
        let glass = AirPodsDropdown.timing(glass: true), solid = AirPodsDropdown.timing(glass: false)
        check(glass.drop == 0.5 && glass.rise == 0.4, "glass swells in 0.5 s and shrinks in 0.4 s, got \\(glass)")
        check(solid.drop == 0.9 && solid.rise == 0.65, "the solid drop keeps its 0.9 / 0.65 s, got \\(solid)")
        check(AirPodsDropdown.shadowRoom(glass: true) == AirPodsDropdown.margin && AirPodsDropdown.margin > 0,
              "a settled glass card keeps room for its shadow")
        check(AirPodsDropdown.shadowRoom(glass: false) == 0, "a settled solid card stays exactly card-sized")

        let black = CGColor(gray: 0, alpha: 1)
        let square = CGPath(rect: CGRect(x: 0, y: 0, width: 10, height: 10), transform: nil)
        let g = Container()
        g.cardLayer.path = square; g.neckLayer.path = square
        g.drop(AirPodsBlobGeometry(), color: black, glass: true)
        check(g.animations == 0 && g.cardLayer.path == nil && g.neckLayer.path == nil, "a glass drop leaves the solid blob empty")
        g.settle()
        check(g.cardLayer.path == nil, "a settled glass card draws no solid card shape")
        g.rise(AirPodsBlobGeometry(), from: 1)
        check(g.animations == 0, "a glass card rises without the solid blob")

        let s = Container()
        s.drop(AirPodsBlobGeometry(), color: black, glass: false)
        check(s.animations == 1, "the solid drop still animates its blob")
        s.settle()
        check(s.cardLayer.path != nil, "a settled solid card draws its card shape")
        s.rise(AirPodsBlobGeometry(), from: 1)
        check(s.animations == 2, "the solid card still rises as a blob")
    }}
}}
'''
with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    (tmp / "main.swift").write_text(code)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", str(tmp / "main.swift"),
                    "-o", str(tmp / "checks")], check=True)
    result = subprocess.run([str(tmp / "checks")], capture_output=True, text=True)
    if result.returncode != 0:
        fail("dropdown glass: " + result.stdout.strip() + " " + result.stderr.strip())

frame = method(model, "    private func cardFrame(")
if "room = Self.shadowRoom(glass: glass != nil)" not in frame or "size.width + room * 2" not in frame or "height: size.height + room)" not in frame \
        or "- size.height - room" not in frame:
    fail("the settled panel grows by the shadow room at the sides and bottom only")
layout = method(view, "    override func layout() {")
if "let m = settled ? AirPodsDropdown.shadowRoom(glass: glass) : 0" not in layout \
        or "NSRect(x: m, y: m, width: bounds.width - m * 2, height: bounds.height - m)" not in layout:
    fail("the settled card sits inside the shadow room")
# The real glass choice: the notch's liquid-glass switch on a system that has the glass.
glass_code = f"""import SwiftUI
enum NotchGlass {{ static var available = true }}
final class AppSettings {{
    static let shared = AppSettings()
    var notchLiquidGlass = true
    var notchGlassClarity = 0.8
    var notchGlassMaterial = "clear"
}}
struct Theme {{ var surface: Color?; var scheme: ColorScheme }}
final class NotchAppearance {{
    static let shared = NotchAppearance()
    func theme(_ settings: AppSettings) -> Theme {{ Theme(surface: .red, scheme: .light) }}
}}
enum NotchGlassMaterial: String {{ case frosted, clear, dark }}
struct NotchDropGlass {{ let color: Color; let clarity: Double; let scheme: ColorScheme; var material = NotchGlassMaterial.frosted }}
struct Dropdown {{
{method(model, "    private func dropGlass(")}}}
func check(_ ok: Bool, _ message: String) {{ if !ok {{ print(message); exit(1) }} }}
@main struct Main {{
    static func main() {{
        let glass = Dropdown().dropGlass()
        check(glass != nil && glass?.material == .clear && glass?.clarity == 0.8 && glass?.scheme == .light,
              "with liquid glass on, the card takes the notch glass (material, clarity, scheme)")
        AppSettings.shared.notchLiquidGlass = false
        check(Dropdown().dropGlass() == nil, "with liquid glass off, the card stays solid")
        AppSettings.shared.notchLiquidGlass = true
        NotchGlass.available = false
        check(Dropdown().dropGlass() == nil, "without the system glass, the card stays solid")
    }}
}}
"""
with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    (tmp / "main.swift").write_text(glass_code)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", str(tmp / "main.swift"),
                    "-o", str(tmp / "checks")], check=True)
    result = subprocess.run([str(tmp / "checks")], capture_output=True, text=True)
    if result.returncode != 0:
        fail("dropdown glass choice: " + result.stdout.strip())

# How the model and the view use it (the panel and SwiftUI need a screen; these are checked by shape).
show = method(model, "    private func show(")
for needle, why in [
    ("        glass = dropGlass()\n        glassOpen = false\n", "each drop picks its glass and starts folded"),
    ("container?.drop(geometry, color: fillColor, glass: glass != nil)", "the container learns the drop is glass"),
    ("if glass != nil {", "only a glass drop swells"),
    ("guard let self, self.generation == current else { return }\n                withAnimation(.spring(duration: Self.timing(glass: true).drop, bounce: 0.3)) { self.glassOpen = true }",
     "the swell belongs to this drop and opens the glass"),
    (".now() + dropTime * 0.82", "content shows on the drop's own timing"),
    (".now() + dropTime)", "the card settles on the drop's own timing"),
]:
    if needle not in show:
        fail("AirPodsDropdown.show: " + why)
dismiss = method(model, "    func dismiss(")
for needle, why in [
    ("Date().timeIntervalSince(start) / dropTime", "a half-dropped card rises from where it got to"),
    ("if glass != nil {\n            withAnimation(.spring(duration: riseTime * from, bounce: 0)) { glassOpen = false }",
     "a glass card shrinks back"),
    (".now() + riseTime * from)", "the card hides on the rise's own timing"),
]:
    if needle not in dismiss:
        fail("AirPodsDropdown.dismiss: " + why)
for needle in ("private var dropTime: TimeInterval { Self.timing(glass: glass != nil).drop }",
               "private var riseTime: TimeInterval { Self.timing(glass: glass != nil).rise }"):
    if needle not in model:
        fail("drop and rise times follow this drop's glass")
if "if let glass = model.glass {\n                DropGlassBackground(glass: glass, open: model.glassOpen, size: model.cardSize)" not in view:
    fail("the card draws the drop's glass, open as the model says")
background = view[view.index("private struct DropGlassBackground"):view.index("private struct LoopingVideo")]
if "let side = open ? size : CGSize(width: Self.seed, height: Self.seed)" not in background \
        or ".offset(y: open ? 0 : -(AirPodsDropdown.gapBelowMenuBar + Self.seed))" not in background:
    fail("an open glass fills the card; a folded one is a small bead tucked up behind the notch")

if "model.glass?.scheme ?? appearance.theme(settings).scheme" not in view:
    fail("glass cards take the glass colour scheme")
if "private final class AirPodsDropdownPanel: ActiveLookingPanel" not in model:
    fail("the dropdown panel looks active, or its glass draws as a flat blur")
print("PASS: dropdown glass (timing, solid blob off under glass, shadow room, active-looking panel)")
