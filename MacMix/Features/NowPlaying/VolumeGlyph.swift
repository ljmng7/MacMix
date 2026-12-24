//
//  VolumeGlyph.swift
//  MacMix
//

import AppKit
import QuartzCore
import SwiftUI

/// The speaker glyph of the system Now Playing volume control, animated the same way on
/// every supported macOS: the layers, states and spring transitions of the Core Animation
/// package MediaCoreUI ships on macOS 26 (`Volume_68-25pt_Semibold v3.ca`), rebuilt with
/// public API. Waves grow in and fade out as the level changes, the slash draws across
/// the speaker on mute, and going to the top level gives the glyph a small pulse.
final class VolumeGlyphLayer: CALayer {
    /// The package's states. Each lower level hides one more wave and shifts the glyph to
    /// keep what remains centred; `max` is `full` with a pulse.
    enum Level: CaseIterable {
        case mute, off, min, half, full, max

        init(_ level: MediaVolumeLevel) {
            switch level {
            case .mute: self = .mute
            case .min: self = .min
            case .half: self = .half
            case .max: self = .max
            }
        }
    }

    /// The glyph colour.
    var color = NSColor.white.cgColor {
        didSet { applyColor() }
    }

    private(set) var level: Level = .full

    /// The speaker body's height, the glyph's constant size reference.
    static let speakerHeight: CGFloat = 22.11914

    // t1 > t2 > { cut group (masked by the slash's gap) > speaker, waves; slash }
    private let t1 = CALayer()
    private let t2 = CALayer()
    private let cutGroup = CALayer()
    private let gap = CAShapeLayer()
    private let speaker = CAShapeLayer()
    private let lowWave = CAShapeLayer()
    private let midWave = CAShapeLayer()
    private let highWave = CAShapeLayer()
    private let slash = CALayer()

    /// The gap cut beside the slash: a capsule anchored at its top end, rotated 45°.
    private static let gapAnchor = CGPoint(x: 2.841827, y: 36)
    private static let gapWidth: CGFloat = 5.0643

    override init() {
        super.init()
        // The package's 48 × 48 canvas, y up.
        bounds = CGRect(x: 0, y: 0, width: 48, height: 48)
        for layer in [t1, t2, cutGroup] {
            layer.bounds = bounds
            layer.position = CGPoint(x: 24, y: 24)
        }
        addSublayer(t1)
        t1.addSublayer(t2)
        t2.addSublayer(cutGroup)

        // The package cuts the gap with a destOut compositing filter, which
        // `render(in:)` does not draw; the menu bar captures the glyph with it.
        gap.frame = bounds
        gap.fillRule = .evenOdd
        cutGroup.mask = gap

        func add(_ layer: CAShapeLayer, _ path: CGPath, size: CGSize, position: CGPoint, opacity: Float) {
            layer.bounds = CGRect(origin: .zero, size: size)
            layer.position = position
            layer.path = path
            layer.opacity = opacity
            cutGroup.addSublayer(layer)
        }
        add(speaker, VolumeGlyphPaths.speaker(), size: CGSize(width: 15.29541, height: Self.speakerHeight),
            position: CGPoint(x: 13.888585, y: 23.80127), opacity: 1)
        add(lowWave, VolumeGlyphPaths.lowWave(), size: CGSize(width: 4.085287, height: 11.763509),
            position: CGPoint(x: 27.257318, y: 23.81958), opacity: 0.5)
        add(midWave, VolumeGlyphPaths.midWave(), size: CGSize(width: 5.029297, height: 18.426514),
            position: CGPoint(x: 32.962071, y: 23.818563), opacity: 0.5)
        add(highWave, VolumeGlyphPaths.highWave(), size: CGSize(width: 5.979411, height: 25.148519),
            position: CGPoint(x: 38.639358, y: 23.796183), opacity: 0.5)

        slash.bounds = CGRect(x: 0, y: 0, width: 2, height: 2)
        slash.anchorPoint = CGPoint(x: 0.5, y: 1)
        slash.position = CGPoint(x: 4.184891, y: 34.815109)
        slash.transform = CATransform3DMakeRotation(.pi / 4, 0, 0, 1)
        slash.cornerRadius = 1
        slash.cornerCurve = .circular
        slash.opacity = 0
        t2.addSublayer(slash)

        applyColor()
        apply(.full, from: nil, animated: false)
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setLevel(_ level: Level, animated: Bool) {
        guard level != self.level else { return }
        let previous = self.level
        self.level = level
        apply(level, from: previous, animated: animated)
    }

    /// Whether a transition is still running.
    var isAnimating: Bool {
        func animating(_ layer: CALayer) -> Bool {
            layer.animationKeys()?.isEmpty == false
                || (layer.sublayers ?? []).contains(where: animating)
                || (layer.mask.map(animating) ?? false)
        }
        return animating(self)
    }

    private func applyColor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [speaker, lowWave, midWave, highWave] {
            layer.fillColor = color
        }
        slash.backgroundColor = color
        CATransaction.commit()
    }

    // MARK: - States

    private nonisolated enum Target: Hashable {
        case lowWave, midWave, highWave, t1, t2, slash, gap
    }

    private nonisolated struct Property: Hashable {
        let target: Target
        let keyPath: String

        static let t1Shift = Property(target: .t1, keyPath: "transform.translation.x")
        static let t1Scale = Property(target: .t1, keyPath: "transform.scale.xy")
        static let t2Scale = Property(target: .t2, keyPath: "transform.scale.xy")
        static let slashLength = Property(target: .slash, keyPath: "bounds.size.height")
        static let slashOpacity = Property(target: .slash, keyPath: "opacity")
        /// Drawn into the gap layer's path.
        static let gapLength = Property(target: .gap, keyPath: "length")

        static func opacity(_ wave: Target) -> Property { Property(target: wave, keyPath: "opacity") }
        static func scale(_ wave: Target) -> Property { Property(target: wave, keyPath: "transform.scale.xy") }
    }

    /// A state's values, following the package's `basedOn` chain:
    /// full ← half ← min ← off ← mute, and full ← max.
    private static func values(for level: Level) -> [Property: CGFloat] {
        var values: [Property: CGFloat] = [
            .opacity(.lowWave): 0.910156, .opacity(.midWave): 1, .opacity(.highWave): 1,
            .scale(.lowWave): 1, .scale(.midWave): 1, .scale(.highWave): 1,
            .t1Shift: 0, .t1Scale: 1, .t2Scale: 1,
            .slashLength: 2, .slashOpacity: 0, .gapLength: 5.52626,
        ]
        func hide(_ wave: Target, shift: CGFloat) {
            values[.scale(wave)] = 0.6
            values[.opacity(wave)] = 0
            values[.t1Shift] = shift
        }
        let depth: Int = switch level {
        case .full, .max: 0
        case .half: 1
        case .min: 2
        case .off: 3
        case .mute: 4
        }
        if depth >= 1 { hide(.highWave, shift: 3) }
        if depth >= 2 { hide(.midWave, shift: 6) }
        if depth >= 3 { hide(.lowWave, shift: 8.5) }
        if depth >= 4 {
            values[.slashLength] = 32.75
            values[.slashOpacity] = 0.808078
            values[.gapLength] = 36.548
        }
        if level == .max {
            values[.t2Scale] = 1.08
            values[.t1Scale] = 0.925
        }
        return values
    }

    // MARK: - Transitions

    private struct Timing {
        var spring: (mass: CGFloat, stiffness: CGFloat, damping: CGFloat)?
        var duration: CFTimeInterval
        var delay: CFTimeInterval = 0

        static func spring(
            _ mass: CGFloat, _ stiffness: CGFloat, _ damping: CGFloat, _ duration: CFTimeInterval,
            delay: CFTimeInterval = 0
        ) -> Timing {
            Timing(spring: (mass, stiffness, damping), duration: duration, delay: delay)
        }

        static func basic(_ duration: CFTimeInterval) -> Timing {
            Timing(spring: nil, duration: duration)
        }

        /// What the package's state controller does with a change no transition names.
        static let fallback = basic(0.25)
    }

    /// The transitions the package defines into (`to`) or out of (`from`) a state.
    private static func timings(from: Level? = nil, to: Level? = nil) -> [Property: Timing] {
        func wave(_ target: Target) -> [Property: Timing] {
            let spring = Timing.spring(2, 300, 36, 1)
            return [.scale(target): spring, .opacity(target): spring, .t1Shift: spring]
        }
        switch (from, to) {
        case (nil, .half?), (.half?, nil): return wave(.highWave)
        case (nil, .min?), (.min?, nil): return wave(.midWave)
        case (nil, .off?), (.off?, nil): return wave(.lowWave)
        case (nil, .mute?):
            let spring = Timing.spring(2, 400, 39, 1)
            return [.slashLength: spring, .slashOpacity: .basic(0.0460093), .gapLength: spring]
        case (.mute?, nil):
            let spring = Timing.spring(2, 300, 50, 0.8)
            return [.slashLength: spring, .slashOpacity: spring, .gapLength: spring]
        case (nil, .max?):
            return [.t2Scale: .basic(0.275), .t1Scale: .spring(2, 200, 20, 1.545, delay: 0.1)]
        case (.max?, nil):
            return [.t2Scale: .basic(0), .t1Scale: .basic(0)]
        case (nil, .full?), (.full?, nil):
            let spring = Timing.spring(2, 300, 50, 0.8)
            return [.opacity(.lowWave): spring, .opacity(.midWave): spring, .opacity(.highWave): spring]
        default:
            return [:]
        }
    }

    private func apply(_ level: Level, from previous: Level?, animated: Bool) {
        let values = Self.values(for: level)
        let previousValues = previous.map { Self.values(for: $0) } ?? [:]
        // Like the package's controller, run both the transition out of the old state and
        // the one into the new; the latter wins where both name a property.
        let timings = (previous.map { Self.timings(from: $0) } ?? [:])
            .merging(Self.timings(to: level)) { _, into in into }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (property, value) in values {
            let timing = timings[property] ?? .fallback
            let changed = previousValues[property] != value
            set(property, to: value, timing: animated && changed && timing.duration > 0 ? timing : nil)
        }
        CATransaction.commit()
    }

    private func layer(for target: Target) -> CALayer {
        switch target {
        case .lowWave: lowWave
        case .midWave: midWave
        case .highWave: highWave
        case .t1: t1
        case .t2: t2
        case .slash: slash
        case .gap: gap
        }
    }

    /// Sets the model value and, with a timing, animates from what is on screen now, held
    /// there through any delay.
    private func set(_ property: Property, to value: CGFloat, timing: Timing?) {
        let layer = layer(for: property.target)
        let isGap = property.target == .gap
        let keyPath = isGap ? "path" : property.keyPath
        let newValue: Any = isGap ? Self.gapPath(length: value) : value
        let fromValue = (layer.presentation() ?? layer).value(forKeyPath: keyPath)
        layer.setValue(newValue, forKeyPath: keyPath)
        guard let timing else {
            layer.removeAnimation(forKey: keyPath)
            return
        }
        let animation: CABasicAnimation
        if let spring = timing.spring {
            let springAnimation = CASpringAnimation(keyPath: keyPath)
            springAnimation.mass = spring.mass
            springAnimation.stiffness = spring.stiffness
            springAnimation.damping = spring.damping
            animation = springAnimation
        } else {
            animation = CABasicAnimation(keyPath: keyPath)
        }
        animation.fromValue = fromValue
        animation.toValue = newValue
        animation.duration = timing.duration
        animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + timing.delay
        animation.fillMode = .backwards
        layer.add(animation, forKey: keyPath)
    }

    /// A rectangle beyond the canvas with the gap cut out of it (even-odd). Never empty,
    /// so every path has the same elements and can be interpolated.
    private static func gapPath(length: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addRect(CGRect(x: -24, y: -24, width: 96, height: 96))
        let length = Swift.max(length, 0.01)
        let radius = Swift.min(gapWidth, length) / 2
        let capsule = CGRect(x: -gapWidth / 2, y: -length, width: gapWidth, height: length)
        let transform = CGAffineTransform(translationX: gapAnchor.x, y: gapAnchor.y).rotated(by: .pi / 4)
        path.addPath(CGPath(roundedRect: capsule, cornerWidth: radius, cornerHeight: radius, transform: nil),
                     transform: transform)
        return path
    }
}

// MARK: - View

/// Hosts the volume glyph, scaled to a glyph height and tinted with the label colour.
final class VolumeGlyphView: NSView {
    private let glyph = VolumeGlyphLayer()
    private let glyphHeight: CGFloat
    private var shownLevel: MediaVolumeLevel?
    private var tintAppearance: NSAppearance?
    /// Set in the menu bar, which shows the glyph through template snapshots: it is
    /// painted opaque white there and the template styling supplies the colour.
    private let isTemplateSource: Bool

    init(glyphHeight: CGFloat, isTemplateSource: Bool = false) {
        self.glyphHeight = glyphHeight
        self.isTemplateSource = isTemplateSource
        super.init(frame: .zero)
        let host = CALayer()
        layer = host
        wantsLayer = true
        host.addSublayer(glyph)
        applyTint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The button around the glyph takes the clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        let scale = glyphHeight / VolumeGlyphLayer.speakerHeight
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
        glyph.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if tintAppearance == nil { applyTint() }
    }

    func setColorScheme(_ colorScheme: ColorScheme) {
        let name: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
        guard tintAppearance?.name != name else { return }
        tintAppearance = NSAppearance(named: name)
        applyTint()
    }

    /// With Reduce Motion the glyph goes straight to the new level's still frame.
    func update(_ level: MediaVolumeLevel, animated: Bool) {
        guard level != shownLevel else { return }
        let animated = animated && shownLevel != nil
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        glyph.setLevel(VolumeGlyphLayer.Level(level), animated: animated)
        shownLevel = level
    }

    /// Whether a level transition is still running.
    var isAnimating: Bool {
        glyph.isAnimating
    }

    /// A level's still frame, as a template image of `size`: what Reduce Motion shows
    /// in place of the transitions. Drawn once per level and size.
    static func stillImage(
        _ level: MediaVolumeLevel, glyphHeight: CGFloat, size: NSSize, scale: CGFloat
    ) -> NSImage? {
        let key = StillKey(level: level, glyphHeight: glyphHeight, size: size, scale: scale)
        if let image = stillImages[key] { return image }
        let view = VolumeGlyphView(glyphHeight: glyphHeight, isTemplateSource: true)
        view.frame = NSRect(origin: .zero, size: size)
        view.update(level, animated: false)
        view.layout()
        let image = view.templateSnapshot(scale: scale)
        stillImages[key] = image
        return image
    }

    private struct StillKey: Hashable {
        let level: MediaVolumeLevel
        let glyphHeight: CGFloat
        let size: NSSize
        let scale: CGFloat

        func hash(into hasher: inout Hasher) {
            hasher.combine(level)
            hasher.combine(glyphHeight)
            hasher.combine(size.width)
            hasher.combine(size.height)
            hasher.combine(scale)
        }
    }

    private static var stillImages: [StillKey: NSImage] = [:]

    /// The glyph as it is on screen right now, as a template image the size of the view.
    func templateSnapshot(scale: CGFloat) -> NSImage? {
        guard let host = layer, bounds.width > 0, bounds.height > 0 else { return nil }
        layoutSubtreeIfNeeded()
        let width = Int(ceil(bounds.width * scale)), height = Int(ceil(bounds.height * scale))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        // Mid-transition the frame on screen; otherwise the model, as the presentation
        // layer still shows the previous level until the change is committed.
        let source = glyph.isAnimating ? host.presentation() ?? host : host
        // The view may be hidden by opacity; capture the glyph, not that.
        let opacity = source.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        source.opacity = 1
        source.render(in: context)
        source.opacity = opacity
        CATransaction.commit()
        guard let cgImage = context.makeImage() else { return nil }
        let image = NSImage(cgImage: cgImage, size: bounds.size)
        image.isTemplate = true
        return image
    }

    private func applyTint() {
        var color = NSColor.white.cgColor
        if !isTemplateSource {
            (tintAppearance ?? effectiveAppearance).performAsCurrentDrawingAppearance {
                color = NSColor.labelColor.cgColor
            }
        }
        glyph.color = color
    }
}

/// The volume glyph in SwiftUI, animating level changes unless the transaction disables
/// animations.
struct VolumeGlyph: NSViewRepresentable {
    let level: MediaVolumeLevel
    /// The speaker body's height in points.
    let glyphHeight: CGFloat
    /// SwiftUI's scheme, which a glass card can force to dark without changing the
    /// window's appearance.
    let colorScheme: ColorScheme
    /// Draws opaque white instead of `NSColor.labelColor` (85% white in dark mode),
    /// matching `.foregroundStyle(.white)` symbols over wallpaper previews.
    var usesPureWhite: Bool = false

    func makeNSView(context: Context) -> VolumeGlyphView {
        let view = VolumeGlyphView(glyphHeight: glyphHeight, isTemplateSource: usesPureWhite)
        if !usesPureWhite {
            view.setColorScheme(colorScheme)
        }
        view.update(level, animated: false)
        return view
    }

    func updateNSView(_ view: VolumeGlyphView, context: Context) {
        if !usesPureWhite {
            view.setColorScheme(colorScheme)
        }
        view.update(level, animated: !context.transaction.disablesAnimations)
    }
}
