import CoreAudio
import Foundation

// Read-only BTAudioHALPlugin property on the output device. Its absence is
// normal on other transports and on systems that do not expose the profile.
nonisolated enum BluetoothAudioProfile: UInt32 {
    case media = 0x7461636C // tacl
    case call = 0x7473636F  // tsco

    private static let selector: AudioObjectPropertySelector = 0x61766370 // avcp

    static func supported(on device: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectHasProperty(device, &address)
    }

    static func read(_ device: AudioObjectID) -> Self? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var raw: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &raw) == noErr,
              size == MemoryLayout<UInt32>.size else { return nil }
        return Self(rawValue: raw)
    }
}

// Bound to one physical output of one graph. A graph created mid-call is
// already configured for that profile. Never infer a switch from a failed read.
nonisolated struct BluetoothProfileWatch {
    private var baseline: BluetoothAudioProfile?
    private var changedAt: TimeInterval?

    init(_ initial: BluetoothAudioProfile?) { baseline = initial }

    mutating func needsRebuild(_ profile: BluetoothAudioProfile?, now: TimeInterval) -> Bool {
        guard let profile else { changedAt = nil; return false }
        if baseline == nil { baseline = profile }
        guard profile != baseline else { changedAt = nil; return false }
        guard let changedAt else { self.changedAt = now; return false }
        // The profile can flip before the transport starts delivering frames.
        // Two half-second refresh intervals, allowing for timer jitter.
        return now - changedAt >= 0.9
    }
}
