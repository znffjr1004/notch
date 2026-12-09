import AppKit

/// Apple이 제공하는 AirPods 렌더 이미지를 macOS의 비공개 헤드폰 프레임워크에서 실행 시점에 읽어 온다.
/// 앱이나 저장소에는 복사하지 않는다. 렌더가 없는 모델은 SF Symbol로 대체하며,
/// macOS 업데이트로 파일이 옮겨지면 모든 모델이 그렇게 된다.
/// 모델 코드와 제품 ID는 CoreBluetoothUI의 `AssetPaths-*.plist`에서 가져온다.
@MainActor
enum AirPodsArt {
    nonisolated enum Kind { case buds, headphones }

    nonisolated static func kind(for productID: UInt16) -> Kind? {
        switch productID {
        case 0x200A, 0x200D, 0x201F, 0x202D: return .headphones
        case 0x2002, 0x200F, 0x2013, 0x200E, 0x2014, 0x2024, 0x2027,
             0x2019, 0x201B, 0x2030, 0x2032, 0x2036, 0x2037: return .buds
        default: return nil
        }
    }

    /// 이어버드 한 쌍, 또는 헤드폰 전체.
    /// `color`는 광고 패킷에 담긴 AirPods Max 색상 코드다: 0x12–0x16은 렌더
    /// B515d-18…22(미드나이트, 스타라이트, 블루, 오렌지, 퍼플)에 해당한다.
    static func device(for productID: UInt16, color: UInt8? = nil) -> NSImage? {
        switch productID {
        case 0x2027:                         return translateRender("B788")
        case 0x2014, 0x2024:                 return translateRender("B698")
        case 0x2019, 0x201B:                 return translateRender("B768")
        case 0x2030, 0x2032, 0x2036, 0x2037: return translateRender("B868")
        case 0x200A, 0x200D, 0x201F, 0x202D:
            if let color, (0x12...0x16).contains(color) { return catalogImage("B515d-\(color)", in: headphoneAssets) }
            return catalogImage("B515d-Default", in: headphoneAssets)
        default:                             return nil
        }
    }

    /// 스템에 L/R이 표시된 정면 이어버드. Mac에 있는 경우에만(Pro 모델뿐).
    static func frontBud(for productID: UInt16, left: Bool) -> NSImage? {
        switch productID {
        case 0x2014, 0x2024: return catalogImage(left ? "airpod_left" : "airpod_right", in: headphoneAssets)
        case 0x2027:         return catalogImage(left ? "B788_airpod_left" : "B788_airpod_right", in: headphoneSettingsUI)
        default:             return nil
        }
    }

    /// 정면을 향한 이어버드 두 개를 나란히, 왼쪽이 왼쪽에 오게.
    static func frontPair(for productID: UInt16) -> NSImage? {
        cached("\(productID)-front-pair") {
            guard let left = frontBud(for: productID, left: true), let right = frontBud(for: productID, left: false) else { return nil }
            let gap = left.size.width * 0.12
            let size = NSSize(width: left.size.width + gap + right.size.width, height: max(left.size.height, right.size.height))
            return NSImage(size: size, flipped: false) { _ in
                left.draw(in: NSRect(x: 0, y: 0, width: left.size.width, height: left.size.height))
                right.draw(in: NSRect(x: left.size.width + gap, y: 0, width: right.size.width, height: right.size.height))
                return true
            }
        }
    }

    /// 이어버드 한 개: 정면 렌더, 없으면 쌍 렌더에서 잘라 낸다(왼쪽 버드는 왼쪽).
    static func singleBud(for productID: UInt16, left: Bool) -> NSImage? {
        if let front = frontBud(for: productID, left: left) { return front }
        return cached("\(productID)-\(left ? "L" : "R")") {
            guard let pair = device(for: productID),
                  let cg = pair.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            let half = cg.width / 2
            let rect = CGRect(x: left ? 0 : half, y: 0, width: cg.width - half, height: cg.height)
            return cg.cropping(to: rect).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        }
    }

    /// Mac에 있는 케이스 렌더는 최신 AirPods Pro의 것뿐이라 모든 모델이 이것을 빌려 쓴다.
    static var chargingCase: NSImage? { catalogImage("B788_case-closed-charged", in: headphoneSettingsUI) }

    // MARK: - 배너 영상

    /// macOS가 자체 AirPods 배너에서 보여 주는 회전하는 3D 루프: 6초, 168px, 모델당 하나
    /// (제품 ID는 10진수), 대부분 옆에 케이스 루프가 있고, Max는 색상 코드마다 하나
    /// (Banner-PID-8223-18-Loop.mov = 미드나이트). 루프가 없는 모델은 가장 가까운
    /// 형제 모델의 것을 빌려 쓰며, nil이면 정지 렌더를 그대로 둔다.
    private static let banners = "/System/Library/CoreServices/BluetoothUIService.app/Contents/Resources"

    static func bannerVideo(for productID: UInt16, isCase: Bool = false, color: UInt8? = nil) -> URL? {
        let ids: [Int]
        switch productID {
        case 0x2024:         ids = [0x2024, 0x2014]   // Pro 2 USB-C → Lightning 모델의 것
        case 0x201B:         ids = [0x201B, 0x2019]   // AirPods 4 ANC → AirPods 4의 것
        case 0x202D, 0x200D: ids = [Int(productID), 0x201F, 0x200A]   // Max (2026) → USB-C Max와 첫 Max의 것
        default:             ids = [Int(productID)]
        }
        let suffix = isCase ? "-Case" : ""
        for id in ids {
            let folder = "\(banners)/Banner-PID-\(id)\(suffix)-mov"
            var names: [String] = []
            if let color { names.append("Banner-PID-\(id)-\(color)\(suffix)-Loop.mov") }
            names.append("Banner-PID-\(id)\(suffix)-Loop.mov")
            for name in names where FileManager.default.fileExists(atPath: "\(folder)/\(name)") {
                return URL(fileURLWithPath: "\(folder)/\(name)")
            }
        }
        return nil
    }

    // MARK: - 이 Mac

    /// ProductKitCore에서 가져온 이 Mac의 그림(Finder 사이드바가 쓰는 것). 마케팅 이름으로 고른다:
    /// Apple silicon은 노치가 있는 MacBook Pro / Air, Intel은 이전 형태.
    static var thisMac: NSImage? {
        guard let name = thisMacImageName else { return nil }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return cached("mac-\(name)-\(dark)") {
            guard let mac = Bundle(path: "/System/Library/PrivateFrameworks/ProductKitCore.framework")?.image(forResource: name)
            else { return nil }
            return osWallpaper(dark: dark).flatMap { withScreen(mac, showing: $0) } ?? mac
        }
    }

    /// 실행 중인 macOS의 기본 배경화면. 카드의 Mac이 ProductKitCore가 그린 Sequoia 그림이 아니라
    /// 이 OS의 새 Mac이 보여 주는 배경화면을 표시하게 한다. 배경화면
    /// 확장은 큰 HEIC로 보관하며, 화면에는 600px 썸네일이면 충분하다.
    private static func osWallpaper(dark: Bool) -> CGImage? {
        let extensions = "/System/Library/ExtensionKit/Extensions"
        let file = dark ? "TahoeDark.heic" : "TahoeLight.heic"
        // 최신순: 이후 macOS의 기본 배경화면 확장은 이 목록의 맨 위에 추가한다.
        let candidates = ["NeptuneOneWallpaper.appex"].map { "\(extensions)/\($0)/Contents/Resources/\(file)" }
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }),
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 600,
        ] as CFDictionary)
    }

    /// Mac 그림의 화면 위에 `wallpaper`를 칠한다. 화면은 예전 배경화면이 컬러풀한 영역이며,
    /// 그 안에서도 검정에 가깝지 않은 픽셀만 교체하므로 베젤, 노치,
    /// 둥근 모서리는 그대로 남는다.
    private static func withScreen(_ mac: NSImage, showing wallpaper: CGImage) -> NSImage? {
        let best = mac.representations.max { $0.pixelsWide < $1.pixelsWide }
        var rect = CGRect(x: 0, y: 0, width: best?.pixelsWide ?? 0, height: best?.pixelsHigh ?? 0)
        guard let cg = mac.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let w = cg.width, h = cg.height
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let base = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: info),
              let paper = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: info)
        else { return nil }
        base.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let px = base.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        func saturated(_ i: Int) -> Bool {
            let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
            return px[i + 3] > 200 && max(r, g, b) - min(r, g, b) > 60
        }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where saturated((y * w + x) * 4) {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX > minX + 20, maxY > minY + 20 else { return nil }
        // 메모리의 행은 위에서 아래로 놓이고, CG는 아래에서 위로 그린다.
        let screen = CGRect(x: minX, y: h - 1 - maxY, width: maxX - minX + 1, height: maxY - minY + 1)
        let scale = max(screen.width / CGFloat(wallpaper.width), screen.height / CGFloat(wallpaper.height))
        let size = CGSize(width: CGFloat(wallpaper.width) * scale, height: CGFloat(wallpaper.height) * scale)
        paper.interpolationQuality = .high
        paper.draw(wallpaper, in: CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                                         width: size.width, height: size.height))
        guard let wp = paper.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for y in minY...maxY { for x in minX...maxX {
            let i = (y * w + x) * 4
            let lum = (Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2])) / 3
            guard lum > 22 else { continue }   // 베젤, 노치, 모서리 그림자
            px[i] = wp[i]; px[i + 1] = wp[i + 1]; px[i + 2] = wp[i + 2]; px[i + 3] = 255
        } }
        guard let out = base.makeImage() else { return nil }
        return NSImage(cgImage: out, size: NSSize(width: w, height: h))
    }

    /// "MacBook Pro", system_profiler에서 한 번만 가져온다(모델 식별자만으로는 Pro인지 Air인지 알 수 없다).
    nonisolated static let thisMacName: String = {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPHardwareDataType", "-json"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "Mac" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let item = (root?["SPHardwareDataType"] as? [[String: Any]])?.first
        return item?["machine_name"] as? String ?? "Mac"
    }()

    private static var thisMacImageName: String? {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return macImageName(identifier: String(cString: model), name: thisMacName)
    }

    /// Mac 모델에 맞는 ProductKitCore의 그림. 2023년 이전 식별자는 라인 이름을 담고 있지만
    /// ("MacBookPro18,3"), 이후 식별자는 "Mac15,6"처럼 이름이 없어서 마케팅 이름으로 Pro인지 Air인지 판단한다.
    /// - MacBookPro17,1 (M1 13")은 노치가 없다 → 노치 없는 실버. 18,x (M1 Pro/Max 14/16")와
    ///   모든 "MacXX" Pro는 노치가 있다 → 스페이스 블랙. 16 이하(Intel) → Touch Bar 형태.
    /// - MacBookAir10,1 (M1)과 Intel → 쐐기형. Mac14/15 Air(M2, M3) → 노치, 미드나이트.
    ///   Mac16,12 이상(M4 이후) → 2025 Air.
    nonisolated static func macImageName(identifier: String, name: String) -> String? {
        func numbers(after prefix: String) -> (Int, Int)? {
            guard identifier.hasPrefix(prefix) else { return nil }
            let parts = identifier.dropFirst(prefix.count).split(separator: ",").compactMap { Int($0) }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
        if let (major, _) = numbers(after: "MacBookPro") {
            switch major {
            case 18...:  return "MacBookProBlack"
            case 17:     return "MacBookPro2"
            default:     return "MacBookPro"
            }
        }
        if numbers(after: "MacBookAir") != nil { return "MacBookAir" }
        if numbers(after: "MacBook") != nil { return "MacBook" }
        if let (major, minor) = numbers(after: "Mac") {
            switch name {
            // Mac14,7(M2 13")은 Touch Bar 바디를 유지했다.
            case "MacBook Pro": return identifier == "Mac14,7" ? "MacBookPro" : "MacBookProBlack"
            case "MacBook Air": return major > 16 || (major == 16 && minor >= 12) ? "MacBookAir2025" : "MacBookAir2"
            case "MacBook Neo": return "MacBookNeo"
            case let other where other.hasPrefix("MacBook"): return "MacBook"
            default: return nil   // 데스크톱 Mac: 어차피 배터리 카드가 없다
            }
        }
        return nil
    }

    nonisolated static func deviceSymbol(for productID: UInt16) -> String {
        switch productID {
        case 0x200A, 0x200D, 0x201F, 0x202D: return "airpodsmax"
        case 0x200E, 0x2014, 0x2024, 0x2027: return "airpodspro"
        case 0x2013:                         return "airpods.gen3"
        default:                             return "airpods"
        }
    }

    // MARK: - 불러오기

    private static let headphoneAssets = "/System/Library/PrivateFrameworks/HeadphoneAssets.framework"
    private static let headphoneSettingsUI = "/System/Library/PrivateFrameworks/HeadphoneSettingsUI.framework"
    private static var cache: [String: NSImage?] = [:]

    private static func cached(_ key: String, _ load: () -> NSImage?) -> NSImage? {
        if let hit = cache[key] { return hit }
        let image = load().flatMap(trimmed)
        cache[key] = image
        return image
    }

    private static func catalogImage(_ name: String, in framework: String) -> NSImage? {
        cached(name) { Bundle(path: framework)?.image(forResource: name) }
    }

    /// Live Translation 소개의 이어버드 쌍 사진: `<code>_Translate.ca/assets/<file>.png`,
    /// 이어버드가 아닌 `Gradient_sq.png` 옆에 있다.
    private static func translateRender(_ code: String) -> NSImage? {
        cached(code) {
            let assets = "\(headphoneAssets)/Resources/\(code)_Translate.ca/assets"
            let file = (try? FileManager.default.contentsOfDirectory(atPath: assets))?
                .sorted().first { $0.hasSuffix(".png") && !$0.hasPrefix("Gradient") }
            return file.flatMap { NSImage(contentsOfFile: "\(assets)/\($0)") }
        }
    }

    /// 렌더는 넓은 투명 여백 안에 있어서(버드가 여백의 절반쯤을 차지한다)
    /// 실제로 그려진 픽셀 기준으로 잘라 보이는 크기에 맞춘다.
    private static func trimmed(_ image: NSImage) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = cg.width, height = cg.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return image }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 10 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, let full = context.makeImage(),
              let crop = full.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
        else { return image }
        return NSImage(cgImage: crop, size: NSSize(width: crop.width, height: crop.height))
    }
}
