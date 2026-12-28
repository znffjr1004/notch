// NotchSizing.swift
// 노치 UI용 크기 상수와 헬퍼

import SwiftUI

// MARK: - 고정 크기

/// 창 주변의 그림자 패딩
let shadowPadding: CGFloat = 20

/// 닫힌 상태의 글로우가 온전히 그려지도록 하는 추가 하단 여백
let closedNotchGlowPadding: CGFloat = 24

/// 모든 확장 탭이 공유하는 고정 외곽 크기.
let openNotchSize: CGSize = .init(width: 600, height: 540)
let questionNotchWidth: CGFloat = 420
/// 세션 화면은 단계 목록과 diff를 나란히 놓기 위해 열린 노치를 넓힌다.
let sessionDetailNotchSize: CGSize = .init(width: 720, height: openNotchSize.height)
/// 열린 노치 아래 매달린 탭 독까지의 틈과 독의 높이(탭 40, 위아래 여백 4).
let tabDockGap: CGFloat = 8
let tabDockHeight: CGFloat = 48
/// 통계는 카드가 스크롤 없이 들어가는 높이까지, 화면이 독과 Dock 위로 내주는 만큼만.
@MainActor
func statisticsNotchSize(screen: NSScreen? = NotchDetector.notchScreen) -> CGSize {
    let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1512, height: 982)
    let room = min(frame.maxY - (screen?.visibleFrame.minY ?? 0), windowSize.height) - tabDockGap - tabDockHeight - shadowPadding
    return CGSize(width: min(950, frame.width), height: min(statisticsNotchHeight, max(room, openNotchSize.height)))
}
let statisticsNotchHeight: CGFloat = 720
/// 권한·완료 드롭다운: 명령, 경로, 답변은 420pt 알림보다 공간이 더 필요하다.
let permissionNotchWidth: CGFloat = 520
let maximumPeekHeight: CGFloat = 340
/// 질문 드롭다운의 확대 버튼 뒤: 화면 가로의 절반쯤, 세로의 5분의 3쯤,
/// 선택지가 긴 Claude 질문도 스크롤 없이 읽히도록.
@MainActor
func expandedQuestionSize(screen: NSScreen? = NotchDetector.notchScreen) -> CGSize {
    let frame = screen?.frame.size ?? CGSize(width: 1512, height: 982)
    return CGSize(width: min(1100, (frame.width * 0.55).rounded()),
                  height: min(700, (frame.height * 0.62).rounded()))
}
// 안쪽 어깨는 16pt 콘텐츠 여백 앞에서 19pt를 차지한다.
let expandedNotchInset: CGFloat = 35

/// 닫힌 노치로 접힐 때. 스프링이 아니라 목표에서 정확히 멈추는 곡선:
/// 0.8 스프링은 물리적 노치 안쪽으로 넘어갔다 되튕겼고, 임계
/// 감쇠 곡선은 마지막 몇 포인트를 너무 느리게 기어서 안쪽으로 두 번째의 더 느린 밀기처럼 읽혔다.
let notchCloseDuration: TimeInterval = 0.3
let notchCloseAnimation = Animation.timingCurve(0.25, 0.8, 0.35, 1, duration: notchCloseDuration)

/// 사라지는 드롭다운: 더 느리고 양 끝에서 이징한다. `notchCloseAnimation`으로는 처음 몇 프레임에
/// 높이의 80%를 잃어 잘려 나간 것처럼 읽혔다.
let dropdownFoldDuration: TimeInterval = 0.45
let dropdownFoldAnimation = Animation.timingCurve(0.4, 0, 0.2, 1, duration: dropdownFoldDuration)

/// 새 라벨에 맞춰 닫힌 날개가 커지거나 줄어들 때. 검은 표면, 글로우,
/// 날개 콘텐츠가 모두 이 한 곡선을 쓰므로 콘텐츠가 가장자리보다 먼저 도착하지 않는다.
let closedWingResizeAnimation = Animation.timingCurve(0.22, 0.7, 0.25, 1, duration: 0.3)

/// 드롭다운이 열리고 내려올 때는 살짝 넘쳤다가 안정된다 — 노치는 나갈 때
/// 탄력 있고 돌아올 때는 깔끔하다 (`notchCloseAnimation`).
let notchOpenSpring = Animation.spring(response: notchOpenResponse, dampingFraction: notchOpenDamping)
let notchOpenResponse = 0.5
let notchOpenDamping = 0.72

/// 덜 감쇠된 스프링이 넘치기 전에 처음 목표에 닿는 시각: `notchOpenSpring` 은 0.27초이고,
/// 완전히 멈추는 것은 그 뒤 약 0.3초다(업스트림 ab31232).
func springArrival(response: Double, damping: Double) -> TimeInterval {
    let ratio = (1 - damping * damping).squareRoot()
    let angular = 2 * Double.pi / response * ratio
    return (Double.pi - atan(ratio / damping)) / angular
}

/// 열린 툴바 높이. 뷰는 이 툴바 위에 물리적 노치 높이를 따로 확보해
/// 카메라 하우징이 컨트롤을 가리지 않게 한다.
let openHeaderHeight: CGFloat = 56

/// 창 크기 (그림자 패딩 포함)
// 투명한 호스팅 창은 닫힌 날개와 그림자도 담는다.
// 그 크기가 보이는 표면이나 클릭 통과 영역을 정해서는 안 된다.
// 가장 넓은 표면 `expandedQuestionSize`와 가장 높은 통계를 그 아래 탭 독까지 담는다: 창을 벗어난 독은 잘리고 눌리지 않는다.
let windowSize: CGSize = .init(width: 1140, height: statisticsNotchHeight + tabDockGap + tabDockHeight + shadowPadding)

/// 열린/닫힌 상태의 모서리 반경
let cornerRadiusInsets = (
    opened: (top: CGFloat(19), bottom: CGFloat(24)),
    closed: (top: CGFloat(6), bottom: CGFloat(14))
)

// MARK: - 동적 크기

/// 화면의 닫힌 노치 크기를 구한다
@MainActor
func getClosedNotchSize(screen: NSScreen? = nil) -> CGSize {
    let selectedScreen = screen ?? NotchDetector.notchScreen

    var notchHeight: CGFloat = 32
    var notchWidth: CGFloat = 185

    if let screen = selectedScreen {
        // 보조 영역에서 노치 너비를 계산
        if let topLeftPadding = screen.auxiliaryTopLeftArea?.width,
           let topRightPadding = screen.auxiliaryTopRightArea?.width {
            notchWidth = screen.frame.width - topLeftPadding - topRightPadding
        }

        // 세이프 에리어나 메뉴 막대에서 높이를 구함
        if screen.safeAreaInsets.top > 0 {
            // 노치가 있는 Mac
            notchHeight = screen.safeAreaInsets.top
        } else {
            // 노치가 없는 Mac - 메뉴 막대 높이 사용
            notchHeight = screen.frame.maxY - screen.visibleFrame.maxY
            if notchHeight < 24 { notchHeight = 32 }
        }
    }

    return CGSize(width: notchWidth, height: notchHeight)
}
