//
//  AutoDuckingPage.swift
//  MacMix
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AutoDuckingPage: View {
    let audioModel: AudioModel
    let hasStudioAccess: Bool

    var body: some View {
        @Bindable var store = audioModel.autoDuckingStore

        Form {
            Section {
                Toggle(isOn: $store.isMicrophoneTriggerEnabled) {
                    Text(
                        "Lower Other Apps While the Microphone Is in Use",
                        comment: "Auto-ducking settings toggle: lowers all other apps while any app records from the microphone, such as during a call."
                    )
                }
                .toggleStyle(.switch)

                Toggle(isOn: $store.isAppTriggerEnabled) {
                    Text(
                        "Lower Other Apps While Selected Apps Play Sound",
                        comment: "Auto-ducking settings toggle: lowers all other apps while one of the user's chosen trigger apps plays audio."
                    )
                }
                .toggleStyle(.switch)

                if store.isAppTriggerEnabled {
                    AutoDuckingAppList(
                        title: Text(
                            "Trigger Apps",
                            comment: "Auto-ducking settings list title: apps that lower other apps while they play sound."
                        ),
                        emptyTitle: "No trigger apps",
                        apps: store.triggerApps,
                        candidates: audioModel.outputAppsState.apps,
                        onAdd: store.addTriggerApps,
                        onRemove: store.removeTriggerApp
                    )
                }

                if store.isMicrophoneTriggerEnabled || store.isAppTriggerEnabled {
                    AutoDuckingVolumeSlider(volume: $store.volume)
                    AutoDuckingAppList(
                        title: Text(
                            "Ignored Apps",
                            comment: "Auto-ducking settings list title: apps that are never lowered and whose microphone use does not lower other apps."
                        ),
                        emptyTitle: "No ignored apps",
                        apps: store.ignoredApps,
                        candidates: audioModel.outputAppsState.apps,
                        onAdd: store.addIgnoredApps,
                        onRemove: store.removeIgnoredApp
                    )
                }
            } header: {
                HStack(spacing: 6) {
                    Text(
                        "Audio Focus",
                        comment: "Title of the page that automatically lowers other apps during calls or while selected apps play sound."
                    )
                    Edition.shared.studioPrompt(.requirementBadge)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } footer: {
                Text(
                    "Other apps play at this share of their own volume. Apps using the microphone, trigger apps, and ignored apps keep their volume. Volumes return shortly after the microphone or trigger app goes quiet.",
                    comment: "Footer under the auto-ducking settings. The share refers to the Lower To percentage slider."
                )
            }
            .disabled(!hasStudioAccess)
        }
        .formStyle(.grouped)
        .animation(.smooth(duration: 0.2), value: store.isMicrophoneTriggerEnabled)
        .animation(.smooth(duration: 0.2), value: store.isAppTriggerEnabled)
    }
}

private struct AutoDuckingVolumeSlider: View {
    @Binding var volume: Double

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                Slider(
                    value: Binding(
                        get: { volume },
                        // Snap to 5 % steps without drawing a tick mark per step.
                        set: { volume = ($0 * 20).rounded() / 20 }
                    ),
                    in: AutoDuckingStore.volumeRange
                )
                .frame(minWidth: 120, maxWidth: 200)
                Text(volume, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
        } label: {
            Text(
                "Lower To",
                comment: "Auto-ducking settings slider label: the percentage of their own volume that other apps keep while lowered."
            )
        }
    }
}

private struct AutoDuckingAppList: View {
    let title: Text
    let emptyTitle: LocalizedStringKey
    let apps: [AutoDuckingApp]
    let candidates: [AudioAppState]
    let onAdd: ([AutoDuckingApp]) -> Void
    let onRemove: (AutoDuckingApp) -> Void
    @State private var pickerAnchor: NSView?

    var body: some View {
        LabeledContent {
            Menu {
                let available = candidates.filter { candidate in
                    !apps.contains { $0.id == candidate.id } && !candidate.bundleID.hasPrefix("pid.")
                }
                ForEach(available) { app in
                    Button {
                        onAdd([AutoDuckingApp(bundleID: app.bundleID, name: app.name)])
                    } label: {
                        Label {
                            Text(verbatim: app.name)
                        } icon: {
                            if let icon = app.icon { Image(nsImage: icon) }
                        }
                    }
                }
                if !available.isEmpty { Divider() }
                Button("Choose Other App…") { chooseApps() }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(Text("Add App", comment: "Auto-ducking settings button that adds an app to a list."))
            .help(Text("Add App", comment: "Auto-ducking settings button that adds an app to a list."))
        } label: {
            title
        }
        .background(SceneWindowAnchor { pickerAnchor = $0 })

        if apps.isEmpty {
            EmptyRow(iconName: "app.dashed", title: emptyTitle)
                .padding(.vertical, 1)
        } else {
            ForEach(apps) { app in
                HStack(spacing: 10) {
                    AppIcon(image: icon(for: app), isMuted: false)
                    Text(verbatim: app.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    Button {
                        onRemove(app)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 16))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Remove", comment: "Auto-ducking settings button that removes an app from a list."))
                    .help(Text("Remove", comment: "Auto-ducking settings button that removes an app from a list."))
                }
                .padding(.vertical, 3)
            }
        }
    }

    private func icon(for app: AutoDuckingApp) -> NSImage? {
        candidates.first { $0.id == app.id }?.icon ?? AutoDuckingStore.icon(for: app.bundleID)
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            onAdd(panel.urls.compactMap(AutoDuckingStore.app(at:)))
        }
        if let window = pickerAnchor?.window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }
}
