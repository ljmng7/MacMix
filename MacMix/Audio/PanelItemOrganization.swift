//
//  PanelItemOrganization.swift
//  MacMix
//

import AppKit
import Foundation
import Observation

struct HiddenPanelDevice: Identifiable, Equatable, Codable {
    let id: String
    let name: String
    let iconName: String
}

/// Persists per-section pinned items and hidden output/input devices for the
/// Panel and menu bar panel. Hidden mix apps are stored in `AudioAppBlacklistState`
/// so hiding an app in Mix stays in sync with the Blacklist and stops mixing it
/// while preserving its remembered volume, mute, EQ, and routing settings.
@MainActor
@Observable
final class PanelItemOrganizationStore {
    private enum StorageKey {
        static let pinnedOutputs = "MacMix.Panel.PinnedOutputs"
        static let pinnedMixApps = "MacMix.Panel.PinnedMixApps"
        static let pinnedInputs = "MacMix.Panel.PinnedInputs"
        static let hiddenOutputs = "MacMix.Panel.HiddenOutputs"
        static let hiddenInputs = "MacMix.Panel.HiddenInputs"
    }

    private let defaults: UserDefaults

    private(set) var pinnedOutputKeys: [String]
    private(set) var pinnedMixAppIDs: [String]
    private(set) var pinnedInputKeys: [String]

    private(set) var hiddenOutputs: [HiddenPanelDevice]
    private(set) var hiddenInputs: [HiddenPanelDevice]

    @ObservationIgnored private var pinnedOutputKeySet: Set<String>
    @ObservationIgnored private var pinnedMixAppIDSet: Set<String>
    @ObservationIgnored private var pinnedInputKeySet: Set<String>
    // List consumers read these sets directly. Restoring a device changes
    // visibility without mutating the pinned order or the device topology.
    private var hiddenOutputIDSet: Set<String>
    private var hiddenInputIDSet: Set<String>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let pinnedOutputs = Self.deduplicated(defaults.stringArray(forKey: StorageKey.pinnedOutputs) ?? [])
        let pinnedMix = Self.deduplicated(defaults.stringArray(forKey: StorageKey.pinnedMixApps) ?? [])
        let pinnedInputs = Self.deduplicated(defaults.stringArray(forKey: StorageKey.pinnedInputs) ?? [])

        let hiddenOutputs = Self.sortedDevices(Self.decode([HiddenPanelDevice].self, forKey: StorageKey.hiddenOutputs, in: defaults) ?? [])
        let hiddenInputs = Self.sortedDevices(Self.decode([HiddenPanelDevice].self, forKey: StorageKey.hiddenInputs, in: defaults) ?? [])

        self.pinnedOutputKeys = pinnedOutputs
        self.pinnedMixAppIDs = pinnedMix
        self.pinnedInputKeys = pinnedInputs
        self.hiddenOutputs = hiddenOutputs
        self.hiddenInputs = hiddenInputs

        self.pinnedOutputKeySet = Set(pinnedOutputs)
        self.pinnedMixAppIDSet = Set(pinnedMix)
        self.pinnedInputKeySet = Set(pinnedInputs)
        self.hiddenOutputIDSet = Set(hiddenOutputs.map(\.id))
        self.hiddenInputIDSet = Set(hiddenInputs.map(\.id))
    }

    // MARK: - Queries

    func isOutputPinned(_ key: String) -> Bool { pinnedOutputKeySet.contains(key) }
    func isMixAppPinned(_ appID: String) -> Bool { pinnedMixAppIDSet.contains(appID) }
    func isInputPinned(_ key: String) -> Bool { pinnedInputKeySet.contains(key) }

    func isOutputHidden(_ key: String) -> Bool { hiddenOutputIDSet.contains(key) }
    func isInputHidden(_ key: String) -> Bool { hiddenInputIDSet.contains(key) }

    // MARK: - Pin / Unpin

    func togglePinOutput(_ key: String) {
        togglePin(key, list: &pinnedOutputKeys, set: &pinnedOutputKeySet, storageKey: StorageKey.pinnedOutputs)
    }

    func togglePinMixApp(_ appID: String) {
        togglePin(appID, list: &pinnedMixAppIDs, set: &pinnedMixAppIDSet, storageKey: StorageKey.pinnedMixApps)
    }

    func unpinMixApps(_ appIDs: Set<String>) {
        guard !appIDs.isDisjoint(with: pinnedMixAppIDSet) else { return }
        pinnedMixAppIDSet.subtract(appIDs)
        pinnedMixAppIDs.removeAll { appIDs.contains($0) }
        defaults.set(pinnedMixAppIDs, forKey: StorageKey.pinnedMixApps)
    }

    func togglePinInput(_ key: String) {
        togglePin(key, list: &pinnedInputKeys, set: &pinnedInputKeySet, storageKey: StorageKey.pinnedInputs)
    }

    // MARK: - Hide / Unhide Devices

    func hideOutput(_ entry: HiddenPanelDevice) {
        removePin(entry.id, list: &pinnedOutputKeys, set: &pinnedOutputKeySet, storageKey: StorageKey.pinnedOutputs)
        upsertDevice(entry, list: &hiddenOutputs, set: &hiddenOutputIDSet, storageKey: StorageKey.hiddenOutputs)
    }

    func unhideOutput(id: String) {
        removeDevice(id: id, list: &hiddenOutputs, set: &hiddenOutputIDSet, storageKey: StorageKey.hiddenOutputs)
    }

    func hideInput(_ entry: HiddenPanelDevice) {
        removePin(entry.id, list: &pinnedInputKeys, set: &pinnedInputKeySet, storageKey: StorageKey.pinnedInputs)
        upsertDevice(entry, list: &hiddenInputs, set: &hiddenInputIDSet, storageKey: StorageKey.hiddenInputs)
    }

    func unhideInput(id: String) {
        removeDevice(id: id, list: &hiddenInputs, set: &hiddenInputIDSet, storageKey: StorageKey.hiddenInputs)
    }

    // MARK: - Partitioning & Ordering

    func partitionedOutputs<T>(_ items: [T], key: (T) -> String) -> (pinned: [T], unpinned: [T]) {
        partition(items, key: key, pinnedKeys: pinnedOutputKeys, pinnedSet: pinnedOutputKeySet, hiddenSet: hiddenOutputIDSet)
    }

    func orderedVisibleOutputs<T>(_ items: [T], key: (T) -> String) -> [T] {
        let split = partitionedOutputs(items, key: key)
        return split.pinned + split.unpinned
    }

    func partitionedMixApps<T>(_ items: [T], id: (T) -> String) -> (pinned: [T], unpinned: [T]) {
        partition(items, key: id, pinnedKeys: pinnedMixAppIDs, pinnedSet: pinnedMixAppIDSet, hiddenSet: [])
    }

    func orderedVisibleMixApps<T>(_ items: [T], id: (T) -> String) -> [T] {
        let split = partitionedMixApps(items, id: id)
        return split.pinned + split.unpinned
    }

    func partitionedInputs<T>(_ items: [T], key: (T) -> String) -> (pinned: [T], unpinned: [T]) {
        partition(items, key: key, pinnedKeys: pinnedInputKeys, pinnedSet: pinnedInputKeySet, hiddenSet: hiddenInputIDSet)
    }

    func orderedVisibleInputs<T>(_ items: [T], key: (T) -> String) -> [T] {
        let split = partitionedInputs(items, key: key)
        return split.pinned + split.unpinned
    }

    // MARK: - Metadata Sync

    func updateHiddenOutputMetadata(from snapshots: [HiddenPanelDevice]) {
        updateDeviceMetadata(snapshots, list: &hiddenOutputs, set: hiddenOutputIDSet, storageKey: StorageKey.hiddenOutputs)
    }

    func updateHiddenInputMetadata(from snapshots: [HiddenPanelDevice]) {
        updateDeviceMetadata(snapshots, list: &hiddenInputs, set: hiddenInputIDSet, storageKey: StorageKey.hiddenInputs)
    }

    static func icon(for bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
            NSWorkspace.shared.icon(forFile: $0.path)
        }
    }

    // MARK: - Private

    private func togglePin(
        _ key: String,
        list: inout [String],
        set: inout Set<String>,
        storageKey: String
    ) {
        if set.contains(key) {
            set.remove(key)
            list.removeAll { $0 == key }
        } else {
            set.insert(key)
            list.append(key)
        }
        defaults.set(list, forKey: storageKey)
    }

    private func removePin(
        _ key: String,
        list: inout [String],
        set: inout Set<String>,
        storageKey: String
    ) {
        guard set.remove(key) != nil else { return }
        list.removeAll { $0 == key }
        defaults.set(list, forKey: storageKey)
    }

    private func upsertDevice(
        _ entry: HiddenPanelDevice,
        list: inout [HiddenPanelDevice],
        set: inout Set<String>,
        storageKey: String
    ) {
        var byID = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        guard byID[entry.id] != entry else { return }
        byID[entry.id] = entry
        let sorted = Self.sortedDevices(Array(byID.values))
        list = sorted
        set = Set(sorted.map(\.id))
        encode(sorted, forKey: storageKey)
    }

    private func removeDevice(
        id: String,
        list: inout [HiddenPanelDevice],
        set: inout Set<String>,
        storageKey: String
    ) {
        guard set.contains(id) else { return }
        let updated = list.filter { $0.id != id }
        list = updated
        set.remove(id)
        encode(updated, forKey: storageKey)
    }

    private func updateDeviceMetadata(
        _ snapshots: [HiddenPanelDevice],
        list: inout [HiddenPanelDevice],
        set: Set<String>,
        storageKey: String
    ) {
        guard !set.isEmpty else { return }
        var byID = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        var didChange = false
        for snapshot in snapshots where set.contains(snapshot.id) {
            if let existing = byID[snapshot.id], existing != snapshot {
                byID[snapshot.id] = snapshot
                didChange = true
            }
        }
        guard didChange else { return }
        let sorted = Self.sortedDevices(Array(byID.values))
        list = sorted
        encode(sorted, forKey: storageKey)
    }

    private func partition<T>(
        _ items: [T],
        key: (T) -> String,
        pinnedKeys: [String],
        pinnedSet: Set<String>,
        hiddenSet: Set<String>
    ) -> (pinned: [T], unpinned: [T]) {
        guard !pinnedSet.isEmpty || !hiddenSet.isEmpty else { return ([], items) }
        var pinned: [(index: Int, offset: Int, item: T)] = []
        var unpinned: [T] = []
        let pinOrder: [String: Int] = pinnedSet.isEmpty
            ? [:]
            : Dictionary(pinnedKeys.enumerated().map { ($1, $0) }, uniquingKeysWith: min)

        for (offset, item) in items.enumerated() {
            let itemKey = key(item)
            if hiddenSet.contains(itemKey) { continue }
            if let pinIndex = pinOrder[itemKey] {
                pinned.append((pinIndex, offset, item))
            } else {
                unpinned.append(item)
            }
        }

        if pinned.count > 1 {
            pinned.sort { lhs, rhs in
                lhs.index != rhs.index ? lhs.index < rhs.index : lhs.offset < rhs.offset
            }
        }
        return (pinned.map(\.item), unpinned)
    }

    private func encode<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static func decode<T: Decodable>(_ type: T.Type, forKey key: String, in defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func deduplicated(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }

    private static func sortedDevices(_ entries: [HiddenPanelDevice]) -> [HiddenPanelDevice] {
        entries.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }
}
