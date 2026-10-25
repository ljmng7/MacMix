//
//  LockScreenNowPlayingCard.swift
//  MacMix
//

import AppKit
import SwiftUI

/// The Now Playing card shown on the lock screen, laid out like the iOS lock screen player.
struct LockScreenNowPlayingCard: View {
    static let size = CGSize(width: 420, height: 176)
    static let cornerRadius: CGFloat = 28

    let model: NowPlayingModel

    var body: some View {
        Group {
            if let session = model.lockScreenSession {
                LockScreenNowPlayingContent(model: model, session: session)
            } else {
                Color.clear
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            ZStack {
                LockScreenCardMaterial()
                Color.black.opacity(0.18)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 1)
        }
        .environment(\.colorScheme, .dark)
    }
}

extension NowPlayingModel {
    /// Prefers a playing session, like the system lock screen does.
    var lockScreenSession: NowPlayingSessionState? {
        sessions.first(where: \.isPlaying) ?? sessions.first
    }
}

private struct LockScreenNowPlayingContent: View {
    let model: NowPlayingModel
    let session: NowPlayingSessionState

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                LockScreenArtwork(artwork: session.artwork, applicationIcon: session.applicationIcon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                    if !session.artist.isEmpty {
                        Text(session.artist)
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            LockScreenProgress(session: session) { position in
                model.seek(to: position, for: session)
            }

            HStack(spacing: 0) {
                LockScreenControl(symbolName: "backward.fill", accessibilityTitle: "Previous", isEnabled: session.isControllable) {
                    model.playPrevious(for: session)
                }
                LockScreenControl(
                    symbolName: session.isPlaying ? "pause.fill" : "play.fill",
                    accessibilityTitle: session.isPlaying ? "Pause" : "Play",
                    isEnabled: session.isControllable,
                    fontSize: 30
                ) {
                    model.togglePlayback(for: session)
                }
                LockScreenControl(symbolName: "forward.fill", accessibilityTitle: "Next", isEnabled: session.isControllable) {
                    model.playNext(for: session)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
    }
}

private struct LockScreenArtwork: View {
    let artwork: NSImage?
    let applicationIcon: NSImage?

    var body: some View {
        Group {
            if let image = artwork ?? applicationIcon {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.white.opacity(0.1))
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct LockScreenProgress: View {
    @State private var seekFraction: Double?

    let session: NowPlayingSessionState
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !session.isPlaying || seekFraction != nil)) { context in
            let duration = max(session.duration ?? 0, 0)
            let elapsed = min(session.elapsedTime(at: context.date), duration)
            let fraction = seekFraction ?? (duration > 0 ? elapsed / duration : 0)
            let displayedElapsed = fraction * duration

            HStack(spacing: 10) {
                Text(Duration.seconds(displayedElapsed), format: .time(pattern: .minuteSecond))
                    .frame(minWidth: 36, alignment: .leading)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.22))
                        Capsule()
                            .fill(.white.opacity(seekFraction == nil ? 0.62 : 0.9))
                            .frame(width: geometry.size.width * fraction)
                    }
                    .frame(height: seekFraction == nil ? 6 : 10)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard session.isControllable, duration > 0 else { return }
                                seekFraction = min(max(value.location.x / geometry.size.width, 0), 1)
                            }
                            .onEnded { _ in
                                if let seekFraction {
                                    onSeek(seekFraction * duration)
                                }
                                seekFraction = nil
                            }
                    )
                    .animation(.easeOut(duration: 0.15), value: seekFraction == nil)
                }
                .frame(height: 16)
                Text(verbatim: "−\(Duration.seconds(max(duration - displayedElapsed, 0)).formatted(.time(pattern: .minuteSecond)))")
                    .frame(minWidth: 36, alignment: .trailing)
            }
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }
}

private struct LockScreenControl: View {
    let symbolName: String
    let accessibilityTitle: LocalizedStringResource
    let isEnabled: Bool
    var fontSize: CGFloat = 24
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: fontSize, weight: .medium))
                .contentTransition(.symbolEffect(.replace.downUp))
                .frame(maxWidth: .infinity, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(LockScreenControlStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityLabel(accessibilityTitle)
    }
}

private struct LockScreenControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white.opacity(configuration.isPressed ? 0.55 : 0.95))
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct LockScreenCardMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
