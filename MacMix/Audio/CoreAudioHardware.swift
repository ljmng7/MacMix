//
//  CoreAudioHardware.swift
//  MacMix
//
//  Created by Jazmin on 2026/6/29.
//

import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import OSLog

nonisolated enum DefaultAudioDeviceUIDRead: Sendable, Equatable {
    case device(String)
    case noDevice
    case failed
}

struct CoreAudioHardware {
    private struct OutputAppIdentity {
        let ownerPID: pid_t
        let bundleID: String
        let name: String
        let icon: NSImage?
    }
    private enum CachedOutputAppIdentity {
        case app(OutputAppIdentity)
        case ignored(retries: Int)
    }
    private struct CachedDeviceMetadata {
        let transportType: UInt32?
        let manufacturer: String?
        let modelUID: String?
        let deviceUID: String?
        let isHidden: Bool
        let systemIconURL: URL?
        /// Partial metadata (missing manufacturer/modelUID/icon) expires so devices
        /// like Bluetooth headsets that populate late recover on a subsequent refresh.
        let expiresAt: TimeInterval?
    }
    private static let partialDeviceMetadataLifetime: TimeInterval = 5.0
    @MainActor private static let outputAppIdentities = AudioProcessIdentityCache<CachedOutputAppIdentity>()
    @MainActor private static var deviceMetadataCache: [AudioObjectID: CachedDeviceMetadata] = [:]
    @MainActor private static var deviceIconCache: [URL: NSImage] = [:]

    @MainActor static func invalidateOutputAppIdentityCache() {
        outputAppIdentities.removeAll()
    }

    @MainActor static func invalidateDeviceMetadataCache() {
        deviceMetadataCache.removeAll()
        deviceIconCache.removeAll()
    }

    @MainActor static func invalidateIgnoredOutputAppIdentities() {
        outputAppIdentities.removeAll { entry in
            if case .ignored = entry { return true }
            return false
        }
    }

    nonisolated init() {}
    func devices(for direction: AudioDeviceDirection) -> [AudioDevice]? {
        let defaultID = defaultDeviceID(for: direction)
        let displayNames = direction == .output ? NSScreen.screens.compactMap { screen -> String? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) == 0 else { return nil }
            return screen.localizedName
        } : []

        guard let deviceIDs = audioObjectIDs(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDevices
        ) else {
            return nil
        }

        let activeDeviceIDSet = Set(deviceIDs)
        let now = ProcessInfo.processInfo.systemUptime
        Self.deviceMetadataCache = Self.deviceMetadataCache.filter { key, entry in
            activeDeviceIDSet.contains(key) && (entry.expiresAt.map { now < $0 } ?? true)
        }

        return deviceIDs.filter {
            hasStreams(deviceID: $0, direction: direction)
                && canBeDefaultDevice($0, direction: direction)
        }
        .compactMap { deviceID in
            let metadata: CachedDeviceMetadata
            if let cached = Self.deviceMetadataCache[deviceID] {
                metadata = cached
            } else {
                let hidden = isHidden(deviceID)
                let transportType = uint32Property(deviceID, selector: kAudioDevicePropertyTransportType)
                let manufacturer = hidden ? nil : stringProperty(deviceID, selector: kAudioObjectPropertyManufacturer)
                let modelUID = hidden ? nil : stringProperty(deviceID, selector: kAudioDevicePropertyModelUID)
                let deviceUID = hidden ? nil : stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID)
                let systemIconURL = hidden ? nil : urlProperty(deviceID, selector: kAudioDevicePropertyIcon)
                let hasCompleteOptionalFields = hidden
                    || (manufacturer != nil && modelUID != nil && systemIconURL != nil)
                let loaded = CachedDeviceMetadata(
                    transportType: transportType,
                    manufacturer: manufacturer,
                    modelUID: modelUID,
                    deviceUID: deviceUID,
                    isHidden: hidden,
                    systemIconURL: systemIconURL,
                    expiresAt: hasCompleteOptionalFields ? nil : now + Self.partialDeviceMetadataLifetime
                )
                // Only cache when critical identity fields succeeded; transient read failures retry next refresh.
                if hidden || (deviceUID?.isEmpty == false && transportType != nil) {
                    Self.deviceMetadataCache[deviceID] = loaded
                }
                metadata = loaded
            }

            guard !metadata.isHidden else {
                return nil
            }

            let transportType = metadata.transportType
            let airPlaySources = direction == .output && transportType == kAudioDeviceTransportTypeAirPlay
                && AirPlayDataSources.isSupported(deviceID: deviceID)
                ? AirPlayDataSources.read(deviceID: deviceID) : nil
            let name = airPlaySources?.selectedName ?? stringProperty(deviceID, selector: kAudioObjectPropertyName)
                ?? String(localized: "Unknown Device", comment: "Fallback audio device name when Core Audio does not provide one.")
            let identity = AudioDeviceIdentity(
                name: name,
                manufacturer: metadata.manufacturer,
                modelUID: metadata.modelUID,
                deviceUID: metadata.deviceUID,
                transportType: transportType
            )

            guard !identity.isMacMixInternalMixer else {
                return nil
            }

            // A connected receiver's own icon replaces the shared AirPlay icon.
            let receiverSymbol = airPlaySources?.selectedName.flatMap(AirPlayReceiverIcon.symbolName)
            let systemIconURL = receiverSymbol == nil ? metadata.systemIconURL : nil
            let systemIcon: NSImage?
            if let systemIconURL {
                if let cachedIcon = Self.deviceIconCache[systemIconURL] {
                    systemIcon = cachedIcon
                } else if let loadedIcon = NSImage(contentsOf: systemIconURL) {
                    if Self.deviceIconCache.count >= 64 {
                        Self.deviceIconCache.removeAll()
                    }
                    Self.deviceIconCache[systemIconURL] = loadedIcon
                    systemIcon = loadedIcon
                } else {
                    systemIcon = nil
                }
            } else {
                systemIcon = nil
            }

            return AudioDevice(
                id: deviceID,
                uid: identity.deviceUID ?? "\(deviceID)",
                name: name,
                manufacturer: identity.manufacturer,
                modelUID: identity.modelUID,
                iconName: receiverSymbol ?? iconName(for: identity, direction: direction, connectedDisplayNames: displayNames),
                systemIconURL: systemIconURL,
                systemIcon: systemIcon,
                transportType: identity.transportType,
                isCurrent: deviceID == defaultID,
                volume: volume(for: deviceID, direction: direction),
                dataSourceID: airPlaySources?.selectedIDs.count == 1 ? airPlaySources?.selectedIDs.first : nil,
                selectedDataSourceIDs: airPlaySources.map(\.routingSourceIDs)
            )
        }
    }

    func airPlayDestinations(in devices: [AudioDevice]) -> [AudioDevice] {
        devices.filter { $0.transportType == kAudioDeviceTransportTypeAirPlay }.flatMap { device -> [AudioDevice] in
            let snapshot = AirPlayDataSources.read(deviceID: device.id)
            // Keep the HAL fallback row when any active receiver is unknown.
            // An unreadable/empty selection on the default output also needs it.
            guard (!device.isCurrent || !snapshot.selectedIDs.isEmpty),
                  snapshot.selectedIDs.allSatisfy({ selectedID in
                      snapshot.sources.contains { $0.id == selectedID }
                  }) else { return [] }
            return snapshot.sources.map { source in
                let isCurrent = device.isCurrent && snapshot.selectedIDs.contains(source.id)
                let symbol = AirPlayReceiverIcon.symbolName(for: source.name)
                return AudioDevice(id: device.id, uid: device.uid, name: source.name,
                    manufacturer: device.manufacturer, modelUID: device.modelUID,
                    iconName: symbol ?? device.iconName, systemIconURL: symbol == nil ? device.systemIconURL : nil,
                    systemIcon: symbol == nil ? device.systemIcon : nil, transportType: device.transportType,
                    isCurrent: isCurrent, volume: isCurrent ? device.volume : nil,
                    dataSourceID: source.id)
            }
        }
    }

    nonisolated func defaultDeviceID(for direction: AudioDeviceDirection) -> AudioObjectID? {
        var address = propertyAddress(selector: direction.defaultDeviceSelector)
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID
        )
        return status == noErr && deviceID != kAudioObjectUnknown ? deviceID : nil
    }

    func setDefaultDevice(_ deviceID: AudioObjectID, direction: AudioDeviceDirection) {
        setSystemDevice(deviceID, selector: direction.defaultDeviceSelector)
    }

    private func canBeDefaultDevice(
        _ deviceID: AudioObjectID,
        direction: AudioDeviceDirection
    ) -> Bool {
        if #available(macOS 15.0, *) {
            let device = AudioHardwareDevice(id: deviceID)

            switch direction {
            case .input:
                return (try? device.canBeDefaultInputDevice) == true
            case .output:
                return (try? device.canBeDefaultOutputDevice) == true
            }
        }

        return audioDeviceCanBeDefault(deviceID, scope: direction.scope)
    }

    nonisolated func volume(for deviceID: AudioObjectID, direction: AudioDeviceDirection) -> Double? {
        if let masterVolume = scalarProperty(
            objectID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: direction.scope,
            element: kAudioObjectPropertyElementMain
        ) {
            return Double(masterVolume)
        }

        let channelVolumes = audioVolumeChannelElements(deviceID: deviceID, direction: direction).compactMap { channel in
            scalarProperty(
                objectID: deviceID,
                selector: kAudioDevicePropertyVolumeScalar,
                scope: direction.scope,
                element: channel
            )
        }

        guard !channelVolumes.isEmpty else {
            return nil
        }

        let total = channelVolumes.reduce(Float32(0), +)
        return Double(total / Float32(channelVolumes.count))
    }

    nonisolated func isMuted(for deviceID: AudioObjectID, direction: AudioDeviceDirection) -> Bool? {
        if let masterMute = uint32Property(
            objectID: deviceID,
            selector: kAudioDevicePropertyMute,
            scope: direction.scope,
            element: kAudioObjectPropertyElementMain
        ) {
            return masterMute != 0
        }

        let channelMutes = audioVolumeChannelElements(
            deviceID: deviceID,
            direction: direction
        ).compactMap { channel in
            uint32Property(
                objectID: deviceID,
                selector: kAudioDevicePropertyMute,
                scope: direction.scope,
                element: channel
            )
        }

        guard !channelMutes.isEmpty else {
            return nil
        }

        return channelMutes.allSatisfy { $0 != 0 }
    }

    @discardableResult
    nonisolated func setVolume(_ volume: Double, for deviceID: AudioObjectID, direction: AudioDeviceDirection) -> Bool {
        let clampedVolume = Float32(max(0, min(1, volume)))

        if setScalarProperty(
            clampedVolume,
            objectID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: direction.scope,
            element: kAudioObjectPropertyElementMain
        ) {
            return true
        }

        var didSetVolume = false
        for channel in audioVolumeChannelElements(deviceID: deviceID, direction: direction) {
            if setScalarProperty(
                clampedVolume,
                objectID: deviceID,
                selector: kAudioDevicePropertyVolumeScalar,
                scope: direction.scope,
                element: channel
            ) {
                didSetVolume = true
            }
        }

        return didSetVolume
    }

    @discardableResult
    nonisolated func setMuted(_ isMuted: Bool, for deviceID: AudioObjectID, direction: AudioDeviceDirection) -> Bool {
        let muteValue: UInt32 = isMuted ? 1 : 0

        if setUInt32Property(
            muteValue,
            objectID: deviceID,
            selector: kAudioDevicePropertyMute,
            scope: direction.scope,
            element: kAudioObjectPropertyElementMain
        ) {
            return true
        }

        var didSetMute = false
        for channel in audioVolumeChannelElements(deviceID: deviceID, direction: direction) {
            if setUInt32Property(
                muteValue,
                objectID: deviceID,
                selector: kAudioDevicePropertyMute,
                scope: direction.scope,
                element: channel
            ) {
                didSetMute = true
            }
        }

        return didSetMute
    }

    func runningOutputApps(
        storedVolume: (String) -> Double,
        storedMute: (String) -> Bool
    ) -> [AudioApp]? {
        struct RunningAudioApp {
            let ownerPID: pid_t
            let bundleID: String
            let name: String
            let icon: NSImage?
            var audioObjectIDs: [AudioObjectID]
        }

        var groupedApps: [String: RunningAudioApp] = [:]

        guard let processIDs = audioObjectIDs(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyProcessObjectList
        ) else {
            return nil
        }

        let now = ProcessInfo.processInfo.systemUptime
        let ownPID = ProcessInfo.processInfo.processIdentifier
        Self.outputAppIdentities.retain(objectIDs: Set(processIDs))
        for processID in processIDs {
            // Keep audio clients visible as soon as they register with HAL instead of
            // waiting until their first buffers are already playing. That also lets the
            // mixer prepare from the process object before a long unity-gain window.
            let lookup = Self.outputAppIdentities.lookup(for: processID, now: now)
            let identity: OutputAppIdentity
            if case .hit(let cached) = lookup {
                guard case .app(let resolved) = cached else { continue }
                identity = resolved
            } else {
                guard let pid = pidProperty(processID) else {
                    continue
                }
                if pid == ownPID {
                    Self.outputAppIdentities.insert(.ignored(retries: 2), for: processID, pid: pid, bundleID: nil, now: now, lifetime: 15)
                    continue
                }

                let audioBundleID = stringProperty(processID, selector: kAudioProcessPropertyBundleID)
                guard let responsibleApp = responsibleApplication(for: pid, audioBundleID: audioBundleID) else {
                    let nextRetries: Int
                    if case let .expired(oldPID, oldBundleID, .ignored(previousRetries)) = lookup,
                       oldPID == pid, oldBundleID == audioBundleID {
                        nextRetries = min(previousRetries + 1, 3)
                    } else {
                        nextRetries = 1
                    }
                    let negativeLifetime: TimeInterval = nextRetries >= 3 ? 15 : 2
                    Self.outputAppIdentities.insert(
                        .ignored(retries: nextRetries),
                        for: processID,
                        pid: pid,
                        bundleID: audioBundleID,
                        now: now,
                        lifetime: negativeLifetime
                    )
                    continue
                }
                let bundleID = responsibleApp.bundleIdentifier ?? audioBundleID ?? "pid.\(responsibleApp.processIdentifier)"
                identity = OutputAppIdentity(ownerPID: responsibleApp.processIdentifier,
                    bundleID: bundleID.isEmpty ? "pid.\(responsibleApp.processIdentifier)" : bundleID,
                    name: responsibleApp.localizedName ?? bundleID, icon: responsibleApp.icon)
                Self.outputAppIdentities.insert(.app(identity), for: processID, pid: pid, bundleID: audioBundleID, now: now)
            }
            let groupingKey = identity.bundleID
            if groupedApps[groupingKey] == nil {
                groupedApps[groupingKey] = RunningAudioApp(
                    ownerPID: identity.ownerPID,
                    bundleID: identity.bundleID,
                    name: identity.name,
                    icon: identity.icon,
                    audioObjectIDs: []
                )
            }

            groupedApps[groupingKey]?.audioObjectIDs.append(processID)
        }

        return groupedApps.map { appID, app in
            AudioApp(
                id: appID,
                pid: app.ownerPID,
                bundleID: app.bundleID,
                name: app.name,
                audioObjectIDs: app.audioObjectIDs.sorted(),
                icon: app.icon,
                volume: storedVolume(app.bundleID),
                isMuted: storedMute(app.bundleID)
            )
        }
        .sorted { lhs, rhs in
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func runningOutputProcessIDs(
        forAudioProcessObjectIDs objectIDs: [AudioObjectID]
    ) -> [pid_t] {
        objectIDs.compactMap { objectID in
            guard boolProperty(
                objectID,
                selector: kAudioProcessPropertyIsRunningOutput
            ) else {
                return nil
            }

            return pidProperty(objectID)
        }
    }

    /// App IDs (the same grouping keys as `runningOutputApps`) whose audio clients
    /// currently run input or output IO. Clients without a regular owner app are skipped.
    func audioActivity(apps: [AudioAppState], triggers: Set<String>, monitorInput: Bool) -> AudioProcessActivity? {
        guard let processIDs = audioObjectIDs(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyProcessObjectList
        ) else {
            return nil
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let now = ProcessInfo.processInfo.systemUptime
        var activity = AudioProcessActivity()
        var owners: [AudioObjectID: String] = [:]
        for app in apps {
            for object in app.audioObjectIDs { owners[object] = app.id }
        }
        for processID in processIDs {
            let input = monitorInput && boolProperty(processID, selector: kAudioProcessPropertyIsRunningInput)
            let output = boolProperty(processID, selector: kAudioProcessPropertyIsRunningOutput)
            guard input || output else { continue }
            let bundle = stringProperty(processID, selector: kAudioProcessPropertyBundleID)
            var owner = owners[processID]
            if owner == nil {
                guard let pid = pidProperty(processID), pid != ownPID else { continue }
                if case .app(let cached)? = Self.outputAppIdentities.value(
                    for: processID, pid: pid, bundleID: bundle, now: now
                ) {
                    owner = cached.bundleID
                } else if let host = responsibleApplication(for: pid, audioBundleID: bundle) {
                    owner = host.bundleIdentifier ?? bundle ?? "pid.\(host.processIdentifier)"
                }
            }
            if output { activity.includeOutput(owner: owner, bundleID: bundle, triggers: triggers) }
            if input, let owner {
                activity.inputAppIDs.insert(owner)
                if let devices = audioObjectIDs(objectID: processID, selector: kAudioProcessPropertyDevices,
                                                scope: kAudioObjectPropertyScopeInput) {
                    activity.inputDeviceIDs.formUnion(devices)
                }
            }
        }
        return activity
    }

    private func setSystemDevice(_ deviceID: AudioObjectID, selector: AudioObjectPropertySelector) {
        var address = propertyAddress(selector: selector)
        var mutableDeviceID = deviceID
        AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioObjectID>.size),
            &mutableDeviceID
        )
    }

    private func hasStreams(deviceID: AudioObjectID, direction: AudioDeviceDirection) -> Bool {
        var address = propertyAddress(
            selector: kAudioDevicePropertyStreams,
            scope: direction.scope
        )
        var dataSize: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize)
        return status == noErr && dataSize >= UInt32(MemoryLayout<AudioStreamID>.size)
    }

    private func isHidden(_ deviceID: AudioObjectID) -> Bool {
        var address = propertyAddress(selector: kAudioDevicePropertyIsHidden)
        guard AudioObjectHasProperty(deviceID, &address) else {
            return false
        }

        var value = UInt32(0)
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &value)
        return status == noErr && value != 0
    }

    private func audioObjectIDs(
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

    private func stringProperty(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector
    ) -> String? {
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

    private func urlProperty(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector
    ) -> URL? {
        var address = propertyAddress(selector: selector)
        guard AudioObjectHasProperty(objectID, &address) else {
            return nil
        }

        var value: CFURL?
        var dataSize = UInt32(MemoryLayout<CFURL?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, pointer)
        }

        guard status == noErr else {
            return nil
        }

        return value as URL?
    }

    private func pidProperty(_ objectID: AudioObjectID) -> pid_t? {
        var address = propertyAddress(selector: kAudioProcessPropertyPID)
        var pid = pid_t(0)
        var dataSize = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &pid)
        return status == noErr && pid > 0 ? pid : nil
    }

    private func boolProperty(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector
    ) -> Bool {
        var address = propertyAddress(selector: selector)
        var value = UInt32(0)
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &value)
        return status == noErr && value != 0
    }

    private func responsibleApplication(
        for pid: pid_t,
        audioBundleID: String?
    ) -> NSRunningApplication? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        func regularApplication(_ pid: pid_t) -> NSRunningApplication? {
            guard pid != ownPID,
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular else {
                return nil
            }
            return app
        }

        if let ownerPID = AudioProcessOwner.resolve(
            pid: pid,
            isRegularApp: { regularApplication($0) != nil },
            responsiblePID: AudioProcessOwner.responsiblePID(for:),
            parentPID: { parentProcessID(for: $0) }
        ), let app = regularApplication(ownerPID) {
            return app
        }

        return inferredHostApplication(
            for: pid,
            audioBundleID: audioBundleID
        )
    }

    private func inferredHostApplication(
        for pid: pid_t,
        audioBundleID: String?
    ) -> NSRunningApplication? {
        let processName = processName(for: pid) ?? ""
        let processPath = processPath(for: pid) ?? ""
        let searchableText = [
            audioBundleID,
            processName,
            processPath,
        ]
        .compactMap(\.self)
        .joined(separator: " ")
        .lowercased()

        // FaceTime's call audio is rendered by the launchd-owned avconferenced
        // service instead of the regular FaceTime application process. Associate
        // that HAL process object with FaceTime only while FaceTime is running so
        // its audio joins the same per-app tap without exposing the daemon as a
        // separate mixer row.
        if searchableText.contains("com.apple.avconferenced")
            || searchableText.contains("/avconferenced") {
            return runningApplication(bundleIdentifiers: [
                "com.apple.FaceTime",
            ])
        }

        if searchableText.contains("com.apple.safari")
            || searchableText.contains("safari.app")
            || searchableText.contains("safari web content") {
            return runningApplication(bundleIdentifiers: [
                "com.apple.Safari",
                "com.apple.SafariTechnologyPreview",
            ])
        }

        if searchableText.contains("com.apple.webkit")
            || searchableText.contains("webkit.webcontent")
            || searchableText.contains("web content") {
            return runningApplication(bundleIdentifiers: [
                "com.apple.Safari",
                "com.apple.SafariTechnologyPreview",
            ])
        }

        return nil
    }

    private func runningApplication(bundleIdentifiers: [String]) -> NSRunningApplication? {
        for bundleIdentifier in bundleIdentifiers {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first(where: {
                $0.activationPolicy == .regular
            }) {
                return app
            }
        }

        return nil
    }

    private func processName(for pid: pid_t) -> String? {
        var nameBuffer = [CChar](repeating: 0, count: Int(MAXCOMLEN))
        let length = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))

        guard length > 0 else {
            return nil
        }

        return String(cString: nameBuffer)
    }

    private func processPath(for pid: pid_t) -> String? {
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))

        guard length > 0 else {
            return nil
        }

        return String(cString: pathBuffer)
    }

    private func parentProcessID(for pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.stride
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))

        guard result == Int32(size), info.pbi_ppid > 0 else {
            return nil
        }

        return pid_t(info.pbi_ppid)
    }

    nonisolated private func uint32Property(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector
    ) -> UInt32? {
        var address = propertyAddress(selector: selector)
        guard AudioObjectHasProperty(objectID, &address) else {
            return nil
        }

        var value = UInt32(0)
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &value)
        return status == noErr ? value : nil
    }

    nonisolated private func uint32Property(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> UInt32? {
        var address = propertyAddress(selector: selector, scope: scope, element: element)
        guard AudioObjectHasProperty(objectID, &address) else {
            return nil
        }

        var value = UInt32(0)
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &value)
        return status == noErr ? value : nil
    }

    nonisolated private func scalarProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> Float32? {
        var address = propertyAddress(selector: selector, scope: scope, element: element)
        guard AudioObjectHasProperty(objectID, &address) else {
            return nil
        }

        var value = Float32(0)
        var dataSize = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &value)
        return status == noErr ? value : nil
    }

    nonisolated private func setScalarProperty(
        _ value: Float32,
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> Bool {
        var address = propertyAddress(selector: selector, scope: scope, element: element)
        guard AudioObjectHasProperty(objectID, &address) else {
            return false
        }

        var isSettable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(objectID, &address, &isSettable) == noErr,
              isSettable.boolValue else {
            return false
        }

        var mutableValue = value
        let status = AudioObjectSetPropertyData(
            objectID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &mutableValue
        )
        return status == noErr
    }

    nonisolated private func setUInt32Property(
        _ value: UInt32,
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> Bool {
        var address = propertyAddress(selector: selector, scope: scope, element: element)
        guard AudioObjectHasProperty(objectID, &address) else {
            return false
        }

        var isSettable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(objectID, &address, &isSettable) == noErr,
              isSettable.boolValue else {
            return false
        }

        var mutableValue = value
        let status = AudioObjectSetPropertyData(
            objectID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &mutableValue
        )
        return status == noErr
    }

    nonisolated private func propertyAddress(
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

    private func iconName(for identity: AudioDeviceIdentity, direction: AudioDeviceDirection, connectedDisplayNames: [String]) -> String {
        guard direction == .output else {
            return "mic.fill"
        }

        let searchableText = identity.searchableText

        if isBuiltInSpeaker(identity) {
            return MacBuiltInSpeakerIcon.currentSymbol
        }

        if DisplayAudioDeviceRecognition.isDisplay(
            name: identity.name, modelUID: identity.modelUID, deviceUID: identity.deviceUID,
            transportType: identity.transportType, connectedDisplayNames: connectedDisplayNames
        ) {
            return "display"
        }

        if let catalogSymbol = AudioDeviceCatalog.shared.symbolName(forModelUID: identity.modelUID) {
            return catalogSymbol
        }

        if let beatsIcon = beatsIconName(for: searchableText) {
            return beatsIcon
        }

        if let appleIcon = appleAudioIconName(for: searchableText, identity: identity) {
            return appleIcon
        }

        if searchableText.containsAny(["airplay"]) || identity.transportType == kAudioDeviceTransportTypeAirPlay {
            return "airplayaudio"
        }

        return "headphones"
    }

    private func isBuiltInSpeaker(_ identity: AudioDeviceIdentity) -> Bool {
        guard identity.transportType == kAudioDeviceTransportTypeBuiltIn else {
            return false
        }

        return identity.searchableText.containsAny([
            "macbook",
            "built-in",
            "internal",
            "speaker",
            "扬声器"
        ])
    }

    private func appleAudioIconName(
        for searchableText: String,
        identity: AudioDeviceIdentity
    ) -> String? {
        if searchableText.contains("earpods") {
            return "earpods"
        }

        if searchableText.containsAny(["airpods max", "airpodsmax"]) {
            return "airpods.max"
        }

        if searchableText.contains("airpods pro") || searchableText.contains("airpodspro") {
            if searchableText.containsAny(["gen 1", "gen1", "1st gen", "1st generation", "generation 1", "第一代", "一代"]) {
                return "airpods.pro.gen1"
            }

            if searchableText.containsAny(["gen 3", "gen3", "3rd gen", "3rd generation", "generation 3", "第三代", "三代"]) {
                return "airpods.pro.gen3"
            }

            return "airpods.pro"
        }

        if searchableText.contains("airpods") {
            if searchableText.containsAny(["gen 4", "gen4", "4th gen", "4th generation", "generation 4", "第四代", "四代"]) {
                return "airpods.gen4"
            }

            if searchableText.containsAny(["gen 3", "gen3", "3rd gen", "3rd generation", "generation 3", "第三代", "三代"]) {
                return "airpods.gen3"
            }

            return "airpods"
        }

        if searchableText.containsAny(["homepod mini", "homepodmini"]) {
            return "homepod.mini"
        }

        if searchableText.contains("homepod") {
            return "homepod"
        }

        if searchableText.containsAny(["apple tv", "appletv"]) {
            return "appletv"
        }

        if identity.manufacturerText.contains("apple") && searchableText.containsAny(["iphone", "ipad"]) {
            return searchableText.contains("ipad") ? "ipad" : "iphone"
        }

        return nil
    }

    private func beatsIconName(for searchableText: String) -> String? {
        guard searchableText.contains("beats") else {
            return nil
        }

        if searchableText.containsAny(["beats pill", "beatspill"]) {
            return "beats.pill"
        }

        if searchableText.containsAny(["solo buds", "solobuds"]) {
            return "beats.solobuds"
        }

        if searchableText.containsAny(["studio buds plus", "studio buds +", "studiobudsplus"]) {
            return "beats.studiobuds.plus"
        }

        if searchableText.containsAny(["studio buds", "studiobuds"]) {
            return "beats.studiobuds"
        }

        if searchableText.containsAny(["fit pro", "fitpro"]) {
            return "beats.fitpro"
        }

        if searchableText.containsAny(["powerbeats pro 2", "powerbeatspro2", "powerbeats pro 2nd", "powerbeats pro second"]) {
            return "beats.powerbeats.pro.2"
        }

        if searchableText.containsAny(["powerbeats pro", "powerbeatspro"]) {
            return "beats.powerbeats.pro"
        }

        if searchableText.containsAny(["powerbeats3", "powerbeats 3"]) {
            return "beats.powerbeats3"
        }

        if searchableText.contains("powerbeats") {
            return "beats.powerbeats"
        }

        if searchableText.containsAny(["beatsx", "beats x", "flex", "urbeats"]) {
            return "beats.earphones"
        }

        return "beats.headphones"
    }
}

nonisolated final class DefaultOutputRouteProbe: @unchecked Sendable {
    private let queryQueue = DispatchQueue(
        label: "MacMix.DefaultOutputRouteProbe",
        qos: .userInitiated
    )
    private let timeoutQueue = DispatchQueue(label: "MacMix.DefaultOutputRouteProbe.Timeout")
    private let stateLock = NSLock()
    private var isQueryInFlight = false
    private var lastReadyOutputHealth: OutputRouteHealth?

    func read(timeout: TimeInterval = 0.15) async -> DefaultAudioDeviceUIDRead {
        guard beginQuery() else {
            return .failed
        }

        return await withCheckedContinuation { continuation in
            let gate = DefaultOutputRouteProbeGate(continuation: continuation)
            queryQueue.async { [self] in
                defer { endQuery() }
                let route = readDefaultAudioDeviceUID(for: .output)
                if case let .device(uid) = route {
                    let health = OutputRouteHealth.read(uids: [uid])
                    let stable = health.ready && health == lastReadyOutputHealth
                    lastReadyOutputHealth = health.ready ? health : nil
                    gate.resume(with: stable ? route : .failed)
                } else {
                    lastReadyOutputHealth = nil
                    gate.resume(with: route)
                }
            }
            timeoutQueue.asyncAfter(deadline: .now() + timeout) {
                gate.resume(with: .failed)
            }
        }
    }

    private func beginQuery() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }

        guard !isQueryInFlight else {
            return false
        }

        isQueryInFlight = true
        return true
    }

    private func endQuery() {
        stateLock.lock()
        isQueryInFlight = false
        stateLock.unlock()
    }
}

nonisolated final class DefaultOutputDeviceWriter: @unchecked Sendable {
    private struct Request {
        let generation: UInt64
        let deviceID: AudioObjectID
        let dataSourceID: UInt32?
    }

    private struct PendingCompletion {
        let generation: UInt64
        let handler: @Sendable (Bool) -> Void
    }

    private let queue = DispatchQueue(
        label: "MacMix.DefaultOutputDeviceWriter",
        qos: .userInitiated
    )
    private let stateLock = NSLock()
    private var nextGeneration: UInt64 = 0
    private var latestRequest: Request?
    private var pendingCompletions: [PendingCompletion] = []
    private var isWorkerRunning = false

    func select(
        _ deviceID: AudioObjectID,
        dataSourceID: UInt32? = nil,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        let shouldStartWorker: Bool

        stateLock.lock()
        nextGeneration &+= 1
        let generation = nextGeneration
        latestRequest = Request(
            generation: generation,
            deviceID: deviceID,
            dataSourceID: dataSourceID
        )
        pendingCompletions.append(
            PendingCompletion(generation: generation, handler: completion)
        )
        shouldStartWorker = startWorkerIfNeededLocked()
        stateLock.unlock()

        if shouldStartWorker {
            queue.async { [self] in
                applyLatestIntent()
            }
        }
    }

    private func applyLatestIntent() {
        while true {
            let request: Request

            stateLock.lock()
            guard let latestRequest else {
                let completions = finishWorkerLocked()
                stateLock.unlock()
                complete(completions, finalGeneration: nil, succeeded: false)
                return
            }
            request = latestRequest
            stateLock.unlock()

            let didSelectSource = request.dataSourceID.map {
                AirPlayDataSources.select($0, deviceID: request.deviceID)
            } ?? true
            let didApply = didSelectSource && setDefaultOutputDevice(request.deviceID)
                && (request.dataSourceID.map {
                    AirPlayDataSources.isSelected($0, deviceID: request.deviceID)
                } ?? true)

            stateLock.lock()
            guard self.latestRequest?.generation == request.generation else {
                stateLock.unlock()
                continue
            }

            let completions = finishWorkerLocked()
            stateLock.unlock()
            complete(
                completions,
                finalGeneration: request.generation,
                succeeded: didApply
            )
            return
        }
    }

    private func startWorkerIfNeededLocked() -> Bool {
        guard !isWorkerRunning else {
            return false
        }

        isWorkerRunning = true
        return true
    }

    private func finishWorkerLocked() -> [PendingCompletion] {
        isWorkerRunning = false
        let completions = pendingCompletions
        pendingCompletions.removeAll(keepingCapacity: true)
        return completions
    }

    private func complete(
        _ completions: [PendingCompletion],
        finalGeneration: UInt64?,
        succeeded: Bool
    ) {
        for completion in completions {
            completion.handler(
                succeeded && completion.generation == finalGeneration
            )
        }
    }
}

nonisolated private final class DefaultOutputRouteProbeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false
    private let continuation: CheckedContinuation<DefaultAudioDeviceUIDRead, Never>

    init(continuation: CheckedContinuation<DefaultAudioDeviceUIDRead, Never>) {
        self.continuation = continuation
    }

    func resume(with result: DefaultAudioDeviceUIDRead) {
        lock.lock()
        guard !didResume else {
            lock.unlock()
            return
        }
        didResume = true
        lock.unlock()
        continuation.resume(returning: result)
    }
}

nonisolated private func readDefaultAudioDeviceUID(
    for direction: AudioDeviceDirection
) -> DefaultAudioDeviceUIDRead {
    var address = AudioObjectPropertyAddress(
        mSelector: direction.defaultDeviceSelector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var deviceID = AudioObjectID(kAudioObjectUnknown)
    var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        0,
        nil,
        &dataSize,
        &deviceID
    )

    guard status == noErr else {
        return .failed
    }

    guard deviceID != kAudioObjectUnknown else {
        return .noDevice
    }

    address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceUID,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var uid: CFString?
    dataSize = UInt32(MemoryLayout<CFString?>.size)
    let uidStatus = withUnsafeMutablePointer(to: &uid) { pointer in
        AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, pointer)
    }

    guard uidStatus == noErr, let uid else {
        return .failed
    }

    return .device(uid as String)
}

nonisolated private func setDefaultOutputDevice(_ deviceID: AudioObjectID) -> Bool {
    if #available(macOS 15.0, *) {
        let device = AudioHardwareDevice(id: deviceID)
        do {
            guard try device.canBeDefaultOutputDevice else {
                return false
            }
        } catch {
            return false
        }
    } else if !audioDeviceCanBeDefault(deviceID, scope: kAudioObjectPropertyScopeOutput) {
        return false
    }

    // A manual selection in macOS updates both regular output and the sound-effects
    // output. Writing only dOut leaves Bluetooth Smart Routing's transient sOut intent
    // alive, which can immediately pull dOut back to the in-ear device.
    for _ in 0..<2 {
        let didSetDevices: Bool
        if #available(macOS 15.0, *) {
            let device = AudioHardwareDevice(id: deviceID)
            do {
                try AudioHardwareSystem.shared.setDefaultOutputDevice(device)
                try AudioHardwareSystem.shared.setDefaultSoundEffectsDevice(device)
                didSetDevices = true
            } catch {
                didSetDevices = false
            }
        } else {
            didSetDevices = setDefaultAudioDevice(
                deviceID,
                selector: kAudioHardwarePropertyDefaultOutputDevice
            ) && setDefaultAudioDevice(
                deviceID,
                selector: kAudioHardwarePropertyDefaultSystemOutputDevice
            )
        }

        guard didSetDevices else {
            continue
        }

        var stableReads = 0
        for _ in 0..<8 {
            if defaultAudioDeviceID(
                selector: kAudioHardwarePropertyDefaultOutputDevice
            ) == deviceID {
                stableReads += 1
                if stableReads >= 3 {
                    return true
                }
            } else {
                stableReads = 0
            }

            Thread.sleep(forTimeInterval: 0.08)
        }
    }

    return false
}

nonisolated private func defaultAudioDeviceID(
    selector: AudioObjectPropertySelector
) -> AudioObjectID? {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var deviceID = AudioObjectID(kAudioObjectUnknown)
    var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        0,
        nil,
        &dataSize,
        &deviceID
    )
    return status == noErr && deviceID != kAudioObjectUnknown ? deviceID : nil
}

nonisolated private func audioDeviceCanBeDefault(
    _ deviceID: AudioObjectID,
    scope: AudioObjectPropertyScope
) -> Bool {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceCanBeDefaultDevice,
        mScope: scope,
        mElement: kAudioObjectPropertyElementMain
    )
    var canBeDefault = UInt32(0)
    var dataSize = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(
        deviceID,
        &address,
        0,
        nil,
        &dataSize,
        &canBeDefault
    )
    return status == noErr && canBeDefault != 0
}

nonisolated private func setDefaultAudioDevice(
    _ deviceID: AudioObjectID,
    selector: AudioObjectPropertySelector
) -> Bool {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var mutableDeviceID = deviceID
    let status = AudioObjectSetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        0,
        nil,
        UInt32(MemoryLayout<AudioObjectID>.size),
        &mutableDeviceID
    )
    return status == noErr
}

nonisolated private func audioVolumeChannelElements(
    deviceID: AudioObjectID,
    direction: AudioDeviceDirection
) -> [AudioObjectPropertyElement] {
    for _ in 0..<3 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: direction.scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var requestedSize: UInt32 = 0

        guard AudioObjectGetPropertyDataSize(
            deviceID,
            &address,
            0,
            nil,
            &requestedSize
        ) == noErr,
              requestedSize >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            continue
        }

        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: Int(requestedSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { storage.deallocate() }

        let bufferList = storage.bindMemory(to: AudioBufferList.self, capacity: 1)
        var returnedSize = requestedSize
        guard AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &returnedSize,
            bufferList
        ) == noErr,
              returnedSize <= requestedSize else {
            continue
        }

        let channelCount = UnsafeMutableAudioBufferListPointer(bufferList).reduce(0) { count, buffer in
            count + Int(buffer.mNumberChannels)
        }
        guard channelCount > 0 else {
            return [1, 2]
        }

        return (1...channelCount).map(AudioObjectPropertyElement.init)
    }

    return [1, 2]
}

nonisolated final class CoreAudioDeviceObserver: @unchecked Sendable {
    private static let logger = Logger(
        subsystem: "jazmin.MacMix",
        category: "CoreAudioListeners"
    )
    private static let burstCoalesceDelay: DispatchTimeInterval = .milliseconds(40)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let queue = DispatchQueue(label: "MacMix.CoreAudioDeviceObserver")
    // Listener registration and all mutable observer state are confined to queue.
    private var outputDeviceID: AudioObjectID?
    private var inputDeviceID: AudioObjectID?
    private var isObservingSystem = false
    private var outputVolumeAddresses: [AudioObjectPropertyAddress] = []
    private var inputVolumeAddresses: [AudioObjectPropertyAddress] = []
    private var deviceListListener: AudioObjectPropertyListenerBlock?
    private var defaultOutputDeviceListener: AudioObjectPropertyListenerBlock?
    private var defaultInputDeviceListener: AudioObjectPropertyListenerBlock?
    private var processListListener: AudioObjectPropertyListenerBlock?
    private var serviceRestartedListener: AudioObjectPropertyListenerBlock?
    private var processOutputListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var outputVolumeListener: AudioObjectPropertyListenerBlock?
    private var inputVolumeListener: AudioObjectPropertyListenerBlock?
    private var airPlayRouteListeners: [AudioObjectID: (
        addresses: [AudioObjectPropertyAddress], listener: AudioObjectPropertyListenerBlock
    )] = [:]
    private var knownDeviceTransportTypes: [AudioObjectID: UInt32] = [:]
    private var pendingBurstWork: DispatchWorkItem?
    private var pendingOutputBurst = false
    private var pendingInputBurst = false
    private var pendingOutputAppsBurst = false
    private var pendingOutputVolumeWork: DispatchWorkItem?
    private let onOutputVolumeChange: @MainActor () -> Void
    private let onOutputChange: @MainActor () -> Void
    private let onInputChange: @MainActor () -> Void
    private let onOutputAppsChange: @MainActor () -> Void
    private let onServiceRestarted: (@MainActor () -> Void)?
    private let onProcessOutputStateChange: (@Sendable () -> Void)?

    init(
        onOutputVolumeChange: @escaping @MainActor () -> Void,
        onOutputChange: @escaping @MainActor () -> Void,
        onInputChange: @escaping @MainActor () -> Void,
        onOutputAppsChange: @escaping @MainActor () -> Void,
        onServiceRestarted: (@MainActor () -> Void)? = nil,
        onProcessOutputStateChange: (@Sendable () -> Void)? = nil
    ) {
        self.onOutputVolumeChange = onOutputVolumeChange
        self.onOutputChange = onOutputChange
        self.onInputChange = onInputChange
        self.onOutputAppsChange = onOutputAppsChange
        self.onServiceRestarted = onServiceRestarted
        self.onProcessOutputStateChange = onProcessOutputStateChange
        queue.setSpecific(key: queueKey, value: 1)
    }

    deinit {
        stop()
    }

    func start() {
        if DispatchQueue.getSpecific(key: queueKey) == 1 {
            startOnQueue()
        } else {
            queue.sync { startOnQueue() }
        }
    }

    private func startOnQueue() {
        guard !isObservingSystem else {
            return
        }

        let deviceListListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.rebindAirPlayRouteListeners()
            self?.rebindDevice(for: .output)
            self?.rebindDevice(for: .input)
            self?.scheduleCoalescedChange(for: .output)
            self?.scheduleCoalescedChange(for: .input)
        }
        if addSystemListener(selector: kAudioHardwarePropertyDevices, listener: deviceListListener) {
            self.deviceListListener = deviceListListener
        }

        let defaultOutputDeviceListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.rebindAirPlayRouteListeners()
            self?.rebindDevice(for: .output)
            self?.notifyChange(for: .output)
        }
        if addSystemListener(
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            listener: defaultOutputDeviceListener
        ) {
            self.defaultOutputDeviceListener = defaultOutputDeviceListener
        }

        let defaultInputDeviceListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.rebindDevice(for: .input)
            self?.notifyChange(for: .input)
        }
        if addSystemListener(
            selector: kAudioHardwarePropertyDefaultInputDevice,
            listener: defaultInputDeviceListener
        ) {
            self.defaultInputDeviceListener = defaultInputDeviceListener
        }

        let processListListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onProcessOutputStateChange?()
            self?.rebindProcessOutputListeners()
            self?.scheduleCoalescedOutputAppsChange()
        }
        if addSystemListener(
            selector: kAudioHardwarePropertyProcessObjectList,
            listener: processListListener
        ) {
            self.processListListener = processListListener
        }

        let serviceRestartedListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.onProcessOutputStateChange?()
            self.cancelPendingNotifications()
            self.resetListenersAfterServiceRestart()
            self.rebindAirPlayRouteListeners()
            self.rebindDevice(for: .output)
            self.rebindDevice(for: .input)
            self.rebindProcessOutputListeners()
            Task { @MainActor [weak self] in
                CoreAudioHardware.invalidateOutputAppIdentityCache()
                CoreAudioHardware.invalidateDeviceMetadataCache()
                guard let self else { return }
                if let onServiceRestarted = self.onServiceRestarted {
                    onServiceRestarted()
                } else {
                    self.onOutputChange()
                    self.onInputChange()
                    self.onOutputAppsChange()
                }
            }
        }
        if addSystemListener(
            selector: kAudioHardwarePropertyServiceRestarted,
            listener: serviceRestartedListener
        ) {
            self.serviceRestartedListener = serviceRestartedListener
        }

        isObservingSystem = self.deviceListListener != nil
            || self.defaultOutputDeviceListener != nil
            || self.defaultInputDeviceListener != nil
            || self.processListListener != nil
            || self.serviceRestartedListener != nil

        queue.async { [weak self] in
            self?.rebindDevice(for: .output)
            self?.rebindDevice(for: .input)
            self?.rebindAirPlayRouteListeners()
            self?.rebindProcessOutputListeners()
        }
    }

    func stop() {
        if DispatchQueue.getSpecific(key: queueKey) == 1 {
            stopOnQueue()
        } else {
            queue.sync { stopOnQueue() }
        }
    }

    private func stopOnQueue() {
        if isObservingSystem {
            removeSystemListener(selector: kAudioHardwarePropertyDevices, listener: deviceListListener)
            removeSystemListener(selector: kAudioHardwarePropertyDefaultOutputDevice, listener: defaultOutputDeviceListener)
            removeSystemListener(selector: kAudioHardwarePropertyDefaultInputDevice, listener: defaultInputDeviceListener)
            removeSystemListener(
                selector: kAudioHardwarePropertyProcessObjectList,
                listener: processListListener
            )
            removeSystemListener(
                selector: kAudioHardwarePropertyServiceRestarted,
                listener: serviceRestartedListener
            )
            deviceListListener = nil
            defaultOutputDeviceListener = nil
            defaultInputDeviceListener = nil
            processListListener = nil
            serviceRestartedListener = nil
            isObservingSystem = false
        }

        cancelPendingNotifications()
        removeAirPlayRouteListeners()
        knownDeviceTransportTypes.removeAll()
        removeDeviceListeners(for: .output)
        removeDeviceListeners(for: .input)
        removeProcessOutputListeners()
    }

    private func rebindDevice(for direction: AudioDeviceDirection) {
        let nextDeviceID = currentDefaultDeviceID(for: direction)
        guard deviceID(for: direction) != nextDeviceID else {
            return
        }

        removeDeviceListeners(for: direction)
        setDeviceID(nextDeviceID, for: direction)

        guard let nextDeviceID else {
            return
        }

        let addresses = volumeAddresses(for: nextDeviceID, direction: direction)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            switch direction {
            case .output: self?.notifyOutputVolumeChange()
            case .input: self?.notifyChange(for: direction)
            }
        }
        let registeredAddresses = addDeviceListeners(
            addresses,
            deviceID: nextDeviceID,
            listener: listener
        )
        setVolumeAddresses(registeredAddresses, for: direction)
        setVolumeListener(registeredAddresses.isEmpty ? nil : listener, for: direction)
    }

    // Watch inactive AirPlay devices too: receivers can appear without a change
    // to the HAL device list or the default output device ID.
    // Diff against already-watched devices so device churn only queries new IDs.
    private func rebindAirPlayRouteListeners() {
        guard let devices = systemAudioObjectIDs(selector: kAudioHardwarePropertyDevices) else { return }
        let deviceSet = Set(devices)
        knownDeviceTransportTypes = knownDeviceTransportTypes.filter { deviceSet.contains($0.key) }

        for deviceID in Array(airPlayRouteListeners.keys) where !deviceSet.contains(deviceID) {
            if let registration = airPlayRouteListeners.removeValue(forKey: deviceID) {
                for address in registration.addresses {
                    var address = address
                    let status = AudioObjectRemovePropertyListenerBlock(deviceID, &address, queue, registration.listener)
                    if !Self.didRemoveListener(status) {
                        Self.logger.error("Failed to remove AirPlay listener device=\(deviceID) selector=\(address.mSelector) status=\(status)")
                    }
                }
            }
        }

        for deviceID in devices {
            let transport: UInt32
            if let cached = knownDeviceTransportTypes[deviceID] {
                transport = cached
            } else {
                var transportAddress = systemAddress(selector: kAudioDevicePropertyTransportType)
                var readTransport: UInt32 = 0
                var size = UInt32(MemoryLayout<UInt32>.size)
                guard AudioObjectGetPropertyData(deviceID, &transportAddress, 0, nil, &size, &readTransport) == noErr else {
                    continue
                }
                knownDeviceTransportTypes[deviceID] = readTransport
                transport = readTransport
            }
            guard transport == kAudioDeviceTransportTypeAirPlay,
                  airPlayRouteListeners[deviceID] == nil else {
                continue
            }
            let candidates = [
                AirPlayDataSources.address(kAudioDevicePropertyDataSource),
                AirPlayDataSources.address(kAudioDevicePropertyDataSources),
                AirPlayDataSources.address(kAudioDevicePropertyDataSourceNameForIDCFString),
                systemAddress(selector: kAudioObjectPropertyName),
            ]
            let addresses = candidates.filter { candidate in
                var address = candidate
                return AudioObjectHasProperty(deviceID, &address)
            }
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.notifyChange(for: .output)
            }
            let registered = addDeviceListeners(addresses, deviceID: deviceID, listener: listener)
            if !registered.isEmpty {
                airPlayRouteListeners[deviceID] = (registered, listener)
            }
        }
    }

    private func removeAirPlayRouteListeners() {
        for (deviceID, registration) in airPlayRouteListeners {
            for address in registration.addresses {
                var address = address
                let status = AudioObjectRemovePropertyListenerBlock(deviceID, &address, queue, registration.listener)
                if !Self.didRemoveListener(status) {
                    Self.logger.error("Failed to remove AirPlay listener device=\(deviceID) selector=\(address.mSelector) status=\(status)")
                }
            }
        }
        airPlayRouteListeners.removeAll()
    }

    private func currentDefaultDeviceID(for direction: AudioDeviceDirection) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: direction.defaultDeviceSelector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID
        )

        return status == noErr && deviceID != kAudioObjectUnknown ? deviceID : nil
    }

    private func addSystemListener(
        selector: AudioObjectPropertySelector,
        listener: @escaping AudioObjectPropertyListenerBlock
    ) -> Bool {
        var address = systemAddress(selector: selector)
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            queue,
            listener
        )
        guard status == noErr else {
            Self.logger.error(
                "Failed to add system listener selector=\(selector) status=\(status)"
            )
            return false
        }
        return true
    }

    private func removeSystemListener(
        selector: AudioObjectPropertySelector,
        listener: AudioObjectPropertyListenerBlock?
    ) {
        guard let listener else {
            return
        }

        var address = systemAddress(selector: selector)
        let status = AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            queue,
            listener
        )
        if !Self.didRemoveListener(status) {
            Self.logger.error(
                "Failed to remove system listener selector=\(selector) status=\(status)"
            )
        }
    }

    private func addDeviceListeners(
        _ addresses: [AudioObjectPropertyAddress],
        deviceID: AudioObjectID,
        listener: @escaping AudioObjectPropertyListenerBlock
    ) -> [AudioObjectPropertyAddress] {
        var registeredAddresses: [AudioObjectPropertyAddress] = []
        for address in addresses {
            var mutableAddress = address
            let status = AudioObjectAddPropertyListenerBlock(
                deviceID,
                &mutableAddress,
                queue,
                listener
            )
            if status == noErr {
                registeredAddresses.append(address)
            } else {
                Self.logger.error(
                    "Failed to add device listener device=\(deviceID) selector=\(address.mSelector) status=\(status)"
                )
            }
        }
        return registeredAddresses
    }

    private func removeDeviceListeners(for direction: AudioDeviceDirection) {
        guard let deviceID = deviceID(for: direction) else {
            setVolumeAddresses([], for: direction)
            setVolumeListener(nil, for: direction)
            return
        }

        if let listener = volumeListener(for: direction) {
            for address in volumeAddresses(for: direction) {
                var mutableAddress = address
                let status = AudioObjectRemovePropertyListenerBlock(
                    deviceID,
                    &mutableAddress,
                    queue,
                    listener
                )
                if !Self.didRemoveListener(status) {
                    Self.logger.error(
                        "Failed to remove device listener device=\(deviceID) selector=\(address.mSelector) status=\(status)"
                    )
                }
            }
        }

        setVolumeAddresses([], for: direction)
        setVolumeListener(nil, for: direction)
        setDeviceID(nil, for: direction)
    }

    private func rebindProcessOutputListeners() {
        guard let processIDs = systemAudioObjectIDs(
            selector: kAudioHardwarePropertyProcessObjectList
        ) else {
            return
        }

        let processIDSet = Set(processIDs)
        for processID in Array(processOutputListeners.keys) where !processIDSet.contains(processID) {
            if let listener = processOutputListeners.removeValue(forKey: processID) {
                var inputAddress = systemAddress(selector: kAudioProcessPropertyIsRunningInput)
                _ = AudioObjectRemovePropertyListenerBlock(processID, &inputAddress, queue, listener)
                var address = systemAddress(selector: kAudioProcessPropertyIsRunningOutput)
                let status = AudioObjectRemovePropertyListenerBlock(
                    processID,
                    &address,
                    queue,
                    listener
                )
                if !Self.didRemoveListener(status) {
                    Self.logger.error(
                        "Failed to remove process listener process=\(processID) status=\(status)"
                    )
                }
            }
        }

        for processID in processIDs where processOutputListeners[processID] == nil {
            var address = systemAddress(
                selector: kAudioProcessPropertyIsRunningOutput
            )
            guard AudioObjectHasProperty(processID, &address) else {
                continue
            }

            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.onProcessOutputStateChange?()
                self?.scheduleCoalescedOutputAppsChange()
            }
            let status = AudioObjectAddPropertyListenerBlock(
                processID,
                &address,
                queue,
                listener
            )
            if status == noErr {
                processOutputListeners[processID] = listener
                // Microphone start/stop drives auto-ducking; share the same callback.
                var inputAddress = systemAddress(selector: kAudioProcessPropertyIsRunningInput)
                if AudioObjectHasProperty(processID, &inputAddress) {
                    _ = AudioObjectAddPropertyListenerBlock(processID, &inputAddress, queue, listener)
                }
            } else {
                Self.logger.error(
                    "Failed to add process listener process=\(processID) status=\(status)"
                )
            }
        }
    }

    private func resetListenersAfterServiceRestart() {
        airPlayRouteListeners.removeAll()
        knownDeviceTransportTypes.removeAll()
        processOutputListeners.removeAll()
        setVolumeAddresses([], for: .output)
        setVolumeListener(nil, for: .output)
        setDeviceID(nil, for: .output)
        setVolumeAddresses([], for: .input)
        setVolumeListener(nil, for: .input)
        setDeviceID(nil, for: .input)
    }

    private func removeProcessOutputListeners() {
        for (processID, listener) in processOutputListeners {
            var address = systemAddress(
                selector: kAudioProcessPropertyIsRunningOutput
            )
            let status = AudioObjectRemovePropertyListenerBlock(
                processID,
                &address,
                queue,
                listener
            )
            if !Self.didRemoveListener(status) {
                Self.logger.error(
                    "Failed to remove process listener process=\(processID) status=\(status)"
                )
            }
            var inputAddress = systemAddress(selector: kAudioProcessPropertyIsRunningInput)
            _ = AudioObjectRemovePropertyListenerBlock(processID, &inputAddress, queue, listener)
        }
        processOutputListeners.removeAll()
    }

    private func systemAudioObjectIDs(
        selector: AudioObjectPropertySelector
    ) -> [AudioObjectID]? {
        readHALAudioObjectIDs(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: selector
        )
    }

    private static func didRemoveListener(_ status: OSStatus) -> Bool {
        status == noErr
            || status == kAudioHardwareBadObjectError
            || status == kAudioHardwareBadDeviceError
    }

    private func volumeAddresses(for deviceID: AudioObjectID, direction: AudioDeviceDirection) -> [AudioObjectPropertyAddress] {
        let elements = [kAudioObjectPropertyElementMain]
            + audioVolumeChannelElements(deviceID: deviceID, direction: direction)

        let selectors: [AudioObjectPropertySelector] = [
            kAudioDevicePropertyVolumeScalar,
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            kAudioDevicePropertyMute,
        ]

        return selectors.flatMap { selector in
            elements.compactMap { element in
                var address = AudioObjectPropertyAddress(
                    mSelector: selector,
                    mScope: direction.scope,
                    mElement: element
                )

                return AudioObjectHasProperty(deviceID, &address) ? address : nil
            }
        }
    }

    private func deviceID(for direction: AudioDeviceDirection) -> AudioObjectID? {
        switch direction {
        case .input:
            return inputDeviceID
        case .output:
            return outputDeviceID
        }
    }

    private func setDeviceID(_ deviceID: AudioObjectID?, for direction: AudioDeviceDirection) {
        switch direction {
        case .input:
            inputDeviceID = deviceID
        case .output:
            outputDeviceID = deviceID
        }
    }

    private func volumeAddresses(for direction: AudioDeviceDirection) -> [AudioObjectPropertyAddress] {
        switch direction {
        case .input:
            return inputVolumeAddresses
        case .output:
            return outputVolumeAddresses
        }
    }

    private func setVolumeAddresses(_ addresses: [AudioObjectPropertyAddress], for direction: AudioDeviceDirection) {
        switch direction {
        case .input:
            inputVolumeAddresses = addresses
        case .output:
            outputVolumeAddresses = addresses
        }
    }

    private func volumeListener(for direction: AudioDeviceDirection) -> AudioObjectPropertyListenerBlock? {
        switch direction {
        case .input:
            return inputVolumeListener
        case .output:
            return outputVolumeListener
        }
    }

    private func setVolumeListener(_ listener: AudioObjectPropertyListenerBlock?, for direction: AudioDeviceDirection) {
        switch direction {
        case .input:
            inputVolumeListener = listener
        case .output:
            outputVolumeListener = listener
        }
    }

    private func cancelPendingNotifications() {
        pendingBurstWork?.cancel()
        pendingBurstWork = nil
        pendingOutputBurst = false
        pendingInputBurst = false
        pendingOutputAppsBurst = false
        pendingOutputVolumeWork?.cancel()
        pendingOutputVolumeWork = nil
    }

    private func notifyOutputVolumeChange() {
        guard pendingOutputVolumeWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingOutputVolumeWork = nil
            Task { @MainActor [weak self] in self?.onOutputVolumeChange() }
        }
        pendingOutputVolumeWork = work
        queue.async(execute: work)
    }

    private func scheduleBurstFlushIfNeeded() {
        guard pendingBurstWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingBurstWork = nil
            let flushOutput = self.pendingOutputBurst
            let flushInput = self.pendingInputBurst
            let flushOutputApps = self.pendingOutputAppsBurst
            self.pendingOutputBurst = false
            self.pendingInputBurst = false
            self.pendingOutputAppsBurst = false
            guard flushOutput || flushInput || flushOutputApps else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if flushOutput { self.onOutputChange() }
                if flushInput { self.onInputChange() }
                if flushOutputApps { self.onOutputAppsChange() }
            }
        }
        pendingBurstWork = work
        queue.asyncAfter(deadline: .now() + Self.burstCoalesceDelay, execute: work)
    }

    private func scheduleCoalescedChange(for direction: AudioDeviceDirection) {
        switch direction {
        case .output: pendingOutputBurst = true
        case .input: pendingInputBurst = true
        }
        scheduleBurstFlushIfNeeded()
    }

    private func notifyChange(for direction: AudioDeviceDirection) {
        switch direction {
        case .output: pendingOutputBurst = false
        case .input: pendingInputBurst = false
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch direction {
            case .input:
                self.onInputChange()
            case .output:
                self.onOutputChange()
            }
        }
    }

    private func scheduleCoalescedOutputAppsChange() {
        pendingOutputAppsBurst = true
        scheduleBurstFlushIfNeeded()
    }

    private func systemAddress(selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

private struct AudioDeviceIdentity {
    let name: String
    let manufacturer: String?
    let modelUID: String?
    let deviceUID: String?
    let transportType: UInt32?

    var searchableText: String {
        [name, manufacturer, modelUID, deviceUID]
            .compactMap(\.self)
            .joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
    }

    var manufacturerText: String {
        (manufacturer ?? "")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
    }

    var isMacMixInternalMixer: Bool {
        searchableText.containsAny(["macmix mixer", "macmix音乐"])
    }
}

private extension String {
    func containsAny(_ needles: [String]) -> Bool {
        needles.contains { contains($0) }
    }
}

// HAL calls can block on the audio server. Keep them on one dedicated queue;
// AudioModel coalesces slider edits while an operation is in flight.
nonisolated struct OutputVolumeSnapshot: Sendable {
    let volume: Double?
    let isMuted: Bool
}

nonisolated final class OutputVolumeController: Sendable {
    private let queue = DispatchQueue(label: "MacMix.OutputVolume", qos: .userInitiated)

    func update(deviceID: AudioObjectID, volume: Double?, muted: Bool?) async -> OutputVolumeSnapshot? {
        await withCheckedContinuation { continuation in
            queue.async {
                let hardware = CoreAudioHardware()
                guard hardware.defaultDeviceID(for: .output) == deviceID else {
                    continuation.resume(returning: nil)
                    return
                }
                if let volume, !hardware.setVolume(volume, for: deviceID, direction: .output) {
                    continuation.resume(returning: nil)
                    return
                }
                var observedMute = hardware.isMuted(for: deviceID, direction: .output) ?? false
                let requestedMute = volume.map { $0 == 0 ? true : (muted ?? false) } ?? muted
                if let muted = requestedMute, observedMute != muted {
                    hardware.setMuted(muted, for: deviceID, direction: .output)
                    observedMute = hardware.isMuted(for: deviceID, direction: .output) ?? observedMute
                }
                continuation.resume(returning: OutputVolumeSnapshot(
                    volume: hardware.volume(for: deviceID, direction: .output),
                    isMuted: observedMute
                ))
            }
        }
    }
}

