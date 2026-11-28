//
//  LockScreenTransportGlyph.swift
//  MacMix
//

import AppKit
import QuartzCore
import SwiftUI

/// State names and Float thresholds used by MediaCoreUI's mini-player VolumeIcon.
enum MediaVolumeLevel: String, CaseIterable {
    case mute, min, half, max

    init(volume: Double) {
        switch Float(volume) {
        case ...0: self = .mute
        case ..<0.333: self = .min
        case ..<0.666: self = .half
        default: self = .max
        }
    }

    var fallbackSymbol: String {
        switch self {
        case .mute: "speaker.slash.fill"
        case .min: "speaker.wave.1.fill"
        case .half: "speaker.wave.2.fill"
        case .max: "speaker.wave.3.fill"
        }
    }
}

/// The transport glyphs of the system Now Playing controls, animated the same way: the
/// Core Animation packages MediaCoreUI ships for them, driven through their own states.
///
/// Play and pause morph into each other with springs. A skip slides the arrows one
/// place along, the leading arrow growing in and the trailing one shrinking away; the
/// package cycles through four states so every press animates. Going back is the same
/// package mirrored.
///
/// The loader and the state controller are private Core Animation API, looked up at
/// runtime. When either is missing the controls draw SF Symbols instead.
struct LockScreenTransportGlyph: View {
    enum Kind {
        case playPause(isPlaying: Bool)
        case skipForward(presses: Int)
        case skipBackward(presses: Int)
        case volume(MediaVolumeLevel)

        fileprivate var package: LockScreenTransportPackage {
            switch self {
            case .playPause: .playPause
            case .skipForward, .skipBackward: .forwardBackward
            case .volume: .volume
            }
        }

        fileprivate var fallbackSymbol: String {
            switch self {
            case .playPause(let isPlaying): isPlaying ? "pause.fill" : "play.fill"
            case .skipForward: "forward.fill"
            case .skipBackward: "backward.fill"
            case .volume(let level): level.fallbackSymbol
            }
        }
    }

    let kind: Kind
    /// The glyph's height in points, matching the SF Symbol it replaces.
    let glyphHeight: CGFloat
    /// The SF Symbol size used when the packages are unavailable.
    let fallbackFontSize: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if kind.package.isAvailable {
            LockScreenTransportGlyphRepresentable(kind: kind, glyphHeight: glyphHeight, colorScheme: colorScheme)
        } else {
            Image(systemName: kind.fallbackSymbol)
                .font(.system(size: fallbackFontSize, weight: .medium))
                .contentTransition(.symbolEffect(.replace.downUp))
        }
    }
}

private struct LockScreenTransportGlyphRepresentable: NSViewRepresentable {
    let kind: LockScreenTransportGlyph.Kind
    let glyphHeight: CGFloat
    /// SwiftUI's scheme, which the glass card forces to dark without changing the
    /// window's appearance.
    let colorScheme: ColorScheme

    func makeNSView(context: Context) -> SystemMediaGlyphView {
        let view = SystemMediaGlyphView(package: kind.package, glyphHeight: glyphHeight)
        view.setColorScheme(colorScheme)
        view.update(kind, animated: false)
        return view
    }

    func updateNSView(_ view: SystemMediaGlyphView, context: Context) {
        view.setColorScheme(colorScheme)
        view.update(kind, animated: !context.transaction.disablesAnimations)
    }
}

// MARK: - Packages

private enum LockScreenTransportPackage {
    case playPause
    case forwardBackward
    case volume

    private static let directory = URL(fileURLWithPath:
        "/System/Library/PrivateFrameworks/MediaCoreUI.framework/Versions/A/Resources", isDirectory: true)

    /// Where releases keep the package: an archive on recent systems, a CAML bundle with
    /// a `NowPlaying.` prefix on macOS 15 and earlier.
    private var locations: [(url: URL, type: String)] {
        if self == .volume {
            let url = Self.directory.appendingPathComponent("Volume_68-25pt_Semibold v3.ca")
            return [(url, "com.apple.coreanimation-bundle")]
        }
        let name = self == .playPause ? "PlayPauseStop" : "ForwardBackward"
        return [
            (Self.directory.appendingPathComponent("\(name).caar"), "com.apple.coreanimation-archive"),
            (Self.directory.appendingPathComponent("NowPlaying.\(name).ca"), "com.apple.coreanimation-bundle"),
        ]
    }

    /// The states the package needs, in order.
    var stateNames: [String] {
        switch self {
        case .playPause: ["play", "pause"]
        case .forwardBackward: ["State 1", "State 2", "State 3", "State 4"]
        case .volume: MediaVolumeLevel.allCases.map(\.rawValue)
        }
    }

    /// Checked once per package: it loads and has every state this code drives.
    @MainActor var isAvailable: Bool {
        switch self {
        case .playPause: Self.playPauseAvailable
        case .forwardBackward: Self.forwardBackwardAvailable
        case .volume: Self.volumeAvailable
        }
    }

    @MainActor private static let volumeAvailable = check(.volume)
    @MainActor private static let playPauseAvailable = check(.playPause)
    @MainActor private static let forwardBackwardAvailable = check(.forwardBackward)

    @MainActor private static func check(_ package: LockScreenTransportPackage) -> Bool {
        guard NSClassFromString("CAStateController") != nil,
              let root = package.loadRootLayer() else {
            DiagnosticLog.shared.record("lock_screen", "transport_package_unavailable")
            return false
        }
        let selector = NSSelectorFromString("stateWithName:")
        return root.responds(to: selector) && package.stateNames.allSatisfy { root.perform(selector, with: $0) != nil }
            && package.glyphHeight(in: root) > 0
    }

    /// The height of the tallest glyph showing, in the root layer's coordinates. Measured
    /// rather than fixed, and only after a state is applied: the package's internal scale
    /// differs between releases (a third on macOS 27, 0.86 for the skip arrows on macOS
    /// 15), and on macOS 15 the play and pause states undo the scale the file loads with.
    func glyphHeight(in root: CALayer) -> CGFloat {
        var tallest: CGFloat = 0
        func visit(_ layer: CALayer) {
            // The volume package uses the speaker body as a constant size reference.
            let measuresGlyph = self == .volume ? layer.name == "speaker" : layer.name?.contains("tint") == true
            if layer is CAShapeLayer, measuresGlyph {
                tallest = max(tallest, layer.convert(layer.bounds, to: root).height)
            }
            layer.sublayers?.forEach(visit)
        }
        visit(root)
        return tallest
    }

    /// A fresh copy of the package's layer tree.
    func loadRootLayer() -> CALayer? {
        typealias Load = @convention(c) (
            AnyClass, Selector, NSURL, NSString, NSDictionary?, UnsafeMutablePointer<NSError?>?
        ) -> AnyObject?
        let selector = NSSelectorFromString("packageWithContentsOfURL:type:options:error:")
        guard let type = NSClassFromString("CAPackage"),
              let method = class_getClassMethod(type, selector) else {
            return nil
        }
        let load = unsafeBitCast(method_getImplementation(method), to: Load.self)
        for location in locations where FileManager.default.fileExists(atPath: location.url.path) {
            let package = load(type, selector, location.url as NSURL, location.type as NSString, nil, nil)
            if let root = package?.value(forKey: "rootLayer") as? CALayer {
                return root
            }
        }
        return nil
    }
}

// MARK: - View

/// Hosts one package's layer tree, scaled to the glyph height and tinted with the
/// label colour, and moves it between states.
final class SystemMediaGlyphView: NSView {
    private let package: LockScreenTransportPackage
    private let glyphHeight: CGFloat
    private let root: CALayer?
    /// The package's own glyph height, measured in its first state.
    private var packageGlyphHeight: CGFloat = 0
    private let stateController: NSObject?
    private var isMirrored = false
    private var shownVolume: MediaVolumeLevel?
    private var shownPlaying: Bool?
    private var shownPresses: Int?
    private var skipStateIndex = 0
    private var tintAppearance: NSAppearance?
    /// Set in the menu bar, which shows the glyph through template snapshots: it is
    /// painted opaque white there and the template styling supplies the colour.
    private var isTemplateSource = false

    /// The volume glyph for the menu bar, seen through `templateSnapshot(scale:)`.
    static func menuBarVolumeView(glyphHeight: CGFloat) -> SystemMediaGlyphView? {
        guard LockScreenTransportPackage.volume.isAvailable else { return nil }
        let view = SystemMediaGlyphView(package: .volume, glyphHeight: glyphHeight)
        view.isTemplateSource = true
        view.applyTint()
        return view
    }

    /// Whether a state transition is still running.
    var isAnimating: Bool {
        func animating(_ layer: CALayer) -> Bool {
            layer.animationKeys()?.isEmpty == false || (layer.sublayers ?? []).contains(where: animating)
        }
        return root.map(animating) ?? false
    }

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
        // The view is hidden by opacity; capture the glyph, not that.
        let source = host.presentation() ?? host
        let opacity = source.opacity
        source.opacity = 1
        source.render(in: context)
        source.opacity = opacity
        guard let cgImage = context.makeImage() else { return nil }
        let image = NSImage(cgImage: cgImage, size: bounds.size)
        image.isTemplate = true
        return image
    }

    fileprivate init(package: LockScreenTransportPackage, glyphHeight: CGFloat) {
        self.package = package
        self.glyphHeight = glyphHeight
        let root = package.loadRootLayer()
        self.root = root
        if let root, let type = NSClassFromString("CAStateController") as? NSObject.Type,
           let allocated = type.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() {
            // `alloc` hands over an object that `init` consumes and returns retained.
            stateController = allocated.perform(
                NSSelectorFromString("initWithLayer:"), with: root
            )?.takeRetainedValue() as? NSObject
        } else {
            stateController = nil
        }
        super.init(frame: .zero)
        let host = CALayer()
        layer = host
        wantsLayer = true
        if let root {
            // The package paints its own backdrop; the button draws the press highlight.
            root.backgroundColor = nil
            host.addSublayer(root)
            // The state controller sets the model values at once, so the size can be read
            // straight away.
            setState(package.stateNames[0], animated: false)
            packageGlyphHeight = package.glyphHeight(in: root)
            applyTint()
        }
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
        guard let root, packageGlyphHeight > 0 else { return }
        let scale = glyphHeight / packageGlyphHeight
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.position = CGPoint(x: bounds.midX, y: bounds.midY)
        root.setAffineTransform(CGAffineTransform(scaleX: isMirrored ? -scale : scale, y: scale))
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

    func update(_ kind: LockScreenTransportGlyph.Kind, animated: Bool) {
        switch kind {
        case .playPause(let isPlaying):
            guard isPlaying != shownPlaying else { return }
            let isFirst = shownPlaying == nil
            shownPlaying = isPlaying
            // The package names the glyph it shows: "pause" while playing.
            setState(isPlaying ? "pause" : "play", animated: animated && !isFirst)
        case .volume(let level):
            guard shownVolume != level else { return }
            setState(level.rawValue, animated: animated && shownVolume != nil)
            shownVolume = level
        case .skipForward(let presses), .skipBackward(let presses):
            if case .skipBackward = kind, !isMirrored {
                isMirrored = true
                needsLayout = true
            }
            defer { shownPresses = presses }
            guard let shownPresses else {
                setState(package.stateNames[0], animated: false)
                return
            }
            guard presses != shownPresses else { return }
            skipStateIndex = (skipStateIndex + 1) % package.stateNames.count
            setState(package.stateNames[skipStateIndex], animated: animated)
        }
    }

    private func setState(_ name: String, animated: Bool) {
        typealias SetState = @convention(c) (AnyObject, Selector, AnyObject, CALayer, Float) -> Void
        let selector = NSSelectorFromString("setState:ofLayer:transitionSpeed:")
        guard let root, let stateController,
              let state = root.perform(NSSelectorFromString("stateWithName:"), with: name)?.takeUnretainedValue(),
              let method = class_getInstanceMethod(type(of: stateController), selector) else {
            return
        }
        // A very fast transition stands in for jumping straight to a state.
        unsafeBitCast(method_getImplementation(method), to: SetState.self)(
            stateController, selector, state, root, animated ? 1 : 1000
        )
    }

    /// The packages are white; paint them in the label colour of the current appearance.
    fileprivate func applyTint() {
        guard let root else { return }
        var color: CGColor = NSColor.white.cgColor
        if !isTemplateSource {
            (tintAppearance ?? effectiveAppearance).performAsCurrentDrawingAppearance {
                color = NSColor.labelColor.cgColor
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint(root, with: color)
        CATransaction.commit()
    }

    private func tint(_ layer: CALayer, with color: CGColor) {
        let name = layer.name ?? ""
        if let shape = layer as? CAShapeLayer, package == .volume || name.contains("tint") {
            shape.fillColor = color
        } else if name.hasSuffix("tint-bg") || (package == .volume && name == "strike") {
            layer.backgroundColor = color
        }
        for sublayer in layer.sublayers ?? [] {
            tint(sublayer, with: color)
        }
    }
}
