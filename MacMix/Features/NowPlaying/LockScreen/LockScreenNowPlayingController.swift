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

    /// Lets the system lock animation finish before the card fades in, so it does not
    /// appear in the middle of the transition.
    private static let presentationDelay: Duration = .milliseconds(450)
    private static let fadeInDuration: TimeInterval = 0.4
    private static let fadeOutDuration: TimeInterval = 0.2
    /// Where the bottom of the card sits, as a fraction of the screen height: below the
    /// clock and clear of the user picture and password field.
    private static let verticalPosition: CGFloat = 0.205
    /// Transparent margin around the card for what the glass draws outside it.
    private static let renderBleed: CGFloat = 34

    private let model: NowPlayingModel
    private let lockState = LockScreenStateMonitor()
    private let defaults: UserDefaults
    private var hasStudioAccess: Bool
    private var panel: LockScreenPanel?
    private var space: LockScreenSpace?
    /// Set when presenting fails, so a broken SkyLight setup is not retried until the next lock.
    private var presentationFailed = false
    /// The pending delayed presentation or the fade-out that removes the panel.
    private var transition: Task<Void, Never>?
    private var isPresenting = false

    init(model: NowPlayingModel, defaults: UserDefaults, hasStudioAccess: Bool) {
        self.model = model
        self.defaults = defaults
        self.hasStudioAccess = hasStudioAccess
        observe()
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
    /// Shows the card on the desktop as well, to check its look without locking.
    /// Read at launch: `defaults write jazmin.MacMix.debug MacMix.LockScreenNowPlaying.Preview -bool true`
    private let previewsUnlocked = UserDefaults.standard.bool(forKey: "MacMix.LockScreenNowPlaying.Preview")
    #else
    private let previewsUnlocked = false
    #endif

    private var shouldPresent: Bool {
        (lockState.isLocked || previewsUnlocked)
            && !lockState.areDisplaysAsleep
            && model.lockScreenSession != nil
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

    private func update() {
        if !lockState.isLocked {
            presentationFailed = false
        }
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
        transition = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.presentationDelay)
            guard !Task.isCancelled else { return }
            self?.present()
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

        // Liquid Glass draws its shadow and refracted rim past its bounds; a window the
        // size of the card clips them into hard edges and square corners.
        let panel = LockScreenPanel(
            contentRect: Self.cardFrame(on: screen).insetBy(dx: -Self.renderBleed, dy: -Self.renderBleed)
        )
        panel.contentView = makeCardView()
        panel.alphaValue = 0
        // A window that was never ordered in belongs to no space, so it cannot be moved yet.
        panel.orderFrontRegardless()
        space.add(panel)
        self.panel = panel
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
        panel.orderOut(nil)
        space?.remove(panel)
        space?.tearDown()
        self.panel = nil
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
        let size = LockScreenNowPlayingCard.size
        let container = NSView(frame: NSRect(
            x: 0,
            y: 0,
            width: size.width + Self.renderBleed * 2,
            height: size.height + Self.renderBleed * 2
        ))
        let card: NSView
        if #available(macOS 26.0, *), !Self.forcesLegacyStyle {
            card = LockScreenGlassView(
                content: NSHostingView(rootView: LockScreenNowPlayingCard(model: model, drawsBackground: false)),
                size: size,
                cornerRadius: LockScreenNowPlayingCard.cornerRadius
            )
        } else {
            card = NSHostingView(rootView: LockScreenNowPlayingCard(model: model, drawsBackground: true))
        }
        card.frame = container.bounds.insetBy(dx: Self.renderBleed, dy: Self.renderBleed)
        container.addSubview(card)
        return container
    }

    /// Centred horizontally, between the clock and the password field.
    private static func cardFrame(on screen: NSScreen) -> NSRect {
        let size = LockScreenNowPlayingCard.size
        let frame = screen.frame
        return NSRect(
            x: (frame.midX - size.width / 2).rounded(),
            y: (frame.minY + frame.height * verticalPosition).rounded(),
            width: size.width,
            height: size.height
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
