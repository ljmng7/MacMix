//
//  AutoDuckingPage.swift
//  MacMix
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AutoDuckingPage: View {
    let store: AutoDuckingStore
    let outputApps: OutputAppsState
    let hasStudioAccess: Bool
    var minWidth: CGFloat = ControlPanelLayout.detailMinWidth
    @ThemeAccentStorage private var accentColor

    init(audioModel: AudioModel, hasStudioAccess: Bool) {
        self.init(store: audioModel.autoDuckingStore, outputApps: audioModel.outputAppsState,
                  hasStudioAccess: hasStudioAccess)
    }

    init(store: AutoDuckingStore, outputApps: OutputAppsState, hasStudioAccess: Bool,
         minWidth: CGFloat = ControlPanelLayout.detailMinWidth) {
        self.store = store
        self.outputApps = outputApps
        self.hasStudioAccess = hasStudioAccess
        self.minWidth = minWidth
    }

    static let listTransitionAnimation = Animation.smooth(duration: 0.22)

    private var resolvedAccent: Color {
        accentColor.resolvedColor(hasStudioAccess: hasStudioAccess)
    }

    var body: some View {
        @Bindable var store = store

        Form {
            Section {
                microphoneTriggerToggle(store: store)
                    .disabled(!hasStudioAccess)
            } header: {
                if hasStudioAccess { Text("Trigger") } else { StudioPromptHeader(title: "Trigger") }
            }

            Section {
                Toggle(isOn: $store.isAppTriggerEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            "App Trigger",
                            comment: "Auto-ducking settings toggle title: lowers other apps while selected apps play sound."
                        )
                        Text(
                            "Automatically lowers other apps while selected apps play sound.",
                            comment: "Auto-ducking settings toggle subtitle explaining the app trigger."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)

                if store.isAppTriggerEnabled {
                    AutoDuckingAppListRows(
                        emptyTitle: "No trigger apps",
                        apps: store.triggerApps,
                        candidates: outputApps.apps,
                        accentColor: resolvedAccent,
                        onAdd: store.addTriggerApps,
                        onRemove: store.removeTriggerApp
                    )
                }
            }
            .disabled(!hasStudioAccess)

            if store.isMicrophoneTriggerEnabled || store.isAppTriggerEnabled {
                Section {
                    ControlPanelVolumeRow(
                        title: LocalizedStringKey("Lower To")
                    ) {
                        AutoDuckingVolumeSlider(
                            volume: $store.volume,
                            accentColor: resolvedAccent
                        )
                    }
                } header: {
                    Text(
                        "Lower",
                        comment: "Auto-ducking settings section header above the Lower To volume slider."
                    )
                }
                .disabled(!hasStudioAccess)

                Section {
                    AutoDuckingAppListRows(
                        emptyTitle: "No ignored apps",
                        apps: store.ignoredApps,
                        candidates: outputApps.apps,
                        accentColor: resolvedAccent,
                        onAdd: store.addIgnoredApps,
                        onRemove: store.removeIgnoredApp
                    )
                } header: {
                    Text(
                        "Ignored Apps",
                        comment: "Auto-ducking settings list title: apps that are never lowered and whose microphone use does not lower other apps."
                    )
                }
                .disabled(!hasStudioAccess)
            }
        }
        .formStyle(.grouped)
        .animation(Self.listTransitionAnimation, value: store.isMicrophoneTriggerEnabled)
        .animation(Self.listTransitionAnimation, value: store.isAppTriggerEnabled)
        .frame(
            minWidth: minWidth,
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .navigationTitle("Audio Focus")
    }

    @ViewBuilder
    private func microphoneTriggerToggle(store: AutoDuckingStore) -> some View {
        @Bindable var store = store
        Toggle(isOn: $store.isMicrophoneTriggerEnabled) {
            VStack(alignment: .leading, spacing: 3) {
                Text(
                    "Microphone Trigger",
                    comment: "Auto-ducking settings toggle title: lowers other apps while the microphone is in use."
                )
                Text(
                    "Automatically lowers other apps while the microphone is in use.",
                    comment: "Auto-ducking settings toggle subtitle explaining the microphone trigger."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.switch)
    }
}

private struct AutoDuckingVolumeSlider: View {
    @Binding var volume: Double
    let accentColor: Color
    @State private var lastNonZeroVolume = AutoDuckingStore.defaultVolume

    private var isMuted: Bool {
        volume <= 0.0001
    }

    private var stepIndex: Int {
        Int((volume * 20).rounded())
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: toggleMute) {
                DrawSwapSymbol(name: isMuted ? "speaker.slash.fill" : "speaker.fill") {
                    SliderSymbol(name: $0, isMuted: isMuted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(TouchTargetButtonStyle(insets: EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 5)))
            .help(isMuted ? String(localized: "Unmute") : String(localized: "Mute"))
            .accessibilityLabel(
                MuteAccessibility.label(
                    isMuted: isMuted,
                    name: String(localized: "Lower To", comment: "Auto-ducking settings slider label: the percentage of their own volume that other apps keep while lowered.")
                )
            )

            // Snap to 5% steps in the binding without passing `step:`, so macOS 14/15
            // keeps the filled round-knob volume slider instead of 19 legacy tick marks.
            Slider(
                value: Binding(
                    get: { volume },
                    set: { newValue in
                        let snapped = (newValue * 20).rounded() / 20
                        let clamped = min(
                            max(snapped, AutoDuckingStore.volumeRange.lowerBound),
                            AutoDuckingStore.volumeRange.upperBound
                        )
                        if clamped > 0.0001 {
                            lastNonZeroVolume = clamped
                        }
                        volume = clamped
                    }
                ),
                in: AutoDuckingStore.volumeRange
            )
            .tint(isMuted ? MacMixTint.gray : accentColor)
            .sensoryFeedback(.levelChange, trigger: stepIndex)
            .accessibilityLabel(
                Text(
                    "Lower To",
                    comment: "Auto-ducking settings slider label: the percentage of their own volume that other apps keep while lowered."
                )
            )

            SliderSymbol(name: "speaker.wave.3.fill")

            PercentageText(value: volume)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 28)
        .onAppear {
            if volume > 0.0001 {
                lastNonZeroVolume = volume
            }
        }
    }

    private func toggleMute() {
        if isMuted {
            volume = lastNonZeroVolume > 0.0001 ? lastNonZeroVolume : AutoDuckingStore.defaultVolume
        } else {
            lastNonZeroVolume = volume
            volume = 0
        }
    }
}

private struct AutoDuckingAppListRows: View {
    let emptyTitle: LocalizedStringKey
    let apps: [AutoDuckingApp]
    let candidates: [AudioAppState]
    let accentColor: Color
    let onAdd: ([AutoDuckingApp]) -> Void
    let onRemove: (AutoDuckingApp) -> Void
    @State private var emptyAddAnchor: NSView?
    @State private var chooseButtonAnchor: NSView?
    @Environment(\.usesCompactSettingsLayout) private var compactSettings

    var body: some View {
        if apps.isEmpty {
            HStack(spacing: 10) {
                EmptyRow(iconName: "app.dashed", title: emptyTitle)

                Button {
                    presentAddMenu(from: emptyAddAnchor)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(accentColor, in: Circle())
                }
                .buttonStyle(TouchTargetButtonStyle())
                .background { SceneWindowAnchor { emptyAddAnchor = $0 } }
                .accessibilityLabel(Text("Add App", comment: "Auto-ducking settings button that adds an app to a list."))
                .help(Text("Add App", comment: "Auto-ducking settings button that adds an app to a list."))
            }
            .padding(.vertical, 1)
            .transition(.opacity)
        } else {
            ForEach(apps) { app in
                HStack(spacing: 10) {
                    AppIcon(image: icon(for: app), isMuted: false)
                    Text(verbatim: app.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    Button {
                        withAnimation(AutoDuckingPage.listTransitionAnimation) {
                            onRemove(app)
                        }
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(.red, in: Circle())
                    }
                    .buttonStyle(TouchTargetButtonStyle())
                    .accessibilityLabel(Text("Remove", comment: "Auto-ducking settings button that removes an app from a list."))
                    .help(Text("Remove", comment: "Auto-ducking settings button that removes an app from a list."))
                }
                .padding(.vertical, 3)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }

        Button("Choose Other App…") {
            presentAddMenu(from: chooseButtonAnchor)
        }
        .foregroundStyle(.primary)
        .tint(.secondary)
        .background { SceneWindowAnchor { chooseButtonAnchor = $0 } }
    }

    private var availableCandidates: [AudioAppState] {
        candidates.filter { candidate in
            !apps.contains { $0.id == candidate.id } && !candidate.bundleID.hasPrefix("pid.")
        }
    }

    private func icon(for app: AutoDuckingApp) -> NSImage? {
        candidates.first { $0.id == app.id }?.icon ?? AutoDuckingStore.icon(for: app.bundleID)
    }

    private func presentAddMenu(from anchor: NSView?) {
        guard let anchor else {
            chooseApps(in: nil)
            return
        }

        let target = AutoDuckingAppMenuTarget()
        let menu = NSMenu()
        menu.autoenablesItems = false
        let available = availableCandidates

        for app in available {
            let item = target.makeItem(title: app.name) {
                withAnimation(AutoDuckingPage.listTransitionAnimation) {
                    onAdd([AutoDuckingApp(bundleID: app.bundleID, name: app.name)])
                }
            }
            if let icon = (app.icon ?? AutoDuckingStore.icon(for: app.bundleID))?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
                if #available(macOS 27.0, *) {
                    item.preferredImageVisibility = .visible
                }
            }
            menu.addItem(item)
        }

        if !available.isEmpty {
            menu.addItem(.separator())
        }

        let chooseTitle = String(localized: "Choose Other App…")
        let window = anchor.window
        let chooseItem = target.makeItem(title: chooseTitle) {
            chooseApps(in: window)
        }
        if compactSettings {
            chooseItem.isEnabled = false
        }
        menu.addItem(chooseItem)

        let origin = NSPoint(
            x: 0,
            y: anchor.isFlipped ? anchor.bounds.maxY + 4 : anchor.bounds.minY - 4
        )
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: origin, in: anchor)
        }
    }

    private func chooseApps(in window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            withAnimation(AutoDuckingPage.listTransitionAnimation) {
                onAdd(panel.urls.compactMap(AutoDuckingStore.app(at:)))
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }
}

@MainActor
private final class AutoDuckingAppMenuTarget: NSObject {
    private var actions: [Int: () -> Void] = [:]
    private var nextTag = 1

    func makeItem(title: String, action: @escaping () -> Void) -> NSMenuItem {
        let tag = nextTag
        nextTag += 1
        actions[tag] = action
        let item = NSMenuItem(title: title, action: #selector(handleSelection(_:)), keyEquivalent: "")
        item.target = self
        item.tag = tag
        return item
    }

    @objc private func handleSelection(_ sender: NSMenuItem) {
        actions[sender.tag]?()
    }
}
