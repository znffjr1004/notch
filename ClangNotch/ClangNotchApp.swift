import SwiftUI

@main
struct ClangNotchApp: App {
    @NSApplicationDelegateAdaptor(ClangNotchAppDelegate.self) var appDelegate

    // 모든 것이 노치 패널과 메뉴 막대 항목 안에 있다. 설정 창은
    // `ClangNotchAppDelegate.showSettingsWindow`다. 액세서리 앱에는 이것을 여는 ⌘,가 없다.
    var body: some Scene {
        Settings { EmptyView() }
    }
}
