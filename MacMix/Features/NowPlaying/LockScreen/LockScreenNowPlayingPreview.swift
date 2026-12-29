//
//  LockScreenNowPlayingPreview.swift
//  MacMix
//

import AppKit
import AVFoundation
import CoreAudio
import MediaRemoteAdapter
import Observation
import SwiftUI

/// Interactive preview of the Lock Screen Now Playing card shown in Personalization
/// settings. Reuses the real lock screen glass material (`LockScreenGlassView`), card
/// stack (`LockScreenCardStack`), and spring morph (`LockScreenCardResize`) over a
/// cropped seamless loop of the dynamic desktop wallpaper.
struct LockScreenNowPlayingInteractivePreview: View {
    static let stageHeight: CGFloat = 234
    static let cardBottomPadding: CGFloat = 34

    private static var cornerRadius: CGFloat {
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass { return 16 }
        return 10
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = LockScreenPreviewModel()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        LockScreenPreviewStageHost(
            colorScheme: colorScheme,
            reduceMotion: reduceMotion,
            model: model
        )
        .frame(maxWidth: .infinity)
        .frame(height: Self.stageHeight)
        .clipShape(shape)
        .overlay {
            shape
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
        }
        .task(id: model.sessionRevision) {
            await autoAdvanceWhenFinished()
        }
    }

    private func autoAdvanceWhenFinished() async {
        guard let session = model.session,
              session.isPlaying,
              let duration = session.duration,
              duration > 0 else { return }
        let remaining = max(0.05, duration - session.elapsedTime(at: .now))
        do {
            try await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled, model.session?.isPlaying == true else { return }
            model.changeTrack(1)
        } catch {}
    }
}

// MARK: - Preview State & Mock Catalog

@MainActor
@Observable
private final class LockScreenPreviewModel {
    private struct MockTrack {
        let title: String
        let artist: String
        let duration: Int
        let colors: [Color]
    }

    private static let tracks: [MockTrack] = [
        MockTrack(
            title: "Midnight Resonance",
            artist: "Chromatic Ensemble",
            duration: 224,
            colors: [Color(red: 0.36, green: 0.24, blue: 0.88), Color(red: 0.90, green: 0.31, blue: 0.62)]
        ),
        MockTrack(
            title: "Glass Horizon",
            artist: "Studio Sessions",
            duration: 198,
            colors: [Color(red: 0.12, green: 0.50, blue: 0.90), Color(red: 0.42, green: 0.86, blue: 0.88)]
        ),
        MockTrack(
            title: "Velvet Echoes",
            artist: "Nocturne Trio",
            duration: 246,
            colors: [Color(red: 0.90, green: 0.42, blue: 0.26), Color(red: 0.54, green: 0.22, blue: 0.76)]
        ),
    ]

    private static let airPodsSymbolName: String = {
        if #available(macOS 15.0, *) { return "airpods.pro" }
        return "airpodspro"
    }()

    private static let musicAppName: String = {
        let path: String?
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music") {
            let resolved = appURL.resolvingSymlinksInPath().path
            path = FileManager.default.fileExists(atPath: resolved) ? resolved : nil
        } else if FileManager.default.fileExists(atPath: "/System/Applications/Music.app") {
            path = "/System/Applications/Music.app"
        } else {
            path = nil
        }
        guard let path else { return "Music" }
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }()

    var trackIndex = 0
    var headphones = false
    var speakersVolume = 0.44
    var airPodsVolume = 0.56
    var session: NowPlayingSessionState?
    var sessionRevision = 0
    let cardState = LockScreenCardState()

    var activeVolume: Double {
        get { headphones ? airPodsVolume : speakersVolume }
        set {
            if headphones { airPodsVolume = newValue }
            else { speakersVolume = newValue }
        }
    }

    var outputs: [AudioDevice] {
        [
            AudioDevice(
                id: 0,
                uid: "MacBook Pro",
                name: "MacBook Pro",
                manufacturer: nil,
                modelUID: nil,
                iconName: "laptopcomputer",
                systemIconURL: nil,
                systemIcon: nil,
                transportType: kAudioDeviceTransportTypeBuiltIn,
                isCurrent: !headphones,
                volume: speakersVolume
            ),
            AudioDevice(
                id: 0,
                uid: "AirPods Pro",
                name: "AirPods Pro",
                manufacturer: nil,
                modelUID: nil,
                iconName: Self.airPodsSymbolName,
                systemIconURL: nil,
                systemIcon: nil,
                transportType: kAudioDeviceTransportTypeBluetooth,
                isCurrent: headphones,
                volume: airPodsVolume
            ),
        ]
    }

    let batteries: [String: AudioDeviceBattery] = [
        "AirPods Pro": AudioDeviceBattery(main: nil, left: 96, right: 94, caseLevel: 84, combined: nil),
    ]

    var currentOutput: AudioDevice {
        outputs.first(where: \.isCurrent) ?? outputs[0]
    }

    init() {
        changeTrack(0)
    }

    func togglePlayback() {
        guard let session else { return }
        update(position: session.elapsedTime(at: .now), playing: !session.isPlaying)
    }

    func seek(_ position: TimeInterval) {
        update(position: position, playing: session?.isPlaying ?? true)
    }

    func changeTrack(_ delta: Int) {
        trackIndex = (trackIndex + delta + Self.tracks.count) % Self.tracks.count
        update(position: delta == 0 ? 94 : 0, playing: session?.isPlaying ?? true, newTrack: true)
    }

    private func update(position: TimeInterval, playing: Bool, newTrack: Bool = false) {
        let track = Self.tracks[trackIndex]
        let payload = TrackInfo.Payload(
            title: track.title,
            artist: track.artist,
            isPlaying: playing,
            durationMicros: Double(track.duration) * 1e6,
            elapsedTimeMicros: position * 1e6,
            applicationName: Self.musicAppName,
            bundleIdentifier: "com.apple.Music",
            timestampEpochMicros: Date.now.timeIntervalSince1970 * 1e6,
            sessionIdentifier: "lock-screen-preview",
            playerPathDataBase64: "",
            isControllable: true,
            artwork: newTrack ? Self.cover(for: track) : session?.artwork
        )
        session = NowPlayingSessionState(payload: payload)
        sessionRevision &+= 1
    }

    private static func cover(for track: MockTrack) -> NSImage? {
        let artwork = Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(
                Path(bounds),
                with: .linearGradient(
                    Gradient(colors: track.colors + [.black]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: size.width, y: size.height)
                )
            )
            for i in 0..<45 {
                var ring = Path(ellipseIn: CGRect(x: -60, y: -80, width: 120, height: 160))
                ring = ring.applying(
                    CGAffineTransform(translationX: 72 + CGFloat(i), y: 96)
                        .rotated(by: CGFloat(i) * 0.045)
                )
                context.stroke(ring, with: .color(.white.opacity(0.68)), lineWidth: 0.8)
            }
        }
        .frame(width: 192, height: 192)
        return ImageRenderer(content: artwork).nsImage
    }
}

// MARK: - Card SwiftUI Content

private struct LockScreenPreviewCardContent: View {
    let model: LockScreenPreviewModel
    let usesGlass: Bool

    var body: some View {
        let outputs = model.outputs
        let playerSize = LockScreenNowPlayingCard.size
        let outputsSize = LockScreenOutputMetrics.size(rowCount: outputs.count)

        ZStack(alignment: .bottom) {
            if let session = model.session {
                if model.cardState.showsOutputs {
                    LockScreenOutputPicker(
                        outputs: outputs,
                        batteryByUID: model.batteries,
                        systemVolume: model.activeVolume,
                        session: session,
                        state: model.cardState,
                        onSelectOutput: { device in
                            withAnimation(.smooth(duration: 0.24)) {
                                model.headphones = (device.uid == "AirPods Pro")
                            }
                        },
                        onSetVolume: { model.activeVolume = $0 }
                    )
                    .frame(width: outputsSize.width, height: outputsSize.height)
                    .transition(.lockScreenBlur)
                } else {
                    LockScreenNowPlayingContent(
                        onPrevious: { model.changeTrack(-1) },
                        onTogglePlayback: { model.togglePlayback() },
                        onNext: { model.changeTrack(1) },
                        onSeek: { model.seek($0) },
                        session: session,
                        currentOutput: model.currentOutput,
                        volume: model.activeVolume,
                        capsuleStyle: .lockScreen(usesGlass: usesGlass),
                        onVolumeChange: { model.activeVolume = $0 },
                        onShowOutputs: {
                            model.cardState.noteInteraction()
                            model.cardState.showsOutputs = true
                        }
                    )
                    .frame(width: playerSize.width, height: playerSize.height)
                    .transition(.lockScreenBlur)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.smooth(duration: 0.32), value: model.cardState.showsOutputs)
        .environment(\.colorScheme, usesGlass ? .dark : model.cardState.glassContentScheme)
    }
}

// MARK: - Dynamic Wallpaper Video Layer

@MainActor
private final class DynamicWallpaperPlayerView: NSView {
    private final class Slot {
        let layer: AVPlayerLayer
        let player: AVQueuePlayer
        let looper: AVPlayerLooper
        var looperStatusObservation: NSKeyValueObservation?
        var readyForDisplayObservation: NSKeyValueObservation?
        private var posterLayer: CALayer?

        init(url: URL, frame: NSRect, initialOpacity: Float) {
            let item = AVPlayerItem(asset: AVURLAsset(url: url))
            let player = AVQueuePlayer()
            player.isMuted = true
            player.actionAtItemEnd = .none
            player.automaticallyWaitsToMinimizeStalling = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            let looper = AVPlayerLooper(player: player, templateItem: item)

            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspectFill
            layer.frame = frame
            layer.opacity = initialOpacity
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]

            self.layer = layer
            self.player = player
            self.looper = looper
        }

        func showFirstFrameUntilReady(resourceName: String) {
            guard !layer.isReadyForDisplay,
                  let url = Bundle.main.url(forResource: resourceName, withExtension: "webp"),
                  let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return }

            let poster = CALayer()
            poster.contents = image
            poster.contentsGravity = .resizeAspectFill
            poster.frame = layer.bounds
            poster.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer.addSublayer(poster)
            posterLayer = poster

            readyForDisplayObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                Task { @MainActor [weak self] in
                    self?.posterLayer?.removeFromSuperlayer()
                    self?.posterLayer = nil
                    self?.readyForDisplayObservation = nil
                }
            }
        }

        func stop() {
            looperStatusObservation?.invalidate()
            looperStatusObservation = nil
            readyForDisplayObservation?.invalidate()
            readyForDisplayObservation = nil
            player.pause()
            looper.disableLooping()
            player.removeAllItems()
            layer.player = nil
            layer.removeFromSuperlayer()
        }
    }

    private var activeSlot: Slot?
    private var pendingSlot: Slot?
    private var retiringSlots: [Slot] = []
    private var transitionGeneration = 0
    private var readyFallbackTask: Task<Void, Never>?
    private var loadedScheme: ColorScheme?
    private var reduceMotion = false
    private var occlusionObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        activeSlot?.layer.frame = bounds
        pendingSlot?.layer.frame = bounds
        for slot in retiringSlots {
            slot.layer.frame = bounds
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindowOcclusion()
        updatePlaybackState()
    }

    func update(colorScheme: ColorScheme, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        if loadedScheme != colorScheme {
            loadVideo(for: colorScheme)
        }
        updatePlaybackState()
    }

    func stop() {
        transitionGeneration &+= 1
        readyFallbackTask?.cancel()
        readyFallbackTask = nil
        removeOcclusionObserver()
        pendingSlot?.stop()
        pendingSlot = nil
        activeSlot?.stop()
        activeSlot = nil
        retiringSlots.forEach { $0.stop() }
        retiringSlots.removeAll()
        loadedScheme = nil
    }

    private var shouldPlay: Bool {
        window?.occlusionState.contains(.visible) == true && !reduceMotion
    }

    private func loadVideo(for scheme: ColorScheme) {
        loadedScheme = scheme
        transitionGeneration &+= 1
        let generation = transitionGeneration

        readyFallbackTask?.cancel()
        readyFallbackTask = nil
        pendingSlot?.stop()
        pendingSlot = nil
        retiringSlots.forEach { $0.stop() }
        retiringSlots.removeAll()

        let resourceName = scheme == .dark ? "DynamicWallpaperDark" : "DynamicWallpaperLight"
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "mp4") else {
            return
        }

        // First load starts directly without a crossfade.
        guard let currentSlot = activeSlot else {
            let slot = Slot(url: url, frame: bounds, initialOpacity: 1)
            slot.showFirstFrameUntilReady(resourceName: resourceName)
            layer?.addSublayer(slot.layer)
            activeSlot = slot
            updatePlaybackState()
            return
        }

        // Subsequent Light <-> Dark switches place the new layer beneath the current one
        // at full opacity so Core Animation decodes the target frame without culling, then
        // fade the old layer out once ready.
        let nextSlot = Slot(url: url, frame: bounds, initialOpacity: 1)
        layer?.insertSublayer(nextSlot.layer, below: currentSlot.layer)
        pendingSlot = nextSlot

        nextSlot.looperStatusObservation = nextSlot.looper.observe(\.status, options: [.initial, .new]) { [weak self] looper, _ in
            guard looper.status == .ready else { return }
            Task { @MainActor [weak self] in
                guard let self, self.transitionGeneration == generation,
                      let slot = self.pendingSlot, slot === nextSlot else { return }
                slot.looperStatusObservation?.invalidate()
                slot.looperStatusObservation = nil

                let targetTime = self.currentSynchronizedTime()
                slot.player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.transitionGeneration == generation,
                              let slot = self.pendingSlot, slot === nextSlot else { return }
                        if self.shouldPlay {
                            slot.player.play()
                        }
                        self.waitForDisplayAndCrossfade(slot, generation: generation)
                    }
                }
            }
        }
    }

    private func currentSynchronizedTime() -> CMTime {
        guard let player = activeSlot?.player else { return .zero }
        let raw = player.currentTime()
        guard raw.isValid, raw.isNumeric, !raw.isIndefinite else { return .zero }
        var seconds = raw.seconds
        guard seconds.isFinite, seconds >= 0 else { return .zero }
        if let duration = player.currentItem?.duration,
           duration.isValid, duration.isNumeric, !duration.isIndefinite,
           duration.seconds.isFinite, duration.seconds > 0 {
            seconds = seconds.truncatingRemainder(dividingBy: duration.seconds)
        }
        return CMTime(seconds: seconds, preferredTimescale: 600)
    }

    private func waitForDisplayAndCrossfade(_ slot: Slot, generation: Int) {
        if slot.layer.isReadyForDisplay {
            commitCrossfade(to: slot, generation: generation)
            return
        }
        slot.readyForDisplayObservation = slot.layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor [weak self] in
                guard let self, self.transitionGeneration == generation,
                      let pending = self.pendingSlot, pending === slot else { return }
                slot.readyForDisplayObservation?.invalidate()
                slot.readyForDisplayObservation = nil
                self.commitCrossfade(to: slot, generation: generation)
            }
        }
        readyFallbackTask?.cancel()
        readyFallbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self,
                  self.transitionGeneration == generation,
                  let pending = self.pendingSlot, pending === slot else { return }
            slot.readyForDisplayObservation?.invalidate()
            slot.readyForDisplayObservation = nil
            self.commitCrossfade(to: slot, generation: generation)
        }
    }

    private func commitCrossfade(to newSlot: Slot, generation: Int) {
        guard transitionGeneration == generation, pendingSlot === newSlot else { return }
        readyFallbackTask?.cancel()
        readyFallbackTask = nil

        let oldSlot = activeSlot
        activeSlot = newSlot
        pendingSlot = nil

        if reduceMotion || oldSlot == nil {
            oldSlot?.stop()
            updatePlaybackState()
            return
        }

        if let oldSlot {
            retiringSlots.append(oldSlot)
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self, weak oldSlot] in
                Task { @MainActor [weak self] in
                    guard let oldSlot else { return }
                    oldSlot.stop()
                    self?.retiringSlots.removeAll { $0 === oldSlot }
                }
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = oldSlot.layer.opacity
            fade.toValue = 0
            fade.duration = 0.25
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            oldSlot.layer.opacity = 0
            oldSlot.layer.add(fade, forKey: "appearanceCrossfade")
            CATransaction.commit()
        }

        updatePlaybackState()
    }

    private func updatePlaybackState() {
        let playing = shouldPlay
        if let activeSlot {
            if playing {
                if activeSlot.player.rate == 0 {
                    activeSlot.player.play()
                }
            } else if activeSlot.player.rate != 0 {
                activeSlot.player.pause()
            }
        }
        if !playing, let pendingSlot, pendingSlot.player.rate != 0 {
            pendingSlot.player.pause()
        }
    }

    private func observeWindowOcclusion() {
        removeOcclusionObserver()
        guard let window else { return }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updatePlaybackState()
            }
        }
    }

    private func removeOcclusionObserver() {
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
    }
}

// MARK: - AppKit Stage Host

private struct LockScreenPreviewStageHost: NSViewRepresentable {
    static let outputCount = 2

    static var canvasSize: CGSize {
        let player = LockScreenNowPlayingCard.size
        let outputs = LockScreenOutputMetrics.size(rowCount: outputCount)
        return CGSize(width: max(player.width, outputs.width), height: max(player.height, outputs.height))
    }

    let colorScheme: ColorScheme
    let reduceMotion: Bool
    let model: LockScreenPreviewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, colorScheme: colorScheme, reduceMotion: reduceMotion)
    }

    func makeNSView(context: Context) -> StageView {
        let stage = StageView(frame: .zero)
        let wallpaperView = DynamicWallpaperPlayerView(frame: stage.bounds)
        wallpaperView.autoresizingMask = [.width, .height]
        stage.addSubview(wallpaperView)

        let canvasSize = Self.canvasSize
        let cardContainer = NSView(frame: NSRect(origin: .zero, size: canvasSize))
        cardContainer.wantsLayer = true
        cardContainer.layer?.masksToBounds = false
        stage.addSubview(cardContainer)

        let usesGlass = LockScreenNowPlayingController.usesGlass
        // Glass Now Playing always uses dark content over clear refractive glass;
        // older systems follow the system appearance.
        model.cardState.glassContentScheme = usesGlass ? .dark : colorScheme
        if usesGlass {
            cardContainer.appearance = NSAppearance(named: .darkAqua)
        }

        let contentHost = NSHostingView(
            rootView: LockScreenPreviewCardContent(model: model, usesGlass: usesGlass)
        )
        contentHost.sizingOptions = []

        let background: NSView
        if #available(macOS 26.0, *), usesGlass {
            background = LockScreenGlassView(
                content: NSView(),
                size: LockScreenNowPlayingCard.size,
                cornerRadius: LockScreenNowPlayingCard.cornerRadius
            )
        } else {
            let host = NSHostingView(
                rootView: LockScreenTintedGlass(cornerRadius: LockScreenNowPlayingCard.cornerRadius)
            )
            host.sizingOptions = []
            background = host
        }

        let card = LockScreenCardStack(
            container: cardContainer,
            background: background,
            content: contentHost,
            contentFrame: NSRect(origin: .zero, size: canvasSize),
            cornerRadius: LockScreenNowPlayingCard.cornerRadius
        )

        stage.cardContainer = cardContainer
        wallpaperView.update(colorScheme: colorScheme, reduceMotion: reduceMotion)
        context.coordinator.attach(card: card, wallpaperView: wallpaperView, usesGlass: usesGlass)
        return stage
    }

    func updateNSView(_ nsView: StageView, context: Context) {
        context.coordinator.update(colorScheme: colorScheme, reduceMotion: reduceMotion)
    }

    static func dismantleNSView(_ nsView: StageView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class StageView: NSView {
        var cardContainer: NSView?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.masksToBounds = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layout() {
            super.layout()
            guard let cardContainer else { return }
            let canvas = LockScreenPreviewStageHost.canvasSize
            let x = ((bounds.width - canvas.width) / 2).rounded()
            let y = LockScreenNowPlayingInteractivePreview.cardBottomPadding
            cardContainer.frame = NSRect(x: x, y: y, width: canvas.width, height: canvas.height)
        }
    }

    @MainActor
    final class Coordinator {
        let model: LockScreenPreviewModel
        private var colorScheme: ColorScheme
        private var reduceMotion: Bool
        private var card: LockScreenCardStack?
        private var wallpaperView: DynamicWallpaperPlayerView?
        private var usesGlass = false
        private var cardResize: LockScreenCardResize?
        private var outsideClickMonitor: Any?
        private var isObserving = false

        init(model: LockScreenPreviewModel, colorScheme: ColorScheme, reduceMotion: Bool) {
            self.model = model
            self.colorScheme = colorScheme
            self.reduceMotion = reduceMotion
        }

        func attach(card: LockScreenCardStack, wallpaperView: DynamicWallpaperPlayerView, usesGlass: Bool) {
            self.card = card
            self.wallpaperView = wallpaperView
            self.usesGlass = usesGlass
            card.frame = targetFrame(for: model.cardState.showsOutputs, in: card.container.bounds)
            updateOutsideClickMonitor()
            isObserving = true
            observeShowsOutputs()
        }

        func update(colorScheme: ColorScheme, reduceMotion: Bool) {
            let schemeChanged = self.colorScheme != colorScheme
            self.colorScheme = colorScheme
            self.reduceMotion = reduceMotion
            wallpaperView?.update(colorScheme: colorScheme, reduceMotion: reduceMotion)
            if schemeChanged, !usesGlass {
                model.cardState.glassContentScheme = colorScheme
            }
        }

        func stop() {
            isObserving = false
            cardResize = nil
            removeOutsideClickMonitor()
            wallpaperView?.stop()
        }

        private func targetFrame(for showsOutputs: Bool, in bounds: NSRect) -> NSRect {
            let size = showsOutputs
                ? LockScreenOutputMetrics.size(rowCount: LockScreenPreviewStageHost.outputCount)
                : LockScreenNowPlayingCard.size
            return NSRect(
                x: bounds.midX - size.width / 2,
                y: 0,
                width: size.width,
                height: size.height
            )
        }

        private func observeShowsOutputs() {
            guard isObserving else { return }
            withObservationTracking {
                _ = model.cardState.showsOutputs
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.isObserving else { return }
                    self.observeShowsOutputs()
                    self.resizeCard()
                }
            }
        }

        private func resizeCard() {
            updateOutsideClickMonitor()
            guard let card else { return }
            let target = targetFrame(for: model.cardState.showsOutputs, in: card.container.bounds)
            guard target != card.frame else { return }
            if card.container.window == nil || reduceMotion {
                cardResize = nil
                card.frame = target
                return
            }
            cardResize = LockScreenCardResize(card: card, to: target) {}
        }

        private func updateOutsideClickMonitor() {
            let wantsMonitor = model.cardState.showsOutputs && card != nil
            if wantsMonitor, outsideClickMonitor == nil {
                outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                    guard let self, let card = self.card, let window = card.container.window,
                          event.window === window,
                          let contentView = window.contentView else { return event }
                    let hit = contentView.hitTest(event.locationInWindow)
                    let isInsideCard = hit != nil && (hit === card.clip || hit!.isDescendant(of: card.clip))
                    if !isInsideCard {
                        self.model.cardState.showsOutputs = false
                    }
                    return event
                }
            } else if !wantsMonitor {
                removeOutsideClickMonitor()
            }
        }

        private func removeOutsideClickMonitor() {
            if let monitor = outsideClickMonitor {
                NSEvent.removeMonitor(monitor)
                outsideClickMonitor = nil
            }
        }
    }
}
