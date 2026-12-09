import AppKit
import SwiftUI

/// 둘러싼 스크롤 뷰를 macOS의 얇은 오버레이 스크롤러로 바꾼다. 마우스가 연결되어 있으면
/// `.scrollIndicators(.visible)`가 넓은 레거시 스크롤러를 그려서 질문 드롭다운이
/// 비좁아졌다. 스크롤 뷰의 내용물에 붙인다.
struct ThinScrollers: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        // 스크롤 뷰는 이 뷰가 계층에 들어온 뒤에야 이를 받아들인다.
        DispatchQueue.main.async {
            guard let scrollView = view.enclosingScrollView, scrollView.scrollerStyle != .overlay else { return }
            scrollView.scrollerStyle = .overlay
            scrollView.scrollerKnobStyle = .light
        }
    }
}
