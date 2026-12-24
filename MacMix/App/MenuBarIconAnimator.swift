import AppKit

enum MenuBarIcon: Equatable {
    case volume(MediaVolumeLevel)
    case macMix
    case symbol(String)

    var symbolName: String {
        switch self {
        case .volume(.mute): "speaker.slash.fill"
        case .volume: "speaker.wave.3.fill"
        case .macMix: "macmix"
        case .symbol(let name): name
        }
    }

    var image: NSImage? {
        switch self {
        case .volume(let level):
            let value: Double? = switch level {
            case .min: 0.25
            case .half: 0.5
            case .max: 1
            case .mute: nil
            }
            let symbol = if let value {
                NSImage(systemSymbolName: symbolName, variableValue: value, accessibilityDescription: nil)
            } else {
                NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
            }
            let configured = symbol?.withSymbolConfiguration(MenuBarIconMetrics.symbolConfiguration)
            configured?.isTemplate = true
            return configured
        case .macMix:
            let symbol = NSImage(named: "macmix")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .bold))
            symbol?.isTemplate = true
            return symbol
        case .symbol(let name):
            let raw = NSImage(systemSymbolName: name, accessibilityDescription: nil)
                ?? NSImage(named: name)
            let configured = raw?.withSymbolConfiguration(MenuBarIconMetrics.symbolConfiguration)
            configured?.isTemplate = true
            return configured
        }
    }

    /// Drawn by the volume glyph, not from a symbol.
    fileprivate var isVolume: Bool {
        if case .volume = self { return true }
        return false
    }

    var placeholderWidth: CGFloat {
        switch self {
        case .volume:
            return MenuBarIconMetrics.statusItemLength
        case .macMix, .symbol:
            return max(MenuBarIconMetrics.statusItemLength, ceil(image?.size.width ?? 0))
        }
    }
}

/// MenuBarExtra snapshots its label. Host the animated artwork inside the actual
/// status button so it can animate while the menu bar keeps its fixed width.
///
/// Both the volume glyph (`VolumeGlyphView`) and icon-to-icon scale/fade transitions
/// are rendered into template images frame by frame. Menu bars on inactive displays
/// are snapshots that restyle template images only, so drawing layers directly would
/// stay bright there while every other item dims.
@MainActor
final class MenuBarIconAnimator {
    private static let volumeGlyphHeight: CGFloat = 13
    private static let switchTransitionDuration: TimeInterval = 0.48

    private let imageView = StatusSymbolView()
    private let volumeView = VolumeGlyphView(glyphHeight: volumeGlyphHeight, isTemplateSource: true)
    private var current: MenuBarIcon?
    /// Captures the volume glyph while it animates.
    private var captureTimer: Timer?
    private var captureDeadline: TimeInterval = 0
    /// Drives the center scale-down/fade-out -> scale-up/fade-in icon switch animation.
    private var transitionTimer: Timer?

    init() {
        imageView.imageScaling = .scaleNone
        imageView.imageAlignment = .alignCenter
        // Frames, not constraints: constraints to the status button pull it into
        // Auto Layout, which shrinks it to its 16 pt label image while the panel
        // is open. Before macOS 27 the menu bar draws the highlight in the
        // button's bounds, so it would come out short, and dark on macOS 26.
        imageView.autoresizingMask = [.width, .height]
        imageView.setAccessibilityElement(false)
        imageView.onSizeChange = { [weak self] in
            guard let self, self.transitionTimer == nil, self.captureTimer == nil,
                  let current = self.current else { return }
            self.settle(current)
        }
    }

    func attach(to button: NSStatusBarButton) {
        guard imageView.superview !== button else { return }
        imageView.removeFromSuperview()
        imageView.frame = button.bounds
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
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // Volume-to-volume level changes keep the native VolumeGlyph wave/slash animation.
        if case .volume(let level) = icon, previous == nil || previous?.isVolume == true {
            stopTransition()
            let animated = previous?.isVolume == true && !reduceMotion
            volumeView.update(level, animated: animated)
            if reduceMotion {
                stopCapturing()
                if let still = settledVolumeImage(for: level) {
                    imageView.image = still
                }
                return
            }
            captureVolume(from: volumeView, for: animated ? 1.2 : 0)
            return
        }

        // Switching between any two distinct icons animates with a center scale-down/fade-out
        // followed by a center scale-up/fade-in, matching the Now Playing play/pause transition.
        if let previous, !reduceMotion,
           let canvasSize = effectiveCanvasSize(),
           let fromImage = snapshotImage(for: previous, canvasSize: canvasSize),
           let toImage = renderedCanvasImage(for: icon, canvasSize: canvasSize) {
            stopCapturing()
            stopTransition()
            if case .volume(let level) = icon {
                volumeView.update(level, animated: false)
            }
            animateIconSwitch(
                from: fromImage,
                to: toImage,
                canvasSize: canvasSize,
                finalIcon: icon
            )
            return
        }

        stopCapturing()
        stopTransition()
        settle(icon)
    }

    private func settle(_ icon: MenuBarIcon, preRendered: NSImage? = nil) {
        if case .volume(let level) = icon {
            volumeView.update(level, animated: false)
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                if let still = settledVolumeImage(for: level) {
                    imageView.image = still
                }
            } else {
                captureFrame(from: volumeView)
            }
            return
        }
        // Use the exact same canvas-centered template bitmap as the transition's final frame
        // so settling onto a static symbol never shifts by a sub-pixel or baseline offset.
        if let preRendered {
            imageView.image = preRendered
            return
        }
        if let canvasSize = effectiveCanvasSize(),
           let rendered = renderedCanvasImage(for: icon, canvasSize: canvasSize) {
            imageView.image = rendered
        } else {
            imageView.image = icon.image
        }
    }

    private func effectiveCanvasSize() -> NSSize? {
        let bounds = imageView.bounds.size
        if bounds.width > 0, bounds.height > 0 {
            return bounds
        }
        let width = max(MenuBarIconMetrics.statusItemLength, current?.placeholderWidth ?? 0)
        return width > 0 ? NSSize(width: width, height: 22) : nil
    }

    private func snapshotImage(for icon: MenuBarIcon, canvasSize: NSSize) -> NSImage? {
        if let displayed = imageView.image {
            return displayed
        }
        return renderedCanvasImage(for: icon, canvasSize: canvasSize)
    }

    /// Renders `icon` centered inside `canvasSize` as a Retina template image so both
    /// animated frames and settled static icons share identical geometry.
    private func renderedCanvasImage(for icon: MenuBarIcon, canvasSize: NSSize) -> NSImage? {
        let scale = imageView.window?.backingScaleFactor ?? 2
        if case .volume(let level) = icon {
            return VolumeGlyphView.stillImage(
                level, glyphHeight: Self.volumeGlyphHeight, size: canvasSize, scale: scale
            ) ?? icon.image
        }
        guard let symbol = icon.image else { return nil }
        return Self.renderTemplate(canvasSize: canvasSize, backingScale: scale) { context in
            Self.drawCentered(symbol, scale: 1, alpha: 1, in: canvasSize, context: context)
        }
    }

    private func settledVolumeImage(for level: MediaVolumeLevel) -> NSImage? {
        let size = volumeView.bounds.size
        let scale = volumeView.window?.backingScaleFactor ?? 2
        guard size.width > 0, size.height > 0 else { return nil }
        return VolumeGlyphView.stillImage(
            level, glyphHeight: Self.volumeGlyphHeight, size: size, scale: scale
        )
    }

    private func animateIconSwitch(
        from fromImage: NSImage,
        to toImage: NSImage,
        canvasSize: NSSize,
        finalIcon: MenuBarIcon
    ) {
        let start = CACurrentMediaTime()
        let duration = Self.switchTransitionDuration
        let scale = imageView.window?.backingScaleFactor ?? 2

        let renderFrame: (Double) -> Void = { [weak self] progress in
            guard let self else { return }
            if let composed = Self.composeSwitchFrame(
                from: fromImage,
                to: toImage,
                progress: progress,
                canvasSize: canvasSize,
                backingScale: scale
            ) {
                self.imageView.image = composed
            }
        }

        renderFrame(0)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let elapsed = CACurrentMediaTime() - start
                let progress = min(max(elapsed / duration, 0), 1)
                if progress >= 1 {
                    self.stopTransition()
                    self.settle(finalIcon, preRendered: finalIcon.isVolume ? nil : toImage)
                } else {
                    renderFrame(progress)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        transitionTimer = timer
    }

    /// Outgoing icon shrinks softly toward the center and fades out; incoming icon grows
    /// smoothly from the center and fades in with a gentle ease-out settle.
    private static func composeSwitchFrame(
        from fromImage: NSImage,
        to toImage: NSImage,
        progress t: Double,
        canvasSize: NSSize,
        backingScale: CGFloat
    ) -> NSImage? {
        renderTemplate(canvasSize: canvasSize, backingScale: backingScale) { context in
            // Outgoing: t in [0, 0.50] -> scale 1.0 -> 0.35, alpha 1.0 -> 0.0
            let outProgress = min(max(t / 0.50, 0), 1)
            if outProgress < 1 {
                let eased = smoothstep(outProgress)
                let scale = CGFloat(1.0 - 0.65 * eased)
                let alpha = CGFloat(1.0 - eased)
                drawCentered(fromImage, scale: scale, alpha: alpha, in: canvasSize, context: context)
            }

            // Incoming: t in [0.24, 1.0] -> scale 0.35 -> 1.0, alpha 0.0 -> 1.0
            if t > 0.24 {
                let inProgress = min(max((t - 0.24) / 0.76, 0), 1)
                let scale = CGFloat(0.35 + 0.65 * softEaseOut(inProgress))
                let alpha = CGFloat(smoothstep(min(inProgress / 0.65, 1)))
                drawCentered(toImage, scale: scale, alpha: alpha, in: canvasSize, context: context)
            }
        }
    }

    private static func renderTemplate(
        canvasSize: NSSize,
        backingScale: CGFloat,
        draw: (CGContext) -> Void
    ) -> NSImage? {
        let pixelW = Int(ceil(canvasSize.width * backingScale))
        let pixelH = Int(ceil(canvasSize.height * backingScale))
        guard pixelW > 0, pixelH > 0,
              let context = CGContext(
                  data: nil,
                  width: pixelW,
                  height: pixelH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        context.scaleBy(x: backingScale, y: backingScale)
        context.interpolationQuality = .high
        draw(context)
        guard let cg = context.makeImage() else { return nil }
        let image = NSImage(cgImage: cg, size: canvasSize)
        image.isTemplate = true
        return image
    }

    private static func drawCentered(
        _ image: NSImage,
        scale: CGFloat,
        alpha: CGFloat,
        in canvasSize: NSSize,
        context: CGContext
    ) {
        guard alpha > 0.001, scale > 0.001 else { return }
        let drawW = image.size.width * scale
        let drawH = image.size.height * scale
        let drawRect = CGRect(
            x: (canvasSize.width - drawW) / 2,
            y: (canvasSize.height - drawH) / 2,
            width: drawW,
            height: drawH
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: alpha)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func smoothstep(_ x: Double) -> Double {
        let clamped = min(max(x, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }

    /// Smooth ease-out curve with zero endpoint discontinuity (reaches 1.0 cleanly at t = 1).
    private static func softEaseOut(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        let inv = 1 - x
        return 1 - inv * inv * inv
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

    private func stopTransition() {
        transitionTimer?.invalidate()
        transitionTimer = nil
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
    var onSizeChange: (() -> Void)?
    private var lastSize: NSSize = .zero

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        if bounds.size != lastSize {
            lastSize = bounds.size
            onSizeChange?()
        }
    }
}
