import AppKit
import CoreAudio
import Foundation
import Observation

// Module-local HAL functions shadow CoreAudio in this test executable only.
// Tests exercise the production translation and array readers without touching
// any real audio devices or changing the test machine's output.
nonisolated enum FakeHAL {
    nonisolated(unsafe) static var selected: [UInt32] = [7]
    nonisolated(unsafe) static var available: [UInt32] = [7, 9]
    nonisolated(unsafe) static var names: [UInt32: String] = [7: "Living Room HomePod", 9: "Bedroom HomePod"]
    nonisolated(unsafe) static var supported = true
    nonisolated(unsafe) static var settable = true
    nonisolated(unsafe) static var readFails = false
    nonisolated(unsafe) static var malformedSize = false
    nonisolated(unsafe) static var writes: [UInt32] = []
    nonisolated(unsafe) static var maskWrites: [(UInt64, Bool)] = []

    static func values(_ selector: AudioObjectPropertySelector) -> [UInt32] {
        selector == kAudioDevicePropertyDataSource ? selected : available
    }
}

nonisolated func AudioObjectHasProperty(_ id: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>) -> Bool {
    precondition(address.pointee.mScope == kAudioDevicePropertyScopeOutput)
    return FakeHAL.supported
}

nonisolated func AudioObjectGetPropertyDataSize(_ id: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
    _ qualifierSize: UInt32, _ qualifier: UnsafeRawPointer?, _ size: UnsafeMutablePointer<UInt32>) -> OSStatus {
    size.pointee = FakeHAL.malformedSize ? 3 : UInt32(FakeHAL.values(address.pointee.mSelector).count * 4)
    return FakeHAL.readFails ? -1 : noErr
}

nonisolated func AudioObjectGetPropertyData(_ id: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
    _ qualifierSize: UInt32, _ qualifier: UnsafeRawPointer?, _ size: UnsafeMutablePointer<UInt32>,
    _ data: UnsafeMutableRawPointer) -> OSStatus {
    guard !FakeHAL.readFails else { return -1 }
    if address.pointee.mSelector == kAudioDevicePropertyDataSourceNameForIDCFString {
        let translation = data.assumingMemoryBound(to: AudioValueTranslation.self).pointee
        let sourceID = translation.mInputData.assumingMemoryBound(to: UInt32.self).pointee
        guard let name = FakeHAL.names[sourceID] else { return -1 }
        translation.mOutputData.assumingMemoryBound(to: Unmanaged<CFString>?.self).pointee =
            Unmanaged.passRetained(name as CFString)
    } else {
        let values = FakeHAL.values(address.pointee.mSelector)
        guard size.pointee >= UInt32(values.count * 4) else { return -1 }
        for (index, value) in values.enumerated() {
            data.assumingMemoryBound(to: UInt32.self)[index] = value
        }
        size.pointee = UInt32(values.count * 4)
    }
    return noErr
}

nonisolated func AudioObjectIsPropertySettable(_ id: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
    _ settable: UnsafeMutablePointer<DarwinBoolean>) -> OSStatus {
    settable.pointee = DarwinBoolean(FakeHAL.settable)
    return noErr
}

nonisolated func AudioObjectSetPropertyData(_ id: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
    _ qualifierSize: UInt32, _ qualifier: UnsafeRawPointer?, _ size: UInt32, _ data: UnsafeRawPointer) -> OSStatus {
    precondition(address.pointee.mSelector == kAudioDevicePropertyDataSource && size == 4)
    let sourceID = data.assumingMemoryBound(to: UInt32.self).pointee
    FakeHAL.writes.append(sourceID)
    FakeHAL.selected = [sourceID]
    return noErr
}

struct AudioDeviceBattery: Equatable {}
struct AudioAccessoryControlState: Equatable {}

nonisolated func MacMixAudioIOContextSetDestinationMask(_ context: Int, _ index: Int,
    _ mask: UInt64, _ initializeBeforeStart: Bool) {
    precondition(index == 0)
    FakeHAL.maskWrites.append((mask, initializeBeforeStart))
}

@main struct AirPlayAudioRoutesTests {
    @MainActor static func main() {
        checkDeviceObservation()
        let snapshot = AirPlayDataSources.read(deviceID: 100)
        precondition(snapshot.sources.map(\.id) == [7, 9])
        precondition(snapshot.selectedName == "Living Room HomePod")
        FakeHAL.selected = [7, 9]
        precondition(AirPlayDataSources.read(deviceID: 100).selectedName == "Living Room HomePod, Bedroom HomePod")
        precondition(!AirPlayDataSources.isSelected(7, deviceID: 100), "A group is not the requested single receiver")

        FakeHAL.available = [7, 7]
        precondition(AirPlayDataSources.read(deviceID: 100).sources.map(\.id) == [7, 9], "Deduplicate and retain selected receivers absent from available list")
        FakeHAL.names.removeValue(forKey: 9)
        precondition(AirPlayDataSources.read(deviceID: 100).selectedName == nil, "Do not mislabel a partially unknown group")
        FakeHAL.names[9] = "   "
        precondition(AirPlayDataSources.read(deviceID: 100).sources.count == 1)

        FakeHAL.supported = false
        precondition(AirPlayDataSources.read(deviceID: 100).sources.isEmpty)
        FakeHAL.supported = true
        FakeHAL.malformedSize = true
        precondition(AirPlayDataSources.read(deviceID: 100).sources.isEmpty)
        FakeHAL.malformedSize = false
        FakeHAL.readFails = true
        precondition(AirPlayDataSources.read(deviceID: 100).selectedName == nil)
        FakeHAL.readFails = false

        FakeHAL.available = [7, 9]
        FakeHAL.selected = [7]
        precondition(!AirPlayDataSources.select(99, deviceID: 100) && FakeHAL.writes.isEmpty)
        FakeHAL.settable = false
        precondition(!AirPlayDataSources.select(9, deviceID: 100) && FakeHAL.writes.isEmpty)
        precondition(AirPlayDataSources.select(7, deviceID: 100), "Already selected does not require a write")
        FakeHAL.settable = true
        precondition(AirPlayDataSources.select(9, deviceID: 100))
        precondition(AirPlayDataSources.isSelected(9, deviceID: 100) && FakeHAL.writes == [9])

        let state = OutputAudioState()
        let base = device(name: "AirPlay", current: true)
        var living = device(name: "Living Room HomePod", current: false)
        living.dataSourceID = 7
        var bedroom = device(name: "Bedroom HomePod", current: true)
        bedroom.dataSourceID = 9
        precondition(living.id == bedroom.id && living.uid == bedroom.uid)
        precondition(living.selectionID != bedroom.selectionID)
        precondition(living != bedroom)
        state.devices = [base]
        state.airPlayDestinations = [living, bedroom]
        precondition(state.selectionDevices.count == 2)
        do {
            let suite = "com.macmix.tests.airplay-panel.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = PanelItemOrganizationStore(defaults: defaults)
            let rows = state.panelRows
            precondition(rows.map(\.orderKey) == [living.selectionID, bedroom.selectionID])
            store.togglePinOutput(bedroom.selectionID)
            store.hideOutput(rows[0].hiddenPanelDevice)
            let split = store.partitionedOutputs(state.panelRows, key: \.orderKey)
            precondition(split.pinned.map(\.orderKey) == [bedroom.selectionID] && split.unpinned.isEmpty)
            state.airPlayDestinations = [bedroom, living]
            precondition(store.orderedVisibleOutputs(state.panelRows, key: \.orderKey).map(\.orderKey)
                == [bedroom.selectionID])
            store.unhideOutput(id: living.selectionID)
            state.airPlayDestinations = [living, bedroom]
            precondition(store.orderedVisibleOutputs(state.panelRows, key: \.orderKey).map(\.orderKey)
                == [bedroom.selectionID, living.selectionID])
        }
        precondition(state.selectionDevices[0].volume == nil)
        precondition(state.selectionDevices[1].volume == 0.5)
        state.devices[0].volume = 0.8
        precondition(state.selectionDevices[1].volume == 0.8, "Receiver rows reflect live hardware volume")
        state.airPlayDestinations = []
        precondition(state.panelRows.map(\.orderKey) == [base.selectionID])
        precondition(state.selectionDevices == state.devices, "Missing data sources retain the HAL row")

        // Active group members remain highlighted, but clicking one must switch
        // to that single receiver rather than short-circuit as already selected.
        living = device(name: "Living Room HomePod", current: true)
        living.dataSourceID = 7
        bedroom = device(name: "Bedroom HomePod", current: true)
        bedroom.dataSourceID = 9
        state.devices = [base] // A group has no single selected source ID.
        state.airPlayDestinations = [living, bedroom]
        precondition(state.selectionDevices.allSatisfy(\.isCurrent))
        precondition(!state.isSelected(living) && !state.isSelected(bedroom))
        var single = base
        single.dataSourceID = 7
        state.devices = [single]
        precondition(state.isSelected(living) && !state.isSelected(bedroom))

        let hardware = CoreAudioHardware()
        state.devices = [base]
        FakeHAL.selected = [9]
        FakeHAL.names = [7: "Living Room HomePod"]
        state.airPlayDestinations = hardware.airPlayDestinations(in: state.devices)
        precondition(state.selectionDevices == state.devices, "Unknown active receiver preserves the current HAL row even when another receiver is named")
        FakeHAL.selected = [7, 9]
        state.airPlayDestinations = hardware.airPlayDestinations(in: state.devices)
        precondition(state.selectionDevices == state.devices, "Partially unknown group must not appear as just its known member")
        FakeHAL.selected = []
        state.airPlayDestinations = hardware.airPlayDestinations(in: state.devices)
        precondition(state.selectionDevices == state.devices, "Unreadable active selection preserves the HAL row")
        FakeHAL.selected = [7, 9]
        FakeHAL.names[9] = "Bedroom HomePod"
        state.airPlayDestinations = hardware.airPlayDestinations(in: state.devices)
        precondition(state.selectionDevices.count == 2 && state.selectionDevices.allSatisfy(\.isCurrent))
        precondition(!state.isSelected(state.selectionDevices[0]), "A production-expanded group member can switch to a single receiver")

        var group = base
        group.selectedDataSourceIDs = [7, 9]
        state.devices = [group]
        precondition(state.routingDevices.count == 1, "A shared HAL receiver group is one app output")
        precondition(state.routingDestinations[0].dataSourceIDs == [7, 9])
        group.selectedDataSourceIDs = []
        state.devices = [group]
        precondition(state.routingDevices.isEmpty, "Do not offer an unreadable or unconnected receiver")

        // An AirPlay output nobody uses offers its receivers to connect for an app.
        var idle = device(name: "AirPlay", current: false)
        idle.selectedDataSourceIDs = []
        state.devices = [idle]
        FakeHAL.selected = []
        state.airPlayDestinations = hardware.airPlayDestinations(in: state.devices)
        precondition(state.idleAirPlayReceivers.map(\.dataSourceID) == [7, 9], "An unconnected HomePod can be chosen for an app")
        precondition(state.idleAirPlayReceivers.allSatisfy { $0.iconName == "homepod" && $0.systemIconURL == nil },
            "A recognised receiver shows its own icon, not the shared AirPlay image")
        let icons: [String: String?] = [
            "客厅 HomePod mini": "homepod.mini", "HomePod": "homepod", "卧室的 Apple TV": "appletv",
            "Samsung TV": "tv", "书房电视": "tv", "Sonos Era 100": "hifispeaker", "客厅音箱": "hifispeaker",
            "Kitchen": nil, "AirPlay": nil,
        ]
        for (name, symbol) in icons {
            precondition(AirPlayReceiverIcon.symbolName(for: name) == symbol, "Icon for \(name)")
        }
        FakeHAL.selected = [7, 9]
        FakeHAL.names = [7: "Living Room HomePod"]
        state.airPlayDestinations = hardware.airPlayDestinations(in: state.devices)
        precondition(state.idleAirPlayReceivers.isEmpty, "An unnamed active selection is not idle")
        FakeHAL.names[9] = "Bedroom HomePod"
        var connected = idle
        connected.selectedDataSourceIDs = [7, 9]
        state.devices = [connected]
        state.airPlayDestinations = hardware.airPlayDestinations(in: state.devices)
        precondition(state.idleAirPlayReceivers.isEmpty, "Never offer to replace a connected receiver selection")
        var idleDefault = device(name: "AirPlay", current: true)
        idleDefault.selectedDataSourceIDs = []
        state.devices = [idleDefault]
        FakeHAL.selected = []
        state.airPlayDestinations = hardware.airPlayDestinations(in: state.devices)
        precondition(state.idleAirPlayReceivers.isEmpty, "An unreadable default output keeps its HAL row only")

        FakeHAL.selected = [9, 7]
        let route = AirPlayOutputRoute(deviceID: 100, sourceIDs: [7, 9])
        precondition(route.isConnected, "Receiver group order is not significant")
        precondition(AirPlayOutputRoute.validatedUIDs(["local", "airplay-hal"], routes: ["airplay-hal": route]) == ["local", "airplay-hal"])
        FakeHAL.selected = [9]
        precondition(AirPlayOutputRoute.validatedUIDs(["local", "airplay-hal"], routes: ["airplay-hal": route]) == ["local"], "A changed receiver must not steal the old app route; local output remains")
        precondition(!AirPlayOutputRoute(deviceID: 100, sourceIDs: []).isConnected)
        FakeHAL.readFails = true
        precondition(!AirPlayOutputRoute(deviceID: 100, sourceIDs: [9]).isConnected)
        FakeHAL.readFails = false
        precondition(AirPlayOutputRoute.validatedUIDs(["local", "airplay-hal"], routes: ["airplay-hal": AirPlayOutputRoute(deviceID: 100, sourceIDs: [9])]) == ["local", "airplay-hal"], "Transient read failures must recover when the same receiver is readable again")
        precondition(FakeHAL.writes == [9], "App route validation never changes the shared receiver")

        let runningMixer = RunningMixerMaskProbe()
        runningMixer.silenceChangedAirPlayReceivers()
        precondition(FakeHAL.maskWrites.count == 1 && FakeHAL.maskWrites[0].0 == 1)
        precondition(!FakeHAL.maskWrites[0].1, "A running engine must publish an atomic mask, never write callback-owned gains")
        precondition(runningMixer.outputRoutes["music"] == ["local"], "Rendered route cache must match the published mask")
        runningMixer.silenceChangedAirPlayReceivers()
        precondition(FakeHAL.maskWrites.count == 1, "Do not repeat writes after the stale receiver is removed")

        let domain = "MacMix.Incomplete.AirPlay.Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = AppOutputRoutingStore(defaults: defaults)
        store.updateAccess(true)
        store.setFeatureEnabled(true)
        store.setSelected(true, destination: .init(uid: "airplay-hal", name: "AirPlay"), for: "music")
        FakeHAL.selected = [7, 9]
        FakeHAL.names = [7: "Living Room HomePod"]
        let incomplete = AirPlayDataSources.read(deviceID: 100)
        precondition(incomplete.selectedName == nil && incomplete.routingSourceIDs.isEmpty)
        group.selectedDataSourceIDs = incomplete.routingSourceIDs
        state.devices = [group]
        precondition(state.routingDestinations.isEmpty, "A partially unnamed group must not be offered to app routing")
        store.bindLegacyAirPlayDestinations(state.routingDestinations)
        precondition(store.destinations(for: "music")[0].dataSourceIDs == nil, "Do not permanently migrate a legacy preference using incomplete names")
        FakeHAL.selected = [9]
        precondition(AirPlayDataSources.read(deviceID: 100).routingSourceIDs.isEmpty, "An unnamed single receiver is also unreadable")
        FakeHAL.selected = [9, 7]
        FakeHAL.names[9] = "Bedroom HomePod"
        group.selectedDataSourceIDs = AirPlayDataSources.read(deviceID: 100).routingSourceIDs
        state.devices = [group]
        store.bindLegacyAirPlayDestinations(state.routingDestinations)
        precondition(store.destinations(for: "music")[0].dataSourceIDs == [7, 9], "Complete recovered metadata enables migration")
        checkDiscoveredReceivers()
        checkNearbyAccessories()
        let isAirPlay = { (uid: String) in uid.hasSuffix("-airplay") }
        precondition(RoutedOutputClockOrder.ordered(["a-airplay", "z", "m"], preferred: "a-airplay", isAirPlay: isAirPlay) == ["m", "z", "a-airplay"], "AirPlay never clocks a route with a local output")
        precondition(RoutedOutputClockOrder.ordered(["a", "z", "z"], preferred: "z", isAirPlay: isAirPlay) == ["z", "a"], "The preferred clock leads and duplicates collapse")
        precondition(RoutedOutputClockOrder.ordered(["b-airplay", "a-airplay"], preferred: "b-airplay", isAirPlay: isAirPlay) == ["b-airplay", "a-airplay"], "AirPlay-only routes keep the preferred clock")
        print("AirPlay route regression tests passed")
    }

    @MainActor static func checkDeviceObservation() {
        let output = OutputAudioState()
        let input = InputAudioState()
        let base = device(name: "AirPlay", current: true)
        let other = AudioDevice(id: 200, uid: "usb", name: "USB", manufacturer: nil, modelUID: nil,
            iconName: "speaker", systemIconURL: nil, systemIcon: nil,
            transportType: kAudioDeviceTransportTypeUSB, isCurrent: false, volume: 0.4)
        output.devices = [base, other]
        input.devices = [other]
        output.systemVolume = 0.5
        input.inputVolume = 0.4
        var active = device(name: "Living Room", current: true)
        active.dataSourceID = 7
        var inactive = device(name: "Bedroom", current: false)
        inactive.dataSourceID = 9
        output.airPlayDestinations = [active, inactive]
        let topology = output.topology
        let current = output.panelLevel(for: active)!
        precondition(output.panelLevel(for: inactive) == nil)
        precondition(output.topology.uids == ["airplay-hal", "usb"])
        precondition(output.topology.currentDevice?.uid == base.uid)

        @MainActor final class Changes {
            var list = false
            var row = false
            var inputList = false
        }
        let changes = Changes()
        withObservationTracking {
            _ = output.panelRows
            _ = output.topology.level(for: other)?.value
            _ = output.supportsSystemVolume
        } onChange: { MainActor.assumeIsolated { changes.list = true } }
        withObservationTracking {
            _ = current.value
        } onChange: { MainActor.assumeIsolated { changes.row = true } }
        withObservationTracking {
            _ = input.topology.devices
            _ = input.supportsInputVolume
        } onChange: { MainActor.assumeIsolated { changes.inputList = true } }

        output.devices[0].volume = 0.8
        output.airPlayDestinations[0].volume = 0.8
        output.systemVolume = 0.8
        input.devices[0].volume = 0.3
        input.inputVolume = 0.3
        precondition(changes.row && !changes.list && !changes.inputList)
        precondition(output.topology === topology && output.panelLevel(for: active) === current)
        precondition(output.selectionDevices.map(\.volume) == [0.8, nil, 0.4])
        precondition(input.topology.level(for: other)?.applying(to: other).volume == 0.3)

        input.inputVolume = nil
        precondition(changes.inputList && !input.supportsInputVolume)
        output.airPlayDestinations = [inactive, active]
        precondition(changes.list && output.panelDevices.first?.selectionID == inactive.selectionID)
        output.devices = [other]
        precondition(output.topology !== topology && output.topology.uids == ["usb"])
        precondition(output.topology.currentDevice == nil && output.topology.level(for: base) == nil)
        output.devices = [base, other]
        precondition(output.panelLevel(for: active)?.value == 0.5 && output.panelLevel(for: active) !== current)
        print("Device observation: isolated volume updates, AirPlay order, input capability and reconnect passed")
    }

    @MainActor static func checkNearbyAccessories() {
        func accessory(_ address: String) -> NearbyAudioAccessory {
            NearbyAudioAccessory(address: address, name: address, modelUID: "model", availability: .linkedWithoutOutput)
        }
        let state = OutputAudioState()
        state.nearbyAccessories = [accessory("30-7A-00-00-00-01"), accessory("30-7A-00-00-00-02")]
        let saved = AppOutputDestination(uid: "30-7A-00-00-00-01:output", name: "AirPods")
        precondition(state.selectedDestination(for: state.nearbyAccessories[0], in: [saved]) == saved, "A saved route matches its taken-off headphones")
        precondition(state.selectedDestination(for: state.nearbyAccessories[1], in: [saved]) == nil, "Other headphones stay offered to apps")

        let airPods = AudioDevice(id: 200, uid: "30-7A-00-00-00-03:output", name: "AirPods", manufacturer: nil, modelUID: nil,
            iconName: "airpods", systemIconURL: nil, systemIcon: nil,
            transportType: kAudioDeviceTransportTypeBluetooth, isCurrent: false, volume: 0.5)
        let speaker = device(name: "Speaker", current: true)
        let ordered = OutputAudioState()
        ordered.devices = [airPods, speaker]
        ordered.recordRowOrder()
        ordered.devices = [speaker]
        ordered.nearbyAccessories = [accessory("30-7A-00-00-00-03")]
        ordered.recordRowOrder()
        precondition(ordered.orderedRows(for: ordered.routingDevices).first?.orderKey.hasPrefix("bt:") == true, "Taken-off headphones keep their place in an app's list")

        let usb = AudioDevice(id: 201, uid: "usb", name: "USB", manufacturer: nil, modelUID: nil,
            iconName: "speaker", systemIconURL: nil, systemIcon: nil,
            transportType: nil, isCurrent: false, volume: 0.4)
        let hdmi = AudioDevice(id: 202, uid: "hdmi", name: "HDMI", manufacturer: nil, modelUID: nil,
            iconName: "speaker", systemIconURL: nil, systemIcon: nil,
            transportType: nil, isCurrent: false, volume: nil)
        ordered.devices = [hdmi, speaker, airPods, usb]
        precondition(ordered.orderedDevices(ordered.devices) == [airPods, speaker, hdmi, usb],
                     "Unknown devices follow recorded ones in source order")
        ordered.recordRowOrder()
        ordered.devices = [usb, speaker, hdmi, airPods]
        ordered.recordRowOrder()
        let rows = ordered.orderedRows(for: ordered.devices)
        precondition(rows.map(\.id) == [OutputRow.device(airPods).id, OutputRow.nearby(ordered.nearbyAccessories[0]).id,
                                       OutputRow.device(speaker).id, OutputRow.device(hdmi).id, OutputRow.device(usb).id],
                     "Rows sharing a Bluetooth key stay in source order across repeated scans")
        let devicesOnly = rows.compactMap { row -> AudioDevice? in
            if case let .device(device) = row { return device }
            return nil
        }
        precondition(ordered.orderedDevices(ordered.devices) == devicesOnly)
    }

    @MainActor static func checkDiscoveredReceivers() {
        func ad(_ name: String, id: String?, model: String? = nil, features: String? = "0x4A7FCA00,0xBC354BD0") -> AirPlayReceiverAdvertisement {
            var txt: [String: String] = [:]
            txt["deviceid"] = id; txt["model"] = model; txt["features"] = features
            return AirPlayReceiverAdvertisement(name: name, txt: txt)
        }
        let receivers = DiscoveredAirPlayReceiver.receivers(from: [
            ad("Living Room", id: "AA", model: "AudioAccessory5,1"),
            ad("Living Room", id: "AA", model: "AudioAccessory5,1"),
            ad("This Mac", id: "BB", model: "Mac16,1"),
            ad("Video Only", id: "CC", features: "0x4A7FC800,0x0"),
            ad("Bedroom", id: nil, features: nil),
        ], excludingName: "This Mac")
        precondition(receivers.map(\.name) == ["Bedroom", "Living Room"], "Dedupes interfaces, drops this Mac and video-only receivers")
        precondition(receivers[1].symbolName == "homepod.mini" && receivers[0].symbolName == "airplayaudio")

        let partial = DiscoveredAirPlayReceiver.receivers(from: [ad("Attic", id: "FF")], excludingName: nil)
        let held = DiscoveredAirPlayReceiver.retaining(receivers, in: partial)
        precondition(held.map(\.name) == ["Attic", "Bedroom", "Living Room"], "A partial first batch must not drop known receivers")
        precondition(DiscoveredAirPlayReceiver.retaining(held, in: held) == held, "A complete batch has nothing left to remove")

        // A Home Theater as reported by dns-sd: an Apple TV leading a HomePod mini stereo pair.
        func member(_ name: String, id: String, model: String, gid: String = "9CA4", gcgl: String = "1",
                    igl: String, pgmid: String?, gpn: String?) -> AirPlayReceiverAdvertisement {
            var txt = ["deviceid": id, "model": model, "features": "0x4A7FCA00,0x3C354BD0",
                       "gid": gid, "gcgl": gcgl, "igl": igl]
            txt["pgmid"] = pgmid; txt["gpn"] = gpn
            return AirPlayReceiverAdvertisement(name: name, txt: txt)
        }
        let right = member("HomePod-R", id: "36", model: "AudioAccessory5,1", igl: "0", pgmid: "2", gpn: "Home Theater")
        let left = member("HomePod-L", id: "D6", model: "AudioAccessory5,1", igl: "0", pgmid: "1", gpn: "Home Theater")
        let appleTV = member("客厅", id: "8E", model: "AppleTV14,1", igl: "1", pgmid: "0", gpn: "家庭影院")
        let mini = member("Mac mini", id: "3A", model: "Mac16,10", gid: "EE10", gcgl: "0", igl: "0", pgmid: nil, gpn: nil)
        let theater = DiscoveredAirPlayReceiver.receivers(from: [right, left, right, appleTV, appleTV, mini], excludingName: nil)
        precondition(theater.map(\.name) == ["Home Theater", "Mac mini"], "Grouped receivers form one entry named as the system does")
        precondition(theater[0].id == "group:9CA4" && theater[0].memberNames == ["客厅", "HomePod-L", "HomePod-R"])
        precondition(theater[0].symbolName == "homepod.mini.and.appletv" && theater[0].modelID == "AppleTV14,1")
        let firstBatch = DiscoveredAirPlayReceiver.receivers(from: [right], excludingName: nil)
        precondition(firstBatch.map(\.id) == ["group:9CA4"] && firstBatch[0].symbolName == "homepod.mini",
            "A partial batch keeps the group's id")
        let pair = DiscoveredAirPlayReceiver.receivers(from: [
            member("Left", id: "1", model: "AudioAccessory1,1", gid: "P", igl: "1", pgmid: "1", gpn: nil),
            member("Right", id: "2", model: "AudioAccessory1,1", gid: "P", igl: "0", pgmid: "2", gpn: nil),
        ], excludingName: nil)
        precondition(pair.map(\.name) == ["Left"] && pair[0].symbolName == "homepod.2", "Without a group name, the leader names the pair")

        // issue #14: a HomePod mini stereo pair keeps one gid per speaker and shares only tsid.
        func paired(_ name: String, id: String, gid: String, tsid: String?, igl: String) -> AirPlayReceiverAdvertisement {
            let base = member(name, id: id, model: "AudioAccessory5,1", gid: gid, igl: igl, pgmid: nil, gpn: "Bedroom")
            return AirPlayReceiverAdvertisement(name: name, txt: base.txt.merging(["tsid": tsid].compactMapValues { $0 }) { $1 })
        }
        let pairLeft = paired("Bedroom", id: "A1", gid: "G-A1", tsid: "T7", igl: "1")
        let pairRight = paired("Bedroom (2)", id: "B2", gid: "G-B2", tsid: "T7", igl: "0")
        let stereo = DiscoveredAirPlayReceiver.receivers(from: [pairLeft, pairRight, pairRight, mini], excludingName: nil)
        precondition(stereo.map(\.name) == ["Bedroom", "Mac mini"], "A stereo pair with separate gids forms one entry")
        precondition(stereo[0].id == "group:tsid:T7" && stereo[0].memberNames.sorted() == ["Bedroom", "Bedroom (2)"]
            && stereo[0].symbolName == "homepod.mini.2")
        let halfPair = DiscoveredAirPlayReceiver.receivers(from: [pairRight], excludingName: nil)
        precondition(halfPair.map(\.id) == ["group:tsid:T7"], "One speaker of the pair already carries the pair's id")
        let mixed = DiscoveredAirPlayReceiver.receivers(from: [
            paired("Den", id: "C3", gid: "G-C", tsid: "T9", igl: "1"),
            paired("Den (2)", id: "D4", gid: "G-C", tsid: nil, igl: "0"),
        ], excludingName: nil)
        precondition(mixed.map(\.id) == ["group:tsid:T9"] && mixed[0].memberNames.count == 2,
            "A member without tsid joins its group through the shared gid")
        let solo = DiscoveredAirPlayReceiver.receivers(from: [
            paired("Hall", id: "E5", gid: "G-E", tsid: "T1", igl: "0"),
        ].map { AirPlayReceiverAdvertisement(name: $0.name, txt: $0.txt.merging(["gcgl": "0"]) { $1 }) }, excludingName: nil)
        precondition(solo.map(\.id) == ["E5"], "A receiver outside any group stays on its own despite a tsid")
        let unled = DiscoveredAirPlayReceiver.receivers(from: [pairLeft, pairRight].map {
            AirPlayReceiverAdvertisement(name: $0.name, txt: $0.txt.merging(["gcgl": "0"]) { $1 })
        }, excludingName: nil)
        precondition(unled.map(\.id) == ["group:tsid:T7"] && unled[0].memberNames.count == 2,
            "A connecting pair that drops gcgl still shares its tsid")
        let split = DiscoveredAirPlayReceiver.receivers(from: [pairLeft, pairRight].map {
            AirPlayReceiverAdvertisement(name: $0.name, txt: $0.txt.filter { $0.key != "tsid" && $0.key != "gcgl" })
        }, excludingName: nil)
        precondition(split.count == 2, "Members without any shared key are listed on their own")
        precondition(DiscoveredAirPlayReceiver.retaining(split, in: stereo).map(\.name) == ["Bedroom", "Mac mini"],
            "Rows of members that formed a pair are replaced at once")
        precondition(DiscoveredAirPlayReceiver.retaining(stereo, in: split).map(\.name) == ["Bedroom", "Bedroom (2)", "Mac mini"],
            "A pair that split is replaced by its members, keeping unrelated receivers until confirmed gone")
        precondition(stereo[0].deviceIDs.sorted() == ["A1", "B2"] && solo[0].deviceIDs == ["E5"])

        // issue #14: macOS 27 publishes a connected stereo pair as one HAL output named "AirPlay".
        var generic = device(name: "AirPlay", current: true)
        let now = Date()
        func links(_ devices: [AudioDevice], previous: [String: String] = [:],
                   tap: OutputAudioState.AirPlayReceiverTap? = nil, learned: [String: String] = [:],
                   at date: Date = now) -> [String: OutputAudioState.AirPlayOutputLink] {
            OutputAudioState.airPlayOutputLinks(devices: devices, receivers: stereo, previous: previous,
                tap: tap, learnedNames: learned, now: date)
        }
        precondition(links([generic]).isEmpty, "Without evidence a generic output stays unlinked")
        let tap = OutputAudioState.AirPlayReceiverTap(receiverID: "group:tsid:T7", date: now, knownOutputUIDs: [])
        precondition(links([generic], tap: tap)["airplay-hal"] == .init(receiver: stereo[0], source: .tap),
            "An output that appears after a tap in MacMix belongs to the tapped receiver")
        precondition(links([generic], tap: tap, at: now.addingTimeInterval(61)).isEmpty, "An old tap explains nothing")
        let staleTap = OutputAudioState.AirPlayReceiverTap(receiverID: "group:tsid:T7", date: now, knownOutputUIDs: ["airplay-hal"])
        precondition(links([generic], tap: staleTap).isEmpty, "An output that existed before the tap is not attributed to it")
        precondition(links([generic], learned: ["AirPlay": "group:tsid:T7"])["airplay-hal"]?.source == .learned,
            "A learned generic name links later connections made elsewhere")
        precondition(links([generic], learned: ["AirPlay": "group:tsid:GONE"]).isEmpty, "A learned receiver must be present")
        precondition(links([generic], previous: ["airplay-hal": "group:tsid:T7"])["airplay-hal"]?.source == .kept)
        let byID = AudioDevice(id: 100, uid: "AirPlay:b2-1234", name: "AirPlay", manufacturer: nil, modelUID: nil,
            iconName: "airplayaudio", systemIconURL: nil, systemIcon: nil,
            transportType: kAudioDeviceTransportTypeAirPlay, isCurrent: true, volume: 0.5)
        precondition(links([byID]).isEmpty, "Device ids shorter than a MAC fragment are ignored")
        let macPair = DiscoveredAirPlayReceiver.receivers(from: [
            paired("Bedroom", id: "AA:BB:CC:DD:EE:01", gid: "G1", tsid: "T8", igl: "1"),
            paired("Bedroom (2)", id: "AA:BB:CC:DD:EE:02", gid: "G2", tsid: "T8", igl: "0"),
        ], excludingName: nil)
        let macOutput = AudioDevice(id: 100, uid: "aabbccddee02-airplay", name: "AirPlay", manufacturer: nil, modelUID: nil,
            iconName: "airplayaudio", systemIconURL: nil, systemIcon: nil,
            transportType: kAudioDeviceTransportTypeAirPlay, isCurrent: true, volume: 0.5)
        precondition(OutputAudioState.airPlayOutputLinks(devices: [macOutput], receivers: macPair, previous: [:], tap: nil,
            learnedNames: [:], now: now)["aabbccddee02-airplay"]?.source == .deviceID, "A member's device id in the UID links the output")
        let named = device(name: "Bedroom", current: true)
        precondition(links([named], tap: tap).isEmpty, "An output already named after a receiver needs no link")
        generic.selectedDataSourceIDs = []
        precondition(links([generic], tap: tap).isEmpty, "A data-source AirPlay output is not a receiver's own device")
        generic.selectedDataSourceIDs = nil
        let speakers = AudioDevice(id: 101, uid: "speakers", name: "Speakers", manufacturer: nil, modelUID: nil,
            iconName: "hifispeaker", systemIconURL: nil, systemIcon: nil, transportType: nil, isCurrent: false, volume: 0.5)
        let renamed = OutputAudioState.applying(links([generic, speakers], tap: tap), to: [generic, speakers])
        precondition(renamed.map(\.name) == ["Bedroom", "Speakers"] && renamed[0].iconName == "homepod.mini.2"
            && renamed[0].uid == "airplay-hal" && renamed[0].isCurrent, "The linked output shows the receiver's name and icon")
        let linkedState = OutputAudioState()
        linkedState.devices = renamed
        precondition(linkedState.unlistedAirPlayReceivers(stereo).map(\.name) == ["Mac mini"],
            "The linked receiver's row is no longer offered as not connected")

        let theaterState = OutputAudioState()
        theaterState.devices = [device(name: "HomePod-L", current: true)]
        precondition(theaterState.unlistedAirPlayReceivers(theater).map(\.name) == ["Mac mini"],
            "A connected group member hides the group row")

        let state = OutputAudioState()
        state.devices = [device(name: "Kitchen HomePod", current: true)]
        let found = DiscoveredAirPlayReceiver.receivers(from: [ad("Kitchen HomePod", id: "DD"), ad("Office HomePod", id: "EE")], excludingName: nil)
        state.discoveredAirPlayReceivers = state.unlistedAirPlayReceivers(found)
        precondition(state.discoveredAirPlayReceivers.map(\.name) == ["Office HomePod"], "A connected receiver keeps its Core Audio row only")
        state.recordRowOrder()
        precondition(state.orderedRows(for: state.devices).map(\.orderKey).last == "airplay:EE", "Idle receivers are offered as output rows")

        FakeHAL.supported = false
        precondition(!AirPlayDataSources.isSupported(deviceID: 100), "A receiver with its own HAL device has no data sources")
        FakeHAL.supported = true
        precondition(AirPlayDataSources.isSupported(deviceID: 100))
        state.devices = [device(name: "Office HomePod", current: false)]
        precondition(state.routingDevices.count == 1 && state.routingDestination(forAirPlayReceiverNamed: "Office HomePod")?.dataSourceIDs == nil,
            "A dedicated receiver device routes like any other output")

        var connected = device(name: "Kitchen HomePod, Office HomePod", current: false)
        connected.selectedDataSourceIDs = [7, 9]
        state.devices = [connected]
        precondition(state.routingDestination(forAirPlayReceiverNamed: "Office HomePod")?.dataSourceIDs == [7, 9], "A pending app route matches a receiver inside a group")
        precondition(state.routingDestination(forAirPlayReceiverNamed: "Office") == nil, "Only whole receiver names match")
        connected.selectedDataSourceIDs = []
        state.devices = [connected]
        precondition(state.routingDestination(forAirPlayReceiverNamed: "Office HomePod") == nil, "An output with no connected selection is not routable yet")
    }

    static func device(name: String, current: Bool) -> AudioDevice {
        AudioDevice(id: 100, uid: "airplay-hal", name: name, manufacturer: nil, modelUID: nil,
            iconName: "airplayaudio", systemIconURL: nil, systemIcon: nil,
            transportType: kAudioDeviceTransportTypeAirPlay, isCurrent: current, volume: 0.5)
    }
}
