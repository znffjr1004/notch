#!/usr/bin/env python3
"""닫힌 날개 아이콘 스택(`ClosedAgentIconStack`)과 아이콘 모자(`ClaudeIconHatView`)의 테두리가 노치 바탕을
칠하지 않고 도려내는지, 실제 두 뷰 소스를 컴파일해 `ImageRenderer` 로 그려 픽셀로 검사한다.

자주(#8B1E3F) 바탕 위 Claude 세션 3개 + 모자: 거의 검정인 픽셀이 없어야 하고(칠한 테두리 없음), 투명 픽셀도
없어야 한다(도려내기가 스택 밖 노치 바탕까지 뚫지 않음). 닫힌 날개 Done 왕관은 ContentView 안이라 소스 모양만 본다.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
stack = (root / "ClangNotch/Views/Notch/ClosedAgentIconStack.swift").read_text()
hat = (root / "ClangNotch/Views/Notch/ClaudeIconHat.swift").read_text()
content = (root / "ClangNotch/Views/Notch/ClangNotchContentView.swift").read_text()
assets = root / "ClangNotch/Assets.xcassets"

failures = []
def need(ok, message):
    if not ok:
        failures.append(message)

# Done 왕관(닫힌 날개): 도려내고, 그 묶음을 합성 그룹으로 가둔다.
crown = content.index('ClaudeIconHatView(hat: .crown')
need(content[crown:crown + 80].startswith('ClaudeIconHatView(hat: .crown, cutsOut: true)'),
     "closed-wing Done crown cuts out its ring")
crown_block = content[content.rindex('Image("ClaudeIcon")', 0, crown):crown + 200]
need('.compositingGroup()' in crown_block, "closed-wing Done icon + crown is a compositing group")
need('if count > 1 { ring }' in stack, "the front icon cuts the copies behind it only on a stack")
copies = stack[stack.index('ForEach(copies.reversed())'):stack.index('ClaudeIconHatView(', stack.index('ForEach(copies.reversed())'))]
need('\n                ring\n' in copies and copies.index('\n                ring\n') < copies.index('\n                icon\n'),
     "each copy cuts the copies behind it with its ring before drawing its icon")

fixture_stack = stack.replace('Image(agent == .claude ? "ClaudeIcon" : "ChatGPTIcon")', 'Image(nsImage: iconImage(agent == .claude))')
need(fixture_stack != stack, "fixture can swap the icon asset (source shape changed?)")

main = r'''
import SwiftUI
import AppKit

enum NotchPalette {
    static let ink = Color.white
    static let inkInverse = Color.black
}
struct ClaudeCodeState { var subagents: [Int] = []; var turnStartTime: Date? }
let assetRoot = CommandLine.arguments[1]
func iconImage(_ claude: Bool) -> NSImage {
    NSImage(contentsOfFile: assetRoot + (claude ? "/ClaudeIcon.imageset/claude-24.png" : "/ChatGPTIcon.imageset/chatgpt-24.png"))
        ?? NSImage(contentsOfFile: assetRoot + "/ClaudeIcon.imageset/claude-24.png")!
}

struct Counts { var dark = 0; var clear = 0 }

@MainActor func render(_ background: Color, count: Int, hats: [ClaudeIconHat?], name: String) -> Counts {
    pixels(ZStack {
        background
        ClosedAgentIconStack(agent: .claude, count: count, hats: hats, spreadsLeading: false, glowColor: .orange)
    }, name: name)
}

/// 세션 목록처럼 합성 그룹 없이 기본값(`cutsOut` 끔) 모자를 아이콘 위에 얹는다.
@MainActor func renderDefaultHat(_ background: Color, name: String) -> Counts {
    pixels(ZStack {
        background
        Image(nsImage: iconImage(true)).resizable().frame(width: 12, height: 12)
            .overlay { ClaudeIconHatView(hat: .crown) }
    }, name: name)
}

@MainActor func pixels(_ content: some View, name: String) -> Counts {
    let view = content
        .frame(width: 64, height: 40)
        .environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 4
    guard let image = renderer.cgImage else { print("FAIL: ImageRenderer gave no image"); exit(1) }
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    var counts = Counts()
    for i in stride(from: 0, to: pixels.count, by: 4) {
        let r = pixels[i], g = pixels[i + 1], b = pixels[i + 2], a = pixels[i + 3]
        if a < 250 { counts.clear += 1 } else if max(r, max(g, b)) < 45 { counts.dark += 1 }
    }
    if let out = CommandLine.arguments.dropFirst(2).first {
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + "/" + name + ".png"))
    }
    return counts
}

@main struct Checks {
    @MainActor static func main() {
        let plum = Color(red: 0x8B / 255.0, green: 0x1E / 255.0, blue: 0x3F / 255.0)
        let hats: [ClaudeIconHat?] = [.crown, .propeller, .hardhat]
        let stacked = render(plum, count: 3, hats: hats, name: "plum-3")
        if stacked.dark > 0 { print("FAIL: on a coloured notch the icon rings paint \(stacked.dark) near-black pixels"); exit(1) }
        if stacked.clear > 0 { print("FAIL: the ring cut-out punched \(stacked.clear) see-through pixels through the notch"); exit(1) }
        let lone = render(plum, count: 1, hats: [.crown], name: "plum-1")
        if lone.dark > 0 || lone.clear > 0 { print("FAIL: a lone icon draws a ring (\(lone.dark) dark, \(lone.clear) clear)"); exit(1) }
        let black = render(.black, count: 3, hats: hats, name: "black-3")
        if black.clear > 0 { print("FAIL: on the black notch the cut-out punched \(black.clear) see-through pixels"); exit(1) }
        // 기본값은 지금처럼 노치 색 테두리를 칠하고(다크 = 검정) 아무것도 도려내지 않는다.
        let plain = renderDefaultHat(plum, name: "plum-default-hat")
        if plain.dark == 0 { print("FAIL: a default hat (session list) lost its painted ring"); exit(1) }
        if plain.clear > 0 { print("FAIL: a default hat punched \(plain.clear) see-through pixels without a compositing group"); exit(1) }
        print("ok")
    }
}
'''

with tempfile.TemporaryDirectory() as folder:
    tmp = Path(folder)
    (tmp / "main.swift").write_text(main)
    (tmp / "Stack.swift").write_text(fixture_stack)
    (tmp / "Hat.swift").write_text(hat)
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                            str(tmp / 'main.swift'), str(tmp / 'Stack.swift'), str(tmp / 'Hat.swift'),
                            '-o', str(tmp / 'rings')], capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stderr[-3000:])
        print("FAIL: icon ring fixture does not compile")
        sys.exit(1)
    args = [str(tmp / 'rings'), str(assets)] + sys.argv[1:2]
    result = subprocess.run(args, capture_output=True, text=True, timeout=120)
    if result.returncode != 0 or result.stdout.strip() != "ok":
        failures.append((result.stdout + result.stderr).strip())

if failures:
    for f in failures:
        print("FAIL: " + f if not f.startswith("FAIL:") else f)
    sys.exit(1)
print("PASS: icon ring cut-out (no painted ring on a coloured notch, no hole through it, Done crown)")
