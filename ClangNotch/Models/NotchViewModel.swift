// NotchViewModel.swift
// 노치 상태와 애니메이션용 뷰 모델

import SwiftUI
import Combine

enum NotchState {
    case closed
    case open
    case peeking
}

@MainActor
final class NotchViewModel: ObservableObject {
    @Published private(set) var notchState: NotchState = .closed
    @Published var notchSize: CGSize
    @Published var closedNotchSize: CGSize
    /// 카메라 하우징이 없는 화면(덮개 닫힘, 외장 디스플레이)에서는 false: 거기서는 가릴 것이
    /// 없으므로 뷰가 유휴 표면을 지우지 않고 계속 그린다.
    @Published private(set) var hasPhysicalNotch = (NotchDetector.notchScreen?.safeAreaInsets.top ?? 0) > 0
    /// 열린 패널이나 드롭다운에서 접히는 동작이 아직 물리적 노치로 이동하는 동안 true.
    /// 표면은 도착할 때까지 계속 그려지며, 닫힌 노치 해제 효과로
    /// 이동 도중에 축소돼 사라지지 않는다.
    @Published private(set) var isSettlingClosed = false
    /// 열림이 끝 크기에 닿은 뒤 true: 노치 밖에 매달리는 것(탭 독)을 위해. 노치가 아직 커지는 동안
    /// 넣으면 가장자리보다 먼저 제자리에 서 있었다.
    @Published private(set) var isOpenSettled = false
    private var openCount = 0
    private var settleTask: Task<Void, Never>?

    private var animationSpring: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .interactiveSpring(response: 0.38, dampingFraction: 0.8, blendDuration: 0)
            : notchOpenSpring
    }
    private var peekTask: Task<Void, Never>?
    private var closedPresentationWidth: CGFloat
    private var hasMeasuredClosedPresentation = false

    init() {
        let size = getClosedNotchSize()
        self.notchSize = size
        self.closedNotchSize = size
        self.closedPresentationWidth = size.width

        // 디스플레이가 바뀌거나(외장 연결/해제)
        // 다른 디스플레이가 선택되면 노치 모양을 다시 계산한다.
        for name in [NSApplication.didChangeScreenParametersNotification, .notchDisplayDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    self?.recomputeNotchSize()
                }
            }
        }
    }

    private func recomputeNotchSize() {
        let size = getClosedNotchSize()
        closedNotchSize = size
        hasPhysicalNotch = (NotchDetector.notchScreen?.safeAreaInsets.top ?? 0) > 0
        if notchState == .closed {
            notchSize = CGSize(width: max(size.width, closedPresentationWidth), height: size.height)
        }
    }

    /// 닫힌 날개는 콘텐츠 크기를 따른다. 렌더링된 바깥 너비를
    /// 카메라 너비 대신 다음 크기 조절 애니메이션의 실제 시작점으로 유지한다.
    func updateClosedPresentationWidth(_ width: CGFloat) {
        guard notchState == .closed else { return }
        let measuredWidth = max(closedNotchSize.width, width)
        guard abs(measuredWidth - closedPresentationWidth) > 0.5 else { return }
        closedPresentationWidth = measuredWidth

        if hasMeasuredClosedPresentation {
            withAnimation(closedWingResizeAnimation) {
                notchSize = CGSize(width: measuredWidth, height: closedNotchSize.height)
            }
        } else {
            hasMeasuredClosedPresentation = true
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                notchSize = CGSize(width: measuredWidth, height: closedNotchSize.height)
            }
        }
    }

    /// 닫힌 표면이 카메라 속으로 줄어들고 나면 보이지 않는
    /// 레이아웃을 초기화해 다음 등장이 물리적 노치 너비에서 시작하게 한다.
    func resetClosedPresentationAfterDismiss() {
        guard notchState == .closed else { return }
        closedPresentationWidth = closedNotchSize.width
        hasMeasuredClosedPresentation = false
        notchSize = closedNotchSize
    }

    func open(size: CGSize = openNotchSize) {
        peekTask?.cancel()
        endSettling()
        // 이미 열려 있으면 크기만 바꾼다: 다시 여는 것으로 치면 독이 사라졌다 다시 뜬다.
        guard notchState != .open else {
            withAnimation(animationSpring) { notchSize = size }
            return
        }
        openCount += 1
        let opening = openCount
        isOpenSettled = false
        // 애니메이션 트랜잭션 안에서 상태를 바꿔 헤더/콘텐츠 교체가
        // 튀지 않고 크기 조절과 함께 크로스페이드된다.
        withAnimation(animationSpring) {
            notchState = .open
            notchSize = size
        }
        // `animationSpring` 과 같은 조건: 동작 줄이기에서는 그쪽 스프링의 도착 시각.
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let arrival = still ? springArrival(response: 0.38, damping: 0.8)
                            : springArrival(response: notchOpenResponse, damping: notchOpenDamping)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(arrival))
            guard let self, self.openCount == opening, self.notchState == .open else { return }
            withAnimation(.easeOut(duration: 0.15)) { self.isOpenSettled = true }
        }
    }

    func resizeOpen(to size: CGSize) {
        guard notchState == .open else { return }
        withAnimation(animationSpring) { notchSize = size }
    }

    /// 드롭다운 크기를 제자리에서 조절한다; `peek`와 달리 `maximumPeekHeight`를 넘을 수 있다.
    func resizePeek(to size: CGSize) {
        guard notchState == .peeking else { return }
        withAnimation(animationSpring) { notchSize = size }
    }

    /// 노치가 지금 접히는 방식; 뷰는 같은 곡선으로 크기를 애니메이션한다.
    private(set) var closeAnimation = notchCloseAnimation
    /// 그 접힘이 걸리는 시간.
    private(set) var closeDuration = notchCloseDuration

    func close() {
        peekTask?.cancel()
        collapseToClosed()
    }

    /// 드롭다운을 접는다 (`dropdownFoldAnimation`); 열린 노치는 여전히 `close()`로 닫힌다.
    func fold() {
        peekTask?.cancel()
        collapseToClosed(animation: dropdownFoldAnimation, duration: dropdownFoldDuration)
    }

    private func collapseToClosed(animation: Animation = notchCloseAnimation, duration: TimeInterval = notchCloseDuration) {
        let wasExpanded = notchState != .closed
        closeAnimation = animation
        closeDuration = duration
        withAnimation(animation) {
            notchSize = CGSize(width: closedPresentationWidth, height: closedNotchSize.height)
            notchState = .closed
            isOpenSettled = false
            if wasExpanded { isSettlingClosed = true }
        }
        guard wasExpanded else { return }
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.isSettlingClosed = false
        }
    }

    private func endSettling() {
        settleTask?.cancel()
        isSettlingClosed = false
    }

    /// 알림을 보여 주려고 노치를 잠깐 펼쳤다가 닫힌 상태로 돌린다
    func peek(duration: TimeInterval?, additionalHeight: CGFloat = 60, width: CGFloat = questionNotchWidth) {
        guard notchState != .open else { return }

        peekTask?.cancel()
        endSettling()

        // 더 작은 "peek" 크기로 확장
        let peekSize = CGSize(
            width: width,
            height: min(maximumPeekHeight, closedNotchSize.height + additionalHeight)
        )

        withAnimation(animationSpring) {
            notchState = .peeking
            isOpenSettled = false
            notchSize = peekSize
        }

        if let duration {
            peekTask = Task {
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }

                await MainActor.run { collapseToClosed() }
            }
        }
    }
}
