import AppKit
import SwiftUI

/// 설정 › 노치 › 노치 색. 원시 값으로 `AppSettings.notchAppearance`에 저장된다.
enum NotchAppearanceMode: String, CaseIterable {
    case wallpaper, auto, light, dark
}

/// 노치를 무엇으로 칠하는가. 닫힌 날개 포함. `surface == nil`은 원래의 어두운 모습
/// (검은 노치, 검정에서 슬레이트로 가는 열린 노치)이다.
struct NotchTheme: Equatable {
    var surface: Color?
    var scheme: ColorScheme

    static let dark = NotchTheme(surface: nil, scheme: .dark)
    static let light = NotchTheme(surface: Color(white: 0.96), scheme: .light)
}

/// 노치 색 설정을 해석한다. "배경 따라"는 노치 바로 아래 배경화면의 색 또는 스포이트로 고른
/// 색을 쓰고, "자동"은 시스템의 라이트/다크 모양을 따른다.
@MainActor
final class NotchAppearance: ObservableObject {
    static let shared = NotchAppearance()

    @Published private(set) var systemIsDark = NotchAppearance.readSystemIsDark()
    @Published private(set) var wallpaperColor: NSColor?
    /// 배경화면이 회전 폴더(또는 파일이 없는 것)라 색을 읽을 수 없다. macOS는 화면에 떠 있는
    /// 그림이 아니라 폴더만 기록한다.
    @Published private(set) var wallpaperUnreadable = false
    private var sampledKey: String?

    private init() {
        // NSApp의 모양이 아니라 전역 설정이다. 노치 자체의 preferredColorScheme이 거기에
        // 되먹임되어 자동이 처음 고른 것에 고정될 수 있다.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { _ in
            Task { @MainActor in NotchAppearance.shared.systemIsDark = NotchAppearance.readSystemIsDark() }
        }
        // Space마다 배경화면이 다를 수 있다.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in NotchAppearance.shared.refreshWallpaper() }
        }
    }

    func theme(_ settings: AppSettings) -> NotchTheme {
        switch NotchAppearanceMode(rawValue: settings.notchAppearance) ?? .dark {
        case .dark: return .dark
        case .light: return .light
        case .auto: return systemIsDark ? .dark : .light
        case .wallpaper:
            let color = settings.notchWallpaperSource == "custom"
                ? Self.color(hex: settings.notchCustomColor) : wallpaperColor
            guard let color = color?.usingColorSpace(.sRGB) else { return .dark }
            // 상대 휘도: 밝은 색에는 어두운 잉크, 어두운 색에는 흰 잉크.
            let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent
                + 0.0722 * color.blueComponent
            return NotchTheme(surface: Color(nsColor: color), scheme: luminance > 0.55 ? .light : .dark)
        }
    }

    /// 배경화면이 바뀌었으면 다시 읽는다. 실행 시, Space 전환 시, 설정이 바뀔 때, 노치가 열릴 때
    /// 실행되며, "배경 따라 › 바탕화면에서"일 때만 일한다.
    func refreshWallpaper() {
        let settings = AppSettings.shared
        guard settings.notchAppearance == NotchAppearanceMode.wallpaper.rawValue,
              settings.notchWallpaperSource != "custom",
              let screen = NotchDetector.notchScreen else { return }
        let url = NSWorkspace.shared.desktopImageURL(for: screen)
        let values = try? url?.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
        guard let url, values?.isDirectory == false else {
            if !wallpaperUnreadable { wallpaperUnreadable = true }
            if wallpaperColor != nil { wallpaperColor = nil }
            sampledKey = nil
            return
        }
        if wallpaperUnreadable { wallpaperUnreadable = false }
        let size = screen.frame.size
        let key = "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(size)"
        guard key != sampledKey else { return }
        sampledKey = key
        Task.detached(priority: .utility) {
            let color = Self.sampleTopCentre(of: url, screenSize: size)
            await MainActor.run {
                let shared = NotchAppearance.shared
                guard shared.sampledKey == key else { return }
                shared.wallpaperColor = color
            }
        }
    }

    nonisolated private static func readSystemIsDark() -> Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    // MARK: - Hex

    nonisolated static func hex(_ color: NSColor) -> String {
        guard let c = color.usingColorSpace(.sRGB) else { return "" }
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)),
                      Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }

    nonisolated static func color(hex: String) -> NSColor? {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    // MARK: - 배경화면 샘플

    /// 그림이 `screenSize` 화면에 "Fill Screen"(덮도록 확대하고 넘치는 부분은 고르게 잘라냄)으로
    /// 놓였을 때, 노치 아래 600×80 pt 띠의 평균 색. 배경화면 창 자체는 캡처할 수 없다.
    /// 27.2에서는 화면 기록 권한이 있든 없든 단색 회색으로 읽힌다(2026-11-06 확인).
    nonisolated private static func sampleTopCentre(of url: URL, screenSize: CGSize) -> NSColor? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 512] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let scale = max(screenSize.width / width, screenSize.height / height)
        let cropX = (width * scale - screenSize.width) / 2
        let cropY = (height * scale - screenSize.height) / 2
        let band = CGRect(x: (screenSize.width / 2 - 300 + cropX) / scale, y: cropY / scale,
                          width: 600 / scale, height: 80 / scale)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        guard !band.isEmpty, let cropped = image.cropping(to: band) else { return nil }
        return averageColor(of: cropped)
    }

    nonisolated private static func averageColor(of image: CGImage) -> NSColor? {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var r = 0, g = 0, b = 0
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            r += Int(pixels[i]); g += Int(pixels[i + 1]); b += Int(pixels[i + 2])
        }
        let n = CGFloat(width * height) * 255
        return NSColor(srgbRed: CGFloat(r) / n, green: CGFloat(g) / n, blue: CGFloat(b) / n, alpha: 1)
    }
}
