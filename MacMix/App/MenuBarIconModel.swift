//
//  MenuBarIconModel.swift
//  MacMix
//

import CoreAudio
import Foundation
import Observation

enum MenuBarIconStyle: String, CaseIterable, Identifiable {
    case volume
    case macMix
    case outputDevice
    case scene

    var id: String { rawValue }

    var previewAssetName: String {
        switch self {
        case .volume: "MenuBarIconPreviewVolume"
        case .macMix: "MenuBarIconPreviewMacMix"
        case .outputDevice: "MenuBarIconPreviewOutput"
        case .scene: "MenuBarIconPreviewScene"
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .volume: "Volume"
        case .macMix: LocalizedStringResource("MacMix", defaultValue: "MacMix")
        case .outputDevice: "Output Device"
        case .scene: "Scene"
        }
    }
}

extension AudioDevice {
    /// Built-in Mac speakers fall back to the default volume icon in Output Device mode,
    /// while wired headphones on the built-in jack keep their headphone symbol.
    var isBuiltInSpeaker: Bool {
        transportType == kAudioDeviceTransportTypeBuiltIn
            && iconName == MacBuiltInSpeakerIcon.currentSymbol
    }
}

@MainActor
@Observable
final class MenuBarIconModel {
    private static let legacyShowsMenuBarSceneKey = "MacMix.AudioScenes.ShowsMenuBarScene"
    private static let transientDisplayDuration = MenuBarPanelCoordinator.inactivityDuration
    private static let sceneOutputSuppressionWindow: Duration = .milliseconds(900)

    private let defaults: UserDefaults
    private var syncLegacyScenePreference: ((Bool) -> Void)?
    @ObservationIgnored private var transientResetTask: Task<Void, Never>?
    @ObservationIgnored private var lastSceneSwitchInstant: ContinuousClock.Instant?

    var style: MenuBarIconStyle {
        didSet {
            guard style != oldValue else { return }
            defaults.set(style.rawValue, forKey: MenuBarPreference.iconStyle)
            let showsScene = (style == .scene)
            defaults.set(showsScene, forKey: Self.legacyShowsMenuBarSceneKey)
            syncLegacyScenePreference?(showsScene)
            clearTransientIcon()
        }
    }

    var dynamicallySwitchesIcon: Bool {
        didSet {
            guard dynamicallySwitchesIcon != oldValue else { return }
            defaults.set(dynamicallySwitchesIcon, forKey: MenuBarPreference.dynamicallySwitchesIcon)
            if !dynamicallySwitchesIcon {
                clearTransientIcon()
            }
        }
    }

    private(set) var transientIcon: MenuBarIcon?

    init(defaults: UserDefaults = .standard, syncLegacyScenePreference: ((Bool) -> Void)? = nil) {
        self.defaults = defaults
        self.syncLegacyScenePreference = syncLegacyScenePreference

        if let raw = defaults.string(forKey: MenuBarPreference.iconStyle),
           let stored = MenuBarIconStyle(rawValue: raw) {
            style = stored
        } else if defaults.bool(forKey: Self.legacyShowsMenuBarSceneKey) {
            // Inherit the retired Scenes setting when upgrading.
            style = .scene
        } else {
            style = .volume
        }
        dynamicallySwitchesIcon = defaults.bool(forKey: MenuBarPreference.dynamicallySwitchesIcon)
    }

    func updateStudioAccess(_ enabled: Bool) {
        if !enabled {
            clearTransientIcon()
        }
    }

    func notifyOutputDeviceChanged(to device: AudioDevice, hasStudioAccess: Bool) {
        guard hasStudioAccess, dynamicallySwitchesIcon else { return }
        // Ignore the output route change caused by a scene activation that just ran.
        if let lastSceneSwitchInstant,
           ContinuousClock.now - lastSceneSwitchInstant < Self.sceneOutputSuppressionWindow {
            return
        }
        presentTransientIcon(.symbol(device.iconName))
    }

    func notifySceneSwitched(symbol: String, hasStudioAccess: Bool) {
        guard hasStudioAccess, dynamicallySwitchesIcon else { return }
        lastSceneSwitchInstant = .now
        presentTransientIcon(.symbol(symbol))
    }

    func resolvedIcon(
        outputState: OutputAudioState,
        currentOutput: AudioDevice?,
        activeSceneSymbol: String?,
        hasStudioAccess: Bool
    ) -> MenuBarIcon {
        var defaultVolumeIcon: MenuBarIcon {
            let volume = outputState.systemVolume ?? 1
            return .volume(outputState.isSystemMuted || volume <= 0.001 ? .mute : MediaVolumeLevel(volume: volume))
        }

        guard hasStudioAccess else {
            return defaultVolumeIcon
        }

        if let transientIcon {
            return transientIcon
        }

        switch style {
        case .volume:
            return defaultVolumeIcon
        case .macMix:
            return .macMix
        case .outputDevice:
            guard let currentOutput, !currentOutput.isBuiltInSpeaker else {
                return defaultVolumeIcon
            }
            return .symbol(currentOutput.iconName)
        case .scene:
            guard let activeSceneSymbol else {
                return defaultVolumeIcon
            }
            return .symbol(activeSceneSymbol)
        }
    }

    private func presentTransientIcon(_ icon: MenuBarIcon) {
        transientResetTask?.cancel()
        transientIcon = icon
        transientResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.transientDisplayDuration)
            guard !Task.isCancelled else { return }
            self?.transientIcon = nil
            self?.transientResetTask = nil
        }
    }

    private func clearTransientIcon() {
        transientResetTask?.cancel()
        transientResetTask = nil
        transientIcon = nil
    }
}
