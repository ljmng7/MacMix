import AppKit
import Observation

@MainActor
@Observable
final class MenuBarPanelCoordinator {
    static let inactivityDuration = Duration.seconds(1)
    private static let touchInactivityDuration = Duration.seconds(3)
    private static let presentationDelay = Duration.milliseconds(32)
    private static let dismissalCleanupDelay = Duration.milliseconds(500)
    /// Space kept between the panel and the bottom of the usable screen.
    private static let panelScreenMargin: CGFloat = 12

    var isPresented = false {
        didSet {
            guard isPresented != oldValue else { return }
            DiagnosticLog.shared.record("interface", "menu_panel_visibility", fields: ["visible": String(isPresented)])
            if !isPresented {
                scheduleDismissalCleanup()
            } else {
                presentationTask?.cancel()
                presentationTask = nil
                dismissalCleanupTask?.cancel()
                dismissalCleanupTask = nil
                if !isTemporary {
                    mode = .fullPanel
                }
                updateMaximumPanelHeight()
                // SwiftUI places the window during this presentation; check it
                // against the status item once that placement has landed.
                Task { @MainActor [weak self] in self?.alignPanelToStatusItem(trigger: "presented") }
            }
        }
    }

    private(set) var mode: SystemVolumePanelMode = .fullPanel
    private(set) var isTemporary = false
    private(set) var sceneFeedback: ScenePanelFeedback?
    private(set) var volumeApp: AudioAppState?
    /// The tallest the panel may grow: the usable height of its screen. A window
    /// that reached past the bottom of the screen would hide the panel's last rows
    /// offscreen, and before macOS 26 it shows a frame lower by the overhang
    /// whenever it shrinks back.
    private(set) var maximumPanelHeight: CGFloat?
    @ObservationIgnored weak var mainWindow: NSWindow?

    func presentAppVolume(_ app: AudioAppState) {
        presentTemporary(mode: .systemVolume)
        guard isTemporary else { return }
        volumeApp = app
    }

    func presentSceneFeedback(_ feedback: ScenePanelFeedback) {
        presentTemporary(mode: .systemVolume)
        guard isTemporary else { return }
        sceneFeedback = feedback
        prepareSceneFeedbackWindow()
    }

    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var presentationTask: Task<Void, Never>?
    @ObservationIgnored private var dismissalCleanupTask: Task<Void, Never>?
    @ObservationIgnored private var isPointerInside = false
    @ObservationIgnored private var isPressedInside = false
    @ObservationIgnored private var isRoutePickerOpen = false
    @ObservationIgnored private var routePickerObserver: NSObjectProtocol?
    @ObservationIgnored private var temporaryInactivityDuration = inactivityDuration
    @ObservationIgnored private var panelPressMonitor: Any?
    @ObservationIgnored private weak var panelWindow: NSWindow?
    @ObservationIgnored let iconAnimator = MenuBarIconAnimator()
    @ObservationIgnored private weak var statusItemWindow: NSWindow?
    @ObservationIgnored private var panelWindowObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var statusItemObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var screenParametersObserver: NSObjectProtocol?
    @ObservationIgnored private var isApplyingPanelHeight = false

    func presentTemporary(mode: SystemVolumePanelMode) {
        sceneFeedback = nil
        volumeApp = nil
        if let panelWindow {
            if panelWindow.isVisible {
                if !isTemporary {
                    return
                }

                if isPresented {
                    self.mode = mode
                    noteTemporaryActivity()
                    return
                }
            } else if isPresented {
                // MenuBarExtraAccess can briefly leave its binding true after
                // the underlying window has already disappeared. Force a real
                // edge so the next true value performs a presentation.
                isPresented = false
            }
        } else if isPresented {
            // Before the first window introspection, the binding is the only
            // reliable indication that the regular panel is already open.
            if isTemporary {
                self.mode = mode
                noteTemporaryActivity()
            }
            return
        }

        dismissalCleanupTask?.cancel()
        dismissalCleanupTask = nil
        self.mode = mode
        isTemporary = true
        guard presentationTask == nil else { return }

        presentationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.presentationDelay)
            } catch {
                return
            }

            guard !Task.isCancelled, let self else { return }
            presentationTask = nil

            guard isTemporary else { return }
            if isPresented, panelWindow?.isVisible != true {
                isPresented = false
                await Task.yield()
            }

            guard isTemporary, !isPresented else { return }
            prepareSceneFeedbackWindow()
            isPresented = true
        }
    }

    func attachPanelWindow(_ window: NSWindow) {
        guard panelWindow !== window else { return }
        panelWindow = window
        prepareSceneFeedbackWindow()
        panelWindowObservers = observeGeometry(of: window, trigger: "panel_geometry")
        if #unavailable(macOS 26.0) {
            panelWindowObservers.append(redrawOnResize(window))
        }
        installPanelPressMonitor()
        observeScreenParameters()
        if statusItemWindow == nil,
           let statusBarWindow = NSApp.windows.first(where: { $0.className.contains("NSStatusBarWindow") }) {
            // The status item introspection runs once at launch and can precede the runtime.
            attachStatusItemWindow(statusBarWindow)
        }
        alignPanelToStatusItem(trigger: "panel_attached")
        updateMaximumPanelHeight()
    }

    /// MenuBarExtra applies a new panel height to the window from a run loop
    /// observer that runs after SwiftUI has committed the content for it, so a
    /// screen refresh can land between the two and show the content a frame
    /// ahead of the window, making the panel twitch (and its glass/shadow trail
    /// on collapse) as its height animates. Resizing the window here, while
    /// SwiftUI is laying out that content, puts both in the same commit and
    /// leaves MenuBarExtra nothing to change.
    func panelHeightDidChange(_ height: CGFloat) {
        guard mode == .fullPanel, let window = panelWindow, window.isVisible, height > 0 else { return }
        let width = window.contentRect(forFrameRect: window.frame).width
        resizePanel(window, to: CGSize(width: width, height: height))
    }

    // MenuBarExtra reuses the full panel's frame. Size the hidden window before ordering
    // it in, and handle a late attachment or a switch from another temporary panel.
    private func prepareSceneFeedbackWindow() {
        guard isTemporary, sceneFeedback != nil, let window = panelWindow else { return }
        resizePanel(window, to: ScenePanelFeedback.size)
    }

    private func resizePanel(_ window: NSWindow, to size: CGSize) {
        guard !isApplyingPanelHeight else { return }
        let content = window.contentRect(forFrameRect: window.frame)
        guard abs(content.height - size.height) >= 0.5 || abs(content.width - size.width) >= 0.5 else { return }
        let rect = NSRect(x: content.minX, y: content.maxY - size.height, width: size.width, height: size.height)
        isApplyingPanelHeight = true
        defer { isApplyingPanelHeight = false }
        window.setFrame(window.frameRect(forContentRect: rect), display: false, animate: false)
    }

    private func observeScreenParameters() {
        guard screenParametersObserver == nil else { return }
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMaximumPanelHeight() }
        }
    }

    /// The panel hangs from the menu bar of the status item's screen, so it may use
    /// that screen's height below the menu bar and above the Dock.
    private func updateMaximumPanelHeight() {
        guard let screen = statusItemWindow?.screen ?? panelWindow?.screen ?? NSScreen.main else { return }
        let height = (screen.visibleFrame.height - Self.panelScreenMargin).rounded(.down)
        if maximumPanelHeight != height { maximumPanelHeight = height }
    }

    func attachStatusItem(_ statusItem: NSStatusItem) {
        keepStatusItemWidthStable(statusItem)
        if let button = statusItem.button { iconAnimator.attach(to: button) }
        guard let window = statusItem.button?.window else { return }
        attachStatusItemWindow(window)
    }

    /// The muted symbol is narrower than the audible one. With a variable
    /// length the item would resize, and shift an open panel, on every mute
    /// change; a fixed length keeps it steady while the button centres the
    /// symbol. Wider scene symbols still get room.
    private func keepStatusItemWidthStable(_ statusItem: NSStatusItem) {
        let symbolWidth = statusItem.button?.image?.size.width ?? 0
        statusItem.length = max(MenuBarIconMetrics.statusItemLength, ceil(symbolWidth))
    }

    private func attachStatusItemWindow(_ window: NSWindow) {
        guard statusItemWindow !== window else { return }
        statusItemWindow = window
        statusItemObservers = observeGeometry(of: window, trigger: "status_item_moved")
        DiagnosticLog.shared.record("interface", "menu_panel_anchor_attached", fields: [
            "anchor_x": String(format: "%.1f", window.frame.minX),
            "anchor_width": String(format: "%.1f", window.frame.width)
        ])
    }

    /// Before macOS 26 the window takes each new size a frame before the content is
    /// laid out for it, so content that grows the window sinks by that frame's
    /// growth and catches up a frame later. Laying out and drawing the content as
    /// soon as the window resizes keeps the two in the same frame.
    private func redrawOnResize(_ window: NSWindow) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                // The panel's own height changes resize the window while SwiftUI is
                // laying out; forcing a layout from inside that would re-enter it.
                guard self?.isApplyingPanelHeight != true, let contentView = window?.contentView else { return }
                contentView.layoutSubtreeIfNeeded()
                contentView.displayIfNeeded()
            }
        }
    }

    private func observeGeometry(of window: NSWindow, trigger: String) -> [NSObjectProtocol] {
        [NSWindow.didMoveNotification, NSWindow.didResizeNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isApplyingPanelHeight else { return }
                    if window === self.panelWindow { self.prepareSceneFeedbackWindow() }
                    self.alignPanelToStatusItem(trigger: trigger)
                }
            }
        }
    }

    /// MenuBarExtra aligns the panel with the status item only when it shows
    /// or resizes the window. If the status item moved in between (its own icon
    /// or a neighbour changed width, which is common right after launch), the
    /// panel stays misaligned until a large content change resizes it.
    private func alignPanelToStatusItem(trigger: String) {
        guard let panel = panelWindow, panel.isVisible,
              let anchor = statusItemWindow?.frame, anchor.width > 0,
              let screen = panel.screen ?? statusItemWindow?.screen else { return }

        // MenuBarExtra aligns the panel's leading edge with the status item's.
        let target = anchor.minX.rounded()
        if trigger == "presented" {
            DiagnosticLog.shared.record("interface", "menu_panel_geometry", fields: [
                "panel_x": String(Int(panel.frame.minX)),
                "panel_width": String(Int(panel.frame.width)),
                "anchor_x": String(format: "%.1f", anchor.minX),
                "anchor_width": String(format: "%.1f", anchor.width)
            ])
        }
        // Leave edge-clamped placements to SwiftUI, and ignore 1 pt rounding
        // differences so the two never correct each other back and forth.
        guard target >= screen.frame.minX, target + panel.frame.width <= screen.frame.maxX,
              abs(panel.frame.minX - target) >= 1.5 else { return }

        DiagnosticLog.shared.record("interface", "menu_panel_realigned", fields: [
            "trigger": trigger,
            "from_x": String(Int(panel.frame.minX)),
            "to_x": String(Int(target)),
            "anchor_x": String(format: "%.1f", anchor.minX),
            "panel_width": String(Int(panel.frame.width))
        ])
        panel.setFrameOrigin(NSPoint(x: target, y: panel.frame.minY))
    }

    func dismissTemporaryPanel() {
        guard isTemporary else { return }

        presentationTask?.cancel()
        presentationTask = nil

        if isPresented {
            isPresented = false
        } else {
            isTemporary = false
            mode = .fullPanel
        }
    }

    func panelDidAppear() {
        observeRoutePicker()
        if isTemporary {
            noteTemporaryActivity()
        }
    }

    // The system AirPlay popover is another window, so the panel must not time out behind it.
    private func observeRoutePicker() {
        guard routePickerObserver == nil else { return }
        routePickerObserver = NotificationCenter.default.addObserver(
            forName: .airPlayRoutePickerPresentationChanged, object: nil, queue: .main
        ) { [weak self] notification in
            let isOpen = notification.object as? Bool == true
            MainActor.assumeIsolated {
                self?.isRoutePickerOpen = isOpen
                self?.noteTemporaryActivity()
            }
        }
    }

    func noteTemporaryActivity() {
        guard isPresented, isTemporary else { return }
        hideTask?.cancel()
        guard !isPointerInside, !isPressedInside, !isRoutePickerOpen else {
            hideTask = nil
            return
        }

        let duration = temporaryInactivityDuration
        hideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: duration)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.dismissTemporaryPanel()
        }
    }

    func setPointerInside(_ isInside: Bool) {
        guard isTemporary else { return }
        isPointerInside = isInside
        if isInside {
            temporaryInactivityDuration = Self.inactivityDuration
            hideTask?.cancel()
            hideTask = nil
        } else {
            noteTemporaryActivity()
        }
    }

    /// Touch never hovers, so a press inside the temporary panel keeps it open
    /// until the finger lifts, and a press without hover leaves it up longer.
    private func installPanelPressMonitor() {
        guard panelPressMonitor == nil else { return }
        var mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp]
        if #available(macOS 26.0, *) { mask.insert(.mouseCancelled) }
        panelPressMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window === self.panelWindow else { return }
                self.setPressedInside(event.type == .leftMouseDown)
            }
            return event
        }
    }

    private func setPressedInside(_ isPressed: Bool) {
        guard isTemporary, isPressedInside != isPressed else { return }
        isPressedInside = isPressed
        if isPressed {
            hideTask?.cancel()
            hideTask = nil
        } else {
            if !isPointerInside { temporaryInactivityDuration = Self.touchInactivityDuration }
            noteTemporaryActivity()
        }
    }

    private func scheduleDismissalCleanup() {
        hideTask?.cancel()
        hideTask = nil
        isPointerInside = false
        isPressedInside = false
        temporaryInactivityDuration = Self.inactivityDuration

        dismissalCleanupTask?.cancel()
        dismissalCleanupTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.dismissalCleanupDelay)
            } catch {
                return
            }

            // Sleep may already have completed when a new presentation cancels this task.
            guard !Task.isCancelled, let self, !isPresented, presentationTask == nil else { return }
            isTemporary = false
            mode = .fullPanel
            dismissalCleanupTask = nil
        }
    }
}

struct ScenePanelFeedback: Equatable {
    static let size = CGSize(width: 240, height: 60)

    let name: String
    let symbol: String
    let color: String
    let isEnabled: Bool
}
