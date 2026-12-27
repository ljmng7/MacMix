import QuartzCore
import SwiftUI

/// The timing every expansion in the menu bar panel shares, measured from the
/// Wi-Fi menu's Other Networks disclosure on macOS 15: a critically damped
/// spring with a 0.27 s response, fast from the first frame and settled in
/// about a third of a second, the same in both directions.
enum PanelExpansionTiming {
    static let response = 0.27
    /// Where the curve is within a third of a point of a 250 pt change.
    static let settleDuration = 0.36
    /// The same curve for views SwiftUI animates itself.
    static let animation = Animation.smooth(duration: response)

    static func progress(after elapsed: TimeInterval, response: TimeInterval = response, settleDuration: TimeInterval = settleDuration) -> Double {
        guard elapsed > 0 else { return 0 }
        guard elapsed < settleDuration else { return 1 }
        let phase = 2 * .pi / response * elapsed
        return 1 - (1 + phase) * exp(-phase)
    }
}

/// One expansion or collapse in flight: where each expansion started, which
/// one ends open (at most one) and when it began. Every expansion it covers
/// moves along the same curve from the same instant.
struct PanelExpansionTransition<Key: Hashable>: Equatable {
    let from: [Key: Double]
    let to: Key?

    /// The progress of every expansion that is not closed, `fraction` of the
    /// way along the curve.
    func progress(after fraction: Double) -> [Key: Double] {
        guard fraction < 1 else { return to.map { [$0: 1] } ?? [:] }
        var result: [Key: Double] = [:]
        for key in Set(from.keys).union(to.map { [$0] } ?? []) {
            let start = from[key] ?? 0
            let value = start + ((key == to ? 1 : 0) - start) * fraction
            if value > 0 { result[key] = value }
        }
        return result
    }
}

/// Drives panel expansions frame by frame instead of through a SwiftUI
/// animation. A SwiftUI animation would move the rows below with their own
/// geometry animation on top of the changing height, so they would drift from
/// the edge they should follow; here the height is the only thing that moves
/// and everything below is laid out against it, as in a macOS menu.
///
/// Several expansions with at most one open, such as the Now Playing rows,
/// share one driver: one closing while another opens then read the same clock
/// in the same frame, so their heights always add up and the rows below stay
/// still. Each with its own clock would sample on different frames and shake
/// whatever sits below.
private struct PanelExpansionDriver<Key: Hashable, Content: View>: View {
    let expanded: Key?
    /// Off to switch at once, for Reduce Motion.
    var animates = true
    let pixelSteps: Double?
    /// Gets the progress of each expansion that is not closed.
    @ViewBuilder let content: (_ progress: [Key: Double]) -> Content

    /// The progress currently drawn. Without motion it still follows `expanded`,
    /// so a transition after Reduce Motion is turned off starts from the right place.
    @State private var displayedProgress: [Key: Double]

    init(expanded: Key?, animates: Bool = true, pixelSteps: Double? = nil,
         @ViewBuilder content: @escaping (_ progress: [Key: Double]) -> Content) {
        self.expanded = expanded
        self.animates = animates
        self.pixelSteps = pixelSteps
        self.content = content
        _displayedProgress = State(initialValue: expanded.map { [$0: 1] } ?? [:])
    }

    var body: some View {
        if !animates {
            content(expanded.map { [$0: 1] } ?? [:])
                .onChange(of: expanded) { _, expanded in
                    // Picked up from here if motion comes back.
                    var noAnimation = Transaction()
                    noAnimation.disablesAnimations = true
                    withTransaction(noAnimation) {
                        displayedProgress = expanded.map { [$0: 1] } ?? [:]
                    }
                }
        } else {
            let target = expanded
            let from = displayedProgress
            let isActive = from != (target.map { [$0: 1] } ?? [:])
            content(displayedProgress)
                .background {
                    // Keep one persistent display-link host instead of toggling or
                    // re-identifying it with `.id(target)`. Callers such as Now
                    // Playing mutate `expanded` inside `withAnimation`; replacing
                    // an `NSViewRepresentable` under an active animation leaves the
                    // outgoing display link running during the transition and can
                    // resurrect a stopped coordinator on rapid taps.
                    PanelDisplayLink(isActive: isActive, token: AnyHashable(target)) { fraction in
                        let transition = PanelExpansionTransition(from: from, to: target)
                        // Snap the shared fraction, never individual rows: switching
                        // players must keep the sum of their heights constant.
                        let step = pixelSteps.map { (fraction * $0).rounded() / $0 } ?? fraction
                        let next = transition.progress(after: step)
                        guard next != displayedProgress else { return }
                        var noAnimation = Transaction(animation: nil)
                        noAnimation.disablesAnimations = true
                        withTransaction(noAnimation) {
                            displayedProgress = next
                        }
                    }
                    .transaction { $0.animation = nil }
                    .frame(width: 0, height: 0)
                }
        }
    }
}

/// Drives the transition on the hosting window's display link so every step
/// aligns with the screen's native refresh rate (including 120 Hz ProMotion)
/// and cold layout work cannot steal time from the opening frames.
struct PanelDisplayLink: NSViewRepresentable {
    var isActive: Bool
    var token: AnyHashable
    var response: TimeInterval = PanelExpansionTiming.response
    var settleDuration: TimeInterval = PanelExpansionTiming.settleDuration
    let update: (_ fraction: Double) -> Void

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        let coordinator = context.coordinator
        view.onMoveToWindow = { [weak coordinator] windowView in
            coordinator?.attachIfNeeded(to: windowView)
        }
        return view
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateNSView(_ view: HostView, context: Context) {
        context.coordinator.sync(
            view: view,
            isActive: isActive,
            token: token,
            response: response,
            settleDuration: settleDuration,
            update: update
        )
    }

    static func dismantleNSView(_ view: HostView, coordinator: Coordinator) {
        view.onMoveToWindow = nil
        coordinator.dismantle()
    }

    final class HostView: NSView {
        var onMoveToWindow: ((NSView) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onMoveToWindow?(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        private var link: CADisplayLink?
        private weak var attachedWindow: NSWindow?
        private var previousFrame: CFTimeInterval?
        private var elapsed: CFTimeInterval = 0
        private var response: TimeInterval = PanelExpansionTiming.response
        private var settleDuration: TimeInterval = PanelExpansionTiming.settleDuration
        private var activeToken: AnyHashable?
        private var activeUpdate: ((_ fraction: Double) -> Void)?
        private var isRunning = false
        private var isDismantled = false

        func sync(
            view: NSView,
            isActive: Bool,
            token: AnyHashable,
            response: TimeInterval,
            settleDuration: TimeInterval,
            update: @escaping (_ fraction: Double) -> Void
        ) {
            guard !isDismantled else { return }
            guard isActive else {
                pause()
                return
            }
            if !isRunning || activeToken != token {
                // Start a fresh curve from the last delivered progress whenever
                // a new target arrives or a settled driver wakes up again.
                elapsed = 0
                previousFrame = nil
                self.response = response
                self.settleDuration = settleDuration
                activeToken = token
                activeUpdate = update
                isRunning = true
            }
            attachIfNeeded(to: view)
        }

        func attachIfNeeded(to view: NSView) {
            guard !isDismantled, isRunning else { return }
            guard let window = view.window else {
                link?.invalidate()
                link = nil
                attachedWindow = nil
                return
            }
            guard attachedWindow !== window || link == nil else { return }
            link?.invalidate()
            attachedWindow = window
            let link = view.displayLink(target: self, selector: #selector(tick(_:)))
            self.link = link
            link.add(to: .main, forMode: .common)
        }

        @objc private func tick(_ link: CADisplayLink) {
            guard !isDismantled, isRunning, let update = activeUpdate else { return }
            let frame = link.targetTimestamp
            let stepLimit: CFTimeInterval = 1.0 / 30
            // A cold EQ layout can occupy several refreshes. Counting that stall
            // as motion skips the opening rows on the first frame that is drawn.
            let step = previousFrame.map { frame - $0 } ?? (frame - link.timestamp)
            elapsed += max(0, min(step, stepLimit))
            previousFrame = frame
            let fraction = PanelExpansionTiming.progress(
                after: elapsed,
                response: response,
                settleDuration: settleDuration
            )
            if fraction == 1 { pause() }
            update(fraction)
        }

        private func pause() {
            isRunning = false
            activeToken = nil
            activeUpdate = nil
            previousFrame = nil
            elapsed = 0
            link?.invalidate()
            link = nil
            attachedWindow = nil
        }

        func dismantle() {
            isDismantled = true
            pause()
        }
    }
}

/// Shows or hides content the way a macOS menu does: the area opens from the
/// top along `PanelExpansionTiming`, whatever sits below rides its edge, and
/// the moving edge feathers the last row as it opens or closes.
///
/// `spacing` is the gap above the content; it opens and closes with it, so the
/// parent puts no spacing of its own between the header and this view.
///
/// `background` is drawn behind the content outside the clip, at the height
/// opened so far. On macOS 27 a clip that cuts into its content resolves
/// hierarchical fills such as `.quaternary` darker than they settle, so a card
/// fill inside the clip would darken for the length of the transition.
struct PanelReveal<Content: View, Background: View>: View {
    let isExpanded: Bool
    var spacing: CGFloat = 0
    @ViewBuilder let content: Content
    @ViewBuilder let background: Background
    @Namespace private var revealSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(isExpanded: Bool, spacing: CGFloat = 0,
         @ViewBuilder content: () -> Content,
         @ViewBuilder background: () -> Background) {
        self.isExpanded = isExpanded
        self.spacing = spacing
        self.content = content()
        self.background = background()
    }

    var body: some View {
        // Reduce Motion opens and closes at once. The Now Playing rows
        // (`PanelExpansionGroup`) keep their transition.
        PanelExpansionDriver(expanded: isExpanded ? true : nil, animates: !reduceMotion) { expansions in
            let progress = expansions[true] ?? 0
            // One structure at rest and in flight, so the content keeps its
            // identity (and its AppKit controls) when an expansion settles.
            if progress > 0 || mountsBeforeFirstFrame {
                RevealLayout(progress: progress) {
                    content.padding(.top, spacing)
                }
                .clipShape(VerticalClip(isOpen: progress >= 1))
                .background(alignment: .top) {
                    background.padding(.top, spacing)
                }
                .coordinateSpace(.named(revealSpace))
                .transformEnvironment(\.panelRevealEdges) { edges in
                    if progress < 1 {
                        edges.append(PanelRevealEdge(space: revealSpace, band: min(26, 156 * (1 - progress))))
                    }
                }
            }
        }
    }

    private var mountsBeforeFirstFrame: Bool {
        isExpanded
    }
}

extension PanelReveal where Background == EmptyView {
    init(isExpanded: Bool, spacing: CGFloat = 0, @ViewBuilder content: () -> Content) {
        self.init(isExpanded: isExpanded, spacing: spacing, content: content) { EmptyView() }
    }
}

// Sample the moving gradient at each foreground row. Card fills and window
// vibrancy stay in their normal drawing hierarchy throughout the transition.
private struct PanelRevealEdge: Sendable, Equatable {
    let space: Namespace.ID
    let band: CGFloat

    nonisolated func opacity(in geometry: GeometryProxy) -> Double {
        guard let bounds = geometry.bounds(of: .named(space)) else { return 1 }
        let sampleY = min(geometry.size.height / 2, 13)
        return min(1, max(0, (bounds.maxY - sampleY) / band))
    }
}

private extension EnvironmentValues {
    @Entry var panelRevealEdges: [PanelRevealEdge] = []
}

private struct PanelRevealRow: ViewModifier {
    @Environment(\.panelRevealEdges) private var edges

    func body(content: Content) -> some View {
        let edges = edges
        content.visualEffect { effect, geometry in
            effect.opacity(edges.reduce(1) { min($0, $1.opacity(in: geometry)) })
        }
    }
}

extension View {
    func panelRevealRow() -> some View { modifier(PanelRevealRow()) }
}

/// Lays out the menu bar panel's fixed top, scrolling middle and fixed bottom,
/// giving the middle (a `ScrollView`) its full height unless that would pass
/// `maximumHeight`.
struct PanelScrollColumn: Layout {
    let maximumHeight: CGFloat?

    typealias Heights = (top: CGFloat, middle: CGFloat, bottom: CGFloat)

    /// Measuring the scrolling middle section walks the whole panel, and SwiftUI asks
    /// for the same widths several times per pass (size, then place), so keep the
    /// results until the subviews change.
    struct Cache {
        var maximumHeight: CGFloat?
        var heightsByWidth: [CGFloat?: Heights] = [:]
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(maximumHeight: maximumHeight)
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache(maximumHeight: maximumHeight)
    }

    private func heights(width: CGFloat?, subviews: Subviews, cache: inout Cache) -> Heights {
        guard subviews.count == 3 else { return (0, 0, 0) }
        if cache.maximumHeight != maximumHeight {
            cache = Cache(maximumHeight: maximumHeight)
        }
        if let cached = cache.heightsByWidth[width] { return cached }
        let proposal = ProposedViewSize(width: width, height: nil)
        let top = subviews[0].sizeThatFits(proposal).height
        let bottom = subviews[2].sizeThatFits(proposal).height
        let middle = subviews[1].sizeThatFits(proposal).height
        let room = (maximumHeight ?? .infinity) - top - bottom
        let result = (top: top, middle: max(0, min(middle, room)), bottom: bottom)
        cache.heightsByWidth[width] = result
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let h = heights(width: proposal.width, subviews: subviews, cache: &cache)
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: h.top + h.middle + h.bottom)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard subviews.count == 3 else { return }
        let h = heights(width: bounds.width, subviews: subviews, cache: &cache)
        var y = bounds.minY
        for (subview, height) in zip(subviews, [h.top, h.middle, h.bottom]) {
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }
}

/// Reports `progress` of its content's height and pins the content to the top.
private struct RevealLayout: Layout {
    let progress: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

/// Clips only vertically, leaving room at the sides for shadows and focus rings;
/// once open it no longer clips at all.
struct VerticalClip: Shape {
    var isOpen = false

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: -40, dy: isOpen ? -40 : 0))
    }
}

/// Expansions with at most one open at a time, driven by one clock so one
/// closing while another opens moves nothing below them. Each expansion is a
/// `PanelHeightMorph` inside `content` with its own `key`.
struct PanelExpansionGroup<Key: Hashable, Content: View>: View {
    let expanded: Key?
    let heightChange: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let steps = max(1, (heightChange * displayScale).rounded())
        PanelExpansionDriver(expanded: expanded.map(AnyHashable.init), pixelSteps: steps) { progress in
            content.environment(\.panelExpansionProgress, progress)
        }
    }
}

private extension EnvironmentValues {
    @Entry var panelExpansionProgress: [AnyHashable: Double] = [:]
}

/// A view whose height changes between two known values with its expansion in
/// the enclosing `PanelExpansionGroup`, following `PanelExpansionTiming` frame
/// by frame so the rows below move with it and nothing else. Its content keeps
/// its own size, pinned to the top and clipped to the animated height; animate
/// the content's own changes with `PanelExpansionTiming.animation` so the two
/// stay together.
struct PanelHeightMorph<Content: View>: View {
    let collapsedHeight: CGFloat
    let expandedHeight: CGFloat
    @ViewBuilder let content: Content
    // Observe only this row’s fraction while keeping the shared expansion clock.
    @Environment private var fraction: Double?

    init(key: AnyHashable, collapsedHeight: CGFloat, expandedHeight: CGFloat, @ViewBuilder content: () -> Content) {
        self.collapsedHeight = collapsedHeight
        self.expandedHeight = expandedHeight
        self.content = content()
        _fraction = Environment(\.panelExpansionProgress[key])
    }

    var body: some View {
        let progress = fraction ?? 0
        MorphLayout(height: collapsedHeight + (expandedHeight - collapsedHeight) * progress) {
            content
        }
        .clipShape(VerticalClip())
    }
}

private struct MorphLayout: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.first?.sizeThatFits(.unspecified).width ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

