//
//  FullScreenDetector.swift
//  ClangNotch
//
//  Detects whether the active Space is a full-screen Space via private SkyLight (CGS)
//  APIs. A full-screen app lives on its own Space whose "type" is 4 — `visibleFrame`
//  / window-list checks don't work across Spaces, but this does.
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

    /// Full-screen Space type returned by CGS.
    private static let fullScreenSpaceType = 4

    /// True if the Space currently shown on the notch's display is a full-screen Space.
    /// Full-screen apps on *other* displays are ignored, so a full-screen window on a
    /// secondary monitor no longer hides the notch.
    static func isFullScreenActive() -> Bool {
        guard connID != 0, let copySpaces,
              let displays = copySpaces(connID)?.takeRetainedValue() as? [[String: Any]]
        else { return false }

        let screen = NotchDetector.notchScreen
        guard let entry = notchSpaceEntry(displays, uuid: screen?.displayUUID, isPrimary: screen == NSScreen.screens.first),
              let current = entry["Current Space"] as? [String: Any] else { return false }
        return (current["type"] as? Int) == fullScreenSpaceType
    }

    /// The CGS entry for the notch's display: the one with its UUID. Without it, "Main" — the
    /// only entry when displays share their Spaces (System Settings › Desktop & Dock), and the
    /// primary's in some setups. A display whose UUID couldn't be read only takes "Main" when it
    /// is the primary: with Spaces per display, "Main" is someone else's Space.
    static func notchSpaceEntry(_ displays: [[String: Any]], uuid: String?, isPrimary: Bool) -> [String: Any]? {
        if let uuid, let entry = displays.first(where: { $0["Display Identifier"] as? String == uuid }) {
            return entry
        }
        guard uuid != nil || isPrimary else { return nil }
        return displays.first { $0["Display Identifier"] as? String == "Main" }
    }
}
