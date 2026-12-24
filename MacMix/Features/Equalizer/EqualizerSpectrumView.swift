import AppKit
import SwiftUI
import MacMixStudio

/// Only this tiny native drawing surface refreshes with audio. Parent SwiftUI
/// rows and EQ handles do not observe spectrum frames.
struct EqualizerSpectrumView: NSViewRepresentable {
    let targetID: String
    let isEnabled: Bool
    var simulatedGains: [Double]? = nil

    func makeNSView(context: Context) -> EqualizerSpectrumNSView {
        EqualizerSpectrumNSView()
    }
    func updateNSView(_ view: EqualizerSpectrumNSView, context: Context) {
        view.configure(targetID: targetID, enabled: isEnabled, simulatedGains: simulatedGains)
    }
    static func dismantleNSView(_ view: EqualizerSpectrumNSView, coordinator: ()) {
        view.stop()
    }
}

final class EqualizerSpectrumNSView: NSView {
    private let subscription = UUID()
    private var targetID = ""
    private var enabled = false
    private var simulatedGains: [Double]?
    private var meteringActive = false
    private var samplingTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var visibilityObservation: NSKeyValueObservation?
    private var hasSpectrumFrame = false
    private var bars = [Float](repeating: 0, count: Int(MacMixEQSpectrumBarCount))
    private let spectrumGradient = CAGradientLayer()
    private let spectrumMask = CAShapeLayer()
    private var renderedSize = CGSize.zero
    private static let colors = [
        NSColor(srgbRed: 0.93, green: 0.98, blue: 0.28, alpha: 1),
        NSColor(srgbRed: 0.45, green: 1, blue: 0.56, alpha: 1),
        NSColor(srgbRed: 0, green: 1, blue: 0.95, alpha: 1),
        NSColor(srgbRed: 0, green: 174.0/255, blue: 1, alpha: 1),
        NSColor(srgbRed: 0, green: 1, blue: 0.95, alpha: 1),
        NSColor(srgbRed: 0.45, green: 1, blue: 0.56, alpha: 1),
        NSColor(srgbRed: 0.93, green: 0.98, blue: 0.28, alpha: 1)
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureLayers()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayers()
    }
    private func configureLayers() {
        wantsLayer = true
        spectrumGradient.colors = Self.colors.map(\.cgColor)
        spectrumGradient.locations = [0, 0.20, 0.34, 0.50, 0.66, 0.80, 1]
        spectrumGradient.startPoint = CGPoint(x: 0.5, y: 0)
        spectrumGradient.endPoint = CGPoint(x: 0.5, y: 1)
        spectrumGradient.mask = spectrumMask
        spectrumGradient.isHidden = true
        layer?.addSublayer(spectrumGradient)
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(targetID: String, enabled: Bool, simulatedGains: [Double]? = nil) {
        let modeChanged = (self.simulatedGains == nil) != (simulatedGains == nil)
        if self.targetID != targetID || modeChanged {
            stop()
            self.targetID = targetID
        }
        self.simulatedGains = simulatedGains
        self.enabled = enabled
        updateActivity()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeObservers()
        visibilityObservation = nil
        if let window {
            visibilityObservation = window.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateActivity() }
            }
            for name in [NSWindow.didChangeOcclusionStateNotification,
                         NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                         NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                         NSWindow.willCloseNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.updateActivity() }
                })
            }
        }
        if let clip = enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateActivity() }
            })
        }
        updateActivity()
    }
    override func layout() {
        super.layout()
        updateActivity()
        if bounds.size != renderedSize { renderBars() }
    }
    private func updateActivity() {
        let isSimulated = simulatedGains != nil
        guard enabled, (isSimulated || !targetID.isEmpty), let window, window.isVisible,
              window.occlusionState.contains(.visible), !window.isMiniaturized,
              !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty else {
            stop()
            return
        }
        guard samplingTask == nil else { return }
        if isSimulated {
            samplingTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    let values = self.makeSimulatedSpectrum(at: CACurrentMediaTime())
                    self.updateBars(values)
                    do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                }
            }
            return
        }
        let target = targetID
        meteringActive = true
        AppAudioMixer.shared.setMetering(true, for: target, subscription: subscription)
        samplingTask = Task { [weak self] in
            while !Task.isCancelled {
                let values = await AppAudioMixer.shared.spectrum(for: target)
                guard !Task.isCancelled, self != nil else { return }
                self?.updateBars(values)
                // The supplied 120 fps recording changes spectrum about every third
                // frame. Cap this isolated surface at 40 Hz, not the display rate.
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
        }
    }

    private func makeSimulatedSpectrum(at time: CFTimeInterval) -> [Float] {
        let count = Int(MacMixEQSpectrumBarCount)
        let gains = simulatedGains ?? [0, 0, 0]

        // Sample the active EQ curve (either 10-band preset or 3-band live tone drag) at normalized frequency u.
        func eqGainDB(at u: Float) -> Float {
            guard !gains.isEmpty else { return 0 }
            if gains.count >= 10 {
                let pos = max(0, min(Float(gains.count - 1), u * Float(gains.count - 1)))
                let lo = Int(floor(pos))
                let hi = min(gains.count - 1, lo + 1)
                let frac = pos - Float(lo)
                let a = Float(gains[lo])
                let b = Float(gains[hi])
                return a + (b - a) * frac
            }
            let low = Float(gains[0])
            let mid = gains.indices.contains(1) ? Float(gains[1]) : low
            let high = gains.indices.contains(2) ? Float(gains[2]) : mid
            let lowWeight = exp(-pow((u - 0.14) / 0.26, 2))
            let midWeight = exp(-pow((u - 0.50) / 0.26, 2))
            let highWeight = exp(-pow((u - 0.86) / 0.26, 2))
            return (low * lowWeight + mid * midWeight + high * highWeight)
                / max(lowWeight + midWeight + highWeight, 0.001)
        }

        // Smooth, natural 1/3-octave music analyzer feel (~106 BPM gentle groove, no static flicker).
        let t = Float(time)
        let beatPos = (t * (106.0 / 60.0)).truncatingRemainder(dividingBy: 1.0)
        let beatPulse = exp(-beatPos * 4.2) * (beatPos < 0.06 ? beatPos / 0.06 : 1.0)
        let backbeatPos = (t * (106.0 / 60.0) + 0.5).truncatingRemainder(dividingBy: 1.0)
        let backbeatPulse = exp(-backbeatPos * 5.0) * (backbeatPos < 0.06 ? backbeatPos / 0.06 : 1.0)

        // Two smoothly drifting vocal/instrument formant centers so peaks glide instead of teleporting.
        let vocalCenter = 0.48 + 0.11 * sin(t * 0.85) + 0.05 * sin(t * 1.93)
        let harmonicCenter = 0.72 + 0.09 * cos(t * 1.12 + 0.6)
        let phraseBreath: Float = 0.86 + 0.14 * sin(t * 0.62)

        var result = [Float](repeating: 0, count: count)
        let denom = Float(max(1, count - 1))
        for i in 0..<count {
            let u = Float(i) / denom
            let idx = Float(i)

            // Smooth, spatially correlated per-bar organic motion (no harsh random jumping).
            let organic = 0.50
                + 0.24 * sin(t * 2.6 + idx * 0.52)
                + 0.16 * cos(t * 4.1 - idx * 0.87)
                + 0.10 * sin(t * 6.3 + idx * 1.31)
            let localMod = 0.72 + 0.48 * organic

            // Natural pink-noise-like musical tilt: full bass, warm breathing mids, airy highs.
            let tilt = 0.52 * pow(max(0.05, 1.0 - 0.68 * u), 0.75)

            // Broad, cohesive band lobes that swell smoothly like a real RTA spectrum.
            let subBass = (0.28 + 0.34 * beatPulse) * exp(-pow((u - 0.12) / 0.16, 2))
            let lowMid = (0.18 + 0.22 * backbeatPulse) * exp(-pow((u - 0.33) / 0.15, 2))
            let vocal = (0.26 + 0.18 * sin(t * 2.3 + 0.4)) * exp(-pow((u - vocalCenter) / 0.14, 2))
            let air = (0.16 + 0.14 * (0.5 + 0.5 * sin(t * 4.8 + idx * 0.7))) * exp(-pow((u - harmonicCenter) / 0.16, 2))

            let combined = (tilt * 0.45 + subBass + lowMid + vocal + air) * localMod * phraseBreath

            // Clearly responsive EQ curve shaping across all 10 bands / 3 tone handles.
            let gainDB = eqGainDB(at: u)
            let eqScale = pow(10.0, gainDB / 18.0)
            let shaped = combined * eqScale

            result[i] = shaped > 0.82 ? min(0.98, 0.82 + 0.16 * tanh((shaped - 0.82) * 2.0)) : max(0.0, shaped)
        }
        return result
    }
    private func updateBars(_ values: [Float]) {
        guard !values.isEmpty else {
            if hasSpectrumFrame {
                hasSpectrumFrame = false
                bars = Array(repeating: 0, count: Int(MacMixEQSpectrumBarCount))
                renderBars()
            }
            return
        }
        var changed = !hasSpectrumFrame
        hasSpectrumFrame = true
        for index in bars.indices {
            let level = values.indices.contains(index) ? max(0, min(1, values[index])) : 0
            // Display contrast follows the reference: clear peaks and quiet valleys,
            // rather than filling most of the chart for every audible bin.
            let target = level * level
            let old = bars[index]
            let next = old + (target - old) * (target > old ? 0.75 : 0.35)
            bars[index] = next < 0.005 ? 0 : next
            changed = changed || abs(old - bars[index]) > 0.0005
        }
        if changed { renderBars() }
    }
    func stop() {
        if samplingTask != nil {
            samplingTask?.cancel()
            samplingTask = nil
        }
        if meteringActive {
            meteringActive = false
            AppAudioMixer.shared.setMetering(false, for: targetID, subscription: subscription)
        }
        if hasSpectrumFrame || bars.contains(where: { $0 != 0 }) {
            hasSpectrumFrame = false
            bars = Array(repeating: 0, count: Int(MacMixEQSpectrumBarCount))
            renderBars()
        }
    }
    private func removeObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }
    deinit {
        samplingTask?.cancel()
        if meteringActive {
            AppAudioMixer.shared.setMetering(false, for: targetID, subscription: subscription)
        }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
    private func renderBars() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        renderedSize = bounds.size
        spectrumGradient.frame = bounds
        spectrumMask.frame = spectrumGradient.bounds
        spectrumGradient.isHidden = !hasSpectrumFrame
        guard hasSpectrumFrame, bounds.width > 0, bounds.height > 0 else {
            spectrumMask.path = nil
            return
        }
        let path = CGMutablePath()
        let step = bounds.width / CGFloat(bars.count)
        let width = max(1, step * 0.82)
        for (index, value) in bars.enumerated() {
            let height = max(width, CGFloat(value) * bounds.height * 0.92)
            let rect = CGRect(x: CGFloat(index) * step + (step - width) / 2,
                              y: (bounds.height - height) / 2, width: width, height: height)
            path.addRoundedRect(in: rect, cornerWidth: width / 2, cornerHeight: width / 2)
        }
        // Update only the mask; Core Animation reuses the gradient instead of
        // repainting an AppKit view (and notifying its entire window) every frame.
        spectrumMask.path = path
    }
}
