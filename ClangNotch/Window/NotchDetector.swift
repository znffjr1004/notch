import AppKit

extension NSScreen {
    /// CoreGraphics가 보고하는 디스플레이의 UUID. 모니터는 재연결해도 이를 유지한다.
    var displayUUID: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(CGDirectDisplayID(number.uint32Value))?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

/// `NotchDetector.choose`가 보는 연결된 화면.
struct NotchScreenCandidate {
    let uuid: String?
    let hasNotch: Bool
}

extension Notification.Name {
    /// 설정 › 노치 › 표시 › "노치를 띄울 화면"이 바뀌었다: 노치를 다시 배치하고 크기를 맞춘다.
    static let notchDisplayDidChange = Notification.Name("ClangNotch.notchDisplayDidChange")
}

struct NotchDetector {

    // MARK: - 디스플레이 결정

    /// 연결되어 있는 동안 설정 › 노치 › 표시(`notchDisplayUUID`)에서 고른 화면. 아니면
    /// MacBook의 노치 화면, 그것도 없으면 주 디스플레이.
    static var notchScreen: NSScreen? {
        let screens = NSScreen.screens
        let saved = UserDefaults.standard.string(forKey: "notchDisplayUUID") ?? ""
        // UUID는 저장된 선택에만 의미가 있으므로, 자동 선택일 때는 읽지 않는다.
        let candidates = screens.map {
            NotchScreenCandidate(uuid: saved.isEmpty ? nil : $0.displayUUID, hasNotch: $0.safeAreaInsets.top > 0)
        }
        guard let index = choose(candidates, saved: saved) else { return NSScreen.main }
        return screens[index]
    }

    /// `candidates` 중 노치를 둘 화면의 인덱스(`NSScreen.screens` 순서, 주 화면이 먼저):
    /// 연결되어 있으면 저장된 화면, 아니면 노치가 있는 첫 화면, 아니면 주 화면. 주 화면은
    /// `NSScreen.main`이 아니라 `screens.first`다. `main`은 키보드 포커스를 따라가는데,
    /// Sidecar iPad가 잠시 이를 가져갈 수 있고 iPad는 주 화면이 될 수 없다.
    static func choose(_ candidates: [NotchScreenCandidate], saved: String) -> Int? {
        guard !candidates.isEmpty else { return nil }
        if !saved.isEmpty, let index = candidates.firstIndex(where: { $0.uuid == saved }) {
            return index
        }
        return candidates.firstIndex(where: \.hasNotch) ?? 0
    }
}
