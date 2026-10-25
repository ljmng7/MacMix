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

    private static let screenInset: CGFloat = 48

    private let model: NowPlayingModel
    private let lockState = LockScreenStateMonitor()
    private let defaults: UserDefaults
    private var hasStudioAccess: Bool
    private var panel: LockScreenPanel?
    private var space: LockScreenSpace?
    /// Set when presenting fails, so a broken SkyLight setup is not retried until the next lock.
    private var presentationFailed = false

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

    private var shouldPresent: Bool {
        lockState.isLocked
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
            present()
        } else {
            if lockState.isLocked, panel == nil, model.lockScreenSession != nil {
                DiagnosticLog.shared.record("lock_screen", "card_skipped", fields: [
                    "enabled": String(isEnabled),
                    "studioAccess": String(hasStudioAccess),
                ])
            }
            dismiss()
        }
    }

    private func present() {
        guard panel == nil,
              !presentationFailed,
              let screen = NSScreen.screens.first else {
            return
        }
        guard let space = space ?? LockScreenSpace.make() else {
            presentationFailed = true
            return
        }
        self.space = space

        let size = LockScreenNowPlayingCard.size
        let frame = NSRect(
            x: screen.frame.minX + Self.screenInset,
            y: screen.frame.minY + Self.screenInset,
            width: size.width,
            height: size.height
        )
        let panel = LockScreenPanel(contentRect: frame)
        panel.contentView = NSHostingView(rootView: LockScreenNowPlayingCard(model: model))
        // A window that was never ordered in belongs to no space, so it cannot be moved yet.
        panel.orderFrontRegardless()
        space.add(panel)
        self.panel = panel
        DiagnosticLog.shared.record("lock_screen", "card_presented", fields: [
            "screens": String(NSScreen.screens.count)])
    }

    private func dismiss() {
        guard let panel else {
            return
        }
        panel.orderOut(nil)
        space?.remove(panel)
        space?.tearDown()
        self.panel = nil
        DiagnosticLog.shared.record("lock_screen", "card_dismissed")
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
