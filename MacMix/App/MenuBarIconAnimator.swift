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

    /// Drawn from the volume package when it is available, not from a symbol.
    fileprivate var isPackageVolume: Bool {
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
/// The volume glyph is the system's Core Animation package, but the status item
/// shows it as template images captured from that package frame by frame. Menu
/// bars on inactive displays are snapshots that restyle template images only,
/// so drawing the layers directly would stay bright there while every other
/// item dims.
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
    private lazy var volumeView: SystemMediaGlyphView? = {
        if #available(macOS 26, *) { return SystemMediaGlyphView.menuBarVolumeView(glyphHeight: 13) }
        return nil
    }()
    private var leadingConstraint: NSLayoutConstraint?
    private var current: MenuBarIcon?
    private var recentringTask: Task<Void, Never>?
    /// Captures the volume package while it animates.
    private var captureTimer: Timer?
    private var captureDeadline: TimeInterval = 0

    init() {
        imageView.imageScaling = .scaleNone
        // Magic Replace keeps the shared speaker in place and lays the old and
        // new symbols out from their leading edges. The symbol is therefore
        // leading-aligned in a fixed-width view, and the view is offset to
        // centre the current symbol.
        imageView.imageAlignment = .alignLeft
        imageView.translatesAutoresizingMaskIntoConstraints = false
        for orientation in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            imageView.setContentHuggingPriority(.defaultLow, for: orientation)
            imageView.setContentCompressionResistancePriority(.defaultLow, for: orientation)
        }
        imageView.setAccessibilityElement(false)
    }

    func attach(to button: NSStatusBarButton) {
        guard imageView.superview !== button else { return }
        imageView.removeFromSuperview()
        button.addSubview(imageView)
        let leading = imageView.leadingAnchor.constraint(equalTo: button.leadingAnchor)
        leadingConstraint = leading
        NSLayoutConstraint.activate([
            leading,
            imageView.widthAnchor.constraint(equalTo: button.widthAnchor),
            imageView.topAnchor.constraint(equalTo: button.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: button.bottomAnchor)
        ])
        if let volumeView {
            volumeView.removeFromSuperview()
            volumeView.frame = button.bounds
            volumeView.autoresizingMask = [.width, .height]
            volumeView.setAccessibilityElement(false)
            // Kept in the button so its animations run, but only seen through the captures.
            volumeView.alphaValue = 0
            button.addSubview(volumeView, positioned: .below, relativeTo: imageView)
        }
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
        if case .volume(let level) = icon, let volumeView {
            let animated = previous?.isPackageVolume == true && !reduceMotion
            volumeView.update(.volume(level), animated: animated)
            leadingConstraint?.constant = 0
            captureVolume(from: volumeView, for: animated ? 1.2 : 0)
            return
        }

        stopCapturing()
        guard let image = icon.image else { return }
        let offset = centringOffset(for: image)

        // Only a symbol change animates; level changes just redraw the waves.
        guard let previous, previous.symbolName != icon.symbolName,
              !previous.isPackageVolume || volumeView == nil, !reduceMotion else {
            imageView.image = image
            leadingConstraint?.constant = offset
            return
        }
        if #available(macOS 15.0, *) {
            imageView.setSymbolImage(image, contentTransition: .replace.magic(fallback: .downUp))
        } else {
            imageView.setSymbolImage(image, contentTransition: .replace.downUp)
        }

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
                // Animate only the constraint; implicit animation would also
                // stretch the layers of the running symbol transition.
                self.leadingConstraint?.animator().constant = offset
            }, completionHandler: nil)
        }
    }

    /// Shows the package's current frame, then keeps capturing until its
    /// transition ends or `duration` passes.
    private func captureVolume(from view: SystemMediaGlyphView, for duration: TimeInterval) {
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

    private func captureFrame(from view: SystemMediaGlyphView) {
        let scale = view.window?.backingScaleFactor ?? 2
        if let image = view.templateSnapshot(scale: scale) {
            imageView.image = image
        }
    }

    private func stopCapturing() {
        captureTimer?.invalidate()
        captureTimer = nil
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
