//
//  MissionControlDetector.swift
//  ClangNotch
//
//  Mission Control / App Exposé / Launchpad가 화면에 떠 있는지 감지한다. 이들은
//  디스플레이 맨 위에 Spaces 띠를 놓는데, 바로 노치 패널이 있는 자리다. Space를
//  잡으려고 손을 뻗으면 노치가 호버로 열리고 그 클릭을 삼켜 버린다.
//

import AppKit
import CoreGraphics

enum MissionControlDetector {
    /// `frontmostApplication`은 Mission Control이 열려도 바뀌지 않는다(측정: 이전 앱이 계속
    /// 최전면). 그래서 흔히 하는 그 검사는 여기서 쓸모가 없다.
    ///
    /// Dock 자체 창도 도움이 안 된다. Mission Control과, 호버로 드러난 자동 숨김 Dock은
    /// 같은 Dock 창(layer 20, 전체 화면)을 보여 주므로, 이를 기준으로 삼으면 커서가 Dock에
    /// 닿을 때마다 노치가 숨었다.
    ///
    /// Mission Control만 추가하는 것: 양의 layer에 있는 전체 너비 `WindowManager` 창(19 = 오버레이,
    /// 14 = Spaces 띠, macOS 27.0에서 측정). Stage Manager의 띠는 layer 0에 있으므로
    /// 해당하지 않는다.
    @MainActor static func isActive() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastRead, now - last.at < reuseFor { return last.active }
        let active = readWindowList()
        lastRead = (now, active)
        return active
    }

    /// 커서 확인은 노치 위에서 마우스가 움직일 때마다 묻고, 읽을 때마다 WindowServer 의 창 목록 전체를 복사한다:
    /// 이만큼 최근에 읽은 결과가 대신 답한다(업스트림 ec87ec2).
    private static let reuseFor: TimeInterval = 0.25
    @MainActor private static var lastRead: (at: TimeInterval, active: Bool)?

    private static func readWindowList() -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let screenWidth = NSScreen.screens.map(\.frame.width).min() ?? 0
        return windows.contains { window in
            let bounds = window[kCGWindowBounds as String] as? [String: Any]
            return (window[kCGWindowOwnerName as String] as? String) == "WindowManager"
                && (window[kCGWindowLayer as String] as? Int ?? 0) > 0
                && (bounds?["Width"] as? Double ?? 0) >= screenWidth
        }
    }
}
