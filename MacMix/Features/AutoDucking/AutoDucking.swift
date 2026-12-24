//
//  AutoDucking.swift
//  MacMix
//
//  Temporarily lowers other apps while a call uses the microphone or while a
//  selected app plays sound. Ducking is a separate gain layer multiplied into the
//  mixer target; the user's saved per-app volumes are never rewritten.
//

import AppKit
import Foundation
import Observation

nonisolated struct AudioProcessActivity: Sendable, Equatable {
    var inputAppIDs: Set<String> = []
    var outputAppIDs: Set<String> = []
    var inputDeviceIDs: Set<UInt32> = []

    // Match the mixer row even when WebKit or a browser helper owns the IO.
    mutating func includeOutput(owner: String?, bundleID: String?, triggers: Set<String>) {
        if let owner { outputAppIDs.insert(owner) }
        guard let bundleID else { return }
        for trigger in triggers where bundleID == trigger || bundleID == trigger + ".helper" || bundleID.hasPrefix(trigger + ".helper.") {
            outputAppIDs.insert(trigger)
            if let owner { outputAliases[trigger, default: []].insert(owner) }
        }
    }

    var outputAliases: [String: Set<String>] = [:]
}

/// The headset can return to stereo without changing its HAL device UID.
/// Remember only the output used by the matching Bluetooth microphone.
nonisolated struct FocusHeadsetRecovery {
    private var pendingUID: String?
    private var generation: UInt64 = 0
    private var quietSince: TimeInterval?

    // On AirPods, HAL can still report 48 kHz during a delayed HFP -> A2DP
    // transition. Allow the transport to settle independently of the gain ramp.
    private static let quietInterval: TimeInterval = 3.25

    mutating func observe(outputUID: String?, routeGeneration: UInt64, usingHeadsetMic: Bool,
                          now: TimeInterval) -> Bool {
        guard let outputUID else {
            self = Self()
            return false
        }
        if usingHeadsetMic {
            pendingUID = outputUID
            generation = routeGeneration
            quietSince = nil
            return false
        }
        guard pendingUID == outputUID, generation == routeGeneration else {
            self = Self()
            return false
        }
        guard let quietSince else {
            self.quietSince = now
            return false
        }
        guard now - quietSince >= Self.quietInterval else { return false }
        self = Self()
        return true
    }
}

struct AutoDuckingApp: Identifiable, Codable, Equatable, Sendable {
    let bundleID: String
    let name: String
    var id: String { bundleID }
}

nonisolated enum AutoDuckingPolicy {
    /// Target gain per ducked app. Each active condition lowers every app except
    /// the ones causing it; both conditions together lower an app only once.
    /// Ignored apps are never lowered.
    static func targetGains(
        appIDs: some Sequence<String>,
        playingTriggerAppIDs: Set<String>?,
        microphoneAppIDs: Set<String>?,
        ignoredAppIDs: Set<String>,
        gain: Double
    ) -> [String: Double] {
        guard gain < 1, playingTriggerAppIDs != nil || microphoneAppIDs != nil else { return [:] }
        var gains: [String: Double] = [:]
        for appID in appIDs where !ignoredAppIDs.contains(appID) {
            if playingTriggerAppIDs?.contains(appID) == true || microphoneAppIDs?.contains(appID) == true {
                continue
            }
            gains[appID] = gain
        }
        return gains
    }
}

@MainActor
@Observable
final class AutoDuckingStore {
    var isMicrophoneTriggerEnabled: Bool {
        didSet { persist(); reevaluate() }
    }
    var isAppTriggerEnabled: Bool {
        didSet { persist(); reevaluate() }
    }
    /// Share of each lowered app's own volume it keeps while ducked (0...1).
    var volume: Double {
        didSet { persist(); reevaluate() }
    }
    private(set) var ignoredApps: [AutoDuckingApp] {
        didSet { persist(); reevaluate() }
    }
    private(set) var triggerApps: [AutoDuckingApp] {
        didSet { persist(); reevaluate() }
    }
    private(set) var hasAccess = false
    /// True while at least one app is lowered (or still ramping back up).
    private(set) var isDucking = false

    static let volumeRange: ClosedRange<Double> = 0...0.9
    static let defaultVolume = 0.3

    var isFeatureActive: Bool {
        hasAccess && (isMicrophoneTriggerEnabled || (isAppTriggerEnabled && !triggerApps.isEmpty))
    }

    /// Called on every gain step; the owner resubmits mixer targets.
    @ObservationIgnored var onGainsChange: (() -> Void)?
    /// Supplies current activity and the app IDs that can be lowered.
    @ObservationIgnored var activityProvider: (() -> (activity: AudioProcessActivity?, appIDs: [String]))?

    @ObservationIgnored private var microphoneActive = false
    @ObservationIgnored private var previousTriggerState = false
    @ObservationIgnored private var currentGains: [String: Double] = [:]
    @ObservationIgnored private var targetGains: [String: Double] = [:]
    @ObservationIgnored private var lastMicrophoneAt: TimeInterval?
    @ObservationIgnored private var lastMicrophoneAppIDs: Set<String> = []
    @ObservationIgnored private var lastTriggerAt: TimeInterval?
    @ObservationIgnored private var lastTriggerAppIDs: Set<String> = []
    @ObservationIgnored private var rampTask: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults?

    // A call app reconnecting must not let other apps jump up between attempts.
    private static let microphoneReleaseDelay: TimeInterval = 1
    // Games and players briefly close output between tracks or scenes.
    private static let triggerReleaseDelay: TimeInterval = 2.5
    // Full-scale ramp times; independent of the IO proc's 40 ms anti-click ramp.
    private static let duckDuration: TimeInterval = 0.2
    private static let restoreDuration: TimeInterval = 0.6
    private static let rampTickNanoseconds: UInt64 = 33_000_000

    private enum Key {
        static let microphoneEnabled = "MacMix.AutoDucking.Microphone.Enabled"
        static let appTriggerEnabled = "MacMix.AutoDucking.AppTrigger.Enabled"
        static let triggerApps = "MacMix.AutoDucking.AppTrigger.Apps"
        static let volume = "MacMix.AutoDucking.Volume"
        static let ignoredApps = "MacMix.AutoDucking.IgnoredApps"
    }

    init(
        transientTriggerApps: [AutoDuckingApp] = [],
        transientIgnoredApps: [AutoDuckingApp],
        isMicrophoneTriggerEnabled: Bool = true,
        isAppTriggerEnabled: Bool = false
    ) {
        defaults = nil
        self.isMicrophoneTriggerEnabled = isMicrophoneTriggerEnabled
        self.isAppTriggerEnabled = isAppTriggerEnabled
        triggerApps = transientTriggerApps
        volume = Self.defaultVolume
        ignoredApps = transientIgnoredApps
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isMicrophoneTriggerEnabled = defaults.bool(forKey: Key.microphoneEnabled)
        isAppTriggerEnabled = defaults.bool(forKey: Key.appTriggerEnabled)
        triggerApps = Self.decodeApps(defaults.data(forKey: Key.triggerApps))
        volume = (defaults.object(forKey: Key.volume) as? Double)
            .map { min(max($0, Self.volumeRange.lowerBound), Self.volumeRange.upperBound) }
            ?? Self.defaultVolume
        ignoredApps = Self.decodeApps(defaults.data(forKey: Key.ignoredApps))
    }

    /// Ducking gain for an app; 1 when it is not lowered.
    func gain(for appID: String) -> Double {
        currentGains[appID] ?? 1
    }

    func updateAccess(_ enabled: Bool) {
        guard hasAccess != enabled else { return }
        hasAccess = enabled
        reevaluate()
    }

    func addTriggerApps(_ apps: [AutoDuckingApp]) {
        let new = apps.filter { app in !triggerApps.contains { $0.id == app.id } }
        guard !new.isEmpty else { return }
        triggerApps = Self.sorted(triggerApps + new)
    }

    func removeTriggerApp(_ app: AutoDuckingApp) {
        triggerApps.removeAll { $0.id == app.id }
    }

    func addIgnoredApps(_ apps: [AutoDuckingApp]) {
        let new = apps.filter { app in !ignoredApps.contains { $0.id == app.id } }
        guard !new.isEmpty else { return }
        ignoredApps = Self.sorted(ignoredApps + new)
    }

    func removeIgnoredApp(_ app: AutoDuckingApp) {
        ignoredApps.removeAll { $0.id == app.id }
    }

    func reevaluate() {
        guard isFeatureActive, let provider = activityProvider else {
            update(activity: nil, appIDs: [])
            return
        }
        let (activity, appIDs) = provider()
        update(activity: activity, appIDs: appIDs)
    }

    /// `activity == nil` means it could not be read; the previous triggers then
    /// age out through their release delays instead of snapping back.
    func update(activity: AudioProcessActivity?, appIDs: [String],
                now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let ignored = Set(ignoredApps.map(\.id))
        var microphoneAppIDs: Set<String>?
        if hasAccess, isMicrophoneTriggerEnabled {
            let users = (activity?.inputAppIDs ?? []).subtracting(ignored)
            if !users.isEmpty {
                lastMicrophoneAt = now
                lastMicrophoneAppIDs = users
            }
            if let last = lastMicrophoneAt, now - last < Self.microphoneReleaseDelay {
                microphoneAppIDs = users.isEmpty ? lastMicrophoneAppIDs : users
            }
        } else {
            lastMicrophoneAt = nil
        }

        let microphoneChanged = microphoneActive != (microphoneAppIDs != nil)
        microphoneActive = microphoneAppIDs != nil

        var playingTriggerAppIDs: Set<String>?
        if hasAccess, isAppTriggerEnabled, !triggerApps.isEmpty {
            let triggers = Set(triggerApps.map(\.id))
            let playing = (activity?.outputAppIDs ?? []).intersection(triggers)
            if !playing.isEmpty {
                lastTriggerAt = now
                lastTriggerAppIDs = playing.union(playing.flatMap { activity?.outputAliases[$0] ?? [] })
            }
            if let last = lastTriggerAt, now - last < Self.triggerReleaseDelay {
                // Every trigger app stays at full volume, not only the one playing.
                playingTriggerAppIDs = triggers.union(lastTriggerAppIDs)
            }
        } else {
            lastTriggerAt = nil
        }

        let targets = AutoDuckingPolicy.targetGains(
            appIDs: appIDs,
            playingTriggerAppIDs: playingTriggerAppIDs,
            microphoneAppIDs: microphoneAppIDs,
            ignoredAppIDs: ignored,
            gain: volume
        )
        let triggerActive = playingTriggerAppIDs != nil
        if targets.isEmpty != targetGains.isEmpty || previousTriggerState != triggerActive || microphoneChanged {
            previousTriggerState = triggerActive
            DiagnosticLog.shared.record("audio", "auto_ducking", fields: [
                "active": String(!targets.isEmpty),
                "microphone": String(microphoneAppIDs != nil),
                "appTrigger": String(playingTriggerAppIDs != nil),
                "lowered": String(targets.count)])
        }
        guard targets != targetGains else { return }
        targetGains = targets
        startRampIfNeeded()
    }

    private func startRampIfNeeded() {
        guard rampTask == nil else { return }
        rampTask = Task { @MainActor [weak self] in
            var last = ProcessInfo.processInfo.systemUptime
            while let self, !Task.isCancelled {
                let now = ProcessInfo.processInfo.systemUptime
                let finished = step(by: now - last)
                last = now
                onGainsChange?()
                if finished { break }
                try? await Task.sleep(nanoseconds: Self.rampTickNanoseconds)
            }
            self?.rampTask = nil
        }
    }

    /// Moves every gain toward its target; returns true once all have arrived.
    private func step(by elapsed: TimeInterval) -> Bool {
        let elapsed = max(elapsed, 0.001)
        var arrived = true
        for appID in Set(currentGains.keys).union(targetGains.keys) {
            let current = currentGains[appID] ?? 1
            let target = targetGains[appID] ?? 1
            let duration = target < current ? Self.duckDuration : Self.restoreDuration
            let delta = elapsed / duration
            let next = target < current ? max(target, current - delta) : min(target, current + delta)
            if next >= 1 { currentGains.removeValue(forKey: appID) } else { currentGains[appID] = next }
            if next != target { arrived = false }
        }
        let ducking = !currentGains.isEmpty
        if isDucking != ducking { isDucking = ducking }
        return arrived
    }

    private func persist() {
        guard let defaults else { return }
        defaults.set(isMicrophoneTriggerEnabled, forKey: Key.microphoneEnabled)
        defaults.set(isAppTriggerEnabled, forKey: Key.appTriggerEnabled)
        defaults.set(try? JSONEncoder().encode(triggerApps), forKey: Key.triggerApps)
        defaults.set(volume, forKey: Key.volume)
        defaults.set(try? JSONEncoder().encode(ignoredApps), forKey: Key.ignoredApps)
    }

    private static func decodeApps(_ data: Data?) -> [AutoDuckingApp] {
        guard let data, let apps = try? JSONDecoder().decode([AutoDuckingApp].self, from: data) else { return [] }
        return apps
    }

    private static func sorted(_ apps: [AutoDuckingApp]) -> [AutoDuckingApp] {
        apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func app(at url: URL) -> AutoDuckingApp? {
        guard let bundleID = Bundle(url: url)?.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier else { return nil }
        return AutoDuckingApp(bundleID: bundleID, name: FileManager.default.displayName(atPath: url.path))
    }

    static func icon(for bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    }
}
