import AppKit
import SwiftUI
import Observation
import UniformTypeIdentifiers

/// The editor only needs device snapshots and scene actions. Its data source
/// owns any side effects of applying edits, including audio and shortcuts.
@MainActor
protocol SceneAudioSource: AnyObject {
    var sceneStore: AudioSceneStore { get }
    var sceneShortcuts: SceneShortcutController { get }
    var outputState: OutputAudioState { get }
    var inputState: InputAudioState { get }
    var outputAppsState: OutputAppsState { get }
    var currentOutputDevice: AudioDevice? { get }
    var currentInputDevice: AudioDevice? { get }
    var activeSceneID: UUID? { get }
    func changeSceneShortcut(_ modifiers: SceneShortcutModifiers)
    func deleteScene(_ id: UUID)
    func toggleScene(_ id: UUID)
    func selectScene(_ id: UUID?, resynchronizesListeningMode: Bool)
    func applySceneEdits(_ scene: AudioScenePreset, previous: AudioScenePreset) -> Bool
    func sceneDevicePreset(_ device: AudioDevice, direction: AudioDeviceDirection) -> AudioSceneDevice
    func toggleAppMute(_ app: AudioAppState)
    func setAppVolume(_ volume: Double, for app: AudioAppState)
}

extension AudioModel: SceneAudioSource {}

struct AudioScenesPage: View {
    let audioModel: any SceneAudioSource
    let isStudioEnabled: Bool
    private let externalEditingSceneID: Binding<UUID?>?
    private var store: AudioSceneStore { audioModel.sceneStore }

    init(
        audioModel: any SceneAudioSource,
        isStudioEnabled: Bool,
        initialSceneID: UUID? = nil,
        editingSceneID: Binding<UUID?>? = nil
    ) {
        self.audioModel = audioModel
        self.isStudioEnabled = isStudioEnabled
        self.externalEditingSceneID = editingSceneID
        _localEditingSceneID = State(initialValue: editingSceneID?.wrappedValue ?? initialSceneID)
    }

    @State private var creationDraft: SceneCreationDraft?
    @State private var localEditingSceneID: UUID?
    @State private var pendingDeleteID: UUID?
    @State private var movesForward = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.usesCompactSettingsLayout) private var compactSettings
    @ThemeAccentStorage private var accent

    private var currentEditingSceneID: UUID? {
        externalEditingSceneID?.wrappedValue ?? localEditingSceneID
    }

    var body: some View {
        ZStack {
            Group {
                if !isStudioEnabled {
                    Edition.shared.studioPrompt(.scenesPage)
                } else if let id = currentEditingSceneID, let index = store.presets.firstIndex(where: { $0.id == id }) {
                    AudioSceneEditor(scene: sceneBinding(id), sceneIndex: index, audio: audioModel,
                                     unavailableNames: missingDevices(store.presets[index]),
                                     allowsDelete: !compactSettings,
                                     onDelete: { pendingDeleteID = id })
                } else if store.labels.isEmpty {
                    GeometryReader { geometry in
                        Form {
                            Section {
                            } header: {
                                VStack(spacing: 18) {
                                    Image("app.3.stack.3d")
                                        .font(.system(size: 54, weight: .light))
                                        .foregroundStyle(.secondary)
                                    Text("Scene Presets").font(.title2.bold()).foregroundStyle(.primary)
                                    Text("Create your first scene").font(.body).foregroundStyle(.secondary)
                                    creationButton(size: 68).padding(.top, 10)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.top, max(32, geometry.size.height * 0.20))
                            }
                        }
                        .formStyle(.grouped)
                    }
                } else {
                    Form { SceneGeneralSettings(audio: audioModel) }
                        .formStyle(.grouped)
                }
            }
            .id(currentEditingSceneID)
            .transition(reduceMotion ? .opacity : .asymmetric(
                insertion: .modifier(active: ScenePageSlide(progress: 1, isInsertion: true),
                                     identity: ScenePageSlide(progress: 0, isInsertion: true)),
                removal: .modifier(active: ScenePageSlide(progress: 1, isInsertion: false),
                                   identity: ScenePageSlide(progress: 0, isInsertion: false))))
        }
        .environment(\.scenePageMovesForward, movesForward)
        .onChange(of: store.labels.map(\.id)) { _, ids in
            if let currentEditingSceneID, !ids.contains(currentEditingSceneID) { editScene(nil) }
        }
        .onChange(of: currentEditingSceneID) { oldID, newID in
            let oldIndex = store.presets.firstIndex(where: { $0.id == oldID }) ?? -1
            let newIndex = store.presets.firstIndex(where: { $0.id == newID }) ?? -1
            movesForward = newIndex > oldIndex
        }
        .animation(.smooth(duration: reduceMotion ? 0.16 : 0.32), value: currentEditingSceneID)
        .safeAreaInset(edge: .top, spacing: 0) {
            if isStudioEnabled && !store.labels.isEmpty {
                let editing = Binding(get: { currentEditingSceneID }, set: editScene)
                ZStack {
                    SceneSelectionBar(audio: audioModel, editing: editing,
                                      allowsDelete: !compactSettings,
                                      onDelete: { pendingDeleteID = $0 })
                    HStack {
                        SceneSettingsButton(selection: editing, color: accent.resolvedColor(hasStudioAccess: isStudioEnabled))
                            .allowsHitTesting(!compactSettings)
                        Spacer(minLength: 0)
                        creationButton(size: 36)
                            .allowsHitTesting(!compactSettings)
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 16)
                .zIndex(1)
            }
        }
        .sheet(item: $creationDraft) { draft in
            let color = accent.resolvedColor(hasStudioAccess: isStudioEnabled)
            SceneCreationSheet(scene: draft.scene, defaultName: draft.defaultName,
                               color: color, audio: audioModel, sceneIndex: draft.sceneIndex) { preset in
                creationDraft = nil
                guard isStudioEnabled, store.presets.count < AudioSceneStore.limit else { return }
                store.add(preset)
                editScene(preset.id)
            }
            .environment(\.hasStudioAccess, isStudioEnabled)
            .tint(color)
        }
        .modifier(SceneDeviceIconCache(audio: audioModel))
        .onChange(of: isStudioEnabled) { _, enabled in
            if !enabled {
                creationDraft = nil
                pendingDeleteID = nil
            }
        }
        .modifier(SceneDeletionConfirmation(audio: audioModel, pendingID: $pendingDeleteID))
        .navigationTitle("Scene")
        .tint(accent.resolvedColor(hasStudioAccess: isStudioEnabled))
    }

    @ViewBuilder
    private func creationButton(size: CGFloat) -> some View {
        if store.labels.count >= AudioSceneStore.limit {
            SceneLimitButton(size: size)
        } else {
            Button {
                let index = store.presets.count
                let preset = AudioScenePreset(
                    name: "",
                    symbol: AudioSceneAppearance.symbols.randomElement() ?? "headphones",
                    color: AudioSceneAppearance.colorIDs.randomElement() ?? "blue",
                    output: audioModel.currentOutputDevice.map { audioModel.sceneDevicePreset($0, direction: .output) },
                    input: audioModel.currentInputDevice.map { audioModel.sceneDevicePreset($0, direction: .input) }
                )
                creationDraft = SceneCreationDraft(
                    scene: preset,
                    defaultName: AudioScenePreset.defaultName(at: index),
                    sceneIndex: index
                )
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: size * 0.4, weight: .medium))
                    .frame(width: size, height: size)
                    .contentShape(Circle())
            }
            .buttonStyle(SceneActionButtonStyle(color: nil, circular: true))
            .modifier(SceneSurfaceShadow())
            .accessibilityLabel("New Scene")
            .disabled(!isStudioEnabled)
        }
    }

    private func editScene(_ id: UUID?) {
        let oldIndex = store.presets.firstIndex(where: { $0.id == currentEditingSceneID }) ?? -1
        let newIndex = store.presets.firstIndex(where: { $0.id == id }) ?? -1
        movesForward = newIndex > oldIndex
        if let externalEditingSceneID {
            externalEditingSceneID.wrappedValue = id
        } else {
            localEditingSceneID = id
        }
    }

    private func missingDevices(_ scene: AudioScenePreset) -> [String] {
        scene.unavailableDeviceNames(outputUIDs: audioModel.outputState.topology.uids,
                                     inputUIDs: audioModel.inputState.topology.uids)
    }

    private func sceneBinding(_ id: UUID) -> Binding<AudioScenePreset> {
        let fallback = store.presets.first { $0.id == id }!
        return Binding(get: { store.presets.first { $0.id == id } ?? fallback }, set: { updated in
            guard let index = store.presets.firstIndex(where: { $0.id == id }) else { return }
            let previous = store.presets[index]
            store.presets[index] = updated
            guard isStudioEnabled, store.selection == id, audioModel.activeSceneID == id,
                  missingDevices(updated).isEmpty,
                  !updated.hasSameAudioSettings(as: previous) else { return }
            if !audioModel.applySceneEdits(updated, previous: previous) { audioModel.selectScene(id, resynchronizesListeningMode: false) }
        })
    }
}

private struct SceneDeviceIconCache: ViewModifier {
    let audio: any SceneAudioSource

    func body(content: Content) -> some View {
        content
            .onChange(of: audio.outputState.topology.devices, initial: true) { _, devices in
                cacheDeviceIcons(devices, at: \.output)
            }
            .onChange(of: audio.inputState.topology.devices, initial: true) { _, devices in
                cacheDeviceIcons(devices, at: \.input)
            }
    }

    private func cacheDeviceIcons(_ devices: [AudioDevice], at keyPath: WritableKeyPath<AudioScenePreset, AudioSceneDevice?>) {
        let store = audio.sceneStore
        for index in store.presets.indices {
            guard var saved = store.presets[index][keyPath: keyPath],
                  let device = devices.first(where: { $0.uid == saved.uid }) else { continue }
            let symbolChanged = saved.iconName != device.iconName
            guard symbolChanged || (saved.systemIconData == nil && device.systemIcon != nil) else { continue }
            saved.iconName = device.iconName
            if let data = device.systemIcon?.tiffRepresentation {
                saved.systemIconData = data
            } else if symbolChanged {
                saved.systemIconData = nil
            }
            store.presets[index][keyPath: keyPath] = saved
        }
    }
}

private struct SceneCreationDraft: Identifiable {
    let scene: AudioScenePreset
    let defaultName: String
    let sceneIndex: Int
    var id: UUID { scene.id }
}

private struct ScenePageDirectionKey: EnvironmentKey {
    static let defaultValue = true
}

private extension EnvironmentValues {
    var scenePageMovesForward: Bool {
        get { self[ScenePageDirectionKey.self] }
        set { self[ScenePageDirectionKey.self] = newValue }
    }
}

// Keep the transition itself stable. Both the retained outgoing page and the
// incoming page read this switch's direction from their common parent.
private struct ScenePageSlide: AnimatableModifier {
    var progress: CGFloat
    let isInsertion: Bool
    @Environment(\.scenePageMovesForward) private var movesForward
    @Environment(\.displayScale) private var displayScale

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let direction: CGFloat = (movesForward == isInsertion) ? 1 : -1
        let pixel: CGFloat
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
            pixel = 0
        } else {
            pixel = 1 / displayScale
        }
        return content.visualEffect { effect, geometry in
            let offset = geometry.size.width * direction * progress
            // Settle the legacy form at its final origin before the transition is removed.
            return effect.offset(x: abs(offset) < pixel ? 0 : offset)
                .opacity(1 - progress)
        }
    }
}

private struct SceneGeneralSettings: View {
    let audio: any SceneAudioSource

    var body: some View {
        @Bindable var store = audio.sceneStore
        Section {
            Toggle("Show at Top of Panel", isOn: $store.showsInPanel)
            Toggle("Automatically Launch Mixed Apps", isOn: $store.launchesMixedApps)
            LabeledContent {
                ShortcutPicker(
                    title: "Shortcuts",
                    selection: Binding(
                        get: { SceneShortcutModifiers(rawValue: store.shortcutModifiers) ?? .controlOption },
                        set: { audio.changeSceneShortcut($0) }
                    ),
                    options: SceneShortcutModifiers.allCases,
                    ranges: ["0–9"]
                ) { modifiers in
                    modifiers == .disabled ? [] : modifiers.label.map(String.init)
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Shortcuts")
                    Text("1–9 activate scenes in order. 0 turns scenes off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("General")
        } footer: {
            if audio.sceneShortcuts.hasConflict {
                Text("These shortcuts are unavailable. Choose another combination.")
                    .font(.callout).foregroundStyle(.red)
            }
        }
        .toggleStyle(.switch)
    }
}

struct ScenePanelSelectionRow: View {
    let audio: any SceneAudioSource
    var edgeExtension: CGFloat = 16
    var compact = false
    @Environment(\.hasStudioAccess) private var hasStudioAccess
    @State private var pendingDeleteID: UUID?

    var body: some View {
        if hasStudioAccess && audio.sceneStore.showsInPanel && !audio.sceneStore.labels.isEmpty {
            SceneSelectionBar(audio: audio, onDelete: { pendingDeleteID = $0 })
                .padding(.horizontal, -edgeExtension)
                .padding(.vertical, 4)
                .environment(\.sceneButtonsAreCompact, compact)
                .modifier(SceneDeletionConfirmation(audio: audio, pendingID: $pendingDeleteID))
        }
    }
}

private struct SceneDeletionConfirmation: ViewModifier {
    let audio: any SceneAudioSource
    @Binding var pendingID: UUID?

    func body(content: Content) -> some View {
        content.confirmationDialog("Delete Scene?", isPresented: Binding(
            get: { pendingID != nil }, set: { if !$0 { pendingID = nil } }
        ), presenting: pendingID) { id in
            Button("Delete", role: .destructive) { audio.deleteScene(id) }
        }
    }
}

private struct SceneLimitButton: View {
    let size: CGFloat
    @State private var showsLimit = false

    var body: some View {
        SceneDisabledPlus(size: size)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
            .overlay {
                // The visible control is natively disabled; this separate target
                // only explains the limit and never invokes scene creation.
                Button { showsLimit = true } label: {
                    Color.clear.contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New Scene")
                .accessibilityHint("You can add up to 9 scenes!")
            }
            .popover(isPresented: $showsLimit, arrowEdge: .bottom) {
                Text("You can add up to 9 scenes!")
                    .multilineTextAlignment(.center)
                    .padding(16)
            }
    }
}

private struct SceneDisabledPlus: View {
    let size: CGFloat
    @State private var nativeSize = CGSize(width: 36, height: 36)

    var body: some View {
        Group {
            if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
                Button {} label: { glyph }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
            } else {
                Button {} label: {
                    Image(systemName: "plus")
                        .font(.system(size: size * 0.4, weight: .medium))
                        .frame(width: size, height: size)
                }
                .buttonStyle(SceneActionButtonStyle(color: nil, circular: true))
            }
        }
        .controlSize(.large)
        .disabled(true)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { nativeSize = $0 }
        .scaleEffect(x: size / max(nativeSize.width, 1),
                     y: size / max(nativeSize.height, 1))
        .frame(width: size, height: size)
    }

    private var glyph: some View {
        Image(systemName: "plus")
            .font(.system(size: size * 0.4, weight: .medium))
            // Cancel the surface scaling for the glyph, keeping the same 14.4 pt
            // symbol as the enabled 36 pt button while retaining native styling.
            .scaleEffect(x: nativeSize.width / size, y: nativeSize.height / size)
            .frame(width: 16, height: 16)
    }
}

private struct SceneButtonsCompactKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var sceneButtonsAreCompact: Bool {
        get { self[SceneButtonsCompactKey.self] }
        set { self[SceneButtonsCompactKey.self] = newValue }
    }
}

private struct SceneSettingsButton: View {
    @Binding var selection: UUID?
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { selection = nil } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .buttonStyle(SceneActionButtonStyle(color: selection == nil ? color : nil, circular: true))
        .modifier(SceneSelectionShadow(color: color, progress: selection == nil ? 1 : 0))
        .accessibilityLabel("Settings")
        .accessibilityAddTraits(selection == nil ? .isSelected : [])
        .help("Settings")
        .animation(.smooth(duration: reduceMotion ? 0.16 : 0.32), value: selection)
    }
}

private struct SceneSelectionBar: View {
    let audio: any SceneAudioSource
    // Only the editor owns a browsing selection. Panel clicks toggle the audio route.
    var editing: Binding<UUID?>? = nil
    var allowsDelete = true
    let onDelete: (UUID) -> Void
    @Environment(\.sceneButtonsAreCompact) private var compact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.displayScale) private var displayScale
    private var store: AudioSceneStore { audio.sceneStore }
    private var expandedID: UUID? {
        if let editing { return editing.wrappedValue }
        return store.appliedID
    }

    var body: some View {
        let animation = Animation.smooth(duration: reduceMotion ? 0.16 : 0.32)
        ScrollView(.horizontal) {
            Group {
                if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
                    GlassEffectContainer(spacing: 10) { HStack(spacing: 10) { buttons } }
                } else {
                    SceneButtonStripLayout(scale: displayScale) { buttons }
                }
            }
            .padding(.horizontal, editing == nil ? 18 : 54)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .frame(height: compact ? 54 : 60)
        .mask { SceneSelectionEdgeMask(hasActions: editing != nil).padding(.vertical, -24) }
        .animation(animation, value: expandedID)
        .animation(animation, value: store.appliedID)
        .animation(animation, value: store.labels.map(\.id))
    }

    private var buttons: some View {
        ForEach(Array(store.labels.enumerated()), id: \.element.id) { index, scene in
            SceneSelectionButton(name: scene.displayName(at: index), symbol: scene.symbol,
                                 color: SceneAppearance.color(scene.color),
                                 isSelected: expandedID == scene.id,
                                 isActive: store.appliedID == scene.id,
                                 progress: expandedID == scene.id ? 1 : 0,
                                 tintProgress: store.appliedID == scene.id ? 1 : 0) {
                if let editing { editing.wrappedValue = scene.id }
                else { audio.toggleScene(scene.id) }
            }
            .contextMenu {
                SceneToggleButton(audio: audio, id: scene.id)
                Button("Delete", systemImage: "trash", role: .destructive) { onDelete(scene.id) }
                    .disabled(!allowsDelete)
            }
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
    }
}

// Align shared edges instead of rounding the growing and shrinking labels separately.
private struct SceneButtonStripLayout: Layout {
    let scale: CGFloat
    private let spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let width = sizes.reduce(0) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * spacing
        return CGSize(width: (width * scale).rounded() / scale, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for view in subviews {
            let start = (x * scale).rounded() / scale
            x += view.sizeThatFits(.unspecified).width
            let end = (x * scale).rounded() / scale
            view.place(at: CGPoint(x: start, y: bounds.midY), anchor: .leading,
                       proposal: ProposedViewSize(width: end - start, height: bounds.height))
            x += spacing
        }
    }
}

private struct SceneSelectionEdgeMask: View {
    let hasActions: Bool

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let fadeEnd = min(hasActions ? 36 : 18, width / 3)
            let fadeStart = max(fadeEnd - 18, 0)
            LinearGradient(stops: [
                .init(color: .clear, location: fadeStart / width),
                .init(color: .black, location: fadeEnd / width),
                .init(color: .black, location: 1 - fadeEnd / width),
                .init(color: .clear, location: 1 - fadeStart / width)
            ], startPoint: .leading, endPoint: .trailing)
        }
    }
}

private struct SceneToggleButton: View {
    let audio: any SceneAudioSource
    let id: UUID

    var body: some View {
        if audio.sceneStore.selection == id {
            Button("Disable", systemImage: "power") { audio.toggleScene(id) }
        } else {
            Button("Enable", systemImage: "power") { audio.toggleScene(id) }
        }
    }
}

@Animatable
private struct SceneSelectionButton: View {
    @AnimatableIgnored @Environment(\.sceneButtonsAreCompact) private var compact
    @AnimatableIgnored let name: String
    @AnimatableIgnored let symbol: String
    @AnimatableIgnored let color: Color
    @AnimatableIgnored let isSelected: Bool
    @AnimatableIgnored let isActive: Bool
    var progress: CGFloat
    var tintProgress: CGFloat
    @AnimatableIgnored let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Image(systemName: symbol)
                    .font(.system(size: compact ? 12 : 14, weight: .medium))
                    .frame(width: compact ? 30 : 36, height: compact ? 30 : 36)
                SceneLabelRevealLayout(progress: progress) {
                    SceneButtonName(name: name)
                        .padding(.trailing, compact ? 10 : 14)
                }
                .clipped()
                .opacity(progress)
            }
            .frame(height: compact ? 30 : 36)
            .contentShape(Capsule())
        }
        .buttonStyle(SceneSelectionButtonStyle(color: color, progress: tintProgress))
        .modifier(SceneSelectionShadow(color: color, progress: tintProgress))
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(isActive ? Text("On") : Text("Off"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(name)
        // The enclosing Animatable view supplies each frame. Do not start separate
        // implicit animations for the label, layout, shadow or glass surface.
        .transaction { $0.animation = nil }
    }
}

private struct SceneSelectionShadow: ViewModifier {
    let color: Color
    let progress: CGFloat

    func body(content: Content) -> some View {
        content.background {
            // GlassEffectContainer renders glass separately from the label. Give
            // the shadow its own full-size silhouette instead of shadowing glyphs.
            Capsule()
                .fill(color)
                .shadow(color: color.opacity(0.4),
                        radius: ScenePresentationFeatures.shadowRadius,
                        y: ScenePresentationFeatures.shadowOffset)
                .overlay {
                    Capsule().fill(.black).blendMode(.destinationOut)
                }
                .compositingGroup()
                .opacity(progress)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct SceneButtonName: View {
    let name: String
    @Environment(\.sceneButtonsAreCompact) private var compact

    var body: some View {
        SceneFadingName(name: name, maximumWidth: compact ? SceneFadingName.menuBarMaximumWidth : 112)
            .font(compact ? .system(size: 12, weight: .semibold) : .body.weight(.semibold))
    }
}

struct SceneFadingName: View {
    static let menuBarMaximumWidth: CGFloat = 80
    let name: String
    var maximumWidth: CGFloat = menuBarMaximumWidth
    private let fadeWidth: CGFloat = 18

    var body: some View {
        SceneNameWidthLayout(maximumWidth: maximumWidth) {
        Text(verbatim: name)
            .fixedSize(horizontal: true, vertical: true)
            .mask {
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: geometry.size.width > maximumWidth ? fadeWidth : 0)
                    }
                    .frame(width: min(geometry.size.width, maximumWidth), height: geometry.size.height)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .clipped()
    }
}

private struct SceneNameWidthLayout: Layout {
    let maximumWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: min(size.width, maximumWidth), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.midY),
                             anchor: .leading, proposal: .unspecified)
    }
}

// Label width follows browsing selection independently of the active scene tint.
private struct SceneLabelRevealLayout: Layout {
    var progress: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        let width = size.width * progress
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
            return CGSize(width: width, height: size.height)
        }
        // Report the unrounded ideal width for measurement, then use the aligned allocation.
        guard let allocated = proposal.width, allocated.isFinite else { return CGSize(width: width, height: size.height) }
        return CGSize(width: allocated, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY),
                              anchor: .center, proposal: .unspecified)
    }
}

private struct SceneSelectionButtonStyle: ButtonStyle {
    let color: Color
    let progress: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var foregroundColor: Color {
        if #available(macOS 15.0, *) {
            return Color.primary.mix(with: .white, by: progress)
        } else {
            let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
            var resolved = NSColor.labelColor
            appearance?.performAsCurrentDrawingAppearance {
                resolved = NSColor.labelColor.blended(withFraction: progress, of: .white) ?? .labelColor
            }
            return Color(nsColor: resolved)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule()
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
            configuration.label
                .glassEffect(.regular.tint(color.opacity(progress)).interactive(), in: shape)
                .foregroundStyle(foregroundColor)
                .opacity(configuration.isPressed ? 0.8 : 1)
        } else {
            configuration.label
                .background {
                    shape.fill(SceneAppearance.neutralButtonFill(colorScheme))
                        .overlay { shape.fill(color.opacity(progress)) }
                }
                .foregroundStyle(foregroundColor.opacity(0.88 + 0.12 * progress))
                .opacity(configuration.isPressed ? 0.75 : 1)
        }
    }
}

private struct SceneHeaderButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        let neutral = SceneAppearance.neutralButtonFill(colorScheme)
        return configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(destructive ? Color.red : Color.primary.opacity(0.88))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(destructive ? Color.red.opacity(0.12) : neutral, in: Capsule())
            .contentShape(Capsule())
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
    }
}

struct AudioSceneEditor: View {
    @Binding var scene: AudioScenePreset
    let sceneIndex: Int
    let audio: any SceneAudioSource
    var isCreating = false
    var unavailableNames: [String] = []
    var allowsDelete = true
    var onDelete: (() -> Void)? = nil

    var body: some View {
        Form {
            SceneDeviceSection(selection: $scene.output, direction: .output, audio: audio) {
                if !isCreating {
                    if !unavailableNames.isEmpty {
                        Text("\(AudioSceneApplicationResult.deviceList(unavailableNames, language: Bundle.main.preferredLocalizations.first ?? Locale.current.identifier)) is unavailable. This preset is not enabled.")
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                    HStack(spacing: 12) {
                        SceneIdentityEditor(scene: $scene, sceneIndex: sceneIndex)
                        Spacer(minLength: 4)
                        SceneToggleButton(audio: audio, id: scene.id)
                            .disabled(!unavailableNames.isEmpty && audio.sceneStore.selection != scene.id)
                        if let onDelete {
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                if allowsDelete { onDelete() }
                            }
                            .allowsHitTesting(allowsDelete)
                        }
                    }
                    .buttonStyle(SceneHeaderButtonStyle())
                    .foregroundStyle(.primary)
                    .padding(.vertical, 4)
                }
            }
            SceneDeviceSection(selection: $scene.input, direction: .input, audio: audio) {
                EmptyView()
            }
            SceneMixerSections(apps: $scene.apps, audio: audio,
                               editsDraft: isCreating || !unavailableNames.isEmpty ||
                                   audio.activeSceneID != scene.id || audio.sceneStore.selection != scene.id)
        }
        .formStyle(.grouped)
        .modifier(SceneCreationFormBackground(isCreating: isCreating))
    }
}

private struct SceneCreationFormBackground: ViewModifier {
    let isCreating: Bool

    func body(content: Content) -> some View {
        if isCreating {
            if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
                content
                    .scrollContentBackground(.hidden)
                    .contentMargins(.top, 58, for: .scrollContent)
                    .scrollEdgeEffectHidden(true, for: .top)
            } else {
                content
                    .scrollContentBackground(.hidden)
                    .contentMargins(.top, 58, for: .scrollContent)
            }
        } else {
            content
        }
    }
}

private struct SceneIdentityEditor: View {
    @Binding var scene: AudioScenePreset
    let sceneIndex: Int
    @State private var showsAppearance = false
    @State private var nameDraft = ""

    private var appearancePresentation: Binding<Bool> {
        Binding(get: { showsAppearance }, set: { presented in
            if !presented && showsAppearance {
                scene.commitName(nameDraft, at: sceneIndex)
            }
            showsAppearance = presented
        })
    }

    var body: some View {
        HStack(spacing: 14) {
            Button {
                nameDraft = scene.usesDefaultName == true ? "" : scene.name
                showsAppearance = true
            } label: {
                Image(systemName: scene.symbol)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(SceneAppearance.color(scene.color).gradient, in: RoundedRectangle(cornerRadius: 14))
                    .shadow(color: SceneAppearance.color(scene.color).opacity(0.35), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit Scene")
            .popover(isPresented: appearancePresentation, arrowEdge: .trailing) {
                SceneAppearanceEditor(scene: $scene, nameDraft: $nameDraft,
                                      defaultName: AudioScenePreset.defaultName(at: sceneIndex))
            }
            Text(scene.displayName(at: sceneIndex))
                .font(.title2.bold())
                .lineLimit(2)
                .truncationMode(.tail)
        }
    }
}

private struct SceneDeviceSection<Header: View>: View {
    @Binding var selection: AudioSceneDevice?
    let direction: AudioDeviceDirection
    let audio: any SceneAudioSource
    @ViewBuilder let identityHeader: () -> Header
    @State private var isExpanded = false

    var body: some View {
        let topology = direction == .output ? audio.outputState.topology : audio.inputState.topology
        let devices = topology.devices
        let visibleDevices = isExpanded ? devices : devices.filter { $0.uid == selection?.uid }
        Section {
            if let selection, !topology.uids.contains(selection.uid) {
                SceneUnavailableDeviceRow(selection: selection, direction: direction)
            } else if selection == nil && !isExpanded {
                EmptyRow(iconName: "app.dashed", title: "Select Device")
            }
            ForEach(visibleDevices, id: \.uid) { device in
                let level = topology.level(for: device)
                SceneDeviceRow(selection: $selection, device: device, level: level, direction: direction, audio: audio) {
                    withAnimation(.smooth(duration: 0.24)) {
                        if selection?.uid != device.uid {
                            let live = level?.applying(to: device) ?? device
                            selection = audio.sceneDevicePreset(live, direction: direction)
                        }
                        isExpanded = false
                    }
                }
                .transition(.opacity)
            }
            if isExpanded && devices.isEmpty {
                EmptyRow(iconName: "app.dashed", title: "No available devices")
            }
        } header: {
            VStack(alignment: .leading, spacing: 28) {
                identityHeader()
                CollapsibleHeader(title: direction == .output ? "Output" : "Input", isExpanded: $isExpanded)
            }
        }
    }
}

private struct SceneDeviceRowHeight: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var height = 36.0

    func body(content: Content) -> some View {
        content.frame(minHeight: height)
    }
}

private struct SceneUnavailableDeviceRow: View {
    let selection: AudioSceneDevice
    let direction: AudioDeviceDirection
    @State private var cachedIcon: NSImage?

    var body: some View {
        HStack(spacing: 12) {
            DeviceIcon(symbolName: selection.iconName ?? (direction == .output ? "speaker.wave.2.fill" : "mic.fill"),
                       systemIcon: cachedIcon, isCurrent: false)
            Text(selection.name)
                .font(.body.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 12)
            HStack(spacing: 5) {
                Circle().fill(.red).frame(width: 6, height: 6)
                Text("Unavailable").foregroundStyle(.secondary)
            }
        }
        .modifier(SceneDeviceRowHeight())
        .task(id: selection.systemIconData) {
            cachedIcon = selection.systemIconData.flatMap { NSImage(data: $0) }
        }
    }
}

private struct SceneDeviceRow: View {
    @Binding var selection: AudioSceneDevice?
    let device: AudioDevice
    let level: AudioDeviceLevel?
    let direction: AudioDeviceDirection
    let audio: any SceneAudioSource
    let onSelect: () -> Void
    @Environment(\.usesCompactSettingsLayout) private var compactSettings
    @AppStorage(AccessoryDetailsVisibilityPreference.showsAccessoryDetails) private var showsAccessoryDetails = true

    private var isSelected: Bool { selection?.uid == device.uid }
    private var supportsVolume: Bool {
        if device.isCurrent {
            return direction == .output ? audio.outputState.supportsSystemVolume : audio.inputState.supportsInputVolume
        }
        return level?.value != nil
    }
    private var battery: AudioDeviceBattery? {
        direction == .output ? audio.outputState.batteryByDeviceUID[device.uid] : nil
    }
    private var controls: AudioAccessoryControlState? {
        guard direction == .output,
              let current = audio.outputState.accessoryControlsByDeviceUID[device.uid] else { return nil }
        return AudioAccessoryControlState(
            supportedListeningModes: current.supportedListeningModes,
            listeningMode: selection?.listeningMode.flatMap(ListeningMode.init(rawValue:)) ?? current.listeningMode,
            supportsSpatialAudio: current.supportsSpatialAudio,
            spatialAudioContentKind: current.spatialAudioContentKind,
            spatialAudioMode: selection?.spatialAudioMode.flatMap(SpatialAudioMode.init(rawValue:)) ?? current.spatialAudioMode,
            canSetSpatialAudio: current.canSetSpatialAudio
        )
    }
    private var volume: Double { isSelected ? (selection?.volume ?? 1) : (level?.value ?? 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(action: onSelect) {
                    HStack(spacing: 12) {
                        DeviceIcon(symbolName: device.iconName, systemIcon: device.systemIcon, isCurrent: isSelected)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).font(.body.weight(.medium)).lineLimit(1)
                            if showsAccessoryDetails, let battery, battery.hasValue {
                                DeviceBatterySummary(deviceSymbolName: device.iconName, battery: battery)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                if isSelected {
                    Slider(value: Binding(get: { volume }, set: { selection?.volume = $0 }), in: 0...1)
                        .labelsHidden()
                        .frame(width: compactSettings ? 176 : 220)
                        .disabled(!supportsVolume)
                        .accessibilityLabel("Volume")
                }
                Text(supportsVolume ? volume.formatted(.percent.precision(.fractionLength(0))) : "—")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .center)
                if direction == .output && showsAccessoryDetails && !audio.outputState.accessoryControlsByDeviceUID.isEmpty {
                    Group {
                        if isSelected, controls != nil {
                            Button {
                                withAnimation(.smooth(duration: 0.24)) {
                                    selection?.controlsExpanded = !(selection?.controlsExpanded ?? false)
                                }
                            } label: {
                                DisclosureChevron(isExpanded: selection?.controlsExpanded == true)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(TouchTargetButtonStyle(insets: EdgeInsets(), highlightsPress: true))
                            .accessibilityLabel(Text(device.name))
                            .accessibilityValue(selection?.controlsExpanded == true ? Text("Expanded") : Text("Collapsed"))
                        } else {
                            Color.clear.accessibilityHidden(true)
                        }
                    }
                    .frame(width: 18, height: 28)
                }
            }
            .modifier(SceneDeviceRowHeight())
            if isSelected, showsAccessoryDetails, selection?.controlsExpanded == true, let controls {
                AudioAccessoryControlsPanel(state: controls,
                    onSetListeningMode: { selection?.listeningMode = $0.rawValue },
                    onSetSpatialAudioMode: { selection?.spatialAudioMode = $0.rawValue })
            }
        }
    }
}

private struct SceneMixerSections: View {
    @Binding var apps: [AudioSceneApp]
    let audio: any SceneAudioSource
    var editsDraft = false
    @State private var pickerAnchor: NSView?
    @Environment(\.usesCompactSettingsLayout) private var compactSettings
    @AppStorage(MixVolumePreference.enables200PercentVolume) private var boosted = false
    private var maximum: Double { boosted ? 2 : 1 }
    private static let listTransitionAnimation = Animation.smooth(duration: 0.22)

    private var currentApps: [AudioAppState] {
        let mixedIDs = Set(apps.map(\.id))
        return audio.outputAppsState.apps.filter { !mixedIDs.contains($0.bundleID) }
    }

    var body: some View {
        let currentApps = currentApps
        Section("Mix") {
            if apps.isEmpty {
                EmptyRow(iconName: "app.dashed", title: "No apps specified in the mix")
                    .transition(.opacity)
            }
            ForEach($apps) { $app in
                SceneSavedAppRow(app: $app, maximum: maximum) {
                    withAnimation(Self.listTransitionAnimation) {
                        apps.removeAll { $0.id == app.id }
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        Section("Current") {
            if currentApps.isEmpty {
                EmptyRow(iconName: "app.dashed", title: "No current audio apps")
                    .transition(.opacity)
            }
            ForEach(currentApps) { app in
                SceneCurrentAppRow(app: app, maximum: maximum, audio: audio, editsDraft: editsDraft) { volume, isMuted in
                    withAnimation(Self.listTransitionAnimation) {
                        apps.append(AudioSceneApp(id: app.bundleID, name: app.name,
                            path: NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)?.path,
                            volume: volume, isMuted: isMuted))
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            Button("Choose Other App…") {
                if !compactSettings { chooseApps() }
            }
            .foregroundStyle(.primary)
            .tint(.secondary)
            .allowsHitTesting(!compactSettings)
            .background(SceneWindowAnchor { pickerAnchor = $0 })
        }
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            withAnimation(Self.listTransitionAnimation) {
                for url in panel.urls {
                    let bundle = Bundle(url: url)
                    let id = bundle?.bundleIdentifier ?? url.path
                    guard !apps.contains(where: { $0.id == id }) else { continue }
                    apps.append(AudioSceneApp(id: id, name: FileManager.default.displayName(atPath: url.path), path: url.path, volume: 1))
                }
            }
        }
        if let window = pickerAnchor?.window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }
}

private struct SceneCurrentAppRow: View {
    let app: AudioAppState
    let maximum: Double
    let audio: any SceneAudioSource
    let editsDraft: Bool
    let onAdd: (Double, Bool) -> Void
    // Only the two editable values need a draft, not another observable app per row.
    @State private var draft: (volume: Double, isMuted: Bool)

    init(app: AudioAppState, maximum: Double, audio: any SceneAudioSource, editsDraft: Bool,
         onAdd: @escaping (Double, Bool) -> Void) {
        self.app = app
        self.maximum = maximum
        self.audio = audio
        self.editsDraft = editsDraft
        self.onAdd = onAdd
        _draft = State(initialValue: (app.volume, app.isMuted))
    }

    var body: some View {
        let volume = editsDraft ? draft.volume : app.volume
        let isMuted = editsDraft ? draft.isMuted : app.isMuted
        HStack(spacing: 12) {
            AppVolumeControls(name: app.name, icon: app.icon, volume: volume, isMuted: isMuted,
                              maximumVolume: maximum, layout: .controlPanel,
                              onToggleMute: {
                                  if editsDraft { draft.isMuted.toggle() }
                                  else { audio.toggleAppMute(app) }
                              }, onVolumeChange: { value in
                                  if editsDraft { draft.volume = value }
                                  else { audio.setAppVolume(value, for: app) }
                              })
            SceneMixActionButton(isAdding: true) {
                if editsDraft { onAdd(draft.volume, draft.isMuted) }
                else { onAdd(app.volume, app.isMuted) }
            }
        }
    }
}

private struct SceneSavedAppRow: View {
    @Binding var app: AudioSceneApp
    let maximum: Double
    let onRemove: () -> Void
    @State private var icon: NSImage?
    // Switching editors recreates the rows. Avoid repeating workspace lookups on the main thread.
    private static let icons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()

    var body: some View {
        HStack(spacing: 12) {
            AppVolumeControls(name: app.name, icon: icon, volume: app.volume, isMuted: app.isMuted ?? false,
                              maximumVolume: maximum, layout: .controlPanel,
                              onToggleMute: { app.isMuted = !(app.isMuted ?? false) },
                              onVolumeChange: { app.volume = $0; app.isMuted = false })
            SceneMixActionButton(isAdding: false, action: onRemove)
        }
        .task(id: app.path ?? app.id) {
            let key = (app.path ?? app.id) as NSString
            if let cached = Self.icons.object(forKey: key) {
                icon = cached
                return
            }
            guard let rawPath = app.path ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id)?.path else {
                icon = nil
                return
            }
            let path = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().path
            let image = NSWorkspace.shared.icon(forFile: path)
            Self.icons.setObject(image, forKey: key)
            icon = image
        }
    }
}

private struct SceneMixActionButton: View {
    let isAdding: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isAdding ? "plus" : "minus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(isAdding ? Color.red : Color.green, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isAdding ? Text("Add to Mix") : Text("Remove from Mix"))
        .help(isAdding ? Text("Add to Mix") : Text("Remove from Mix"))
    }
}
