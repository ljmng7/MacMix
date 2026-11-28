// Compiled alongside the production scheduler by run-device-volume-tests.sh.
// Invalid HAL identity guarantees this regression cannot change real volume.
struct AudioDevice {
    let id: AudioObjectID
    let uid: String
    let volume: Double?
}
nonisolated enum AudioDeviceDirection { case output }
nonisolated struct CoreAudioHardware {
    func setVolume(_ value: Double, for id: AudioObjectID, direction: AudioDeviceDirection) -> Bool {
        fatalError("A stale device identity must never reach a write")
    }
    func isMuted(for id: AudioObjectID, direction: AudioDeviceDirection) -> Bool? { false }
    func setMuted(_ muted: Bool, for id: AudioObjectID, direction: AudioDeviceDirection) {}
    func volume(for id: AudioObjectID, direction: AudioDeviceDirection) -> Double? { nil }
}
nonisolated final class VolumeReadbackLog: @unchecked Sendable {
    private let lock = NSLock()
    private var revisions: [UInt64] = []
    func append(_ value: Double?, revision: UInt64) {
        precondition(!Thread.isMainThread, "HAL work must run off the main thread")
        precondition(value == nil, "Invalid device must not yield a volume")
        lock.lock(); defer { lock.unlock() }
        revisions.append(revision)
    }
    func snapshot() -> [UInt64] {
        lock.lock(); defer { lock.unlock() }
        return revisions
    }
}
@main struct RoutedDeviceVolumeSchedulerTests {
    static func main() async throws {
        let log = VolumeReadbackLog()
        let worker = RoutedDeviceVolumeWorker(deviceID: .max, uid: "missing-test-device") {
            log.append($0, revision: $1)
        }
        for revision in 1...500 { worker.submit(Double(revision) / 500, revision: UInt64(revision)) }
        try await Task.sleep(for: .milliseconds(150))
        let first = log.snapshot()
        precondition(first.last == 500, "First burst lost its final edit")
        precondition(first.count <= 2, "Slider edits were not coalesced")
        for revision in 501...1000 { worker.submit(Double(1000 - revision) / 500, revision: UInt64(revision)) }
        try await Task.sleep(for: .milliseconds(150))
        let all = log.snapshot()
        precondition(all.last == 1000, "Second burst lost its final edit")
        precondition(all.count - first.count <= 2, "Second burst was not coalesced")
        print("Device volume scheduler: 1,000 edits -> \(all.count) background batches; final revisions retained; stale device writes blocked.")
        withExtendedLifetime(worker) {}
        await routedDeviceVolumesTests()
    }
}

// The multi-device volume owner decides system vs. per-device volume on its own;
// it needs nothing from per-app volume. Only the system path writes here, so no
// HAL write is attempted.
@MainActor func routedDeviceVolumesTests() async {
    let speakers = AudioDevice(id: .max, uid: "speakers", volume: 0.4)
    let headphones = AudioDevice(id: .max - 1, uid: "headphones", volume: 0.7)
    var active = true
    var connected = [speakers, headphones]
    var systemWrites: [Double] = []
    let volumes = RoutedDeviceVolumes()
    volumes.setVolume(0.5, device: speakers)
    precondition(systemWrites.isEmpty, "Unconnected owner must not write")
    volumes.connect(.init(
        isFeatureActive: { active }, connectedDevices: { connected },
        currentOutputUID: { "speakers" }, setSystemVolume: { systemWrites.append($0) },
        readback: { _, _ in }))
    volumes.setVolume(0.5, device: speakers)
    precondition(systemWrites == [0.5], "The system output uses the system volume")
    volumes.setVolume(.nan, device: speakers)
    active = false
    volumes.setVolume(0.6, device: speakers)
    active = true
    connected = [headphones]
    volumes.setVolume(0.6, device: speakers)
    precondition(systemWrites == [0.5], "Invalid values, inactive routing and missing devices are ignored")
    let state = volumes.state(for: headphones)
    precondition(state.volume == 0.7 && volumes.state(for: headphones) === state, "Rows share one state per device")
    volumes.prune(keeping: [AudioDevice(id: 1, uid: "headphones", volume: 0.7)])
    precondition(volumes.state(for: headphones) !== state, "A re-created device gets a fresh state")
    print("Routed device volumes: system path, ignored edits, shared and pruned states passed.")
}
