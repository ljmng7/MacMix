import Foundation

/// Per-device volume for multi-device output, owned by the output routing
/// layer. Per-app volume (the mixer's gain chain) never reads or writes it; the
/// audio model only connects it to the device list and the system volume.
@MainActor
final class RoutedDeviceVolumes {
    struct Environment {
        var isFeatureActive: @MainActor () -> Bool
        var connectedDevices: @MainActor () -> [AudioDevice]
        var currentOutputUID: @MainActor () -> String?
        var setSystemVolume: @MainActor (Double) -> Void
        /// A volume read back from a routed device that is not the system output.
        var readback: @MainActor (_ volume: Double, _ device: AudioDevice) -> Void

        static var disconnected: Environment { Environment(
            isFeatureActive: { false }, connectedDevices: { [] }, currentOutputUID: { nil },
            setSystemVolume: { _ in }, readback: { _, _ in }) }
    }

    private var states: [String: RoutedDeviceVolumeState] = [:]
    private var environment = Environment.disconnected

    func connect(_ environment: Environment) {
        self.environment = environment
    }

    /// Shared by every app row that shows this physical device.
    func state(for device: AudioDevice) -> RoutedDeviceVolumeState {
        if let state = states[device.uid], state.deviceID == device.id { return state }
        let state = RoutedDeviceVolumeState(device: device) { [weak self] volume in
            guard let self, environment.currentOutputUID() != device.uid,
                  isConnected(device) else { return }
            environment.readback(volume, device)
        }
        states[device.uid] = state
        return state
    }

    /// The system output keeps using the system volume; any other routed
    /// device gets its own hardware volume.
    func setVolume(_ value: Double, device: AudioDevice) {
        guard environment.isFeatureActive(), value.isFinite, isConnected(device) else { return }
        if environment.currentOutputUID() == device.uid {
            environment.setSystemVolume(value)
        } else {
            state(for: device).setVolume(value)
        }
    }

    /// Drops states for devices that disappeared or were re-created.
    func prune(keeping devices: [AudioDevice]) {
        states = states.filter { uid, state in
            devices.contains { $0.uid == uid && $0.id == state.deviceID }
        }
    }

    private func isConnected(_ device: AudioDevice) -> Bool {
        environment.connectedDevices().contains { $0.uid == device.uid && $0.id == device.id }
    }
}
