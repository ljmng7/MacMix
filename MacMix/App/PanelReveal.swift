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

    static func progress(after elapsed: TimeInterval) -> Double {
        guard elapsed > 0 else { return 0 }
        guard elapsed < settleDuration else { return 1 }
        let phase = 2 * .pi / response * elapsed
        return 1 - (1 + phase) * exp(-phase)
    }
}

/// One expansion or collapse in flight: where it started, where it goes and when.
struct PanelExpansionTransition: Equatable {
    let from: Double
    let to: Double
    let start: Date

    func progress(at date: Date) -> Double {
        from + (to - from) * PanelExpansionTiming.progress(after: date.timeIntervalSince(start))
    }
}

/// Drives a panel expansion frame by frame instead of through a SwiftUI
/// animation. A SwiftUI animation would move the rows below with their own
/// geometry animation on top of the changing height, so they would drift from
/// the edge they should follow; here the height is the only thing that moves
/// and everything below is laid out against it, as in a macOS menu.
private struct PanelExpansionDriver<Content: View>: View {
    let isExpanded: Bool
    @ViewBuilder let content: (_ progress: Double) -> Content

    /// The state the last transition finished in. The first update after a
    /// toggle still draws this state, before the transition starts, so nothing
    /// jumps to the far end for a frame.
    @State private var settledExpanded: Bool
    @State private var transition: PanelExpansionTransition?
    @State private var displayedProgress: Double

    init(isExpanded: Bool, @ViewBuilder content: @escaping (_ progress: Double) -> Content) {
        self.isExpanded = isExpanded
        self.content = content
        _settledExpanded = State(initialValue: isExpanded)
        _displayedProgress = State(initialValue: isExpanded ? 1 : 0)
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            timeline
        } else {
            let target = isExpanded ? 1.0 : 0.0
            content(displayedProgress)
                .background {
                    if displayedProgress != target {
                        PanelDisplayLink(from: displayedProgress, to: target) { value in
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { displayedProgress = value }
                        }
                        // A reversal starts a new link at the last delivered height.
                        .id(isExpanded)
                        .frame(width: 0, height: 0)
                    }
                }
        }
    }

    private var timeline: some View {
        TimelineView(.animation(paused: transition == nil)) { context in
            content(progress(at: context.date))
        }
        .onChange(of: isExpanded) { _, expanded in
            let now = Date()
            // Reversing mid-way starts from where the edge is now.
            let from = transition?.progress(at: now) ?? (expanded ? 0 : 1)
            var noAnimation = Transaction()
            noAnimation.disablesAnimations = true
            withTransaction(noAnimation) {
                transition = PanelExpansionTransition(from: from, to: expanded ? 1 : 0, start: now)
            }
        }
        .task(id: transition) {
            guard let transition else { return }
            try? await Task.sleep(for: .seconds(PanelExpansionTiming.settleDuration))
            guard !Task.isCancelled, self.transition == transition else { return }
            var noAnimation = Transaction()
            noAnimation.disablesAnimations = true
            withTransaction(noAnimation) {
                settledExpanded = transition.to == 1
                self.transition = nil
            }
        }
    }

    private func progress(at date: Date) -> Double {
        if let transition { return transition.progress(at: date) }
        return settledExpanded ? 1 : 0
    }
}

/// On older systems the hosting window resizes synchronously with each layout.
/// Start timing on its display's first refresh, after the reveal has been mounted.
private struct PanelDisplayLink: NSViewRepresentable {
    let from: Double
    let to: Double
    let update: (Double) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.start(in: view)
        return view
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        let transition: PanelDisplayLink
        private var link: CADisplayLink?
        private var previousFrame: CFTimeInterval?
        private var elapsed: CFTimeInterval = 0

        init(_ transition: PanelDisplayLink) { self.transition = transition }

        func start(in view: NSView) {
            let link = view.displayLink(target: self, selector: #selector(tick(_:)))
            self.link = link
            link.add(to: .main, forMode: .common)
        }

        @objc private func tick(_ link: CADisplayLink) {
            let frame = link.targetTimestamp
            defer { previousFrame = frame }
            guard let previousFrame else { return }
            // A cold EQ layout can occupy several refreshes. Counting that stall
            // as motion skips the opening rows on the first frame that is drawn.
            let interval = min(frame - link.timestamp, 1.0 / 30)
            elapsed += max(0, min(frame - previousFrame, interval))
            let fraction = PanelExpansionTiming.progress(after: elapsed)
            if fraction == 1 {
                stop()
                transition.update(transition.to)
            } else {
                transition.update(transition.from + (transition.to - transition.from) * fraction)
            }
        }

        func stop() {
            link?.invalidate()
            link = nil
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

    init(isExpanded: Bool, spacing: CGFloat = 0,
         @ViewBuilder content: () -> Content,
         @ViewBuilder background: () -> Background) {
        self.isExpanded = isExpanded
        self.spacing = spacing
        self.content = content()
        self.background = background()
    }

    var body: some View {
        PanelExpansionDriver(isExpanded: isExpanded) { progress in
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
                .coordinateSpace(name: revealSpace)
                .transformEnvironment(\.panelRevealEdges) { edges in
                    if progress < 1 {
                        edges.append(PanelRevealEdge(space: revealSpace, band: min(26, 156 * (1 - progress))))
                    }
                }
            }
        }
    }

    private var mountsBeforeFirstFrame: Bool {
        if #available(macOS 26.0, *) { return false }
        return isExpanded
    }
}

extension PanelReveal where Background == EmptyView {
    init(isExpanded: Bool, spacing: CGFloat = 0, @ViewBuilder content: () -> Content) {
        self.init(isExpanded: isExpanded, spacing: spacing, content: content) { EmptyView() }
    }
}

// Sample the moving gradient at each foreground row. Card fills and window
// vibrancy stay in their normal drawing hierarchy throughout the transition.
private struct PanelRevealEdge: Sendable {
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

    private func heights(width: CGFloat?, subviews: Subviews) -> (top: CGFloat, middle: CGFloat, bottom: CGFloat) {
        guard subviews.count == 3 else { return (0, 0, 0) }
        let proposal = ProposedViewSize(width: width, height: nil)
        let top = subviews[0].sizeThatFits(proposal).height
        let bottom = subviews[2].sizeThatFits(proposal).height
        let middle = subviews[1].sizeThatFits(proposal).height
        let room = (maximumHeight ?? .infinity) - top - bottom
        return (top, max(0, min(middle, room)), bottom)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let h = heights(width: proposal.width, subviews: subviews)
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: h.top + h.middle + h.bottom)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let h = heights(width: bounds.width, subviews: subviews)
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

/// A view whose height changes between two known values with an expansion,
/// following `PanelExpansionTiming` frame by frame so the rows below move with
/// it and nothing else. Its content keeps its own size, pinned to the top and
/// clipped to the animated height; animate the content's own changes with
/// `PanelExpansionTiming.animation` so the two stay together.
struct PanelHeightMorph<Content: View>: View {
    let isExpanded: Bool
    let collapsedHeight: CGFloat
    let expandedHeight: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        PanelExpansionDriver(isExpanded: isExpanded) { progress in
            MorphLayout(height: collapsedHeight + (expandedHeight - collapsedHeight) * progress) {
                content
            }
            .clipShape(VerticalClip())
        }
    }
}

private struct MorphLayout: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).width
        return CGSize(width: proposal.width ?? width ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

