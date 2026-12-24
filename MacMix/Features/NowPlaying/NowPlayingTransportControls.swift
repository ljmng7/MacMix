//
//  NowPlayingTransportControls.swift
//  MacMix
//

import AppKit
import SwiftUI

/// A transport button drawn like the system Now Playing live activity's: the system's
/// own animated glyph, with a faint disc behind it while pressed. Shared by the lock
/// screen card and the Now Playing panel.
struct NowPlayingTransportButton: View {
    enum Glyph {
        case previous
        case next
        case playPause(isPlaying: Bool)
    }

    struct Metrics {
        let skipGlyphHeight: CGFloat
        let playGlyphHeight: CGFloat
        let skipFallbackFontSize: CGFloat
        let playFallbackFontSize: CGFloat
        let height: CGFloat
        let pressDiscDiameter: CGFloat
        /// The glyph's opacity at rest; it reaches full strength while pressed.
        let restingOpacity: Double

        /// Glyph heights measured against the system Now Playing live activity on the
        /// lock screen, which draws the same packages: its pause bars stand about 26.5 pt
        /// tall. The glyph keeps full strength.
        static let lockScreen = Metrics(
            skipGlyphHeight: 15.5, playGlyphHeight: 27.4,
            skipFallbackFontSize: 20, playFallbackFontSize: 33,
            height: 40, pressDiscDiameter: 46, restingOpacity: 1
        )

        /// The skips keep the panel's earlier title 2 size, and play is scaled against them
        /// as on the lock screen; the glyphs rest at secondary label strength and brighten
        /// while pressed.
        static let panel = Metrics(
            skipGlyphHeight: 13, playGlyphHeight: 13 * 27.4 / 15.5,
            skipFallbackFontSize: 17, playFallbackFontSize: 28,
            height: 28, pressDiscDiameter: 32, restingOpacity: 0.55
        )
    }

    let glyph: Glyph
    let accessibilityTitle: LocalizedStringResource
    let isEnabled: Bool
    var metrics: Metrics = .lockScreen
    var width: CGFloat? = nil
    var isExternallyPressed: Bool = false
    var externalPressCount: Int = 0
    let action: () -> Void

    /// Counts presses so the skip glyph slides its arrows along on each one.
    @State private var presses = 0

    var body: some View {
        Button {
            presses += 1
            action()
        } label: {
            glyphView
                .frame(minWidth: width, maxWidth: width ?? .infinity, minHeight: metrics.height, maxHeight: metrics.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(NowPlayingTransportButtonStyle(metrics: metrics, isExternallyPressed: isExternallyPressed))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityLabel(accessibilityTitle)
    }

    @ViewBuilder
    private var glyphView: some View {
        switch glyph {
        case .previous:
            LockScreenTransportGlyph(
                kind: .skipBackward(presses: presses + externalPressCount),
                glyphHeight: metrics.skipGlyphHeight,
                fallbackFontSize: metrics.skipFallbackFontSize
            )
        case .next:
            LockScreenTransportGlyph(
                kind: .skipForward(presses: presses + externalPressCount),
                glyphHeight: metrics.skipGlyphHeight,
                fallbackFontSize: metrics.skipFallbackFontSize
            )
        case .playPause(let isPlaying):
            LockScreenTransportGlyph(
                kind: .playPause(isPlaying: isPlaying),
                glyphHeight: metrics.playGlyphHeight,
                fallbackFontSize: metrics.playFallbackFontSize
            )
        }
    }
}

/// A faint disc behind the control while it is pressed, like the live activity; the
/// glyph never shrinks, and a dimmed glyph brightens to full strength.
private struct NowPlayingTransportButtonStyle: ButtonStyle {
    let metrics: NowPlayingTransportButton.Metrics
    let isExternallyPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed || isExternallyPressed
        let animation: Animation = isPressed ? .easeOut(duration: 0.08) : .easeOut(duration: 0.25)
        configuration.label
            .foregroundStyle(.primary)
            .opacity(isPressed ? 1 : metrics.restingOpacity)
            .animation(animation, value: isPressed)
            .background {
                Circle()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: metrics.pressDiscDiameter, height: metrics.pressDiscDiameter)
                    .opacity(isPressed ? 1 : 0)
                    .animation(animation, value: isPressed)
            }
    }
}

/// Wakes a Now Playing progress bar only when its fill crosses a physical pixel
/// or either time label crosses a rounding boundary, matching continuous updates
/// without re-evaluating SwiftUI on every display frame.
struct NowPlayingProgressSchedule: TimelineSchedule, Equatable {
    private static let boundaryEpsilon: TimeInterval = 0.002
    private static let minimumStep: TimeInterval = 1.0 / 60.0

    let baseElapsed: TimeInterval
    let anchorTimestamp: Date?
    let duration: TimeInterval
    let playbackRate: Double
    let trackWidth: CGFloat
    let displayScale: CGFloat
    let isPaused: Bool

    init(
        session: NowPlayingSessionState,
        trackWidth: CGFloat,
        displayScale: CGFloat,
        isPaused: Bool
    ) {
        let duration = max(session.duration ?? 0, 0)
        self.duration = duration
        self.baseElapsed = min(max(0, session.elapsedTime ?? 0), duration)
        self.anchorTimestamp = session.timestamp
        self.playbackRate = session.playbackRate
        self.trackWidth = trackWidth
        self.displayScale = displayScale
        self.isPaused = isPaused
            || !session.isPlaying
            || !(session.playbackRate > 0 && session.playbackRate.isFinite)
            || session.timestamp == nil
            || !(duration > 0 && duration.isFinite)
    }

    func entries(from startDate: Date, mode: Mode) -> Entries {
        Entries(schedule: self, startDate: startDate, mode: mode)
    }

    struct Entries: Sequence, IteratorProtocol {
        let schedule: NowPlayingProgressSchedule
        let mode: Mode
        private var nextDate: Date?

        init(schedule: NowPlayingProgressSchedule, startDate: Date, mode: Mode) {
            self.schedule = schedule
            self.mode = mode
            self.nextDate = startDate
        }

        mutating func next() -> Date? {
            guard let current = nextDate else { return nil }
            nextDate = schedule.nextUpdate(after: current, mode: mode)
            return current
        }
    }

    func nextUpdate(after date: Date, mode: Mode) -> Date? {
        guard !isPaused,
              let anchorTimestamp,
              playbackRate > 0, playbackRate.isFinite,
              duration > 0, duration.isFinite else {
            return nil
        }
        let referenceDate = max(date, anchorTimestamp)
        let elapsed = min(
            max(0, baseElapsed + referenceDate.timeIntervalSince(anchorTimestamp) * playbackRate),
            duration
        )
        guard elapsed.isFinite, elapsed < duration else { return nil }

        // `Duration.FormatStyle.time(pattern: .minuteSecond)` rounds to the
        // nearest second, flipping at half-second boundaries.
        let nextElapsedLabel = floor(elapsed + 0.5) + 0.5
        let remaining = duration - elapsed
        let nextRemainingLabel = ceil(remaining - 0.5) - 0.5
        var nextElapsed = min(nextElapsedLabel, duration - nextRemainingLabel)

        // SwiftUI snaps `Rectangle().frame(width:)` to the nearest physical pixel.
        if mode == .normal,
           trackWidth > 0, trackWidth.isFinite,
           displayScale > 0, displayScale.isFinite {
            let trackPixels = trackWidth * displayScale
            let currentPixels = elapsed / duration * trackPixels
            let nextBarElapsed = (floor(currentPixels + 0.5) + 0.5) / trackPixels * duration
            nextElapsed = min(nextElapsed, nextBarElapsed)
        }

        nextElapsed = min(nextElapsed, duration)
        let rawDelta = (nextElapsed - elapsed) / playbackRate
        guard rawDelta.isFinite, rawDelta >= 0 else { return nil }
        return referenceDate.addingTimeInterval(max(rawDelta + Self.boundaryEpsilon, Self.minimumStep))
    }
}

/// A thumbless scrubber track drawn like the one in the system Now Playing live activity:
/// a fixed-height track whose fill is clipped to the track's shape, grey at rest and
/// brighter while hovered or dragged. SwiftUI's thumbless `Slider` is thinner and keeps
/// its inactive colours in a window that never becomes key. Shared by the progress bars
/// and the lock screen volume slider.
///
/// `onScrub` gets the fraction under the pointer while dragging; `onEnd` follows the drag.
struct NowPlayingScrubTrack: View {
    /// Each value is given at rest and while hovered or dragged.
    struct Style {
        let restingHeight: CGFloat
        let activeHeight: CGFloat
        let restingTrack: Color
        let activeTrack: Color
        let restingFill: Color
        let activeFill: Color

        /// The live activity's 9 pt track in the label colours, which follow the card's
        /// appearance: the fill brightens a step while hovered or dragged.
        static let lockScreen = Style(
            restingHeight: 9, activeHeight: 9,
            restingTrack: Color(nsColor: .tertiaryLabelColor), activeTrack: Color(nsColor: .tertiaryLabelColor),
            restingFill: Color(nsColor: .secondaryLabelColor), activeFill: Color(nsColor: .labelColor)
        )
        /// At rest as thin as the panel's system sliders, in the label colours; under the
        /// pointer it swells to the lock screen's track and darkens a step.
        static let panel = Style(
            restingHeight: 6, activeHeight: 9,
            restingTrack: Color(nsColor: .quaternaryLabelColor), activeTrack: Color(nsColor: .tertiaryLabelColor),
            restingFill: Color(nsColor: .secondaryLabelColor), activeFill: Color(nsColor: .labelColor)
        )
    }

    let fraction: Double
    let isEnabled: Bool
    var style: Style = .lockScreen
    var onHoverChange: ((Bool) -> Void)? = nil
    let onScrub: (Double) -> Void
    let onEnd: () -> Void

    @State private var isHovering = false
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geometry in
            let isBright = isEnabled && (isHovering || isDragging)
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(isBright ? style.activeTrack : style.restingTrack)
                Rectangle()
                    .fill(isBright ? style.activeFill : style.restingFill)
                    .frame(width: geometry.size.width * min(max(fraction, 0), 1))
            }
            // Grows about its centre, so nothing around the track moves.
            .frame(height: isBright ? style.activeHeight : style.restingHeight)
            .clipShape(Capsule())
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovering = hovering
                onHoverChange?(hovering)
            }
            .animation(.smooth(duration: 0.25), value: isBright)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard isEnabled, geometry.size.width > 0 else { return }
                        isDragging = true
                        onScrub(min(max(value.location.x / geometry.size.width, 0), 1))
                    }
                    .onEnded { _ in
                        guard isDragging else { return }
                        isDragging = false
                        onEnd()
                    }
            )
        }
    }
}
