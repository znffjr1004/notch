import AppKit
import SwiftUI

// 작업 중 애니메이션 4개(업스트림 a416cc5)의 실제 레이어 클래스를 띄워, 상태마다 붙는 애니메이션 키·값·주기와 정지 조건을 본다.
// 화면 픽셀과 CPU 는 여기서 볼 수 없다(사람 확인).
var failures = 0
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); failures += 1 } }
func keys(_ l: CALayer) -> Set<String> { Set(l.animationKeys() ?? []) }
func near(_ a: CGFloat, _ b: CGFloat, _ eps: CGFloat = 0.01) -> Bool { abs(a - b) < eps }

@main @MainActor
struct CoreAnimationLayerChecks {
    static func main() {
        _ = NSApplication.shared
        statusDot(); sweptText(); closedTrack(); tracingOutline()
        exit(failures == 0 ? 0 : 1)
    }

    // D: StatusDotView
    static func statusDot() {
        let quiet = NSColor.white.withAlphaComponent(0.35)
        let v = StatusDotView(frame: NSRect(x: 0, y: 0, width: StatusDotView.side, height: StatusDotView.side))
        v.layout()
        let dot = v.layer!.sublayers![0]
        check(near(dot.bounds.width, 7) && near(dot.position.x, 9.5), "StatusDot_layout_7ptDotCentredIn19ptView")
        v.update(.init(active: false, color: .systemOrange, secondary: nil, quiet: quiet, still: false))
        check(keys(dot).isEmpty && dot.backgroundColor == quiet.cgColor && dot.shadowOpacity == 0,
              "StatusDot_inactive_quietFillNoGlowNoAnimation")
        v.update(.init(active: true, color: .systemOrange, secondary: nil, quiet: quiet, still: false))
        let op = dot.animation(forKey: "opacity") as? CABasicAnimation
        check(keys(dot) == ["opacity", "shadowOpacity"] && op?.duration == 1.2 && op?.autoreverses == true
              && (op?.fromValue as? Double) == 1.0 && (op?.toValue as? Double) == 0.55 && (op?.timeOffset ?? -1) < 2.4,
              "StatusDot_activeSingleAgent_breathes1to0.55Over2.4s")
        check(dot.backgroundColor == NSColor.systemOrange.cgColor, "StatusDot_active_fillIsAgentColour")
        v.update(.init(active: true, color: .systemOrange, secondary: .systemBlue, quiet: quiet, still: false))
        check(keys(dot) == ["opacity", "shadowOpacity", "backgroundColor", "shadowColor"]
              && (dot.animation(forKey: "backgroundColor") as? CABasicAnimation)?.duration == 3,
              "StatusDot_activeTwoAgents_coloursCycleOver6s")
        v.update(.init(active: true, color: .systemOrange, secondary: .systemBlue, quiet: quiet, still: true))
        check(keys(dot).isEmpty && dot.opacity == 1 && near(CGFloat(dot.shadowOpacity), 0.8),
              "StatusDot_reduceMotion_stillFullDotWithGlow")
        // 같은 설정이 다시 와도(SwiftUI 가 updateNSView 를 자주 부른다) 숨 쉬기를 처음부터 다시 걸지 않는다.
        let breathing = StatusDotView.Config(active: true, color: .systemOrange, secondary: nil, quiet: quiet, still: false)
        v.update(breathing)
        let firstOffset = (dot.animation(forKey: "opacity") as? CABasicAnimation)?.timeOffset
        Thread.sleep(forTimeInterval: 0.05)
        v.update(breathing)
        check(firstOffset != nil && (dot.animation(forKey: "opacity") as? CABasicAnimation)?.timeOffset == firstOffset,
              "StatusDot_sameConfig_noRestart")
    }

    // C: SweptTextView
    static func sweptText() {
        let v = SweptTextView(frame: NSRect(x: 0, y: 0, width: 80, height: 14)); v.layout()
        let g = v.layer!.sublayers![0] as! CAGradientLayer
        check(g.mask != nil, "SweptText_mask_textMaskOnGradient")
        let c = [NSColor.red.cgColor, NSColor.white.cgColor, NSColor.red.cgColor]
        v.update(.init(colors: c, secondary: nil, still: false))
        let sp = g.animation(forKey: "startPoint") as? CABasicAnimation
        check(keys(g) == ["startPoint", "endPoint"] && sp?.duration == 3
              && (sp?.fromValue as? NSValue)?.pointValue == CGPoint(x: -0.55, y: 0.5)
              && (sp?.toValue as? NSValue)?.pointValue == CGPoint(x: 1.05, y: 0.5),
              "SweptText_singleAgent_bandTravels-0.55to1.05Over3s")
        v.update(.init(colors: c, secondary: [NSColor.blue.cgColor, NSColor.white.cgColor, NSColor.blue.cgColor], still: false))
        check(keys(g) == ["startPoint", "endPoint", "colors"], "SweptText_twoAgents_coloursAlsoCycle")
        v.update(.init(colors: c, secondary: nil, still: true))
        check(keys(g).isEmpty && near(g.startPoint.x, 0.25) && near(g.endPoint.x, 0.75),
              "SweptText_reduceMotion_bandHeldAtPhase0.5")
    }

    // A: ClosedToolTrackView
    static func closedTrack() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 32), styleMask: .borderless,
                              backing: .buffered, defer: true)
        let v = ClosedToolTrackView(frame: NSRect(x: 220, y: 4, width: 100, height: 24))
        window.contentView!.addSubview(v)
        let fade = WingFade(notchWidth: 180)
        v.update(.init(color: .orange, rail: NSColor.white.withAlphaComponent(0.1), held: false, still: false, maxFrameRate: 0, fade: fade))
        v.layout()
        let rail = v.layer!.sublayers![0]; let runner = rail.sublayers![0]
        let t = runner.animation(forKey: "travel") as? CABasicAnimation
        check(near(rail.frame.height, 1.5) && rail.frame.minY == 0 && near(runner.bounds.width, 35),
              "ClosedTrack_layout_1.5ptRailAtBottomSegment35pct")
        check(t != nil && (t?.fromValue as? CGFloat).map { near($0, -35) } == true
              && (t?.toValue as? CGFloat).map { near($0, 100) } == true && t?.duration == 1.4
              && (t?.timeOffset ?? -1) >= 0 && (t?.timeOffset ?? 9) < 1.4 && t?.preferredFrameRateRange == .default,
              "ClosedTrack_running_segmentTravels-35to100Over1.4s")
        check(v.layer!.mask == nil, "ClosedTrack_noHover_noFadeMask")
        v.update(.init(color: .orange, rail: NSColor.white.withAlphaComponent(0.1), held: false, still: false, maxFrameRate: 30, fade: fade))
        check((runner.animation(forKey: "travel") as? CABasicAnimation)?.preferredFrameRateRange.maximum == 30,
              "ClosedTrack_batterySaver_capped30fps")
        v.update(.init(color: .orange, rail: NSColor.white.withAlphaComponent(0.1), held: true, still: false, maxFrameRate: 30, fade: fade))
        let x = runner.position.x
        check(keys(runner).isEmpty && x >= -35 + 0.26 * 135 - 0.01 && x <= -35 + 0.74 * 135 + 0.01,
              "ClosedTrack_held_segmentStopsWholeWithin0.26to0.74 (x=\(x))")
        // 멈추는 순간의 위상은 시계에서 나온다: 한 주기(1.4초) 동안 여러 번 멈춰 양 끝 근처에서 멈춘 경우도 본다.
        // 멈춘 자리는 멈춘 순간의 시계 위상(양 끝은 잘라 온전하게)이다: 만들 때의 위상에 머물면 안 된다.
        func heldX(_ phase: Double) -> CGFloat { -35 + CGFloat(min(max(phase, 0.26), 0.74)) * 135 }
        func clockPhase() -> Double { Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4 }
        var outside: [CGFloat] = []
        var stale: [CGFloat] = []
        for _ in 0..<16 {
            v.update(.init(color: .orange, rail: NSColor.white.withAlphaComponent(0.1), held: false, still: false, maxFrameRate: 30, fade: fade))
            Thread.sleep(forTimeInterval: 0.1)
            let before = clockPhase()
            v.update(.init(color: .orange, rail: NSColor.white.withAlphaComponent(0.1), held: true, still: false, maxFrameRate: 30, fade: fade))
            let after = clockPhase()
            let x = runner.position.x
            if x < -35 + 0.26 * 135 - 0.01 || x > -35 + 0.74 * 135 + 0.01 { outside.append(x) }
            if abs(x - heldX(before)) > 2 && abs(x - heldX(after)) > 2 { stale.append(x) }
        }
        check(outside.isEmpty, "ClosedTrack_heldAtAnyPhase_segmentStaysWhole (outside=\(outside))")
        check(stale.isEmpty, "ClosedTrack_held_freezesAtPhaseOfHoldMoment (stale=\(stale))")
        v.update(.init(color: .orange, rail: NSColor.white.withAlphaComponent(0.1), held: false, still: true, maxFrameRate: 30, fade: fade))
        check(keys(runner).isEmpty, "ClosedTrack_reduceMotionOrHidden_noAnimation")
        v.update(.init(color: .orange, rail: NSColor.white.withAlphaComponent(0.1), held: false, still: false, maxFrameRate: 0,
                       fade: WingFade(notchWidth: 180, left: 0, right: 1)))
        let m = v.layer!.mask as? CAGradientLayer
        let alphas = (m?.colors as? [CGColor])?.map { $0.alpha } ?? []
        check(m != nil && alphas.contains { $0 < 0.1 } && alphas.contains { $0 > 0.99 } && keys(runner) == ["travel"],
              "ClosedTrack_rightWingHovered_fadeMaskStepsAside (alphas=\(alphas.map { (($0 * 100).rounded()) / 100 }))")
        v.update(.init(color: .orange, rail: NSColor.white.withAlphaComponent(0.1), held: false, still: false, maxFrameRate: 0, fade: fade))
        let back = ((m?.colors as? [CGColor]) ?? []).map { $0.alpha }
        check(!back.isEmpty && back.allSatisfy { $0 > 0.99 } && keys(runner) == ["travel"],
              "ClosedTrack_hoverEnds_fadeMaskGoesOpaqueAgain (alphas=\(back))")
        v.setFrameSize(NSSize(width: 200, height: 24))
        v.layout()
        let wider = runner.animation(forKey: "travel") as? CABasicAnimation
        check((wider?.fromValue as? CGFloat).map { near($0, -70) } == true && (wider?.toValue as? CGFloat).map { near($0, 200) } == true,
              "ClosedTrack_widthChanges_travelSpansNewWidth")
    }

    // B: TracingGlowOutlineView
    static func tracingOutline() {
        let v = TracingGlowOutlineView(frame: NSRect(x: 0, y: 0, width: 200, height: 40)); v.layout()
        let rim = v.layer!.sublayers![0], trace = v.layer!.sublayers![1], spinner = trace.sublayers![0] as! CAGradientLayer
        let since = Date().addingTimeInterval(-1.5)
        v.update(.init(cornerRadius: 9, color: .orange, since: since, reduceMotion: false, hidden: false, maxFrameRate: 0))
        let turn = spinner.animation(forKey: "turn") as? CABasicAnimation
        check(turn?.duration == 3 && abs((turn?.timeOffset ?? 0) - 1.5) < 0.1 && spinner.type == .conic
              && spinner.locations == [0, 0.75, 0.9, 1] && trace.isGeometryFlipped && trace.mask != nil,
              "TracingOutline_working_conicTurns3sPhaseFromSince")
        check(rim.borderWidth == 1.5 && rim.borderColor?.alpha.distance(to: 0.22) ?? 1 < 0.01 && rim.cornerRadius == 9,
              "TracingOutline_rim_1.5pt22pct")
        check(near(spinner.bounds.width, (200 * 200 + 40 * 40).squareRoot() + 2) && spinner.position == CGPoint(x: 100, y: 20),
              "TracingOutline_layout_spinnerCoversRowDiagonal")
        v.update(.init(cornerRadius: 9, color: .orange, since: since, reduceMotion: true, hidden: false, maxFrameRate: 0))
        check(trace.isHidden && keys(spinner).isEmpty, "TracingOutline_reduceMotion_onlyRimNoTurn")
        v.update(.init(cornerRadius: 9, color: .orange, since: since, reduceMotion: false, hidden: true, maxFrameRate: 0))
        check(!trace.isHidden && keys(spinner).isEmpty, "TracingOutline_hiddenNotch_noTurn")
        v.update(.init(cornerRadius: 9, color: .orange, since: since, reduceMotion: false, hidden: false, maxFrameRate: 30))
        check((spinner.animation(forKey: "turn") as? CABasicAnimation)?.preferredFrameRateRange.maximum == 30,
              "TracingOutline_batterySaver_capped30fps")
        v.update(.init(cornerRadius: 9, color: .orange, since: Date().addingTimeInterval(-0.5), reduceMotion: false, hidden: false, maxFrameRate: 30))
        check(abs(((spinner.animation(forKey: "turn") as? CABasicAnimation)?.timeOffset ?? 9) - 0.5) < 0.1,
              "TracingOutline_sinceChanges_phaseFromNewSince")
    }
}
