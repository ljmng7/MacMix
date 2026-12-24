//
//  NowPlayingView.swift
//  MacMix
//

import AppKit
import SwiftUI

struct NowPlayingSection: View {
    let model: NowPlayingModel
    var topContentInset: CGFloat? = nil
    @State private var expandedSessionID: NowPlayingSessionState.ID?

    var body: some View {
        // One clock for every row, so one closing while another opens keeps
        // the rows below still.
        PanelExpansionGroup(
            expanded: expandedSessionID,
            heightChange: NowPlayingRowLayout.height(isExpanded: true, topContentInset: topContentInset)
                - NowPlayingRowLayout.height(isExpanded: false, topContentInset: topContentInset)
        ) {
            rows
        }
        .onAppear {
            model.refresh()
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(model.sessions) { session in
                NowPlayingRow(
                    session: session,
                    isExpanded: expandedSessionID == session.id,
                    isPanelVisible: model.isPanelVisible,
                    topContentInset: session.id == model.sessions.first?.id ? topContentInset : nil,
                    onToggleExpanded: {
                        DiagnosticLog.shared.record("interface", "now_playing_expansion", fields: [
                            "expanded": String(expandedSessionID != session.id)])
                        toggleExpansion(of: session.id)
                    },
                    onOpenApplication: {
                        model.openApplication(for: session)
                    },
                    onPrevious: {
                        model.playPrevious(for: session)
                    },
                    onTogglePlayback: {
                        model.togglePlayback(for: session)
                    },
                    onNext: {
                        model.playNext(for: session)
                    },
                    onSeek: { position in
                        model.seek(to: position, for: session)
                    }
                )

                if session.id != model.sessions.last?.id {
                    Divider()
                }
            }

            Divider()
        }
    }

    private func toggleExpansion(of id: NowPlayingSessionState.ID) {
        // The panel's shared expansion curve; each row's height follows it
        // frame by frame in `PanelHeightMorph`, all on the group's one clock.
        withAnimation(PanelExpansionTiming.animation) {
            expandedSessionID = expandedSessionID == id ? nil : id
        }
    }
}

struct NowPlayingRow: View {
    static var expansionHeight: CGFloat {
        NowPlayingRowLayout.height(isExpanded: true, topContentInset: nil)
            - NowPlayingRowLayout.height(isExpanded: false, topContentInset: nil)
    }

    let session: NowPlayingSessionState
    let isExpanded: Bool
    let isPanelVisible: Bool
    let topContentInset: CGFloat?
    let onToggleExpanded: () -> Void
    let onOpenApplication: () -> Void
    let onPrevious: () -> Void
    let onTogglePlayback: () -> Void
    let onNext: () -> Void
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        NowPlayingRowContent(
            session: session,
            isExpanded: isExpanded,
            isPanelVisible: isPanelVisible,
            topContentInset: topContentInset,
            onToggleExpanded: onToggleExpanded,
            onOpenApplication: onOpenApplication,
            onPrevious: onPrevious,
            onTogglePlayback: onTogglePlayback,
            onNext: onNext,
            onSeek: onSeek
        )
        .background {
            Button(action: onToggleExpanded) {
                Color.clear
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show or hide Now Playing details")
        }
    }
}

private struct NowPlayingRowContent: View {
    private static let artworkContainerSize: CGFloat = 38
    private static let expandedArtworkContainerSize: CGFloat = 116

    let session: NowPlayingSessionState
    let isExpanded: Bool
    let isPanelVisible: Bool
    let topContentInset: CGFloat?
    let onToggleExpanded: () -> Void
    let onOpenApplication: () -> Void
    let onPrevious: () -> Void
    let onTogglePlayback: () -> Void
    let onNext: () -> Void
    let onSeek: (TimeInterval) -> Void

    @State private var flipDirection = NowPlayingFlipDirectionTracker()

    var body: some View {
        PanelHeightMorph(
            key: session.id,
            collapsedHeight: NowPlayingRowLayout.height(isExpanded: false, topContentInset: topContentInset),
            expandedHeight: NowPlayingRowLayout.height(isExpanded: true, topContentInset: topContentInset)
        ) {
            NowPlayingRowLayout(isExpanded: isExpanded, topContentInset: topContentInset) {
                NowPlayingArtworkButton(
                    artwork: session.artwork,
                    applicationIcon: session.applicationIcon,
                    applicationName: session.applicationName,
                    size: isExpanded
                        ? Self.expandedArtworkContainerSize
                        : Self.artworkContainerSize,
                    isExpanded: isExpanded,
                    flipDirection: flipDirection.direction,
                    action: onOpenApplication
                )

                NowPlayingExpansionButton(
                    title: session.title,
                    subtitle: session.subtitle,
                    isExplicit: session.isExplicit,
                    showsSoundwave: isExpanded,
                    isActive: isPanelVisible,
                    action: onToggleExpanded
                )

                NowPlayingTransportButton(
                    glyph: .previous,
                    accessibilityTitle: "Previous",
                    isEnabled: session.isControllable,
                    metrics: .panel,
                    width: NowPlayingRowLayout.controlWidth
                ) {
                    flipDirection.notePrevious()
                    onPrevious()
                }
                .opacity(isExpanded ? 1 : 0)
                .allowsHitTesting(isExpanded)
                .accessibilityHidden(!isExpanded)

                NowPlayingTransportButton(
                    glyph: .playPause(isPlaying: session.isPlaying),
                    accessibilityTitle: session.isPlaying ? "Pause" : "Play",
                    isEnabled: session.isControllable,
                    metrics: .panel,
                    width: NowPlayingRowLayout.controlWidth,
                    action: onTogglePlayback
                )

                NowPlayingTransportButton(
                    glyph: .next,
                    accessibilityTitle: "Next",
                    isEnabled: session.isControllable,
                    metrics: .panel,
                    width: NowPlayingRowLayout.controlWidth
                ) {
                    flipDirection.noteNext()
                    onNext()
                }

                // Retain the slider through the transition. Its internal updates must
                // not inherit expansion animation; animate only its fade.
                NowPlayingProgress(session: session, isActive: isExpanded && isPanelVisible, onSeek: onSeek)
                    .transaction { $0.animation = nil }
                    .opacity(isExpanded ? 1 : 0)
                    .allowsHitTesting(isExpanded)
                    .accessibilityHidden(!isExpanded)

                NowPlayingSoundwave(
                    artwork: session.artwork,
                    isAnimating: isExpanded && isPanelVisible && session.isPlaying && session.playbackRate > 0.01,
                    preparesTexture: isExpanded
                )
                .frame(width: 24, height: 24)
                .scaleEffect(18.0 / 24.0)
                .frame(width: 18, height: 18)
                .opacity(isExpanded ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

// Describe endpoint geometry only. SwiftUI animates the stable subviews between
// placements; animating the Layout itself would propose intermediate sizes to
// the entire hierarchy on every frame. `PanelHeightMorph` animates the row's
// height around it.
private struct NowPlayingRowLayout: Layout {
    static let controlWidth: CGFloat = 28
    private static let controlHeight = NowPlayingTransportButton.Metrics.panel.height
    /// From the edge to the centre of a skip glyph, so its arrows line up with the
    /// text and the track; Next keeps this place in both states.
    private static let skipInset: CGFloat = 12
    /// Between the centres of Play and Next in the compact row.
    private static let compactControlSpacing: CGFloat = 36
    /// Room the compact title leaves for Play and Next.
    private static let compactControlsReserve: CGFloat = 70
    private static let stackGap: CGFloat = 6

    let isExpanded: Bool
    let topContentInset: CGFloat?

    struct Cache {
        var width: CGFloat = -1
        var titleHeight: CGFloat = 0
        var progressHeight: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache.width = -1 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 292
        return CGSize(width: width, height: Self.height(isExpanded: isExpanded, topContentInset: topContentInset))
    }

    static func height(isExpanded: Bool, topContentInset: CGFloat?) -> CGFloat {
        isExpanded
            ? topInset(isExpanded: true, topContentInset: topContentInset) + 116 + 14
            : topInset(isExpanded: false, topContentInset: topContentInset) + 38 + 18
    }

    /// `topContentInset` is the compact row's; expanded, every row gives up
    /// 4 pt of it, as far as it has any, so expanding any row grows the panel
    /// by the same amount.
    private static func topInset(isExpanded: Bool, topContentInset: CGFloat?) -> CGFloat {
        let compact = topContentInset ?? 18
        return isExpanded ? max(0, compact - 4) : compact
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        measure(width: bounds.width, subviews: subviews, cache: &cache)
        let artworkSize = endpoint(38, 116)
        let expandedWidth = max(0, bounds.width - 128)
        let compactTitleWidth = Self.compactTitleWidth(in: bounds.width)
        let titleWidth = endpoint(compactTitleWidth, expandedWidth)
        let titleHeight = cache.titleHeight
        let textX = bounds.minX + endpoint(48, 128)
        let contentTop = bounds.minY + endpoint(
            Self.topInset(isExpanded: false, topContentInset: topContentInset),
            Self.topInset(isExpanded: true, topContentInset: topContentInset))
        // Keep detail-only controls anchored to the expanded top inset. The
        // compact row's extra 4 pt of padding must not move their fade-out.
        let expandedContentTop = bounds.minY + Self.topInset(isExpanded: true, topContentInset: topContentInset)
        let stackHeight = titleHeight + Self.controlHeight + cache.progressHeight + Self.stackGap * 2
        let stackTop = (116 - stackHeight) * 0.5
        let titleY = contentTop + endpoint((38 - titleHeight) * 0.5, stackTop)
        let controlsCenterY = contentTop + endpoint(
            19,
            stackTop + titleHeight + Self.stackGap + Self.controlHeight * 0.5
        )
        let expandedControlsCenterY = expandedContentTop + stackTop + titleHeight
            + Self.stackGap + Self.controlHeight * 0.5
        let nextX = bounds.maxX - Self.skipInset
        subviews[0].place(at: CGPoint(x: bounds.minX, y: contentTop), anchor: .topLeading,
                          proposal: ProposedViewSize(width: artworkSize, height: artworkSize))
        subviews[1].place(at: CGPoint(x: textX, y: titleY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: titleWidth, height: titleHeight))
        let controlProposal = ProposedViewSize(width: Self.controlWidth, height: Self.controlHeight)
        // Expansion-only controls stay at their expanded geometry in both
        // states. They fade in place instead of travelling with play/next.
        subviews[2].place(at: CGPoint(x: bounds.minX + 128 + Self.skipInset, y: expandedControlsCenterY),
                          anchor: .center, proposal: controlProposal)
        subviews[3].place(at: CGPoint(
            x: endpoint(nextX - Self.compactControlSpacing, bounds.minX + 128 + expandedWidth * 0.5),
            y: controlsCenterY
        ), anchor: .center, proposal: controlProposal)
        subviews[4].place(at: CGPoint(x: nextX, y: controlsCenterY),
                          anchor: .center, proposal: controlProposal)
        subviews[5].place(at: CGPoint(x: bounds.minX + 128,
                                      y: expandedControlsCenterY + Self.controlHeight * 0.5 + Self.stackGap),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(width: expandedWidth, height: cache.progressHeight))
        subviews[6].place(at: CGPoint(x: bounds.maxX - 9,
                                      y: expandedContentTop + stackTop + titleHeight * 0.5 + 2),
                          anchor: .center, proposal: ProposedViewSize(width: 18, height: 18))
    }

    private static func compactTitleWidth(in width: CGFloat) -> CGFloat {
        max(0, width - 48 - compactControlsReserve)
    }

    private func measure(width: CGFloat, subviews: Subviews, cache: inout Cache) {
        guard cache.width != width else { return }
        let expandedWidth = max(0, width - 128)
        // Both lines are single-line overlays. Only the font and presence of a
        // subtitle affect height, so one measurement serves both endpoints.
        cache.titleHeight = subviews[1].sizeThatFits(
            ProposedViewSize(width: expandedWidth, height: nil)
        ).height
        cache.progressHeight = subviews[5].sizeThatFits(
            ProposedViewSize(width: expandedWidth, height: nil)
        ).height
        cache.width = width
    }

    private func endpoint(_ compact: CGFloat, _ expanded: CGFloat) -> CGFloat {
        isExpanded ? expanded : compact
    }
}

private struct NowPlayingExpansionButton: View {
    private static let soundwaveReserve: CGFloat = 22

    let title: String
    let subtitle: String
    let isExplicit: Bool
    let showsSoundwave: Bool
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                NowPlayingMarqueeText(
                    title,
                    font: .body.weight(.medium),
                    scrolls: true,
                    isExplicit: isExplicit,
                    isActive: isActive,
                    keepsFadeMask: true
                )
                if !subtitle.isEmpty {
                    // A concrete label colour: the marquee's fade mask flattens the
                    // panel's vibrant `.secondary` to a faint grey before macOS 26.
                    NowPlayingMarqueeText(subtitle, font: .subheadline, scrolls: false, keepsFadeMask: true)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
            }
            .padding(.trailing, showsSoundwave ? Self.soundwaveReserve : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show or hide Now Playing details")
    }
}

struct NowPlayingSoundwave: View {
    private struct FallbackWaveParameter {
        let firstFrequency: Double
        let firstAmplitude: Double
        let secondFrequency: Double
        let secondAmplitude: Double
        let thirdFrequency: Double
        let thirdAmplitude: Double
        let center: Double
        let phase: Double
    }

    private static let barWidth: CGFloat = 2
    private static let fallbackParameters: [FallbackWaveParameter] = [
        .init(
            firstFrequency: 9.1, firstAmplitude: 0.20,
            secondFrequency: 13.9, secondAmplitude: 0.13,
            thirdFrequency: 19.3, thirdAmplitude: 0.08,
            center: 0.37, phase: 0
        ),
        .init(
            firstFrequency: 5.4, firstAmplitude: 0.11,
            secondFrequency: 8.4, secondAmplitude: 0.06,
            thirdFrequency: 13.1, thirdAmplitude: 0.07,
            center: 0.18, phase: 1.8
        ),
        .init(
            firstFrequency: 6.8, firstAmplitude: 0.14,
            secondFrequency: 10.5, secondAmplitude: 0.08,
            thirdFrequency: 16.7, thirdAmplitude: 0.09,
            center: 0.22, phase: 3.5
        ),
        .init(
            firstFrequency: 9.5, firstAmplitude: 0.20,
            secondFrequency: 15.1, secondAmplitude: 0.11,
            thirdFrequency: 11.3, thirdAmplitude: 0.10,
            center: 0.33, phase: 0.4
        ),
        .init(
            firstFrequency: 9.5, firstAmplitude: 0.18,
            secondFrequency: 12.3, secondAmplitude: 0.12,
            thirdFrequency: 17.9, thirdAmplitude: 0.09,
            center: 0.33, phase: 1.1
        ),
        .init(
            firstFrequency: 7.0, firstAmplitude: 0.20,
            secondFrequency: 11.2, secondAmplitude: 0.11,
            thirdFrequency: 14.3, thirdAmplitude: 0.09,
            center: 0.30, phase: 5.1
        )
    ]

    let artwork: NSImage?
    let isAnimating: Bool
    var preparesTexture: Bool = true

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @State private var isVisible = false

    var body: some View {
        NowPlayingSoundwaveLayers(
            artwork: artwork,
            isAnimating: isAnimating,
            isVisible: isVisible,
            preparesTexture: preparesTexture,
            displayScale: displayScale,
            colorScheme: colorScheme
        )
        .offset(x: -1)
        .frame(width: 24, height: 24)
        .clipped()
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    fileprivate static func bars(at date: Date) -> [CGFloat] {
        let time = date.timeIntervalSinceReferenceDate
        let sharedMovement = sin(time * 6.1) * 0.08
            + sin(time * 10.1) * 0.05

        return Self.fallbackParameters.enumerated().map { index, parameter in
            let tremorEnvelope = abs(
                sin(time * 0.7 + parameter.phase * 0.4)
            ) * abs(
                sin(time * 1.3 + parameter.phase * 0.7)
            ) * 0.13
            let tremorFrequency = 22
                + abs(sin(time * 0.3 + parameter.phase * 0.5)) * 20
            let tremor = sin(
                time * tremorFrequency + parameter.phase * 2.1
            ) * tremorEnvelope
            let rawLevel = parameter.center
                + sin(time * parameter.firstFrequency + parameter.phase)
                    * parameter.firstAmplitude
                + sin(time * parameter.secondFrequency + parameter.phase * 1.3)
                    * parameter.secondAmplitude
                + sin(time * parameter.thirdFrequency + parameter.phase * 0.9)
                    * parameter.thirdAmplitude
                + tremor
                + sharedMovement
            let ceiling = index == 3 || index == 4 ? 0.83 : 0.96
            let level = max(0.04, min(ceiling, rawLevel))

            return Self.barWidth + CGFloat(level) * 22
        }
    }
}

// Keep the continuously changing visual out of SwiftUI's attribute graph.
// SwiftUI supplies artwork/playback/visibility; the six tiny layers own drawing.
private struct NowPlayingSoundwaveLayers: NSViewRepresentable {
    let artwork: NSImage?
    let isAnimating: Bool
    let isVisible: Bool
    let preparesTexture: Bool
    let displayScale: CGFloat
    let colorScheme: ColorScheme

    func makeNSView(context: Context) -> NowPlayingSoundwaveLayerView {
        NowPlayingSoundwaveLayerView(frame: CGRect(x: 0, y: 0, width: 24, height: 24))
    }

    func updateNSView(_ view: NowPlayingSoundwaveLayerView, context: Context) {
        view.configure(
            artwork: artwork, isAnimating: isAnimating, isVisible: isVisible,
            preparesTexture: preparesTexture, displayScale: displayScale, colorScheme: colorScheme
        )
    }

    static func dismantleNSView(_ view: NowPlayingSoundwaveLayerView, coordinator: ()) {
        view.stop()
    }
}

private final class NowPlayingSoundwaveLayerView: NSView {
    private let textureLayer = CALayer()
    private let maskLayer = CALayer()
    private var barLayers: [CALayer] = []
    private var timer: Timer?
    private var heights = Array(repeating: CGFloat(2), count: 6)
    private var velocities = Array(repeating: CGFloat.zero, count: 6)
    private var lastTick = CACurrentMediaTime()
    private var isAnimating = false
    private var isVisible = false
    private var artworkID: ObjectIdentifier?
    private var renderedScale: CGFloat = 0
    private var renderedScheme: ColorScheme?
    private var hasRenderedTexture = false
    private var windowObservers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        textureLayer.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        maskLayer.frame = textureLayer.bounds
        textureLayer.mask = maskLayer
        layer?.addSublayer(textureLayer)
        for index in 0..<6 {
            let bar = CALayer()
            bar.bounds = CGRect(x: 0, y: 0, width: 2, height: 2)
            bar.position = CGPoint(x: 12 - 8.75 + CGFloat(index) * 3.5, y: 12)
            bar.backgroundColor = NSColor.white.cgColor
            bar.cornerRadius = 1
            bar.cornerCurve = .circular
            maskLayer.addSublayer(bar)
            barLayers.append(bar)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
        if window == nil {
            stop()
        } else if let window {
            // MenuBarExtra may hide and reuse the same window without removing
            // this view. Resume when that window becomes key again.
            windowObservers = [
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
                ) { [weak self] _ in
                    guard let self, self.isVisible, self.isAnimating else { return }
                    self.start()
                },
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification, object: window, queue: .main
                ) { [weak self] _ in self?.stop() }
            ]
            if isVisible && isAnimating { start() }
        }
    }

    deinit {
        timer?.invalidate()
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func configure(
        artwork: NSImage?, isAnimating: Bool, isVisible: Bool,
        preparesTexture: Bool, displayScale: CGFloat, colorScheme: ColorScheme
    ) {
        let nextID = artwork.map(ObjectIdentifier.init)
        let needsTexture = preparesTexture || isAnimating || heights.contains(where: { abs($0 - 2) > 0.01 })
        if artwork == nil {
            if !hasRenderedTexture || artworkID != nil || colorScheme != renderedScheme {
                var fallbackColor = NSColor.secondaryLabelColor.cgColor
                let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
                appearance?.performAsCurrentDrawingAppearance {
                    fallbackColor = NSColor.secondaryLabelColor.cgColor
                }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                textureLayer.contents = nil
                textureLayer.backgroundColor = fallbackColor
                CATransaction.commit()
                artworkID = nil
                renderedScale = displayScale
                renderedScheme = colorScheme
                hasRenderedTexture = true
            }
        } else if needsTexture,
                  !hasRenderedTexture || nextID != artworkID || displayScale != renderedScale || colorScheme != renderedScheme {
            // Render the exact existing filtered fill once per artwork/appearance,
            // rather than re-evaluating its image, blur and blend every frame.
            let renderer = ImageRenderer(content:
                NowPlayingSoundwaveFill(artwork: artwork, fallbackColor: .secondary)
                    .frame(width: 24, height: 24)
                    .environment(\.colorScheme, colorScheme)
            )
            renderer.scale = displayScale
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            textureLayer.backgroundColor = nil
            textureLayer.contents = renderer.cgImage
            textureLayer.contentsScale = displayScale
            CATransaction.commit()
            artworkID = nextID
            renderedScale = displayScale
            renderedScheme = colorScheme
            hasRenderedTexture = true
        }
        self.isAnimating = isAnimating
        self.isVisible = isVisible
        if !isVisible {
            stop()
        } else if isAnimating || heights.contains(where: { abs($0 - 2) > 0.01 }) {
            start()
        }
    }

    private func start() {
        guard timer == nil, window != nil else { return }
        lastTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timer.tolerance = 0.005
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        heights = Array(repeating: 2, count: 6)
        velocities = Array(repeating: 0, count: 6)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in barLayers {
            bar.removeAllAnimations()
            bar.bounds.size.height = 2
        }
        CATransaction.commit()
    }

    private func tick() {
        guard isVisible, window?.isVisible == true else {
            // A closed menu-bar window can retain its SwiftUI content.
            stop()
            return
        }
        let now = CACurrentMediaTime()
        let delta = min(max(now - lastTick, 0), 0.1)
        lastTick = now
        let targets = isAnimating
            ? NowPlayingSoundwave.bars(at: Date())
            : Array(repeating: CGFloat(2), count: 6)
        let response = isAnimating ? 0.18 : 0.42
        let damping = isAnimating ? 0.65 : 0.82
        let omega = 2 * Double.pi / response
        let decay = damping * omega
        let frequency = omega * sqrt(1 - damping * damping)
        let envelope = exp(-decay * delta)
        let cosine = cos(frequency * delta)
        let sine = sin(frequency * delta)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for index in 0..<6 {
            // Analytic damped spring step, including velocity between targets.
            // The response/damping and 30 Hz target waveform match the old view.
            let displacement = Double(heights[index] - targets[index])
            let velocity = Double(velocities[index])
            let coefficient = (velocity + decay * displacement) / frequency
            let nextDisplacement = envelope * (displacement * cosine + coefficient * sine)
            heights[index] = targets[index] + CGFloat(nextDisplacement)
            velocities[index] = CGFloat(envelope * (
                -decay * (displacement * cosine + coefficient * sine)
                + frequency * (-displacement * sine + coefficient * cosine)
            ))
            let bar = barLayers[index]
            let nextHeight = max(2, heights[index])
            let fromHeight = bar.presentation()?.bounds.size.height ?? bar.bounds.size.height
            let animation = CABasicAnimation(keyPath: "bounds.size.height")
            animation.fromValue = fromHeight
            animation.toValue = nextHeight
            animation.duration = 1.0 / 30.0
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            bar.bounds.size.height = nextHeight
            bar.add(animation, forKey: "height")
        }
        CATransaction.commit()
        if !isAnimating && zip(heights, velocities).allSatisfy({ abs($0.0 - 2) < 0.01 && abs($0.1) < 0.05 }) {
            stop()
        }
    }
}

private struct NowPlayingSoundwaveFill: View {
    let artwork: NSImage?
    let fallbackColor: Color

    var body: some View {
        if let artwork {
            Image(nsImage: artwork)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 24, height: 24)
                .clipped()
                .saturation(1.25)
                .blur(radius: 5)
                .overlay {
                    Rectangle()
                        .fill(Color(white: 0.12))
                        .blendMode(.screen)
                }
        } else {
            LinearGradient(
                colors: [fallbackColor, fallbackColor],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

private struct NowPlayingArtworkButton: View {
    let artwork: NSImage?
    let applicationIcon: NSImage?
    let applicationName: String
    let size: CGFloat
    let isExpanded: Bool
    let flipDirection: NowPlayingFlipDirection
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomTrailing) {
                // Only the cover flips on a track change; the application badge stays.
                NowPlayingArtworkFlip(artwork: artwork, direction: flipDirection) { shownArtwork, blurRadius in
                    NowPlayingArtwork(
                        artwork: shownArtwork,
                        size: size,
                        isExpanded: isExpanded,
                        blurRadius: blurRadius
                    )
                }

                if let applicationIcon {
                    Image(nsImage: applicationIcon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 20, height: 20)
                        .shadow(
                            color: .black.opacity(0.24),
                            radius: 4,
                            y: 2
                        )
                        .offset(x: 3, y: 3)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            applicationName.isEmpty
                ? "Open media application"
                : "Open \(applicationName)"
        )
    }
}

private struct NowPlayingArtwork: View {
    let artwork: NSImage?
    let size: CGFloat
    let isExpanded: Bool
    let blurRadius: CGFloat

    var body: some View {
        let cornerRadius = renderedArtworkCornerRadius

        ZStack(alignment: .leading) {
            Color.clear

            if let artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .scaledToFit()
                    // Blur the picture, not the shape: the cover's edges stay crisp.
                    .blur(radius: blurRadius, opaque: true)
                    .clipShape(
                        RoundedRectangle(
                            cornerRadius: cornerRadius,
                            style: .continuous
                        )
                    )
                    .shadow(
                        color: .black.opacity(0.2),
                        radius: 6,
                        y: 3
                    )
            } else {
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .center
                    )
            }
        }
        .frame(width: size, height: size, alignment: .leading)
    }

    private var renderedArtworkCornerRadius: CGFloat {
        guard let artwork,
              artwork.size.width > 0,
              artwork.size.height > 0 else {
            return isExpanded ? min(8, size * 0.1) : 10
        }

        let scale = min(
            size / artwork.size.width,
            size / artwork.size.height
        )
        let renderedShortestEdge = min(
            artwork.size.width * scale,
            artwork.size.height * scale
        )
        let aspectRatio = max(artwork.size.width, artwork.size.height)
            / min(artwork.size.width, artwork.size.height)
        let isApproximatelySquare = aspectRatio <= 1.05
        if isApproximatelySquare {
            return isExpanded
                ? min(8, renderedShortestEdge * 0.1)
                : 10
        }
        return renderedShortestEdge * 0.1
    }
}

/// The lock screen card's progress track, with the times beneath it brightening with
/// it while hovered or dragged.
private struct NowPlayingProgress: View {
    @Environment(\.displayScale) private var displayScale
    @State private var seekFraction: Double?
    @State private var isHovering = false
    @State private var trackWidth: CGFloat = 0

    let session: NowPlayingSessionState
    let isActive: Bool
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        TimelineView(
            NowPlayingProgressSchedule(
                session: session,
                trackWidth: trackWidth,
                displayScale: displayScale,
                isPaused: !isActive || seekFraction != nil
            )
        ) { context in
            let duration = max(session.duration ?? 0, 0)
            let elapsed = min(session.elapsedTime(at: context.date), duration)
            let fraction = seekFraction ?? (duration > 0 ? elapsed / duration : 0)
            let displayedElapsed = fraction * duration
            let canSeek = session.isControllable && duration > 0
            let isHighlighted = canSeek && (isHovering || seekFraction != nil)

            VStack(spacing: 2) {
                NowPlayingScrubTrack(
                    fraction: fraction,
                    isEnabled: canSeek,
                    style: .panel,
                    onHoverChange: { isHovering = $0 },
                    onScrub: { seekFraction = $0 },
                    onEnd: {
                        if let seekFraction {
                            onSeek(seekFraction * duration)
                        }
                        seekFraction = nil
                    }
                )
                .frame(height: 14)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { trackWidth = $0 }

                HStack {
                    Text(Duration.seconds(displayedElapsed), format: .time(pattern: .minuteSecond))
                    Spacer()
                    Text(verbatim: "−\(Duration.seconds(max(duration - displayedElapsed, 0)).formatted(.time(pattern: .minuteSecond)))")
                }
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color(nsColor: isHighlighted ? .labelColor : .secondaryLabelColor))
            }
            .animation(.easeOut(duration: 0.15), value: isHighlighted)
        }
    }
}
