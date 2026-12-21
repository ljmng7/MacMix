//
//  NowPlayingMarqueeText.swift
//  MacMix
//

import SwiftUI

/// One line of text that never truncates with an ellipsis: text that runs past the
/// trailing edge fades out there. A scrolling line that does not fit then scrolls like
/// the system Now Playing live activity's title: it waits, glides one full length plus a
/// gap so a second copy lands where the first began, and repeats. Shared by the lock
/// screen card and the Now Playing panel.
struct NowPlayingMarqueeText: View {
    /// Narrow, like the live activity's soft edge.
    static let fadeWidth: CGFloat = 6
    /// Measured from the live activity.
    static let gap: CGFloat = 27
    private static let pointsPerSecond: CGFloat = 30
    private static let pause: Duration = .milliseconds(2500)

    /// Brief ramps at both ends, as in the live activity, around a steady glide.
    private static let glideCurve = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.12, y: 0), endControlPoint: UnitPoint(x: 0.88, y: 1)
    )

    @State private var textWidth: CGFloat = 0
    @State private var isOverflowing = false
    /// When the current glide began; nil while the line rests at its start.
    @State private var glideStart: Date?

    let text: String
    let font: Font
    let scrolls: Bool
    let isExplicit: Bool
    let isActive: Bool
    let keepsFadeMask: Bool

    init(_ text: String, font: Font, scrolls: Bool, isExplicit: Bool = false, isActive: Bool = true,
         keepsFadeMask: Bool = false) {
        self.text = text
        self.font = font
        self.scrolls = scrolls
        self.isExplicit = isExplicit
        self.isActive = isActive
        self.keepsFadeMask = keepsFadeMask
    }

    private var isScrolling: Bool {
        scrolls && isActive && isOverflowing
    }

    /// The travel depends only on the text, so the line keeps gliding while the space
    /// around it changes, as when the Now Playing card expands or collapses.
    private var scrollKey: [CGFloat] {
        [isScrolling ? 1 : 0, textWidth, isExplicit ? 1 : 0]
    }

    private var distance: CGFloat { textWidth + Self.gap }
    private var glideDuration: Double { Double(distance / Self.pointsPerSecond) }

    var body: some View {
        Group {
            if scrolls {
                // The offset is worked out from the clock rather than animated, so restarting
                // never leaves an earlier glide running on top of the new one.
                TimelineView(.animation(paused: glideStart == nil || !isActive)) { context in
                    NowPlayingMarqueeTrack(
                        offset: offset(at: context.date),
                        text: text,
                        font: font,
                        isExplicit: isExplicit,
                        showsSecondCopy: isScrolling,
                        // Keep the same text view as expansion crosses the overflow threshold.
                        showsFadeMask: keepsFadeMask || isOverflowing,
                        textWidth: textWidth,
                        onTextWidth: { textWidth = $0 },
                        onOverflow: { isOverflowing = $0 }
                    )
                }
                .task(id: scrollKey) {
                    await scroll()
                }
            } else {
                NowPlayingMarqueeTrack(
                    offset: 0,
                    text: text,
                    font: font,
                    isExplicit: isExplicit,
                    showsSecondCopy: false,
                    measuresWidth: !keepsFadeMask,
                    showsFadeMask: keepsFadeMask || isOverflowing,
                    textWidth: textWidth,
                    onTextWidth: { textWidth = $0 },
                    onOverflow: { isOverflowing = $0 }
                )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
    }

    private func offset(at date: Date) -> CGFloat {
        guard isScrolling, let glideStart else { return 0 }
        let progress = min(max(date.timeIntervalSince(glideStart) / glideDuration, 0), 1)
        return -distance * Self.glideCurve.value(at: progress)
    }

    private func scroll() async {
        glideStart = nil
        guard isScrolling else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            glideStart = Date()
            try? await Task.sleep(for: .seconds(glideDuration))
            guard !Task.isCancelled else { return }
            // The second copy now sits where the first began, so the jump back is invisible.
            glideStart = nil
        }
    }
}

/// The moving part of `NowPlayingMarqueeText`, redrawn on every frame of a glide so the
/// leading fade can follow the scroll: it grows over the first `fadeWidth` of travel and
/// shrinks over the last, while only the gap between the copies passes under it. At
/// rest the text's first letter is never faded.
private struct NowPlayingMarqueeTrack: View {
    var offset: CGFloat
    let text: String
    let font: Font
    let isExplicit: Bool
    let showsSecondCopy: Bool
    var measuresWidth = true
    let showsFadeMask: Bool
    let textWidth: CGFloat
    let onTextWidth: (CGFloat) -> Void
    let onOverflow: (Bool) -> Void

    private var leadingFadeWidth: CGFloat {
        guard showsSecondCopy else { return 0 }
        let distance = textWidth + NowPlayingMarqueeText.gap
        let travelled = -offset
        let progress = min(travelled, distance - travelled) / NowPlayingMarqueeText.fadeWidth
        return NowPlayingMarqueeText.fadeWidth * min(max(progress, 0), 1)
    }

    var body: some View {
        let line = Text(verbatim: " ")
            .font(font)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        let base = Group {
            if measuresWidth {
                line
                    .onGeometryChange(for: Bool.self) { [textWidth] geometry in
                        textWidth > geometry.size.width + 0.5
                    } action: { onOverflow($0) }
                    .overlay(alignment: .leading) {
                        HStack(spacing: NowPlayingMarqueeText.gap) {
                            label.onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                                onTextWidth($0)
                            }
                            if showsSecondCopy { label }
                        }
                        .offset(x: offset)
                    }
            } else {
                // A fixed mask and no scrolling need neither width measurement.
                line.overlay(alignment: .leading) { label }
            }
        }
        if showsFadeMask {
            base.mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing)
                        .frame(width: leadingFadeWidth)
                    Rectangle()
                        .fill(.white)
                    LinearGradient(colors: [.white, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: NowPlayingMarqueeText.fadeWidth)
                }
            }
        } else {
            base
        }
    }

    /// The explicit badge follows the title and scrolls with it, as in the live activity.
    private var label: some View {
        HStack(spacing: 4) {
            Text(verbatim: text)
                .font(font)
                .lineLimit(1)
            if isExplicit {
                Image(systemName: "e.square.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.primary.opacity(0.75))
                    .accessibilityHidden(true)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}
