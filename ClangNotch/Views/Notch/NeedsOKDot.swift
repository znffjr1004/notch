import SwiftUI

/// 오른쪽 윙의 "Needs OK" 앞의 주황색 점으로, 도구가 승인을 기다리는 동안 숨 쉰다.
struct NeedsOKDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 숨겨진 노치(전체 화면 앱, Mission Control)는 알파 0일 뿐이고, 반복되는 애니메이션은
    /// 거기서도 계속 그려진다: 노치가 돌아올 때까지 쉬게 한다.
    @ObservedObject private var ui = UICoordinator.shared
    @State private var bright = false

    var body: some View {
        Circle()
            .fill(Color.orange)
            .frame(width: 8, height: 8)
            .scaleEffect(bright ? 1.2 : 0.9)
            .opacity(bright ? 1 : 0.6)
            .onAppear { breathe(ui.isVisible) }
            .onChange(of: ui.isVisible) { _, visible in breathe(visible) }
    }

    private func breathe(_ on: Bool) {
        if on {
            // 동작 줄이기에서는 밝은 프레임을 유지한다.
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                bright = true
            }
        } else {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { bright = false }
        }
    }
}
