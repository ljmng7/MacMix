import SwiftUI
import CoreAudio
import MacMixStudio

struct AppAudioSectionHeader: View {
    let title: Text
    /// `nil` shows a plain title for a section that cannot collapse.
    let isExpanded: Binding<Bool>?

    var body: some View {
        if let isExpanded {
            collapsibleHeader(isExpanded)
                .panelRevealRow()
        } else {
            title.font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                .panelRevealRow()
        }
    }

    private func collapsibleHeader(_ isExpanded: Binding<Bool>) -> some View {
        Button { isExpanded.wrappedValue.toggle() } label: {
            HStack(spacing: 8) {
                title.font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                DisclosureChevron(isExpanded: isExpanded.wrappedValue)
                    .frame(width: 18, height: 18)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(TouchTargetButtonStyle(insets: EdgeInsets(), highlightsPress: true))
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded.wrappedValue ? Text("Expanded") : Text("Collapsed"))
    }
}

struct AppOutputRoutingPicker: View {
    let app: AudioAppState
    let audioModel: AudioModel
    var layout: AppVolumeRowLayout = .compact
    @Environment(\.hasStudioAccess) private var hasStudioAccess
    private var store: AppOutputRoutingStore { audioModel.outputRoutingStore }
    private var selected: [AppOutputDestination] { store.destinations(for: app.bundleID) }
    private var outputState: OutputAudioState { audioModel.outputState }

    var body: some View {
        let selected = self.selected
        let devices = outputState.topology.devices.filter(\.isRoutingDevice)
        let rows = outputState.orderedRows(for: devices)
        let idleReceivers = outputState.idleAirPlayReceivers
        let offline = offlineDestinations(selected, devices: devices, idleReceivers: idleReceivers)

        VStack(alignment: .leading, spacing: 10) {
            FollowSystemOutputButton(isSelected: selected.isEmpty) { audioModel.followSystemOutput(for: app) }
                .panelRevealRow()
            if layout == .compact { Divider().panelRevealRow() }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(rows) { row in
                    switch row {
                    case let .device(device):
                        let destination = destination(for: device)
                        let live = outputState.topology.level(for: device)?.applying(to: device) ?? device
                        RoutedOutputDeviceRow(device: device, volumeState: audioModel.routedDeviceVolumes.state(for: live),
                            audioModel: audioModel, layout: layout,
                            isSelected: selected.contains { $0.matches(destination) }, hasAccess: hasStudioAccess,
                            onSelection: { audioModel.setOutputDestination(destination, selected: $0, for: app) })
                            .panelRevealRow()
                    case let .nearby(accessory):
                        if let saved = outputState.selectedDestination(for: accessory, in: selected) {
                            offlineDestinationRow(saved).panelRevealRow()
                        } else {
                            NearbyAccessoryRow(accessory: accessory, state: outputState) {
                                audioModel.connectNearbyAccessory($0, for: app)
                            }
                            .disabled(!hasStudioAccess)
                        }
                    case let .airPlay(receiver):
                        AirPlayReceiverRow(
                            receiver: receiver,
                            startControlCenterConnection: audioModel.startAirPlayConnectionThroughControlCenter
                        ) {
                            audioModel.routeAirPlayReceiverOnceConnected(receiver, for: app)
                        }
                        .disabled(!hasStudioAccess)
                    }
                }
                ForEach(idleReceivers, id: \.selectionID) { receiver in
                    let destination = idleDestination(for: receiver)
                    let isSelected = selected.contains { $0.matches(destination) }
                    RoutedOutputDeviceRow(device: receiver, volumeState: audioModel.routedDeviceVolumes.state(for: receiver),
                        audioModel: audioModel, layout: layout, isSelected: isSelected, hasAccess: hasStudioAccess,
                        onSelection: { select in
                            if select {
                                audioModel.connectAirPlayReceiver(receiver, for: app)
                            } else {
                                audioModel.setOutputDestination(destination, selected: false, for: app)
                            }
                        })
                        .panelRevealRow()
                }
                ForEach(offline) { device in
                    offlineDestinationRow(device).panelRevealRow()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if idleReceivers.isEmpty,
               outputState.topology.devices.contains(where: {
                   $0.transportType == kAudioDeviceTransportTypeAirPlay && $0.selectedDataSourceIDs?.isEmpty == true
               }) {
                Text("AirPlay uses the receivers connected in the system output selector.", tableName: "AppOutputRouting")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .panelRevealRow()
            }
            if store.applyFailed {
                Button { audioModel.retryAppOutputRouting() } label: {
                    Text("Retry", tableName: "AppOutputRouting")
                }
                .panelRevealRow()
            }
        }
        .controlSize(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func destination(for device: AudioDevice) -> AppOutputDestination {
        AppOutputDestination(uid: device.uid, name: device.name, dataSourceIDs: device.selectedDataSourceIDs)
    }

    private func offlineDestinations(_ selected: [AppOutputDestination], devices: [AudioDevice],
                                     idleReceivers: [AudioDevice]) -> [AppOutputDestination] {
        guard !selected.isEmpty else { return [] }
        let available = devices.map(destination(for:))
        let idle = idleReceivers.map(idleDestination(for:))
        let nearby = outputState.nearbyAccessories
        return selected.filter { saved in
            !available.contains(where: saved.matches) && !idle.contains(where: saved.matches)
                && !nearby.contains { outputState.selectedDestination(for: $0, in: [saved]) != nil }
        }
    }

    // Selecting an idle receiver connects it, after which it is this exact route.
    private func idleDestination(for receiver: AudioDevice) -> AppOutputDestination {
        AppOutputDestination(uid: receiver.uid, name: receiver.name, dataSourceIDs: receiver.dataSourceID.map { [$0] })
    }

    private func offlineDestinationRow(_ device: AppOutputDestination) -> some View {
        HStack(spacing: 8) {
            Button {
                audioModel.setOutputDestination(device,
                    selected: !selected.contains { $0.id == device.id }, for: app)
            } label: {
                HStack(spacing: 12) {
                    DeviceIcon(symbolName: "speaker.slash", systemIcon: nil, isCurrent: true)
                    SceneFadingName(name: device.name, maximumWidth: layout == .compact ? 72 : 150)
                        .font(.body.weight(.medium))
                        .frame(width: layout == .compact ? 72 : 150, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasStudioAccess)
            .accessibilityLabel(Text(device.name))
            .accessibilityAddTraits(.isSelected)
            AppMixVolumeSlider(value: .constant(0), maximumVolume: 1, layout: layout)
                .disabled(true)
                .accessibilityLabel(Text(device.name))
                .accessibilityValue(Text("Offline", tableName: "AppOutputRouting"))
            Text(verbatim: "—").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
        .frame(minHeight: 28)
        .help(String(localized: "Offline", table: "AppOutputRouting"))
    }
}

private struct RoutedOutputDeviceRow: View {
    let device: AudioDevice
    let volumeState: RoutedDeviceVolumeState
    let audioModel: AudioModel
    let layout: AppVolumeRowLayout
    let isSelected: Bool
    let hasAccess: Bool
    let onSelection: (Bool) -> Void
    private var volume: Double? {
        audioModel.outputState.topology.currentDevice?.uid == device.uid
            ? audioModel.outputState.systemVolume : volumeState.volume
    }

    var body: some View {
        RoutedOutputControls(device: device, layout: layout, isSelected: isSelected,
                             hasAccess: hasAccess, onSelection: onSelection, volume: volume) {
            audioModel.routedDeviceVolumes.setVolume($0, device: device)
        }
    }
}

struct RoutedOutputControls: View {
    let device: AudioDevice
    let layout: AppVolumeRowLayout
    var compactNameWidth: CGFloat = 72
    let isSelected: Bool
    let hasAccess: Bool
    let onSelection: (Bool) -> Void
    let volume: Double?
    let onVolumeChange: (Double) -> Void
    @State private var restoreAnimationTrigger = 0
    @ThemeAccentStorage private var accentColor

    private var canAdjust: Bool { hasAccess && isSelected && volume != nil }
    private var nameWidth: CGFloat { layout == .compact ? compactNameWidth : 150 }

    var body: some View {
        HStack(spacing: 8) {
            Button { onSelection(!isSelected) } label: {
                HStack(spacing: 12) {
                    DeviceIcon(symbolName: device.iconName, systemIcon: device.systemIcon, isCurrent: isSelected)
                    SceneFadingName(name: device.name, maximumWidth: nameWidth)
                        .font(.body.weight(.medium))
                        .frame(width: nameWidth, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasAccess)
            .help(device.name)
            .accessibilityLabel(Text(device.name))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            AppMixVolumeSlider(value: Binding(get: { volume ?? 0 }, set: { value in
                guard canAdjust else { return }
                onVolumeChange(value)
            }), maximumVolume: 1, layout: layout,
               tint: accentColor.resolvedColor(hasStudioAccess: hasAccess),
               restoreAnimationTrigger: restoreAnimationTrigger)
                .disabled(!canAdjust)
                .accessibilityLabel(Text(device.name))
            MixVolumeRestoreControl(value: volume ?? 0) {
                guard canAdjust else { return }
                restoreAnimationTrigger &+= 1
                onVolumeChange(1)
            }
            .disabled(!canAdjust)
        }
        .frame(minHeight: 28)
    }
}


struct FollowSystemOutputButton: View {
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                DeviceIcon(symbolName: "wave.3.forward", systemIcon: nil, isCurrent: isSelected)
                Text("Follow system output", tableName: "AppOutputRouting")
                    .font(.body.weight(.medium))
                Spacer()
            }
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
