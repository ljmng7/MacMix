import AppKit
import SwiftUI

/// Keep the grouped Form as the only scrolling container around the controls.
struct PanelSwipeContainer: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 27.0, *) {
            content.swipeActionsContainer()
        } else {
            content.modifier(LegacyPanelSwipeContainer())
        }
    }
}

private enum PanelSwipeAction: CaseIterable {
    case pin, unpin, hide

    // Native swipe actions style the icon and title separately.
    @ViewBuilder var label: some View {
        switch self {
        case .pin: Label("Pin", systemImage: "pin.fill")
        case .unpin: Label("Unpin", systemImage: "pin.slash.fill")
        case .hide: Label("Hide", systemImage: "eye.slash.fill")
        }
    }

    var legacyLabel: some View {
        label
            .labelStyle(PanelSwipeLabelStyle())
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 13)
            .fixedSize()
            .frame(minWidth: 78)
    }
}

private struct PanelSwipeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

struct PanelRowOrganizationActions: ViewModifier {
    let isPinned: Bool
    let onTogglePin: () -> Void
    let onHide: (() -> Void)?

    fileprivate var pinAction: PanelSwipeAction { isPinned ? .unpin : .pin }

    func body(content: Content) -> some View {
        if #available(macOS 27.0, *) {
            let pinnableRow = content
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button(action: onTogglePin) { pinAction.label }
                        .tint(.orange)
                }
            // An empty native swipeActions still lets the row slide on that edge.
            if let onHide {
                pinnableRow.swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(action: onHide) { PanelSwipeAction.hide.label }
                        .tint(Color(nsColor: .systemGray))
                }
            } else {
                pinnableRow
            }
        } else {
            content.modifier(LegacyPanelSwipeRow(actions: self))
        }
    }
}

// Before macOS 27, swipeActions requires a List. Track horizontal scroll
// gestures separately so the native slider owns its entire mouse drag.
private extension EnvironmentValues {
    @Entry var panelSwipeCoordinator: PanelSwipeCoordinator?
}

private struct LegacyPanelSwipeContainer: ViewModifier {
    @State private var coordinator = PanelSwipeCoordinator()

    func body(content: Content) -> some View {
        content
            .environment(\.panelSwipeCoordinator, coordinator)
            .background {
                // Measure the three localized labels once per Form, including when
                // the first scroll event is a discrete wheel step.
                ZStack {
                    ForEach(PanelSwipeAction.allCases, id: \.self) { action in
                        action.legacyLabel
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                                coordinator.buttonWidths[action] = ceil(width)
                            }
                    }
                }
                .hidden()
            }
            .onAppear { coordinator.start() }
            .onDisappear { coordinator.stop() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
                if let window = note.object as? NSWindow { coordinator.dismiss(in: window) }
            }
    }
}

/// Sample finger motion only. A lift (or momentum event) is not a zero-speed sample.
private struct PanelSwipeVelocity {
    private var samples: [(time: TimeInterval, delta: CGFloat)] = []

    mutating func record(_ delta: CGFloat, at time: TimeInterval) {
        samples.removeAll { $0.time < time - 0.05 }
        samples.append((time, delta))
    }

    var value: CGFloat {
        guard let start = samples.first?.time, let end = samples.last?.time, end > start else { return 0 }
        return samples.reduce(0) { $0 + $1.delta } / (end - start)
    }
}

@MainActor
@Observable
final class PanelSwipeState {
    struct Metrics {
        let rowWidth: CGFloat
        let leading: CGFloat
        let trailing: CGFloat?

        func width(for edge: HorizontalEdge) -> CGFloat? {
            edge == .leading ? leading : trailing
        }
    }

    private(set) var offset: CGFloat = 0
    private(set) var fullSwipe: HorizontalEdge?
    @ObservationIgnored private var distance: CGFloat = 0
    @ObservationIgnored private var didSnap = false
    @ObservationIgnored private var velocity = PanelSwipeVelocity()

    // Calibrated against a single non-destructive action in a macOS 27.4 Form.
    static let scrollScale: CGFloat = 0.72
    private static let snap = Animation.spring(response: 0.15, dampingFraction: 1)
    private static let settleSpring = Animation.interpolatingSpring(mass: 1, stiffness: 200, damping: 100)

    static func fullSwipeThreshold(revealWidth: CGFloat) -> CGFloat {
        max(230, revealWidth + 20)
    }

    /// Positive distances reveal the leading action, independent of layout direction.
    func move(by delta: CGFloat, in metrics: Metrics, timestamp: TimeInterval? = nil) {
        let step = delta * Self.scrollScale
        if let timestamp { velocity.record(step, at: timestamp) }
        distance += step

        // A reversal must first close the exposed side. Retain the finger's
        // translation in case the next event continues across to the other side.
        let edge: HorizontalEdge = distance > 0 ? .leading : .trailing
        guard let width = metrics.width(for: edge), distance != 0, offset * distance >= 0 else {
            fullSwipe = nil
            offset = 0
            return
        }

        let threshold = Self.fullSwipeThreshold(revealWidth: width)
        guard abs(distance) >= threshold else {
            fullSwipe = nil
            offset = distance
            return
        }
        // A single large initial delta can expand the row, but only crossing
        // from an already revealed action arms it for execution on release.
        if offset != 0, abs(offset) < threshold { fullSwipe = edge }
        guard !didSnap else {
            offset = distance
            return
        }

        // Snap once, then follow the finger from the expanded position. Pulling
        // back below the same threshold disarms the action without a second snap.
        didSnap = true
        let overshoot = (abs(distance) - threshold) * 0.25
        let expanded = max(metrics.rowWidth, threshold + overshoot)
        distance = edge == .leading ? expanded : -expanded
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : Self.snap) {
            offset = distance
        }
    }

    func finish(in metrics: Metrics, cancelled: Bool) -> HorizontalEdge? {
        let edge: HorizontalEdge = offset > 0 ? .leading : .trailing
        guard !cancelled, offset != 0, let width = metrics.width(for: edge) else {
            close()
            return nil
        }
        // A fast flick back closes even a fully expanded action.
        let speed = velocity.value
        let shouldOpen = abs(speed) > 50 ? speed * offset > 0 : abs(offset) > width / 2
        if !shouldOpen || abs(offset) >= Self.fullSwipeThreshold(revealWidth: width) {
            let action = shouldOpen ? fullSwipe : nil
            close()
            return action
        }
        settle(at: edge == .leading ? width : -width)
        return nil
    }

    func close() { settle(at: 0) }

    private func settle(at value: CGFloat) {
        fullSwipe = nil
        didSnap = false
        velocity = PanelSwipeVelocity()
        distance = value
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : Self.settleSpring) {
            offset = value
        }
    }

    // The capsule is initially concealed, then grows from its resting center.
    // Once fully revealed it stretches with the row without enlarging the label.
    static func buttonScale(distance: CGFloat) -> CGFloat {
        // The icon-and-title reveal uses a fixed 70 pt item and 8 pt spacing,
        // even if the localized title needs a wider resting capsule.
        min(1, max(0, (distance - 32) / 54))
    }
}

private struct LegacyPanelSwipeRow: ViewModifier {
    let actions: PanelRowOrganizationActions
    @Environment(\.panelSwipeCoordinator) private var coordinator
    @Environment(\.layoutDirection) private var direction
    @State private var swipe = PanelSwipeState()

    func body(content: Content) -> some View {
        let offset = swipe.offset
        content
            .disabled(offset != 0)
            .offset(x: direction == .rightToLeft ? -offset : offset)
            .overlay {
                if let coordinator {
                    LegacyPanelSwipeButton(offset: offset, actions: actions, coordinator: coordinator)
                        .allowsHitTesting(offset != 0)
                }
            }
            .padding(.horizontal, 10)
            .clipped()
            .padding(.horizontal, -10)
            .background {
                PanelSwipeRegion(coordinator: coordinator, swipe: swipe, actions: actions, direction: direction)
            }
            .sensoryFeedback(.alignment, trigger: swipe.fullSwipe) { _, edge in edge != nil }
            .onChange(of: actions.onHide != nil) { _, allowed in
                if !allowed && swipe.offset < 0 { coordinator?.dismiss() }
            }
    }
}

/// Interpolate the reveal space with the row. Drive the capsule's own spring
/// from the target, so it doesn't lag behind a second time as the row settles.
private struct LegacyPanelSwipeButton: View, Animatable {
    static let inset: CGFloat = 8
    let offset: CGFloat
    let actions: PanelRowOrganizationActions
    let coordinator: PanelSwipeCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var presentationOffset: CGFloat?

    var animatableData: CGFloat {
        get { presentationOffset ?? offset }
        set { presentationOffset = newValue }
    }

    var body: some View {
        if offset != 0 {
            let leading = offset > 0
            let action = leading ? actions.pinAction : .hide
            let alignment: Alignment = leading ? .leading : .trailing
            let width = coordinator.revealWidth(action)
            let amount = abs(animatableData)
            let scale = PanelSwipeState.buttonScale(distance: abs(offset))
            Button {
                coordinator.dismiss()
                if leading { actions.onTogglePin() } else { actions.onHide?() }
            } label: {
                action.legacyLabel
                    .foregroundStyle(.white)
                    .frame(width: max(width, amount) - 2 * Self.inset, height: 24)
                    .background(leading ? Color.orange : Color(nsColor: .systemGray), in: Capsule())
            }
            .buttonStyle(.plain)
            .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.7)) { button in
                button.scaleEffect(reduceMotion ? 1 : scale).opacity(scale < 0.3 ? 0 : scale)
            }
            .padding(.horizontal, Self.inset)
            .frame(width: amount, alignment: alignment)
            .clipped()
            .contentShape(Rectangle())
            .frame(minWidth: 0, maxWidth: .infinity, alignment: alignment)
            .transition(.identity)
        }
    }
}

/// A passive marker stays at the original position as the row slides.
final class PanelSwipeMarker: NSView {
    fileprivate var region: PanelSwipeRegion?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func contains(_ point: NSPoint, in window: NSWindow?) -> Bool {
        guard let window, self.window === window, !isHiddenOrHasHiddenAncestor else { return false }
        // In a SwiftUI Form the unclipped visibleRect can span several rows.
        return bounds.intersection(visibleRect).contains(convert(point, from: nil))
    }
}

private struct PanelSwipeRegion: NSViewRepresentable {
    let coordinator: PanelSwipeCoordinator?
    let swipe: PanelSwipeState
    let actions: PanelRowOrganizationActions
    let direction: LayoutDirection

    func makeNSView(context: Context) -> PanelSwipeMarker { PanelSwipeMarker() }

    func updateNSView(_ view: PanelSwipeMarker, context: Context) {
        if view.region?.coordinator !== coordinator {
            view.region?.coordinator?.rows.remove(view)
            coordinator?.rows.add(view)
        }
        view.region = self
    }

    static func dismantleNSView(_ view: PanelSwipeMarker, coordinator: ()) {
        view.region?.coordinator?.rows.remove(view)
        view.region = nil
    }
}

/// One monitor per visible panel. Resolve the row and axis once per gesture,
/// not on every frame, and never turn inertial scrolling into a second action.
@MainActor
private final class PanelSwipeCoordinator {
    let rows = NSHashTable<PanelSwipeMarker>.weakObjects()
    var buttonWidths: [PanelSwipeAction: CGFloat] = [:]
    private weak var active: PanelSwipeMarker?
    private enum Axis { case undecided, horizontal, vertical }
    private var axis: Axis = .undecided
    private var wheelEnd: Task<Void, Never>?
    nonisolated(unsafe) private var monitor: Any?

    func revealWidth(_ action: PanelSwipeAction) -> CGFloat {
        (buttonWidths[action] ?? 78) + 2 * LegacyPanelSwipeButton.inset
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel, .leftMouseDown, .rightMouseDown, .keyDown]
        ) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        dismiss()
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func dismiss(in window: NSWindow? = nil) {
        guard window == nil || active?.window === window else { return }
        wheelEnd?.cancel()
        wheelEnd = nil
        active?.region?.swipe.close()
        active = nil
        axis = .undecided
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.type == .scrollWheel else {
            guard let active, let region = active.region else { return false }
            guard region.swipe.offset != 0 else {
                dismiss()
                return false
            }
            if event.type == .leftMouseDown, active.contains(event.locationInWindow, in: event.window) {
                let x = active.convert(event.locationInWindow, from: nil).x
                let leading = region.direction == .rightToLeft ? active.bounds.maxX - x : x - active.bounds.minX
                let offset = region.swipe.offset
                if offset > 0 ? leading < offset : leading > active.bounds.width + offset { return false }
                dismiss()
                return true
            }
            let escape = event.type == .keyDown && event.keyCode == 53
            dismiss()
            return escape
        }

        // Finish the finger gesture even if inertia starts in the same event.
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            return scroll(in: event.window, at: event.locationInWindow, phase: event.phase, dx: 0, dy: 0)
        }
        guard event.momentumPhase.isEmpty, !event.phase.contains(.mayBegin),
              NSEvent.pressedMouseButtons & 1 == 0 else { return false }
        return scroll(in: event.window, at: event.locationInWindow, phase: event.phase,
                      dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                      precise: event.hasPreciseScrollingDeltas, timestamp: event.timestamp)
    }

    func scroll(in window: NSWindow?, at point: NSPoint, phase: NSEvent.Phase,
                dx: CGFloat, dy: CGFloat, precise: Bool = true, timestamp: TimeInterval? = nil) -> Bool {
        if phase.contains(.began), wheelEnd != nil { dismiss() }
        if phase.contains(.began) || phase.isEmpty { axis = .undecided }
        if axis == .undecided, dx != 0 || dy != 0 {
            guard abs(dx) > abs(dy),
                  let row = rows.allObjects.first(where: { $0.contains(point, in: window) }) else {
                dismiss()
                axis = .vertical
                return false
            }
            if active !== row { dismiss() }
            active = row
            axis = .horizontal
        }
        guard axis == .horizontal, let active, active.window === window, let region = active.region else { return false }
        let metrics = metrics(for: region, width: active.bounds.width)
        let delta = region.direction == .rightToLeft ? -dx : dx
        if phase.isEmpty {
            // Some virtual pointing devices deliver a stream of wheel events
            // without phases. A single notch may reveal, but can't commit.
            let points = precise ? abs(delta) : abs(delta) * 10
            var step = min(64, points)
            if !precise, wheelEnd == nil {
                let offset = region.swipe.offset
                let side = offset == 0 ? delta : offset
                let width = metrics.width(for: side > 0 ? .leading : .trailing) ?? 0
                if offset * delta > 0 {
                    let remaining = PanelSwipeState.fullSwipeThreshold(revealWidth: width) - width
                    step = min(step, remaining / 2 / PanelSwipeState.scrollScale)
                } else {
                    step = max(step, (width / 2 + 1) / PanelSwipeState.scrollScale)
                }
            }
            region.swipe.move(by: delta > 0 ? step : -step, in: metrics)
            wheelEnd?.cancel()
            wheelEnd = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                self?.finish(cancelled: false)
            }
            return true
        }
        if phase.contains(.cancelled) || phase.contains(.ended) {
            finish(cancelled: phase.contains(.cancelled))
        } else if phase.contains(.began) || phase.contains(.changed) {
            region.swipe.move(by: delta, in: metrics, timestamp: timestamp)
        }
        return true
    }

    private func metrics(for region: PanelSwipeRegion, width: CGFloat) -> PanelSwipeState.Metrics {
        .init(rowWidth: width, leading: revealWidth(region.actions.pinAction),
              trailing: region.actions.onHide == nil ? nil : revealWidth(.hide))
    }

    private func finish(cancelled: Bool) {
        wheelEnd?.cancel()
        wheelEnd = nil
        axis = .undecided
        guard let active, let region = active.region, active.window != nil,
              !active.isHiddenOrHasHiddenAncestor else {
            dismiss()
            return
        }
        let action = region.swipe.finish(in: metrics(for: region, width: active.bounds.width),
                                         cancelled: cancelled)
        if region.swipe.offset == 0 { self.active = nil }
        switch action {
        case .leading: region.actions.onTogglePin()
        case .trailing: region.actions.onHide?()
        case nil: break
        }
    }
}
