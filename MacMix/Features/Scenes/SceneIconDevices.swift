import AppKit

/// A single observation for both directions so a device scan saves presets at most once.
struct SceneIconDevices: Equatable {
    let outputs: [AudioDevice]
    let inputs: [AudioDevice]

    @MainActor
    func cacheIcons(in store: AudioSceneStore, from previous: Self) {
        var presets = store.presets
        var encoded: [ObjectIdentifier: Data] = [:]
        var changed = false

        func update(_ devices: [AudioDevice], at keyPath: WritableKeyPath<AudioScenePreset, AudioSceneDevice?>) {
            for index in presets.indices {
                guard var saved = presets[index][keyPath: keyPath],
                      let device = devices.first(where: { $0.uid == saved.uid }) else { continue }
                let symbolChanged = saved.iconName != device.iconName
                guard symbolChanged || saved.systemIconData == nil else { continue }
                let data = device.systemIcon.flatMap { image in
                    let id = ObjectIdentifier(image)
                    if let cached = encoded[id] { return cached }
                    let bytes = image.tiffRepresentation
                    encoded[id] = bytes
                    return bytes
                }
                guard symbolChanged || data != nil else { continue }
                saved.iconName = device.iconName
                saved.systemIconData = data
                presets[index][keyPath: keyPath] = saved
                changed = true
            }
        }

        // SwiftUI passes equal values for the initial callback. Later changes
        // refresh only the direction whose device list changed.
        let initial = previous == self
        if initial || previous.outputs != outputs { update(outputs, at: \.output) }
        if initial || previous.inputs != inputs { update(inputs, at: \.input) }
        if changed { store.presets = presets }
    }
}
