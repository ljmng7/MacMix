//
//  LockScreenOutputPicker.swift
//  MacMix
//

import AppKit
import CoreAudio
import Observation
import SwiftUI

/// What the lock screen card shows, shared by the SwiftUI content and the controller that
/// resizes the card's window and glass to match.
@MainActor
@Observable
final class LockScreenCardState {
    var showsOutputs = false
    /// The glass card's text and glyphs: light on a dark wallpaper, dark on a light one.
    var glassContentScheme: ColorScheme = .dark
    /// Bumped by each touch in the output list, so the list stays open while in use.
    private(set) var interactionCount = 0

    func noteInteraction() {
        interactionCount &+= 1
    }
}

/// Sizes of the output list, after the iOS lock screen: narrower than the player and as
/// tall as its rows, growing up from the player's bottom edge.
enum LockScreenOutputMetrics {
    static let width: CGFloat = 284
    static let padding: CGFloat = 14
    static let headerHeight: CGFloat = 50
    static let headerSpacing: CGFloat = 12
    static let rowHeight: CGFloat = 42
    static let rowSpacing: CGFloat = 7
    /// More rows than this scroll inside the card.
    static let maximumVisibleRows = 5

    static func size(rowCount: Int) -> CGSize {
        let rows = CGFloat(min(max(rowCount, 1), maximumVisibleRows))
        return CGSize(
            width: width,
            height: padding * 2 + headerHeight + headerSpacing + rows * rowHeight + (rows - 1) * rowSpacing
        )
    }

    static var maximumSize: CGSize {
        size(rowCount: maximumVisibleRows)
    }
}

extension OutputAudioState {
    /// The outputs the lock screen can switch to, in the panel's order. Nearby headphones
    /// and unconnected AirPlay receivers need the system picker, which cannot show above
    /// the lock screen.
    var lockScreenOutputs: [AudioDevice] {
        panelRows.compactMap { row in
            if case let .device(device) = row {
                return device
            }
            return nil
        }
    }
}

extension AudioModel {
    /// The visible outputs the lock screen can switch to, in the panel's
    /// pinned-first order and excluding hidden devices.
    var lockScreenOutputs: [AudioDevice] {
        panelOrganization
            .orderedVisibleOutputs(outputState.panelRows, key: \.orderKey)
            .compactMap { row in
                if case let .device(device) = row {
                    return device
                }
                return nil
            }
    }
}

/// The current output's glyph at the end of the transport row; it opens the output list.
struct LockScreenOutputButton: View {
    let device: AudioDevice
    let action: () -> Void

    private var symbolName: String {
        // Like the iOS player on the phone's own speaker, the built-in output shows AirPlay.
        if device.transportType == kAudioDeviceTransportTypeBuiltIn {
            return "airplay.audio"
        }
        return AudioDeviceSFSymbols.deviceSymbol(preferredName: device.iconName)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Output"))
        .accessibilityValue(Text(verbatim: device.name))
    }
}

/// The output list that replaces the player when its output button is pressed: the track
/// on top, then one capsule per output. The current output's capsule doubles as its
/// volume slider, filled up to the volume, as on iOS.
struct LockScreenOutputPicker: View {
    private static let idleTimeout: Duration = .seconds(10)

    let outputs: [AudioDevice]
    let batteryByUID: [String: AudioDeviceBattery]
    let systemVolume: Double?
    let session: NowPlayingSessionState
    let state: LockScreenCardState
    let onSelectOutput: (AudioDevice) -> Void
    let onSetVolume: (Double) -> Void

    init(audioModel: AudioModel, session: NowPlayingSessionState, state: LockScreenCardState) {
        self.outputs = audioModel.lockScreenOutputs
        self.batteryByUID = audioModel.outputState.batteryByDeviceUID
        self.systemVolume = audioModel.outputState.systemVolume
        self.session = session
        self.state = state
        self.onSelectOutput = { audioModel.selectOutputDevice($0) }
        self.onSetVolume = { audioModel.setSystemOutputVolume($0) }
    }

    init(
        outputs: [AudioDevice],
        batteryByUID: [String: AudioDeviceBattery],
        systemVolume: Double?,
        session: NowPlayingSessionState,
        state: LockScreenCardState,
        onSelectOutput: @escaping (AudioDevice) -> Void,
        onSetVolume: @escaping (Double) -> Void
    ) {
        self.outputs = outputs
        self.batteryByUID = batteryByUID
        self.systemVolume = systemVolume
        self.session = session
        self.state = state
        self.onSelectOutput = onSelectOutput
        self.onSetVolume = onSetVolume
    }

    var body: some View {
        let metrics = LockScreenOutputMetrics.self

        VStack(spacing: metrics.headerSpacing) {
            header
                .frame(height: metrics.headerHeight)

            let rows = VStack(spacing: metrics.rowSpacing) {
                ForEach(outputs, id: \.selectionID) { device in
                    LockScreenOutputRow(
                        device: device,
                        battery: batteryByUID[device.uid],
                        volume: device.isCurrent ? (device.volume ?? systemVolume) : nil,
                        onSelect: {
                            state.noteInteraction()
                            onSelectOutput(device)
                        },
                        onVolumeChange: { volume in
                            state.noteInteraction()
                            onSetVolume(volume)
                        }
                    )
                }
            }
            if outputs.count > metrics.maximumVisibleRows {
                ScrollView(.vertical) {
                    rows
                }
                .scrollIndicators(.never)
            } else {
                rows
            }
        }
        .padding(metrics.padding)
        .frame(maxHeight: .infinity, alignment: .top)
        // The list closes on its own once left alone, as nothing else on the lock screen
        // can be clicked to close it.
        .task(id: state.interactionCount) {
            try? await Task.sleep(for: Self.idleTimeout)
            guard !Task.isCancelled else { return }
            state.showsOutputs = false
        }
    }

    /// Pressing the track goes back to the player. Laid out like the player's track row,
    /// with the scrolling title and the waveform, in the list's narrower width.
    private var header: some View {
        Button {
            state.showsOutputs = false
        } label: {
            HStack(spacing: 10) {
                LockScreenOutputArtwork(artwork: session.artwork, applicationIcon: session.applicationIcon)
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
                            NowPlayingMarqueeText(session.artist, font: .system(size: 13), scrolls: false)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct LockScreenOutputArtwork: View {
    private static let side: CGFloat = 46
    private static let cornerRadius: CGFloat = 9

    let artwork: NSImage?
    let applicationIcon: NSImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        Group {
            if let artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else if let applicationIcon {
                Image(nsImage: applicationIcon)
                    .resizable()
                    .interpolation(.high)
                    .padding(6)
                    .background(.quaternary)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(shape)
    }
}

private struct LockScreenOutputRow: View {
    /// The volume shown while dragging, ahead of the device catching up.
    @State private var dragVolume: Double?
    @State private var dragStartVolume: Double?

    let device: AudioDevice
    let battery: AudioDeviceBattery?
    /// The current output's volume; nil for the others, and for an output without one.
    let volume: Double?
    let onSelect: () -> Void
    let onVolumeChange: (Double) -> Void

    private var fillFraction: Double {
        guard device.isCurrent else { return 0 }
        return min(max(dragVolume ?? volume ?? 1, 0), 1)
    }

    var body: some View {
        let shape = Capsule()
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                // The current output's capsule is a volume slider in the player's
                // scrubber colours; the others are plain buttons.
                shape.fill(Color.primary.opacity(device.isCurrent ? 0.18 : 0.12))
                if device.isCurrent {
                    Rectangle()
                        .fill(Color.primary.opacity(dragVolume == nil ? 0.5 : 0.85))
                        .frame(width: geometry.size.width * fillFraction)
                        .animation(.easeOut(duration: 0.15), value: dragVolume == nil)
                }
                label
            }
            .clipShape(shape)
            .contentShape(shape)
            .gesture(gesture(width: geometry.size.width))
        }
        .frame(height: LockScreenOutputMetrics.rowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: device.name))
        .accessibilityAddTraits(device.isCurrent ? [.isSelected] : [.isButton])
        .accessibilityAction { if !device.isCurrent { onSelect() } }
    }

    private var label: some View {
        HStack(spacing: 10) {
            Group {
                if let systemIcon = device.systemIcon {
                    Image(nsImage: systemIcon)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: AudioDeviceSFSymbols.deviceSymbol(preferredName: device.iconName))
                        .font(.system(size: 15, weight: .medium))
                }
            }
            .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: device.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if let battery, battery.hasValue {
                    LockScreenBatteryLine(deviceSymbolName: device.iconName, battery: battery)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if device.isCurrent {
                LockScreenSelectionIndicator(
                    volume: dragVolume ?? volume,
                    isBuiltIn: device.transportType == kAudioDeviceTransportTypeBuiltIn
                )
            }
        }
        .foregroundStyle(.primary)
        .padding(.leading, 12)
        .padding(.trailing, 11)
    }

    /// A press on another output selects it; dragging along the current one moves its
    /// volume by the distance dragged, wherever the drag starts.
    private func gesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard device.isCurrent, let volume, width > 0 else { return }
                let start = dragStartVolume ?? volume
                dragStartVolume = start
                let next = min(max(start + value.translation.width / width, 0), 1)
                guard next != dragVolume else { return }
                dragVolume = next
                onVolumeChange(next)
            }
            .onEnded { value in
                defer {
                    dragVolume = nil
                    dragStartVolume = nil
                }
                if !device.isCurrent,
                   abs(value.translation.width) < 6,
                   abs(value.translation.height) < 6 {
                    onSelect()
                }
            }
    }
}

/// One small line under the name, as on iOS: the earbuds' (or the device's) level, then
/// the case's. Kept small enough that every row stays the same height.
private struct LockScreenBatteryLine: View {
    let deviceSymbolName: String
    let battery: AudioDeviceBattery

    var body: some View {
        HStack(spacing: 7) {
            if let level = battery.pairedLevel ?? battery.main {
                metric(symbol: AudioDeviceSFSymbols.batterySymbol(level: level), level: level)
            }
            if let caseLevel = battery.caseLevel {
                metric(
                    symbol: AudioDeviceSFSymbols.caseBatterySymbol(deviceSymbolName: deviceSymbolName, level: caseLevel),
                    level: caseLevel
                )
            }
        }
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .lineLimit(1)
    }

    private func metric(symbol: String, level: Int) -> some View {
        HStack(spacing: 3) {
            // A touch larger than the digits beside it.
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .imageScale(.small)
            Text(Double(level) / 100, format: .percent.precision(.fractionLength(0)))
        }
    }
}

/// The current output's checkmark. While its volume changes it crossfades into a
/// speaker showing the level, as on iOS, and back into the checkmark a moment after the
/// last change.
private struct LockScreenSelectionIndicator: View {
    let volume: Double?
    /// The built-in speakers get a plain checkmark, as the iOS list gives the phone's own
    /// speaker; other outputs get it in a filled circle.
    let isBuiltIn: Bool
    @State private var showsVolume = false

    var body: some View {
        ZStack {
            Image(systemName: isBuiltIn ? "checkmark" : "checkmark.circle.fill")
                .font(.system(size: 16, weight: isBuiltIn ? .semibold : .medium))
                .opacity(showsVolume ? 0 : 1)

            LockScreenTransportGlyph(
                kind: .volume(MediaVolumeLevel(volume: volume ?? 0)),
                glyphHeight: 14,
                fallbackFontSize: 16
            )
            .opacity(showsVolume ? 1 : 0)
        }
        .frame(width: 27, height: 22)
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.2), value: showsVolume)
        .onChange(of: volume) { oldValue, newValue in
            showsVolume = oldValue != nil && newValue != nil
        }
        .task(id: volume) {
            do {
                try await Task.sleep(for: .milliseconds(1200))
                showsVolume = false
            } catch {}
        }
    }
}
