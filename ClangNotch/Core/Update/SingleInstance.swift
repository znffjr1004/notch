import AppKit

/// 한 번에 ClangNotch 하나: 설치된 릴리스 옆에서 베타를 열면 둘이 함께 돌아 노치 두 개와 훅
/// 수신기 두 개가 생겼다(사용자 제보, 2026-11-14). 새 버전이 남는다: 더 새로운 복사본은 이미
/// 실행 중인 쪽에 종료를 요청하고, 더 오래됐거나 같은 버전이면 실행 중인 쪽을 앞으로 가져오고
/// 자신은 종료한다. 릴리스 빌드에만 적용하므로, 다른 작업이 나란히 돌리는 개발 복사본은
/// 건드리지 않는다.
enum SingleInstance {
    /// 실행 시, 무엇이든 시작하기 전. 이 복사본이 종료해야 하면 true.
    @MainActor
    static func thisCopyShouldQuit() -> Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .first(where: { $0.processIdentifier != me && !$0.isTerminated }) else { return false }
        let theirs = other.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }
        let mine = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        guard let theirs, AppVersion(mine) > AppVersion(theirs) else {
            other.activate()
            return true
        }
        // 여기가 더 새롭다: 다른 쪽이 나간다. 종료하고 나면 그 포트(4318)와 노치가 비워진다.
        other.terminate()
        let deadline = Date().addingTimeInterval(5)
        while !other.isTerminated, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }
}
