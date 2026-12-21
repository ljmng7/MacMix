import AppKit
import SwiftUI

@main
struct PanelRevealTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()

        testTimingCurve()
        testTransitionInterpolationAndReversal()
        testLiveDisplayLinkAndWindowHeightSync()
        testLiveExpansionGroupHeightStability()
        print("All PanelReveal checks passed.")
    }

    private static func testTimingCurve() {
        precondition(PanelExpansionTiming.progress(after: -0.1) == 0, "negative elapsed should stay at 0")
        precondition(PanelExpansionTiming.progress(after: 0) == 0, "zero elapsed should stay at 0")
        precondition(PanelExpansionTiming.progress(after: PanelExpansionTiming.settleDuration) == 1,
                     "settleDuration should reach 1")

        var previous = 0.0
        for step in 1...30 {
            let elapsed = Double(step) * (PanelExpansionTiming.settleDuration / 31.0)
            let value = PanelExpansionTiming.progress(after: elapsed)
            precondition(value > previous && value < 1, "curve must increase monotonically without overshoot")
            previous = value
        }
        print("PASS: critically damped timing curve is monotonic")
    }

    private static func testTransitionInterpolationAndReversal() {
        let opening = PanelExpansionTransition<String>(from: [:], to: "a")
        precondition(opening.progress(after: 0).isEmpty, "opening at 0 has no active keys")
        let mid = opening.progress(after: 0.4)
        precondition(abs((mid["a"] ?? 0) - 0.4) < 1e-9, "opening tracks fraction")
        precondition(opening.progress(after: 1) == ["a": 1], "opening settles at 1")

        // Mid-way switch between two keys preserves complementary progress.
        let switching = PanelExpansionTransition<String>(from: ["a": 1], to: "b")
        let switchedMid = switching.progress(after: 0.35)
        let sum = (switchedMid["a"] ?? 0) + (switchedMid["b"] ?? 0)
        precondition(abs(sum - 1.0) < 1e-9, "switching keys must keep combined progress at 1")

        // Reversing mid-way starts from the current fraction rather than jumping.
        let reversing = PanelExpansionTransition<Bool>(from: [true: 0.45], to: nil)
        let reversed = reversing.progress(after: 0.5)
        precondition(abs((reversed[true] ?? 0) - 0.225) < 1e-9, "reversing interpolates from mid-flight state")
        precondition(reversing.progress(after: 1).isEmpty, "reversing settles empty")
        print("PASS: transition interpolation, key switching and mid-flight reversal")
    }

    @MainActor
    private static func testLiveDisplayLinkAndWindowHeightSync() {
        final class Model {
            var setExpanded: ((Bool) -> Void)?
        }

        struct HostPanel: View {
            @State var isExpanded = false
            let onReady: (@escaping (Bool) -> Void) -> Void
            let onHeight: (CGFloat) -> Void

            var body: some View {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Header").frame(height: 24)
                    PanelReveal(isExpanded: isExpanded, spacing: 12) {
                        Color.clear.frame(height: 120)
                    }
                    Text("Footer").frame(height: 24)
                }
                .frame(width: 320)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    onHeight(height.rounded(.up))
                }
                .onAppear {
                    onReady { isExpanded = $0 }
                }
            }
        }

        let model = Model()
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 400, width: 320, height: 48),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        var observedHeights: [CGFloat] = []
        var mismatches = 0

        let view = HostPanel(
            onReady: { setter in model.setExpanded = setter },
            onHeight: { height in
                observedHeights.append(height)
                let content = window.contentRect(forFrameRect: window.frame)
                let frame = window.frameRect(forContentRect: NSRect(
                    x: content.minX,
                    y: content.maxY - height,
                    width: content.width,
                    height: height
                ))
                window.setFrame(frame, display: false)
                let updated = window.contentRect(forFrameRect: window.frame).height
                if abs(updated - height) >= 0.5 {
                    mismatches += 1
                }
            }
        )

        let hosting = NSHostingView(rootView: view)
        window.contentView = hosting
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(model.setExpanded != nil, "host view must mount")

        // Expand and pump main run loop for CADisplayLink ticks.
        observedHeights.removeAll()
        model.setExpanded?(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))

        let expandedHeight = window.contentRect(forFrameRect: window.frame).height
        precondition(abs(expandedHeight - 180) < 0.5,
                     "expanded window height should settle at 180, got \(expandedHeight)")
        precondition(observedHeights.count >= 4,
                     "display link should drive intermediate frames, saw \(observedHeights.count)")
        for pair in zip(observedHeights, observedHeights.dropFirst()) {
            precondition(pair.1 >= pair.0, "expand height must increase monotonically: \(observedHeights)")
        }
        precondition(mismatches == 0, "window content height must match reported height on every frame")

        // Collapse and verify monotonic return to 48 without mismatches.
        observedHeights.removeAll()
        model.setExpanded?(false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))

        let collapsedHeight = window.contentRect(forFrameRect: window.frame).height
        precondition(abs(collapsedHeight - 48) < 0.5,
                     "collapsed window height should settle at 48, got \(collapsedHeight)")
        precondition(observedHeights.count >= 4,
                     "collapse display link should drive intermediate frames, saw \(observedHeights.count)")
        for pair in zip(observedHeights, observedHeights.dropFirst()) {
            precondition(pair.1 <= pair.0, "collapse height must decrease monotonically: \(observedHeights)")
        }
        precondition(mismatches == 0, "collapse window height must match on every frame")

        // Mid-flight reversal: start expanding, reverse at ~0.12s, verify clean settle back to 48.
        observedHeights.removeAll()
        model.setExpanded?(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        let midHeight = window.contentRect(forFrameRect: window.frame).height
        precondition(midHeight > 48 && midHeight < 180,
                     "should be mid-flight at 0.12s, got \(midHeight)")
        model.setExpanded?(false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))
        let afterReversalHeight = window.contentRect(forFrameRect: window.frame).height
        precondition(abs(afterReversalHeight - 48) < 0.5,
                     "reversed collapse should settle at 48, got \(afterReversalHeight)")
        precondition(mismatches == 0, "mid-flight reversal must keep window height synchronized")

        window.close()
        print("PASS: live PanelDisplayLink, synchronous NSWindow height sync, and mid-flight reversal")
    }

    @MainActor
    private static func testLiveExpansionGroupHeightStability() {
        final class Model {
            var setExpandedKey: ((String?) -> Void)?
        }

        struct GroupHost: View {
            @State var expandedKey: String? = "a"
            let onReady: (@escaping (String?) -> Void) -> Void
            let onHeight: (CGFloat) -> Void

            var body: some View {
                PanelExpansionGroup(expanded: expandedKey, heightChange: 80) {
                    VStack(spacing: 0) {
                        PanelHeightMorph(key: "a", collapsedHeight: 40, expandedHeight: 120) {
                            Color.clear.frame(height: 120)
                        }
                        PanelHeightMorph(key: "b", collapsedHeight: 40, expandedHeight: 120) {
                            Color.clear.frame(height: 120)
                        }
                    }
                }
                .frame(width: 320)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    onHeight(height.rounded(.up))
                }
                .onAppear {
                    onReady { expandedKey = $0 }
                }
            }
        }

        let model = Model()
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 400, width: 320, height: 160),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        var heights: [CGFloat] = []

        let hosting = NSHostingView(rootView: GroupHost(
            onReady: { model.setExpandedKey = $0 },
            onHeight: { heights.append($0) }
        ))
        window.contentView = hosting
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        heights.removeAll()

        model.setExpandedKey?("b")
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))

        for h in heights {
            precondition(abs(h - 160) <= 1, "switching PanelExpansionGroup keys must keep total height steady, got \(h)")
        }
        heights.removeAll()
        model.setExpandedKey?(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        precondition(heights.last == 80 && heights.contains { $0 > 80 && $0 < 160 },
                     "group must collapse through intermediate heights to 80")
        heights.removeAll()
        model.setExpandedKey?("a")
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        precondition(heights.last == 160 && heights.contains { $0 > 80 && $0 < 160 },
                     "group must expand through intermediate heights to 160")
        window.close()
        print("PASS: PanelExpansionGroup keeps combined height steady while switching rows")
    }
}
