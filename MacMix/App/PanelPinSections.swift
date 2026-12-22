import AppKit
import QuartzCore
import SwiftUI

enum PanelListMotion {
    static let duration: TimeInterval = 0.22
    /// Where the curve is within ~0.07 pt of a 9 pt gap change.
    static let settleDuration: TimeInterval = 0.24
    static let animation = Animation.smooth(duration: duration)
    static let row = AnyTransition.opacity.combined(with: .scale(scale: 0.96))

    static func rowTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : row
    }

    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }

    /// `animation`, or none when Reduce Motion is on. For actions that run
    /// outside a view and can't read the environment.
    static var current: Animation? {
        animation(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    /// Runs a list change with `current`.
    static func perform<Result>(_ body: () throws -> Result) rethrows -> Result {
        try withAnimation(current, body)
    }

    /// Runs a list change respecting an explicit `reduceMotion` value.
    static func perform<Result>(reduceMotion: Bool, _ body: () throws -> Result) rethrows -> Result {
        try withAnimation(animation(reduceMotion: reduceMotion), body)
    }
}

/// A pin change that keeps every row in place and only opens or closes the
/// gap between the pinned and unpinned cards.
struct PanelPinGap: Equatable {
    /// Every row, top to bottom, the same before and after the change.
    let order: [String]
    /// How many rows sit in the top card while the gap moves.
    let boundary: Int
    let closing: Bool

    /// The gap motion for toggling `id`, or nil when rows change order or the
    /// number of cards stays the same, which then need a row transition.
    /// Mirrors `PanelItemOrganizationStore`: a new pin goes last among the
    /// pinned rows; an unpinned row returns to its place in `naturalOrder`.
    static func toggling(
        _ id: String, pinned: [String], unpinned: [String], naturalOrder: [String]
    ) -> Self? {
        let newPinned: [String]
        let newUnpinned: [String]
        if pinned.contains(id) {
            newPinned = pinned.filter { $0 != id }
            let members = Set(unpinned).union([id])
            newUnpinned = naturalOrder.filter { members.contains($0) }
            guard newUnpinned.count == members.count else { return nil }
        } else if unpinned.contains(id) {
            newPinned = pinned + [id]
            newUnpinned = unpinned.filter { $0 != id }
        } else {
            return nil
        }
        let order = pinned + unpinned
        guard newPinned + newUnpinned == order else { return nil }
        let wasSplit = !pinned.isEmpty && !unpinned.isEmpty
        let isSplit = !newPinned.isEmpty && !newUnpinned.isEmpty
        switch (wasSplit, isSplit) {
        case (false, true): return Self(order: order, boundary: newPinned.count, closing: false)
        case (true, false): return Self(order: order, boundary: pinned.count, closing: true)
        default: return nil
        }
    }
}

@MainActor
@Observable
private final class PanelPinGapAnimator {
    private(set) var gap: PanelPinGap?
    /// How far the gap is open: 0 joined, 1 fully open.
    private(set) var openness: Double = 1

    @ObservationIgnored private var startOpenness: Double = 1
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var startTime: CFTimeInterval = 0

    func start(_ gap: PanelPinGap) {
        // Reversing mid-flight continues from the current openness instead of snapping.
        let initial: Double
        if let current = self.gap,
           current.order == gap.order,
           current.boundary == gap.boundary {
            initial = openness
        } else {
            initial = gap.closing ? 1 : 0
        }
        stopTimer()
        startOpenness = initial
        self.gap = gap
        self.openness = initial
        startTime = CACurrentMediaTime()
        // Use a RunLoop timer rather than a 0x0 NSViewRepresentable display link,
        // which does not fire frame callbacks inside a Form header on macOS 14.4.
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() {
        stopTimer()
        guard gap != nil else { return }
        Self.withoutAnimation {
            gap = nil
            openness = 1
        }
    }

    private func tick() {
        guard let gap else {
            stopTimer()
            return
        }
        let elapsed = CACurrentMediaTime() - startTime
        let fraction = PanelExpansionTiming.progress(
            after: elapsed,
            response: PanelListMotion.duration,
            settleDuration: PanelListMotion.settleDuration
        )
        let target: Double = gap.closing ? 0 : 1
        let next = startOpenness + (target - startOpenness) * fraction
        Self.withoutAnimation {
            openness = next
            if fraction >= 1 {
                self.gap = nil
                stopTimer()
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    static func withoutAnimation(_ body: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
    }

    deinit {
        timer?.invalidate()
    }
}

struct PanelPinSections<Item, Header: View, Row: View, Placeholder: View, Tail: View>: View {
    let pinned: [Item]
    let unpinned: [Item]
    let id: KeyPath<Item, String>
    /// Every row's id in its unpinned order, where an unpinned row returns.
    let naturalOrder: [String]
    let showRows: Bool
    let togglePin: (Item) -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let row: (Item, Bool, @escaping () -> Void) -> Row
    @ViewBuilder let placeholder: () -> Placeholder
    @ViewBuilder let tail: () -> Tail

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animator = PanelPinGapAnimator()

    // Grouped Form inserts a 10 pt gap in place of a 1 pt row separator,
    // leaving 9 pt of extra vertical distance (split 4.5 pt on each side so
    // neither card clips its row content while it moves).
    private var sectionSpacing: CGFloat { 10 }
    private var halfExtraGap: CGFloat { (sectionSpacing - 1) / 2 }

    var body: some View {
        let all = pinned + unpinned
        let allIDs = all.map { $0[keyPath: id] }
        let split = showRows && !pinned.isEmpty && !unpinned.isEmpty
        let activeGap = showRows ? animator.gap.flatMap { $0.order == allIDs ? $0 : nil } : nil
        let pinnedIDs = Set(pinned.map { $0[keyPath: id] })
        // Keep the section count stable so later groups don't cross-fade.
        Section {
            if split {
                rows(
                    pinned,
                    pinnedIDs: pinnedIDs,
                    gapAdjustment: openingAdjustment(for: activeGap, isTop: true, items: pinned)
                )
            }
        } header: {
            header()
                .padding(.bottom, split ? 0 : -sectionSpacing)
                .onDisappear { animator.cancel() }
                .onChange(of: showRows) { _, shown in
                    if !shown { animator.cancel() }
                }
                .onChange(of: reduceMotion) { _, reduced in
                    if reduced { animator.cancel() }
                }
                .onChange(of: allIDs) { _, ids in
                    if let gap = animator.gap, gap.order != ids {
                        animator.cancel()
                    }
                }
        }
        Section {
            if showRows {
                let items = split ? unpinned : all
                rows(
                    items,
                    pinnedIDs: pinnedIDs,
                    gapAdjustment: split
                        ? openingAdjustment(for: activeGap, isTop: false, items: items)
                        : closingAdjustment(for: activeGap, items: items)
                )
            } else {
                placeholder()
            }
            tail()
        }
    }

    private struct GapAdjustment {
        let aboveID: String?
        let belowID: String?
        let padding: CGFloat
        /// Shifts the row below the gap upward when closing a two-card split,
        /// because grouped `Form` ignores negative top padding on rows hosting
        /// an embedded swipe `List`.
        let usesBottomPullForBelow: Bool
    }

    /// Opening switches immediately to two cards and pulls both sides of the
    /// inter-card gap together (-4.5 pt each) before relaxing to 0.
    private func openingAdjustment(for gap: PanelPinGap?, isTop: Bool, items: [Item]) -> GapAdjustment? {
        guard let gap, !gap.closing else { return nil }
        let pull = -halfExtraGap * CGFloat(1 - animator.openness)
        return GapAdjustment(
            aboveID: isTop ? items.last?[keyPath: id] : nil,
            belowID: isTop ? nil : items.first?[keyPath: id],
            padding: pull,
            usesBottomPullForBelow: true
        )
    }

    /// Closing switches immediately to one card and holds the old 9 pt pitch
    /// with symmetric positive padding (+4.5 pt above and below the divider)
    /// that glides smoothly to 0, so no card gap snaps shut at the end.
    private func closingAdjustment(for gap: PanelPinGap?, items: [Item]) -> GapAdjustment? {
        guard let gap, gap.closing, gap.boundary > 0, gap.boundary < items.count else { return nil }
        let push = halfExtraGap * CGFloat(animator.openness)
        return GapAdjustment(
            aboveID: items[gap.boundary - 1][keyPath: id],
            belowID: items[gap.boundary][keyPath: id],
            padding: push,
            usesBottomPullForBelow: false
        )
    }

    private func rows(_ items: [Item], pinnedIDs: Set<String>, gapAdjustment: GapAdjustment?) -> some View {
        let transition = PanelListMotion.rowTransition(reduceMotion: reduceMotion)
        return ForEach(items, id: id) { item in
            let key = item[keyPath: id]
            let isAbove = gapAdjustment?.aboveID == key
            let isBelow = gapAdjustment?.belowID == key
            let amount = gapAdjustment?.padding ?? 0
            let pullBelow = isBelow && (gapAdjustment?.usesBottomPullForBelow ?? false)
            row(item, pinnedIDs.contains(key)) {
                changePin(item)
            }
            .offset(y: pullBelow ? amount : 0)
            .padding(.top, isBelow && !pullBelow ? amount : 0)
            .padding(.bottom, (isAbove || pullBelow) ? amount : 0)
            .transition(transition)
        }
    }

    private func changePin(_ item: Item) {
        let gap = reduceMotion ? nil : PanelPinGap.toggling(
            item[keyPath: id],
            pinned: pinned.map { $0[keyPath: id] },
            unpinned: unpinned.map { $0[keyPath: id] },
            naturalOrder: naturalOrder
        )
        guard let gap else {
            animator.cancel()
            PanelListMotion.perform(reduceMotion: reduceMotion) { togglePin(item) }
            return
        }
        // Change the pin at once without animation and move only the gap,
        // frame by frame, so rows never cross-fade between the two native
        // sections and both macOS 14.4 and 27.4 animate reliably.
        PanelPinGapAnimator.withoutAnimation {
            animator.start(gap)
            togglePin(item)
        }
    }
}
