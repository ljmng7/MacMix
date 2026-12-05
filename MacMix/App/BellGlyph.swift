//
//  BellGlyph.swift
//  MacMix
//

import AppKit
import SwiftUI

/// The bell of the iOS Control Center silent mode toggle, animated the same way: the
/// shapes, two states and spring transitions of its Core Animation package (MuteModule's
/// `Mute.ca`), rebuilt in SwiftUI. Going silent swings the bell aside as the slash draws
/// across it; going back to ringing swings it on a loose spring, the clapper following,
/// while the slash draws off.
///
/// While ringing the bell is drawn in the current foreground style, like a symbol next
/// to it; while silent it is red. Each frame is drawn into a template image: in panels
/// and toolbars only images (symbols included) get the vibrancy their foreground style
/// blends with, while shapes filled with the same style come out lighter or darker.
struct BellGlyph: View {
    let isSilent: Bool
    /// The bell and clapper's height at rest, in points.
    var glyphHeight: CGFloat = 15

    // The package's animated values, each with its own spring. Rotations are the
    // package's, counterclockwise and in radians.
    @State private var outerRotation: Double
    @State private var innerRotation: Double
    @State private var outerClapperShift: Double
    @State private var innerClapperShift: Double
    @State private var slashLength: Double
    @State private var slashOpacity: Double
    @State private var gapLength: Double
    /// 0 while ringing, 1 while silent: crossfades the bell's colour.
    @State private var silence: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(isSilent: Bool, glyphHeight: CGFloat = 15) {
        self.isSilent = isSilent
        self.glyphHeight = glyphHeight
        let pose = isSilent ? BellPose.silent : BellPose.ringer
        _outerRotation = State(initialValue: pose.outerRotation)
        _innerRotation = State(initialValue: pose.innerRotation)
        _outerClapperShift = State(initialValue: pose.outerClapperShift)
        _innerClapperShift = State(initialValue: pose.innerClapperShift)
        _slashLength = State(initialValue: pose.slashLength)
        _slashOpacity = State(initialValue: pose.slashOpacity)
        _gapLength = State(initialValue: pose.gapLength)
        _silence = State(initialValue: pose.silence)
    }

    var body: some View {
        let side = BellPose.canvas * glyphHeight / BellPose.restingHeight
        Group {
            if reduceMotion {
                // Each state's fixed still frame, with no transition between them.
                BellArtwork(pose: isSilent ? .silent : .ringer, side: side)
            } else {
                animatedArtwork(side: side)
            }
        }
        .frame(width: side, height: side)
        .onChange(of: isSilent) { _, silent in
            if reduceMotion {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { apply(silent ? .silent : .ringer) }
            } else if silent {
                goSilent()
            } else {
                goRinging()
            }
        }
        .accessibilityHidden(true)
    }

    private func animatedArtwork(side: CGFloat) -> some View {
        // One animatable layer per value, so each runs on its own spring: values
        // interpolated together would share one animation and lose the swing.
        return BellAnimatedValue(outerRotation) { outerRotation in
            BellAnimatedValue(innerRotation) { innerRotation in
                BellAnimatedValue(outerClapperShift) { outerClapperShift in
                    BellAnimatedValue(innerClapperShift) { innerClapperShift in
                        BellAnimatedValue(slashLength) { slashLength in
                            BellAnimatedValue(slashOpacity) { slashOpacity in
                                BellAnimatedValue(gapLength) { gapLength in
                                    BellAnimatedValue(silence) { silence in
                                        BellArtwork(pose: BellPose(
                                            outerRotation: outerRotation, innerRotation: innerRotation,
                                            outerClapperShift: outerClapperShift,
                                            innerClapperShift: innerClapperShift,
                                            slashLength: slashLength, slashOpacity: slashOpacity,
                                            gapLength: gapLength, silence: silence
                                        ), side: side)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func apply(_ pose: BellPose) {
        outerRotation = pose.outerRotation
        innerRotation = pose.innerRotation
        outerClapperShift = pose.outerClapperShift
        innerClapperShift = pose.innerClapperShift
        slashLength = pose.slashLength
        slashOpacity = pose.slashOpacity
        gapLength = pose.gapLength
        silence = pose.silence
    }

    private static func spring(_ mass: Double, _ stiffness: Double, _ damping: Double) -> Animation {
        .interpolatingSpring(mass: mass, stiffness: stiffness, damping: damping)
    }

    /// The package's ringer → silent transition.
    private func goSilent() {
        let target = BellPose.silent
        withAnimation(Self.spring(2, 400, 39)) {
            slashLength = target.slashLength
            gapLength = target.gapLength
        }
        withAnimation(.linear(duration: 0.0460093)) { slashOpacity = target.slashOpacity }
        withAnimation(Self.spring(1.25, 300, 15)) { innerClapperShift = target.innerClapperShift }
        withAnimation(Self.spring(2, 300, 25).delay(0.0125)) { outerClapperShift = target.outerClapperShift }
        withAnimation(Self.spring(1.25, 300, 25)) { outerRotation = target.outerRotation }
        withAnimation(Self.spring(2, 300, 25).delay(0.0475)) { innerRotation = target.innerRotation }
        withAnimation(.linear(duration: 0.215497)) { silence = target.silence }
    }

    /// The package's silent → ringer transition: the outer group eases back on an
    /// overdamped spring while the inner one, starting 0.155 s later, snaps back on a
    /// loose one; together they swing.
    private func goRinging() {
        let target = BellPose.ringer
        withAnimation(.linear(duration: 0.25)) {
            slashLength = target.slashLength
            slashOpacity = target.slashOpacity
            gapLength = target.gapLength
        }
        withAnimation(Self.spring(2, 300, 400)) { outerRotation = target.outerRotation }
        withAnimation(Self.spring(1, 800, 8).delay(0.155)) { innerRotation = target.innerRotation }
        withAnimation(Self.spring(1, 800, 8).delay(0.195)) { innerClapperShift = target.innerClapperShift }
        withAnimation(Self.spring(1.6, 800, 5)) { outerClapperShift = target.outerClapperShift }
        withAnimation(.linear(duration: 0.215497)) { silence = target.silence }
    }
}

/// Interpolates one value and hands each frame's value to its content.
private struct BellAnimatedValue<Content: View>: View, Animatable {
    var value: Double
    let content: (Double) -> Content

    init(_ value: Double, @ViewBuilder content: @escaping (Double) -> Content) {
        self.value = value
        self.content = content
    }

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View { content(value) }
}

/// Draws one frame of the bell as template images: the ringing bell in the foreground
/// style, the silent bell and the slash in red.
private struct BellArtwork: View {
    let pose: BellPose
    let side: CGFloat

    var body: some View {
        ZStack {
            if pose.silence < 1 {
                // No opacity at rest: the vibrancy stays exactly that of a symbol.
                let ringer = image { pose.drawBell(in: $0) }
                if pose.silence <= 0 {
                    ringer
                } else {
                    ringer.opacity(1 - pose.silence)
                }
            }
            if pose.silence > 0 {
                image { pose.drawBell(in: $0) }
                    .foregroundStyle(.red)
                    .opacity(pose.silence)
            }
            if pose.slashOpacity > 0 {
                image { pose.drawSlash(in: $0) }
                    .foregroundStyle(.red)
                    .opacity(pose.slashOpacity)
            }
        }
        // Layers come and go mid-animation; a fading transition would hold a
        // still frame of the layer as it leaves.
        .transaction { $0.disablesAnimations = true }
    }

    private func image(_ draw: @escaping (CGContext) -> Void) -> some View {
        let canvas = BellPose.canvas
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // The package's canvas is y up, like an unflipped image.
            context.scaleBy(x: rect.width / canvas, y: rect.height / canvas)
            draw(context)
            return true
        }
        image.isTemplate = true
        return Image(nsImage: image)
            .renderingMode(.template)
            .resizable()
    }
}

/// One frame's values of the package's animated properties.
private struct BellPose {
    var outerRotation: Double
    var innerRotation: Double
    var outerClapperShift: Double
    var innerClapperShift: Double
    var slashLength: Double
    var slashOpacity: Double
    var gapLength: Double
    var silence: Double

    /// Silent turns the two groups by ±30°, which cancel, but leaves the clapper's two
    /// shifts apart, so the turns swing it as they settle.
    static let silent = BellPose(
        outerRotation: 0.523599, innerRotation: -0.523599,
        outerClapperShift: -5, innerClapperShift: 5,
        slashLength: 34.8, slashOpacity: 0.5, gapLength: 18.131 * 1.988, silence: 1
    )
    static let ringer = BellPose(
        outerRotation: 0, innerRotation: 0,
        outerClapperShift: 0, innerClapperShift: 0,
        slashLength: 2.07, slashOpacity: 0, gapLength: 0, silence: 0
    )

    // MARK: Geometry

    static let canvas: CGFloat = 48
    /// The bell and clapper's height at rest in the canvas, with the outer group's scale.
    static let restingHeight: CGFloat = 27.312573 * 1.05
    /// Both groups turn about this point near the top of the bell.
    private static let pivot = CGPoint(x: 24, y: 38)

    /// The bell body, placed in the canvas (y up).
    private static let bodyPath: CGPath = {
        var transform = CGAffineTransform(translationX: 23.7 - 81.435 * 0.3 / 2, y: 27 - 73.337 * 0.3 / 2)
            .scaledBy(x: 0.3, y: 0.3)
        return BellGlyphPaths.body().copy(using: &transform)!
    }()

    /// The clapper at rest, placed in the canvas (y up).
    private static let clapperPath: CGPath = {
        var transform = CGAffineTransform(translationX: 23.6395 - 26.545 * 0.3 / 2, y: 12.3965 - 11.414 * 0.3 / 2)
            .scaledBy(x: 0.3, y: 0.3)
        return BellGlyphPaths.clapper().copy(using: &transform)!
    }()

    /// The outer group sits 0.7 higher and is 5% larger; then both turns.
    private func applyGroupTransforms(to context: CGContext) {
        let pivot = Self.pivot
        context.translateBy(x: 0, y: 0.7)
        context.translateBy(x: pivot.x, y: pivot.y)
        context.scaleBy(x: 1.05, y: 1.05)
        context.rotate(by: outerRotation)
        context.rotate(by: innerRotation)
        context.translateBy(x: -pivot.x, y: -pivot.y)
    }

    /// The body with the gap beside the slash cut out, and the clapper.
    func drawBell(in context: CGContext) {
        context.saveGState()
        applyGroupTransforms(to: context)
        var body = Self.bodyPath
        if gapLength > 0.01 {
            let gap = slantedCapsule(anchor: CGPoint(x: 11.661764, y: 36.8), width: 2.531 * 1.988, length: gapLength)
            body = body.subtracting(gap)
        }
        context.addPath(body)
        context.fillPath()
        context.translateBy(x: outerClapperShift + innerClapperShift, y: 0)
        context.addPath(Self.clapperPath)
        context.fillPath()
        context.restoreGState()
    }

    /// The slash, 2.07 wide.
    func drawSlash(in context: CGContext) {
        context.saveGState()
        applyGroupTransforms(to: context)
        context.addPath(slantedCapsule(anchor: CGPoint(x: 11.8, y: 36.7), width: 2.07, length: slashLength))
        context.fillPath()
        context.restoreGState()
    }
}

/// A capsule anchored at its top end and turned 45° so it runs down and to the right.
private func slantedCapsule(anchor: CGPoint, width: CGFloat, length: CGFloat) -> CGPath {
    // Never empty, so every frame has the same elements to interpolate.
    let length = max(length, 0.01)
    let radius = min(width, length) / 2
    let capsule = CGRect(x: -width / 2, y: -length, width: width, height: length)
    var transform = CGAffineTransform(translationX: anchor.x, y: anchor.y).rotated(by: .pi / 4)
    return CGPath(roundedRect: capsule, cornerWidth: radius, cornerHeight: radius, transform: &transform)
}
