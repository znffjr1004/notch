import ApplicationServices
import Foundation

/// macOS는 활성 이벤트 탭이 너무 오래 기다리게 할 때와, 앱이 손쉬운 사용 권한을 잃었을 때 탭을 끈다.
/// 앞의 경우엔 바로 다시 켜는 게 맞지만, 뒤의 경우에 다시 켜면 맥 전체의 키보드와 마우스가 먹통이 된다:
/// 모든 이벤트가 다시 탭을 기다리고, macOS가 포기하면 또 켜지기를 ClangNotch가 끝날 때까지 되풀이한다
/// (업스트림 2026-11-19: 손쉬운 사용 목록에서 앱을 지웠다가 "+"로 다시 넣을 때). 그래서 꺼진 탭은
/// 손쉬운 사용이 아직 허용될 때만 다시 켜고, 아니면 입력을 붙잡는 탭을 모두 내린다.
enum EventTapRecovery {
    /// 탭 콜백이 `.tapDisabledByTimeout` 또는 `.tapDisabledByUserInput`을 받았을 때 부른다.
    static func tapWasDisabled(_ tap: CFMachPort?) {
        guard let tap else { return }
        if AXIsProcessTrusted() {
            CGEvent.tapEnable(tap: tap, enable: true)
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { KeyboardLockManager.shared.accessibilityLost() }
            }
        }
    }
}
