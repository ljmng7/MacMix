//
//  LockScreenNowPlayingCard.swift
//  MacMix
//

import AppKit
import SwiftUI

/// The Now Playing card shown on the lock screen. Its layout matches the system Now
/// Playing live activity that macOS shows at the top of the lock screen.
///
/// On macOS 26 and later the card sits on `LockScreenGlassView`; earlier releases draw a
/// tinted backdrop instead.
struct LockScreenNowPlayingCard: View {
    static let size = CGSize(width: 329, height: 157)
    static let cornerRadius: CGFloat = 25

    @Environment(\.colorScheme) private var colorScheme

    let model: NowPlayingModel
    let audioModel: AudioModel
    let state: LockScreenCardState
    /// The glass card's content takes its colour scheme from the wallpaper behind it; the
    /// material before macOS 26 follows the system appearance.
    let usesGlass: Bool

    /// The view fills the whole area the card can take and never changes size; the
    /// controller clips it to the card while animating the card between the player and
    /// the output list. Each layout is pinned to the bottom edge, and the two crossfade
    /// through a blur, like the iOS player.
    var body: some View {
        ZStack(alignment: .bottom) {
            if let session = model.lockScreenSession {
                if state.showsOutputs {
                    LockScreenOutputList(audioModel: audioModel, session: session, state: state)
                        .transition(.lockScreenBlur)
                } else {
                    LockScreenNowPlayingContent(
                        onPrevious: { model.playPrevious(for: session) },
                        onTogglePlayback: { model.togglePlayback(for: session) },
                        onNext: { model.playNext(for: session) },
                        onSeek: { model.seek(to: $0, for: session) },
                        session: session,
                        currentOutput: audioModel.currentLockScreenOutput,
                        liveOutput: audioModel.outputState,
                        capsuleStyle: .lockScreen(usesGlass: usesGlass),
                        onVolumeChange: { audioModel.setSystemOutputVolume($0) }
                    ) {
                        state.noteInteraction()
                        state.showsOutputs = true
                    }
                    .frame(width: Self.size.width, height: Self.size.height)
                    .transition(.lockScreenBlur)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.smooth(duration: 0.32), value: state.showsOutputs)
        // The glass card's text follows the wallpaper behind it, as the menu bar's does;
        // the material card before macOS 26 follows the system appearance, like the iOS
        // lock screen player.
        .environment(\.colorScheme, usesGlass ? state.glassContentScheme : colorScheme)
    }
}

private struct LockScreenOutputList: View {
    let audioModel: AudioModel
    let session: NowPlayingSessionState
    let state: LockScreenCardState

    var body: some View {
        let outputs = audioModel.lockScreenOutputs
        let size = LockScreenOutputMetrics.size(rowCount: outputs.count)
        LockScreenOutputPicker(
            outputs: outputs,
            batteryByUID: audioModel.outputState.batteryByDeviceUID,
            liveOutput: audioModel.outputState,
            session: session,
            state: state,
            onSelectOutput: audioModel.selectOutputDevice,
            onSetVolume: audioModel.setSystemOutputVolume
        )
        .frame(width: size.width, height: size.height)
    }
}

private struct LockScreenBlurModifier: ViewModifier {
    let radius: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: radius)
            .opacity(opacity)
    }
}

extension AnyTransition {
    static var lockScreenBlur: AnyTransition {
        .modifier(
            active: LockScreenBlurModifier(radius: 10, opacity: 0),
            identity: LockScreenBlurModifier(radius: 0, opacity: 1)
        )
    }
}

extension NowPlayingModel {
    /// The session the system currently routes media controls to, the only one the
    /// card's buttons can drive, as the system's own Now Playing shows. A playing session,
    /// then any session, stands in while MediaRemote has not named a current one.
    var lockScreenSession: NowPlayingSessionState? {
        sessions.first(where: \.isControllable)
            ?? sessions.first(where: \.isPlaying)
            ?? sessions.first
    }
}

enum LockScreenVolumeCapsuleStyle {
    /// Layered Liquid Glass capsule matching the real lock screen card.
    case lockScreen(usesGlass: Bool)
    /// Single-pass panel Liquid Glass capsule matching the menu bar panel.
    case panel(usesGlass: Bool)
}

enum LockScreenTransportControl: Equatable {
    case previous
    case playPause
    case next
}

struct LockScreenNowPlayingContent: View {
    private static let outputButtonWidth: CGFloat = 40

    @State private var flipDirection = NowPlayingFlipDirectionTracker()

    let onPrevious: () -> Void
    let onTogglePlayback: () -> Void
    let onNext: () -> Void
    let onSeek: (TimeInterval) -> Void
    let session: NowPlayingSessionState
    /// Shown as a button at the end of the transport row; nil hides it.
    let currentOutput: AudioDevice?
    /// Previews supply a fixed volume. Live changes stay below the card's
    /// output lookup and do not rebuild its ordered device list.
    var volume: Double?
    var liveOutput: OutputAudioState?
    let capsuleStyle: LockScreenVolumeCapsuleStyle
    var pressedControl: LockScreenTransportControl? = nil
    var externalPreviousPresses: Int = 0
    var externalNextPresses: Int = 0
    let onVolumeChange: (Double) -> Void
    let onShowOutputs: () -> Void

    @State private var showsVolume = false
    @State private var isHoveringTransport = false
    @State private var isDraggingVolume = false
    @State private var transportWidth: CGFloat = 0

    private var displayedVolume: Double? {
        guard let liveOutput else { return volume }
        return liveOutput.systemVolume.map { liveOutput.isSystemMuted ? 0 : $0 }
    }

    var body: some View {
        let volume = displayedVolume
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                LockScreenArtwork(
                    artwork: session.artwork,
                    applicationIcon: session.applicationIcon,
                    flipDirection: flipDirection.direction,
                    isPlaying: session.isPlaying
                )
                // Off the island, the system player centres the text and the
                // waveform on the artwork.
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        NowPlayingMarqueeText(
                            session.title,
                            font: .system(size: 13, weight: .semibold),
                            scrolls: true,
                            isExplicit: session.isExplicit
                        )
                        .foregroundStyle(.primary)
                        if !session.artist.isEmpty {
                            NowPlayingMarqueeText(
                                session.artist,
                                font: .system(size: 13),
                                scrolls: false
                            )
                            .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    NowPlayingSoundwave(
                        artwork: nil,
                        isAnimating: session.isPlaying && session.playbackRate > 0.01
                    )
                    .scaleEffect(1.1)
                    .frame(width: 24, height: 17)
                    .offset(x: 2)
                    .accessibilityHidden(true)
                }
            }

            LockScreenProgress(session: session, onSeek: onSeek)
                .padding(.top, 11.5)

            ZStack(alignment: .leading) {
                transport
                    .opacity(showsVolume ? 0 : 1)
                    .allowsHitTesting(!showsVolume)
                if let volume {
                    LockScreenVolumeControl(
                        volume: volume,
                        isExpanded: showsVolume,
                        expandedWidth: max(transportWidth, Self.outputButtonWidth),
                        capsuleStyle: capsuleStyle,
                        isDragging: $isDraggingVolume,
                        onToggle: { showsVolume.toggle() },
                        onChange: onVolumeChange
                    )
                }
            }
            .frame(height: 40)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { transportWidth = $0 }
            // Opened by a click, closed by leaving the row, like the volume slider in the
            // Music mini player. A drag that strays out of the row finishes first.
            .onHover { isHovering in
                isHoveringTransport = isHovering
                if !isHovering, !isDraggingVolume { showsVolume = false }
            }
            .onChange(of: isDraggingVolume) { _, isDragging in
                if !isDragging, !isHoveringTransport { showsVolume = false }
            }
            .onChange(of: volume == nil) { _, isMissing in
                if isMissing { showsVolume = false }
            }
            .animation(
                showsVolume ? .spring(response: 0.32, dampingFraction: 0.86) : .spring(response: 0.22, dampingFraction: 1),
                value: showsVolume
            )
            .padding(.top, 8)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .onChange(of: externalPreviousPresses) { _, _ in
            flipDirection.notePrevious()
        }
        .onChange(of: externalNextPresses) { _, _ in
            flipDirection.noteNext()
        }
    }

    private var transport: some View {
        HStack(spacing: 0) {
            // The volume button sits here, and keeps the transport centred against
            // the output button.
            Color.clear
                .frame(width: Self.outputButtonWidth, height: 1)
            NowPlayingTransportButton(
                glyph: .previous,
                accessibilityTitle: "Previous",
                isEnabled: session.isControllable,
                isExternallyPressed: pressedControl == .previous,
                externalPressCount: externalPreviousPresses
            ) {
                flipDirection.notePrevious()
                onPrevious()
            }
            NowPlayingTransportButton(
                glyph: .playPause(isPlaying: session.isPlaying),
                accessibilityTitle: session.isPlaying ? "Pause" : "Play",
                isEnabled: session.isControllable,
                isExternallyPressed: pressedControl == .playPause
            ) {
                onTogglePlayback()
            }
            NowPlayingTransportButton(
                glyph: .next,
                accessibilityTitle: "Next",
                isEnabled: session.isControllable,
                isExternallyPressed: pressedControl == .next,
                externalPressCount: externalNextPresses
            ) {
                flipDirection.noteNext()
                onNext()
            }
            Group {
                if let currentOutput {
                    LockScreenOutputButton(device: currentOutput, action: onShowOutputs)
                } else {
                    Color.clear
                }
            }
            .frame(width: Self.outputButtonWidth, height: 40)
        }
    }
}

/// The volume button at the start of the transport row. Pressed, a capsule of glass grows
/// out of it across the row, covering the transport, with a slider for the output volume,
/// as in the Music mini player. The speaker stays where the button was and shows the
/// level, with the same glyph and animation as the output list.
private struct LockScreenVolumeControl: View {
    private static let buttonWidth: CGFloat = 40

    let volume: Double
    let isExpanded: Bool
    /// The whole row, which the capsule covers when open.
    let expandedWidth: CGFloat
    let capsuleStyle: LockScreenVolumeCapsuleStyle
    @Binding var isDragging: Bool
    let onToggle: () -> Void
    let onChange: (Double) -> Void

    /// The volume shown while dragging, ahead of the device catching up.
    @State private var dragVolume: Double?

    private var shownVolume: Double {
        min(max(dragVolume ?? volume, 0), 1)
    }

    /// The content is always laid out across the whole row, from the leading edge, and
    /// only revealed up to the capsule's width, so the speaker never moves: closed, it sits
    /// in the button's place, mirroring the output button at the other end.
    var body: some View {
        let width = isExpanded ? expandedWidth : Self.buttonWidth
        ZStack(alignment: .leading) {
            background
                .frame(width: width)
                .opacity(isExpanded ? 1 : 0)
            content
                .frame(width: expandedWidth, alignment: .leading)
                .mask(alignment: .leading) {
                    Capsule().frame(width: width)
                }
        }
        .frame(width: width, height: 40, alignment: .leading)
    }

    private var content: some View {
        HStack(spacing: 0) {
            Button(action: onToggle) {
                LockScreenTransportGlyph(
                    kind: .volume(MediaVolumeLevel(volume: shownVolume)),
                    glyphHeight: 15,
                    fallbackFontSize: 17
                )
                .foregroundStyle(.primary)
                // Dimmed like the output button until the slider opens.
                .opacity(isExpanded ? 1 : 0.6)
                .frame(width: Self.buttonWidth, height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Volume"))
            .accessibilityValue(Text(shownVolume, format: .percent.precision(.fractionLength(0))))

            slider
                .opacity(isExpanded ? 1 : 0)
                .allowsHitTesting(isExpanded)
            level
                .opacity(isExpanded ? 1 : 0)
        }
    }

    @ViewBuilder
    private var background: some View {
        switch capsuleStyle {
        case .lockScreen(let usesGlass):
            if #available(macOS 26.0, *), usesGlass {
                LockScreenCapsuleGlass()
            } else {
                Capsule().fill(.regularMaterial)
            }
        case .panel(let usesGlass):
            if #available(macOS 26.0, *), usesGlass {
                Color.clear
                    .glassEffect(.regular, in: Capsule())
            } else {
                Capsule().fill(.regularMaterial)
            }
        }
    }

    /// The level as a number in rounded digits that roll as it changes, centred where the
    /// output button sits, mirroring the speaker.
    private var level: some View {
        let percent = Int((shownVolume * 100).rounded())
        return Text(verbatim: "\(percent)")
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.primary)
            .contentTransition(.numericText(value: Double(percent)))
            .animation(.snappy(duration: 0.25), value: percent)
            .lineLimit(1)
            .fixedSize()
            .frame(width: Self.buttonWidth, height: 40)
            .accessibilityHidden(true)
    }

    private var slider: some View {
        NowPlayingScrubTrack(
            fraction: shownVolume,
            isEnabled: isExpanded,
            onScrub: { next in
                isDragging = true
                guard next != dragVolume else { return }
                dragVolume = next
                onChange(next)
            },
            onEnd: {
                dragVolume = nil
                isDragging = false
            }
        )
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel(Text("Volume"))
        .accessibilityValue(Text(shownVolume, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(min(volume + 0.0625, 1))
            case .decrement: onChange(max(volume - 0.0625, 0))
            @unknown default: break
            }
        }
    }
}

/// The artwork, flipping when the track changes. Paused, it shrinks and dims like the
/// live activity's cover; playing again it grows back with a slight overshoot.
private struct LockScreenArtwork: View {
    /// Measured from a 120 fps recording of the live activity: about 79% of the size and
    /// 55% of the brightness, reached in about 0.27 s with a few percent of overshoot.
    private static let pausedScale: CGFloat = 0.79
    private static let pausedBrightness: Double = 0.55
    private static let playbackSpring = Animation.spring(response: 0.5, dampingFraction: 0.7)
    /// Measured from a full-resolution recording of the live activity.
    private static let side: CGFloat = 54.5
    /// The live activity's artwork corner, measured at about a fifth of its side.
    private static let squareCornerRadius: CGFloat = 11

    /// Like the Now Playing panel, the artwork keeps its aspect ratio inside the square:
    /// a video thumbnail shows wide and short rather than cropped.
    private static func fittedSize(of image: NSImage) -> CGSize {
        let width = image.size.width
        let height = image.size.height
        guard width > 0, height > 0 else {
            return CGSize(width: side, height: side)
        }
        let scale = min(side / width, side / height)
        return CGSize(width: width * scale, height: height * scale)
    }

    private static func cornerRadius(for size: CGSize) -> CGFloat {
        let shortestEdge = min(size.width, size.height)
        let longestEdge = max(size.width, size.height)
        guard longestEdge / max(shortestEdge, 1) > 1.05 else {
            return squareCornerRadius
        }
        return min(squareCornerRadius, shortestEdge * 0.21)
    }

    let artwork: NSImage?
    let applicationIcon: NSImage?
    let flipDirection: NowPlayingFlipDirection
    let isPlaying: Bool

    var body: some View {
        NowPlayingArtworkFlip(artwork: artwork, direction: flipDirection) { shownArtwork, blurRadius in
            cover(shownArtwork, blurRadius: blurRadius)
                .frame(width: Self.side, height: Self.side)
                .animation(Self.playbackSpring) { content in
                    content
                        .scaleEffect(isPlaying ? 1 : Self.pausedScale)
                        .colorMultiply(Color(white: isPlaying ? 1 : Self.pausedBrightness))
                }
        }
    }

    @ViewBuilder
    private func cover(_ shownArtwork: NSImage?, blurRadius: CGFloat) -> some View {
        if let shownArtwork {
            let size = Self.fittedSize(of: shownArtwork)
            Image(nsImage: shownArtwork)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
                // Blur the picture, not the shape: the cover's edges stay crisp.
                .blur(radius: blurRadius, opaque: true)
                .clipShape(RoundedRectangle(
                    cornerRadius: Self.cornerRadius(for: size),
                    style: .continuous
                ))
        } else if let applicationIcon {
            Image(nsImage: applicationIcon)
                .resizable()
                .interpolation(.high)
                .padding(6)
                .background(.quaternary)
                .clipShape(RoundedRectangle(cornerRadius: Self.squareCornerRadius, style: .continuous))
        } else {
            Image(systemName: "music.note")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary)
                .clipShape(RoundedRectangle(cornerRadius: Self.squareCornerRadius, style: .continuous))
        }
    }
}

/// The progress bar of the system Now Playing live activity: the times either side of
/// the track brighten with it while hovered or dragged.
private struct LockScreenProgress: View {
    @Environment(\.displayScale) private var displayScale
    @State private var seekFraction: Double?
    @State private var isHovering = false
    @State private var trackWidth: CGFloat = 0

    let session: NowPlayingSessionState
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        TimelineView(
            NowPlayingProgressSchedule(
                session: session,
                trackWidth: trackWidth,
                displayScale: displayScale,
                isPaused: seekFraction != nil
            )
        ) { context in
            let duration = max(session.duration ?? 0, 0)
            let elapsed = min(session.elapsedTime(at: context.date), duration)
            let fraction = seekFraction ?? (duration > 0 ? elapsed / duration : 0)
            let displayedElapsed = fraction * duration
            let canSeek = session.isControllable && duration > 0
            let isHighlighted = canSeek && (isHovering || seekFraction != nil)

            HStack(spacing: 8) {
                Text(Duration.seconds(displayedElapsed), format: .time(pattern: .minuteSecond))
                NowPlayingScrubTrack(
                    fraction: fraction,
                    isEnabled: canSeek,
                    onHoverChange: { isHovering = $0 },
                    onScrub: { seekFraction = $0 },
                    onEnd: {
                        if let seekFraction {
                            onSeek(seekFraction * duration)
                        }
                        seekFraction = nil
                    }
                )
                .frame(height: 16)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { trackWidth = $0 }
                Text(verbatim: "−\(Duration.seconds(max(duration - displayedElapsed, 0)).formatted(.time(pattern: .minuteSecond)))")
            }
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color(nsColor: isHighlighted ? .labelColor : .secondaryLabelColor))
            .animation(.easeOut(duration: 0.15), value: isHighlighted)
            .opacity(duration > 0 ? 1 : 0)
        }
    }
}

// MARK: - Background

/// Clear Liquid Glass with no frosting, close to the iOS lock screen player: the
/// wallpaper stays sharp. Two private variants are stacked: variant 11 (also used by
/// QuartzNotch on the lock screen) refracts the wallpaper at the edges, and variant 20 on
/// top adds a thin, crisp rim. Variant 11 stays fully opaque: below that, the unrefracted
/// wallpaper shows through and doubles every line crossing the rim.
///
/// Also tried, compared on the real wallpaper: the public clear style and most variants
/// frost the wallpaper heavily; variant 6 under 20 makes a dark frosted card; variants 13
/// and 14 draw nothing. Variant 20 distorts anything placed inside it, so the card content
/// sits above the glass. Without the private setter every layer falls back to the public
/// clear style, as `nil` does.
@available(macOS 26.0, *)
final class LockScreenGlassView: NSView {
    private typealias VariantSetter = @convention(c) (AnyObject, Selector, Int) -> Void

    /// Glass layers from bottom to top; nil is the public style.
    private static let layerVariants: [Int?] = [11, 20]

    /// How far the bottom layer extends past the card on each side before being clipped
    /// back to it. Variant 11's refracting rim ends in bright white bands along the top
    /// and bottom; pushing its outermost 2 pt outside the card removes them while the
    /// wallpaper still bends at the edges. From 8 pt the refraction is gone entirely.
    private static let rimTrim: CGFloat = 2

    /// `regularUnderlay`, when above zero, puts the public regular glass at that opacity
    /// beneath the clear layers: a little frosting that lifts a control out of the card
    /// while keeping the same refracting rim. `adjustsUnderlay` adds it even at zero, so
    /// `underlayOpacity` can bring it in later.
    init(content: NSView, size: CGSize, cornerRadius: CGFloat, regularUnderlay: CGFloat = 0, adjustsUnderlay: Bool = false) {
        super.init(frame: NSRect(origin: .zero, size: size))
        if regularUnderlay > 0 || adjustsUnderlay {
            let regular = NSGlassEffectView()
            regular.style = .regular
            regular.cornerRadius = cornerRadius
            regular.alphaValue = regularUnderlay
            regular.frame = bounds
            regular.autoresizingMask = [.width, .height]
            addSubview(regular)
            underlay = regular
        }
        glasses = Self.layerVariants.map { Self.makeGlass(variant: $0, cornerRadius: cornerRadius) }
        let trim = Self.rimTrim
        for (index, glass) in glasses.enumerated() {
            if index == 0, trim > 0 {
                let clip = NSView(frame: bounds)
                clip.wantsLayer = true
                clip.layer?.cornerRadius = cornerRadius
                clip.layer?.cornerCurve = .continuous
                clip.layer?.masksToBounds = true
                clip.autoresizingMask = [.width, .height]
                glass.cornerRadius = cornerRadius + trim
                glass.frame = clip.bounds.insetBy(dx: -trim, dy: -trim)
                glass.autoresizingMask = [.width, .height]
                clip.addSubview(glass)
                addSubview(clip)
            } else {
                glass.frame = bounds
                glass.autoresizingMask = [.width, .height]
                addSubview(glass)
            }
        }
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    private var glasses: [NSGlassEffectView] = []
    private var underlay: NSGlassEffectView?

    /// Fades the regular glass beneath the clear layers, from 0 (none) to 1.
    func setUnderlayOpacity(_ opacity: CGFloat, animated: Bool) {
        guard let underlay else { return }
        guard animated else {
            underlay.alphaValue = opacity
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            underlay.animator().alphaValue = opacity
        }
    }

    override func layout() {
        super.layout()
        removeGlassShadows()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            self?.removeGlassShadows()
        }
    }

    /// The glass draws a drop shadow around itself, which reads as a dark halo on the lock
    /// screen, and there is no public switch for it. It is the first sublayer of the glass's signed-distance-field layer: a plain
    /// layer holding a portal of the shape, drawn beneath the refraction.
    private func removeGlassShadows() {
        for glass in glasses + [underlay].compactMap({ $0 }) {
            guard let sdf = glass.layer.flatMap(Self.findSDFLayer),
                  let shadow = sdf.sublayers?.first,
                  Self.containsPortal(shadow) else {
                continue
            }
            shadow.isHidden = true
        }
    }

    nonisolated private static func findSDFLayer(in layer: CALayer) -> CALayer? {
        if String(describing: type(of: layer)) == "SDFLayer" {
            return layer
        }
        for sublayer in layer.sublayers ?? [] {
            if let found = findSDFLayer(in: sublayer) {
                return found
            }
        }
        return nil
    }

    nonisolated private static func containsPortal(_ layer: CALayer) -> Bool {
        if String(describing: type(of: layer)) == "CAPortalLayer" {
            return true
        }
        return (layer.sublayers ?? []).contains(where: containsPortal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func makeGlass(variant: Int?, cornerRadius: CGFloat) -> NSGlassEffectView {
        let glass = NSGlassEffectView()
        glass.style = .clear
        glass.cornerRadius = cornerRadius
        guard let variant else {
            return glass
        }
        let selector = NSSelectorFromString("set_variant:")
        if let method = class_getInstanceMethod(NSGlassEffectView.self, selector) {
            unsafeBitCast(method_getImplementation(method), to: VariantSetter.self)(glass, selector, variant)
        } else {
            DiagnosticLog.shared.record("lock_screen", "glass_variant_unavailable")
        }
        return glass
    }
}

/// The volume slider's capsule: the card's own glass with the regular glass at 45% beneath,
/// so it stands out of the card a little while keeping the same rim.
@available(macOS 26.0, *)
private struct LockScreenCapsuleGlass: NSViewRepresentable {
    private static let height: CGFloat = 40

    func makeNSView(context: Context) -> LockScreenGlassView {
        LockScreenGlassView(
            content: NSView(),
            size: CGSize(width: Self.height, height: Self.height),
            cornerRadius: Self.height / 2,
            regularUnderlay: 0.45
        )
    }

    func updateNSView(_ nsView: LockScreenGlassView, context: Context) {}
}

/// Before macOS 26: the system's ultra-thin material with a faint hairline in the text
/// colour, so it follows light and dark appearance instead of reading as a highlight.
struct LockScreenTintedGlass: View {
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(.ultraThinMaterial)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.15), lineWidth: 1) }
    }
}
