//
//  AudioModel.swift
//  MacMix
//
//  Created by Jazmin on 2026/6/29.
//

import AppKit
import CoreAudio
import CoreBluetooth
import Foundation
import MacMixStudio
import Observation
import OSLog

enum OutputRow: Identifiable {
    case device(AudioDevice)
    case nearby(NearbyAudioAccessory)
    case airPlay(DiscoveredAirPlayReceiver)

    var id: String {
        switch self {
        case let .device(device): "device:\(device.selectionID)"
        case let .nearby(accessory): "nearby:\(accessory.address)"
        case let .airPlay(receiver): "airplay:\(receiver.id)"
        }
    }

    var orderKey: String {
        switch self {
        case let .device(device): Self.orderKey(device)
        case let .nearby(accessory): Self.orderKey(accessory)
        case let .airPlay(receiver): Self.orderKey(receiver)
        }
    }

    var hiddenPanelDevice: HiddenPanelDevice {
        switch self {
        case let .device(device):
            HiddenPanelDevice(id: orderKey, name: device.name, iconName: device.iconName)
        case let .nearby(accessory):
            HiddenPanelDevice(
                id: orderKey,
                name: accessory.name,
                iconName: AudioDeviceCatalog.shared.symbolName(forModelUID: accessory.modelUID) ?? "headphones"
            )
        case let .airPlay(receiver):
            HiddenPanelDevice(id: orderKey, name: receiver.name, iconName: receiver.symbolName)
        }
    }

    static func orderKey(_ device: AudioDevice) -> String {
        device.bluetoothAddress.map { "bt:\($0)" } ?? device.selectionID
    }

    static func orderKey(_ accessory: NearbyAudioAccessory) -> String {
        "bt:\(NearbyAudioAccessoryMatcher.canonical(accessory.address))"
    }

    static func orderKey(_ receiver: DiscoveredAirPlayReceiver) -> String {
        "airplay:\(receiver.id)"
    }
}

extension AudioDevice {
    var isRoutingDevice: Bool { selectedDataSourceIDs?.isEmpty != true }

    fileprivate var withoutVolume: AudioDevice {
        var device = self
        device.volume = nil
        return device
    }

    // Canonical Bluetooth address from the HAL UID ("30-7A-…:output").
    var bluetoothAddress: String? {
        guard transportType == kAudioDeviceTransportTypeBluetooth
            || transportType == kAudioDeviceTransportTypeBluetoothLE else { return nil }
        let address = NearbyAudioAccessoryMatcher.canonical(String(uid.split(separator: ":").first ?? ""))
        return address.count == 12 ? address : nil
    }

    var panelInputKey: String {
        OutputRow.orderKey(self)
    }

    var hiddenPanelInputDevice: HiddenPanelDevice {
        HiddenPanelDevice(id: panelInputKey, name: name, iconName: iconName)
    }
}

/// Lists depend on device identity, order and capabilities. Only the rows
/// displaying a level need to observe the corresponding hardware volume.
@MainActor
final class AudioDeviceTopology {
    let devices: [AudioDevice]
    let uids: Set<String>
    let currentDevice: AudioDevice?
    private let levels: [AudioObjectID: AudioDeviceLevel]

    init(_ snapshots: [AudioDevice] = []) {
        devices = snapshots.map(\.withoutVolume)
        uids = Set(devices.map(\.uid))
        currentDevice = devices.first(where: \.isCurrent)
        levels = Dictionary(snapshots.map { ($0.id, AudioDeviceLevel($0.volume)) },
                            uniquingKeysWith: { first, _ in first })
    }

    func level(for device: AudioDevice) -> AudioDeviceLevel? { levels[device.id] }

    /// Keep the same topology and row references for a volume-only update.
    fileprivate func updateLevels(from snapshots: [AudioDevice]) -> Bool {
        guard devices.count == snapshots.count,
              zip(devices, snapshots).allSatisfy({ $0.hasSameTopology(as: $1) }) else { return false }
        for device in snapshots {
            levels[device.id]?.value = device.volume
        }
        return true
    }
}

@MainActor @Observable
final class AudioDeviceLevel {
    fileprivate(set) var value: Double?

    init(_ value: Double?) { self.value = value }

    func applying(to device: AudioDevice) -> AudioDevice {
        var result = device
        result.volume = value
        return result
    }
}

@MainActor
@Observable
final class OutputAudioState {
    private(set) var topology = AudioDeviceTopology()
    var devices: [AudioDevice] = [] {
        didSet {
            if !topology.updateLevels(from: devices) { topology = AudioDeviceTopology(devices) }
        }
    }
    private var airPlaySources: [AudioDevice] = []
    var airPlayDestinations: [AudioDevice] = [] {
        didSet { airPlaySources = airPlayDestinations.map(\.withoutVolume) }
    }
    // Paired headphones advertising nearby that Core Audio does not list.
    var nearbyAccessories: [NearbyAudioAccessory] = []
    var discoveredAirPlayReceivers: [DiscoveredAirPlayReceiver] = []
    // Canonical (hex-only, uppercase) address of the accessory being connected.
    var connectingAccessoryAddress: String?
    // First-seen order of output rows. Headphones keep their place while they
    // move between the device list and the nearby rows, or reconnect with a
    // new Core Audio object that would otherwise sort last.
    private var rowRanks: [String: Int] = [:]

    func recordRowOrder() {
        let keys = devices.map(OutputRow.orderKey) + airPlayDestinations.map(OutputRow.orderKey)
            + nearbyAccessories.map(OutputRow.orderKey)
            + discoveredAirPlayReceivers.map(OutputRow.orderKey)
        var ranks = rowRanks
        for key in keys where ranks[key] == nil {
            ranks[key] = ranks.count
        }
        if ranks.count != rowRanks.count { rowRanks = ranks }
    }

    func orderedRows(for devices: [AudioDevice]) -> [OutputRow] {
        let rows = devices.map(OutputRow.device) + nearbyAccessories.map(OutputRow.nearby)
            + discoveredAirPlayReceivers.map(OutputRow.airPlay)
        return inRowOrder(rows, key: \.orderKey)
    }

    func orderedDevices(_ devices: [AudioDevice]) -> [AudioDevice] {
        inRowOrder(devices, key: OutputRow.orderKey)
    }

    private func inRowOrder<Item>(_ items: [Item], key: (Item) -> String) -> [Item] {
        guard items.count > 1 else { return items }
        let ranks = rowRanks
        guard !ranks.isEmpty else { return items }
        // Normalize each Bluetooth address once. Stable sorting preserves the
        // incoming order for equal keys and for rows not yet recorded.
        return items.map { (rank: ranks[key($0)] ?? Int.max, item: $0) }
            .sorted { $0.rank < $1.rank }
            .map(\.item)
    }

    // A receiver already offered through Core Audio keeps that row.
    func unlistedAirPlayReceivers(_ receivers: [DiscoveredAirPlayReceiver]) -> [DiscoveredAirPlayReceiver] {
        let listed = Set((devices + airPlayDestinations).map(\.name))
        return receivers.filter { listed.isDisjoint(with: $0.listedNames) }
    }

    struct AirPlayReceiverTap: Equatable {
        let receiverID: String
        let date: Date
        // AirPlay outputs that already existed, so only a new one is attributed.
        let knownOutputUIDs: Set<String>
    }

    struct AirPlayOutputLink: Equatable {
        enum Source: String { case kept, deviceID = "device_id", tap, learned }
        let receiver: DiscoveredAirPlayReceiver
        let source: Source
    }

    static let airPlayTapAttributionWindow: TimeInterval = 60

    // A receiver connected as its own HAL device can carry a generic name such
    // as "AirPlay" (a HomePod stereo pair on macOS 27, issue #14), so it matches
    // no Bonjour name: its row stays "not connected" and the output shows the
    // generic name. Link such an output to a receiver only on evidence: the
    // receiver's device id in the output's identifiers, a connection started
    // from MacMix, or the output name such a connection taught before.
    static func airPlayOutputLinks(devices: [AudioDevice], receivers: [DiscoveredAirPlayReceiver],
                                   previous: [String: String], tap: AirPlayReceiverTap?,
                                   learnedNames: [String: String], now: Date) -> [String: AirPlayOutputLink] {
        let names = Set(receivers.flatMap(\.listedNames))
        let unnamed = devices.filter {
            $0.transportType == kAudioDeviceTransportTypeAirPlay && $0.selectedDataSourceIDs == nil
                && !names.contains($0.name) && !$0.name.components(separatedBy: ", ").contains(where: names.contains)
        }
        guard !unnamed.isEmpty, !receivers.isEmpty else { return [:] }
        let byID = Dictionary(receivers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var links: [String: AirPlayOutputLink] = [:]
        var used = Set<String>()
        func link(_ device: AudioDevice, _ receiver: DiscoveredAirPlayReceiver?, _ source: AirPlayOutputLink.Source) {
            guard links[device.uid] == nil, let receiver, used.insert(receiver.id).inserted else { return }
            links[device.uid] = AirPlayOutputLink(receiver: receiver, source: source)
        }
        func hex(_ text: String) -> String {
            text.uppercased().filter { $0 != ":" && $0 != "-" }
        }
        for device in unnamed { link(device, previous[device.uid].flatMap { byID[$0] }, .kept) }
        for device in unnamed {
            let identifiers = hex([device.uid, device.modelUID ?? ""].joined(separator: " "))
            link(device, receivers.first { receiver in
                receiver.deviceIDs.contains { let id = hex($0); return id.count >= 6 && identifiers.contains(id) }
            }, .deviceID)
        }
        if let tap, now.timeIntervalSince(tap.date) <= airPlayTapAttributionWindow {
            let new = unnamed.filter { links[$0.uid] == nil && !tap.knownOutputUIDs.contains($0.uid) }
            if new.count == 1 { link(new[0], byID[tap.receiverID], .tap) }
        }
        for device in unnamed { link(device, learnedNames[device.name].flatMap { byID[$0] }, .learned) }
        return links
    }

    // The linked output takes its receiver's name and icon, as in the Sound menu.
    static func applying(_ links: [String: AirPlayOutputLink], to devices: [AudioDevice]) -> [AudioDevice] {
        devices.map { device in
            guard let receiver = links[device.uid]?.receiver else { return device }
            var linked = AudioDevice(id: device.id, uid: device.uid, name: receiver.name, manufacturer: device.manufacturer,
                modelUID: device.modelUID, iconName: receiver.symbolName, systemIconURL: nil, systemIcon: nil,
                transportType: device.transportType, isCurrent: device.isCurrent, volume: device.volume)
            linked.dataSourceID = device.dataSourceID
            linked.selectedDataSourceIDs = device.selectedDataSourceIDs
            return linked
        }
    }

    // Panel, menu bar and lock screen must agree on individual AirPlay
    // source IDs. App routing still uses the connected group as a whole.
    var panelRows: [OutputRow] {
        orderedRows(for: panelDevices)
    }

    var panelDevices: [AudioDevice] {
        guard !airPlaySources.isEmpty else { return topology.devices }
        let destinations = Dictionary(grouping: airPlaySources, by: \.uid)
        return topology.devices.flatMap { destinations[$0.uid] ?? [$0] }
    }

    func panelLevel(for device: AudioDevice) -> AudioDeviceLevel? {
        // Only active AirPlay sources share the physical output's level.
        if !device.isCurrent, device.dataSourceID != nil,
           airPlaySources.contains(where: { $0.uid == device.uid }) { return nil }
        return topology.level(for: device)
    }

    var selectionDevices: [AudioDevice] {
        panelDevices.map { device in
            panelLevel(for: device)?.applying(to: device) ?? device
        }
    }
    private(set) var supportsSystemVolume = false
    var systemVolume: Double? {
        didSet { supportsSystemVolume = systemVolume != nil }
    }
    var isSystemMuted = false
    private(set) var batteryByDeviceUID: [String: AudioDeviceBattery] = [:]
    private(set) var accessoryControlsByDeviceUID: [String: AudioAccessoryControlState] = [:]

    var currentDevice: AudioDevice? {
        devices.first(where: \.isCurrent)
    }

    // Receiver choices sharing a HAL device are not independent app outputs.
    // Offer its complete connected selection once, rather than individual members.
    var routingDevices: [AudioDevice] {
        devices.filter(\.isRoutingDevice)
    }

    // Receivers of an AirPlay output that has no connected selection. Connecting
    // one for an app takes no receiver away from the system or another route.
    var idleAirPlayReceivers: [AudioDevice] {
        let idle = Set(topology.devices.filter { $0.selectedDataSourceIDs?.isEmpty == true }.map(\.uid))
        return airPlaySources.filter { idle.contains($0.uid) && $0.dataSourceID != nil }
    }

    // Headphones an app already routes to show that saved route, which can deselect them.
    func selectedDestination(for accessory: NearbyAudioAccessory,
                             in selected: [AppOutputDestination]) -> AppOutputDestination? {
        let address = NearbyAudioAccessoryMatcher.canonical(accessory.address)
        return selected.first {
            NearbyAudioAccessoryMatcher.canonical(String($0.uid.split(separator: ":").first ?? "")) == address
        }
    }

    // Core Audio joins the names of a connected group into one device name.
    func routingDestination(forAirPlayReceiverNamed name: String) -> AppOutputDestination? {
        routingDevices.first {
            $0.transportType == kAudioDeviceTransportTypeAirPlay && $0.name.components(separatedBy: ", ").contains(name)
        }.map { AppOutputDestination(uid: $0.uid, name: $0.name, dataSourceIDs: $0.selectedDataSourceIDs) }
    }

    var routingDestinations: [AppOutputDestination] {
        routingDevices.map {
            AppOutputDestination(uid: $0.uid, name: $0.name, dataSourceIDs: $0.selectedDataSourceIDs)
        }
    }

    // A row can be a member of an active group without being the complete
    // requested output selection. Only the latter should skip a switch.
    func isSelected(_ device: AudioDevice) -> Bool {
        guard let current = currentDevice,
              current.uid == device.uid, current.id == device.id else { return false }
        return device.dataSourceID == nil || current.dataSourceID == device.dataSourceID
    }

    var menuBarSymbolName: String {
        if isSystemMuted {
            return "speaker.slash.fill"
        }

        guard let systemVolume else {
            return "speaker.wave.3.fill"
        }

        if systemVolume <= 0.001 {
            return "speaker.slash.fill"
        }

        if systemVolume < 0.34 {
            return "speaker.wave.1.fill"
        }

        if systemVolume < 0.67 {
            return "speaker.wave.2.fill"
        }

        return "speaker.wave.3.fill"
    }

    func updateBatteryByDeviceUID(_ batteryByDeviceUID: [String: AudioDeviceBattery]) {
        guard self.batteryByDeviceUID != batteryByDeviceUID else {
            return
        }

        self.batteryByDeviceUID = batteryByDeviceUID
    }

    func updateAccessoryControlsByDeviceUID(
        _ accessoryControlsByDeviceUID: [String: AudioAccessoryControlState]
    ) {
        guard self.accessoryControlsByDeviceUID != accessoryControlsByDeviceUID else {
            return
        }

        self.accessoryControlsByDeviceUID = accessoryControlsByDeviceUID
    }
}

@MainActor
@Observable
final class InputAudioState {
    private(set) var topology = AudioDeviceTopology()
    var devices: [AudioDevice] = [] {
        didSet {
            if !topology.updateLevels(from: devices) { topology = AudioDeviceTopology(devices) }
        }
    }
    private(set) var supportsInputVolume = false
    var inputVolume: Double? {
        didSet { supportsInputVolume = inputVolume != nil }
    }
    var isInputMuted = false

    var currentDevice: AudioDevice? {
        devices.first(where: \.isCurrent)
    }
}

@MainActor
@Observable
final class OutputAppsState {
    private(set) var apps: [AudioAppState] = []
    var needsSystemAudioPermission = false

    var snapshots: [AudioApp] {
        apps.map(\.snapshot)
    }

    // An icon alone doesn't start a new stabilization cycle. When a change
    // is accepted, icon availability still determines whether a row is reused.
    static func matches(_ current: [some AudioAppValues], _ detected: [AudioApp]) -> Bool {
        current.count == detected.count && current.elementsEqual(detected) { row, app in
            row.hasSameProcess(as: app)
                && AudioVolumeValue.matches(row.volume, app.volume)
                && row.isMuted == app.isMuted
        }
    }

    func replaceApps(with newApps: [AudioApp]) {
        if apps.count == newApps.count, apps.elementsEqual(newApps, by: { $0.hasSameStructure(as: $1) }) {
            for (row, app) in zip(apps, newApps) {
                row.updateControls(volume: app.volume, isMuted: app.isMuted)
            }
            return
        }

        let existingApps = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        apps = newApps.map { app in
            if let existingApp = existingApps[app.id],
               existingApp.hasSameStructure(as: app) {
                existingApp.updateControls(volume: app.volume, isMuted: app.isMuted)
                return existingApp
            }

            return AudioAppState(app: app)
        }
    }

    func removeApps(withIDs ids: Set<String>) {
        guard apps.contains(where: { ids.contains($0.id) }) else { return }
        apps.removeAll { ids.contains($0.id) }
    }
}

@MainActor
@Observable
final class AudioAppBlacklistState {
    private(set) var apps: [AudioAppBlacklistEntry]
    @ObservationIgnored private var appIDs: Set<String>

    init(apps: [AudioAppBlacklistEntry] = []) {
        let sortedApps = Self.sorted(apps)
        self.apps = sortedApps
        appIDs = Set(sortedApps.map(\.id))
    }

    func contains(appID: String) -> Bool {
        appIDs.contains(appID)
    }

    @discardableResult
    func add(_ newApps: [AudioApp]) -> Bool {
        add(entries: newApps.map { app in
            AudioAppBlacklistEntry(
                id: app.id,
                bundleID: app.bundleID,
                name: app.name,
                icon: app.icon
            )
        })
    }

    @discardableResult
    func add(entries newEntries: [AudioAppBlacklistEntry]) -> Bool {
        guard !newEntries.isEmpty else {
            return false
        }

        var appsByID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        var didChange = false
        for entry in newEntries {
            if appsByID[entry.id] != entry {
                appsByID[entry.id] = entry
                didChange = true
            }
        }

        guard didChange else {
            return false
        }

        replaceApps(Array(appsByID.values))
        return true
    }

    @discardableResult
    func remove(appIDs removedAppIDs: Set<String>) -> Bool {
        guard !removedAppIDs.isDisjoint(with: appIDs) else {
            return false
        }

        replaceApps(apps.filter { !removedAppIDs.contains($0.id) })
        return true
    }

    @discardableResult
    func updateMetadata(from detectedApps: [AudioApp]) -> Bool {
        var appsByID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        var didChange = false

        for app in detectedApps where appIDs.contains(app.id) {
            guard let existingEntry = appsByID[app.id] else {
                continue
            }

            let updatedEntry = AudioAppBlacklistEntry(
                id: existingEntry.id,
                bundleID: app.bundleID,
                name: app.name,
                icon: app.icon ?? existingEntry.icon
            )
            if updatedEntry != existingEntry {
                appsByID[app.id] = updatedEntry
                didChange = true
            }
        }

        if didChange {
            replaceApps(Array(appsByID.values))
        }
        return didChange
    }

    private func replaceApps(_ newApps: [AudioAppBlacklistEntry]) {
        let sortedApps = Self.sorted(newApps)
        guard sortedApps != apps else {
            return
        }

        apps = sortedApps
        appIDs = Set(sortedApps.map(\.id))
    }

    private static func sorted(
        _ apps: [AudioAppBlacklistEntry]
    ) -> [AudioAppBlacklistEntry] {
        apps.sorted { lhs, rhs in
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder == .orderedSame {
                return lhs.id < rhs.id
            }
            return nameOrder == .orderedAscending
        }
    }
}

@MainActor
final class AudioModel: NSObject {
    private struct PersistedAudioAppBlacklistEntry: Codable {
        let id: String
        let bundleID: String
        let name: String
    }

    private struct PendingSpatialAudioSelection {
        let mode: SpatialAudioMode
        let deadline: Date
    }

    let equalizerStore = AppEqualizerStore()
    let outputRoutingStore = AppOutputRoutingStore()
    let autoDuckingStore = AutoDuckingStore()
    let panelOrganization = PanelItemOrganizationStore()
    private var focusRecovery = FocusHeadsetRecovery()
    /// Multi-device output volumes. Connected in `init`; independent of per-app volume.
    let routedDeviceVolumes = RoutedDeviceVolumes()
    private var equalizerSampleRate: Double?
    private var lastRoutingValidation = Date.distantPast

    // MARK: Control Center connections

    func updateControlCenterConnectionAccess(_ enabled: Bool) {
        controlCenterConnectionAccess = enabled
    }

    /// Whether clicks on nearby headphones and AirPlay receivers select them in
    /// Control Center. A Studio setting that also needs Accessibility access.
    var connectsThroughControlCenter: Bool {
        controlCenterConnectionAccess
            && defaults.bool(forKey: ControlCenterConnectionPreference.isEnabled)
            && ControlCenterAudioOutputSwitcher.isTrusted
    }

    /// Starts selecting the receiver in Control Center, which also makes it the
    /// system output, or returns nil when the system picker should open instead.
    /// The task's value is false when the picker should open after all.
    func startAirPlayConnectionThroughControlCenter(_ receiver: DiscoveredAirPlayReceiver) -> Task<Bool, Never>? {
        // Either path may connect the receiver under a generic output name.
        airPlayReceiverTap = OutputAudioState.AirPlayReceiverTap(receiverID: receiver.id, date: Date(),
            knownOutputUIDs: Set(outputState.devices.filter { $0.transportType == kAudioDeviceTransportTypeAirPlay }.map(\.uid)))
        guard connectsThroughControlCenter else { return nil }
        return Task { @MainActor [weak self] in
            await self?.connectAirPlayReceiverThroughControlCenter(receiver) ?? false
        }
    }

    private func connectAirPlayReceiverThroughControlCenter(_ receiver: DiscoveredAirPlayReceiver) async -> Bool {
        DiagnosticLog.shared.record("route", "airplay_control_center_requested", fields: [
            "device": DiagnosticLog.shared.anonymous(receiver.id), "name": DiagnosticLog.shared.anonymous(receiver.name),
            "members": String(receiver.memberNames.count)])
        let started = Date()
        let result = await ControlCenterAudioOutputSwitcher.selectOutput(named: receiver.name, route: .airPlay)
        switch result {
        case .success:
            DiagnosticLog.shared.record("route", "airplay_control_center_selected", fields: [
                "milliseconds": String(Int(Date().timeIntervalSince(started) * 1000))])
            refreshOutputState()
            return true
        case let .failure(failure):
            DiagnosticLog.shared.record("route", "airplay_control_center_failed", level: "error", fields: [
                "reason": failure.rawValue])
            return false
        }
    }

    func updateOutputRoutingAccess(_ enabled: Bool) {
        guard outputRoutingStore.hasAccess != enabled else { return }
        outputRoutingStore.updateAccess(enabled)
        scheduleMixerReconcile(requestAuthorizationIfDenied: false)
    }

    func setMultiOutputEnabled(_ enabled: Bool) {
        guard outputRoutingStore.isEnabled != enabled else { return }
        outputRoutingStore.setFeatureEnabled(enabled)
        scheduleMixerReconcile(requestAuthorizationIfDenied: false)
    }

    func followSystemOutput(for app: AudioAppState) {
        outputRoutingStore.followSystem(for: app.bundleID)
        scheduleMixerReconcile(additionalTarget: app.snapshot, requestAuthorizationIfDenied: true)
    }

    func setOutputDestination(_ destination: AppOutputDestination, selected: Bool, for app: AudioAppState) {
        guard outputRoutingStore.isFeatureActive else { return }
        // Recheck a row which may have gone stale while the picker was open.
        guard !selected || outputState.routingDestinations.contains(where: { destination.matches($0) }) else { return }
        DiagnosticLog.shared.record("route", "app_destination_requested", fields: [
            "app": DiagnosticLog.shared.anonymous(app.bundleID), "device": DiagnosticLog.shared.anonymous(destination.uid),
            "selected": String(selected)])
        outputRoutingStore.setSelected(selected, destination: destination, for: app.bundleID)
        scheduleMixerReconcile(additionalTarget: app.snapshot, requestAuthorizationIfDenied: true)
    }

    // The system picker connects the receiver, so its output appears later, if at all.
    func routeAirPlayReceiverOnceConnected(_ receiver: DiscoveredAirPlayReceiver, for app: AudioAppState) {
        guard outputRoutingStore.isFeatureActive else { return }
        DiagnosticLog.shared.record("route", "airplay_receiver_route_pending", fields: [
            "app": DiagnosticLog.shared.anonymous(app.bundleID), "device": DiagnosticLog.shared.anonymous(receiver.id)])
        pendingAirPlayRoute = PendingAirPlayRoute(receiverNames: receiver.listedNames, app: app,
            expiry: Date().addingTimeInterval(120))
    }

    private func applyPendingAirPlayRoute() {
        guard let pending = pendingAirPlayRoute else { return }
        guard pending.expiry > Date() else {
            pendingAirPlayRoute = nil
            return
        }
        // A group may connect under its own name or its members' names.
        guard let destination = pending.receiverNames.lazy
            .compactMap({ self.outputState.routingDestination(forAirPlayReceiverNamed: $0) }).first else { return }
        pendingAirPlayRoute = nil
        setOutputDestination(destination, selected: true, for: pending.app)
    }

    func connectAirPlayReceiver(_ receiver: AudioDevice, for app: AudioAppState) {
        guard outputRoutingStore.isFeatureActive, let sourceID = receiver.dataSourceID,
              outputState.idleAirPlayReceivers.contains(where: { $0.selectionID == receiver.selectionID }) else { return }
        let deviceID = receiver.id
        DiagnosticLog.shared.record("route", "airplay_receiver_connect_requested", fields: [
            "app": DiagnosticLog.shared.anonymous(app.bundleID), "device": DiagnosticLog.shared.anonymous(receiver.uid)])
        Task { @MainActor [weak self] in
            let connected = await Task.detached {
                // Another client may have connected a receiver since the panel refreshed.
                guard AirPlayDataSources.read(deviceID: deviceID).selectedIDs.isEmpty else { return false }
                return AirPlayDataSources.select(sourceID, deviceID: deviceID)
            }.value
            guard let self else { return }
            refreshOutputState()
            guard connected else {
                DiagnosticLog.shared.record("route", "airplay_receiver_connect_failed", fields: [
                    "device": DiagnosticLog.shared.anonymous(receiver.uid)])
                return
            }
            setOutputDestination(AppOutputDestination(uid: receiver.uid, name: receiver.name, dataSourceIDs: [sourceID]),
                selected: true, for: app)
        }
    }

    func retryAppOutputRouting() {
        lastSubmittedMixerSnapshot = nil
        scheduleMixerReconcile(requestAuthorizationIfDenied: true)
    }

    func setEqualizer(_ configuration: EqualizerConfiguration, for app: AudioAppState) {
        guard equalizerStore.isFeatureActive else { return }
        let previous = equalizerStore.configuration(for: app.bundleID)
        equalizerStore.set(configuration, for: app.bundleID)
        let current = equalizerStore.configuration(for: app.bundleID)
        guard current != previous else { return }
        DiagnosticActions.shared.coalesce("audio", "equalizer_requested", target: app.bundleID,
            value: "enabled=\(current.isEnabled);bands=\(current.normalizedGains);tone=\(current.normalizedToneGains ?? [])")
        let changedEnablement = previous.isEnabled != current.isEnabled
        guard changedEnablement
            || (current.isEnabled && (previous.normalizedGains != current.normalizedGains
                || previous.normalizedToneGains != current.normalizedToneGains)) else { return }
        scheduleMixerReconcile(additionalTarget: app.snapshot, requestAuthorizationIfDenied: true,
                               equalizerParametersOnly: !changedEnablement)
    }

    func setCustomEqualizerEnabled(_ enabled: Bool) {
        equalizerStore.setFeatureEnabled(enabled)
        scheduleMixerReconcile(requestAuthorizationIfDenied: enabled)
    }

    func updateEqualizerAccess(_ enabled: Bool) {
        let previouslyActive = equalizerStore.isFeatureActive
        equalizerStore.updateAccess(enabled)
        guard previouslyActive != equalizerStore.isFeatureActive else { return }
        scheduleMixerReconcile(requestAuthorizationIfDenied: false)
    }

    private func observeFocusHeadset(_ activity: AudioProcessActivity) {
        guard autoDuckingStore.isMicrophoneTriggerEnabled,
              let output = currentOutputDevice, let address = output.bluetoothAddress,
              !BluetoothAudioProfile.supported(on: output.id) else {
            focusRecovery = FocusHeadsetRecovery()
            return
        }
        let usingHeadset = !activity.inputAppIDs.isEmpty && inputState.devices.contains { device in
            device.bluetoothAddress == address &&
                (activity.inputDeviceIDs.isEmpty ? device.id == self.currentInputDevice?.id
                                                : activity.inputDeviceIDs.contains(device.id))
        }
        guard focusRecovery.observe(outputUID: output.uid, routeGeneration: outputRouteGeneration,
                                    usingHeadsetMic: usingHeadset, now: ProcessInfo.processInfo.systemUptime),
              !isOutputRouteTransitioning else { return }
        appAudioMixer.invalidateHeadsetOutput(output.uid)
        scheduleMixerReconcile(requestAuthorizationIfDenied: false, validatesRouting: true)
    }

    func updateAutoDuckingAccess(_ enabled: Bool) {
        if !enabled { focusRecovery = FocusHeadsetRecovery() }
        autoDuckingStore.updateAccess(enabled)
    }

    func maximumVolume(for bundleID: String) -> Double {
        maximumAppVolume
    }

    let outputState = OutputAudioState()
    let inputState = InputAudioState()
    let notificationSound = NotificationSoundController()
    let outputAppsState = OutputAppsState()
    let audioAppBlacklistState: AudioAppBlacklistState

    var inputDevicesDidChange: (() -> Void)?
    var inputDeviceUserSelectionDidChange: ((String) -> Void)?

    private let hardware = CoreAudioHardware()
    private let outputVolumeController = OutputVolumeController()
    private var outputVolumeTask: Task<Void, Never>?
    private var pendingOutputVolume: (deviceID: AudioObjectID, uid: String, volume: Double?, muted: Bool?)?
    private var outputVolumeRevision: UInt64 = 0
    private let audioInterfaceWindows = NSHashTable<NSWindow>.weakObjects()
    private var interfaceVisibilityObservers: [NSObjectProtocol] = []
    private var audioInterfaceIsVisible = false
    private var lastAccessoryRefresh: TimeInterval = 0
    private var lastOutputAppsRefresh: TimeInterval = 0
    private var workspaceAppLaunchObserver: NSObjectProtocol?

    private weak var menuBarPanelWindow: NSWindow?
    var menuBarPanelVisibilityDidChange: ((Bool) -> Void)?

    func observeAudioInterfaceWindow(_ window: NSWindow, isMenuBarPanel: Bool = false) {
        if isMenuBarPanel { menuBarPanelWindow = window }
        audioInterfaceWindows.add(window)
        updateAudioInterfaceVisibility()
    }

    private func updateAudioInterfaceVisibility() {
        let isVisible: (NSWindow) -> Bool = {
            $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
        }
        // The control panel can stay visible while the menu bar window closes.
        menuBarPanelVisibilityDidChange?(menuBarPanelWindow.map(isVisible) ?? false)
        let visible = audioInterfaceWindows.allObjects.contains(where: isVisible)
        guard visible != audioInterfaceIsVisible else { return }
        audioInterfaceIsVisible = visible
        if visible {
            notificationSound.refresh()
            lastAccessoryRefresh = 0
            lastOutputAppsRefresh = 0
            scheduleBluetoothBatteryRefresh(for: outputState.devices)
        }
        nearbyAccessoryScanner.setActive(visible)
        airPlayReceiverBrowser.setActive(visible)
    }

    private let appAudioMixer = AppAudioMixer.shared
    private let displayVolumeController = DisplayVolumeController(diagnosticEvent: { event, succeeded, fields in
        DiagnosticCounters.shared.increment("ddc_operations")
        if !succeeded || event == "activation_read" {
            DiagnosticLog.shared.record("ddc", event, level: succeeded ? "info" : "error", fields: fields)
        }
    })
    private let outputRouteProbe = DefaultOutputRouteProbe()
    private let outputDeviceWriter = DefaultOutputDeviceWriter()
    /// Device selection publishes here and never waits on the mixer's verdict.
    private let outputRouteIntents = OutputRouteIntentPublisher()
    private let bluetoothBatteryReader = BluetoothBatteryReader()
    private let nearbyAccessoryScanner = NearbyAudioAccessoryScanner()
    private let airPlayReceiverBrowser = AirPlayReceiverBrowser()
    private var loggedAirPlayReceiverRows = ""
    private struct PendingAirPlayRoute {
        let receiverNames: [String]
        let app: AudioAppState
        let expiry: Date
    }
    private var pendingAirPlayRoute: PendingAirPlayRoute?
    private var airPlayReceiverTap: OutputAudioState.AirPlayReceiverTap?
    private var airPlayOutputLinkIDs: [String: String] = [:]
    // Generic AirPlay output names mapped to the receiver a connection from MacMix revealed.
    private static let airPlayOutputNamesKey = "MacMix.AirPlayOutputReceiverIDs"
    private var nearbyConnectionApp: AudioAppState?
    private var nearbyConnectionRestoreOutput: AudioDevice?
    private var controlCenterConnectionAccess = false
    private let bluetoothAccessoryConnector = BluetoothAccessoryConnector()
    private var nearbyConnectionTimeoutTask: Task<Void, Never>?
    private let audioAccessoryController = AudioAccessoryController()
    private let defaults = UserDefaults.standard
    private var deviceObserver: CoreAudioDeviceObserver?
    private var refreshTimer: Timer?
    private var pendingOutputApps: [AudioApp]?
    private var retainedOutputAppsDuringRoute: [AudioApp] = []
    private var outputAppRouteRecoveryDeadline: Date?
    private var outputRouteRefreshTask: Task<Void, Never>?
    private var deferredRouteRetryTask: Task<Void, Never>?
    private var outputDeviceWriteTimeoutTask: Task<Void, Never>?
    private var displayVolumeActivationTask: Task<Void, Never>?
    private var bluetoothBatteryRefreshTask: Task<Void, Never>?
    private var spatialAudioConfirmationTask: Task<Void, Never>?
    private var bluetoothBatteryRecords: [BluetoothBatteryRecord] = []
    private var pendingSpatialAudioSelections: [String: PendingSpatialAudioSelection] = [:]
    private var lastBluetoothBatteryRefresh: Date?
    private var displayVolumeActivationUID: String?
    private var displayVolumeRouteUID: String?
    private var displayVolumeValue: Double?
    private var displayVolumeLastAudibleValue = 0.15
    private var inputLastAudibleVolume = 0.5
    private var outputRouteGeneration: UInt64 = 0
    private var outputDeviceSelectionGeneration: UInt64 = 0
    private var mixerCommandRevision: UInt64 = 0
    private var spatialAudioSelectionRevision: UInt64 = 0
    private var lastSubmittedMixerSnapshot: AppMixerSnapshot?
    private var isOutputRouteTransitioning = false
    private var isMixerLifecycleBusy = false
    private var mixerLifecycleRevision: UInt64?
    private var needsOutputHardwareRefresh = false
    private var needsInputHardwareRefresh = false
    private var hasPendingOutputRouteTransition = false
    private var pendingOutputRouteUID: String?
    private let outputRouteStableReadIntervalNanoseconds: UInt64 = 80_000_000
    private let outputDeviceWriteTimeoutNanoseconds: UInt64 = 12_000_000_000
    private let outputAppRouteRecoveryDuration: TimeInterval = 4
    private let routingValidationInterval: TimeInterval = 2
    // Just past the mixer's 0.3 s output stability wait.
    private let deferredRouteRetryDelay: TimeInterval = 0.35
    private let bluetoothBatteryRefreshInterval: TimeInterval = 15
    private let requiredOutputRouteStableReads = 3
    private let maximumOutputRouteStableReadAttempts = 10
    private let systemAudioPermissionNeedsAuthorizationKey = "MacMix.SystemAudioPermissionNeedsAuthorization"
    private static let audioAppBlacklistKey = "MacMix.AudioAppBlacklist"

    override init() {
        audioAppBlacklistState = AudioAppBlacklistState(
            apps: Self.restoredAudioAppBlacklistEntries()
        )
        super.init()
        let appAudioMixer = appAudioMixer
        outputRouteIntents.subscribe { intent, release in
            appAudioMixer.outputRouteWillChange(intent, release: release)
        }
        routedDeviceVolumes.connect(.init(
            isFeatureActive: { [weak self] in self?.outputRoutingStore.isFeatureActive == true },
            connectedDevices: { [weak self] in self?.outputState.devices ?? [] },
            currentOutputUID: { [weak self] in self?.currentOutputDevice?.uid },
            setSystemVolume: { [weak self] in self?.setSystemOutputVolume($0) },
            readback: { [weak self] volume, device in
                guard let self else { return }
                setOutputDevicesIfChanged(devicesWithCurrentVolume(volume, in: outputState.devices, deviceUID: device.uid))
            }))
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.willCloseNotification, NSApplication.didHideNotification,
                     NSApplication.didUnhideNotification] {
            interfaceVisibilityObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                // Defer willClose/didHide until the window has finished updating
                // visibility. Keep weak registrations so retained windows can reopen.
                Task { @MainActor [weak self] in self?.updateAudioInterfaceVisibility() }
            })
        }
        workspaceAppLaunchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                CoreAudioHardware.invalidateIgnoredOutputAppIdentities()
                self?.lastOutputAppsRefresh = 0
            }
        }
        restoreCachedSystemAudioPermissionRequirementState()
        autoDuckingStore.activityProvider = { [weak self] in
            guard let self else { return (nil, []) }
            let apps = outputAppsState.apps
            let triggers = autoDuckingStore.isAppTriggerEnabled ? Set(autoDuckingStore.triggerApps.map(\.id)) : []
            let activity = hardware.audioActivity(apps: apps, triggers: triggers,
                                                  monitorInput: autoDuckingStore.isMicrophoneTriggerEnabled)
            if let activity { observeFocusHeadset(activity) }
            // Don't open taps for idle clients merely registered with HAL.
            let playing = apps.compactMap { app in
                !app.isMuted && app.volume > 0 && activity?.outputAppIDs.contains(app.id) == true ? app.id : nil
            }
            return (activity, playing)
        }
        autoDuckingStore.onGainsChange = { [weak self] in
            self?.scheduleMixerReconcile(requestAuthorizationIfDenied: false)
        }
        nearbyAccessoryScanner.onChange = { [weak self] in self?.refreshNearbyAccessories() }
        airPlayReceiverBrowser.onChange = { [weak self] in
            // Receivers can name an AirPlay output that Core Audio leaves generic.
            self?.refreshOutputState()
            self?.refreshDiscoveredAirPlayReceivers()
        }

        let mixer = appAudioMixer
        deviceObserver = CoreAudioDeviceObserver(
            onOutputVolumeChange: { [weak self] in self?.handleOutputVolumeChange() },
            onOutputChange: { [weak self] in
                self?.handleOutputHardwareChange()
            },
            onInputChange: { [weak self] in
                self?.handleInputHardwareChange()
            },
            onOutputAppsChange: { [weak self] in
                self?.handleOutputAppsChange()
            },
            onServiceRestarted: { [weak self] in
                self?.handleAudioServiceRestarted()
            },
            onProcessOutputStateChange: {
                mixer.noteProcessOutputStateChanged()
            }
        )

        deviceObserver?.start()
        refresh()
        refreshTimer = Timer.scheduledTimer(
            timeInterval: 0.5,
            target: self,
            selector: #selector(refreshFromTimer),
            userInfo: nil,
            repeats: true
        )
        refreshTimer?.tolerance = 0.05
    }

    deinit {
        for observer in interfaceVisibilityObservers { NotificationCenter.default.removeObserver(observer) }
        if let workspaceAppLaunchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceAppLaunchObserver)
        }
        outputVolumeTask?.cancel()
        deviceObserver?.stop()
        refreshTimer?.invalidate()
        outputRouteRefreshTask?.cancel()
        outputDeviceWriteTimeoutTask?.cancel()
        displayVolumeActivationTask?.cancel()
        bluetoothBatteryRefreshTask?.cancel()
        spatialAudioConfirmationTask?.cancel()
        nearbyConnectionTimeoutTask?.cancel()
        displayVolumeController.deactivate()
        appAudioMixer.stopAll()
    }

    var currentOutputDevice: AudioDevice? {
        outputState.currentDevice
    }

    var currentInputDevice: AudioDevice? {
        inputState.currentDevice
    }

    func refresh() {
        refreshOutputState()
        refreshInputState()
        refreshOutputApps(stabilize: false)
        refreshOutputAccessoryControls()
    }

    func refreshOutputState() {
        DiagnosticCounters.shared.increment("output_refresh")
        let previousOutputID = currentOutputDevice?.id
        let previousOutputUID = currentOutputDevice?.uid
        let previousDataSourceID = currentOutputDevice?.dataSourceID
        let previousAirPlaySelection = outputState.airPlayDestinations.filter(\.isCurrent).map(\.selectionID).sorted()
        let previousDeviceUIDs = outputState.devices.map(\.uid)
        let previousRoutingSources = outputState.devices.map(\.selectedDataSourceIDs)
        guard let hardwareDevices = hardware.devices(for: .output) else {
            return
        }
        let devices = linkingAirPlayOutputs(hardwareDevices)
        setOutputDevicesIfChanged(devices)
        let airPlayDestinations = hardware.airPlayDestinations(in: devices)
        if outputState.airPlayDestinations != airPlayDestinations {
            outputState.airPlayDestinations = airPlayDestinations
            refreshDiscoveredAirPlayReceivers(destinationsChanged: true)
        }
        outputRoutingStore.bindLegacyAirPlayDestinations(outputState.routingDestinations)
        routedDeviceVolumes.prune(keeping: devices)
        updateBluetoothBatteryMapping(for: devices)
        scheduleBluetoothBatteryRefresh(
            for: devices,
            force: previousDeviceUIDs != devices.map(\.uid)
        )

        if let currentDevice = devices.first(where: \.isCurrent),
           let nativeVolume = currentDevice.volume {
            deactivateDisplayVolumeRoute()
            setSystemOutputVolumeIfChanged(nativeVolume)
            setSystemOutputMutedIfChanged(
                hardware.isMuted(for: currentDevice.id, direction: .output) ?? false
            )
        } else if let currentDevice = devices.first(where: \.isCurrent),
                  displayVolumeRouteUID == currentDevice.uid,
                  let displayVolumeValue {
            setSystemOutputVolumeIfChanged(displayVolumeValue)
        } else {
            setSystemOutputVolumeIfChanged(nil)
            setSystemOutputMutedIfChanged(false)
            if let currentDevice = devices.first(where: \.isCurrent) {
                activateDisplayVolumeRoute(for: currentDevice)
            } else {
                deactivateDisplayVolumeRoute()
            }
        }

        let currentOutputUID = devices.first(where: \.isCurrent)?.uid

        if previousOutputID != devices.first(where: \.isCurrent)?.id
            || previousOutputUID != currentOutputUID
            || previousDataSourceID != devices.first(where: \.isCurrent)?.dataSourceID
            || previousAirPlaySelection != airPlayDestinations.filter(\.isCurrent).map(\.selectionID).sorted() {
            DiagnosticLog.shared.record("route", "default_output_changed", fields: [
                "reason": previousOutputUID != currentOutputUID ? "uid" : "instance_or_source",
                "previousObject": previousOutputID.map(String.init) ?? "none",
                "object": devices.first(where: \.isCurrent).map { String($0.id) } ?? "none"])
            handleOutputRouteChange(to: currentOutputUID)
        }
        if (previousDeviceUIDs != devices.map(\.uid) || previousRoutingSources != devices.map(\.selectedDataSourceIDs)), previousOutputUID == currentOutputUID,
           outputRoutingStore.isFeatureActive, !outputRoutingStore.selections.isEmpty {
            scheduleMixerReconcile(requestAuthorizationIfDenied: false)
        }
        if let device = currentOutputDevice,
           equalizerStore.isFeatureActive,
           !outputAppsState.apps.isEmpty {
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var rate = 0.0
            var size = UInt32(MemoryLayout<Double>.size)
            if AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &rate) == noErr {
                let changed = equalizerSampleRate != nil && equalizerSampleRate != rate
                equalizerSampleRate = rate
                if changed && previousOutputUID == currentOutputUID {
                    lastSubmittedMixerSnapshot = nil
                    scheduleMixerReconcile(requestAuthorizationIfDenied: false)
                }
            }
        } else { equalizerSampleRate = nil }
        closeSceneIfDeviceUnavailable()
    }

    private func activateDisplayVolumeRoute(for device: AudioDevice) {
        guard displayVolumeActivationUID != device.uid else {
            return
        }

        displayVolumeActivationTask?.cancel()
        displayVolumeActivationUID = device.uid
        displayVolumeRouteUID = nil
        displayVolumeValue = nil

        let candidate = DisplayAudioRouteCandidate(
            uid: device.uid,
            name: device.name,
            transportType: device.transportType
        )
        let displays = NSScreen.screens.compactMap { screen -> ExternalDisplayDescriptor? in
            let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")
            guard let screenNumber = screen.deviceDescription[screenNumberKey] as? NSNumber else {
                return nil
            }

            let displayID = CGDirectDisplayID(screenNumber.uint32Value)
            guard CGDisplayIsBuiltin(displayID) == 0 else {
                return nil
            }

            return ExternalDisplayDescriptor(
                id: displayID,
                name: screen.localizedName,
                vendorID: CGDisplayVendorNumber(displayID),
                productID: CGDisplayModelNumber(displayID),
                serialNumber: CGDisplaySerialNumber(displayID)
            )
        }
        let controller = displayVolumeController

        displayVolumeActivationTask = Task { @MainActor [weak self] in
            let snapshot = await controller.activate(candidate: candidate, displays: displays)
            guard !Task.isCancelled,
                  let self,
                  self.currentOutputDevice?.uid == candidate.uid,
                  self.displayVolumeActivationUID == candidate.uid else {
                return
            }

            self.displayVolumeActivationTask = nil
            guard let snapshot else {
                return
            }

            self.displayVolumeRouteUID = snapshot.routeUID
            self.displayVolumeValue = snapshot.volume
            if snapshot.volume > 0.001 {
                self.displayVolumeLastAudibleValue = snapshot.volume
            }
            self.setSystemOutputVolumeIfChanged(snapshot.volume)
            self.setSystemOutputMutedIfChanged(false)
        }
    }

    private func deactivateDisplayVolumeRoute() {
        guard displayVolumeActivationUID != nil || displayVolumeRouteUID != nil else {
            return
        }

        displayVolumeActivationTask?.cancel()
        displayVolumeActivationTask = nil
        displayVolumeActivationUID = nil
        displayVolumeRouteUID = nil
        displayVolumeValue = nil
        displayVolumeController.deactivate()
    }

    func refreshInputState() {
        DiagnosticCounters.shared.increment("input_refresh")
        guard let devices = hardware.devices(for: .input) else {
            return
        }
        setInputDevicesIfChanged(devices)

        let current = devices.first(where: \.isCurrent)
        setInputVolumeIfChanged(current?.volume)
        setInputMutedIfChanged(current.map(inputMuteState) ?? false)
        closeSceneIfDeviceUnavailable()
    }

    func refreshOutputApps(stabilize: Bool = true, reconcilesMixer: Bool = true) {
        DiagnosticCounters.shared.increment("process_refresh")
        lastOutputAppsRefresh = ProcessInfo.processInfo.systemUptime
        guard !isOutputRouteTransitioning else {
            return
        }

        guard let detectedApps = hardware.runningOutputApps(
            storedVolume: { [weak self] bundleID in
                self?.storedAppVolume(for: bundleID) ?? 1
            },
            storedMute: { [weak self] bundleID in
                self?.storedAppMute(for: bundleID) ?? false
            }
        ) else {
            return
        }
        let apps = outputAppsExcludingBlacklistedApps(
            outputAppsPreservingRouteSnapshot(detectedApps)
        )

        guard !OutputAppsState.matches(outputAppsState.apps, apps) else {
            pendingOutputApps = nil
            if reconcilesMixer {
                reconcileOutputApps()
            }
            return
        }

        if stabilize {
            guard let pendingOutputApps,
                  OutputAppsState.matches(pendingOutputApps, apps) else {
                pendingOutputApps = apps
                return
            }
        }

        pendingOutputApps = nil
        outputAppsState.replaceApps(with: apps)
        if reconcilesMixer {
            reconcileOutputApps()
        }
    }

    func addAppToBlacklist(_ app: AudioAppState) {
        addAppsToBlacklist(appIDs: [app.id])
    }

    func addAppsToBlacklist(appIDs: Set<String>) {
        let addedApps = outputAppsState.apps.compactMap { appIDs.contains($0.id) ? $0.snapshot : nil }
        guard audioAppBlacklistState.add(addedApps) else {
            return
        }

        didAddAppsToBlacklist(appIDs: appIDs)
    }

    func addAppsToBlacklist(entries: [AudioAppBlacklistEntry]) {
        let filtered = entries.filter { $0.bundleID != Bundle.main.bundleIdentifier }
        guard audioAppBlacklistState.add(entries: filtered) else {
            return
        }

        didAddAppsToBlacklist(appIDs: Set(filtered.map(\.id)))
    }

    // App ids are bundle ids, so apps chosen on disk match once they play.
    func addApplicationsToBlacklist(at urls: [URL]) {
        let entries = urls.compactMap { url -> AudioAppBlacklistEntry? in
            guard let bundleID = Bundle(url: url)?.bundleIdentifier,
                  bundleID != Bundle.main.bundleIdentifier else {
                return nil
            }
            return AudioAppBlacklistEntry(
                id: bundleID,
                bundleID: bundleID,
                name: FileManager.default.displayName(atPath: url.path),
                icon: NSWorkspace.shared.icon(forFile: url.path)
            )
        }
        addAppsToBlacklist(entries: entries)
    }

    private func didAddAppsToBlacklist(appIDs: Set<String>) {
        panelOrganization.unpinMixApps(appIDs)
        persistAudioAppBlacklist()
        pendingOutputApps?.removeAll { appIDs.contains($0.id) }
        retainedOutputAppsDuringRoute.removeAll { appIDs.contains($0.id) }
        outputAppsState.removeApps(withIDs: appIDs)
        reconcileOutputApps()
        refreshOutputAccessoryControls()
    }

    func removeAppFromBlacklist(_ app: AudioAppBlacklistEntry) {
        removeAppsFromBlacklist(appIDs: [app.id])
    }

    func removeAppsFromBlacklist(appIDs: Set<String>) {
        guard audioAppBlacklistState.remove(appIDs: appIDs) else {
            return
        }

        persistAudioAppBlacklist()
        refreshOutputApps(stabilize: false)
        refreshOutputAccessoryControls()
    }

    func requestSystemAudioPermissionIfNeeded() {
        let appAudioMixer = appAudioMixer
        Task { @MainActor [weak self] in
            let permissionAvailable = await appAudioMixer.requestSystemAudioPermissionIfNeeded()
            self?.handleSystemAudioPermissionRequest(permissionAvailable)
        }
    }

    func requestSystemAudioPermission() {
        let appAudioMixer = appAudioMixer
        Task { @MainActor [weak self] in
            let permissionAvailable = await appAudioMixer.requestSystemAudioPermission()
            self?.handleSystemAudioPermissionRequest(permissionAvailable)
        }
    }

    func openSystemAudioRecordingSettingsForAuthorization() {
        let privacyURLs = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            "x-apple.systempreferences:com.apple.preference.security?Privacy",
        ]

        for privacyURL in privacyURLs {
            guard let url = URL(string: privacyURL),
                  NSWorkspace.shared.open(url) else {
                continue
            }

            return
        }
    }

    @objc private func refreshFromTimer() {
        appAudioMixer.checkLifecycleWatchdog()
        guard !isOutputRouteTransitioning else {
            return
        }
        if isMixerLifecycleBusy {
            // If the mixer lifecycle queue is stalled inside Core Audio, still let a visible
            // panel refresh UI-only state without queueing more commands onto the stalled queue.
            if appAudioMixer.isLifecycleStalled, audioInterfaceIsVisible {
                let now = ProcessInfo.processInfo.systemUptime
                scheduleBluetoothBatteryRefresh(for: outputState.devices)
                if now - lastOutputAppsRefresh >= 2 {
                    refreshOutputApps(stabilize: true, reconcilesMixer: false)
                }
                if now - lastAccessoryRefresh >= 5 {
                    lastAccessoryRefresh = now
                    refreshOutputAccessoryControls()
                }
            }
            return
        }

        appAudioMixer.checkBluetoothProfiles { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleMixerReconcile(requestAuthorizationIfDenied: false, validatesRouting: true)
            }
        }
        if audioInterfaceIsVisible { scheduleBluetoothBatteryRefresh(for: outputState.devices) }
        let now = ProcessInfo.processInfo.systemUptime
        let isRecoveringRoute = outputAppRouteRecoveryDeadline.map { Date() < $0 } ?? false
        if audioInterfaceIsVisible || pendingOutputApps != nil || isRecoveringRoute
            || now - lastOutputAppsRefresh >= 2 {
            refreshOutputApps()
        }
        if autoDuckingStore.isFeatureActive { autoDuckingStore.reevaluate() }
        if audioInterfaceIsVisible || pendingSceneControls != nil || !pendingSpatialAudioSelections.isEmpty
            || now - lastAccessoryRefresh >= 5 {
            lastAccessoryRefresh = now
            refreshOutputAccessoryControls()
        }
        let needsPeriodicValidation = isRecoveringRoute
            || appAudioMixer.hasActiveMixerWork
            || outputRoutingStore.applyFailed
            || hasDesiredAppProcessing
        if needsPeriodicValidation, !isMixerLifecycleBusy, Date().timeIntervalSince(lastRoutingValidation) >= routingValidationInterval {
            lastRoutingValidation = Date()
            scheduleMixerReconcile(requestAuthorizationIfDenied: false, validatesRouting: true)
        }
    }

    /// Whether any current app needs the mixer, by the same test the mixer applies.
    private var hasDesiredAppProcessing: Bool {
        outputAppsState.apps.contains { mixTarget($0).requiresProcessing }
    }

    private func scheduleBluetoothBatteryRefresh(
        for devices: [AudioDevice],
        force: Bool = false
    ) {
        guard CBManager.authorization == .allowedAlways else {
            bluetoothBatteryRefreshTask?.cancel()
            bluetoothBatteryRefreshTask = nil
            bluetoothBatteryRecords = []
            outputState.updateBatteryByDeviceUID([:])
            return
        }

        let targets = devices
            .filter(BluetoothBatteryMatcher.isBatteryCandidate)
            .map {
                BluetoothBatteryTarget(
                    uid: $0.uid,
                    name: $0.name,
                    expectsSplitBattery: AudioDeviceSFSymbols.usesEarbudsPresentation(
                        deviceSymbolName: $0.iconName
                    )
                )
            }
        guard !targets.isEmpty else {
            outputState.updateBatteryByDeviceUID([:])
            return
        }

        let now = Date()
        if !force,
           let lastBluetoothBatteryRefresh,
           now.timeIntervalSince(lastBluetoothBatteryRefresh) < bluetoothBatteryRefreshInterval {
            return
        }

        guard bluetoothBatteryRefreshTask == nil else {
            return
        }

        lastBluetoothBatteryRefresh = now
        let reader = bluetoothBatteryReader
        bluetoothBatteryRefreshTask = Task { @MainActor [weak self] in
            let records = await reader.read(for: targets)
            guard !Task.isCancelled, let self else {
                return
            }

            bluetoothBatteryRefreshTask = nil
            guard let records else {
                return
            }

            // A connected Core Audio Bluetooth route paired with an empty report is
            // usually a transient system_profiler controller read. Preserve the last
            // known values until the route disappears or a valid report arrives.
            if !records.isEmpty {
                bluetoothBatteryRecords = records
            }
            updateBluetoothBatteryMapping(for: outputState.devices)
        }
    }

    private func updateBluetoothBatteryMapping(for devices: [AudioDevice]) {
        outputState.updateBatteryByDeviceUID(
            BluetoothBatteryMatcher.batteryByDeviceUID(
                devices: devices,
                records: bluetoothBatteryRecords
            )
        )
    }

    private func refreshOutputAccessoryControls() {
        var cachedActiveProcessIDs: [pid_t]?
        let activeProcessIDsForCurrentDevice: () -> [pid_t] = {
            if let cachedActiveProcessIDs { return cachedActiveProcessIDs }
            let resolved = self.spatialAudioProcessIDs()
            cachedActiveProcessIDs = resolved
            return resolved
        }
        let currentDeviceUID = outputState.currentDevice?.uid
        pendingSpatialAudioSelections = pendingSpatialAudioSelections.filter {
            $0.key == currentDeviceUID
        }
        var controlsByDeviceUID: [String: AudioAccessoryControlState] = [:]

        for device in outputState.devices {
            guard let controls = audioAccessoryController.state(
                for: device.id,
                activeProcessIDs: device.isCurrent ? activeProcessIDsForCurrentDevice() : []
            ) else {
                continue
            }

            if let pendingSelection = pendingSpatialAudioSelections[device.uid] {
                if controls.spatialAudioMode == pendingSelection.mode
                    || Date() >= pendingSelection.deadline {
                    pendingSpatialAudioSelections.removeValue(forKey: device.uid)
                    controlsByDeviceUID[device.uid] = controls
                } else {
                    controlsByDeviceUID[device.uid] = controls.overridingSpatialAudioMode(
                        pendingSelection.mode
                    )
                }
            } else {
                controlsByDeviceUID[device.uid] = controls
            }
        }

        outputState.updateAccessoryControlsByDeviceUID(controlsByDeviceUID)
        retryPendingSceneControls()
    }

    func setListeningMode(_ mode: ListeningMode, for device: AudioDevice) {
        if pendingSceneControls?.deviceUID == device.uid {
            pendingSceneControls?.listening = nil
        }
        defer { recordSceneEdit { if $0.output?.uid == device.uid { $0.output?.listeningMode = mode.rawValue } } }
        let succeeded = audioAccessoryController.setListeningMode(mode, for: device.id)
        DiagnosticLog.shared.record("accessory", "listening_mode_write", level: succeeded ? "info" : "error", fields: [
            "device": DiagnosticLog.shared.anonymous(device.uid), "requested": String(mode.rawValue), "writeSucceeded": String(succeeded)])
        refreshOutputAccessoryControls()
    }

    func setSpatialAudioMode(_ mode: SpatialAudioMode, for device: AudioDevice) {
        guard device.isCurrent else {
            return
        }
        if pendingSceneControls?.deviceUID == device.uid {
            pendingSceneControls?.spatial = nil
        }

        let processIDs = spatialAudioProcessIDs()
        let didSet = audioAccessoryController.setSpatialAudioMode(
            mode,
            for: device.id,
            processIDs: processIDs
        )
        DiagnosticLog.shared.record("accessory", "spatial_mode_write", level: didSet ? "info" : "error", fields: [
            "device": DiagnosticLog.shared.anonymous(device.uid), "requested": String(mode.rawValue), "writeSucceeded": String(didSet)])
        guard didSet else {
            refreshOutputAccessoryControls()
            return
        }
        recordSceneEdit { if $0.output?.uid == device.uid { $0.output?.spatialAudioMode = mode.rawValue } }

        spatialAudioSelectionRevision &+= 1
        let revision = spatialAudioSelectionRevision
        pendingSpatialAudioSelections[device.uid] = PendingSpatialAudioSelection(
            mode: mode,
            deadline: Date().addingTimeInterval(2.1)
        )
        refreshOutputAccessoryControls()
        scheduleSpatialAudioConfirmation(for: device.uid, revision: revision)
    }

    private func scheduleSpatialAudioConfirmation(for deviceUID: String, revision: UInt64) {
        spatialAudioConfirmationTask?.cancel()
        spatialAudioConfirmationTask = Task { @MainActor [weak self] in
            let delays: [UInt64] = [50, 100, 150, 250, 400, 500, 750]

            for delay in delays {
                try? await Task.sleep(nanoseconds: delay * 1_000_000)
                guard !Task.isCancelled,
                      let self,
                      self.spatialAudioSelectionRevision == revision else {
                    return
                }

                self.refreshOutputAccessoryControls()
                if self.pendingSpatialAudioSelections[deviceUID] == nil {
                    return
                }
            }
        }
    }

    private func spatialAudioProcessIDs() -> [pid_t] {
        outputAppsState.apps.flatMap { app in
            hardware.runningOutputProcessIDs(
                forAudioProcessObjectIDs: app.audioObjectIDs
            )
        }
    }

    func setSystemOutputVolume(_ volume: Double) {
        defer {
            if let value = outputState.systemVolume {
                recordSceneEdit { $0.output?.recordVolume(value, deviceUID: currentOutputDevice?.uid) }
            }
        }
        guard let currentOutputDevice else {
            return
        }

        let clampedVolume = max(0, min(1, volume))
        DiagnosticActions.shared.coalesce("audio", "system_volume_requested", target: currentOutputDevice.uid,
            value: String(format: "%.4f", clampedVolume))
        let shouldMute = clampedVolume == 0
        if displayVolumeRouteUID == currentOutputDevice.uid {
            // Each coalesced DDC volume operation carries its own mute intent.
            displayVolumeController.setVolume(clampedVolume, routeUID: currentOutputDevice.uid)
            displayVolumeValue = clampedVolume
            if clampedVolume > 0 { displayVolumeLastAudibleValue = clampedVolume }
            setSystemOutputVolumeIfChanged(clampedVolume)
            setSystemOutputMutedIfChanged(shouldMute)
            return
        }

        setSystemOutputVolumeIfChanged(clampedVolume)
        setSystemOutputMutedIfChanged(shouldMute)
        setCurrentOutputDeviceVolume(clampedVolume)
        scheduleOutputVolumeUpdate(volume: clampedVolume, muted: shouldMute)
    }

    func toggleSystemOutputMute() {
        defer { recordPanelSceneState() }
        guard let currentOutputDevice else {
            return
        }

        let shouldMute = !outputState.isSystemMuted
        DiagnosticLog.shared.record("audio", "system_mute_requested", fields: [
            "device": DiagnosticLog.shared.anonymous(currentOutputDevice.uid), "muted": String(shouldMute)])
        if displayVolumeRouteUID == currentOutputDevice.uid {
            if !shouldMute,
               (displayVolumeValue ?? 0) <= 0.001 {
                displayVolumeValue = displayVolumeLastAudibleValue
                setSystemOutputVolumeIfChanged(displayVolumeLastAudibleValue)
            } else if shouldMute,
                      let displayVolumeValue,
                      displayVolumeValue > 0.001 {
                displayVolumeLastAudibleValue = displayVolumeValue
            }

            displayVolumeController.setMuted(
                shouldMute,
                audibleVolume: displayVolumeLastAudibleValue,
                routeUID: currentOutputDevice.uid
            )
            setSystemOutputMutedIfChanged(shouldMute)
            return
        }

        setSystemOutputMutedIfChanged(shouldMute)
        scheduleOutputVolumeUpdate(muted: shouldMute)
    }

    func setInputVolume(_ volume: Double) {
        defer {
            if let value = inputState.inputVolume { recordSceneEdit { $0.input?.recordVolume(value, deviceUID: currentInputDevice?.uid) } }
        }
        guard let deviceID = currentInputDevice?.id else {
            return
        }

        let clampedVolume = max(0, min(1, volume))
        guard hardware.setVolume(clampedVolume, for: deviceID, direction: .input) else {
            refreshInputState()
            return
        }

        // Match the output slider: exact zero mutes, any audible edit unmutes.
        let shouldMute = clampedVolume == 0
        if let isMuted = hardware.isMuted(for: deviceID, direction: .input), isMuted != shouldMute {
            hardware.setMuted(shouldMute, for: deviceID, direction: .input)
        }

        let appliedVolume = hardware.volume(for: deviceID, direction: .input) ?? clampedVolume
        if appliedVolume > 0.001 { inputLastAudibleVolume = appliedVolume }
        setInputVolumeIfChanged(appliedVolume)
        setCurrentInputDeviceVolume(appliedVolume)
        if let device = currentInputDevice { setInputMutedIfChanged(inputMuteState(device)) }
    }

    func toggleInputMute() {
        defer { recordPanelSceneState() }
        guard let device = currentInputDevice else {
            return
        }

        let shouldMute = !inputState.isInputMuted
        DiagnosticLog.shared.record("audio", "input_mute_requested", fields: [
            "device": DiagnosticLog.shared.anonymous(device.uid), "muted": String(shouldMute)])
        if hardware.isMuted(for: device.id, direction: .input) != nil {
            hardware.setMuted(shouldMute, for: device.id, direction: .input)
            setInputMutedIfChanged(inputMuteState(device))
            return
        }

        // Devices without a mute control are silenced at exact zero, like DDC displays.
        if shouldMute, let volume = inputState.inputVolume, volume > 0.001 {
            inputLastAudibleVolume = volume
        }
        guard hardware.setVolume(shouldMute ? 0 : inputLastAudibleVolume, for: device.id, direction: .input) else {
            refreshInputState()
            return
        }
        let appliedVolume = hardware.volume(for: device.id, direction: .input)
        setInputVolumeIfChanged(appliedVolume)
        if let appliedVolume { setCurrentInputDeviceVolume(appliedVolume) }
        setInputMutedIfChanged(appliedVolume == 0)
    }

    private func inputMuteState(_ device: AudioDevice) -> Bool {
        hardware.isMuted(for: device.id, direction: .input) ?? (device.volume == 0)
    }

    func selectOutputDevice(_ device: AudioDevice) {
        guard !outputSelectionMatches(device) else {
            return
        }

        DiagnosticLog.shared.record("route", "output_selection_requested", fields: [
            "device": DiagnosticLog.shared.anonymous(device.selectionID)])
        outputDeviceSelectionGeneration &+= 1
        outputRouteGeneration &+= 1
        mixerCommandRevision &+= 1
        let selectionGeneration = outputDeviceSelectionGeneration
        let commandRevision = mixerCommandRevision

        outputRouteRefreshTask?.cancel()
        outputRouteRefreshTask = nil
        outputDeviceWriteTimeoutTask?.cancel()
        outputDeviceWriteTimeoutTask = nil
        pendingOutputApps = nil
        hasPendingOutputRouteTransition = false
        pendingOutputRouteUID = nil
        lastSubmittedMixerSnapshot = nil
        isOutputRouteTransitioning = true
        appAudioMixer.noteLatestCommand(revision: commandRevision)
        beginMixerLifecycle(revision: commandRevision)
        beginOutputAppRouteRecovery()
        let switchTargets = outputAppsPreservingRouteSnapshot(outputAppsState.snapshots)
            .map(mixTarget)
        let intent = OutputRouteIntent(
            revision: commandRevision,
            routeGeneration: outputRouteGeneration,
            deviceUID: device.uid,
            processedAudioObjectIDs: switchTargets
                .filter { $0.requiresProcessing }
                .flatMap(\.audioObjectIDs)
                .sorted()
        )
        // Subscribers (the mixer) mute and retire their graphs on their own. The
        // write waits a bounded time for the old route to be released and then
        // proceeds whatever the mixer reports, so a mixer failure can no longer
        // cancel the switch the user asked for.
        let release = outputRouteIntents.publish(intent)

        Task { @MainActor [weak self] in
            let waitStarted = DispatchTime.now().uptimeNanoseconds
            let releaseState = await release.wait(
                timeoutNanoseconds: OutputSwitchWritePolicy.releaseBudgetNanoseconds
            )
            guard let self,
                  outputDeviceSelectionGeneration == selectionGeneration,
                  mixerCommandRevision == commandRevision else {
                return
            }

            let elapsed = DispatchTime.now().uptimeNanoseconds &- waitStarted
            let grace = OutputSwitchWritePolicy.graceBeforeWrite(
                after: releaseState, elapsedNanoseconds: elapsed
            )
            DiagnosticLog.shared.record(
                "route", "output_release_wait",
                level: releaseState == .released ? "info" : "error",
                fields: [
                    "revision": String(commandRevision),
                    "release": String(describing: releaseState),
                    "waitedMs": String(elapsed / 1_000_000),
                    "graceMs": String(grace / 1_000_000)
                ]
            )
            if grace > 0 {
                try? await Task.sleep(nanoseconds: grace)
                guard outputDeviceSelectionGeneration == selectionGeneration,
                      mixerCommandRevision == commandRevision else {
                    return
                }
            }

            beginOutputDeviceWrite(
                device,
                selectionGeneration: selectionGeneration,
                commandRevision: commandRevision
            )
        }
    }

    private func beginOutputDeviceWrite(
        _ device: AudioDevice,
        selectionGeneration: UInt64,
        commandRevision: UInt64
    ) {
        let writeTimeoutNanoseconds = outputDeviceWriteTimeoutNanoseconds
        outputDeviceWriteTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: writeTimeoutNanoseconds)
            } catch {
                return
            }

            guard let self,
                  outputDeviceSelectionGeneration == selectionGeneration,
                  mixerCommandRevision == commandRevision else {
                return
            }

            DiagnosticLog.shared.record("route", "output_write_timeout", level: "error", fields: [
                "revision": String(commandRevision), "device": DiagnosticLog.shared.anonymous(device.selectionID)])
            outputDeviceWriteTimeoutTask = nil
            outputDeviceSelectionGeneration &+= 1
            let routeGenerationBeforeFinish = outputRouteGeneration
            finishMixerLifecycle(revision: commandRevision)
            if outputRouteGeneration == routeGenerationBeforeFinish {
                refreshOutputState()
            }

            if outputSelectionMatches(device) {
                if outputRouteGeneration == routeGenerationBeforeFinish {
                    handleOutputRouteChange(to: device.uid)
                }
            } else {
                recoverFromOutputDeviceSelectionFailure(revision: commandRevision)
            }
        }

        outputDeviceWriter.select(device.id, dataSourceID: device.dataSourceID) { [weak self] succeeded in
            Task { @MainActor [weak self] in
                guard let self,
                      outputDeviceSelectionGeneration == selectionGeneration,
                      mixerCommandRevision == commandRevision else {
                    return
                }

                outputDeviceWriteTimeoutTask?.cancel()
                outputDeviceWriteTimeoutTask = nil

                // Process the one deferred hardware refresh only after the blocking HAL
                // write completes. Intermediate Bluetooth route notifications must not
                // trigger competing aggregate rebuilds.
                let routeGenerationBeforeFinish = outputRouteGeneration
                finishMixerLifecycle(revision: commandRevision)
                if outputRouteGeneration == routeGenerationBeforeFinish {
                    refreshOutputState()
                }

                DiagnosticLog.shared.record("route", "output_write_result", level: succeeded ? "info" : "error", fields: [
                    "revision": String(commandRevision), "writeSucceeded": String(succeeded),
                    "selectionConfirmed": String(outputSelectionMatches(device)),
                    "device": DiagnosticLog.shared.anonymous(device.selectionID)])
                if (device.dataSourceID == nil || succeeded) && outputSelectionMatches(device) {
                    if let current = currentOutputDevice {
                        let saved = sceneDevicePreset(current, direction: .output)
                        recordSceneEdit { $0.output = saved }
                    }
                    if outputRouteGeneration == routeGenerationBeforeFinish {
                        handleOutputRouteChange(to: device.uid)
                    }
                } else {
                    recoverFromOutputDeviceSelectionFailure(revision: commandRevision)
                }
            }
        }
    }

    private func outputSelectionMatches(_ device: AudioDevice) -> Bool {
        outputState.isSelected(device)
    }

    func selectInputDevice(_ device: AudioDevice) {
        inputDeviceUserSelectionDidChange?(device.uid)
        applyInputDeviceSelection(device)
        if let current = currentInputDevice {
            let saved = sceneDevicePreset(current, direction: .input)
            recordSceneEdit { $0.input = saved }
        }
    }

    func restoreInputDevice(uid: String) {
        guard let device = inputState.devices.first(where: { $0.uid == uid }) else {
            return
        }

        applyInputDeviceSelection(device)
    }

    private func applyInputDeviceSelection(_ device: AudioDevice) {
        guard !device.isCurrent else {
            return
        }

        DiagnosticLog.shared.record("route", "input_selection_requested", fields: [
            "device": DiagnosticLog.shared.anonymous(device.uid)])
        hardware.setDefaultDevice(device.id, direction: .input)
        refreshInputState()
        DiagnosticLog.shared.record("route", "input_selection_result", fields: [
            "confirmed": String(currentInputDevice?.uid == device.uid)])
    }

    func setAppVolume(_ volume: Double, for app: AudioAppState) {
        let clampedVolume = max(0, min(maximumVolume(for: app.bundleID), volume))
        DiagnosticActions.shared.coalesce("audio", "app_volume_requested", target: app.bundleID,
            value: String(format: "%.4f", clampedVolume))
        defer {
            recordSceneEdit { scene in
                scene.recordApp(AudioSceneApp(id: app.bundleID, name: app.name,
                    volume: clampedVolume, isMuted: false))
            }
        }
        defaults.set(clampedVolume, forKey: defaultsKey(for: app.bundleID))

        if let currentApp = outputAppsState.apps.first(where: { $0.id == app.id }) {
            let shouldUnmute = currentApp.isMuted
            guard !nearlyEqual(currentApp.volume, clampedVolume) || shouldUnmute else {
                return
            }

            currentApp.updateControls(volume: clampedVolume, isMuted: false)
            if shouldUnmute {
                defaults.set(false, forKey: muteDefaultsKey(for: app.bundleID))
            }
            scheduleMixerReconcile(requestAuthorizationIfDenied: true)
        } else {
            var updatedApp = app.snapshot
            updatedApp.volume = clampedVolume
            updatedApp.isMuted = false
            defaults.set(false, forKey: muteDefaultsKey(for: app.bundleID))
            scheduleMixerReconcile(
                additionalTarget: updatedApp,
                requestAuthorizationIfDenied: true
            )
        }
    }

    // Route switching is asynchronous. Wait for the requested route before writing
    // its volume or reconciling apps, so a scene never changes the previous device.
    private(set) var isApplyingScene = false
    let sceneStore = AudioSceneStore()
    let sceneShortcuts = SceneShortcutController()
    var activeSceneID: UUID? { sceneStore.appliedID }
    private let sceneNotice = SceneActivationNoticeController()
    var sceneDidSwitch: ((ScenePanelFeedback) -> Void)?
    private var sceneActivationTask: Task<Void, Never>?
    private var sceneAccessEnabled = false
    private var hasScheduledStartupScene = false
    private var startupSceneTask: Task<Void, Never>?
    private static let sceneControlLog = Logger(subsystem: "jazmin.MacMix", category: "SceneListeningMode")
    private struct PendingSceneControls {
        let sceneID: UUID
        let deviceUID: String
        var listening: ListeningMode?
        var spatial: SpatialAudioMode?
        var lastAttempt = Date.distantPast
        var hasWrittenListening = false
        var listeningConfirmedSince: Date?
        var listeningResynchronizationMode: ListeningMode?
    }
    private var pendingSceneControls: PendingSceneControls?

    private func retryPendingSceneControls() {
        if let pending = pendingSceneControls,
           pending.sceneID != activeSceneID || pending.deviceUID != currentOutputDevice?.uid {
            pendingSceneControls = nil
        }
        guard !isApplyingScene, sceneActivationTask == nil,
              var pending = pendingSceneControls,
              pending.sceneID == activeSceneID,
              let device = currentOutputDevice, device.uid == pending.deviceUID,
              Date().timeIntervalSince(pending.lastAttempt) >= 0.5 else { return }
        let processIDs = spatialAudioProcessIDs()
        guard let state = audioAccessoryController.state(for: device.id, activeProcessIDs: processIDs) else { return }
        pending.lastAttempt = Date()
        if let mode = pending.listening {
            if let intermediate = pending.listeningResynchronizationMode,
               state.supportedListeningModes.contains(mode),
               state.supportedListeningModes.contains(intermediate) {
                pending.listeningResynchronizationMode = nil
                _ = audioAccessoryController.setListeningMode(intermediate, for: device.id)
                pending.hasWrittenListening = false
                pending.listeningConfirmedSince = nil
                pendingSceneControls = pending
                Self.sceneControlLog.info("Startup listening resync: target=\(mode.rawValue), intermediate=\(intermediate.rawValue)")
                return
            }
            if pending.hasWrittenListening, state.listeningMode == mode {
                if let since = pending.listeningConfirmedSince, Date().timeIntervalSince(since) >= 2 {
                    pending.listening = nil
                    Self.sceneControlLog.info("Scene listening mode confirmed: \(mode.rawValue)")
                } else if pending.listeningConfirmedSince == nil {
                    pending.listeningConfirmedSince = Date()
                }
            } else if state.supportedListeningModes.contains(mode) {
                pending.listeningConfirmedSince = nil
                let didSet = audioAccessoryController.setListeningMode(mode, for: device.id)
                pending.hasWrittenListening = didSet
                Self.sceneControlLog.info("Scene listening mode write: target=\(mode.rawValue), before=\(state.listeningMode?.rawValue ?? 0), verified=\(didSet)")
            }
        }
        if let mode = pending.spatial, state.canSetSpatialAudio {
            if state.spatialAudioMode == mode {
                pending.spatial = nil
            } else {
                _ = audioAccessoryController.setSpatialAudioMode(mode, for: device.id, processIDs: processIDs)
            }
        }
        pendingSceneControls = pending.listening == nil && pending.spatial == nil ? nil : pending
    }

    func updateSceneAccess(_ enabled: Bool) {
        guard sceneAccessEnabled != enabled else { return }
        sceneAccessEnabled = enabled
        sceneShortcuts.onDigit = { [weak self] digit in
            guard let self, self.sceneAccessEnabled else { return }
            if digit == 0 {
                self.selectScene(nil)
            } else if self.sceneStore.presets.indices.contains(digit - 1) {
                self.selectScene(self.sceneStore.presets[digit - 1].id)
            }
        }
        sceneShortcuts.configure(SceneShortcutModifiers(rawValue: sceneStore.shortcutModifiers) ?? .controlOption,
                                 enabled: enabled)
        if enabled {
            if !hasScheduledStartupScene {
                hasScheduledStartupScene = true
                let savedSelection = sceneStore.selection
                startupSceneTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(3)) }
                    catch { return }
                    guard let self, !Task.isCancelled, sceneAccessEnabled,
                          sceneStore.selection == savedSelection else { return }
                    startupSceneTask = nil
                    Self.sceneControlLog.info("Restoring startup scene after delay")
                    selectScene(savedSelection, resynchronizesListeningMode: true)
                }
            } else {
                selectScene(sceneStore.selection)
            }
        } else {
            selectScene(nil)
        }
    }

    func changeSceneShortcut(_ modifiers: SceneShortcutModifiers) {
        if sceneShortcuts.configure(modifiers, enabled: sceneAccessEnabled) {
            sceneStore.shortcutModifiers = modifiers.rawValue
        }
    }

    func toggleScene(_ id: UUID) {
        guard sceneStore.presets.contains(where: { $0.id == id }) else { return }
        selectScene(sceneStore.toggledSelection(for: id))
    }

    func deleteScene(_ id: UUID) {
        let shouldRestore = sceneStore.selection == id || activeSceneID == id
        sceneStore.delete(id)
        if shouldRestore { selectScene(nil) }
    }

    func selectScene(_ id: UUID?, resynchronizesListeningMode: Bool = false) {
        guard id == nil || sceneAccessEnabled else { return }
        let diagnosticOperation = UUID().uuidString
        let diagnosticStart = DispatchTime.now().uptimeNanoseconds
        DiagnosticLog.shared.record("scene", "selection_requested", fields: [
            "operation": diagnosticOperation, "scene": id.map { DiagnosticLog.shared.anonymous($0.uuidString) } ?? "off"])
        startupSceneTask?.cancel()
        startupSceneTask = nil
        pendingSceneControls = nil
        sceneNotice.dismiss()
        sceneStore.selection = id
        // Retain the last successful scene until the new route is fully applied.
        let previous = sceneActivationTask
        previous?.cancel()
        sceneActivationTask = Task { @MainActor [weak self] in
            var diagnosticResult = "cancelled"
            defer {
                DiagnosticLog.shared.record("scene", "selection_finished", fields: [
                    "operation": diagnosticOperation, "result": diagnosticResult,
                    "durationMs": String((DispatchTime.now().uptimeNanoseconds - diagnosticStart) / 1_000_000)])
            }
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            let previousID = activeSceneID
            let previousPreset = sceneStore.presets.first { $0.id == previousID }
            let result: AudioSceneApplicationResult
            var requestedControls: PendingSceneControls?
            var needsRollback = previous != nil
            // Read the latest preset after the previous route write settles.
            if let id, let scene = sceneStore.presets.first(where: { $0.id == id }) {
                let missingNames = scene.unavailableDeviceNames(
                    outputUIDs: Set(outputState.devices.map(\.uid)), inputUIDs: Set(inputState.devices.map(\.uid)))
                if missingNames.isEmpty {
                    if let output = scene.output {
                        requestedControls = PendingSceneControls(sceneID: id, deviceUID: output.uid,
                            listening: output.listeningMode.flatMap(ListeningMode.init(rawValue:)),
                            spatial: output.spatialAudioMode.flatMap(SpatialAudioMode.init(rawValue:)))
                    }
                    captureSceneBaselineIfNeeded()
                    needsRollback = true
                    result = await applyScene(scene, capturesStartupListeningMode: resynchronizesListeningMode)
                    if resynchronizesListeningMode,
                       startupListeningModeBeforeWrite != requestedControls?.listening {
                        requestedControls?.listeningResynchronizationMode = startupListeningModeBeforeWrite
                    }
                } else {
                    result = .unavailableDevices(missingNames)
                }
            } else {
                needsRollback = true
                result = await restoreSceneBaseline()
            }
            guard !Task.isCancelled, sceneStore.selection == id else { return }
            switch result {
            case .applied: diagnosticResult = "applied"
            case .unavailableDevices: diagnosticResult = "unavailable_devices"
            case .failed: diagnosticResult = "failed"
            }
            if result.succeeded {
                sceneStore.appliedID = id
                if sceneStore.launchesMixedApps, let id,
                   let scene = sceneStore.presets.first(where: { $0.id == id }) {
                    launchMissingSceneApps(scene)
                }
                pendingSceneControls = requestedControls
                if id != previousID, let preset = sceneStore.presets.first(where: { $0.id == id }) ?? previousPreset {
                    let index = sceneStore.presets.firstIndex(where: { $0.id == preset.id }) ?? 0
                    sceneDidSwitch?(ScenePanelFeedback(name: preset.displayName(at: index), symbol: preset.symbol,
                                                      color: preset.color, isEnabled: id != nil))
                }
            } else {
                // Missing devices are rejected before writes. Other failures may
                // have changed a route, so restore the last successful selection.
                if needsRollback {
                    DiagnosticLog.shared.record("scene", "rollback_started", fields: ["operation": diagnosticOperation])
                    if let previousID, let previousScene = sceneStore.presets.first(where: { $0.id == previousID }) {
                        _ = await applyScene(previousScene)
                    } else {
                        _ = await restoreSceneBaseline()
                    }
                }
                guard !Task.isCancelled, sceneStore.selection == id else { return }
                if let previousID, !sceneStore.presets.contains(where: { $0.id == previousID }) {
                    sceneStore.appliedID = nil
                }
                sceneStore.selection = activeSceneID
            }
            if result != .applied { sceneNotice.present(message: result.message) }
            sceneActivationTask = nil
            refreshOutputAccessoryControls()
        }
    }
    private var isUpdatingSceneAudio = false
    private var launchingSceneAppIDs: Set<String> = []

    private func launchMissingSceneApps(_ scene: AudioScenePreset) {
        for app in scene.apps {
            guard NSRunningApplication.runningApplications(withBundleIdentifier: app.id).isEmpty,
                  !launchingSceneAppIDs.contains(app.id) else { continue }
            let savedURL = app.path.map { URL(fileURLWithPath: $0) }
            let verifiedURL = savedURL.flatMap { Bundle(url: $0)?.bundleIdentifier == app.id ? $0 : nil }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id) ?? verifiedURL else { continue }
            launchingSceneAppIDs.insert(app.id)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.launchingSceneAppIDs.remove(app.id) }
            }
        }
    }

    private func closeSceneIfDeviceUnavailable() {
        guard sceneActivationTask == nil, !isApplyingScene,
              let id = activeSceneID,
              let preset = sceneStore.presets.first(where: { $0.id == id }) else { return }
        let missing = preset.unavailableDeviceNames(
            outputUIDs: Set(outputState.devices.map(\.uid)),
            inputUIDs: Set(inputState.devices.map(\.uid)))
        guard !missing.isEmpty else { return }
        // Preserve the saved device; the system's fallback is not a user edit.
        sceneStore.appliedID = nil
        sceneStore.selection = nil
        sceneActivationTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            _ = await restoreSceneBaseline(keepingCurrentDevices: true)
            guard !Task.isCancelled else { return }
            sceneActivationTask = nil
            sceneNotice.present(message: AudioSceneApplicationResult.unavailableDevices(missing).message
                + "\n" + String(localized: "Scene presets have been turned off."))
        }
    }

    private func recordSceneEdit(_ edit: (inout AudioScenePreset) -> Void) {
        guard sceneActivationTask == nil, !isApplyingScene, !isUpdatingSceneAudio, sceneBaseline != nil,
              let id = activeSceneID, let index = sceneStore.presets.firstIndex(where: { $0.id == id }) else { return }
        var preset = sceneStore.presets[index]
        edit(&preset)
        if preset != sceneStore.presets[index] { sceneStore.updateFromAudio(preset, at: index) }
        sceneAppliedAppIDs.formUnion(preset.apps.map(\.id))
    }

    // Device refreshes must not copy the shared live app mix into a preset.
    // App values are persisted only by explicit app-control edits.
    // Route transitions and scene application are excluded by recordSceneEdit.
    private func recordPanelSceneState() {
        guard !isOutputRouteTransitioning else { return }
        recordSceneEdit { scene in
            if let device = currentOutputDevice,
               scene.output?.uid == device.uid {
                if let volume = outputState.systemVolume { scene.output?.volume = volume }
                scene.output?.isMuted = outputState.isSystemMuted
            }
            if let device = currentInputDevice,
               scene.input?.uid == device.uid {
                if let volume = inputState.inputVolume { scene.input?.volume = volume }
                scene.input?.isMuted = inputState.isInputMuted
            }
        }
    }

    func applySceneEdits(_ scene: AudioScenePreset, previous: AudioScenePreset) -> Bool {
        guard activeSceneID == scene.id, sceneActivationTask == nil, !isApplyingScene, scene.output?.uid == previous.output?.uid,
              scene.input?.uid == previous.input?.uid,
              scene.apps.map(\.id) == previous.apps.map(\.id) else { return false }
        isUpdatingSceneAudio = true
        defer { isUpdatingSceneAudio = false }
        if let output = scene.output, currentOutputDevice?.uid == output.uid {
            if output.volume != previous.output?.volume { setSystemOutputVolume(output.volume) }
            if let muted = output.isMuted, outputState.isSystemMuted != muted {
                toggleSystemOutputMute()
            }
            if output.listeningMode != previous.output?.listeningMode,
               let raw = output.listeningMode, let mode = ListeningMode(rawValue: raw), let device = currentOutputDevice {
                setListeningMode(mode, for: device)
            }
            if output.spatialAudioMode != previous.output?.spatialAudioMode,
               let raw = output.spatialAudioMode, let mode = SpatialAudioMode(rawValue: raw), let device = currentOutputDevice {
                setSpatialAudioMode(mode, for: device)
            }
        }
        if let input = scene.input, currentInputDevice?.uid == input.uid {
            if input.volume != previous.input?.volume { setInputVolume(input.volume) }
            if let muted = input.isMuted, inputState.isInputMuted != muted { toggleInputMute() }
        }
        var mixChanged = false
        for app in scene.apps {
            guard let old = previous.apps.first(where: { $0.id == app.id }),
                  old.volume != app.volume || old.isMuted != app.isMuted else { continue }
            let volume = max(0, min(maximumVolume(for: app.id), app.volume))
            defaults.set(volume, forKey: defaultsKey(for: app.id))
            defaults.set(app.isMuted ?? false, forKey: muteDefaultsKey(for: app.id))
            for current in outputAppsState.apps where current.bundleID == app.id {
                current.updateControls(volume: volume, isMuted: app.isMuted ?? false)
            }
            mixChanged = true
        }
        if mixChanged { scheduleMixerReconcile(requestAuthorizationIfDenied: true) }
        return true
    }
    private struct SceneBaseline {
        let route: AudioScenePreset
        let appPreferences: [String: Any]
        let isMuted: Bool
    }
    private var sceneBaseline: SceneBaseline?
    private var sceneAppliedAppIDs: Set<String> = []

    func captureSceneBaselineIfNeeded() {
        guard sceneBaseline == nil else { return }
        var preferences = defaults.dictionaryRepresentation().filter {
            $0.key.hasPrefix("AppVolume.") || $0.key.hasPrefix("AppMuted.")
        }
        for app in outputAppsState.apps {
            preferences[defaultsKey(for: app.bundleID)] = app.volume
            preferences[muteDefaultsKey(for: app.bundleID)] = app.isMuted
        }
        sceneBaseline = SceneBaseline(
            route: AudioScenePreset(name: "", symbol: "", color: "",
                output: currentOutputDevice.map { sceneDevicePreset($0, direction: .output) },
                input: currentInputDevice.map { sceneDevicePreset($0, direction: .input) }),
            appPreferences: preferences, isMuted: outputState.isSystemMuted)
    }

    func restoreSceneBaseline(keepingCurrentDevices: Bool = false) async -> AudioSceneApplicationResult {
        guard let baseline = sceneBaseline else { return .applied }
        let result: AudioSceneApplicationResult = keepingCurrentDevices ? .applied : await applyScene(baseline.route)
        guard !Task.isCancelled, result.succeeded else { return result }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("AppVolume.") || key.hasPrefix("AppMuted.") {
            defaults.removeObject(forKey: key)
        }
        for (key, value) in baseline.appPreferences {
            if key.hasPrefix("AppVolume."), let volume = value as? Double {
                let bundleID = String(key.dropFirst("AppVolume.".count))
                defaults.set(max(0, min(maximumVolume(for: bundleID), volume)), forKey: key)
            } else { defaults.set(value, forKey: key) }
        }
        for app in outputAppsState.apps {
            app.updateControls(volume: storedAppVolume(for: app.bundleID),
                               isMuted: baseline.appPreferences[muteDefaultsKey(for: app.bundleID)] as? Bool ?? false)
        }
        if !keepingCurrentDevices, currentOutputDevice?.uid == baseline.route.output?.uid,
           outputState.isSystemMuted != baseline.isMuted { toggleSystemOutputMute() }
        scheduleMixerReconcile(requestAuthorizationIfDenied: true)
        sceneBaseline = nil
        sceneAppliedAppIDs.removeAll()
        return result
    }

    func sceneDevicePreset(_ device: AudioDevice, direction: AudioDeviceDirection) -> AudioSceneDevice {
        let controls = direction == .output ? outputState.accessoryControlsByDeviceUID[device.uid] : nil
        let volume = device.isCurrent
            ? (direction == .output ? outputState.systemVolume : inputState.inputVolume)
            : device.volume
        return AudioSceneDevice(uid: device.uid, name: device.name, volume: volume ?? 1,
                                listeningMode: controls?.listeningMode?.rawValue,
                                spatialAudioMode: controls?.spatialAudioMode?.rawValue,
                                iconName: device.iconName,
                                systemIconData: device.systemIcon?.tiffRepresentation,
                                isMuted: device.isCurrent
                                    ? (direction == .output ? outputState.isSystemMuted : inputState.isInputMuted)
                                    : nil)
    }

    private var startupListeningModeBeforeWrite: ListeningMode?

    func applyScene(_ scene: AudioScenePreset, capturesStartupListeningMode: Bool = false) async -> AudioSceneApplicationResult {
        guard !Task.isCancelled, !isApplyingScene else { return .failed }
        isApplyingScene = true
        if capturesStartupListeningMode { startupListeningModeBeforeWrite = nil }
        defer { isApplyingScene = false }
        var unavailable: [String] = []
        // Let an earlier hardware route write settle before selecting from fresh devices.
        for _ in 0..<100 where isOutputRouteTransitioning {
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return .failed }
        }
        guard !Task.isCancelled, !isOutputRouteTransitioning else {
            return .failed
        }
        let missingNames = scene.unavailableDeviceNames(
            outputUIDs: Set(outputState.devices.map(\.uid)), inputUIDs: Set(inputState.devices.map(\.uid)))
        guard missingNames.isEmpty else { return .unavailableDevices(missingNames) }
        if let output = scene.output {
            if let device = outputState.devices.first(where: { $0.uid == output.uid }) {
                if currentOutputDevice?.uid != output.uid { selectOutputDevice(device) }
                for _ in 0..<100 {
                    if !isOutputRouteTransitioning { break }
                    do { try await Task.sleep(for: .milliseconds(100)) }
                    catch { return .failed }
                }
                guard !Task.isCancelled, currentOutputDevice?.uid == output.uid, !isOutputRouteTransitioning else {
                    return .failed
                }
                setSystemOutputVolume(output.volume)
                if let muted = output.isMuted, outputState.isSystemMuted != muted {
                    toggleSystemOutputMute()
                }
                refreshOutputAccessoryControls()
                if let activeDevice = currentOutputDevice,
                   let controls = outputState.accessoryControlsByDeviceUID[output.uid] {
                    if let raw = output.listeningMode, let mode = ListeningMode(rawValue: raw),
                       controls.supportedListeningModes.contains(mode) {
                        if capturesStartupListeningMode {
                            // Capture before the first write: HAL can echo a requested
                            // value even when the headphones have not applied it.
                            startupListeningModeBeforeWrite = controls.listeningMode
                        }
                        if !capturesStartupListeningMode || controls.listeningMode != mode {
                            setListeningMode(mode, for: activeDevice)
                        }
                    }
                    if let raw = output.spatialAudioMode, let mode = SpatialAudioMode(rawValue: raw),
                       controls.supportsSpatialAudio, controls.canSetSpatialAudio {
                        setSpatialAudioMode(mode, for: activeDevice)
                    }
                }
            } else { unavailable.append(output.name) }
        }
        if let input = scene.input {
            if let device = inputState.devices.first(where: { $0.uid == input.uid }) {
                if currentInputDevice?.uid != input.uid { selectInputDevice(device) }
                if currentInputDevice?.uid == input.uid {
                    setInputVolume(input.volume)
                    if let muted = input.isMuted, inputState.isInputMuted != muted { toggleInputMute() }
                } else { unavailable.append(input.name) }
            } else { unavailable.append(input.name) }
        }
        let nextAppIDs = Set(scene.apps.map(\.id))
        if let baseline = sceneBaseline {
            for id in sceneAppliedAppIDs.subtracting(nextAppIDs) {
                let volumeKey = defaultsKey(for: id)
                let muteKey = muteDefaultsKey(for: id)
                if let value = baseline.appPreferences[volumeKey] as? Double {
                    defaults.set(max(0, min(maximumVolume(for: id), value)), forKey: volumeKey)
                }
                else { defaults.removeObject(forKey: volumeKey) }
                if let value = baseline.appPreferences[muteKey] { defaults.set(value, forKey: muteKey) }
                else { defaults.removeObject(forKey: muteKey) }
                for current in outputAppsState.apps where current.bundleID == id {
                    current.updateControls(volume: storedAppVolume(for: id),
                                           isMuted: baseline.appPreferences[muteKey] as? Bool ?? false)
                }
            }
        }
        sceneAppliedAppIDs = nextAppIDs
        for app in scene.apps {
            let volume = max(0, min(maximumVolume(for: app.id), app.volume))
            defaults.set(volume, forKey: defaultsKey(for: app.id))
            defaults.set(app.isMuted ?? false, forKey: muteDefaultsKey(for: app.id))
            for current in outputAppsState.apps where current.bundleID == app.id {
                current.updateControls(volume: volume, isMuted: app.isMuted ?? false)
            }
        }
        scheduleMixerReconcile(requestAuthorizationIfDenied: true)
        return unavailable.isEmpty ? .applied : .unavailableDevices(unavailable)
    }

    func toggleAppMute(_ app: AudioAppState) {
        DiagnosticLog.shared.record("audio", "app_mute_requested", fields: [
            "app": DiagnosticLog.shared.anonymous(app.bundleID), "muted": String(!app.isMuted)])
        let isMuted = !app.isMuted
        recordSceneEdit { scene in
            scene.recordApp(AudioSceneApp(id: app.bundleID, name: app.name,
                volume: app.volume, isMuted: isMuted))
        }
        defaults.set(isMuted, forKey: muteDefaultsKey(for: app.bundleID))

        if let currentApp = outputAppsState.apps.first(where: { $0.id == app.id }) {
            currentApp.updateControls(volume: currentApp.volume, isMuted: isMuted)
            scheduleMixerReconcile(requestAuthorizationIfDenied: true)
        } else {
            var updatedApp = app.snapshot
            updatedApp.isMuted = isMuted
            scheduleMixerReconcile(
                additionalTarget: updatedApp,
                requestAuthorizationIfDenied: true
            )
        }
    }

    func clampAppVolumesToUnity() {
        var didChangeVolume = false

        for app in outputAppsState.apps where app.volume > 1 {
            app.updateControls(volume: 1, isMuted: app.isMuted)
            defaults.set(1, forKey: defaultsKey(for: app.bundleID))
            recordSceneEdit { scene in
                scene.recordApp(AudioSceneApp(id: app.bundleID, name: app.name,
                    volume: 1, isMuted: app.isMuted))
            }
            didChangeVolume = true
        }

        if didChangeVolume {
            scheduleMixerReconcile(requestAuthorizationIfDenied: true)
        }
    }

    private func reconcileOutputApps() {
        scheduleMixerReconcile(requestAuthorizationIfDenied: false)
    }

    private func scheduleMixerReconcile(
        additionalTarget: AudioApp? = nil,
        requestAuthorizationIfDenied: Bool,
        equalizerParametersOnly: Bool = false,
        validatesRouting: Bool = false
    ) {
        guard !isOutputRouteTransitioning else {
            return
        }

        let outputDeviceUID = currentOutputDevice?.uid
        var targets: [AppMixTarget] = []
        if outputDeviceUID != nil {
            targets = outputAppsState.apps.map(mixTarget)
            if let additionalTarget, !targets.contains(where: { $0.id == additionalTarget.id }) {
                targets.append(mixTarget(additionalTarget))
            }
            targets.sort { $0.id < $1.id }
        }
        let snapshot = AppMixerSnapshot(
            routeGeneration: outputRouteGeneration,
            outputDeviceUID: outputDeviceUID,
            targets: targets
        )
        let changesSnapshot = snapshot != lastSubmittedMixerSnapshot
        guard changesSnapshot || validatesRouting else {
            return
        }

        mixerCommandRevision &+= 1
        let command = AppMixerCommand(
            revision: mixerCommandRevision,
            routeGeneration: snapshot.routeGeneration,
            outputDeviceUID: snapshot.outputDeviceUID,
            targets: snapshot.targets,
            equalizerParametersOnly: equalizerParametersOnly
        )
        let requiresPermission = command.targets.contains {
            $0.requiresProcessing
        }
        lastSubmittedMixerSnapshot = snapshot
        if changesSnapshot {
            outputRoutingStore.isApplying = true
            outputRoutingStore.applyFailed = false
        }
        appAudioMixer.noteLatestCommand(revision: command.revision)
        beginMixerLifecycle(revision: command.revision)
        appAudioMixer.submitReconcile(command) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else {
                    return
                }
                finishMixerLifecycle(revision: command.revision)

                guard mixerCommandRevision == command.revision,
                      outputRouteGeneration == command.routeGeneration,
                      !isOutputRouteTransitioning else {
                    return
                }

                if result == .deferred {
                    outputRoutingStore.isApplying = false
                    retrySoonAfterDeferredRouteRecovery()
                    return
                }
                guard result != .superseded else { return }

                if result == .failed, !command.targets.contains(where: { $0.outputDeviceUIDs != nil }) {
                    lastSubmittedMixerSnapshot = nil
                }
                outputRoutingStore.isApplying = false
                outputRoutingStore.applyFailed = result == .failed
                if result == .failed, command.targets.contains(where: { $0.outputDeviceUIDs != nil }) {
                    // A format/device failure is not evidence of denied audio permission.
                    let permitted = await appAudioMixer.hasSystemAudioPermission()
                    guard mixerCommandRevision == command.revision else { return }
                    if !permitted {
                        updateSystemAudioPermissionAfterMixAttempt(false, requiresPermission: true,
                            requestAuthorizationIfDenied: requestAuthorizationIfDenied)
                    }
                    return
                }
                updateSystemAudioPermissionAfterMixAttempt(
                    result == .applied,
                    requiresPermission: requiresPermission,
                    requestAuthorizationIfDenied: requestAuthorizationIfDenied
                )
            }
        }
    }

    private func mixTarget(_ app: some AudioAppValues) -> AppMixTarget {
        var target = AppMixTarget(
            id: app.id,
            audioObjectIDs: app.audioObjectIDs,
            volume: app.isMuted ? 0 : min(maximumVolume(for: app.bundleID), app.volume)
                * autoDuckingStore.gain(for: app.id)
        )
        target.outputDeviceUIDs = outputRoutingStore.resolvedUIDs(for: app.bundleID,
            availableDestinations: outputState.routingDestinations)
        if let selectedUIDs = target.outputDeviceUIDs {
            for device in outputState.routingDevices where selectedUIDs.contains(device.uid) {
                if let sourceIDs = device.selectedDataSourceIDs {
                    target.airPlayRoutes[device.uid] = AirPlayOutputRoute(deviceID: device.id, sourceIDs: sourceIDs)
                }
            }
        }
        if equalizerStore.isFeatureActive {
            let configuration = equalizerStore.configuration(for: app.bundleID)
            // Keep the tap/aggregate ready for apps whose EQ the user has set,
            // even at Flat (Off), so preset changes never rebuild HAL. Untouched
            // apps are not tapped; the mixer releases idle sound-neutral graphs.
            target.keepsEqualizerWarm = equalizerStore.configurations[app.bundleID] != nil
            target.equalizerGains = configuration.isEnabled
                ? configuration.normalizedGains
                : nil
            target.equalizerToneGains = configuration.isEnabled
                ? configuration.normalizedToneGains
                : nil
        }
        return target
    }

    private func updateSystemAudioPermissionAfterMixAttempt(
        _ isMixingAvailable: Bool,
        requiresPermission: Bool,
        requestAuthorizationIfDenied: Bool
    ) {
        guard !isMixingAvailable else {
            setNeedsSystemAudioPermission(false)
            return
        }

        if requiresPermission {
            setNeedsSystemAudioPermission(true)

            if requestAuthorizationIfDenied {
                requestSystemAudioPermission()
            }
        } else {
            setNeedsSystemAudioPermission(false)
        }
    }

    private func handleOutputRouteChange(to outputDeviceUID: String?) {
        beginOutputAppRouteRecovery()
        pendingOutputApps = nil
        hasPendingOutputRouteTransition = false
        pendingOutputRouteUID = nil
        outputRouteGeneration &+= 1
        mixerCommandRevision &+= 1
        let routeGeneration = outputRouteGeneration
        let commandRevision = mixerCommandRevision
        lastSubmittedMixerSnapshot = nil
        appAudioMixer.noteLatestCommand(revision: commandRevision)
        appAudioMixer.submitEarlyRetirement(revision: commandRevision, outputDeviceUID: outputDeviceUID)

        if isOutputRouteTransitioning, outputRouteRefreshTask != nil {
            DiagnosticLog.shared.record("route", "output_route_probe_superseded", fields: [
                "replacementGeneration": String(routeGeneration)])
        }
        outputRouteRefreshTask?.cancel()
        isOutputRouteTransitioning = true
        // The system route changes first. Rebuild private tap aggregates only after the
        // actual default-output UID has remained stable across consecutive HAL reads.
        outputRouteRefreshTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            var lastObservedUID = outputDeviceUID
            var hasObservedUID = false
            var stableReadCount = 0
            var didReachStableRoute = false
            var stableOutputDeviceUID: String?

            for _ in 0..<maximumOutputRouteStableReadAttempts {
                do {
                    try await Task.sleep(nanoseconds: outputRouteStableReadIntervalNanoseconds)
                } catch {
                    return
                }

                guard outputRouteGeneration == routeGeneration else {
                    return
                }

                let observedUID: String?
                switch await outputRouteProbe.read() {
                case let .device(uid):
                    observedUID = uid
                case .noDevice:
                    observedUID = nil
                case .failed:
                    stableReadCount = 0
                    hasObservedUID = false
                    continue
                }
                if hasObservedUID, observedUID == lastObservedUID {
                    stableReadCount += 1
                } else {
                    lastObservedUID = observedUID
                    hasObservedUID = true
                    stableReadCount = 1
                }

                if stableReadCount >= requiredOutputRouteStableReads {
                    stableOutputDeviceUID = observedUID
                    didReachStableRoute = true
                    break
                }
            }

            guard didReachStableRoute,
                  outputRouteGeneration == routeGeneration else {
                if outputRouteGeneration == routeGeneration {
                    isOutputRouteTransitioning = false
                    if isMixerLifecycleBusy {
                        deferOutputRouteTransition(to: outputDeviceUID)
                        return
                    }
                    appAudioMixer.cancelOutputSwitch(revision: commandRevision)
                    scheduleMixerReconcile(requestAuthorizationIfDenied: false)
                }
                return
            }

            guard !isMixerLifecycleBusy else {
                deferOutputRouteTransition(to: stableOutputDeviceUID)
                return
            }

            refreshOutputState()
            guard outputRouteGeneration == routeGeneration else {
                return
            }

            guard currentOutputDevice?.uid == stableOutputDeviceUID else {
                isOutputRouteTransitioning = false
                handleOutputRouteChange(to: currentOutputDevice?.uid)
                return
            }

            var detectedApps: [AudioApp] = []
            if stableOutputDeviceUID != nil {
                guard let runningApps = hardware.runningOutputApps(
                    storedVolume: { [weak self] bundleID in
                        self?.storedAppVolume(for: bundleID) ?? 1
                    },
                    storedMute: { [weak self] bundleID in
                        self?.storedAppMute(for: bundleID) ?? false
                    }
                ) else {
                    isOutputRouteTransitioning = false
                    appAudioMixer.cancelOutputSwitch(revision: commandRevision)
                    scheduleMixerReconcile(requestAuthorizationIfDenied: false)
                    return
                }
                detectedApps = runningApps
            }
            let apps = outputAppsExcludingBlacklistedApps(
                outputAppsPreservingRouteSnapshot(detectedApps)
            )

            pendingOutputApps = nil
            let command = AppMixerCommand(
                revision: commandRevision,
                routeGeneration: routeGeneration,
                outputDeviceUID: stableOutputDeviceUID,
                targets: apps.map(mixTarget).sorted { $0.id < $1.id }
            )
            let requiresPermission = command.targets.contains {
                $0.requiresProcessing
            }
            lastSubmittedMixerSnapshot = command.snapshot
            isOutputRouteTransitioning = false
            beginMixerLifecycle(revision: commandRevision)

            let completion: @Sendable (AppMixerResult) -> Void = { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self else {
                        return
                    }
                    finishMixerLifecycle(revision: commandRevision)

                    guard outputRouteGeneration == routeGeneration,
                          mixerCommandRevision == commandRevision else {
                        return
                    }

                    if result == .deferred {
                        outputRoutingStore.isApplying = false
                        retrySoonAfterDeferredRouteRecovery()
                        return
                    }
                    guard result != .superseded else { return }

                    if result == .failed, !command.targets.contains(where: { $0.outputDeviceUIDs != nil }) {
                        lastSubmittedMixerSnapshot = nil
                    }
                    outputRoutingStore.isApplying = false
                    outputRoutingStore.applyFailed = result == .failed
                    if result == .failed, command.targets.contains(where: { $0.outputDeviceUIDs != nil }) {
                        let permitted = await appAudioMixer.hasSystemAudioPermission()
                        guard mixerCommandRevision == commandRevision else { return }
                        updateSystemAudioPermissionAfterMixAttempt(permitted, requiresPermission: true,
                            requestAuthorizationIfDenied: false)
                        refreshOutputApps(stabilize: true)
                        return
                    }
                    updateSystemAudioPermissionAfterMixAttempt(
                        result == .applied,
                        requiresPermission: requiresPermission,
                        requestAuthorizationIfDenied: false
                    )
                    refreshOutputApps(stabilize: true)
                }
            }

            if stableOutputDeviceUID == nil {
                appAudioMixer.cancelOutputSwitch(revision: commandRevision)
                appAudioMixer.submitReconcile(command, completion: completion)
            } else {
                appAudioMixer.submitTransitionCompletingOutputSwitch(
                    command,
                    completion: completion
                )
            }
        }
    }

    private func scheduleOutputVolumeUpdate(volume: Double? = nil, muted: Bool? = nil) {
        guard let device = currentOutputDevice, displayVolumeRouteUID != device.uid else { return }
        outputVolumeRevision &+= 1
        // A read notification must not replace a pending explicit slider/mute edit.
        if volume != nil || muted != nil || pendingOutputVolume == nil {
            let retainedVolume = pendingOutputVolume?.uid == device.uid ? pendingOutputVolume?.volume : nil
            pendingOutputVolume = (device.id, device.uid, volume ?? retainedVolume, muted)
        }
        guard outputVolumeTask == nil else { return }
        outputVolumeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                // Bound the write rate without delaying the visible slider value.
                do { try await Task.sleep(for: .milliseconds(16)) } catch { break }
                guard let request = pendingOutputVolume else { break }
                pendingOutputVolume = nil
                guard currentOutputDevice?.uid == request.uid,
                      currentOutputDevice?.id == request.deviceID else { continue }
                let revision = outputVolumeRevision
                DiagnosticCounters.shared.increment("volume_write")
                let snapshot = await outputVolumeController.update(
                    deviceID: request.deviceID, volume: request.volume, muted: request.muted
                )
                guard !Task.isCancelled else { break }
                guard currentOutputDevice?.uid == request.uid,
                      currentOutputDevice?.id == request.deviceID,
                      revision == outputVolumeRevision else { continue }
                if let snapshot {
                    setSystemOutputVolumeIfChanged(snapshot.volume)
                    setSystemOutputMutedIfChanged(snapshot.isMuted)
                    if let volume = snapshot.volume { setCurrentOutputDeviceVolume(volume) }
                    DiagnosticActions.shared.coalesce("audio", "system_volume_confirmed", target: request.uid,
                        value: "\(snapshot.volume.map { String(format: "%.4f", $0) } ?? "unknown");muted=\(snapshot.isMuted)")
                } else {
                    DiagnosticLog.shared.record("audio", "system_volume_readback_failed", level: "error")
                    refreshOutputState()
                }
            }
            outputVolumeTask = nil
        }
    }

    private func handleOutputVolumeChange() {
        // The final write's readback already covers notifications from our own edits.
        guard outputVolumeTask == nil else { return }
        guard !isMixerLifecycleBusy, !isOutputRouteTransitioning else {
            needsOutputHardwareRefresh = true
            return
        }
        scheduleOutputVolumeUpdate()
    }

    private func handleOutputHardwareChange() {
        guard !isMixerLifecycleBusy else {
            needsOutputHardwareRefresh = true
            return
        }

        refreshOutputState()
    }

    private func handleInputHardwareChange() {
        guard !isMixerLifecycleBusy else {
            needsInputHardwareRefresh = true
            return
        }

        refreshInputState()
        inputDevicesDidChange?()
    }

    private func handleOutputAppsChange() {
        // A player starting or stopping output gets its graph checked about a
        // second later instead of waiting for the full validation interval.
        lastRoutingValidation = min(lastRoutingValidation, Date().addingTimeInterval(-1))
        guard !isMixerLifecycleBusy, !isOutputRouteTransitioning else {
            return
        }

        // HAL process callbacks represent a real add/start/stop event, so additions can
        // be published and mixed immediately instead of waiting for a second timer poll.
        refreshOutputApps(stabilize: false)
        if autoDuckingStore.isFeatureActive { autoDuckingStore.reevaluate() }
    }

    private func handleAudioServiceRestarted() {
        DiagnosticLog.shared.record("route", "audio_service_restarted", level: "error", fields: [
            "mixerLifecycleBusy": String(isMixerLifecycleBusy),
            "lifecycleStalled": String(appAudioMixer.isLifecycleStalled),
            "routeTransitioning": String(isOutputRouteTransitioning),
        ])
        outputRouteRefreshTask?.cancel()
        outputRouteRefreshTask = nil
        isOutputRouteTransitioning = false
        hasPendingOutputRouteTransition = false
        pendingOutputRouteUID = nil
        mixerLifecycleRevision = nil
        isMixerLifecycleBusy = false
        needsOutputHardwareRefresh = false
        needsInputHardwareRefresh = false
        lastSubmittedMixerSnapshot = nil
        pendingOutputApps = nil
        equalizerSampleRate = nil
        outputRouteGeneration &+= 1
        mixerCommandRevision &+= 1
        appAudioMixer.handleAudioServiceRestarted(revision: mixerCommandRevision)
        refresh()
        scheduleMixerReconcile(requestAuthorizationIfDenied: false)
    }

    private func recoverFromOutputDeviceSelectionFailure(revision: UInt64) {
        DiagnosticLog.shared.record("route", "output_recovery_started", level: "error", fields: ["revision": String(revision)])
        guard mixerCommandRevision == revision else {
            return
        }

        appAudioMixer.cancelOutputSwitch(revision: revision)
        isOutputRouteTransitioning = false
        lastSubmittedMixerSnapshot = nil
        refreshOutputState()
        scheduleMixerReconcile(requestAuthorizationIfDenied: false)
    }

    private func beginMixerLifecycle(revision: UInt64) {
        mixerLifecycleRevision = revision
        isMixerLifecycleBusy = true
    }

    private func finishMixerLifecycle(revision: UInt64) {
        guard mixerLifecycleRevision == revision else {
            return
        }

        mixerLifecycleRevision = nil
        isMixerLifecycleBusy = false

        if hasPendingOutputRouteTransition {
            let outputDeviceUID = pendingOutputRouteUID
            hasPendingOutputRouteTransition = false
            pendingOutputRouteUID = nil
            needsOutputHardwareRefresh = false
            handleOutputRouteChange(to: outputDeviceUID)
            return
        }

        if needsOutputHardwareRefresh {
            needsOutputHardwareRefresh = false
            refreshOutputState()
        }

        if needsInputHardwareRefresh {
            needsInputHardwareRefresh = false
            refreshInputState()
        }
    }

    private func deferOutputRouteTransition(to outputDeviceUID: String?) {
        pendingOutputRouteUID = outputDeviceUID
        hasPendingOutputRouteTransition = true
        needsOutputHardwareRefresh = true
        isOutputRouteTransitioning = false
    }

    private func setOutputDevicesIfChanged(_ devices: [AudioDevice]) {
        guard outputState.devices != devices else {
            return
        }

        let previous = outputState.topology
        outputState.devices = devices
        guard outputState.topology !== previous else { return }
        recordDiagnosticDeviceChanges(from: previous.devices, to: devices, direction: "output")
        selectConnectedNearbyAccessoryIfNeeded(in: devices)
        refreshNearbyAccessories()
        refreshDiscoveredAirPlayReceivers()
        applyPendingAirPlayRoute()
    }

    private func linkingAirPlayOutputs(_ devices: [AudioDevice]) -> [AudioDevice] {
        let learned = defaults.dictionary(forKey: Self.airPlayOutputNamesKey) as? [String: String] ?? [:]
        let links = OutputAudioState.airPlayOutputLinks(devices: devices, receivers: airPlayReceiverBrowser.receivers,
            previous: airPlayOutputLinkIDs, tap: airPlayReceiverTap, learnedNames: learned, now: Date())
        let log = DiagnosticLog.shared
        for (uid, link) in links where airPlayOutputLinkIDs[uid] != link.receiver.id {
            log.record("route", "airplay_output_linked", fields: [
                "device": log.anonymous(uid), "receiver": log.anonymous(link.receiver.id), "source": link.source.rawValue,
                "outputName": log.anonymous(devices.first { $0.uid == uid }?.name ?? "")])
        }
        airPlayOutputLinkIDs = links.mapValues(\.receiver.id)
        if links.values.contains(where: { $0.source == .tap }) { airPlayReceiverTap = nil }
        var updated = learned
        for device in devices {
            guard let link = links[device.uid], link.source == .tap || link.source == .deviceID else { continue }
            updated[device.name] = link.receiver.id
        }
        if updated != learned { defaults.set(updated, forKey: Self.airPlayOutputNamesKey) }
        return OutputAudioState.applying(links, to: devices)
    }

    private func refreshDiscoveredAirPlayReceivers(destinationsChanged: Bool = false) {
        let receivers = outputState.unlistedAirPlayReceivers(airPlayReceiverBrowser.receivers)
        logAirPlayReceiverRows(receivers)
        if outputState.discoveredAirPlayReceivers != receivers {
            outputState.discoveredAirPlayReceivers = receivers
        } else if !destinationsChanged {
            return
        }
        outputState.recordRowOrder()
        syncHiddenOutputMetadata()
    }

    // Rows hide only when a Core Audio output carries a receiver's name, so
    // record the AirPlay output names they were compared with whenever either side changes.
    private func logAirPlayReceiverRows(_ shown: [DiscoveredAirPlayReceiver]) {
        let all = airPlayReceiverBrowser.receivers
        guard !all.isEmpty || !loggedAirPlayReceiverRows.isEmpty else { return }
        let log = DiagnosticLog.shared
        let outputs = (outputState.devices + outputState.airPlayDestinations)
            .filter { $0.transportType == kAudioDeviceTransportTypeAirPlay }
            .map { "\(log.anonymous($0.name))\($0.dataSourceID == nil ? "" : ":source")\($0.isCurrent ? ":current" : "")" }
            .joined(separator: ", ")
        let fields = ["shown": AirPlayReceiverBrowser.summary(shown),
                      "hidden": AirPlayReceiverBrowser.summary(all.filter { !shown.contains($0) }),
                      "airPlayOutputs": outputs]
        let key = fields.sorted { $0.key < $1.key }.map(\.value).joined(separator: "|")
        guard key != loggedAirPlayReceiverRows else { return }
        loggedAirPlayReceiverRows = key
        log.record("route", "airplay_receiver_rows_changed", fields: fields)
    }

    // MARK: Nearby Bluetooth headphones

    // Routes the app to the headphones once connected, leaving the system output alone.
    func connectNearbyAccessory(_ accessory: NearbyAudioAccessory, for app: AudioAppState) {
        guard outputRoutingStore.isFeatureActive, outputState.connectingAccessoryAddress == nil else { return }
        nearbyConnectionApp = app
        connectNearbyAccessory(accessory)
    }

    func connectNearbyAccessory(_ accessory: NearbyAudioAccessory) {
        guard outputState.connectingAccessoryAddress == nil else { return }
        let usesControlCenter = connectsThroughControlCenter
        DiagnosticLog.shared.record("route", "nearby_connect_requested", fields: [
            "device": DiagnosticLog.shared.anonymous(accessory.address),
            "availability": accessory.availability.diagnosticName,
            "method": usesControlCenter ? "control_center" : "bluetooth"])
        let address = NearbyAudioAccessoryMatcher.canonical(accessory.address)
        outputState.connectingAccessoryAddress = address

        guard usesControlCenter else {
            connectNearbyAccessoryOverBluetooth(accessory, address: address)
            return
        }
        // Control Center makes the headphones the system output; an app-only
        // connection puts the previous output back once the app is routed.
        nearbyConnectionRestoreOutput = nearbyConnectionApp == nil ? nil : outputState.currentDevice
        nearbyConnectionTimeoutTask?.cancel()
        nearbyConnectionTimeoutTask = Task { @MainActor [weak self] in
            let started = Date()
            let result = await ControlCenterAudioOutputSwitcher.selectOutput(named: accessory.name, route: .sound)
            // Logged even when the output already arrived and ended the connection.
            switch result {
            case .success:
                DiagnosticLog.shared.record("route", "nearby_control_center_selected", fields: [
                    "milliseconds": String(Int(Date().timeIntervalSince(started) * 1000))])
            case let .failure(failure):
                DiagnosticLog.shared.record("route", "nearby_control_center_failed", level: "error", fields: [
                    "reason": failure.rawValue])
            }
            guard let self, !Task.isCancelled,
                  outputState.connectingAccessoryAddress == address else { return }
            switch result {
            case .success:
                refreshOutputState()
                guard outputState.connectingAccessoryAddress == address else { return }
                // Taking headphones back from another device takes a few seconds.
                waitForNearbyOutput(address: address, timeoutNanoseconds: 15_000_000_000)
            case .failure:
                nearbyConnectionRestoreOutput = nil
                connectNearbyAccessoryOverBluetooth(accessory, address: address)
            }
        }
    }

    private func connectNearbyAccessoryOverBluetooth(_ accessory: NearbyAudioAccessory, address: String) {
        bluetoothAccessoryConnector.connect(address: accessory.address) { [weak self] succeeded in
            guard let self, outputState.connectingAccessoryAddress == address else { return }
            guard succeeded else {
                DiagnosticLog.shared.record("route", "nearby_connect_failed", level: "error")
                finishNearbyConnection()
                return
            }
            // The link is up; wait for Core Audio to publish the output. Headphones
            // that were only taken off publish it when worn again, so allow longer.
            refreshOutputState()
            guard outputState.connectingAccessoryAddress == address else { return }
            waitForNearbyOutput(
                address: address,
                timeoutNanoseconds: accessory.availability == .linkedWithoutOutput
                    ? 30_000_000_000 : 10_000_000_000
            )
        }
    }

    private func waitForNearbyOutput(address: String, timeoutNanoseconds: UInt64) {
        nearbyConnectionTimeoutTask?.cancel()
        nearbyConnectionTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            guard !Task.isCancelled, let self,
                  outputState.connectingAccessoryAddress == address else { return }
            DiagnosticLog.shared.record("route", "nearby_connect_timed_out", level: "error")
            finishNearbyConnection()
        }
    }

    private func selectConnectedNearbyAccessoryIfNeeded(in devices: [AudioDevice]) {
        guard let address = outputState.connectingAccessoryAddress,
              let device = devices.first(where: { $0.bluetoothAddress == address }) else { return }
        let app = nearbyConnectionApp
        let restoreOutput = nearbyConnectionRestoreOutput
        finishNearbyConnection()
        if let app {
            setOutputDestination(AppOutputDestination(uid: device.uid, name: device.name), selected: true, for: app)
            if let restoreOutput, restoreOutput.uid != device.uid,
               let previous = devices.first(where: { $0.uid == restoreOutput.uid }) {
                selectOutputDevice(previous)
            }
        } else {
            selectOutputDevice(device)
        }
    }

    private func finishNearbyConnection() {
        nearbyConnectionTimeoutTask?.cancel()
        nearbyConnectionTimeoutTask = nil
        nearbyConnectionApp = nil
        nearbyConnectionRestoreOutput = nil
        outputState.connectingAccessoryAddress = nil
        refreshNearbyAccessories()
    }

    private func refreshNearbyAccessories() {
        let advertisements = nearbyAccessoryScanner.advertisements
        var accessories: [NearbyAudioAccessory] = []
        if !advertisements.isEmpty {
            let paired = PairedBluetoothAccessories.read()
            accessories = NearbyAudioAccessoryMatcher.nearbyAccessories(
                advertisements: advertisements,
                paired: paired.audio,
                pairedDevices: paired.all,
                localAddressSuffix: PairedBluetoothAccessories.localAddressSuffix,
                connectedOutputAddresses: Set(outputState.devices.compactMap(\.bluetoothAddress))
            )
        }
        if let connecting = outputState.connectingAccessoryAddress,
           !accessories.contains(where: { NearbyAudioAccessoryMatcher.canonical($0.address) == connecting }),
           let previous = outputState.nearbyAccessories.first(where: {
               NearbyAudioAccessoryMatcher.canonical($0.address) == connecting
           }) {
            // Keep the row (and its progress) while the link comes up.
            accessories.append(previous)
        }
        if outputState.nearbyAccessories != accessories {
            DiagnosticLog.shared.record("bluetooth", "nearby_accessories_changed", fields: [
                "advertised": String(advertisements.count),
                "shown": accessories.map { "\(DiagnosticLog.shared.anonymous($0.address))=\($0.availability.diagnosticName)" }
                    .joined(separator: ",")])
            outputState.nearbyAccessories = accessories
        }
        outputState.recordRowOrder()
        syncHiddenOutputMetadata()
    }

    private func syncHiddenOutputMetadata() {
        guard !panelOrganization.hiddenOutputs.isEmpty else { return }
        let snapshots = outputState.panelRows.map(\.hiddenPanelDevice)
        panelOrganization.updateHiddenOutputMetadata(from: snapshots)
    }

    private func setInputDevicesIfChanged(_ devices: [AudioDevice]) {
        guard inputState.devices != devices else {
            return
        }

        let previous = inputState.topology
        inputState.devices = devices
        if inputState.topology !== previous {
            recordDiagnosticDeviceChanges(from: previous.devices, to: devices, direction: "input")
            panelOrganization.updateHiddenInputMetadata(from: devices.map(\.hiddenPanelInputDevice))
        }
    }

    private func setCurrentOutputDeviceVolume(_ volume: Double) {
        let devices = devicesWithCurrentVolume(volume, in: outputState.devices)
        setOutputDevicesIfChanged(devices)
    }

    private func setCurrentInputDeviceVolume(_ volume: Double) {
        let devices = devicesWithCurrentVolume(volume, in: inputState.devices)
        setInputDevicesIfChanged(devices)
    }

    private func devicesWithCurrentVolume(_ volume: Double, in devices: [AudioDevice], deviceUID: String? = nil) -> [AudioDevice] {
        var updatedDevices = devices
        guard let index = devices.firstIndex(where: { device in
            if let deviceUID { return device.uid == deviceUID }
            return device.isCurrent
        }),
              let existingVolume = devices[index].volume,
              !nearlyEqual(existingVolume, volume) else {
            return devices
        }

        let device = devices[index]
        updatedDevices[index] = AudioDevice(
            id: device.id,
            uid: device.uid,
            name: device.name,
            manufacturer: device.manufacturer,
            modelUID: device.modelUID,
            iconName: device.iconName,
            systemIconURL: device.systemIconURL,
            systemIcon: device.systemIcon,
            transportType: device.transportType,
            isCurrent: device.isCurrent,
            volume: volume,
            dataSourceID: device.dataSourceID,
            selectedDataSourceIDs: device.selectedDataSourceIDs
        )

        return updatedDevices
    }

    private func setSystemOutputVolumeIfChanged(_ volume: Double?) {
        guard !optionalVolumesMatch(outputState.systemVolume, volume) else {
            return
        }

        outputState.systemVolume = volume
        recordPanelSceneState()
    }

    private func setSystemOutputMutedIfChanged(_ isMuted: Bool) {
        guard outputState.isSystemMuted != isMuted else {
            return
        }

        outputState.isSystemMuted = isMuted
        recordPanelSceneState()
    }

    private func setInputMutedIfChanged(_ isMuted: Bool) {
        guard inputState.isInputMuted != isMuted else {
            return
        }

        inputState.isInputMuted = isMuted
        recordPanelSceneState()
    }

    private func setInputVolumeIfChanged(_ volume: Double?) {
        guard !optionalVolumesMatch(inputState.inputVolume, volume) else {
            return
        }

        inputState.inputVolume = volume
        recordPanelSceneState()
    }

    private func setNeedsSystemAudioPermission(_ isNeeded: Bool) {
        if outputAppsState.needsSystemAudioPermission != isNeeded {
            DiagnosticLog.shared.record("permission", "audio_authorization_requirement", fields: ["needed": String(isNeeded)])
            outputAppsState.needsSystemAudioPermission = isNeeded
        }

        // Routing validation lands here every 2 s; an unchanged write still posts
        // UserDefaults.didChangeNotification, which rebuilds the App scene.
        if defaults.object(forKey: systemAudioPermissionNeedsAuthorizationKey) as? Bool != isNeeded {
            defaults.set(isNeeded, forKey: systemAudioPermissionNeedsAuthorizationKey)
        }
    }

    private func handleSystemAudioPermissionRequest(_ permissionAvailable: Bool) {
        if permissionAvailable {
            setNeedsSystemAudioPermission(false)
            reconcileOutputApps()
        } else {
            setNeedsSystemAudioPermission(true)
        }
    }

    private func restoreCachedSystemAudioPermissionRequirementState() {
        if defaults.object(forKey: systemAudioPermissionNeedsAuthorizationKey) != nil {
            outputAppsState.needsSystemAudioPermission = defaults.bool(forKey: systemAudioPermissionNeedsAuthorizationKey)
        }
    }

    private var activeOutputMixRequiresSystemAudioPermission: Bool { hasDesiredAppProcessing }

    private func beginOutputAppRouteRecovery() {
        retainedOutputAppsDuringRoute = mergeOutputApps(
            retaining: retainedOutputAppsDuringRoute,
            updatingWith: outputAppsState.snapshots
        )
        outputAppRouteRecoveryDeadline = Date().addingTimeInterval(
            outputAppRouteRecoveryDuration
        )
    }

    // The mixer rebuilds on a new output only after it has stayed stable for a
    // moment, so the first attempt after a switch is usually deferred. Retry as
    // soon as that settles instead of waiting for the next routing validation,
    // which left mixes and EQ off for up to two seconds after headphones returned.
    private func retrySoonAfterDeferredRouteRecovery() {
        guard let outputAppRouteRecoveryDeadline, Date() < outputAppRouteRecoveryDeadline else { return }
        lastRoutingValidation = min(
            lastRoutingValidation,
            Date().addingTimeInterval(deferredRouteRetryDelay - routingValidationInterval)
        )
        // Run that tick as soon as the wait ends rather than on the next 0.5 s
        // timer tick: switched apps stay muted until the rebuild lands.
        deferredRouteRetryTask?.cancel()
        deferredRouteRetryTask = Task { @MainActor [weak self, deferredRouteRetryDelay] in
            try? await Task.sleep(for: .seconds(deferredRouteRetryDelay))
            guard let self, !Task.isCancelled else { return }
            deferredRouteRetryTask = nil
            refreshFromTimer()
        }
    }

    private func outputAppsPreservingRouteSnapshot(_ detectedApps: [AudioApp]) -> [AudioApp] {
        guard let outputAppRouteRecoveryDeadline,
              Date() < outputAppRouteRecoveryDeadline else {
            self.outputAppRouteRecoveryDeadline = nil
            retainedOutputAppsDuringRoute = []
            return detectedApps
        }

        retainedOutputAppsDuringRoute = mergeOutputApps(
            retaining: retainedOutputAppsDuringRoute,
            updatingWith: detectedApps
        )
        return retainedOutputAppsDuringRoute
    }

    private func outputAppsExcludingBlacklistedApps(_ apps: [AudioApp]) -> [AudioApp] {
        guard !audioAppBlacklistState.apps.isEmpty else { return apps }
        if audioAppBlacklistState.updateMetadata(from: apps) {
            persistAudioAppBlacklist()
        }

        return apps.filter {
            !audioAppBlacklistState.contains(appID: $0.id)
        }
    }

    private func mergeOutputApps(
        retaining retainedApps: [AudioApp],
        updatingWith detectedApps: [AudioApp]
    ) -> [AudioApp] {
        var appsByID = Dictionary(uniqueKeysWithValues: retainedApps.map { ($0.id, $0) })
        for app in detectedApps {
            appsByID[app.id] = app
        }

        return appsByID.values.sorted { lhs, rhs in
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder == .orderedSame {
                return lhs.id < rhs.id
            }
            return nameOrder == .orderedAscending
        }
    }

    private func persistAudioAppBlacklist() {
        let persistedApps = audioAppBlacklistState.apps.map { app in
            PersistedAudioAppBlacklistEntry(
                id: app.id,
                bundleID: app.bundleID,
                name: app.name
            )
        }
        guard let data = try? JSONEncoder().encode(persistedApps) else {
            return
        }

        defaults.set(data, forKey: Self.audioAppBlacklistKey)
    }

    private static func restoredAudioAppBlacklistEntries() -> [AudioAppBlacklistEntry] {
        guard let data = UserDefaults.standard.data(forKey: audioAppBlacklistKey),
              let persistedApps = try? JSONDecoder().decode(
                  [PersistedAudioAppBlacklistEntry].self,
                  from: data
              ) else {
            return []
        }

        return persistedApps.map { app in
            let applicationURL = NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: app.bundleID
            )
            let icon = applicationURL.map {
                NSWorkspace.shared.icon(forFile: $0.path)
            }
            return AudioAppBlacklistEntry(
                id: app.id,
                bundleID: app.bundleID,
                name: app.name,
                icon: icon
            )
        }
    }

    private func nearlyEqual(_ lhs: Double, _ rhs: Double) -> Bool {
        AudioVolumeValue.matches(lhs, rhs)
    }

    private func optionalVolumesMatch(_ lhs: Double?, _ rhs: Double?) -> Bool {
        switch (lhs, rhs) {
        case let (.some(lhs), .some(rhs)):
            nearlyEqual(lhs, rhs)
        case (.none, .none):
            true
        default:
            false
        }
    }

    private func storedAppVolume(for bundleID: String) -> Double {
        let key = defaultsKey(for: bundleID)

        if defaults.object(forKey: key) == nil {
            return 1
        }

        return max(0, min(maximumVolume(for: bundleID), defaults.double(forKey: key)))
    }

    private func storedAppMute(for bundleID: String) -> Bool {
        defaults.bool(forKey: muteDefaultsKey(for: bundleID))
    }

    private func defaultsKey(for bundleID: String) -> String {
        "AppVolume.\(bundleID)"
    }

    private func muteDefaultsKey(for bundleID: String) -> String {
        "AppMuted.\(bundleID)"
    }

    private var maximumAppVolume: Double {
        defaults.bool(forKey: MixVolumePreference.enables200PercentVolume) ? 2 : 1
    }

}



extension AudioModel {
    func diagnosticSnapshot() -> [String: String] {
        var state = ["outputDeviceCount": String(outputState.devices.count),
            "inputDeviceCount": String(inputState.devices.count),
            "audioAppCount": String(outputAppsState.apps.count),
            "systemMuted": String(outputState.isSystemMuted),
            "permissionRequired": String(outputAppsState.needsSystemAudioPermission),
            "mixerLifecycleBusy": String(isMixerLifecycleBusy),
            "mixerLifecycleStalled": String(appAudioMixer.isLifecycleStalled),
            "abandonedRetirements": String(appAudioMixer.abandonedRetirementCount),
            "routeTransitioning": String(isOutputRouteTransitioning),
            "routeGeneration": String(outputRouteGeneration),
            "mixerRevision": String(mixerCommandRevision),
            "sceneApplying": String(isApplyingScene),
            "activeScene": activeSceneID.map { DiagnosticLog.shared.anonymous($0.uuidString) } ?? "off"]
        state["systemVolume"] = outputState.systemVolume.map { String(format: "%.4f", $0) } ?? "unknown"
        state["outputDevice"] = currentOutputDevice.map { DiagnosticLog.shared.anonymous($0.selectionID) } ?? "none"
        state["inputDevice"] = currentInputDevice.map { DiagnosticLog.shared.anonymous($0.uid) } ?? "none"
        state["audioInterfaceVisible"] = String(audioInterfaceIsVisible)
        state["systemVolumeControl"] = displayVolumeRouteUID != nil ? "ddc" : currentOutputDevice?.volume != nil ? "core_audio" : "unavailable"
        return state
    }

    func diagnosticConfiguration() -> DiagnosticAudioConfiguration {
        let log = DiagnosticLog.shared
        var result = DiagnosticAudioConfiguration(summary: diagnosticSnapshot())
        for (direction, devices) in [("output", outputState.devices), ("input", inputState.devices)] {
            result.devices += devices.map {
                DiagnosticConfiguredDevice(id: log.anonymous($0.uid), selection: log.anonymous($0.selectionID),
                    direction: direction, current: $0.isCurrent, transport: $0.transportType, volume: $0.volume,
                    selectedSourceCount: $0.selectedDataSourceIDs?.count)
            }
        }
        result.apps = outputAppsState.apps.map { app in
            let target = mixTarget(app)
            var entry = DiagnosticConfiguredApp(id: log.anonymous(app.bundleID), instance: log.anonymous(app.id),
                volume: app.volume, muted: app.isMuted, appliedGain: target.volume,
                maximumVolume: maximumVolume(for: app.bundleID))
            let eq = equalizerStore.configuration(for: app.bundleID)
            entry.equalizerEnabled = eq.isEnabled
            entry.equalizerAvailable = equalizerStore.isFeatureActive
            entry.equalizerApplied = target.equalizerGains != nil
            entry.equalizerGains = eq.normalizedGains
            entry.equalizerToneGains = eq.normalizedToneGains
            entry.usesSimpleEqualizerControls = eq.usesSimpleControls
            entry.routingAvailable = outputRoutingStore.isFeatureActive
            let selected = outputRoutingStore.destinations(for: app.bundleID)
            entry.hasSavedOutputSelection = !selected.isEmpty
            entry.followsSystemOutput = target.outputDeviceUIDs == nil
            entry.selectedDestinations = selected.map { destination in
                DiagnosticConfiguredDestination(device: log.anonymous(destination.uid), selection: log.anonymous(destination.id),
                    available: outputState.routingDestinations.contains { destination.matches($0) },
                    selectedSourceCount: destination.dataSourceIDs?.count)
            }
            entry.resolvedDestinationDevices = target.outputDeviceUIDs.map { $0.map(log.anonymous) }
            return entry
        }
        return result
    }

    func diagnosticIdentificationCandidates() -> [DiagnosticIdentificationCandidate] {
        diagnosticAffectedItems().map(\.candidate)
    }

    /// Same devices and apps as the panel, with the panel's icons, read live.
    func diagnosticAffectedItems() -> [FeedbackAffectedItem] {
        let log = DiagnosticLog.shared
        var seen = Set<String>()
        let catalog = AudioDeviceCatalog.shared
        let devices = (outputState.devices + inputState.devices).filter { seen.insert($0.uid).inserted }
        return devices.map { device in
            let known = catalog.diagnosticModel(forModelUID: device.modelUID)
            return FeedbackAffectedItem(candidate: DiagnosticIdentificationCandidate(id: log.anonymous(device.uid),
                kind: "device", displayName: device.name,
                manufacturer: known?.manufacturer ?? device.manufacturer, model: known?.model),
                icon: .device(symbolName: device.iconName, systemIcon: device.systemIcon, isCurrent: device.isCurrent))
        } + outputAppsState.apps.map {
            FeedbackAffectedItem(candidate: DiagnosticIdentificationCandidate(id: log.anonymous($0.bundleID),
                kind: "application", displayName: $0.name, bundleIdentifier: $0.bundleID),
                icon: .application(image: $0.icon, isMuted: $0.isMuted))
        }
    }

    private func recordDiagnosticDeviceChanges(from old: [AudioDevice], to new: [AudioDevice], direction: String) {
        let oldByUID = Dictionary(old.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        let newUIDs = Set(new.map(\.uid))
        for device in old where !newUIDs.contains(device.uid) {
            DiagnosticLog.shared.record("device", "disconnected", fields: [
                "direction": direction, "device": DiagnosticLog.shared.anonymous(device.uid)])
        }
        for device in new {
            let previous = oldByUID[device.uid]
            guard previous == nil || previous?.isCurrent != device.isCurrent
                || previous?.transportType != device.transportType
                || previous?.selectedDataSourceIDs != device.selectedDataSourceIDs else { continue }
            DiagnosticLog.shared.record("device", previous == nil ? "connected" : "route_state_changed", fields: [
                "direction": direction, "device": DiagnosticLog.shared.anonymous(device.uid),
                "current": String(device.isCurrent), "transport": device.transportType.map(String.init) ?? "unknown",
                "volumeSupported": String(device.volume != nil),
                "selectedSourceCount": device.selectedDataSourceIDs.map { String($0.count) } ?? "not_applicable"])
        }
    }
}
