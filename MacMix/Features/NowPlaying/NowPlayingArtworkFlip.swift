//
//  NowPlayingArtworkFlip.swift
//  MacMix
//

import AppKit
import SwiftUI

/// Flips the artwork about its vertical axis when the track changes, like the system Now
/// Playing live activity: the old cover narrows almost in place to an edge, then the new
/// one widens back in, blurred at first. Going forward the trailing edge turns away;
/// going back the leading edge does. Shared by the lock screen card and the Now Playing
/// panel.
///
/// A track change usually arrives as new metadata without artwork, followed by the
/// artwork moments later. The old cover stays up until the new one arrives, so a change
/// flips once; only artwork that stays missing flips to the placeholder.
///
/// `content` draws the cover being shown, blurred by the given radius; anything drawn
/// outside it, such as the panel's application badge, stays still.
struct NowPlayingArtworkFlip<Content: View>: View {
    private static var missingArtworkDelay: Duration { .seconds(1) }
    /// Damping ratio 0.58 at 8.5 rad/s.
    private static var settleSpring: Spring { Spring(mass: 1, stiffness: 72.25, damping: 9.86) }
    /// Shallow, as in the live activity: the cover barely turns into a trapezoid.
    private static var perspective: CGFloat { 0.2 }

    @State private var shownArtwork: NSImage?
    @State private var targetArtwork: NSImage?
    @State private var flipGeneration = 0
    @State private var angle: Double = 0
    @State private var blurRadius: CGFloat = 0

    let artwork: NSImage?
    let direction: NowPlayingFlipDirection
    let content: (NSImage?, CGFloat) -> Content

    init(
        artwork: NSImage?,
        direction: NowPlayingFlipDirection,
        @ViewBuilder content: @escaping (_ artwork: NSImage?, _ blurRadius: CGFloat) -> Content
    ) {
        self.artwork = artwork
        self.direction = direction
        self.content = content
        _shownArtwork = State(initialValue: artwork)
        _targetArtwork = State(initialValue: artwork)
    }

    var body: some View {
        content(shownArtwork, blurRadius)
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: Self.perspective)
            .onAppear {
                // The initial state is taken when the view is first made, which can be
                // before it appears: a session that starts without artwork and gets it
                // moments later shows up already holding it, and onChange never fires.
                guard flipGeneration == 0, shownArtwork == nil, let artwork else { return }
                shownArtwork = artwork
                targetArtwork = artwork
            }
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
        let edgeOn: Double = direction == .forward ? 90 : -90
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

enum NowPlayingFlipDirection {
    case forward
    case backward
}

/// Tells a track change after Previous from one after Next or a track ending, so the
/// artwork flips the right way.
struct NowPlayingFlipDirectionTracker {
    /// How long after pressing Previous a track change still counts as going back.
    private static let previousWindow: TimeInterval = 3

    private var previousPressedAt: Date?

    var direction: NowPlayingFlipDirection {
        guard let previousPressedAt,
              Date().timeIntervalSince(previousPressedAt) < Self.previousWindow else {
            return .forward
        }
        return .backward
    }

    mutating func notePrevious() {
        previousPressedAt = Date()
    }

    mutating func noteNext() {
        previousPressedAt = nil
    }
}
