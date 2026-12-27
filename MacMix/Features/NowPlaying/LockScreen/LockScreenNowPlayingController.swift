//
//  LockScreenNowPlayingController.swift
//  MacMix
//

import AppKit
import Observation
import SwiftUI

/// Shows the Now Playing card above the lock screen while a session is available.
@MainActor
final class LockScreenNowPlayingController {
    static let enabledKey = "MacMix.LockScreenNowPlaying.Enabled"

    #if DEBUG
    /// Debug builds can show the card on the desktop as well, with its text forced light
    /// or dark, to check its look without locking. Set in Settings.
    static let previewModeKey = "MacMix.LockScreenNowPlaying.PreviewMode"

    enum PreviewMode: String {
        case off
        /// The light colour scheme: dark text on the glass.
        case light
        /// The dark colour scheme: white text on the glass.
        case dark
    }
    #endif

    /// Lets the system lock animation finish before the card fades in, so it does not
    /// appear in the middle of the transition.
    private static let presentationDelay: Duration = .milliseconds(450)
    private static let fadeInDuration: TimeInterval = 0.4
    private static let fadeOutDuration: TimeInterval = 0.2
    /// Transparent margin around the card for what the glass draws outside it.
    private static let renderBleed: CGFloat = 34

    private let model: NowPlayingModel
    private let audioModel: AudioModel
    private let cardState = LockScreenCardState()
    private let lockState = LockScreenStateMonitor()
    private let defaults: UserDefaults
    private var hasStudioAccess: Bool
    private var panel: LockScreenPanel?
    /// The card inside the panel, resized between the player and the output list.
    private var card: LockScreenCardStack?
    private var cardResize: LockScreenCardResize?
    /// Closes the output list on a click anywhere else on the lock screen.
    private var outsideClickMonitor: Any?
    /// Follow the pointer so the panel only takes clicks over the card itself.
    private var pointerMonitors: [Any] = []
    private var space: LockScreenSpace?
    /// Set when presenting fails, so a broken SkyLight setup is not retried until the next lock.
    private var presentationFailed = false
    /// The pending delayed presentation or the fade-out that removes the panel.
    private var transition: Task<Void, Never>?
    private var isPresenting = false
    /// Watches for a new wallpaper or appearance while the card is up.
    private var wallpaperWatch: DispatchSourceFileSystemObject?
    private var screenObserver: NSObjectProtocol?
    private var appearanceObserver: NSObjectProtocol?
    private var toneRefresh: Task<Void, Never>?
    /// The card's glass, kept to frost it behind dark text.
    private var glassBackground: NSView?

    init(model: NowPlayingModel, audioModel: AudioModel, defaults: UserDefaults, hasStudioAccess: Bool) {
        self.model = model
        self.audioModel = audioModel
        self.defaults = defaults
        self.hasStudioAccess = hasStudioAccess
        observe()
        observeCardSize()
        observeSettings()
        update()
    }

    func updateStudioAccess(_ enabled: Bool) {
        hasStudioAccess = enabled
        update()
    }

    private var isEnabled: Bool {
        defaults.bool(forKey: Self.enabledKey)
    }

    #if DEBUG
    private var previewMode: PreviewMode {
        PreviewMode(rawValue: defaults.string(forKey: Self.previewModeKey) ?? "") ?? .off
    }

    private var previewsUnlocked: Bool {
        previewMode != .off
    }
    #else
    private let previewsUnlocked = false
    #endif

    /// The settings toggle and the debug preview take effect at once.
    private var defaultsObserver: NSObjectProtocol?
    private var observedSettings: [String] = []

    private var currentSettings: [String] {
        #if DEBUG
        [String(isEnabled), previewMode.rawValue]
        #else
        [String(isEnabled)]
        #endif
    }

    private func observeSettings() {
        observedSettings = currentSettings
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.currentSettings != self.observedSettings else { return }
                self.observedSettings = self.currentSettings
                self.update()
                self.refreshGlassContentScheme()
            }
        }
    }

    private var isScreenActive: Bool {
        (lockState.isLocked || previewsUnlocked)
            && !lockState.areDisplaysAsleep
    }

    private var shouldPresent: Bool {
        isScreenActive && model.lockScreenSession != nil
    }

    private func observe() {
        withObservationTracking {
            _ = shouldPresent
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observe()
                self?.update()
            }
        }
    }

    private var cardSize: CGSize {
        guard cardState.showsOutputs else {
            return LockScreenNowPlayingCard.size
        }
        // Pin order doesn't affect height. Count visible AirPlay sources and
        // regular devices without sorting the panel's rows.
        let count = audioModel.outputState.selectionDevices.reduce(into: 0) { count, device in
            if !audioModel.panelOrganization.isOutputHidden(OutputRow.orderKey(device)) { count += 1 }
        }
        return LockScreenOutputMetrics.size(rowCount: count)
    }

    private func observeCardSize() {
        let size = withObservationTracking {
            cardSize
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeCardSize() }
        }
        updateOutsideClickMonitor()
        guard let card else {
            return
        }
        let target = Self.cardViewFrame(size: size, in: card.container.bounds)
        guard target != card.frame else {
            return
        }
        cardResize = LockScreenCardResize(card: card, to: target) { [weak self] in
            // The card changed under a pointer that may not move again.
            self?.updateMousePassThrough()
        }
    }

    private func updateOutsideClickMonitor() {
        let wantsMonitor = cardState.showsOutputs && panel != nil
        if wantsMonitor, outsideClickMonitor == nil {
            // Clicks in the card's own window are not reported here, only those going
            // to the lock screen around it.
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.cardState.showsOutputs = false
                }
            }
        } else if !wantsMonitor, let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    /// The panel is much larger than the card: it leaves room for the glass to draw past
    /// its edges and for the tallest output list. A window takes every click inside its
    /// frame, even over transparent pixels, so the panel lets clicks through while the
    /// pointer is outside the card. They then reach the lock screen, where the outside
    /// click monitor sees them and closes the output list.
    private func startTrackingPointer() {
        updateMousePassThrough()
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseUp, .rightMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateMousePassThrough()
            }
        }) {
            pointerMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.updateMousePassThrough()
            }
            return event
        }) {
            pointerMonitors.append(local)
        }
    }

    private func stopTrackingPointer() {
        pointerMonitors.forEach(NSEvent.removeMonitor)
        pointerMonitors.removeAll()
    }

    private func updateMousePassThrough() {
        guard let panel, let card else {
            return
        }
        // A drag that started on the card, such as on the volume slider, keeps the
        // card's clicks until it ends, wherever the pointer goes.
        guard NSEvent.pressedMouseButtons == 0 else {
            return
        }
        let ignores = !card.containsScreenPoint(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents != ignores {
            panel.ignoresMouseEvents = ignores
        }
    }

    private func update() {
        if !lockState.isLocked {
            presentationFailed = false
        }
        // Discover the first session even when there is no card to present yet.
        model.setLockScreenActive(isScreenActive && isEnabled && hasStudioAccess)
        if shouldPresent, isEnabled, hasStudioAccess {
            schedulePresentation()
        } else {
            if lockState.isLocked, panel == nil, model.lockScreenSession != nil {
                DiagnosticLog.shared.record("lock_screen", "card_skipped", fields: [
                    "enabled": String(isEnabled),
                    "studioAccess": String(hasStudioAccess),
                ])
            }
            // Sleeping displays show nothing, so there is no point in animating.
            dismiss(animated: !lockState.areDisplaysAsleep)
        }
    }

    private func schedulePresentation() {
        guard !isPresenting, !presentationFailed else {
            return
        }
        isPresenting = true
        transition?.cancel()
        if let panel {
            // Locked again, or the session came back, while the card was fading out.
            fadeIn(panel)
            return
        }
        let tone = lookUpGlassContentScheme()
        transition = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.presentationDelay)
            guard !Task.isCancelled else { return }
            if let scheme = await tone?.value {
                self?.cardState.glassContentScheme = scheme
            }
            self?.present()
            self?.applyGlassUnderlay(animated: false)
        }
    }

    private func present() {
        guard panel == nil, let screen = NSScreen.screens.first else {
            return
        }
        guard let space = space ?? LockScreenSpace.make() else {
            presentationFailed = true
            isPresenting = false
            return
        }
        self.space = space
        cardState.showsOutputs = false

        // Liquid Glass draws its shadow and refracted rim past its bounds; a window the
        // size of the card clips them into hard edges and square corners. The window is
        // as tall as the longest output list, which grows up from the card's bottom edge;
        // its transparent part lets clicks through.
        let panel = LockScreenPanel(
            contentRect: Self.panelFrame(on: screen).insetBy(dx: -Self.renderBleed, dy: -Self.renderBleed)
        )
        panel.contentView = makeCardView()
        panel.alphaValue = 0
        // A window that was never ordered in belongs to no space, so it cannot be moved yet.
        panel.orderFrontRegardless()
        space.add(panel)
        self.panel = panel
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, let screen = NSScreen.screens.first else { return }
                let frame = Self.panelFrame(on: screen)
                panel.setFrameOrigin(NSPoint(x: frame.minX - Self.renderBleed, y: frame.minY - Self.renderBleed))
                self.refreshGlassContentScheme()
            }
        }
        startTrackingPointer()
        startWatchingWallpaper()
        fadeIn(panel)
        DiagnosticLog.shared.record("lock_screen", "card_presented", fields: [
            "screens": String(NSScreen.screens.count)])
    }

    private func fadeIn(_ panel: NSPanel) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeInDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            panel.animator().alphaValue = 1
        }
    }

    private func dismiss(animated: Bool) {
        guard isPresenting || panel != nil else {
            return
        }
        isPresenting = false
        transition?.cancel()
        transition = nil
        guard let panel else {
            return
        }
        guard animated else {
            removePanel()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeOutDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }
        transition = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.fadeOutDuration))
            guard !Task.isCancelled else { return }
            self?.removePanel()
        }
    }

    private func removePanel() {
        guard let panel else {
            return
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        panel.orderOut(nil)
        space?.remove(panel)
        space?.tearDown()
        self.panel = nil
        card = nil
        glassBackground = nil
        cardResize = nil
        cardState.showsOutputs = false
        updateOutsideClickMonitor()
        stopTrackingPointer()
        stopWatchingWallpaper()
        DiagnosticLog.shared.record("lock_screen", "card_dismissed")
    }

    /// Draws the pre-macOS 26 card on newer systems, to check its look without a VM. Only
    /// the drawing changes, not how the lock screen space behaves on older releases. Read
    /// each time the card is created:
    /// `defaults write jazmin.MacMix.debug MacMix.LockScreenNowPlaying.ForceLegacyStyle -bool true`
    private static var forcesLegacyStyle: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "MacMix.LockScreenNowPlaying.ForceLegacyStyle")
        #else
        false
        #endif
    }

    private func makeCardView() -> NSView {
        let canvas = Self.canvasSize
        let container = NSView(frame: NSRect(
            x: 0,
            y: 0,
            width: canvas.width + Self.renderBleed * 2,
            height: canvas.height + Self.renderBleed * 2
        ))
        let usesGlass = Self.usesGlass
        let content = NSHostingView(rootView: LockScreenNowPlayingCard(
            model: model,
            audioModel: audioModel,
            state: cardState,
            usesGlass: usesGlass
        ))
        let background: NSView
        if #available(macOS 26.0, *), usesGlass {
            background = LockScreenGlassView(
                content: NSView(),
                size: LockScreenNowPlayingCard.size,
                cornerRadius: LockScreenNowPlayingCard.cornerRadius,
                adjustsUnderlay: true
            )
            glassBackground = background
        } else {
            background = NSHostingView(rootView: LockScreenTintedGlass(cornerRadius: LockScreenNowPlayingCard.cornerRadius))
        }
        let card = LockScreenCardStack(
            container: container,
            background: background,
            content: content,
            contentFrame: container.bounds.insetBy(dx: Self.renderBleed, dy: Self.renderBleed),
            cornerRadius: LockScreenNowPlayingCard.cornerRadius
        )
        card.frame = Self.cardViewFrame(size: LockScreenNowPlayingCard.size, in: container.bounds)
        self.card = card
        return container
    }

    static var usesGlass: Bool {
        if #available(macOS 26.0, *), !forcesLegacyStyle {
            return true
        }
        return false
    }

    // MARK: - Text colour from the wallpaper

    /// The debug preview's forced text colour, in place of the wallpaper's.
    private var forcedContentScheme: ColorScheme? {
        #if DEBUG
        switch previewMode {
        case .light: .light
        case .dark: .dark
        case .off: nil
        }
        #else
        nil
        #endif
    }

    /// Decides the glass card's text colour from the wallpaper behind the player, off the
    /// main thread. The output list keeps the player's colour so it does not flip while
    /// the card grows. Nil before macOS 26, where the card follows the system appearance.
    private func lookUpGlassContentScheme() -> Task<ColorScheme, Never>? {
        guard Self.usesGlass, let screen = NSScreen.screens.first else {
            return nil
        }
        if let forced = forcedContentScheme {
            return Task { forced }
        }
        let canvas = Self.panelFrame(on: screen)
        let size = LockScreenNowPlayingCard.size
        let screenFrame = screen.frame
        // The player sits at the bottom centre of the canvas; the sampler measures from
        // the screen's top-left corner.
        let region = CGRect(
            x: canvas.midX - size.width / 2 - screenFrame.minX,
            y: screenFrame.maxY - (canvas.minY + size.height),
            width: size.width,
            height: size.height
        )
        let displayUUID = Self.displayUUID(of: screen)
        let prefersDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let fallback = Self.menuBarContentScheme()
        let screenSize = screenFrame.size
        return Task {
            let tone = await Task.detached(priority: .userInitiated) {
                LockScreenWallpaperTone.tone(
                    behind: region, screenSize: screenSize, displayUUID: displayUUID, prefersDark: prefersDark
                )
            }.value
            DiagnosticLog.shared.record("lock_screen", "wallpaper_tone", fields: [
                "tone": tone.map { $0 == .light ? "light" : "dark" } ?? "unknown"
            ])
            switch tone {
            case .light: return .light
            case .dark: return .dark
            case nil: return fallback
            }
        }
    }

    /// How strongly regular glass frosts the card behind dark text. Dark text sits on a
    /// light wallpaper, which the clear glass lets through almost untouched; the frosting
    /// evens it out behind the text. To try other values:
    /// `defaults write jazmin.MacMix.debug MacMix.LockScreenNowPlaying.LightUnderlay -float 0.5`
    private static var lightUnderlayOpacity: CGFloat {
        #if DEBUG
        if let value = UserDefaults.standard.object(forKey: "MacMix.LockScreenNowPlaying.LightUnderlay") as? NSNumber {
            return CGFloat(value.doubleValue)
        }
        #endif
        return 0.7
    }

    private func applyGlassUnderlay(animated: Bool) {
        guard #available(macOS 26.0, *), let glass = glassBackground as? LockScreenGlassView else {
            return
        }
        glass.setUnderlayOpacity(cardState.glassContentScheme == .light ? Self.lightUnderlayOpacity : 0, animated: animated)
    }

    /// What macOS chose for the menu bar text over the wallpaper's top edge, read from
    /// one of the app's status bar windows: the next best guess when the wallpaper itself
    /// cannot be read. White text, as before, when there is none.
    private static func menuBarContentScheme() -> ColorScheme {
        let statusBar = NSApp.windows.first { $0.className.contains("NSStatusBarWindow") }
        guard let appearance = statusBar?.effectiveAppearance else {
            return .dark
        }
        return appearance.bestMatch(from: [.vibrantLight, .vibrantDark]) == .vibrantLight ? .light : .dark
    }

    private static func displayUUID(of screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    /// Follows a new wallpaper, or a new appearance for one with light and dark
    /// versions, while the card is showing.
    private func startWatchingWallpaper() {
        guard Self.usesGlass, wallpaperWatch == nil else {
            return
        }
        appearanceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshGlassContentScheme() }
        }
        // The store replaces its index file, so the folder is watched rather than the file.
        let descriptor = open(LockScreenWallpaperTone.storeURL.path, O_EVTONLY)
        guard descriptor >= 0 else {
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.refreshGlassContentScheme() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        wallpaperWatch = source
    }

    private func stopWatchingWallpaper() {
        wallpaperWatch?.cancel()
        wallpaperWatch = nil
        if let appearanceObserver {
            DistributedNotificationCenter.default().removeObserver(appearanceObserver)
        }
        appearanceObserver = nil
        toneRefresh?.cancel()
        toneRefresh = nil
    }

    private func refreshGlassContentScheme() {
        guard panel != nil else {
            return
        }
        toneRefresh?.cancel()
        toneRefresh = Task { @MainActor [weak self] in
            // Let a burst of writes to the store settle first.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let lookup = self?.lookUpGlassContentScheme() else { return }
            let scheme = await lookup.value
            guard !Task.isCancelled, let self, self.panel != nil,
                  self.cardState.glassContentScheme != scheme else { return }
            withAnimation(.easeInOut(duration: 0.3)) {
                self.cardState.glassContentScheme = scheme
            }
            self.applyGlassUnderlay(animated: true)
        }
    }

    /// The area the card can take: as wide as the player and as tall as the longest
    /// output list.
    private static var canvasSize: CGSize {
        let player = LockScreenNowPlayingCard.size
        let outputs = LockScreenOutputMetrics.maximumSize
        return CGSize(width: max(player.width, outputs.width), height: max(player.height, outputs.height))
    }

    /// Centred horizontally on the bottom edge of the canvas, inside the render bleed.
    private static func cardViewFrame(size: CGSize, in bounds: NSRect) -> NSRect {
        NSRect(
            x: bounds.midX - size.width / 2,
            y: renderBleed,
            width: size.width,
            height: size.height
        )
    }

    /// Centred horizontally, its bottom edge between the clock and the password field.
    private static func panelFrame(on screen: NSScreen) -> NSRect {
        let size = canvasSize
        let frame = screen.frame
        return NSRect(
            x: (frame.midX - size.width / 2).rounded(),
            y: frame.minY + LockScreenCardPlacement.bottomInset(
                screen: frame.size, playerHeight: LockScreenNowPlayingCard.size.height
            ),
            width: size.width,
            height: size.height
        )
    }
}

/// The card's views. The SwiftUI content keeps one size, the whole canvas, and is only
/// clipped to the card; resizing it instead makes SwiftUI lay it out a frame late, so the
/// content would ride along with the growing top edge and drop back. The background and
/// the clipping view take the card's frame, and the content is moved the other way inside
/// the clipping view so it stays put on screen.
@MainActor
final class LockScreenCardStack {
    let container: NSView
    let background: NSView
    let clip: NSView
    let content: NSView
    /// Where the content sits in the container, for good.
    private let contentFrame: NSRect
    var onFrameChange: ((NSRect) -> Void)?

    init(container: NSView, background: NSView, content: NSView, contentFrame: NSRect, cornerRadius: CGFloat) {
        self.container = container
        self.background = background
        self.content = content
        self.contentFrame = contentFrame
        clip = NSView()
        clip.wantsLayer = true
        clip.layer?.cornerRadius = cornerRadius
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        container.addSubview(background)
        container.addSubview(clip)
        clip.addSubview(content)
    }

    func containsScreenPoint(_ point: NSPoint) -> Bool {
        guard let window = container.window else {
            return false
        }
        let local = container.convert(window.convertPoint(fromScreen: point), from: nil)
        let radius = clip.layer?.cornerRadius ?? 0
        return NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).contains(local)
    }

    var frame: NSRect {
        get { background.frame }
        set {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            background.frame = newValue
            clip.frame = newValue
            content.frame = contentFrame.offsetBy(dx: -newValue.minX, dy: -newValue.minY)
            // The glass lays out its layers for the new size in the same pass.
            background.layoutSubtreeIfNeeded()
            onFrameChange?(newValue)
            CATransaction.commit()
        }
    }
}

/// Morphs the card's frame to a new one a display frame at a time, like an iOS sheet
/// changing detent.
///
/// Measured from Maps on iOS 26: the sides ease to their place without overshooting,
/// in about 300 ms, while the top edge springs past its place and settles back, peaking
/// at about 340 ms, in both directions. The iOS sheet overshoots about 1.4% of a much
/// longer travel, around 4 pt; the card's few dozen points get a softer spring for a
/// similar few points. Once past its peak the top edge only moves back towards its
/// place, never beyond it, so it does not twitch by a pixel at the end. A reversal
/// starts from wherever the card is.
///
/// Every frame stays on whole pixels so the edges never wobble by half a pixel from one
/// step to the next: the width moves two pixels at a time, one at each side, to stay
/// centred; the bottom edge stays put, so the height moves a single pixel at a time.
/// The frame-morphing curve shared by the lock screen card and its onboarding preview:
/// sides ease in with critical damping while the top edge springs past its target and
/// settles back cleanly.
enum LockScreenCardMorphCurve {
    /// The sides: critically damped, about 97% there after 300 ms.
    static let widthRate: Double = 18
    /// The top edge: an underdamped spring peaking at `heightPeak`, about 3.8% over.
    static let heightDamping: Double = 0.72
    static let heightPeak: Double = 0.34
    static let duration: Double = 0.8

    /// A critically damped approach from 0 to 1, starting at rest.
    static func widthProgress(at time: Double) -> Double {
        let clamped = max(0, time)
        let x = widthRate * clamped
        return 1 - (1 + x) * exp(-x)
    }

    /// An underdamped spring from 0 to 1, starting at rest, that stops at 1 on its way
    /// back from the overshoot instead of swinging below it.
    static func heightProgress(at time: Double) -> Double {
        let clamped = max(0, time)
        let zeta = heightDamping
        let dampedOmega = Double.pi / heightPeak
        let omega = dampedOmega / (1 - zeta * zeta).squareRoot()
        let decay = exp(-zeta * omega * clamped)
        let value = 1 - decay * (cos(dampedOmega * clamped) + zeta * omega / dampedOmega * sin(dampedOmega * clamped))
        return clamped > heightPeak ? max(value, 1) : value
    }
}

@MainActor
final class LockScreenCardResize: NSObject {
    private weak var card: LockScreenCardStack?
    private let from: NSRect
    private let to: NSRect
    private var start: CFTimeInterval?
    private var displayLink: CADisplayLink?

    private let completion: () -> Void

    init(card: LockScreenCardStack, to: NSRect, completion: @escaping () -> Void) {
        self.card = card
        from = card.frame
        self.to = to
        self.completion = completion
        super.init()
        let link = card.container.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    deinit {
        displayLink?.invalidate()
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let card, link === displayLink else {
            link.invalidate()
            return
        }
        let start = start ?? link.timestamp
        self.start = start
        let elapsed = link.targetTimestamp - start
        guard elapsed < LockScreenCardMorphCurve.duration else {
            card.frame = to
            link.invalidate()
            displayLink = nil
            completion()
            return
        }
        let scale = card.container.window?.backingScaleFactor ?? 2
        let width = from.width + (to.width - from.width) * CGFloat(LockScreenCardMorphCurve.widthProgress(at: elapsed))
        let height = from.height + (to.height - from.height) * CGFloat(LockScreenCardMorphCurve.heightProgress(at: elapsed))
        let snappedWidth = (width * scale / 2).rounded() * 2 / scale
        let snappedHeight = (height * scale).rounded() / scale
        card.frame = NSRect(
            x: card.container.bounds.midX - snappedWidth / 2,
            y: to.minY,
            width: snappedWidth,
            height: snappedHeight
        )
    }
}

/// A borderless panel that takes clicks without ever becoming key, so it never
/// competes with the password field.
private final class LockScreenPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        ignoresMouseEvents = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
