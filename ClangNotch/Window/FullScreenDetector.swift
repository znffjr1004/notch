//
//  FullScreenDetector.swift
//  ClangNotch
//
//  비공개 SkyLight(CGS) API로 활성 Space가 전체 화면 Space인지 감지한다. 전체 화면 앱은
//  "type"이 4인 자기만의 Space에 있다. `visibleFrame` / 창 목록 검사는 Space를 넘어서는
//  동작하지 않지만 이것은 된다.
//

import Foundation
import AppKit
import CoreGraphics

enum FullScreenDetector {
    private typealias ConnFn = @convention(c) () -> Int32
    private typealias SpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let handle = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)

    private static let connID: Int32 = {
        guard let h = handle, let sym = dlsym(h, "CGSMainConnectionID") else { return 0 }
        return unsafeBitCast(sym, to: ConnFn.self)()
    }()

    private static let copySpaces: SpacesFn? = {
        guard let h = handle, let sym = dlsym(h, "CGSCopyManagedDisplaySpaces") else { return nil }
        return unsafeBitCast(sym, to: SpacesFn.self)
    }()

    /// CGS가 반환하는 전체 화면 Space 타입.
    private static let fullScreenSpaceType = 4

    /// 노치가 있는 디스플레이에 현재 보이는 Space가 전체 화면 Space이면 true. *다른* 디스플레이의
    /// 전체 화면 앱은 무시하므로, 보조 모니터의 전체 화면 창이 더 이상 노치를 숨기지 않는다.
    static func isFullScreenActive() -> Bool {
        guard connID != 0, let copySpaces,
              let displays = copySpaces(connID)?.takeRetainedValue() as? [[String: Any]]
        else { return false }

        let screen = NotchDetector.notchScreen
        guard let entry = notchSpaceEntry(displays, uuid: screen?.displayUUID, isPrimary: screen == NSScreen.screens.first),
              let current = entry["Current Space"] as? [String: Any] else { return false }
        return (current["type"] as? Int) == fullScreenSpaceType
    }

    /// 노치 디스플레이의 CGS 항목: UUID가 일치하는 것. 없으면 "Main" — 디스플레이들이 Space를
    /// 공유할 때(시스템 설정 › 데스크탑 및 Dock)는 유일한 항목이고, 일부 설정에서는 주
    /// 디스플레이의 항목이다. UUID를 읽지 못한 디스플레이는 주 디스플레이일 때만 "Main"을
    /// 가진다. 디스플레이별 Spaces에서는 "Main"이 다른 디스플레이의 Space이기 때문이다.
    static func notchSpaceEntry(_ displays: [[String: Any]], uuid: String?, isPrimary: Bool) -> [String: Any]? {
        if let uuid, let entry = displays.first(where: { $0["Display Identifier"] as? String == uuid }) {
            return entry
        }
        guard uuid != nil || isPrimary else { return nil }
        return displays.first { $0["Display Identifier"] as? String == "Main" }
    }
}
