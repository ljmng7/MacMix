import AppKit
import SwiftUI

@MainActor
@Observable
private final class LivePinTestModel {
    static let naturalOrder = ["Row A", "Row B", "Row C"]
    var pinned: [String] = []
    var unpinned: [String] = LivePinTestModel.naturalOrder
    var hasTail = false
    @ObservationIgnored var triggers: [String: () -> Void] = [:]

    func toggle(_ item: String) {
        if let idx = pinned.firstIndex(of: item) {
            pinned.remove(at: idx)
            unpinned = Self.naturalOrder.filter { !pinned.contains($0) }
        } else {
            pinned.append(item)
            unpinned.removeAll { $0 == item }
        }
    }
}

@main
struct PanelRevealTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()

        testTimingCurve()
        testPinGapPlans()
        testPanelSwipeActions()
        testPanelSwipeHitRegions()
        testLivePinGapAnimations()
        testTransitionInterpolationAndReversal()
        testLiveDisplayLinkAndWindowHeightSync()
        testLiveExpansionGroupHeightStability()
        testRapidAnimatedExpansionGroupToggles()
        print("All PanelReveal checks passed.")
    }

    @MainActor
    private static func testPanelSwipeActions() {
        let swipe = PanelSwipeState()
        let metrics = PanelSwipeState.Metrics(rowWidth: 502, leading: 94, trailing: 100)
        swipe.move(by: 100, in: metrics)
        precondition(swipe.offset == 72)
        precondition(PanelSwipeState.buttonScale(distance: 32) == 0)
        precondition(PanelSwipeState.buttonScale(distance: 59) == 0.5)
        precondition(PanelSwipeState.buttonScale(distance: 86) == 1)
        swipe.close()

        // Replay the same phased scroll sequences as the macOS 27 Form.
        func gesture(_ deltas: [CGFloat], interval: TimeInterval = 0.08,
                     in geometry: PanelSwipeState.Metrics = metrics,
                     cancelled: Bool = false) -> HorizontalEdge? {
            for (index, delta) in deltas.enumerated() {
                swipe.move(by: delta, in: geometry, timestamp: Double(index) * interval)
            }
            return swipe.finish(in: geometry, cancelled: cancelled)
        }

        // Slow releases use half of the localized reveal width. A fast flick
        // uses the last 50 ms of finger motion, ignoring earlier samples.
        precondition(gesture([65]) == nil && swipe.offset == 0)
        precondition(gesture([66]) == nil && swipe.offset == 94)
        precondition(gesture([-40]) == nil && swipe.offset == 94)
        precondition(gesture([-4, -36], interval: 0.02) == nil && swipe.offset == 0)
        precondition(gesture([4, 16]) == nil && swipe.offset == 0)
        precondition(gesture([4, 16], interval: 0.02) == nil && swipe.offset == 94)
        precondition(gesture([-290]) == nil && swipe.offset == 0)
        precondition(gesture([1, 1], interval: 0.04) == nil && swipe.offset == 0)
        precondition(gesture([1, 1], interval: 0.02) == nil && swipe.offset == 94)
        swipe.close()
        precondition(gesture([170, -20, -8], interval: 0.035) == nil && swipe.offset == 0)
        precondition(gesture([-66]) == nil && swipe.offset == 0)
        precondition(gesture([-70]) == nil && swipe.offset == -100)
        swipe.close()
        precondition(gesture([320, -100]) == nil && swipe.offset == 0)
        precondition(gesture([4, 316, -100]) == .leading && swipe.offset == 0)
        precondition(gesture([320, -400, 36]) == .leading && swipe.offset == 0)

        for rowWidth in [CGFloat(360), 684] {
            let row = PanelSwipeState.Metrics(rowWidth: rowWidth, leading: 94, trailing: 94)
            for edge in [HorizontalEdge.leading, .trailing] {
                let sign: CGFloat = edge == .leading ? 1 : -1
                precondition(gesture([4 * sign, 315 * sign], in: row) == nil && swipe.offset == 94 * sign)
                swipe.close()
                swipe.move(by: 4 * sign, in: row)
                swipe.move(by: 316 * sign, in: row)
                precondition(swipe.fullSwipe == edge && swipe.offset == rowWidth * sign)
                precondition(swipe.finish(in: row, cancelled: false) == edge && swipe.offset == 0)
                precondition(swipe.finish(in: row, cancelled: false) == nil)
            }
        }

        // After snapping to 502 pt, 376 pt of reverse scroll leaves 231.28 pt.
        // Two more points disarm. A fast reversal also cancels above threshold.
        precondition(gesture([75, 247, -376]) == .leading)
        precondition(gesture([75, 247, -378]) == nil && swipe.offset == 94)
        precondition(gesture([50, 150]) == .leading && swipe.offset == 0)
        precondition(gesture([75, 247, -360], interval: 0.015) == nil && swipe.offset == 0)
        precondition(gesture([-75, -247, 180, 90], interval: 0.04) == nil && swipe.offset == 0)
        precondition(gesture([75, 247], cancelled: true) == nil && swipe.offset == 0)

        let current = PanelSwipeState.Metrics(rowWidth: 480, leading: 224, trailing: nil)
        precondition(gesture([-4, -316], in: current) == nil && swipe.offset == 0)
        precondition(gesture([4, 316], in: current) == nil && swipe.offset == 224)
        precondition(gesture([4, 24], in: current) == .leading && swipe.offset == 0)
        print("PASS: swipe velocity, reveal, snap, reversal, cancellation and current device protection")
    }

    @MainActor
    private static func testPanelSwipeHitRegions() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 140),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        let rows = [20, 70].map { y in
            let marker = PanelSwipeMarker(frame: NSRect(x: 10, y: y, width: 340, height: 28))
            marker.clipsToBounds = false
            window.contentView!.addSubview(marker)
            return marker
        }
        for row in rows {
            for x: CGFloat in [15, 170, 345] {
                let point = NSPoint(x: x, y: row.frame.midY)
                precondition(rows.filter { $0.contains(point, in: window) } == [row])
                precondition(row.hitTest(point) == nil)
            }
        }
        precondition(!rows.contains { $0.contains(NSPoint(x: 180, y: 60), in: window) })
        print("PASS: adjacent swipe regions stay separate and allow clicks through")
    }

    private static func testPinGapPlans() {
        let natural = ["a", "b", "c"]
        func plan(
            _ id: String,
            pinned: [String],
            unpinned: [String],
            naturalOrder: [String] = natural
        ) -> PanelPinGap? {
            PanelPinGap.toggling(id, pinned: pinned, unpinned: unpinned, naturalOrder: naturalOrder)
        }

        // Scenario 1: all unpinned -> pin first row opens gap after it.
        precondition(
            plan("c", pinned: [], unpinned: ["c", "a", "b"], naturalOrder: ["c", "a", "b"])
                == PanelPinGap(order: ["c", "a", "b"], boundary: 1, closing: false)
        )
        // Scenario 2: all pinned -> unpin last row opens gap before it (even if pin order differs from naturalOrder).
        precondition(
            plan("b", pinned: ["c", "a", "b"], unpinned: [], naturalOrder: ["a", "b", "c"])
                == PanelPinGap(order: ["c", "a", "b"], boundary: 2, closing: false)
        )
        // Scenario 3a: single pinned row returns to natural first -> symmetric close.
        precondition(
            plan("a", pinned: ["a"], unpinned: ["b", "c"])
                == PanelPinGap(order: ["a", "b", "c"], boundary: 1, closing: true)
        )
        // Scenario 3b: single pinned row moves back to middle -> reorder transition, not a gap close.
        precondition(
            plan("b", pinned: ["b"], unpinned: ["a", "c"]) == nil,
            "unpinning a row that changes order must fall back to row transition"
        )
        // Scenario 4: last remaining unpinned row pinned -> symmetric close regardless of naturalOrder.
        precondition(
            plan("b", pinned: ["c", "a"], unpinned: ["b"], naturalOrder: ["a", "b", "c"])
                == PanelPinGap(order: ["c", "a", "b"], boundary: 2, closing: true)
        )
        // Scenario 5: all unpinned -> pin non-first row changes order.
        precondition(plan("b", pinned: [], unpinned: ["a", "b", "c"]) == nil)
        // Scenario 6: all pinned -> unpin non-last row changes order.
        precondition(plan("a", pinned: ["a", "b", "c"], unpinned: []) == nil)
        // Scenario 7: already split -> stays split (even when order doesn't change).
        precondition(plan("b", pinned: ["a"], unpinned: ["b", "c"]) == nil)
        precondition(plan("b", pinned: ["a", "b"], unpinned: ["c"]) == nil)
        // Scenario 8: single row or empty never splits or merges.
        precondition(plan("a", pinned: [], unpinned: []) == nil)
        precondition(plan("a", pinned: [], unpinned: ["a"]) == nil)
        precondition(plan("a", pinned: ["a"], unpinned: []) == nil)
        // Hidden items present in naturalOrder do not prevent a matching gap close.
        precondition(
            plan("a", pinned: ["a"], unpinned: ["b", "c"], naturalOrder: ["hidden1", "a", "hidden2", "b", "c"])
                == PanelPinGap(order: ["a", "b", "c"], boundary: 1, closing: true)
        )
        // Missing from naturalOrder or unknown id safely returns nil.
        precondition(plan("a", pinned: ["a"], unpinned: ["b", "c"], naturalOrder: ["b", "c"]) == nil)
        precondition(plan("missing", pinned: [], unpinned: ["a", "b", "c"]) == nil)
        print("PASS: PanelPinGap plans cover all split, merge, reorder, and edge cases")
    }

    @MainActor
    private static func testLivePinGapAnimations() {
        runLivePinGapSuite(usesSwipeActions: false)
        runLivePinGapSuite(usesSwipeActions: true)
        print("PASS: live PanelPinSections open, close, mid-flight reversal, and tail animations (plain + swipe actions)")
    }

    @MainActor
    private static func runLivePinGapSuite(usesSwipeActions: Bool) {
        struct Host: View {
            let model: LivePinTestModel
            let usesSwipeActions: Bool
            var body: some View {
                Form {
                    PanelPinSections(
                        pinned: model.pinned,
                        unpinned: model.unpinned,
                        id: \.self,
                        naturalOrder: LivePinTestModel.naturalOrder,
                        showRows: true,
                        togglePin: { model.toggle($0) }
                    ) {
                        Text("Output")
                    } row: { item, isPinned, onToggle in
                        let _ = { model.triggers[item] = onToggle }()
                        let base = Text(item)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 28)
                        if usesSwipeActions {
                            base.modifier(PanelRowOrganizationActions(
                                isPinned: isPinned, onTogglePin: onToggle, onHide: {}
                            ))
                        } else {
                            base
                        }
                    } placeholder: {
                        EmptyView()
                    } tail: {
                        if model.hasTail {
                            Text("Input Volume")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(height: 28)
                        }
                    }
                }
                .formStyle(.grouped)
                .modifier(PanelSwipeContainer())
                .frame(width: 360, height: 340)
            }
        }

        let tag = usesSwipeActions ? "swipe" : "plain"
        let model = LivePinTestModel()
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 400, width: 360, height: 340),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: Host(model: model, usesSwipeActions: usesSwipeActions))
        hosting.frame = NSRect(x: 0, y: 0, width: 360, height: 340)
        window.contentView = hosting
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hosting.layoutSubtreeIfNeeded()

        // Every supported macOS version should register one custom swipe region per row.
        func swipeRegionCount(in view: NSView) -> Int {
            if view is PanelSwipeMarker { return 1 }
            return view.subviews.reduce(0) { $0 + swipeRegionCount(in: $1) }
        }
        precondition(swipeRegionCount(in: hosting) == (usesSwipeActions ? model.unpinned.count : 0))

        func documentHeight() -> CGFloat {
            func find(_ view: NSView) -> CGFloat? {
                if String(describing: type(of: view)).contains("DocumentView") { return view.frame.height }
                for child in view.subviews { if let h = find(child) { return h } }
                return nil
            }
            return find(hosting) ?? -1
        }

        func sampleTransition(_ trigger: () -> Void) -> [CGFloat] {
            var samples: [CGFloat] = []
            trigger()
            hosting.layoutSubtreeIfNeeded()
            samples.append(documentHeight())
            for _ in 0..<12 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.024))
                hosting.layoutSubtreeIfNeeded()
                samples.append(documentHeight())
            }
            return samples
        }

        func assertNoTailSnap(_ samples: [CGFloat], target: CGFloat, label: String) {
            // In the second half of the curve (after initial acceleration), consecutive
            // 24 ms samples must not jump more than 2.5 pt (catches half-pull 4.5 pt snaps).
            for (prev, next) in zip(samples.dropFirst(3), samples.dropFirst(4)) {
                precondition(abs(next - prev) <= 2.5,
                             "[\(tag)] \(label) snapped late (\(prev) -> \(next)): \(samples)")
            }
            precondition(abs(samples.last! - target) <= 0.5,
                         "[\(tag)] \(label) did not settle at \(target): \(samples)")
        }

        // Scenario 1: all unpinned -> pin first (open gap +9 pt).
        let baseHeight = documentHeight()
        let openFirst = sampleTransition { model.triggers["Row A"]?() }
        precondition(abs(openFirst.first! - baseHeight) <= 0.5, "[\(tag)] open-first frame 0 jumped: \(openFirst)")
        precondition(openFirst.contains { $0 > baseHeight + 0.5 && $0 < baseHeight + 8.5 },
                     "[\(tag)] open-first had no intermediate frames: \(openFirst)")
        assertNoTailSnap(openFirst, target: baseHeight + 9, label: "open-first")

        // Scenario 3: single pinned -> unpin first (close gap -9 pt).
        let splitHeight = documentHeight()
        let closeFirst = sampleTransition { model.triggers["Row A"]?() }
        precondition(abs(closeFirst.first! - splitHeight) <= 0.5, "[\(tag)] close-first frame 0 jumped: \(closeFirst)")
        precondition(closeFirst.contains { $0 > baseHeight + 0.5 && $0 < splitHeight - 0.5 },
                     "[\(tag)] close-first had no intermediate frames: \(closeFirst)")
        assertNoTailSnap(closeFirst, target: baseHeight, label: "close-first")

        // Scenario 2: all pinned -> unpin last (open gap +9 pt).
        model.pinned = ["Row A", "Row B", "Row C"]
        model.unpinned = []
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hosting.layoutSubtreeIfNeeded()
        let allPinnedHeight = documentHeight()
        let openLast = sampleTransition { model.triggers["Row C"]?() }
        precondition(abs(openLast.first! - allPinnedHeight) <= 0.5, "[\(tag)] open-last frame 0 jumped: \(openLast)")
        precondition(openLast.contains { $0 > allPinnedHeight + 0.5 && $0 < allPinnedHeight + 8.5 },
                     "[\(tag)] open-last had no intermediate frames: \(openLast)")
        assertNoTailSnap(openLast, target: allPinnedHeight + 9, label: "open-last")

        // Scenario 4: last unpinned -> pin it (close gap -9 pt).
        let splitLastHeight = documentHeight()
        let closeLast = sampleTransition { model.triggers["Row C"]?() }
        precondition(abs(closeLast.first! - splitLastHeight) <= 0.5, "[\(tag)] close-last frame 0 jumped: \(closeLast)")
        precondition(closeLast.contains { $0 > allPinnedHeight + 0.5 && $0 < splitLastHeight - 0.5 },
                     "[\(tag)] close-last had no intermediate frames: \(closeLast)")
        assertNoTailSnap(closeLast, target: allPinnedHeight, label: "close-last")

        // Mid-flight reversal: open -> reverse to close without snapping to full height.
        model.pinned = []
        model.unpinned = LivePinTestModel.naturalOrder
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        hosting.layoutSubtreeIfNeeded()
        model.triggers["Row A"]?()
        RunLoop.main.run(until: Date().addingTimeInterval(0.055))
        hosting.layoutSubtreeIfNeeded()
        let midOpenHeight = documentHeight()
        precondition(midOpenHeight > baseHeight + 0.5 && midOpenHeight < baseHeight + 8.5,
                     "[\(tag)] expected mid-flight open height, got \(midOpenHeight) vs base \(baseHeight)")
        let reverseClose = sampleTransition { model.triggers["Row A"]?() }
        precondition(abs(reverseClose.first! - midOpenHeight) <= 1.0,
                     "[\(tag)] reverse-to-close snapped on reversal: mid=\(midOpenHeight) samples=\(reverseClose)")
        assertNoTailSnap(reverseClose, target: baseHeight, label: "reverse-to-close")

        // Mid-flight reversal: close -> reverse to open without snapping to joined height.
        model.pinned = ["Row A"]
        model.unpinned = ["Row B", "Row C"]
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        hosting.layoutSubtreeIfNeeded()
        model.triggers["Row A"]?()
        RunLoop.main.run(until: Date().addingTimeInterval(0.055))
        hosting.layoutSubtreeIfNeeded()
        let midCloseHeight = documentHeight()
        precondition(midCloseHeight > baseHeight + 0.5 && midCloseHeight < splitHeight - 0.5,
                     "[\(tag)] expected mid-flight close height, got \(midCloseHeight) vs split \(splitHeight)")
        let reverseOpen = sampleTransition { model.triggers["Row A"]?() }
        precondition(abs(reverseOpen.first! - midCloseHeight) <= 1.0,
                     "[\(tag)] reverse-to-open snapped on reversal: mid=\(midCloseHeight) samples=\(reverseOpen)")
        assertNoTailSnap(reverseOpen, target: splitHeight, label: "reverse-to-open")

        // With tail row (like Input section): symmetric open and close preserve height delta.
        model.pinned = []
        model.unpinned = LivePinTestModel.naturalOrder
        model.hasTail = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        hosting.layoutSubtreeIfNeeded()
        let tailBaseHeight = documentHeight()
        let tailOpen = sampleTransition { model.triggers["Row A"]?() }
        precondition(abs(tailOpen.first! - tailBaseHeight) <= 0.5, "[\(tag)] tail open frame 0 jumped: \(tailOpen)")
        assertNoTailSnap(tailOpen, target: tailBaseHeight + 9, label: "tail-open")
        let tailClose = sampleTransition { model.triggers["Row A"]?() }
        precondition(abs(tailClose.first! - (tailBaseHeight + 9)) <= 0.5, "[\(tag)] tail close frame 0 jumped: \(tailClose)")
        assertNoTailSnap(tailClose, target: tailBaseHeight, label: "tail-close")

        window.close()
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

    @MainActor
    private static func testRapidAnimatedExpansionGroupToggles() {
        final class Model {
            var setExpanded: ((String?) -> Void)?
        }

        struct AnimatedGroupHost: View {
            @State var expandedKey: String? = nil
            let onReady: (@escaping (String?) -> Void) -> Void
            let onHeight: (CGFloat) -> Void

            var body: some View {
                PanelExpansionGroup(expanded: expandedKey, heightChange: 100) {
                    VStack(spacing: 0) {
                        PanelHeightMorph(key: "a", collapsedHeight: 50, expandedHeight: 150) {
                            Color.clear.frame(height: 150)
                        }
                        PanelHeightMorph(key: "b", collapsedHeight: 50, expandedHeight: 150) {
                            Color.clear.frame(height: 150)
                        }
                    }
                }
                .frame(width: 320)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    onHeight(height.rounded(.up))
                }
                .onAppear {
                    onReady { next in
                        withAnimation(PanelExpansionTiming.animation) {
                            expandedKey = next
                        }
                    }
                }
            }
        }

        let model = Model()
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 400, width: 320, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        var latestHeight: CGFloat = 100

        let hosting = NSHostingView(rootView: AnimatedGroupHost(
            onReady: { model.setExpanded = $0 },
            onHeight: { latestHeight = $0 }
        ))
        window.contentView = hosting
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(abs(latestHeight - 100) <= 1, "initial collapsed height should be 100, got \(latestHeight)")

        // Rapid 3-tap inside withAnimation: nil -> a -> nil -> a (must settle expanded at 200).
        model.setExpanded?("a")
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        model.setExpanded?(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        model.setExpanded?("a")
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))
        precondition(abs(latestHeight - 200) <= 1, "rapid 3-tap expand should settle at 200, got \(latestHeight)")

        // Rapid 3-tap collapse inside withAnimation: a -> nil -> a -> nil (must settle collapsed at 100).
        model.setExpanded?(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        model.setExpanded?("a")
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        model.setExpanded?(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))
        precondition(abs(latestHeight - 100) <= 1, "rapid 3-tap collapse should settle at 100, got \(latestHeight)")

        // Ultra-rapid double-tap (15 ms) then reopen.
        model.setExpanded?("a")
        RunLoop.main.run(until: Date().addingTimeInterval(0.015))
        model.setExpanded?(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.50))
        precondition(abs(latestHeight - 100) <= 1, "ultra-rapid cancel should settle at 100, got \(latestHeight)")
        model.setExpanded?("a")
        RunLoop.main.run(until: Date().addingTimeInterval(0.50))
        precondition(abs(latestHeight - 200) <= 1, "expand after ultra-rapid cancel should settle at 200, got \(latestHeight)")

        // Rapid cross-row switching inside withAnimation: a -> b -> a -> nil.
        model.setExpanded?("b")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        model.setExpanded?("a")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        model.setExpanded?(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))
        precondition(abs(latestHeight - 100) <= 1, "rapid cross-row collapse should settle at 100, got \(latestHeight)")

        window.close()
        print("PASS: rapid animated PanelExpansionGroup toggles stay synchronized")
    }
}
