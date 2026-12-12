import AppKit
import Metal
import QuartzCore

/// Stage Manager 전환 중에도 노치가 계속 애니메이션되게 하는 보이지 않는 1pt Metal 레이어.
///
/// Stage Manager가 스테이지를 바꾸는 동안 WindowServer는 다른 앱 창의 새 프레임을 보여 주지
/// 않는다. 앱이 계속 그리고 있어도 앱을 바꿀 때마다 글로우가 0.1–0.7초 멈췄다(2026-10-30
/// 측정). drawable을 present한 적 있는 Metal 레이어를 가진 창은 여기서 제외되며, 그 안의
/// 나머지도 마찬가지다. 투명한 present 한 번이면 충분하다. 레벨, collection behavior,
/// 비공개 CGS space는 모두 차이가 없었다.
final class StageSwitchKeepalive: NSView {
    private let metalLayer = CAMetalLayer()
    private let queue: MTLCommandQueue?

    override init(frame: NSRect) {
        let device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        super.init(frame: frame)
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.drawableSize = CGSize(width: 2, height: 2)
        layer = metalLayer
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        presentClearFrame()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        presentClearFrame()
    }

    /// present 할 때마다 Metal 이 GPU 메모리 약 68MB 를 1초쯤 잡는다: 창이 처음 보일 때 부르고, 애니메이션마다
    /// 부르지 않는다(에어팟·미디어 드롭다운 패널은 첫 드롭에서 한 번).
    func presentClearFrame() {
        guard window != nil, let queue, let drawable = metalLayer.nextDrawable(),
              let buffer = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        buffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
