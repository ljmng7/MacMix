import AppKit

enum MenuBarIcon: Equatable {
    case volume(MediaVolumeLevel)
    case scene(String)

    var symbolName: String {
        switch self {
        case .volume(.mute): "speaker.slash.fill"
        case .volume: "speaker.wave.3.fill"
        case .scene(let name): name
        }
    }

    var image: NSImage? {
        let value: Double? = switch self {
        case .volume(.min): 0.25
        case .volume(.half): 0.5
        case .volume(.max): 1
        default: nil
        }
        let symbol = if let value {
            NSImage(systemSymbolName: symbolName, variableValue: value, accessibilityDescription: nil)
        } else {
            NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        }
        return symbol?.withSymbolConfiguration(MenuBarIconMetrics.symbolConfiguration)
    }

    /// Drawn by the volume glyph, not from a symbol.
    fileprivate var isVolume: Bool {
        if case .volume = self { return true }
        return false
    }

    var placeholderWidth: CGFloat {
        if case .scene = self { return image?.size.width ?? 0 }
        return MenuBarIconMetrics.statusItemLength
    }
}

/// MenuBarExtra snapshots its label. Host the animated artwork inside the actual
/// status button so it can animate while the menu bar keeps its fixed width.
///
/// The volume glyph is a layer tree (`VolumeGlyphView`), but the status item shows
/// it as template images captured from it frame by frame. Menu bars on inactive
/// displays are snapshots that restyle template images only, so drawing the
/// layers directly would stay bright there while every other item dims.
@MainActor
final class MenuBarIconAnimator {
    /// When and how fast the symbol re-centres during a mute change, measured
    /// from the system item: it moves while the shared speaker is shrunk, after
    /// the waves (muting) or the slash (unmuting) have mostly drawn off.
    private struct Recentring {
        let delay: TimeInterval
        let duration: TimeInterval

        static let muting = Recentring(delay: 0.18, duration: 0.1)
        static let unmuting = Recentring(delay: 0.34, duration: 0.08)
    }

    private let imageView = StatusSymbolView()
    private static let volumeGlyphHeight: CGFloat = 13
    private let volumeView = VolumeGlyphView(glyphHeight: volumeGlyphHeight, isTemplateSource: true)
    /// The symbol view's inset from the button's leading edge.
    private var leadingOffset: CGFloat = 0
    private var current: MenuBarIcon?
    private var recentringTask: Task<Void, Never>?
    /// Captures the volume glyph while it animates.
    private var captureTimer: Timer?
    private var captureDeadline: TimeInterval = 0

    init() {
        imageView.imageScaling = .scaleNone
        // Magic Replace keeps the shared speaker in place and lays the old and
        // new symbols out from their leading edges. The symbol is therefore
        // leading-aligned in a fixed-width view, and the view is offset to
        // centre the current symbol.
        imageView.imageAlignment = .alignLeft
        // Frames, not constraints: constraints to the status button pull it into
        // Auto Layout, which shrinks it to its 16 pt label image while the panel
        // is open. Before macOS 27 the menu bar draws the highlight in the
        // button's bounds, so it would come out short, and dark on macOS 26.
        imageView.autoresizingMask = [.width, .height]
        imageView.setAccessibilityElement(false)
    }

    func attach(to button: NSStatusBarButton) {
        guard imageView.superview !== button else { return }
        imageView.removeFromSuperview()
        // As wide and tall as the button, shifted by the leading offset.
        imageView.frame = button.bounds.offsetBy(dx: leadingOffset, dy: 0)
        button.addSubview(imageView)
        volumeView.removeFromSuperview()
        volumeView.frame = button.bounds
        volumeView.autoresizingMask = [.width, .height]
        volumeView.setAccessibilityElement(false)
        // Kept in the button so its animations run, but only seen through the captures.
        volumeView.alphaValue = 0
        button.addSubview(volumeView, positioned: .below, relativeTo: imageView)
        if let current { display(current, previous: nil) }
    }

    func show(_ icon: MenuBarIcon) {
        if imageView.superview == nil, let button = Self.findStatusBarButton() {
            // The status item introspection runs once at launch and can precede the runtime.
            attach(to: button)
        }

        guard icon != current else { return }
        let previous = current
        current = icon
        display(icon, previous: previous)
    }

    private func display(_ icon: MenuBarIcon, previous: MenuBarIcon?) {
        recentringTask?.cancel()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if case .volume(let level) = icon {
            let animated = previous?.isVolume == true && !reduceMotion
            volumeView.update(level, animated: animated)
            moveSymbol(to: 0)
            if reduceMotion {
                // Each level's fixed still frame, with no transition between them.
                stopCapturing()
                let size = volumeView.bounds.size
                let scale = volumeView.window?.backingScaleFactor ?? 2
                if size.width > 0, size.height > 0, let image = VolumeGlyphView.stillImage(
                    level, glyphHeight: Self.volumeGlyphHeight, size: size, scale: scale
                ) {
                    imageView.image = image
                }
                return
            }
            captureVolume(from: volumeView, for: animated ? 1.2 : 0)
            return
        }

        stopCapturing()
        guard let image = icon.image else { return }
        let offset = centringOffset(for: image)

        // Only a change between symbols animates; leaving the volume glyph
        // switches at once. Before macOS 26 symbol changes do not animate.
        guard #available(macOS 26.0, *), let previous, previous.symbolName != icon.symbolName,
              !previous.isVolume, !reduceMotion else {
            imageView.image = image
            moveSymbol(to: offset)
            return
        }
        imageView.setSymbolImage(image, contentTransition: .replace.magic(fallback: .downUp))

        // Re-centre while the speaker is shrunk, as the system item does, so
        // the move hides inside the transition instead of sliding visibly.
        let timing: Recentring = image.size.width < (previous.image?.size.width ?? 0)
            ? .muting : .unmuting
        recentringTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timing.delay))
            guard !Task.isCancelled, let self else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = timing.duration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                // Animate only the origin; implicit animation would also
                // stretch the layers of the running symbol transition.
                self.moveSymbol(to: offset, animated: true)
            }, completionHandler: nil)
        }
    }

    /// Shows the glyph's current frame, then keeps capturing until its
    /// transition ends or `duration` passes.
    private func captureVolume(from view: VolumeGlyphView, for duration: TimeInterval) {
        captureDeadline = CACurrentMediaTime() + duration
        captureFrame(from: view)
        guard duration > 0, captureTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                guard let self, let view else { return }
                self.captureFrame(from: view)
                if CACurrentMediaTime() > self.captureDeadline || !view.isAnimating {
                    self.stopCapturing()
                    // The settled state, after the last presentation frame.
                    self.captureFrame(from: view)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        captureTimer = timer
    }

    private func captureFrame(from view: VolumeGlyphView) {
        let scale = view.window?.backingScaleFactor ?? 2
        if let image = view.templateSnapshot(scale: scale) {
            imageView.image = image
        }
    }

    private func stopCapturing() {
        captureTimer?.invalidate()
        captureTimer = nil
    }

    private func moveSymbol(to offset: CGFloat, animated: Bool = false) {
        leadingOffset = offset
        let origin = NSPoint(x: offset, y: 0)
        if animated {
            imageView.animator().setFrameOrigin(origin)
        } else {
            imageView.setFrameOrigin(origin)
        }
    }

    /// Leading inset that centres `image` in the status item.
    private func centringOffset(for image: NSImage) -> CGFloat {
        let width = imageView.superview?.bounds.width ?? MenuBarIconMetrics.statusItemLength
        return (width - image.size.width) / 2
    }

    private static func findStatusBarButton() -> NSStatusBarButton? {
        NSApp.windows
            .first { $0.className.contains("NSStatusBarWindow") }?
            .contentView
            .flatMap { view in
                view as? NSStatusBarButton ?? view.subviews.lazy.compactMap { $0 as? NSStatusBarButton }.first
            }
    }
}

private final class StatusSymbolView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
