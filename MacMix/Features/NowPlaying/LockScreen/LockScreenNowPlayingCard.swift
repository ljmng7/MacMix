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
    /// The glass behind the card is always dark; the material before macOS 26 follows the
    /// system appearance.
    let usesGlass: Bool

    /// The view fills the whole area the card can take and never changes size; the
    /// controller clips it to the card while animating the card between the player and
    /// the output list. Each layout is pinned to the bottom edge, and the two crossfade
    /// through a blur, like the iOS player.
    var body: some View {
        ZStack(alignment: .bottom) {
            if let session = model.lockScreenSession {
                if state.showsOutputs {
                    let size = LockScreenOutputMetrics.size(rowCount: audioModel.outputState.lockScreenOutputs.count)
                    LockScreenOutputPicker(audioModel: audioModel, session: session, state: state)
                        .frame(width: size.width, height: size.height)
                        .transition(.lockScreenBlur)
                } else {
                    let outputState = audioModel.outputState
                    LockScreenNowPlayingContent(
                        model: model,
                        session: session,
                        currentOutput: outputState.lockScreenOutputs.first(where: \.isCurrent),
                        volume: outputState.systemVolume.map { outputState.isSystemMuted ? 0 : $0 },
                        usesGlass: usesGlass,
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
        // The glass card is always dark with white text; the material card before macOS 26
        // follows the system appearance, like the iOS lock screen player.
        .environment(\.colorScheme, usesGlass ? .dark : colorScheme)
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

private extension AnyTransition {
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

private struct LockScreenNowPlayingContent: View {
    /// How long after pressing Previous a track change still counts as going back.
    private static let previousWindow: TimeInterval = 3
    private static let outputButtonWidth: CGFloat = 40

    @State private var previousPressedAt: Date?

    let model: NowPlayingModel
    let session: NowPlayingSessionState
    /// Shown as a button at the end of the transport row; nil hides it.
    let currentOutput: AudioDevice?
    /// The output volume for the volume button at the start of the transport row; nil
    /// hides it, for an output without one.
    let volume: Double?
    let usesGlass: Bool
    let onVolumeChange: (Double) -> Void
    let onShowOutputs: () -> Void

    @State private var showsVolume = false
    @State private var isHoveringTransport = false
    @State private var isDraggingVolume = false
    @State private var transportWidth: CGFloat = 0

    private var artworkFlipDirection: LockScreenArtwork.FlipDirection {
        guard let previousPressedAt,
              Date().timeIntervalSince(previousPressedAt) < Self.previousWindow else {
            return .forward
        }
        return .backward
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                LockScreenArtwork(
                    artwork: session.artwork,
                    applicationIcon: session.applicationIcon,
                    flipDirection: artworkFlipDirection,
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

            LockScreenProgress(session: session) { position in
                model.seek(to: position, for: session)
            }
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
                        usesGlass: usesGlass,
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
    }

    private var transport: some View {
        HStack(spacing: 0) {
            // The volume button sits here, and keeps the transport centred against
            // the output button.
            Color.clear
                .frame(width: Self.outputButtonWidth, height: 1)
            LockScreenControl(glyph: .previous, accessibilityTitle: "Previous", isEnabled: session.isControllable) {
                previousPressedAt = Date()
                model.playPrevious(for: session)
            }
            LockScreenControl(
                glyph: .playPause(isPlaying: session.isPlaying),
                accessibilityTitle: session.isPlaying ? "Pause" : "Play",
                isEnabled: session.isControllable
            ) {
                model.togglePlayback(for: session)
            }
            LockScreenControl(glyph: .next, accessibilityTitle: "Next", isEnabled: session.isControllable) {
                previousPressedAt = nil
                model.playNext(for: session)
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
    private static let trackHeight: CGFloat = 9

    let volume: Double
    let isExpanded: Bool
    /// The whole row, which the capsule covers when open.
    let expandedWidth: CGFloat
    let usesGlass: Bool
    @Binding var isDragging: Bool
    let onToggle: () -> Void
    let onChange: (Double) -> Void

    /// The volume shown while dragging, ahead of the device catching up.
    @State private var dragVolume: Double?
    /// Brightens the fill like the progress bar's while the pointer is over the track.
    @State private var isHovering = false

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
        if #available(macOS 26.0, *), usesGlass {
            LockScreenCapsuleGlass()
        } else {
            Capsule().fill(.regularMaterial)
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
        GeometryReader { geometry in
            let isHighlighted = dragVolume != nil || (isExpanded && isHovering)
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Color.primary.opacity(0.18))
                Rectangle()
                    .fill(Color.primary.opacity(isHighlighted ? 0.85 : 0.5))
                    .frame(width: geometry.size.width * shownVolume)
            }
            .frame(height: Self.trackHeight)
            .clipShape(Capsule())
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.15), value: isHighlighted)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard geometry.size.width > 0 else { return }
                        isDragging = true
                        let next = min(max(value.location.x / geometry.size.width, 0), 1)
                        guard next != dragVolume else { return }
                        dragVolume = next
                        onChange(next)
                    }
                    .onEnded { _ in
                        dragVolume = nil
                        isDragging = false
                    }
            )
        }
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

/// The artwork flips about its vertical axis when the track changes, like the system Now
/// Playing live activity: the old cover narrows almost in place to an edge, then the new
/// one widens back in, blurred at first. Going forward the trailing edge turns away;
/// going back the leading edge does.
///
/// A track change usually arrives as new metadata without artwork, followed by the
/// artwork moments later. The old cover stays up until the new one arrives, so a change
/// flips once; only artwork that stays missing flips to the placeholder.
private struct LockScreenArtwork: View {
    enum FlipDirection {
        case forward
        case backward
    }

    private static let missingArtworkDelay: Duration = .seconds(1)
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
    /// Damping ratio 0.58 at 8.5 rad/s.
    private static let settleSpring = Spring(mass: 1, stiffness: 72.25, damping: 9.86)
    /// Shallow, as in the live activity: the cover barely turns into a trapezoid.
    private static let perspective: CGFloat = 0.2

    @State private var shownArtwork: NSImage?
    @State private var targetArtwork: NSImage?
    @State private var flipGeneration = 0
    @State private var angle: Double = 0
    @State private var blurRadius: CGFloat = 0

    let artwork: NSImage?
    let applicationIcon: NSImage?
    let flipDirection: FlipDirection
    let isPlaying: Bool

    init(artwork: NSImage?, applicationIcon: NSImage?, flipDirection: FlipDirection, isPlaying: Bool) {
        self.artwork = artwork
        self.applicationIcon = applicationIcon
        self.flipDirection = flipDirection
        self.isPlaying = isPlaying
        _shownArtwork = State(initialValue: artwork)
        _targetArtwork = State(initialValue: artwork)
    }

    var body: some View {
        Group {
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
        .frame(width: Self.side, height: Self.side)
        // Paused, the cover shrinks and dims like the live activity's; playing again it
        // grows back with a slight overshoot.
        .animation(Self.playbackSpring) { content in
            content
                .scaleEffect(isPlaying ? 1 : Self.pausedScale)
                .colorMultiply(Color(white: isPlaying ? 1 : Self.pausedBrightness))
        }
        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: Self.perspective)
        .onChange(of: artwork.map(ObjectIdentifier.init)) {
            targetArtwork = artwork
            if artwork != nil {
                flip()
            }
        }
        .task(id: artwork == nil) {
            guard artwork == nil, shownArtwork != nil else { return }
            try? await Task.sleep(for: Self.missingArtworkDelay)
            guard !Task.isCancelled, targetArtwork == nil else { return }
            flip()
        }
    }

    private func flip() {
        flipGeneration += 1
        let generation = flipGeneration
        // A positive angle turns the trailing edge away.
        let edgeOn: Double = flipDirection == .forward ? 90 : -90
        // Fitted to the cover's width, frame by frame, in a 120 fps recording of the live
        // activity: a near-linear turn to edge-on, then a spring that keeps the turn's
        // momentum, passes flat by about 14° and settles.
        withAnimation(.linear(duration: 0.125)) {
            angle = edgeOn
        } completion: {
            // A newer change took over; its own completion swaps the cover.
            guard generation == flipGeneration else { return }
            shownArtwork = targetArtwork
            // Not quite edge-on: the completion lands a frame late, and the live activity's
            // first frame of the new cover is already turned about 10° back.
            angle = -edgeOn * 0.89
            blurRadius = 7
            withAnimation(.interpolatingSpring(Self.settleSpring, initialVelocity: 6)) {
                angle = 0
            }
            withAnimation(.easeInOut(duration: 0.15)) {
                blurRadius = 0
            }
        }
    }
}

/// A thumbless scrubber drawn like the one in the system Now Playing live activity: a
/// fixed-height track whose fill is clipped to the track's shape, grey at rest and
/// brighter, with the times, while hovered or dragged. SwiftUI's thumbless `Slider`
/// is thinner and keeps its inactive colours in a window that never becomes key.
private struct LockScreenProgress: View {
    private static let trackHeight: CGFloat = 9

    @State private var seekFraction: Double?
    @State private var isHovering = false

    let session: NowPlayingSessionState
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !session.isPlaying || seekFraction != nil)) { context in
            let duration = max(session.duration ?? 0, 0)
            let elapsed = min(session.elapsedTime(at: context.date), duration)
            let fraction = seekFraction ?? (duration > 0 ? elapsed / duration : 0)
            let displayedElapsed = fraction * duration
            let canSeek = session.isControllable && duration > 0
            let isHighlighted = canSeek && (isHovering || seekFraction != nil)

            HStack(spacing: 8) {
                Text(Duration.seconds(displayedElapsed), format: .time(pattern: .minuteSecond))
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.18))
                        Rectangle()
                            .fill(Color.primary.opacity(isHighlighted ? 0.85 : 0.5))
                            .frame(width: geometry.size.width * min(max(fraction, 0), 1))
                    }
                    .frame(height: Self.trackHeight)
                    .clipShape(Capsule())
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { isHovering = $0 }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard canSeek else { return }
                                seekFraction = min(max(value.location.x / geometry.size.width, 0), 1)
                            }
                            .onEnded { _ in
                                if let seekFraction {
                                    onSeek(seekFraction * duration)
                                }
                                seekFraction = nil
                            }
                    )
                }
                .frame(height: 16)
                Text(verbatim: "−\(Duration.seconds(max(duration - displayedElapsed, 0)).formatted(.time(pattern: .minuteSecond)))")
            }
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.primary.opacity(isHighlighted ? 0.85 : 0.55))
            .animation(.easeOut(duration: 0.15), value: isHighlighted)
            .opacity(duration > 0 ? 1 : 0)
        }
    }
}

private struct LockScreenControl: View {
    enum Glyph {
        case previous
        case next
        case playPause(isPlaying: Bool)
    }

    /// Glyph heights measured against the system Now Playing live activity on the lock
    /// screen, which draws the same packages: its pause bars stand about 26.5 pt tall.
    private static let skipGlyphHeight: CGFloat = 15.5
    private static let playGlyphHeight: CGFloat = 27.4

    let glyph: Glyph
    let accessibilityTitle: LocalizedStringResource
    let isEnabled: Bool
    let action: () -> Void

    /// Counts presses so the skip glyph slides its arrows along on each one.
    @State private var presses = 0

    var body: some View {
        Button {
            presses += 1
            action()
        } label: {
            glyphView
                .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(LockScreenControlStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityLabel(accessibilityTitle)
    }

    @ViewBuilder
    private var glyphView: some View {
        switch glyph {
        case .previous:
            LockScreenTransportGlyph(kind: .skipBackward(presses: presses), glyphHeight: Self.skipGlyphHeight, fallbackFontSize: 20)
        case .next:
            LockScreenTransportGlyph(kind: .skipForward(presses: presses), glyphHeight: Self.skipGlyphHeight, fallbackFontSize: 20)
        case .playPause(let isPlaying):
            LockScreenTransportGlyph(kind: .playPause(isPlaying: isPlaying), glyphHeight: Self.playGlyphHeight, fallbackFontSize: 33)
        }
    }
}

/// A faint disc behind the control while it is pressed, like the live activity; the
/// glyph itself neither shrinks nor dims.
private struct LockScreenControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background {
                Circle()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: 46, height: 46)
                    .opacity(configuration.isPressed ? 1 : 0)
                    .animation(
                        configuration.isPressed ? .easeOut(duration: 0.08) : .easeOut(duration: 0.25),
                        value: configuration.isPressed
                    )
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
    /// while keeping the same refracting rim.
    init(content: NSView, size: CGSize, cornerRadius: CGFloat, regularUnderlay: CGFloat = 0) {
        super.init(frame: NSRect(origin: .zero, size: size))
        if regularUnderlay > 0 {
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
            .overlay(shape.strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
    }
}
