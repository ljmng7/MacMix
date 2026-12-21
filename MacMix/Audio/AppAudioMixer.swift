//
//  AppAudioMixer.swift
//  MacMix
//
//  Created by Jazmin on 2026/6/29.
//

import Atomics
import AudioToolbox
import CoreAudio
import Foundation
import OSLog
import MacMixStudio

nonisolated struct AppMixTarget: Sendable, Equatable {
    let id: String
    let audioObjectIDs: [AudioObjectID]
    let volume: Double
    var equalizerGains: [Double]? = nil
    var equalizerToneGains: [Double]? = nil
    // EQ readiness is independent of filtering and visible spectrum subscriptions.
    var keepsEqualizerWarm = false
    // nil follows the system; [] keeps the tap muted while selected devices are offline.
    var outputDeviceUIDs: [String]? = nil
    var airPlayRoutes: [String: AirPlayOutputRoute] = [:]
    var requiresProcessing: Bool { abs(volume - 1) >= 0.005 || equalizerGains != nil || outputDeviceUIDs != nil || keepsEqualizerWarm }
    // Processing this target sounds identical to the app's native output.
    var isSoundNeutralWarm: Bool {
        keepsEqualizerWarm && abs(volume - 1) < 0.005 && equalizerGains == nil && outputDeviceUIDs == nil
    }
}

nonisolated struct AppMixerSnapshot: Sendable, Equatable {
    let routeGeneration: UInt64
    let outputDeviceUID: String?
    let targets: [AppMixTarget]
}

nonisolated struct AppMixerCommand: Sendable {
    let revision: UInt64
    let routeGeneration: UInt64
    let outputDeviceUID: String?
    let targets: [AppMixTarget]

    var equalizerParametersOnly = false

    var snapshot: AppMixerSnapshot {
        AppMixerSnapshot(
            routeGeneration: routeGeneration,
            outputDeviceUID: outputDeviceUID,
            targets: targets
        )
    }
}

nonisolated enum AppMixerResult: Sendable, Equatable {
    case applied
    case failed
    case superseded
    case deferred
}

nonisolated final class AppAudioMixer: @unchecked Sendable {
    static let shared = AppAudioMixer()
    fileprivate static let maximumGain: Float = 2
    private static let maximumGainHandoffDuration: TimeInterval = 0.12
    private static let outputSwitchQuiescenceTimeoutNanoseconds: UInt64 = 3_000_000_000
    private static let outputSwitchFadeInRenderWaitSeconds: TimeInterval = 0.25
    private static let outputSwitchQuiescencePollNanoseconds: UInt64 = 20_000_000

    static var isSupported: Bool {
        if #available(macOS 14.4, *) {
            return true
        }

        return false
    }

    // HAL lifecycle calls can block while Core Audio renegotiates a route. MainActor only
    // submits immutable commands and never waits for this queue.
    private let lifecycleQueue = DispatchQueue(
        label: "MacMix.AppAudioMixer.Lifecycle",
        qos: .userInitiated
    )
    private let retirementQueue = DispatchQueue(
        label: "MacMix.AppAudioMixer.Retirement",
        qos: .userInitiated,
        attributes: .concurrent
    )
    // The following mutable state is confined to lifecycleQueue.
    private final class MemberOutputRecovery {
        var budget = OutputRecoveryBudget()
        var health: OutputRouteHealth?
        var monitor: OutputRouteHealthMonitor?
        var generation: UInt64 = 0
        var lastDeferral: String?
        var invalidated = false
        var profileChanged = false
        var stall = OutputStallDetector()
        var stallLimiter = OutputStallLimiter()
        var verifiesRender = false
    }
    private var memberOutputRecovery: [String: MemberOutputRecovery] = [:]
    // Process output state from the latest reconciliation; HAL reads stay on this queue.
    private var outputtingTargets: Set<String> = []
    private var lastOutputAt: [String: TimeInterval] = [:]
    private var admittedTargetIDs: Set<String> = []
    // Explicit routes stay muted while their member is unavailable or rebuilding.
    private var memberRouteMuteGuards: [String: ProcessTapMuteGuard] = [:]
    private var memberRouteGuardObjects: [String: [AudioObjectID]] = [:]
    private var pendingMemberRouteGuards: [ProcessTapMuteGuard] = []
    private var engine: (any AppGainEngine)?
    private var pendingRetirements: [AppGainEngineRetirement] = []
    private var outputSwitchMuteGuard: ProcessTapMuteGuard?
    // Members first built on the new device while the switch guard was held.
    // They start silent and ramp up once their IO is running.
    private var outputSwitchFadeInTargetIDs: Set<String> = []
    // Keeps the switch guard while the new output's first rebuild waits to settle.
    private var outputSwitchStabilityHold = OutputSwitchStabilityHold()
    private var routingMuteGuard: ProcessTapMuteGuard?
    private var routingGuardObjects: [AudioObjectID] = []
    private let latestCommandRevision = ManagedAtomic<UInt64>(0)
    private let diagnosticSnapshotPending = ManagedAtomic<Bool>(false)
    private let routingGraphActive = ManagedAtomic<Bool>(false)
    private let processOutputStateRevision = ManagedAtomic<UInt64>(0)
    private let abandonedRetirementCounter = ManagedAtomic<Int>(0)
    private let lifecycleWatchdog = MixerLifecycleWatchdog(
        onStall: { event in
            DiagnosticLog.shared.record("mixer", "lifecycle_stalled", level: "error", fields: [
                "phase": event.phase,
                "stage": event.stage,
                "revision": String(event.revision),
                "targetCount": String(event.targetCount),
                "elapsedMs": String(event.elapsedMs),
                "reportCount": String(event.reportCount),
            ])
        },
        onRecover: { event in
            DiagnosticLog.shared.record("mixer", "lifecycle_recovered", fields: [
                "phase": event.phase,
                "stage": event.stage,
                "revision": String(event.revision),
                "targetCount": String(event.targetCount),
                "elapsedMs": String(event.elapsedMs),
                "reportCount": String(event.reportCount),
            ])
        }
    )
    var hasActiveMixerWork: Bool { routingGraphActive.load(ordering: .acquiring) }
    var isLifecycleStalled: Bool { lifecycleWatchdog.isStalled }
    var abandonedRetirementCount: Int { abandonedRetirementCounter.load(ordering: .acquiring) }

    func checkLifecycleWatchdog() {
        lifecycleWatchdog.poll()
    }

    // Called from the existing refresh tick, never from an audio callback.
    // Keep HAL reads on the lifecycle queue and share each read across apps.
    private let profileCheckPending = ManagedAtomic<Bool>(false)

    func checkBluetoothProfiles(onChange: @escaping @Sendable () -> Void) {
        guard hasActiveMixerWork, !isLifecycleStalled,
              !profileCheckPending.exchange(true, ordering: .acquiringAndReleasing) else { return }
        lifecycleQueue.async { [self] in
            defer { profileCheckPending.store(false, ordering: .releasing) }
            guard let group = engine as? AppGainEngineGroup else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let devices = Set(group.members.values.flatMap { $0.profileWatches.keys })
            guard !devices.isEmpty else { return }
            var changed = 0
            for device in devices {
                let profile = BluetoothAudioProfile.read(device)
                for (id, member) in group.members {
                    guard let state = memberOutputRecovery[id], !state.profileChanged,
                          member.profileWatches[device]?.needsRebuild(profile, now: now) == true else { continue }
                    state.profileChanged = true
                    changed += 1
                    DiagnosticLog.shared.record("mixer", "bluetooth_profile_changed", fields: [
                        "profile": profile == .call ? "tsco" : "tacl",
                        "aggregate": member.aggregateDeviceIDs.first.map(String.init) ?? "none"])
                }
            }
            if changed > 0 { onChange() }
        }
    }

    // Queue before the next reconcile. Even if a gain step supersedes that
    // command, the invalidation survives until the member is actually retired.
    func invalidateHeadsetOutput(_ uid: String) {
        lifecycleQueue.async { [self] in
            guard let group = engine as? AppGainEngineGroup else { return }
            var count = 0
            for (id, member) in group.members where member.physicalOutputUIDs.contains(uid) {
                guard let state = memberOutputRecovery[id] else { continue }
                state.invalidated = true
                count += 1
            }
            DiagnosticLog.shared.record("mixer", "headset_mic_released", fields: ["members": String(count)])
        }
    }

    func noteProcessOutputStateChanged() {
        processOutputStateRevision.wrappingIncrement(ordering: .releasing)
    }

    private func updateActiveMixerWorkFlag() {
        routingGraphActive.store(
            engine != nil
                || pendingRetirements.contains { !$0.isComplete }
                || !meterSubscriptions.isEmpty
                || !memberOutputRecovery.isEmpty
                || !admittedTargetIDs.isEmpty,
            ordering: .releasing
        )
    }
    private var latestRouteCommand: AppMixerCommand?
    private var meterSubscriptions: [String: Set<UUID>] = [:]
    private var cachedSpectra: [String: (values: [Float], time: UInt64)] = [:]
    private var abandonedRetirements: [AppGainEngineRetirement] = []
    private var cachedOutputtingRevision: UInt64 = .max
    private var cachedOutputtingObjects: [String: [AudioObjectID]] = [:]
    private var cachedOutputtingTargets: Set<String> = []
    private var cachedOutputtingReadAt: TimeInterval = 0

    func setMetering(_ enabled: Bool, for targetID: String, subscription: UUID) {
        lifecycleQueue.async { [self] in
            defer { updateActiveMixerWorkFlag() }
            let wasActive = meterSubscriptions[targetID]?.isEmpty == false
            if enabled { meterSubscriptions[targetID, default: []].insert(subscription) }
            else {
                meterSubscriptions[targetID]?.remove(subscription)
                if meterSubscriptions[targetID]?.isEmpty == true { meterSubscriptions.removeValue(forKey: targetID) }
            }
            let active = meterSubscriptions[targetID]?.isEmpty == false
            engine?.setMetering(active, for: targetID)
            if !active { cachedSpectra.removeValue(forKey: targetID) }
            // A visible spectrum also needs a unity/bypassed tap when EQ is off.
            // Reuse the serialized mixer lifecycle and never revive a stale route.
            if active != wasActive, let command = latestRouteCommand, isCurrent(command) {
                _ = reconcileWithOutputHealth(command)
            }
        }
    }

    func spectrum(for targetID: String) async -> [Float] {
        await withCheckedContinuation { continuation in
            lifecycleQueue.async { [self] in
                guard meterSubscriptions[targetID]?.isEmpty == false else {
                    continuation.resume(returning: [])
                    return
                }
                let now = DispatchTime.now().uptimeNanoseconds
                if let values = engine?.spectrum(for: targetID) {
                    cachedSpectra[targetID] = (values, now)
                    continuation.resume(returning: values)
                } else if let cached = cachedSpectra[targetID], now &- cached.time < 150_000_000 {
                    continuation.resume(returning: cached.values)
                } else {
                    continuation.resume(returning: [])
                }
            }
        }
    }

    private func applyMeterSubscriptions() {
        for targetID in meterSubscriptions.keys { engine?.setMetering(true, for: targetID) }
    }

    /// Snapshot on the lifecycle queue; never dereference an IO context after teardown.
    func requestDiagnosticSnapshot(diagnosticID: String) {
        guard diagnosticSnapshotPending.compareExchange(expected: false, desired: true,
            ordering: .acquiringAndReleasing).exchanged else { return }
        let queuedAt = DispatchTime.now().uptimeNanoseconds
        lifecycleQueue.async { [self] in
            defer { diagnosticSnapshotPending.store(false, ordering: .releasing) }
            var fields = ["diagnostic": diagnosticID, "active": String(engine != nil),
                "pendingRetirements": String(pendingRetirements.count),
                "abandonedRetirements": String(abandonedRetirements.count),
                "queueDelayMs": String((DispatchTime.now().uptimeNanoseconds - queuedAt) / 1_000_000)]
            if let group = engine as? AppGainEngineGroup {
                fields["graphCount"] = String(group.members.count)
                for (id, graph) in group.members {
                    DiagnosticLog.shared.record("performance", "graph_progress", fields: [
                        "diagnostic": diagnosticID, "appInstance": DiagnosticLog.shared.anonymous(id),
                        "aggregates": graph.aggregateDeviceIDs.map(String.init).joined(separator: ","),
                        "renderedFrames": String(graph.renderedFrames)])
                }
            }
            DiagnosticLog.shared.record("performance", "mixer_snapshot", fields: fields)
        }
    }

    private init() {}

    func noteLatestCommand(revision: UInt64) {
        latestCommandRevision.store(revision, ordering: .releasing)
    }

    func hasSystemAudioPermission() async -> Bool {
        await probeSystemAudioPermissionOnLifecycleQueue()
    }

    func requestSystemAudioPermissionIfNeeded() async -> Bool {
        await probeSystemAudioPermissionOnLifecycleQueue()
    }

    func requestSystemAudioPermission() async -> Bool {
        await probeSystemAudioPermissionOnLifecycleQueue()
    }

    func submitReconcile(
        _ command: AppMixerCommand,
        completion: @escaping @Sendable (AppMixerResult) -> Void
    ) {
        lifecycleQueue.async { [self] in
            let token = lifecycleWatchdog.begin(
                phase: "reconcile",
                stage: "reconcile",
                revision: command.revision,
                targetCount: command.targets.count
            )
            defer { lifecycleWatchdog.end(token) }
            let began = DispatchTime.now().uptimeNanoseconds
            let result = reconcile(command)
            recordCommandResult(command, result: result, began: began, phase: "reconcile")
            completion(result)
        }
    }

    func submitTransition(
        _ command: AppMixerCommand,
        completion: @escaping @Sendable (AppMixerResult) -> Void
    ) {
        lifecycleQueue.async { [self] in
            let token = lifecycleWatchdog.begin(
                phase: "transition",
                stage: "transition",
                revision: command.revision,
                targetCount: command.targets.count
            )
            defer { lifecycleWatchdog.end(token) }
            let began = DispatchTime.now().uptimeNanoseconds
            let result = transition(command)
            recordCommandResult(command, result: result, began: began, phase: "transition")
            completion(result)
        }
    }

    func submitTransitionCompletingOutputSwitch(
        _ command: AppMixerCommand,
        completion: @escaping @Sendable (AppMixerResult) -> Void
    ) {
        lifecycleQueue.async { [self] in
            let token = lifecycleWatchdog.begin(
                phase: "output_switch_transition",
                stage: "transition",
                revision: command.revision,
                targetCount: command.targets.count
            )
            defer { lifecycleWatchdog.end(token) }
            let began = DispatchTime.now().uptimeNanoseconds
            let result = transition(command)
            recordCommandResult(command, result: result, began: began, phase: "output_switch_transition")
            // A rebuild waiting for the new output to settle keeps the guard;
            // the retry, or the hold's own deadline, releases it.
            lifecycleWatchdog.updateStage("release_switch_guard", token: token)
            if !outputSwitchStabilityHold.isHolding { releaseOutputSwitchMuteGuard() }
            completion(result)
        }
    }

    func cancelOutputSwitch(revision: UInt64) {
        lifecycleQueue.async { [self] in
            guard isCurrent(revision: revision) else {
                return
            }
            let token = lifecycleWatchdog.begin(phase: "cancel_output_switch", stage: "release_switch_guard", revision: revision)
            defer { lifecycleWatchdog.end(token) }
            releaseOutputSwitchMuteGuard()
        }
    }

    /// Retires the graph on the previous output as soon as the system default
    /// moves, instead of after the new route has settled. Releasing the tap's mute
    /// while an app starts IO on the new output stalled that start: when AirPods
    /// went back in, Music's resume hung until its play command timed out (about
    /// 9 s) whenever the old speaker graph came down during Music's start, which
    /// begins about 0.4 s after the buds reappear. Explicit app routes keep their
    /// protected path through the regular transition.
    func submitEarlyRetirement(revision: UInt64, outputDeviceUID: String?) {
        lifecycleQueue.async { [self] in
            guard isCurrent(revision: revision), let old = engine, old.outputDeviceUID != outputDeviceUID,
                  latestRouteCommand?.targets.contains(where: { $0.outputDeviceUIDs != nil }) != true else {
                return
            }
            let token = lifecycleWatchdog.begin(phase: "early_retirement", stage: "unity_handoff", revision: revision)
            defer { lifecycleWatchdog.end(token) }
            DiagnosticLog.shared.record("mixer", "early_retirement", fields: ["revision": String(revision)])
            engine = nil
            prepareForUnityHandoff(old)
            lifecycleWatchdog.updateStage("retire_wait", token: token)
            enqueueRetirement(old)
            _ = waitForPendingAggregateRemoval()
        }
    }

    /// Subscriber to `OutputRouteIntentPublisher`. Mutes the processed apps, then
    /// releases every process tap, aggregate device, and IOProc before the system
    /// default output is changed. Keeping the old Bluetooth-backed aggregate alive
    /// during the write lets Bluetooth Smart Routing claim the route again.
    ///
    /// The selector waits on `release` only for a bounded time and switches even
    /// if this fails; the mixer then rebuilds through the regular route-change
    /// path. Nothing here can veto or cancel the user's device switch.
    func outputRouteWillChange(_ intent: OutputRouteIntent, release: OutputRouteRelease) {
        let revision = intent.revision
        let completion: @Sendable (AppMixerResult) -> Void = { result in
            release.resolve(released: result == .applied)
        }
        lifecycleQueue.async { [self] in
            guard isCurrent(revision: revision) else {
                completion(.superseded)
                return
            }
            let token = lifecycleWatchdog.begin(
                phase: "output_quiesce",
                stage: "mute_guard",
                revision: revision,
                targetCount: intent.processedAudioObjectIDs.count
            )
            defer { lifecycleWatchdog.end(token) }

            // A switch made while the previous one is still settling hands its
            // guard over: the new guard mutes first, then the old one stops.
            // Stopping first left a gap with neither guard nor graph, so the
            // apps played a moment at their native level.
            let previousGuard = takeOutputSwitchMuteGuardForHandover()
            DiagnosticLog.shared.record("mixer", "output_quiesce_started", fields: ["revision": String(revision)])
            let engineToRetire = engine
            let guardedAudioObjectIDs = Set(
                (engineToRetire?.tappedObjects ?? []) + intent.processedAudioObjectIDs
            )
            if !guardedAudioObjectIDs.isEmpty, #available(macOS 14.4, *) {
                outputSwitchMuteGuard = ProcessTapMuteGuard(
                    audioObjectIDs: guardedAudioObjectIDs.sorted()
                )
            }
            if let previousGuard { finishOutputSwitchGuardHandover(previousGuard) }

            if outputSwitchMuteGuard == nil {
                lifecycleWatchdog.updateStage("unity_handoff", token: token)
                prepareForUnityHandoff(engineToRetire)
            }

            guard isCurrent(revision: revision) else {
                completion(.superseded)
                return
            }

            engine = nil
            if let engineToRetire {
                lifecycleWatchdog.updateStage("enqueue_retirement", token: token)
                enqueueRetirement(engineToRetire)
            }

            let deadline = DispatchTime.now().uptimeNanoseconds
                &+ Self.outputSwitchQuiescenceTimeoutNanoseconds
            pollForOutputSwitchQuiescence(
                revision: revision,
                deadline: deadline,
                completion: completion
            )
        }
    }

    func handleAudioServiceRestarted(revision: UInt64) {
        noteLatestCommand(revision: revision)
        noteProcessOutputStateChanged()
        lifecycleQueue.async { [self] in
            let token = lifecycleWatchdog.begin(phase: "service_restarted", stage: "reset_state", revision: revision)
            defer { lifecycleWatchdog.end(token) }
            pruneCompletedRetirements()
            let abandonedBefore = abandonedRetirements.count
            abandonedRetirements.removeAll { $0.retryCleanupAfterServiceRestart() }
            abandonedRetirementCounter.store(abandonedRetirements.count, ordering: .releasing)
            DiagnosticLog.shared.record("mixer", "service_restarted_reset", fields: [
                "revision": String(revision),
                "hadEngine": String(engine != nil),
                "pendingRetirements": String(pendingRetirements.count),
                "abandonedCleaned": String(abandonedBefore - abandonedRetirements.count),
                "abandonedRemaining": String(abandonedRetirements.count),
            ])
            latestRouteCommand = nil
            cleanupMemberRecovery(activeIDs: [])
            admittedTargetIDs.removeAll()
            outputtingTargets.removeAll()
            lastOutputAt.removeAll()
            cachedSpectra.removeAll()
            cachedOutputtingRevision = .max
            cachedOutputtingObjects.removeAll()
            cachedOutputtingTargets.removeAll()
            cachedOutputtingReadAt = 0
            outputSwitchStabilityHold.reset()
            outputSwitchFadeInTargetIDs.removeAll()
            if let guardTap = outputSwitchMuteGuard {
                guardTap.stop()
                outputSwitchMuteGuard = nil
            }
            if let guardTap = routingMuteGuard {
                guardTap.stop()
                routingMuteGuard = nil
                routingGuardObjects = []
            }
            if let old = engine {
                engine = nil
                enqueueRetirement(old)
            }
            pruneCompletedRetirements()
            updateActiveMixerWorkFlag()
        }
    }

    func stopAll() {
        latestCommandRevision.wrappingIncrement(ordering: .releasing)
        lifecycleQueue.async { [self] in
            let token = lifecycleWatchdog.begin(phase: "stop_all", stage: "stop_all")
            defer { lifecycleWatchdog.end(token) }
            stopAllNow()
        }
    }

    private func probeSystemAudioPermissionOnLifecycleQueue() async -> Bool {
        await withCheckedContinuation { continuation in
            lifecycleQueue.async { [self] in
                let token = lifecycleWatchdog.begin(phase: "permission_probe", stage: "create_tap")
                defer { lifecycleWatchdog.end(token) }
                continuation.resume(returning: probeSystemAudioPermission())
            }
        }
    }

    private func probeSystemAudioPermission() -> Bool {
        guard #available(macOS 14.4, *) else {
            return false
        }

        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        tapDescription.name = "MacMix Permission Request"
        tapDescription.muteBehavior = .unmuted
        tapDescription.isPrivate = true

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(tapDescription, &tapID)

        guard status == noErr, tapID != kAudioObjectUnknown else {
            return false
        }

        AudioHardwareDestroyProcessTap(tapID)
        return true
    }

    private func recordCommandResult(_ command: AppMixerCommand, result: AppMixerResult, began: UInt64, phase: String) {
        let elapsed = (DispatchTime.now().uptimeNanoseconds - began) / 1_000_000
        DiagnosticCounters.shared.increment("mixer_commands")
        DiagnosticCounters.shared.increment("mixer_command_ms", by: elapsed)
        if result != .applied || elapsed > 100 || phase != "reconcile" {
            let outcome = switch result {
            case .applied: "applied"
            case .failed: "failed"
            case .superseded: "superseded"
            case .deferred: "deferred"
            }
            DiagnosticLog.shared.record("mixer", "command_result", level: result == .failed ? "error" : "info", fields: [
                "phase": phase, "revision": String(command.revision), "routeGeneration": String(command.routeGeneration),
                "result": outcome, "durationMs": String(elapsed), "targetCount": String(command.targets.count)])
        }
    }

    private func reconcile(_ command: AppMixerCommand) -> AppMixerResult {
        guard isCurrent(command) else {
            return .superseded
        }

        latestRouteCommand = command
        return reconcileWithOutputHealth(command)
    }

    private func transition(_ command: AppMixerCommand) -> AppMixerResult {
        guard isCurrent(command) else {
            return .superseded
        }

        latestRouteCommand = command
        return reconcileWithOutputHealth(command)
    }

    private func reconcileWithOutputHealth(_ command: AppMixerCommand) -> AppMixerResult {
        let processing = admittedTargets(command.targets)
        admittedTargetIDs = Set(processing.map(\.id))
        var targets = command.targets
        if !processing.isEmpty, let uid = command.outputDeviceUID {
            let uids = Set(processing.flatMap { $0.outputDeviceUIDs ?? [uid] }).sorted()
            let sharedHealth = OutputRouteHealth.read(uids: uids)
            guard isCurrent(command) else { return .superseded }
            for target in processing {
                let health = sharedHealth.selecting(target.outputDeviceUIDs ?? [uid])
                guard isCurrent(command) else { return .superseded }
                let state = memberOutputRecovery[target.id] ?? MemberOutputRecovery()
                let initialHealthy = state.health == nil && state.budget.key.isEmpty && health.ready
                let notified = (state.monitor?.revision.load(ordering: .relaxed) ?? 0) != 0
                let changedExistingDevice = state.health?.deviceSignatures.contains { entry in
                    health.deviceSignatures[entry.key].map { $0 != entry.value } == true
                } ?? false
                // Compare only shared devices: a user adding/removing a healthy
                // destination still uses the existing overlap replacement path.
                let invalidated = notified || changedExistingDevice
                if state.health != health || invalidated {
                    DiagnosticLog.shared.record("route", "output_health_changed", fields: [
                        "appInstance": DiagnosticLog.shared.anonymous(target.id),
                        "reason": state.health?.deviceIDs != health.deviceIDs ? "device_instance" :
                            (state.health?.objects != health.objects ? "stream_set" : "stream_format_or_availability"),
                        "objects": health.objects.map(String.init).joined(separator: ","),
                        "ready": String(health.ready), "revision": String(command.revision)])
                    state.invalidated = state.invalidated || invalidated || !health.ready
                    state.health = health
                    state.monitor = OutputRouteHealthMonitor(objects: health.objects)
                    state.generation &+= 1
                }
                let key = health.signature + ":event=\(state.generation):objects="
                    + target.audioObjectIDs.sorted().map(String.init).joined(separator: ",")
                state.budget.observe(key, now: ProcessInfo.processInfo.systemUptime, waitForStability: !initialHealthy)
                memberOutputRecovery[target.id] = state
                if let selected = target.outputDeviceUIDs, let index = targets.firstIndex(where: { $0.id == target.id }) {
                    // Keep healthy destinations of this app; [] remains an explicit
                    // silent route and is never changed into follow-system (nil).
                    targets[index].outputDeviceUIDs = selected.filter { health.readyDeviceUIDs.contains($0) }
                }
            }
        }
        let result = reconcileCurrentRoute(command, targets: targets)
        guard isCurrent(command) else { releaseSupersededGuards(); return .superseded }
        if result == .failed {
            releaseOutputSwitchMuteGuard()
            releaseRoutingMuteGuard()
        }
        return result
    }

    private func admittedTargets(_ targets: [AppMixTarget]) -> [AppMixTarget] {
        let now = ProcessInfo.processInfo.systemUptime
        let candidates = targets.filter { $0.requiresProcessing || meterSubscriptions[$0.id]?.isEmpty == false }
        let candidateIDs = Set(candidates.map(\.id))
        outputtingTargets = readOutputtingTargets(candidates)
        lastOutputAt = lastOutputAt.filter { candidateIDs.contains($0.key) }
        for id in outputtingTargets { lastOutputAt[id] = now }
        let group = engine as? AppGainEngineGroup
        return candidates.filter { target in
            let hasMember = group?.members[target.id] != nil
            let admitted = WarmGraphPolicy.admits(soundNeutral: target.isSoundNeutralWarm,
                metering: meterSubscriptions[target.id]?.isEmpty == false, hasMember: hasMember,
                outputting: outputtingTargets.contains(target.id), lastOutputAt: lastOutputAt[target.id], now: now)
            if hasMember, !admitted {
                DiagnosticLog.shared.record("mixer", "warm_graph_released", fields: [
                    "appInstance": DiagnosticLog.shared.anonymous(target.id), "reason": "idle"])
            }
            return admitted
        }
    }

    // A newer revision is queued behind this one and reconciles from the graphs
    // built so far. Retiring the whole group here would restart every playing
    // app on each superseded edit, e.g. while dragging an idle app's slider.
    private func releaseSupersededGuards() {
        // During a device switch the queued command takes the switch guard over:
        // a newer switch hands it over and a reconcile builds and then releases
        // it. Releasing here let apps play unprocessed until that happened, so
        // keep it under the bounded hold, which still fails open on its own.
        holdOutputSwitchMuteGuardForStability()
        // Fail open to native playback instead of leaving a mute-only tap behind.
        releaseRoutingMuteGuard()
    }

    private func reconcileCurrentRoute(_ command: AppMixerCommand, targets requestedTargets: [AppMixTarget]) -> AppMixerResult {
        pendingRetirements.removeAll(where: \.isComplete)
        defer {
            routingGraphActive.store(
                engine != nil
                    || pendingRetirements.contains { !$0.isComplete }
                    || !meterSubscriptions.isEmpty
                    || !memberOutputRecovery.isEmpty
                    || !admittedTargetIDs.isEmpty,
                ordering: .releasing
            )
        }
        guard isCurrent(command) else { return .failed }
        var targets = requestedTargets.filter { !$0.audioObjectIDs.isEmpty }
        // Confirm again on the serialized lifecycle queue, not only in the UI
        // snapshot. A changed receiver is an offline destination, never fallback.
        targets = targets.map { target in
            var target = target
            if let uids = target.outputDeviceUIDs {
                target.outputDeviceUIDs = AirPlayOutputRoute.validatedUIDs(uids, routes: target.airPlayRoutes)
            }
            return target
        }
        if engine == nil, let systemUID = command.outputDeviceUID {
            targets = targets.map { target in
                var processingTarget = target
                if target.airPlayRoutes.isEmpty, let selected = target.outputDeviceUIDs,
                   RoutedAudioLayout.canKeepNativeOutput(processIDs: target.audioObjectIDs,
                       selectedUIDs: selected, systemUID: systemUID) {
                    processingTarget.outputDeviceUIDs = nil
                }
                return processingTarget
            }
        }
        let activeTargets = targets.filter { admittedTargetIDs.contains($0.id) }
        guard !activeTargets.isEmpty else {
            if let old = engine {
                engine = nil
                prepareForUnityHandoff(old)
                enqueueRetirement(old)
                guard waitForPendingAggregateRemoval(command: command) else { return .failed }
            }
            cleanupMemberRecovery(activeIDs: [])
            return releaseRoutingMuteGuard() ? .applied : .failed
        }
        guard Self.isSupported, let outputDeviceUID = command.outputDeviceUID else { return .failed }
        if let old = engine, old.outputDeviceUID != outputDeviceUID {
            guard protectRoutingProcesses(old.tappedObjects) else { return .failed }
            engine = nil
            enqueueRetirement(old)
            guard waitForPendingAggregateRemoval(command: command), isCurrent(command) else { return .failed }
        }
        guard waitForPendingAggregateRemoval(command: command), isCurrent(command) else { return .failed }
        let group = (engine as? AppGainEngineGroup) ?? AppGainEngineGroup(outputDeviceUID: outputDeviceUID)
        engine = group
        let activeIDs = Set(activeTargets.map(\.id))
        for (id, member) in group.members where !activeIDs.contains(id) {
            group.members.removeValue(forKey: id)
            cachedSpectra.removeValue(forKey: id)
            // Only this app leaves the graph; other apps keep their IO callbacks.
            prepareForUnityHandoff(member)
            enqueueRetirement(member)
        }
        cleanupMemberRecovery(activeIDs: activeIDs)
        var deferred = false
        var failed = false
        // Deferred only because the new output is still settling, not after a failure.
        var waitsForStability = false
        var deferredOtherwise = false
        for target in activeTargets {
            guard isCurrent(command) else { return .superseded }
            let state = memberOutputRecovery[target.id] ?? MemberOutputRecovery()
            if target.outputDeviceUIDs != nil,
               (state.invalidated || state.profileChanged || group.members[target.id] == nil) {
                guard protectMemberRoute(target) else { failed = true; continue }
            }
            if state.invalidated || state.profileChanged {
                retireMember(target.id, group: group)
                state.invalidated = false
                if state.profileChanged {
                    state.profileChanged = false
                    // Avoid playing two copies while the old helper mirror closes.
                    guard waitForPendingAggregateRemoval(command: command) else { return .failed }
                }
            }
            let now = ProcessInfo.processInfo.systemUptime
            if let member = group.members[target.id], let aggregate = member.aggregateDeviceIDs.first,
               let reason = state.stall.observe(graph: aggregate, frames: member.renderedFrames,
                   outputting: outputtingTargets.contains(target.id),
                   // A silent offline route has no physical output and never renders.
                   deviceReady: !member.physicalOutputUIDs.isEmpty
                       && Set(member.physicalOutputUIDs).isSubset(of: state.health?.readyDeviceUIDs ?? []),
                   subdevicesActive: member.hasActiveOutputSubdevices, now: now) {
                let rebuilds = state.stallLimiter.canRebuild(now: now)
                DiagnosticLog.shared.record("mixer", "output_stall_detected", level: "error", fields: [
                    "appInstance": DiagnosticLog.shared.anonymous(target.id), "reason": reason,
                    "aggregate": String(aggregate), "stalledMs": String(Int(state.stall.stalledFor(now: now) * 1000)),
                    "explicitRoute": String(target.outputDeviceUIDs != nil), "rebuild": String(rebuilds)])
                // Explicit routes keep the app muted; following the system fails open.
                if target.outputDeviceUIDs != nil {
                    guard protectMemberRoute(target) else { failed = true; continue }
                }
                retireMember(target.id, group: group)
                if rebuilds {
                    state.stallLimiter.began(now: now)
                    state.verifiesRender = true
                } else {
                    state.stallLimiter.exhaust(now: now)
                    DiagnosticLog.shared.record("mixer", target.outputDeviceUIDs == nil ? "output_stall_failopen" : "output_stall_muted",
                        level: "error", fields: ["appInstance": DiagnosticLog.shared.anonymous(target.id),
                            "retryInMs": String(Int((state.stallLimiter.holdUntil - now) * 1000))])
                }
            }
            if group.members[target.id] == nil, state.stallLimiter.isHolding(now: now) {
                if state.lastDeferral != "stall_backoff" {
                    DiagnosticLog.shared.record("mixer", "output_recovery_deferred", fields: [
                        "appInstance": DiagnosticLog.shared.anonymous(target.id),
                        "reason": "stall_backoff", "attempts": String(state.stallLimiter.attempts.count)])
                    state.lastDeferral = "stall_backoff"
                }
                deferred = true
                deferredOtherwise = true
                continue
            }
            if group.members[target.id] == nil {
                let ready = target.outputDeviceUIDs != nil || state.health?.ready == true
                guard !SharedProcessTapGainEngine.isInitializationCleanupPending,
                      state.budget.canAttempt(ready: ready, now: ProcessInfo.processInfo.systemUptime) else {
                    let reason = !ready ? "output_unavailable" :
                        (SharedProcessTapGainEngine.isInitializationCleanupPending ? "cleanup_pending" :
                            (state.budget.failures >= 4 ? "retry_exhausted" : "stability_or_backoff"))
                    if state.lastDeferral != reason {
                        DiagnosticLog.shared.record("mixer", "output_recovery_deferred", fields: [
                            "appInstance": DiagnosticLog.shared.anonymous(target.id),
                            "reason": reason, "attempts": String(state.budget.failures)])
                        state.lastDeferral = reason
                    }
                    deferred = true
                    if reason == "stability_or_backoff", state.budget.failures == 0 {
                        waitsForStability = true
                    } else {
                        deferredOtherwise = true
                    }
                    continue
                }
            }
            state.lastDeferral = nil
            if !reconcileMember(target, group: group, command: command) {
                guard isCurrent(command) else { return .superseded }
                state.budget.failed(now: ProcessInfo.processInfo.systemUptime)
                DiagnosticLog.shared.record("mixer", "output_rebuild_failed", level: "error", fields: [
                    "appInstance": DiagnosticLog.shared.anonymous(target.id),
                    "attempt": String(state.budget.failures), "revision": String(command.revision)])
                // A failed member must never take healthy members down with it.
                if target.outputDeviceUIDs == nil || protectMemberRoute(target) {
                    retireMember(target.id, group: group)
                }
                deferred = true
                deferredOtherwise = true
                continue
            }
            if state.verifiesRender {
                state.verifiesRender = false
                let began = ProcessInfo.processInfo.systemUptime
                if let member = group.members[target.id], waitForRender(member, command: command) {
                    state.stallLimiter.succeeded()
                    DiagnosticLog.shared.record("mixer", "output_stall_recovered", fields: [
                        "appInstance": DiagnosticLog.shared.anonymous(target.id),
                        "verifyMs": String(Int((ProcessInfo.processInfo.systemUptime - began) * 1000))])
                } else {
                    guard isCurrent(command) else { return .superseded }
                    state.stallLimiter.failed(now: ProcessInfo.processInfo.systemUptime)
                    DiagnosticLog.shared.record("mixer", "output_stall_rebuild_silent", level: "error", fields: [
                        "appInstance": DiagnosticLog.shared.anonymous(target.id),
                        "attempts": String(state.stallLimiter.attempts.count)])
                    if target.outputDeviceUIDs == nil || protectMemberRoute(target) {
                        retireMember(target.id, group: group)
                    }
                    deferred = true
                    deferredOtherwise = true
                    continue
                }
            }
            _ = releaseMemberRouteGuard(target.id)
        }
        applyMeterSubscriptions()
        if group.members.isEmpty { engine = nil }
        if waitsForStability, !deferredOtherwise, !failed {
            holdOutputSwitchMuteGuardForStability()
        } else {
            releaseOutputSwitchMuteGuard()
        }
        if !releaseRoutingMuteGuard() { failed = true }
        if failed { return .failed }
        if deferred { return probeSystemAudioPermission() ? .deferred : .failed }
        return .applied
    }

    private func reconcileMember(_ target: AppMixTarget, group: AppGainEngineGroup, command: AppMixerCommand) -> Bool {
        guard isCurrent(command) else { return false }
        if let current = group.members[target.id] {
            current.silenceChangedAirPlayReceivers()
            if !current.updateGraphIfPossible([target], validatesFormat: !command.equalizerParametersOnly) {
                if current.canOverlapRoutingReplacement {
                    guard let replacement = replacementRoutingGraphWhilePlaying(current,
                        targets: [target], command: command) else { return false }
                    group.members[target.id] = replacement
                } else {
                    guard rebuildMember(target, current: current, group: group, command: command) else { return false }
                }
            }
        } else {
            if target.outputDeviceUIDs?.isEmpty == true {
                guard protectRoutingProcesses(target.audioObjectIDs) else { return false }
            }
            // A new app gets its own tap/aggregate. Never rebuild a playing
            // app's graph merely to append a new input stream.
            // After a device switch the first sound on the new device ramps in
            // from silence rather than starting mid-waveform at full level.
            let fadesIn = outputSwitchMuteGuard != nil
            guard let added = SharedProcessTapGainEngine(targets: [target],
                startsAtTargetGain: true, outputDeviceUID: group.outputDeviceUID,
                initialOutputGain: fadesIn ? 0 : 1) else { return false }
            group.members[target.id] = added
            if fadesIn { outputSwitchFadeInTargetIDs.insert(target.id) }
        }
        group.setGain(clampedGain(target.volume), for: target.id)
        group.setEqualizer(target.equalizerGains, toneGains: target.equalizerToneGains, for: target.id)
        return isCurrent(command)
    }

    private func retireMember(_ id: String, group: AppGainEngineGroup) {
        if let old = group.members.removeValue(forKey: id) { enqueueRetirement(old) }
        cachedSpectra.removeValue(forKey: id)
    }

    private func protectMemberRoute(_ target: AppMixTarget) -> Bool {
        let objects = Set(target.audioObjectIDs).sorted()
        if objects == memberRouteGuardObjects[target.id], memberRouteMuteGuards[target.id] != nil { return true }
        guard let next = ProcessTapMuteGuard(audioObjectIDs: objects) else { return false }
        guard releaseMemberRouteGuard(target.id) else {
            // Retain ownership if HAL has not stopped the replacement guard either.
            next.stop()
            if !next.isStopped { pendingMemberRouteGuards.append(next) }
            return false
        }
        memberRouteMuteGuards[target.id] = next
        memberRouteGuardObjects[target.id] = objects
        return true
    }

    @discardableResult
    private func releaseMemberRouteGuard(_ id: String) -> Bool {
        guard let guardTap = memberRouteMuteGuards[id] else { return true }
        guardTap.stop()
        guard guardTap.isStopped else { return false }
        memberRouteMuteGuards.removeValue(forKey: id)
        memberRouteGuardObjects.removeValue(forKey: id)
        return true
    }

    private func cleanupMemberRecovery(activeIDs: Set<String>) {
        for id in Array(memberOutputRecovery.keys) where !activeIDs.contains(id) {
            memberOutputRecovery.removeValue(forKey: id)
        }
        for id in Array(memberRouteMuteGuards.keys) where !activeIDs.contains(id) {
            _ = releaseMemberRouteGuard(id)
        }
        pendingMemberRouteGuards.removeAll { guardTap in
            guardTap.stop()
            return guardTap.isStopped
        }
    }

    private func protectRoutingProcesses(_ objects: [AudioObjectID]) -> Bool {
        let requested = Set(objects + routingGuardObjects).sorted()
        guard !requested.isEmpty, requested != routingGuardObjects else { return true }
        guard let next = ProcessTapMuteGuard(audioObjectIDs: requested) else { return false }
        guard releaseRoutingMuteGuard() else { next.stop(); return false }
        routingMuteGuard = next
        routingGuardObjects = requested
        return true
    }

    private func rebuildMember(_ target: AppMixTarget, current: SharedProcessTapGainEngine,
                               group: AppGainEngineGroup, command: AppMixerCommand) -> Bool {
        guard protectRoutingProcesses(current.tappedObjects + target.audioObjectIDs) else { return false }
        group.members.removeValue(forKey: target.id)
        enqueueRetirement(current)
        guard waitForPendingAggregateRemoval(command: command), isCurrent(command),
              let replacement = SharedProcessTapGainEngine(targets: [target], startsAtTargetGain: true,
                  outputDeviceUID: group.outputDeviceUID) else { return false }
        group.members[target.id] = replacement
        return true
    }

    /// Keep the current graph rendering while the replacement opens its devices
    /// and warms its own filters. Device-set edits must not use the stop/start path.
    private func replacementRoutingGraphWhilePlaying(
        _ current: SharedProcessTapGainEngine,
        targets: [AppMixTarget], command: AppMixerCommand
    ) -> SharedProcessTapGainEngine? {
        guard let replacement = SharedProcessTapGainEngine(targets: targets,
            startsAtTargetGain: true, outputDeviceUID: current.outputDeviceUID,
            initialOutputGain: 0, preferredClockUID: current.primaryRoutedDeviceUID) else { return nil }

        let beganWarmup = Date()
        let warmupDeadline = beganWarmup.addingTimeInterval(1)
        while Date() < warmupDeadline, isCurrent(command) {
            // The real callback must have run, not merely AudioDeviceStart. Give
            // Bluetooth outputs time to prime without silencing existing devices.
            if replacement.renderedFrames >= 4096,
               Date().timeIntervalSince(beganWarmup) >= 0.3 { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        guard isCurrent(command), replacement.renderedFrames >= 4096 else {
            enqueueRetirement(replacement) // Still silent; current graph is untouched.
            return nil
        }

        // Linear complementary ramps keep correlated audio on a shared device at
        // unity. Fading app gain before its limiter would change the EQ sound.
        // Independent frame counters can be a buffer apart and briefly sum above
        // unity. Both envelopes now refer to the same output host-time interval.
        let fadeStart = MacMixAudioOutputFadeStartTime(0.1)
        current.scheduleOutputGain(from: 1, to: 0, start: fadeStart)
        replacement.scheduleOutputGain(from: 0, to: 1, start: fadeStart)
        let earliestRetirement = DispatchTime.now().uptimeNanoseconds + 160_000_000
        let fadeDeadline = Date().addingTimeInterval(0.5)
        while Date() < fadeDeadline {
            if replacement.renderedOutputGain >= 0.999, current.renderedOutputGain <= 0.001,
               DispatchTime.now().uptimeNanoseconds >= earliestRetirement { break }
            Thread.sleep(forTimeInterval: 0.005)
        }
        guard replacement.renderedOutputGain >= 0.999, current.renderedOutputGain <= 0.001 else {
            current.setOutputGain(1)
            replacement.setOutputGain(0)
            let restoreDeadline = Date().addingTimeInterval(0.15)
            while Date() < restoreDeadline, current.renderedOutputGain < 0.999 {
                Thread.sleep(forTimeInterval: 0.005)
            }
            enqueueRetirement(replacement)
            return nil
        }

        // Complete an already-started fade even if a newer request arrived. The
        // queued command will then build from this live graph, with no silent gap.
        enqueueRetirement(current)
        return replacement
    }

    private func stopAllNow() {
        latestRouteCommand = nil
        cleanupMemberRecovery(activeIDs: [])
        admittedTargetIDs.removeAll()
        meterSubscriptions.removeAll()
        cachedSpectra.removeAll()
        cachedOutputtingRevision = .max
        cachedOutputtingObjects.removeAll()
        cachedOutputtingTargets.removeAll()
        cachedOutputtingReadAt = 0
        releaseOutputSwitchMuteGuard()
        releaseRoutingMuteGuard()
        if let engine {
            enqueueRetirement(engine)
        }

        engine = nil
        _ = waitForPendingAggregateRemoval()
        pruneCompletedRetirements()
        updateActiveMixerWorkFlag()
    }

    private func readOutputtingTargets(_ targets: [AppMixTarget]) -> Set<String> {
        let revision = processOutputStateRevision.load(ordering: .acquiring)
        let now = ProcessInfo.processInfo.systemUptime
        let queriedObjects = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.audioObjectIDs) })
        if revision == cachedOutputtingRevision,
           queriedObjects == cachedOutputtingObjects,
           now - cachedOutputtingReadAt < 4.0 {
            return cachedOutputtingTargets
        }

        var objectStatus: [AudioObjectID: Bool] = [:]
        let active = Set(targets.filter { target in
            target.audioObjectIDs.contains { objectID in
                if let cached = objectStatus[objectID] {
                    return cached
                }
                let running = OutputRouteHealth.uintProperty(objectID, kAudioProcessPropertyIsRunningOutput) == 1
                objectStatus[objectID] = running
                return running
            }
        }.map(\.id))
        cachedOutputtingRevision = revision
        cachedOutputtingObjects = queriedObjects
        cachedOutputtingTargets = active
        cachedOutputtingReadAt = now
        return active
    }

    /// A rebuilt graph counts only after its real IO callback has rendered.
    private func waitForRender(_ member: SharedProcessTapGainEngine, command: AppMixerCommand) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        while ProcessInfo.processInfo.systemUptime < deadline, isCurrent(command) {
            if member.renderedFrames >= 4096 { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return member.renderedFrames >= 4096 && isCurrent(command)
    }

    /// Ramps members built during an output switch from 0 to unity. Runs on
    /// every path that releases the switch guard, so no member is left silent.
    private func fadeInMembersBuiltDuringOutputSwitch() {
        guard !outputSwitchFadeInTargetIDs.isEmpty else { return }
        defer { outputSwitchFadeInTargetIDs.removeAll() }
        let group = engine as? AppGainEngineGroup
        let members = outputSwitchFadeInTargetIDs.compactMap { group?.members[$0] }
        guard !members.isEmpty else { return }
        // Start the ramp on rendered audio, not before the device's IO runs.
        // A member that never renders here simply starts at unity later.
        let deadline = ProcessInfo.processInfo.systemUptime + Self.outputSwitchFadeInRenderWaitSeconds
        while ProcessInfo.processInfo.systemUptime < deadline,
              members.contains(where: { $0.renderedFrames == 0 }) {
            Thread.sleep(forTimeInterval: 0.005)
        }
        let start = MacMixAudioOutputFadeStartTime(0)
        for member in members { member.scheduleOutputGain(from: 0, to: 1, start: start) }
        DiagnosticLog.shared.record("mixer", "output_switch_fade_in", fields: [
            "members": String(members.count),
            "rendering": String(members.filter { $0.renderedFrames > 0 }.count)])
    }

    private func releaseOutputSwitchMuteGuard() {
        outputSwitchStabilityHold.reset()
        fadeInMembersBuiltDuringOutputSwitch()
        guard let outputSwitchMuteGuard else {
            return
        }

        if Self.stopMuteGuard(outputSwitchMuteGuard) {
            self.outputSwitchMuteGuard = nil
        }
        DiagnosticLog.shared.record("mixer", "output_switch_mute_guard_release",
            level: self.outputSwitchMuteGuard == nil ? "info" : "error",
            fields: ["released": String(self.outputSwitchMuteGuard == nil)])
    }

    /// Detaches the current switch guard so a new switch can mute before it
    /// stops. Pending fade-ins belong to the graph that switch retires.
    private func takeOutputSwitchMuteGuardForHandover() -> ProcessTapMuteGuard? {
        outputSwitchStabilityHold.reset()
        outputSwitchFadeInTargetIDs.removeAll()
        defer { outputSwitchMuteGuard = nil }
        return outputSwitchMuteGuard
    }

    private func finishOutputSwitchGuardHandover(_ previous: ProcessTapMuteGuard) {
        let released = Self.stopMuteGuard(previous)
        // Same ownership rule as member route guards: retry until HAL lets go.
        if !released { pendingMemberRouteGuards.append(previous) }
        DiagnosticLog.shared.record("mixer", "output_switch_mute_guard_handover",
            level: released ? "info" : "error",
            fields: ["released": String(released), "replaced": String(outputSwitchMuteGuard != nil)])
    }

    private static func stopMuteGuard(_ guardTap: ProcessTapMuteGuard) -> Bool {
        let deadline = Date().addingTimeInterval(0.8)
        while !guardTap.isStopped, Date() < deadline {
            guardTap.stop()
            if !guardTap.isStopped {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        return guardTap.isStopped
    }

    /// Keeps the switch guard while the first rebuild on the new output waits
    /// for it to settle, so processed apps stay silent instead of briefly
    /// playing without their volume and EQ. Bounded by `OutputSwitchStabilityHold`.
    private func holdOutputSwitchMuteGuardForStability() {
        guard outputSwitchMuteGuard != nil else {
            outputSwitchStabilityHold.reset()
            return
        }
        let wasHolding = outputSwitchStabilityHold.isHolding
        guard outputSwitchStabilityHold.holds(now: ProcessInfo.processInfo.systemUptime) else {
            DiagnosticLog.shared.record("mixer", "output_switch_hold_expired", level: "error", fields: [:])
            releaseOutputSwitchMuteGuard()
            return
        }
        guard !wasHolding, let deadline = outputSwitchStabilityHold.deadline else { return }
        DiagnosticLog.shared.record("mixer", "output_switch_hold_started", fields: [
            "limitMs": String(Int(OutputSwitchStabilityHold.limit * 1000))])
        lifecycleQueue.asyncAfter(deadline: .now() + OutputSwitchStabilityHold.limit) { [self] in
            // Only this hold: a later switch starts its own window.
            guard outputSwitchStabilityHold.deadline == deadline else { return }
            DiagnosticLog.shared.record("mixer", "output_switch_hold_expired", level: "error", fields: [:])
            releaseOutputSwitchMuteGuard()
        }
    }

    @discardableResult
    private func releaseRoutingMuteGuard() -> Bool {
        let hadGuard = routingMuteGuard != nil
        let deadline = Date().addingTimeInterval(0.8)
        while routingMuteGuard?.isStopped == false, Date() < deadline {
            routingMuteGuard?.stop()
            if routingMuteGuard?.isStopped == false { Thread.sleep(forTimeInterval: 0.02) }
        }
        if routingMuteGuard?.isStopped != false {
            routingMuteGuard = nil
            routingGuardObjects = []
        }
        if hadGuard {
            DiagnosticLog.shared.record("mixer", "routing_mute_guard_release",
                level: routingMuteGuard == nil ? "info" : "error",
                fields: ["released": String(routingMuteGuard == nil)])
        }
        return routingMuteGuard == nil
    }

    private func clampedGain(_ volume: Double) -> Float {
        Float(max(0, min(Double(Self.maximumGain), volume)))
    }

    private func isCurrent(_ command: AppMixerCommand) -> Bool {
        isCurrent(revision: command.revision)
    }

    private func isCurrent(revision: UInt64) -> Bool {
        latestCommandRevision.load(ordering: .acquiring) == revision
    }

    private func recordAbandonedRetirement(_ retirement: AppGainEngineRetirement) {
        if !abandonedRetirements.contains(where: { $0 === retirement }) {
            if abandonedRetirements.count >= 32 {
                abandonedRetirements.removeFirst()
            }
            abandonedRetirements.append(retirement)
        }
        abandonedRetirementCounter.store(abandonedRetirements.count, ordering: .releasing)
    }

    fileprivate func recordAbandonedRetirementFromAnyQueue(_ retirement: AppGainEngineRetirement) {
        lifecycleQueue.async { [self] in
            recordAbandonedRetirement(retirement)
        }
    }

    private func pruneCompletedRetirements() {
        for retirement in pendingRetirements where retirement.isComplete && retirement.isAbandoned {
            recordAbandonedRetirement(retirement)
        }
        pendingRetirements.removeAll(where: \.isComplete)
        abandonedRetirementCounter.store(abandonedRetirements.count, ordering: .releasing)
    }

    private func enqueueRetirement(_ engine: any AppGainEngine) {
        DiagnosticLog.shared.record("mixer", "graph_retirement_queued", fields: [
            "aggregates": engine.aggregateDeviceIDs.map(String.init).joined(separator: ",")])
        let retirement = AppGainEngineRetirement(engine: engine) { [weak self] finished in
            guard let self else { return }
            self.lifecycleQueue.async {
                if finished.isAbandoned {
                    self.recordAbandonedRetirement(finished)
                }
                self.pruneCompletedRetirements()
                self.updateActiveMixerWorkFlag()
            }
        }
        pendingRetirements.append(retirement)
        updateActiveMixerWorkFlag()
        retirement.start(on: retirementQueue)
    }

    private func prepareForUnityHandoff(_ engine: (any AppGainEngine)?) {
        guard let engine else {
            return
        }

        engine.setAllGains(1)

        let deadline = Date().addingTimeInterval(Self.maximumGainHandoffDuration)
        while Date() < deadline {
            if engine.hasRenderedAllGains(1) {
                return
            }

            Thread.sleep(forTimeInterval: 0.002)
        }
    }

    private func pollForOutputSwitchQuiescence(
        revision: UInt64,
        deadline: UInt64,
        completion: @escaping @Sendable (AppMixerResult) -> Void
    ) {
        pruneCompletedRetirements()

        guard isCurrent(revision: revision) else {
            completion(.superseded)
            return
        }

        guard pendingRetirements.contains(where: { !$0.hasReleasedRoute }) else {
            completion(.applied)
            return
        }

        guard DispatchTime.now().uptimeNanoseconds < deadline else {
            completion(.failed)
            return
        }

        lifecycleQueue.asyncAfter(
            deadline: .now() + .nanoseconds(Int(Self.outputSwitchQuiescencePollNanoseconds))
        ) { [self] in
            pollForOutputSwitchQuiescence(
                revision: revision,
                deadline: deadline,
                completion: completion
            )
        }
    }

    private func waitForPendingAggregateRemoval(command: AppMixerCommand? = nil) -> Bool {
        guard !pendingRetirements.isEmpty else {
            return true
        }

        let deadline = Date().addingTimeInterval(0.8)
        while Date() < deadline {
            if let command, !isCurrent(command) {
                return false
            }

            pruneCompletedRetirements()
            if !pendingRetirements.contains(where: { !$0.shouldStopBlockingCommands }) {
                return true
            }

            Thread.sleep(forTimeInterval: 0.02)
        }

        return false
    }

}

private protocol AppGainEngine: AnyObject {
    nonisolated var tappedObjects: [AudioObjectID] { get }
    nonisolated var outputDeviceUID: String { get }
    nonisolated var isStopped: Bool { get }
    nonisolated var keepsRoutingPath: Bool { get }
    nonisolated var aggregateDeviceIDs: [AudioObjectID] { get }
    nonisolated func containsTarget(_ targetID: String) -> Bool
    nonisolated func updateGraphIfPossible(_ targets: [AppMixTarget], validatesFormat: Bool) -> Bool
    nonisolated func setGain(_ gain: Float, for targetID: String)
    nonisolated func setAllGains(_ gain: Float)
    nonisolated func setEqualizer(_ gains: [Double]?, toneGains: [Double]?, for targetID: String)
    nonisolated func setMetering(_ enabled: Bool, for targetID: String)
    nonisolated func spectrum(for targetID: String) -> [Float]?
    nonisolated func hasRenderedAllGains(_ gain: Float) -> Bool

    @discardableResult
    nonisolated func stop() -> AudioObjectID?
}

/// Lifecycle membership changes independently from each app's realtime graph.
nonisolated private final class AppGainEngineGroup: AppGainEngine {
    let outputDeviceUID: String
    var members: [String: SharedProcessTapGainEngine] = [:]
    init(outputDeviceUID: String) { self.outputDeviceUID = outputDeviceUID }
    var tappedObjects: [AudioObjectID] { members.values.flatMap(\.tappedObjects) }
    var aggregateDeviceIDs: [AudioObjectID] { members.values.flatMap(\.aggregateDeviceIDs) }
    var keepsRoutingPath: Bool { members.values.contains { $0.keepsRoutingPath } }
    var isStopped: Bool { members.values.allSatisfy(\.isStopped) }
    func containsTarget(_ id: String) -> Bool { members[id] != nil }
    func updateGraphIfPossible(_ targets: [AppMixTarget], validatesFormat: Bool) -> Bool {
        targets.allSatisfy { members[$0.id]?.updateGraphIfPossible([$0], validatesFormat: validatesFormat) == true }
    }
    func setGain(_ gain: Float, for id: String) { members[id]?.setGain(gain, for: id) }
    func setAllGains(_ gain: Float) { for member in members.values { member.setAllGains(gain) } }
    func setEqualizer(_ gains: [Double]?, toneGains: [Double]?, for id: String) {
        members[id]?.setEqualizer(gains, toneGains: toneGains, for: id)
    }
    func setMetering(_ enabled: Bool, for id: String) { members[id]?.setMetering(enabled, for: id) }
    func spectrum(for id: String) -> [Float]? { members[id]?.spectrum(for: id) }
    func hasRenderedAllGains(_ gain: Float) -> Bool { members.values.allSatisfy { $0.hasRenderedAllGains(gain) } }
    @discardableResult func stop() -> AudioObjectID? {
        var first: AudioObjectID?
        for member in members.values {
            if let id = member.stop(), first == nil { first = id }
        }
        return first
    }
}

nonisolated private final class AppGainEngineRetirement: @unchecked Sendable {
    private static let maximumCoordinationWaitNanoseconds: UInt64 = 750_000_000
    private static let maximumTeardownFastRetryNanoseconds: UInt64 = 5_000_000_000
    private static let maximumTeardownTotalRetryNanoseconds: UInt64 = 30_000_000_000
    private static let maximumDeviceDisappearanceWaitNanoseconds: UInt64 = 5_000_000_000
    private let engine: any AppGainEngine
    private let teardownCompletedAt = ManagedAtomic<UInt64>(0)
    private let stoppedSuccessfully = ManagedAtomic<Bool>(false)
    private let unblockedCommands = ManagedAtomic<Bool>(false)
    private let abandonedFlag = ManagedAtomic<Bool>(false)
    private let completed = ManagedAtomic<Bool>(false)
    private let completion: (@Sendable (AppGainEngineRetirement) -> Void)?

    init(engine: any AppGainEngine, completion: (@Sendable (AppGainEngineRetirement) -> Void)? = nil) {
        self.engine = engine
        self.completion = completion
    }

    var isComplete: Bool {
        completed.load(ordering: .acquiring)
    }

    var isAbandoned: Bool {
        abandonedFlag.load(ordering: .acquiring)
    }

    var hasReleasedRoute: Bool {
        stoppedSuccessfully.load(ordering: .acquiring)
            || teardownCompletedAt.load(ordering: .acquiring) > 0
    }

    var shouldStopBlockingCommands: Bool {
        if isComplete || unblockedCommands.load(ordering: .acquiring) {
            return true
        }

        let completedAt = teardownCompletedAt.load(ordering: .acquiring)
        guard completedAt > 0 else {
            return false
        }

        let elapsed = DispatchTime.now().uptimeNanoseconds &- completedAt
        return elapsed >= Self.maximumCoordinationWaitNanoseconds
    }

    func retryCleanupAfterServiceRestart() -> Bool {
        let aggregates = engine.aggregateDeviceIDs.sorted().map(String.init).joined(separator: ",")
        if !engine.isStopped {
            _ = engine.stop()
        }
        let stopped = engine.isStopped
        DiagnosticLog.shared.record("mixer", "abandoned_retirement_cleaned", level: stopped ? "info" : "error", fields: [
            "aggregates": aggregates,
            "stopped": String(stopped),
        ])
        return stopped
    }

    func start(on queue: DispatchQueue) {
        queue.async { [self] in
            var retiredAggregateIDs = Set(engine.aggregateDeviceIDs)
            let teardownStartedAt = DispatchTime.now().uptimeNanoseconds
            let fastRetryDeadline = teardownStartedAt &+ Self.maximumTeardownFastRetryNanoseconds
            let totalRetryDeadline = teardownStartedAt &+ Self.maximumTeardownTotalRetryNanoseconds
            var didLogTeardownTimeout = false
            while !engine.isStopped {
                if let aggregateID = engine.stop() {
                    retiredAggregateIDs.insert(aggregateID)
                }

                if !engine.isStopped {
                    let now = DispatchTime.now().uptimeNanoseconds
                    if now >= totalRetryDeadline {
                        abandonedFlag.store(true, ordering: .releasing)
                        unblockedCommands.store(true, ordering: .releasing)
                        DiagnosticLog.shared.record("mixer", "graph_teardown_abandoned", level: "error", fields: [
                            "aggregates": retiredAggregateIDs.sorted().map(String.init).joined(separator: ",")])
                        break
                    }
                    if now >= fastRetryDeadline {
                        if !didLogTeardownTimeout {
                            didLogTeardownTimeout = true
                            unblockedCommands.store(true, ordering: .releasing)
                            DiagnosticLog.shared.record("mixer", "graph_teardown_timed_out", level: "error", fields: [
                                "aggregates": retiredAggregateIDs.sorted().map(String.init).joined(separator: ",")])
                        }
                        Thread.sleep(forTimeInterval: 0.5)
                    } else {
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                }
            }
            let stopped = engine.isStopped
            DiagnosticLog.shared.record("mixer", "graph_teardown_finished", fields: [
                "aggregates": retiredAggregateIDs.sorted().map(String.init).joined(separator: ","),
                "stopped": String(stopped)])
            if stopped {
                stoppedSuccessfully.store(true, ordering: .releasing)
                teardownCompletedAt.store(DispatchTime.now().uptimeNanoseconds, ordering: .releasing)
            }

            if stopped, !retiredAggregateIDs.isEmpty {
                let deadline = DispatchTime.now().uptimeNanoseconds &+ Self.maximumDeviceDisappearanceWaitNanoseconds
                var disappeared = false
                while DispatchTime.now().uptimeNanoseconds < deadline {
                    if let activeDeviceIDs = Self.activeAudioDeviceIDs(),
                       activeDeviceIDs.isDisjoint(with: retiredAggregateIDs) {
                        disappeared = true
                        break
                    }

                    Thread.sleep(forTimeInterval: 0.02)
                }
                if !disappeared {
                    DiagnosticLog.shared.record("mixer", "graph_retirement_wait_timed_out", level: "error", fields: [
                        "aggregates": retiredAggregateIDs.sorted().map(String.init).joined(separator: ",")])
                }
            }

            completed.store(true, ordering: .releasing)
            completion?(self)
        }
    }

    private static func activeAudioDeviceIDs() -> Set<AudioObjectID>? {
        guard let deviceIDs = readHALAudioObjectIDs(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDevices
        ) else {
            return nil
        }

        return Set(deviceIDs)
    }
}

nonisolated private final class GainState: @unchecked Sendable {
    private let context: MacMixAudioIOContextRef
    private let configurationIndex: Int
    let format: AudioStreamBasicDescription
    var supportsEqualizer: Bool {
        equalizer != nil
    }
    private var equalizer: UnsafeMutableRawPointer?
    private var currentEqualizerGains: [Double]?
    private var currentToneGains: [Double]?

    init(context: MacMixAudioIOContextRef, configurationIndex: Int, format: AudioStreamBasicDescription) {
        self.context = context
        self.configurationIndex = configurationIndex
        self.format = format
        MacMixAudioIOContextRetain(context)
        equalizer = MacMixEQCreate(format.mSampleRate, format.mChannelsPerFrame)
        if let equalizer {
            MacMixAudioIOContextSetEffect(context, configurationIndex, equalizer,
                MacMixEQBeginBlock, nil, MacMixEQDestroy)
            MacMixAudioIOContextSetFrameEffect(context, configurationIndex, MacMixEQProcessFrame)
            MacMixAudioIOContextSetBlockEffect(context, configurationIndex, MacMixEQProcessBlock)
            MacMixAudioIOContextSetEffectShaping(context, configurationIndex, MacMixEQIsShaping)
            MacMixAudioIOContextSetMeter(context, configurationIndex,
                MacMixEQMeteringIsActive, MacMixEQObserveSample, MacMixEQEndBlock)
        }
    }

    deinit {
        MacMixAudioIOContextDestroy(context)
    }

    func setTarget(_ gain: Float) {
        MacMixAudioIOContextSetTargetGain(
            context,
            configurationIndex,
            Self.clamp(gain)
        )
    }

    func setEqualizer(_ gains: [Double]?, toneGains: [Double]? = nil) {
        guard gains != currentEqualizerGains || toneGains != currentToneGains, let equalizer else { return }
        currentEqualizerGains = gains
        currentToneGains = toneGains
        if gains != nil, let toneGains, toneGains.count == 3 {
            toneGains.withUnsafeBufferPointer { MacMixEQSetToneGains(equalizer, $0.baseAddress, true) }
        } else if let gains, gains.count == 10 {
            gains.withUnsafeBufferPointer { MacMixEQSetGains(equalizer, $0.baseAddress, true) }
        } else {
            MacMixEQSetGains(equalizer, nil, false)
        }
    }

    func setMetering(_ enabled: Bool) {
        if let equalizer { MacMixEQSetMetering(equalizer, enabled) }
    }

    func spectrum() -> [Float]? {
        guard let equalizer else { return nil }
        var values = [Float](repeating: 0, count: Int(MacMixEQSpectrumBarCount))
        let available = values.withUnsafeMutableBufferPointer {
            MacMixEQCopySpectrum(equalizer, $0.baseAddress, $0.count)
        }
        return available ? values : nil
    }

    func hasRendered(_ gain: Float) -> Bool {
        if let equalizer, !MacMixEQIsSettled(equalizer) { return false }
        // The volume chain's limiter is part of the IO context, so it is checked
        // whether or not an equalizer could be created for this format.
        if !MacMixAudioIOContextLimiterSettled(context, configurationIndex) { return false }
        return abs(
            MacMixAudioIOContextRenderedGain(context, configurationIndex)
                - Self.clamp(gain)
        ) < 0.0001
    }

    private static func clamp(_ gain: Float) -> Float {
        max(0, min(AppAudioMixer.maximumGain, gain))
    }
}

@available(macOS 14.4, *)
nonisolated private final class ProcessTapMuteGuard {
    nonisolated var isStopped: Bool {
        ioProc == nil
            && aggregateID == kAudioObjectUnknown
            && tapID == kAudioObjectUnknown
    }

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var isRunning = false

    init?(audioObjectIDs: [AudioObjectID]) {
        guard !audioObjectIDs.isEmpty else {
            return nil
        }

        let tapDescription = CATapDescription(
            stereoMixdownOfProcesses: audioObjectIDs
        )
        tapDescription.name = "MacMix Route Switch Guard"
        tapDescription.muteBehavior = .mutedWhenTapped
        tapDescription.isPrivate = true

        guard AudioHardwareCreateProcessTap(tapDescription, &tapID) == noErr,
              tapID != kAudioObjectUnknown else {
            return nil
        }

        // This aggregate intentionally has no physical subdevice. It only keeps the
        // process tap running while the old output aggregate is removed and HAL changes
        // routes, so it cannot keep a Bluetooth output session alive or claim dOut.
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MacMix Route Switch Guard",
            kAudioAggregateDeviceUIDKey: "MacMix.RouteGuard.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: false,
                ],
            ],
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]

        guard AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary,
            &aggregateID
        ) == noErr,
              aggregateID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
            return nil
        }

        let status = AudioDeviceCreateIOProcID(
            aggregateID,
            MacMixNoopAudioDeviceIOProc,
            nil,
            &ioProc
        )
        guard status == noErr, let ioProc else {
            stop()
            return nil
        }

        guard AudioDeviceStart(aggregateID, ioProc) == noErr else {
            stop()
            return nil
        }
        isRunning = true
    }

    nonisolated func stop() {
        if let ioProc {
            if isRunning {
                let status = AudioDeviceStop(aggregateID, ioProc)
                if Self.didStop(status) {
                    isRunning = false
                } else {
                    return
                }
            }

            let status = AudioDeviceDestroyIOProcID(aggregateID, ioProc)
            if Self.didDestroy(status) || !Self.audioObjectExists(aggregateID) {
                self.ioProc = nil
            } else {
                return
            }
        }

        if aggregateID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyAggregateDevice(aggregateID)
            if Self.didDestroy(status) || !Self.audioObjectExists(aggregateID) {
                aggregateID = kAudioObjectUnknown
            } else {
                return
            }
        }

        if tapID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyProcessTap(tapID)
            if Self.didDestroy(status) || !Self.audioObjectExists(tapID) {
                tapID = kAudioObjectUnknown
            }
        }
    }

    deinit {
        stop()
    }

    private static func didStop(_ status: OSStatus) -> Bool {
        status == noErr
            || status == kAudioHardwareNotRunningError
            || didDestroy(status)
    }

    private static func didDestroy(_ status: OSStatus) -> Bool {
        status == noErr
            || status == kAudioHardwareBadObjectError
            || status == kAudioHardwareBadDeviceError
    }

    private static func audioObjectExists(_ objectID: AudioObjectID) -> Bool {
        guard objectID != kAudioObjectUnknown else {
            return false
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyClass,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return AudioObjectHasProperty(objectID, &address)
    }
}

@available(macOS 14.4, *)
nonisolated private final class SharedProcessTapGainEngine: AppGainEngine {
    private static let diagnosticsLogger = Logger(
        subsystem: "jazmin.MacMix",
        category: "AudioMixerDiagnostics"
    )

    nonisolated private(set) var tappedObjects: [AudioObjectID]
    nonisolated let outputDeviceUID: String

    nonisolated func containsTarget(_ targetID: String) -> Bool {
        tapBindings[targetID] != nil
    }

    nonisolated var renderedFrames: UInt64 {
        audioIOContext.map { MacMixAudioIOContextRenderedFrames($0) } ?? 0
    }

    var profileWatches: [AudioObjectID: BluetoothProfileWatch] = [:]
    nonisolated var primaryRoutedDeviceUID: String? { routedPhysicalUIDs.first }
    nonisolated var physicalOutputUIDs: [String] { usesOutputRouting ? routedPhysicalUIDs : [outputDeviceUID] }

    /// nil when HAL cannot answer; a failed read never counts as a missing device.
    nonisolated var hasActiveOutputSubdevices: Bool? {
        guard aggregateID != kAudioObjectUnknown,
              let ids = readHALAudioObjectIDs(objectID: aggregateID,
                  selector: kAudioAggregateDevicePropertyActiveSubDeviceList) else { return nil }
        var uids = Set<String>()
        for id in ids {
            guard let uid = OutputRouteHealth.deviceUID(id) else { return nil }
            uids.insert(uid)
        }
        return Set(physicalOutputUIDs).isSubset(of: uids)
    }
    nonisolated var aggregateDeviceIDs: [AudioObjectID] { aggregateID == kAudioObjectUnknown ? [] : [aggregateID] }
    nonisolated var keepsRoutingPath: Bool { usesOutputRouting }

    nonisolated var renderedOutputGain: Float {
        audioIOContext.map { MacMixAudioIOContextRenderedOutputGain($0) } ?? 0
    }

    nonisolated func setOutputGain(_ gain: Float) {
        if let audioIOContext { MacMixAudioIOContextSetOutputGain(audioIOContext, gain) }
    }

    nonisolated func scheduleOutputGain(from: Float, to: Float, start: UInt64) {
        if let audioIOContext {
            MacMixAudioIOContextScheduleOutputGain(audioIOContext, from, to, start, 0.04)
        }
    }

    nonisolated var canOverlapRoutingReplacement: Bool {
        guard isRunning, renderedFrames > 0 else { return false }
        if usesOutputRouting {
            guard let layout = RoutedAudioLayout(aggregateID: aggregateID,
                deviceUIDs: routedPhysicalUIDs, tapCount: tapIDs.count) else { return false }
            return layout.signature == routingLayoutSignature
        }
        return gainStates.allSatisfy { id, state in
            guard let binding = tapBindings[id], let format = Self.tapFormat(for: binding.tapID) else { return false }
            return format.mSampleRate == state.format.mSampleRate
                && format.mChannelsPerFrame == state.format.mChannelsPerFrame
                && format.mFormatFlags == state.format.mFormatFlags
                && format.mBytesPerFrame == state.format.mBytesPerFrame
        }
    }

    nonisolated func updateGraphIfPossible(_ targets: [AppMixTarget], validatesFormat: Bool) -> Bool {
        let frames = renderedFrames
        let idle = frames == lastHealthFrames
        if idle != callbackWasIdle {
            DiagnosticLog.shared.record("mixer", idle ? "callback_progress_stopped" : "callback_progress_resumed",
                fields: ["aggregate": String(aggregateID), "action": "diagnostic_only"])
            callbackWasIdle = idle
        }
        lastHealthFrames = frames
        if (abnormalStopMonitor?.revision.load(ordering: .relaxed) ?? 0) != 0 {
            DiagnosticLog.shared.record("mixer", "aggregate_io_stopped_abnormally", level: "error",
                fields: ["aggregate": String(aggregateID)])
            return false
        }
        if let remoteOutput {
            // The tap keeps the app muted meanwhile; a rebuild plays it again,
            // through a relaunched helper or in-process.
            guard AudioOutputHelper.shared.isHealthy(remoteOutput) else {
                DiagnosticLog.shared.record("mixer", "helper_output_lost", level: "error",
                    fields: ["aggregate": String(aggregateID)])
                return false
            }
            // The aggregate's output layout changed under the ring: only silence
            // gets through until the graph is rebuilt for the new layout.
            let mismatches = AudioOutputHelper.shared.statistics(remoteOutput).layoutMismatches
            if mismatches != remoteLayoutMismatches {
                remoteLayoutMismatches = mismatches
                DiagnosticLog.shared.record("mixer", "helper_output_layout_changed", level: "error",
                    fields: ["aggregate": String(aggregateID)])
                return false
            }
        }
        guard OutputRouteHealth.uintProperty(aggregateID, kAudioDevicePropertyDeviceIsAlive) == 1 else { return false }
        guard targets.allSatisfy({ target in
            target.airPlayRoutes == airPlayRoutes
                && target.outputDeviceUIDs.map {
                    AirPlayOutputRoute.validatedUIDs($0, routes: target.airPlayRoutes) == $0
                } != false
        }) else { return false }
        let nextRoutes = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.outputDeviceUIDs ?? [outputDeviceUID]) })
        let nextUsesRouting = targets.contains { $0.outputDeviceUIDs != nil }
        if usesOutputRouting {
            // Follow-system and access loss restore the native capture scope,
            // even when volume/EQ/metering still require a processing graph.
            guard nextUsesRouting,
                  Set(nextRoutes.values.flatMap { $0 }).isSubset(of: Set(routedPhysicalUIDs)),
                  nextRoutes.keys.allSatisfy({ routingTapIndices[$0] != nil }) else { return false }
        } else if nextUsesRouting {
            // A device-scoped tap cannot redirect audio sent to another device.
            // Recheck actual process destinations on every route validation.
            guard nextRoutes == outputRoutes else { return false }
            guard targets.allSatisfy({ target in
                guard target.airPlayRoutes.isEmpty else { return false }
                guard let selected = target.outputDeviceUIDs else { return true }
                return RoutedAudioLayout.canKeepNativeOutput(processIDs: target.audioObjectIDs,
                    selectedUIDs: selected, systemUID: outputDeviceUID)
            }) else { return false }
        }
        let nextGraph = Self.graph(for: targets)
        // Pure EQ edits on an unchanged graph only swap DSP parameters. Route,
        // sample-rate, process and normal reconciliation commands still validate HAL.
        if !validatesFormat && nextGraph == graph && nextRoutes == outputRoutes { return true }
        if usesOutputRouting {
            guard let layout = RoutedAudioLayout(aggregateID: aggregateID, deviceUIDs: routedPhysicalUIDs, tapCount: tapIDs.count),
                  layout.signature == routingLayoutSignature else { return false }
        }
        if validatesFormat {
            for (id, state) in gainStates {
                guard let binding = tapBindings[id], let format = Self.tapFormat(for: binding.tapID),
                      format.mSampleRate == state.format.mSampleRate,
                      format.mFormatID == state.format.mFormatID,
                      format.mFormatFlags == state.format.mFormatFlags,
                      format.mChannelsPerFrame == state.format.mChannelsPerFrame,
                      format.mBytesPerFrame == state.format.mBytesPerFrame,
                      format.mBitsPerChannel == state.format.mBitsPerChannel else { return false }
            }
        }
        for target in targets where target.equalizerGains != nil {
            if usesOutputRouting {
                guard gainStates[target.id]?.supportsEqualizer == true else { return false }
                continue
            }
            guard let state = gainStates[target.id], state.supportsEqualizer,
                  let binding = tapBindings[target.id], let format = Self.tapFormat(for: binding.tapID),
                  format.mSampleRate == state.format.mSampleRate,
                  format.mChannelsPerFrame == state.format.mChannelsPerFrame,
                  format.mFormatFlags == state.format.mFormatFlags,
                  format.mBitsPerChannel == state.format.mBitsPerChannel else { return false }
        }
        if usesOutputRouting, nextRoutes != outputRoutes, let audioIOContext {
            for (targetID, index) in routingTapIndices {
                let mask = destinationMask(for: nextRoutes[targetID] ?? [])
                MacMixAudioIOContextSetDestinationMask(audioIOContext, index, mask, false)
            }
            outputRoutes = nextRoutes
        }
        guard nextGraph != graph else {
            return true
        }

        // Existing tap slots can be retargeted without changing the aggregate device's
        // stream layout. A completely new target still takes the full rebuild path
        // because the realtime callback has no gain slot for it.
        guard nextGraph.keys.allSatisfy({ tapBindings[$0] != nil }) else {
            return false
        }

        var updatedGraph = graph
        for (targetID, nextAudioObjectIDs) in nextGraph {
            guard let binding = tapBindings[targetID] else {
                return false
            }
            guard nextAudioObjectIDs != binding.audioObjectIDs else {
                updatedGraph[targetID] = nextAudioObjectIDs
                continue
            }

            guard Self.setProcesses(nextAudioObjectIDs, on: binding) else {
                // Process objects for browsers and media apps can churn while the
                // owning app remains alive. Keep the current tap and retry on the next
                // reconciliation instead of tearing down the shared aggregate device,
                // which would interrupt every other mixed app.
                DiagnosticLog.shared.record("mixer", "tap_process_update_deferred", level: "error")
                Self.diagnosticsLogger.error(
                    "Deferring tap process update tap=\(binding.tapID) currentCount=\(binding.audioObjectIDs.count) requestedCount=\(nextAudioObjectIDs.count)"
                )
                continue
            }

            updatedGraph[targetID] = nextAudioObjectIDs
        }

        for targetID in graph.keys where nextGraph[targetID] == nil {
            gainStates[targetID]?.setTarget(1)
            gainStates[targetID]?.setEqualizer(nil)
            gainStates[targetID]?.setMetering(false)
            updatedGraph.removeValue(forKey: targetID)
            if let binding = tapBindings[targetID] {
                // Keep the original process list attached to this tap. Clearing it can
                // make Core Audio reject the description update and would force the
                // shared aggregate device and IOProc to be rebuilt, interrupting the
                // remaining apps. A departed process produces no audio; unity also
                // preserves passthrough if process discovery is only briefly stale.
                Self.diagnosticsLogger.notice(
                    "Keeping inactive tap slot tap=\(binding.tapID) processCount=\(binding.audioObjectIDs.count)"
                )
            }
        }
        graph = updatedGraph
        tappedObjects = tapBindings.values.flatMap(\.audioObjectIDs)
        return true
    }

    nonisolated func setGain(_ gain: Float, for targetID: String) {
        gainStates[targetID]?.setTarget(gain)
    }

    nonisolated func setEqualizer(_ gains: [Double]?, toneGains: [Double]?, for targetID: String) {
        gainStates[targetID]?.setEqualizer(gains, toneGains: toneGains)
    }

    nonisolated func setMetering(_ enabled: Bool, for targetID: String) {
        gainStates[targetID]?.setMetering(enabled)
    }

    nonisolated func spectrum(for targetID: String) -> [Float]? {
        gainStates[targetID]?.spectrum()
    }

    nonisolated func setAllGains(_ gain: Float) {
        for gainState in gainStates.values {
            gainState.setTarget(gain)
            gainState.setEqualizer(nil)
        }
    }

    nonisolated func hasRenderedAllGains(_ gain: Float) -> Bool {
        gainStates.values.allSatisfy { $0.hasRendered(gain) }
    }

    nonisolated var isStopped: Bool {
        ioProc == nil
            && audioIOContext == nil
            && aggregateID == kAudioObjectUnknown
            && tapIDs.allSatisfy { $0 == kAudioObjectUnknown }
    }

    private var graph: [String: [AudioObjectID]]
    private var outputRoutes: [String: [String]]
    private let airPlayRoutes: [String: AirPlayOutputRoute]

    nonisolated func silenceChangedAirPlayReceivers() {
        guard usesOutputRouting, let audioIOContext else { return }
        for (targetID, uids) in outputRoutes {
            let connected = AirPlayOutputRoute.validatedUIDs(uids, routes: airPlayRoutes)
            if connected != uids, let index = routingTapIndices[targetID] {
                // The callback owns destinationGains after AudioDeviceStart.
                // Publish only the atomic mask and let it perform the fade.
                MacMixAudioIOContextSetDestinationMask(audioIOContext, index, destinationMask(for: connected), false)
                // Keep the rendered route in sync with its mask. Otherwise a
                // later successful read could leave a restored receiver muted
                // because graph reconciliation thinks its route never changed.
                outputRoutes[targetID] = connected
            }
        }
    }
    private var routingTapIndices: [String: Int] = [:]
    private let usesOutputRouting: Bool
    private var routedPhysicalUIDs: [String] = []
    private var routingLayoutSignature: [UInt64] = []
    private var gainStates: [String: GainState] = [:]
    private var tapBindings: [String: TapBinding] = [:]
    private var tapIDs: [AudioObjectID] = []
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var audioIOContext: MacMixAudioIOContextRef?
    private var isRunning = false
    private var lastHealthFrames: UInt64 = 0
    private var callbackWasIdle = false
    private var abnormalStopMonitor: OutputRouteHealthMonitor?
    /// Set while the output helper plays this graph.
    private var remoteOutput: AudioOutputHelper.Mirror?
    private var remoteLayoutMismatches: UInt64 = 0

    private func destinationMask(for uids: [String]) -> UInt64 {
        let selected = Set(uids)
        return routedPhysicalUIDs.enumerated().reduce(UInt64(0)) { mask, item in
            guard item.offset < 64, selected.contains(item.element) else { return mask }
            return mask | (UInt64(1) << item.offset)
        }
    }

    private struct OutputStreamCandidate {
        let index: UInt
        let format: AudioStreamBasicDescription
        let isActive: Bool
    }

    private enum OutputStreamSelectionRead {
        case stream(index: UInt, outputBufferOffset: Int)
        case noStreams
        case failed
    }

    private struct ProcessTapConfiguration {
        let description: CATapDescription
        let outputBufferOffset: Int
        let requiresDriftCompensation: Bool
    }

    private struct TapRuntime: @unchecked Sendable {
        let targetID: String
        let description: CATapDescription
        var format: AudioStreamBasicDescription
        var inputBufferOffset: Int
        var inputBufferCount: Int
        let outputBufferOffset: Int
        let requiresDriftCompensation: Bool
        let initialGain: Float
        let targetGain: Float
    }

    private final class TapBinding {
        let tapID: AudioObjectID
        let description: CATapDescription
        var audioObjectIDs: [AudioObjectID]

        init(
            tapID: AudioObjectID,
            description: CATapDescription,
            audioObjectIDs: [AudioObjectID]
        ) {
            self.tapID = tapID
            self.description = description
            self.audioObjectIDs = audioObjectIDs
        }
    }

    init?(
        targets: [AppMixTarget],
        startsAtTargetGain: Bool,
        outputDeviceUID: String,
        initialOutputGain: Float = 1,
        preferredClockUID: String? = nil
    ) {
        guard !Self.isInitializationCleanupPending else { return nil }
        let targets = targets.filter { !$0.audioObjectIDs.isEmpty }
        guard !targets.isEmpty else {
            return nil
        }

        self.graph = Self.graph(for: targets)
        self.tappedObjects = targets.flatMap(\.audioObjectIDs)
        self.outputDeviceUID = outputDeviceUID
        self.usesOutputRouting = targets.contains { $0.outputDeviceUIDs != nil }
        self.outputRoutes = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.outputDeviceUIDs ?? [outputDeviceUID]) })
        self.airPlayRoutes = targets.reduce(into: [:]) { routes, target in
            routes.merge(target.airPlayRoutes) { existing, _ in existing }
        }
        let clockUID = preferredClockUID ?? outputDeviceUID
        let physicalUIDs = RoutedOutputClockOrder.ordered(outputRoutes.values.flatMap { $0 }, preferred: clockUID,
                                                          isAirPlay: Self.isAirPlayDevice)
        for uid in physicalUIDs {
            guard let id = OutputRouteHealth.translateUIDToDevice(uid),
                  BluetoothAudioProfile.supported(on: id) else { continue }
            profileWatches[id] = BluetoothProfileWatch(BluetoothAudioProfile.read(id))
        }
        var tapRuntimes: [TapRuntime] = []
        var nextInputBufferOffset = 0
        for target in targets {
            var tapID = AudioObjectID(kAudioObjectUnknown)
            guard let configuration = Self.createProcessTap(
                audioObjectIDs: target.audioObjectIDs,
                outputDeviceUID: outputDeviceUID,
                usesOutputRouting: usesOutputRouting,
                tapID: &tapID
            ), let format = Self.tapFormat(for: tapID) else {
                if tapID != kAudioObjectUnknown {
                    tapIDs.append(tapID)
                }
                stopAfterInitializationFailure()
                return nil
            }

            tapIDs.append(tapID)
            tapBindings[target.id] = TapBinding(
                tapID: tapID,
                description: configuration.description,
                audioObjectIDs: target.audioObjectIDs
            )
            let inputBufferCount = Self.bufferCount(for: format)
            let gain = Self.clampedGain(target.volume)
            tapRuntimes.append(
                TapRuntime(
                    targetID: target.id,
                    description: configuration.description,
                    format: format,
                    inputBufferOffset: nextInputBufferOffset,
                    inputBufferCount: inputBufferCount,
                    outputBufferOffset: configuration.outputBufferOffset,
                    requiresDriftCompensation: configuration.requiresDriftCompensation,
                    initialGain: startsAtTargetGain || usesOutputRouting ? gain : 1,
                    targetGain: gain
                )
            )
            nextInputBufferOffset += inputBufferCount
        }

        var aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MacMix Mixer",
            kAudioAggregateDeviceUIDKey: "MacMix.Mixer.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputDeviceUID],
            ],
            kAudioAggregateDeviceTapListKey: tapRuntimes.map { runtime in
                var description: [String: Any] = [
                    kAudioSubTapUIDKey: runtime.description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: runtime.requiresDriftCompensation,
                ]
                if runtime.requiresDriftCompensation {
                    description[kAudioSubTapDriftCompensationQualityKey] =
                        kAudioAggregateDriftCompensationMaxQuality
                }
                return description
            },
        ]
        if usesOutputRouting {
            aggregateDescription[kAudioAggregateDeviceSubDeviceListKey] = RoutedAudioLayout.subdevices(physicalUIDs)
            aggregateDescription[kAudioAggregateDeviceMainSubDeviceKey] = physicalUIDs.first
            // Non-stacked exposes separate streams. Stacked mirrors one stream
            // globally and cannot express different destinations for each app.
            aggregateDescription[kAudioAggregateDeviceIsStackedKey] = false
        }

        guard AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregateID) == noErr,
              aggregateID != kAudioObjectUnknown else {
            stopAfterInitializationFailure()
            return nil
        }

        if !usesOutputRouting {
            // An output device that also records (most USB interfaces) contributes
            // its input streams ahead of the taps; reading from buffer 0 would mix
            // the interface's inputs in place of the app.
            var tapInputBase: Int?
            for attempt in 0..<6 {
                tapInputBase = Self.tapInputBufferBase(aggregateID: aggregateID, tapRuntimes: tapRuntimes)
                if tapInputBase != nil { break }
                if attempt < 5 { Thread.sleep(forTimeInterval: 0.05) }
            }
            guard let tapInputBase else {
                DiagnosticLog.shared.record("mixer", "tap_input_layout_unavailable", level: "error", fields: [
                    "aggregate": String(aggregateID),
                    "inputs": Self.streamDescriptions(deviceID: aggregateID, scope: kAudioDevicePropertyScopeInput)])
                Self.diagnosticsLogger.error("Tap input streams missing from the aggregate input layout")
                stopAfterInitializationFailure()
                return nil
            }
            for index in tapRuntimes.indices {
                tapRuntimes[index].inputBufferOffset += tapInputBase
            }
        }

        Self.logGraphDiagnostics(
            aggregateID: aggregateID,
            outputDeviceUID: outputDeviceUID,
            tapRuntimes: tapRuntimes
        )

        var outputBufferIndices = Array(
            Set(tapRuntimes.flatMap { runtime in
                (0..<runtime.inputBufferCount).map { runtime.outputBufferOffset + $0 }
            })
        ).sorted()
        var routingLayout: RoutedAudioLayout?
        if usesOutputRouting {
            var preparedLayout: RoutedAudioLayout?
            for attempt in 0..<6 {
                preparedLayout = RoutedAudioLayout(aggregateID: aggregateID, deviceUIDs: physicalUIDs, tapCount: tapRuntimes.count)
                if preparedLayout != nil { break }
                if attempt < 5 { Thread.sleep(forTimeInterval: 0.05) }
            }
            guard let layout = preparedLayout else {
                DiagnosticLog.shared.record("mixer", "routing_layout_unavailable", level: "error")
                Self.diagnosticsLogger.error("Output routing: unsupported or incomplete aggregate stream layout")
                stopAfterInitializationFailure()
                return nil
            }
            routingLayout = layout
            routedPhysicalUIDs = physicalUIDs
            routingLayoutSignature = layout.signature
            for index in tapRuntimes.indices {
                tapRuntimes[index].format = layout.inputs[index].format
                tapRuntimes[index].inputBufferOffset = layout.inputs[index].bufferOffset
                tapRuntimes[index].inputBufferCount = layout.inputs[index].bufferCount
            }
            // The existing context initializer needs a nonempty clearing list;
            // out-of-range indices are ignored for a tap-only (silent) aggregate.
            outputBufferIndices = layout.outputBufferIndices.isEmpty ? [0] : layout.outputBufferIndices.map(Int.init)
        }
        let audioConfigurations = tapRuntimes.map { runtime in
            var configuration = MacMixAudioTapConfiguration()
            configuration.format = runtime.format
            configuration.inputBufferOffset = UInt32(clamping: runtime.inputBufferOffset)
            configuration.inputBufferCount = UInt32(clamping: runtime.inputBufferCount)
            configuration.outputBufferOffset = UInt32(clamping: runtime.outputBufferOffset)
            configuration.initialGain = runtime.initialGain
            configuration.targetGain = runtime.targetGain
            return configuration
        }
        let cOutputBufferIndices = outputBufferIndices.map { UInt32(clamping: $0) }
        audioIOContext = audioConfigurations.withUnsafeBufferPointer { configurations in
            cOutputBufferIndices.withUnsafeBufferPointer { outputIndices in
                MacMixAudioIOContextCreate(
                    configurations.baseAddress!,
                    configurations.count,
                    outputIndices.baseAddress!,
                    outputIndices.count
                )
            }
        }

        guard let audioIOContext else {
            stopAfterInitializationFailure()
            return nil
        }
        MacMixAudioIOContextSetInitialOutputGain(audioIOContext, initialOutputGain)

        if let routingLayout {
            for (index, runtime) in tapRuntimes.enumerated() {
                let channels = routedPhysicalUIDs.enumerated().flatMap { destinationIndex, uid in
                    (routingLayout.channelsByDevice[uid] ?? []).map { route in
                        MacMixAudioOutputChannel(format: route.format, bufferIndex: route.bufferIndex,
                            channelIndex: route.channelIndex, sourceChannel: route.sourceChannel,
                            destinationIndex: UInt32(destinationIndex))
                    }
                }
                guard channels.withUnsafeBufferPointer({ MacMixAudioIOContextSetOutputChannels(audioIOContext, index, $0.baseAddress, $0.count) }) else {
                    stopAfterInitializationFailure()
                    return nil
                }
                routingTapIndices[runtime.targetID] = index
                MacMixAudioIOContextSetDestinationMask(audioIOContext, index,
                    destinationMask(for: outputRoutes[runtime.targetID] ?? []), true)
            }
        }

        gainStates = Dictionary(uniqueKeysWithValues: tapRuntimes.enumerated().map { index, runtime in
            (
                runtime.targetID,
                GainState(context: audioIOContext, configurationIndex: index, format: runtime.format)
            )
        })

        for target in targets {
            if target.equalizerGains != nil, gainStates[target.id]?.supportsEqualizer != true {
                stopAfterInitializationFailure()
                return nil
            }
            gainStates[target.id]?.setEqualizer(target.equalizerGains, toneGains: target.equalizerToneGains)
        }

        var mirrorDescription = aggregateDescription
        mirrorDescription.removeValue(forKey: kAudioAggregateDeviceTapListKey)
        mirrorDescription.removeValue(forKey: kAudioAggregateDeviceTapAutoStartKey)
        mirrorDescription[kAudioAggregateDeviceNameKey] = "MacMix Output"
        mirrorDescription[kAudioAggregateDeviceUIDKey] = "MacMix.Output.\(UUID().uuidString)"
        guard createIOProc(audioIOContext: audioIOContext, mirrorDescription: mirrorDescription),
              let ioProc else {
            stopAfterInitializationFailure()
            return nil
        }

        if let routingLayout,
           MacMixAudioDisablePhysicalInputs(aggregateID, ioProc, UInt32(routingLayout.physicalInputStreamCount),
                                           UInt32(routingLayout.inputStreamCount)) != noErr {
            stopAfterInitializationFailure()
            return nil
        }

        guard targets.allSatisfy({ target in
            target.outputDeviceUIDs.map {
                AirPlayOutputRoute.validatedUIDs($0, routes: target.airPlayRoutes) == $0
            } != false
        }) else {
            stopAfterInitializationFailure()
            return nil
        }
        abnormalStopMonitor = OutputRouteHealthMonitor(objects: [aggregateID],
            selectors: [kAudioDevicePropertyIOStoppedAbnormally])
        guard AudioDeviceStart(aggregateID, ioProc) == noErr else {
            stopAfterInitializationFailure()
            return nil
        }

        isRunning = true
        DiagnosticCounters.shared.increment("graph_starts")
        DiagnosticLog.shared.record("mixer", "graph_started", fields: [
            "aggregate": String(aggregateID), "appCount": String(targets.count), "routed": String(usesOutputRouting),
            "helperOutput": String(remoteOutput != nil)])
    }

    /// Plays through the output helper when it can mirror this aggregate, so
    /// this process only captures; otherwise renders straight to the output.
    private func createIOProc(audioIOContext: MacMixAudioIOContextRef, mirrorDescription: [String: Any]) -> Bool {
        if let mirror = AudioOutputHelper.shared.attach(aggregateID: aggregateID,
                                                        description: mirrorDescription,
                                                        audioContext: audioIOContext) {
            var remoteIOProc: AudioDeviceIOProcID?
            if AudioDeviceCreateIOProcID(aggregateID, MacMixRemoteOutputIOProc,
                                         UnsafeMutableRawPointer(mirror.output), &remoteIOProc) == noErr,
               let remoteIOProc {
                if MacMixAudioDisableOutputs(aggregateID, remoteIOProc) == noErr {
                    ioProc = remoteIOProc
                    remoteOutput = mirror
                    return true
                }
                AudioDeviceDestroyIOProcID(aggregateID, remoteIOProc)
            }
            DiagnosticLog.shared.record("mixer", "helper_output_setup_failed", level: "error",
                fields: ["aggregate": String(aggregateID)])
            AudioOutputHelper.shared.detach(mirror)
        }
        let status = AudioDeviceCreateIOProcID(aggregateID, MacMixAudioDeviceIOProc, audioIOContext, &ioProc)
        return status == noErr && ioProc != nil
    }

    @discardableResult
    nonisolated func stop() -> AudioObjectID? {
        abnormalStopMonitor = nil
        let retiredAggregateID = aggregateID != kAudioObjectUnknown ? aggregateID : nil

        if aggregateID != kAudioObjectUnknown,
           !Self.audioObjectExists(aggregateID) {
            ioProc = nil
            isRunning = false
            aggregateID = kAudioObjectUnknown
        }

        for index in tapIDs.indices where tapIDs[index] != kAudioObjectUnknown {
            if !Self.audioObjectExists(tapIDs[index]) {
                tapIDs[index] = kAudioObjectUnknown
            }
        }

        if let ioProc {
            if isRunning {
                let status = AudioDeviceStop(aggregateID, ioProc)
                if Self.didStop(status) {
                    isRunning = false
                } else {
                    return retiredAggregateID
                }
            }

            let status = AudioDeviceDestroyIOProcID(aggregateID, ioProc)
            if Self.didDestroy(status) || !Self.audioObjectExists(aggregateID) {
                self.ioProc = nil
            } else {
                return retiredAggregateID
            }
        }

        if self.ioProc == nil, let remoteOutput {
            let statistics = AudioOutputHelper.shared.statistics(remoteOutput)
            DiagnosticLog.shared.record("mixer", "helper_output_finished", fields: [
                "aggregate": String(retiredAggregateID ?? 0),
                "underruns": String(statistics.underruns), "resyncs": String(statistics.resyncs),
                "overruns": String(statistics.overruns), "layoutMismatches": String(statistics.layoutMismatches)])
            AudioOutputHelper.shared.detach(remoteOutput)
            self.remoteOutput = nil
        }

        if self.ioProc == nil, let audioIOContext {
            MacMixAudioIOContextDestroy(audioIOContext)
            self.audioIOContext = nil
        }

        if aggregateID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyAggregateDevice(aggregateID)
            if Self.didDestroy(status) || !Self.audioObjectExists(aggregateID) {
                aggregateID = kAudioObjectUnknown
            } else {
                return retiredAggregateID
            }
        }

        for index in tapIDs.indices where tapIDs[index] != kAudioObjectUnknown {
            let tapID = tapIDs[index]
            let status = AudioHardwareDestroyProcessTap(tapID)
            if Self.didDestroy(status) || !Self.audioObjectExists(tapID) {
                tapIDs[index] = kAudioObjectUnknown
            }
        }

        return retiredAggregateID
    }

    deinit {
        stop()
    }

    private func stopAfterInitializationFailure() {
        DiagnosticLog.shared.record("mixer", "graph_initialization_failed", level: "error", fields: [
            "aggregate": String(aggregateID)])
        var retiredAggregateIDs: Set<AudioObjectID> = []
        let deadline = Date().addingTimeInterval(0.8)
        while Date() < deadline {
            if let retiredAggregateID = stop() {
                retiredAggregateIDs.insert(retiredAggregateID)
            }

            if let activeDeviceIDs = Self.activeAudioDeviceIDs() {
                retiredAggregateIDs.formIntersection(activeDeviceIDs)
                if isStopped, retiredAggregateIDs.isEmpty {
                    return
                }
            }

            Thread.sleep(forTimeInterval: 0.02)
        }
        if !isStopped {
            // Keep ownership until HAL has actually stopped using the IO context.
            // The existing retirement worker retries teardown, never initialization.
            Self.pendingInitializationCleanup.wrappingIncrement(ordering: .relaxed)
            AppGainEngineRetirement(engine: self, completion: { finished in
                Self.pendingInitializationCleanup.wrappingDecrement(ordering: .relaxed)
                if finished.isAbandoned {
                    AppAudioMixer.shared.recordAbandonedRetirementFromAnyQueue(finished)
                }
            }).start(on: Self.failedInitializationCleanupQueue)
        }
    }

    private static let pendingInitializationCleanup = ManagedAtomic<Int>(0)
    static var isInitializationCleanupPending: Bool {
        pendingInitializationCleanup.load(ordering: .relaxed) != 0
    }
    private static let failedInitializationCleanupQueue = DispatchQueue(
        label: "MacMix.FailedGraphCleanup", attributes: .concurrent)

    private static func didStop(_ status: OSStatus) -> Bool {
        status == noErr
            || status == kAudioHardwareNotRunningError
            || didDestroy(status)
    }

    private static func didDestroy(_ status: OSStatus) -> Bool {
        status == noErr
            || status == kAudioHardwareBadObjectError
            || status == kAudioHardwareBadDeviceError
    }

    private static func audioObjectExists(_ objectID: AudioObjectID) -> Bool {
        guard objectID != kAudioObjectUnknown else {
            return false
        }

        var address = propertyAddress(selector: kAudioObjectPropertyClass)
        return AudioObjectHasProperty(objectID, &address)
    }

    private static func activeAudioDeviceIDs() -> Set<AudioObjectID>? {
        guard let deviceIDs = readHALAudioObjectIDs(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDevices
        ) else {
            return nil
        }

        return Set(deviceIDs)
    }

    private static func graph(for targets: [AppMixTarget]) -> [String: [AudioObjectID]] {
        Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.audioObjectIDs) })
    }

    private static func setProcesses(
        _ audioObjectIDs: [AudioObjectID],
        on binding: TapBinding
    ) -> Bool {
        let previousAudioObjectIDs = binding.audioObjectIDs
        var address = propertyAddress(selector: kAudioTapPropertyDescription)
        var isSettable = DarwinBoolean(false)
        let settableStatus = AudioObjectIsPropertySettable(
            binding.tapID,
            &address,
            &isSettable
        )
        guard settableStatus == noErr, isSettable.boolValue else {
            DiagnosticLog.shared.record("mixer", "tap_description_not_settable", level: "error", fields: ["osStatus": String(settableStatus)])
            diagnosticsLogger.error(
                "Tap description is not settable tap=\(binding.tapID) status=\(settableStatus)"
            )
            return false
        }

        binding.description.processes = audioObjectIDs

        var description = Unmanaged.passUnretained(binding.description).toOpaque()
        let status = AudioObjectSetPropertyData(
            binding.tapID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<UnsafeMutableRawPointer>.size),
            &description
        )

        guard status == noErr else {
            binding.description.processes = previousAudioObjectIDs
            DiagnosticLog.shared.record("mixer", "tap_process_write_failed", level: "error", fields: ["osStatus": String(status)])
            diagnosticsLogger.error(
                "Failed to set tap processes tap=\(binding.tapID) status=\(status)"
            )
            return false
        }

        // Read HAL directly. A notification may arrive late or never arrive.
        // Leave the graph unchanged on stale readback so the next reconcile retries.
        guard let appliedDescription = tapDescription(for: binding.tapID) else {
            binding.description.processes = previousAudioObjectIDs
            DiagnosticLog.shared.record("mixer", "tap_description_readback_failed", level: "error")
            diagnosticsLogger.error(
                "Failed to read back tap description tap=\(binding.tapID)"
            )
            return false
        }
        guard appliedDescription.processes == audioObjectIDs else {
            binding.description.processes = previousAudioObjectIDs
            DiagnosticLog.shared.record("mixer", "tap_process_confirmation_failed", level: "error")
            diagnosticsLogger.error(
                "Tap process update was not applied tap=\(binding.tapID) requestedCount=\(audioObjectIDs.count) appliedCount=\(appliedDescription.processes.count)"
            )
            return false
        }
        binding.audioObjectIDs = audioObjectIDs
        return true
    }

    private static func tapDescription(for tapID: AudioObjectID) -> CATapDescription? {
        var address = propertyAddress(selector: kAudioTapPropertyDescription)
        var description: Unmanaged<CATapDescription>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CATapDescription>?>.size)
        let status = AudioObjectGetPropertyData(
            tapID,
            &address,
            0,
            nil,
            &dataSize,
            &description
        )

        guard status == noErr else {
            return nil
        }

        return description?.takeUnretainedValue()
    }

    private static func clampedGain(_ volume: Double) -> Float {
        Float(max(0, min(Double(AppAudioMixer.maximumGain), volume)))
    }

    private static func bufferCount(for format: AudioStreamBasicDescription) -> Int {
        let isNonInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        return isNonInterleaved ? max(Int(format.mChannelsPerFrame), 1) : 1
    }

    private static func createProcessTap(
        audioObjectIDs: [AudioObjectID],
        outputDeviceUID: String,
        usesOutputRouting: Bool,
        tapID: inout AudioObjectID
    ) -> ProcessTapConfiguration? {
        // A stream tap preserves a multichannel device's PCM layout. Falling back to a stereo
        // tap on that device would make the aggregate input/output buffer layouts incompatible.
        let stereoMixdownTap = Self.configure(
            CATapDescription(stereoMixdownOfProcesses: audioObjectIDs),
            name: "MacMix Stereo Mixdown"
        )
        let candidates: [ProcessTapConfiguration]
        switch usesOutputRouting ? .noStreams : outputStreamSelection(outputDeviceUID: outputDeviceUID) {
        case let .stream(outputStreamIndex, outputBufferOffset):
            let outputStreamTap = Self.configure(
                CATapDescription(processes: audioObjectIDs, deviceUID: outputDeviceUID, stream: outputStreamIndex),
                name: "MacMix Output Stream \(outputStreamIndex)"
            )
            candidates = [
                ProcessTapConfiguration(
                    description: outputStreamTap,
                    outputBufferOffset: outputBufferOffset,
                    requiresDriftCompensation: false
                ),
            ]
        case .noStreams:
            candidates = [
                ProcessTapConfiguration(
                    description: stereoMixdownTap,
                    outputBufferOffset: 0,
                    requiresDriftCompensation: true
                ),
            ]
        case .failed:
            return nil
        }

        for configuration in candidates {
            tapID = AudioObjectID(kAudioObjectUnknown)

            let createStatus = AudioHardwareCreateProcessTap(configuration.description, &tapID)
            if createStatus == noErr, tapID != kAudioObjectUnknown {
                return configuration
            }
            DiagnosticLog.shared.record("mixer", "tap_create_failed", level: "error", fields: ["osStatus": String(createStatus)])
        }

        tapID = AudioObjectID(kAudioObjectUnknown)
        return nil
    }

    @discardableResult
    private static func configure(_ tapDescription: CATapDescription, name: String) -> CATapDescription {
        tapDescription.name = name
        tapDescription.muteBehavior = .mutedWhenTapped
        tapDescription.isPrivate = true
        if #available(macOS 26.0, *) {
            // Let HAL retain the app identity across process-object churn and restore
            // matching processes without requiring the aggregate device to be rebuilt.
            tapDescription.isProcessRestoreEnabled = true
        }
        return tapDescription
    }

    private static func outputStreamSelection(
        outputDeviceUID: String
    ) -> OutputStreamSelectionRead {
        guard let deviceIDs = audioObjectIDs(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDevices
        ), let deviceID = deviceIDs.first(where: { deviceID in
            stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID)
                == outputDeviceUID
        }), let candidates = outputStreamCandidates(deviceID: deviceID) else {
            return .failed
        }

        guard let selected = candidates.sorted(by: { lhs, rhs in
                if lhs.isActive != rhs.isActive {
                    return lhs.isActive
                }

                if lhs.format.mChannelsPerFrame != rhs.format.mChannelsPerFrame {
                    return lhs.format.mChannelsPerFrame > rhs.format.mChannelsPerFrame
                }

                return lhs.index < rhs.index
            }).first else {
            return .noStreams
        }

        let outputBufferOffset = candidates
            .filter { $0.index < selected.index }
            .reduce(0) { offset, candidate in
                let isNonInterleaved = candidate.format.mFormatFlags
                    & kAudioFormatFlagIsNonInterleaved != 0
                return offset + (isNonInterleaved ? Int(candidate.format.mChannelsPerFrame) : 1)
            }
        return .stream(index: selected.index, outputBufferOffset: outputBufferOffset)
    }

    /// Buffer index of the first tap stream. The HAL lists the subdevice's own
    /// input streams first, then the taps in tap-list order.
    private static func tapInputBufferBase(aggregateID: AudioObjectID, tapRuntimes: [TapRuntime]) -> Int? {
        guard let streamIDs = audioObjectIDs(
            objectID: aggregateID,
            selector: kAudioDevicePropertyStreams,
            scope: kAudioDevicePropertyScopeInput
        ) else {
            return nil
        }
        var streams: [InputStreamShape] = []
        streams.reserveCapacity(streamIDs.count)
        for streamID in streamIDs {
            guard let format = streamFormat(streamID: streamID) else {
                return nil
            }
            streams.append(InputStreamShape(channels: Int(format.mChannelsPerFrame), buffers: bufferCount(for: format)))
        }
        return tapInputBufferBase(
            streams: streams,
            taps: tapRuntimes.map {
                InputStreamShape(channels: Int($0.format.mChannelsPerFrame), buffers: $0.inputBufferCount)
            }
        )
    }

    private static func isAirPlayDevice(uid: String) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var cfUID = uid as CFString
        let status = withUnsafeMutablePointer(to: &cfUID) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<CFString>.size), pointer, &size, &deviceID)
        }
        guard status == noErr, deviceID != kAudioObjectUnknown else { return false }
        address.mSelector = kAudioDevicePropertyTransportType
        var transport: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr
            && transport == kAudioDeviceTransportTypeAirPlay
    }

    struct InputStreamShape: Equatable {
        let channels: Int
        let buffers: Int
    }

    static func tapInputBufferBase(streams: [InputStreamShape], taps: [InputStreamShape]) -> Int? {
        let physicalStreamCount = streams.count - taps.count
        guard physicalStreamCount >= 0, Array(streams.suffix(taps.count)) == taps else {
            return nil
        }
        return streams.prefix(physicalStreamCount).reduce(0) { $0 + $1.buffers }
    }

    private static func outputStreamCandidates(deviceID: AudioObjectID) -> [OutputStreamCandidate]? {
        guard let streamIDs = audioObjectIDs(
            objectID: deviceID,
            selector: kAudioDevicePropertyStreams,
            scope: kAudioDevicePropertyScopeOutput
        ) else {
            return nil
        }

        var candidates: [OutputStreamCandidate] = []
        candidates.reserveCapacity(streamIDs.count)
        for (streamIndex, streamID) in streamIDs.enumerated() {
            guard let format = streamFormat(streamID: streamID) else {
                return nil
            }

            candidates.append(OutputStreamCandidate(
                index: UInt(streamIndex),
                format: format,
                isActive: boolProperty(streamID, selector: kAudioStreamPropertyIsActive)
            ))
        }
        return candidates
    }

    private static func audioObjectIDs(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID]? {
        readHALAudioObjectIDs(
            objectID: objectID,
            selector: selector,
            scope: scope
        )
    }

    private static func stringProperty(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = propertyAddress(selector: selector)
        var value: CFString?
        var dataSize = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, pointer)
        }

        guard status == noErr else {
            return nil
        }

        return value as String?
    }

    private static func boolProperty(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> Bool {
        var address = propertyAddress(selector: selector)
        var value = UInt32(0)
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &value)
        return status == noErr && value != 0
    }

    private static func streamFormat(streamID: AudioStreamID) -> AudioStreamBasicDescription? {
        var address = propertyAddress(selector: kAudioStreamPropertyVirtualFormat)
        var format = AudioStreamBasicDescription()
        var dataSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(streamID, &address, 0, nil, &dataSize, &format)

        return status == noErr ? format : nil
    }

    private static func logGraphDiagnostics(
        aggregateID: AudioObjectID,
        outputDeviceUID: String,
        tapRuntimes: [TapRuntime]
    ) {
        let taps = tapRuntimes.enumerated().map { index, runtime in
            "tap[\(index)]=\(formatDescription(runtime.format)) "
                + "inOffset=\(runtime.inputBufferOffset) "
                + "buffers=\(runtime.inputBufferCount) "
                + "outOffset=\(runtime.outputBufferOffset)"
        }.joined(separator: "; ")
        let inputStreams = streamDescriptions(
            deviceID: aggregateID,
            scope: kAudioDevicePropertyScopeInput
        )
        let outputStreams = streamDescriptions(
            deviceID: aggregateID,
            scope: kAudioDevicePropertyScopeOutput
        )
        DiagnosticLog.shared.record("mixer", "graph_layout", fields: [
            "outputDevice": DiagnosticLog.shared.anonymous(outputDeviceUID), "aggregate": String(aggregateID),
            "taps": taps, "inputs": inputStreams, "outputs": outputStreams])
        let description = "Graph output=\(DiagnosticLog.shared.anonymous(outputDeviceUID)); \(taps); "
            + "aggregate inputs=\(inputStreams); outputs=\(outputStreams)"
        diagnosticsLogger.notice("\(description, privacy: .public)")
    }

    private static func streamDescriptions(
        deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope
    ) -> String {
        guard let streamIDs = audioObjectIDs(
            objectID: deviceID,
            selector: kAudioDevicePropertyStreams,
            scope: scope
        ) else {
            return "unavailable"
        }

        return streamIDs.enumerated().map { index, streamID in
            guard let format = streamFormat(streamID: streamID) else {
                return "[\(index)]=?"
            }
            return "[\(index)]=\(formatDescription(format))"
        }
        .joined(separator: ", ")
    }

    private static func formatDescription(
        _ format: AudioStreamBasicDescription
    ) -> String {
        String(
            format: "%.0fHz id=%08x flags=%08x bpf=%u ch=%u bits=%u",
            format.mSampleRate,
            format.mFormatID,
            format.mFormatFlags,
            format.mBytesPerFrame,
            format.mChannelsPerFrame,
            format.mBitsPerChannel
        )
    }

    private static func propertyAddress(
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
    }

    private static func tapFormat(for tapID: AudioObjectID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var dataSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &dataSize, &format)

        return status == noErr ? format : nil
    }
}

/// Detects when `AppAudioMixer`'s serial lifecycle queue stalls inside blocking
/// Core Audio calls (such as `AudioDeviceCreateIOProcID` or `AudioDeviceStart`).
/// Polled from `AudioModel`'s existing timer so it adds zero threads or wakeups.
nonisolated final class MixerLifecycleWatchdog: @unchecked Sendable {
    struct Event: Sendable, Equatable {
        let phase: String
        let stage: String
        let revision: UInt64
        let targetCount: Int
        let elapsedMs: UInt64
        let reportCount: Int
    }

    private struct ActiveOperation {
        let token: UInt64
        let phase: String
        var stage: String
        let revision: UInt64
        let targetCount: Int
        let startedAt: UInt64
        var nextReportAt: UInt64
        var reportCount: Int = 0
    }

    private let stallThresholdNs: UInt64
    private let repeatIntervalNs: UInt64
    private let onStall: @Sendable (Event) -> Void
    private let onRecover: @Sendable (Event) -> Void
    private let lock = NSLock()
    private var nextToken: UInt64 = 0
    private var active: ActiveOperation?
    private let stalledFlag = ManagedAtomic<Bool>(false)

    var isStalled: Bool {
        stalledFlag.load(ordering: .acquiring)
    }

    init(
        stallThreshold: TimeInterval = 5.0,
        repeatInterval: TimeInterval = 15.0,
        onStall: @escaping @Sendable (Event) -> Void,
        onRecover: @escaping @Sendable (Event) -> Void
    ) {
        self.stallThresholdNs = UInt64(max(1, stallThreshold * 1_000_000_000))
        self.repeatIntervalNs = UInt64(max(1, repeatInterval * 1_000_000_000))
        self.onStall = onStall
        self.onRecover = onRecover
    }

    @discardableResult
    func begin(
        phase: String,
        stage: String = "start",
        revision: UInt64 = 0,
        targetCount: Int = 0,
        now: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) -> UInt64 {
        lock.lock()
        nextToken &+= 1
        let token = nextToken
        active = ActiveOperation(
            token: token,
            phase: phase,
            stage: stage,
            revision: revision,
            targetCount: targetCount,
            startedAt: now,
            nextReportAt: now &+ stallThresholdNs
        )
        stalledFlag.store(false, ordering: .releasing)
        lock.unlock()
        return token
    }

    func updateStage(_ stage: String, token: UInt64) {
        lock.lock()
        if active?.token == token {
            active?.stage = stage
        }
        lock.unlock()
    }

    func end(_ token: UInt64, now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        let recoveryEvent: Event?
        lock.lock()
        guard let current = active, current.token == token else {
            lock.unlock()
            return
        }
        active = nil
        stalledFlag.store(false, ordering: .releasing)
        if current.reportCount > 0 {
            let elapsedMs = (now >= current.startedAt ? now - current.startedAt : 0) / 1_000_000
            recoveryEvent = Event(
                phase: current.phase,
                stage: current.stage,
                revision: current.revision,
                targetCount: current.targetCount,
                elapsedMs: elapsedMs,
                reportCount: current.reportCount
            )
        } else {
            recoveryEvent = nil
        }
        lock.unlock()

        if let recoveryEvent {
            onRecover(recoveryEvent)
        }
    }

    func poll(now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        let stallEvent: Event?
        lock.lock()
        guard var current = active, now >= current.nextReportAt else {
            lock.unlock()
            return
        }
        current.reportCount += 1
        let nextDelayNs = min(repeatIntervalNs &* 2, repeatIntervalNs &* UInt64(current.reportCount))
        current.nextReportAt = now &+ nextDelayNs
        active = current
        stalledFlag.store(true, ordering: .releasing)
        let elapsedMs = (now >= current.startedAt ? now - current.startedAt : 0) / 1_000_000
        stallEvent = Event(
            phase: current.phase,
            stage: current.stage,
            revision: current.revision,
            targetCount: current.targetCount,
            elapsedMs: elapsedMs,
            reportCount: current.reportCount
        )
        lock.unlock()

        if let stallEvent {
            onStall(stallEvent)
        }
    }
}

