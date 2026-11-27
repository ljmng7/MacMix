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

    @State private var textWidth: CGFloat = 0
    @State private var availableWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    let text: String
    let font: Font
    let scrolls: Bool
    let isExplicit: Bool

    init(_ text: String, font: Font, scrolls: Bool, isExplicit: Bool = false) {
        self.text = text
        self.font = font
        self.scrolls = scrolls
        self.isExplicit = isExplicit
    }

    private var isScrolling: Bool {
        scrolls && textWidth > availableWidth + 0.5
    }

    private var scrollKey: [CGFloat] {
        [isScrolling ? 1 : 0, textWidth, availableWidth, isExplicit ? 1 : 0]
    }

    var body: some View {
        NowPlayingMarqueeTrack(
            offset: offset,
            text: text,
            font: font,
            isExplicit: isExplicit,
            showsSecondCopy: isScrolling,
            onTextWidth: { textWidth = $0 },
            onAvailableWidth: { availableWidth = $0 }
        )
        .task(id: scrollKey) {
            await scroll()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
    }

    private func scroll() async {
        withTransaction(Transaction(animation: nil)) {
            offset = 0
        }
        guard isScrolling else { return }
        let distance = textWidth + Self.gap
        let duration = Double(distance / Self.pointsPerSecond)
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            // Brief ramps at both ends, as in the live activity, around a steady glide.
            withAnimation(.timingCurve(0.12, 0, 0.88, 1, duration: duration)) {
                offset = -distance
            }
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            // The second copy now sits where the first began, so the jump back is invisible.
            withTransaction(Transaction(animation: nil)) {
                offset = 0
            }
        }
    }
}

/// The moving part of `NowPlayingMarqueeText`, redrawn on every animation frame so the
/// leading fade can follow the scroll: it grows over the first `fadeWidth` of travel and
/// shrinks over the last, while only the gap between the copies passes under it. At
/// rest the text's first letter is never faded.
private struct NowPlayingMarqueeTrack: View, Animatable {
    var offset: CGFloat
    let text: String
    let font: Font
    let isExplicit: Bool
    let showsSecondCopy: Bool
    let onTextWidth: (CGFloat) -> Void
    let onAvailableWidth: (CGFloat) -> Void

    @State private var textWidth: CGFloat = 0

    var animatableData: CGFloat {
        get { offset }
        set { offset = newValue }
    }

    private var leadingFadeWidth: CGFloat {
        guard showsSecondCopy else { return 0 }
        let distance = textWidth + NowPlayingMarqueeText.gap
        let travelled = -offset
        let progress = min(travelled, distance - travelled) / NowPlayingMarqueeText.fadeWidth
        return NowPlayingMarqueeText.fadeWidth * min(max(progress, 0), 1)
    }

    var body: some View {
        Text(verbatim: " ")
            .font(font)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { onAvailableWidth($0) }
            .overlay(alignment: .leading) {
                HStack(spacing: NowPlayingMarqueeText.gap) {
                    label
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                            textWidth = width
                            onTextWidth(width)
                        }
                    if showsSecondCopy {
                        label
                    }
                }
                .offset(x: offset)
            }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing)
                        .frame(width: leadingFadeWidth)
                    Rectangle()
                        .fill(.white)
                    LinearGradient(colors: [.white, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: NowPlayingMarqueeText.fadeWidth)
                }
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
