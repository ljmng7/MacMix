import Atomics
import CoreAudio
import Foundation
import os

/// Owns the MacMixAudioOutput helper, which plays the mixer graphs' output.
///
/// macOS ranks a process that both captures app audio and plays as a call,
/// above media on another device, so with all audio in one process AirPods
/// never switch to an iPhone while MacMix is processing an app. The app keeps
/// capturing and processing; each graph's rendered output goes through a
/// shared-memory ring to a mirror aggregate in the helper (see
/// MacMixRemoteOutputRing.h). Whenever the helper is unavailable, graphs play
/// in-process as before, so audio never depends on it.
nonisolated final class AudioOutputHelper: @unchecked Sendable {
    static let shared = AudioOutputHelper()

    /// Set to true to always play in-process (diagnostics).
    static let disabledDefaultsKey = "AudioOutputHelperDisabled"

    final class Mirror: @unchecked Sendable {
        let id: UInt32
        let generation: UInt64
        let output: MacMixRemoteOutputRef

        init(id: UInt32, generation: UInt64, output: MacMixRemoteOutputRef) {
            self.id = id
            self.generation = generation
            self.output = output
        }
    }

    private static let logger = Logger(subsystem: "jazmin.MacMix", category: "AudioOutputHelper")
    private static let requestTimeout: Double = 3
    private static let launchWindow: TimeInterval = 60
    private static let launchesPerWindow = 3
    private static let pauseAfterRepeatedExits: TimeInterval = 300

    private let lock = NSLock()
    private let exitQueue = DispatchQueue(label: "MacMix.AudioOutputHelper.Exit")
    private var socket: Int32 = -1
    private var pid: pid_t = 0
    /// Bumped whenever a helper ends, which invalidates every mirror it held.
    private var generation: UInt64 = 0
    /// The running helper's generation, or .max: read lock-free by health
    /// checks, which must not wait behind a slow request.
    private let liveGeneration = ManagedAtomic<UInt64>(.max)
    /// Kept until each helper has been reaped.
    private var exitSources: [pid_t: DispatchSourceProcess] = [:]
    private var nextMirrorID: UInt32 = 1
    private var recentLaunches: [Date] = []
    private var pausedUntil: Date?

    private init() {}

    private var helperPath: String? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/MacMixAudioOutput")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url.path : nil
    }

    /// Starts playing `aggregateID`'s output in the helper. The caller's IOProc
    /// must then be MacMixRemoteOutputIOProc with `mirror.output`, and the
    /// aggregate's output streams turned off. nil: play in-process.
    func attach(aggregateID: AudioObjectID, description: [String: Any],
                audioContext: MacMixAudioIOContextRef) -> Mirror? {
        guard !UserDefaults.standard.bool(forKey: Self.disabledDefaultsKey) else { return nil }
        guard let payload = try? PropertyListSerialization.data(fromPropertyList: description,
                                                                format: .binary, options: 0) else {
            DiagnosticLog.shared.record("output_helper", "mirror_description_invalid", level: "error")
            return nil
        }
        var descriptor: Int32 = -1
        var mappingSize: UInt64 = 0
        guard let output = MacMixRemoteOutputCreate(aggregateID, audioContext, &descriptor, &mappingSize) else {
            DiagnosticLog.shared.record("output_helper", "ring_unavailable", level: "error",
                fields: ["aggregate": String(aggregateID)])
            return nil
        }
        defer { close(descriptor) }

        lock.lock()
        defer { lock.unlock() }
        guard ensureRunningLocked() else {
            MacMixRemoteOutputDestroy(output)
            return nil
        }
        let id = nextMirrorID
        nextMirrorID &+= 1
        let status = payload.withUnsafeBytes { bytes in
            MacMixAudioOutputHelperRequest(socket, UInt32(MacMixAudioOutputOpCreate), id,
                bytes.baseAddress, UInt32(bytes.count), descriptor, mappingSize, Self.requestTimeout)
        }
        guard status == Int32(MacMixAudioOutputStatusOK) else {
            DiagnosticLog.shared.record("output_helper", "mirror_create_failed", level: "error",
                fields: ["status": String(status), "aggregate": String(aggregateID)])
            if status < 0 { endHelperLocked(reason: "request_failed") }
            MacMixRemoteOutputDestroy(output)
            return nil
        }
        return Mirror(id: id, generation: generation, output: output)
    }

    /// Only after the IOProc that wrote to the mirror has been destroyed.
    func detach(_ mirror: Mirror) {
        lock.lock()
        if mirror.generation == generation, socket >= 0 {
            let status = MacMixAudioOutputHelperRequest(socket, UInt32(MacMixAudioOutputOpDestroy), mirror.id,
                nil, 0, -1, 0, Self.requestTimeout)
            if status < 0 { endHelperLocked(reason: "request_failed") }
        }
        lock.unlock()
        MacMixRemoteOutputDestroy(mirror.output)
    }

    /// False once the helper has ended or the mirror's IO stopped abnormally;
    /// the graph then has to be rebuilt.
    func isHealthy(_ mirror: Mirror) -> Bool {
        mirror.generation == liveGeneration.load(ordering: .acquiring)
            && !MacMixRemoteOutputGetStatistics(mirror.output).consumerFailed
    }

    func statistics(_ mirror: Mirror) -> MacMixRemoteOutputStatistics {
        MacMixRemoteOutputGetStatistics(mirror.output)
    }

    private func ensureRunningLocked() -> Bool {
        if socket >= 0 { return true }
        let now = Date()
        if let pausedUntil, now < pausedUntil { return false }
        pausedUntil = nil
        recentLaunches.removeAll { now.timeIntervalSince($0) > Self.launchWindow }
        if recentLaunches.count >= Self.launchesPerWindow {
            // Keeps exiting: play in-process for a while instead of relaunching.
            pausedUntil = now.addingTimeInterval(Self.pauseAfterRepeatedExits)
            recentLaunches.removeAll()
            DiagnosticLog.shared.record("output_helper", "helper_paused", level: "error")
            return false
        }
        guard let helperPath else {
            DiagnosticLog.shared.record("output_helper", "helper_missing", level: "error")
            pausedUntil = now.addingTimeInterval(Self.pauseAfterRepeatedExits)
            return false
        }
        recentLaunches.append(now)
        var childPID: pid_t = 0
        let descriptor = helperPath.withCString { MacMixAudioOutputHelperSpawn($0, &childPID) }
        guard descriptor >= 0 else {
            DiagnosticLog.shared.record("output_helper", "helper_launch_failed", level: "error",
                fields: ["errno": String(errno)])
            return false
        }
        socket = descriptor
        pid = childPID
        liveGeneration.store(generation, ordering: .releasing)
        let source = DispatchSource.makeProcessSource(identifier: childPID, eventMask: .exit, queue: exitQueue)
        source.setEventHandler { [weak self] in self?.helperExited(childPID) }
        source.resume()
        exitSources[childPID] = source
        DiagnosticLog.shared.record("output_helper", "helper_started", fields: ["pid": String(childPID)])
        Self.logger.notice("Audio output helper started pid=\(childPID)")
        return true
    }

    private func helperExited(_ exitedPID: pid_t) {
        var status: Int32 = 0
        waitpid(exitedPID, &status, 0)
        lock.lock()
        defer { lock.unlock() }
        exitSources.removeValue(forKey: exitedPID)?.cancel()
        guard exitedPID == pid else { return }
        DiagnosticLog.shared.record("output_helper", "helper_exited", level: "error",
            fields: ["pid": String(exitedPID), "status": String(status)])
        Self.logger.error("Audio output helper exited pid=\(exitedPID) status=\(status)")
        closeLocked()
    }

    /// The helper stopped answering: make every graph that uses it rebuild.
    private func endHelperLocked(reason: String) {
        guard socket >= 0 else { return }
        DiagnosticLog.shared.record("output_helper", "helper_ended", level: "error",
            fields: ["pid": String(pid), "reason": reason])
        kill(pid, SIGKILL)
        closeLocked()
    }

    private func closeLocked() {
        if socket >= 0 { close(socket) }
        socket = -1
        pid = 0
        generation &+= 1
        liveGeneration.store(.max, ordering: .releasing)
    }
}
