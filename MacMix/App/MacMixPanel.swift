//
//  MacMixPanel.swift
//  MacMix
//
//  Created by Jazmin on 2026/6/29.
//

import AppKit
import Combine
import MacMixStudio
import MenuBarExtraAccess
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct MacMixPanel: View {
    let audioModel: AudioModel
    let nowPlayingModel: NowPlayingModel
    let hasStudioAccess: Bool
    /// The tallest the panel may be; the device sections scroll past it.
    var maximumHeight: CGFloat? = nil
    @AppStorage(PanelVisibilityPreference.showsNowPlaying) private var showsNowPlayingInPanel = true
    @AppStorage(PanelVisibilityPreference.showsOutput) private var showsOutputInPanel = true
    @AppStorage(PanelVisibilityPreference.showsMix) private var showsMixInPanel = true
    @AppStorage(PanelVisibilityPreference.showsInput) private var showsInputInPanel = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let showsNowPlayingSection = hasStudioAccess
            && showsNowPlayingInPanel
            && !nowPlayingModel.sessions.isEmpty
        let showsSceneRow = hasStudioAccess && audioModel.sceneStore.showsInPanel
            && !audioModel.sceneStore.labels.isEmpty

        let showsDeviceSections = showsOutputInPanel || showsMixInPanel || showsInputInPanel

        PanelScrollColumn(maximumHeight: maximumHeight) {
            VStack(spacing: 12) {
                if showsSceneRow {
                    // Under the scene row Now Playing keeps 4 pt of its own top
                    // inset, which an expanded row gives up like every other row;
                    // the row overlaps the scene row's empty bottom margin by
                    // that much so a compact row sits where it did.
                    ScenePanelSelectionRow(audio: audioModel, edgeExtension: 14, compact: true)
                        .padding(.bottom, showsNowPlayingSection ? -16 : -12)
                }
                if showsNowPlayingSection {
                    NowPlayingSection(model: nowPlayingModel, topContentInset: showsSceneRow ? 4 : 16)
                }

                SystemVolumeSection(audioModel: audioModel)

                Divider()
            }
            .padding(.horizontal, 14)
            .padding(.top, showsSceneRow || showsNowPlayingSection ? 0 : 16)

            ScrollView(.vertical) {
                VStack(spacing: 12) {
                    if showsOutputInPanel {
                        OutputSection(audioModel: audioModel)
                    }

                    if showsOutputInPanel && showsMixInPanel {
                        Divider()
                    }

                    if showsMixInPanel {
                        MixSection(audioModel: audioModel)
                    }

                    if (showsOutputInPanel || showsMixInPanel) && showsInputInPanel {
                        Divider()
                    }

                    if showsInputInPanel {
                        InputSection(audioModel: audioModel)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, showsDeviceSections ? 12 : 0)
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack(spacing: 12) {
                if showsDeviceSections {
                    Divider()
                }

                // Keep Quit clear of the full-width Open Main Window target for touch.
                HStack(spacing: 16) {
                    Button {
                        NSApp.setActivationPolicy(.regular)
                        openWindow(id: "control-panel")
                        NSApp.activate(ignoringOtherApps: true)
                        dismiss()
                    } label: {
                        Label("Open Main Window", systemImage: "macwindow")
                            .font(.body.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }

                    Button {
                        NSApplication.shared.terminate(nil)
                    } label: {
                        Label("Quit MacMix", systemImage: "power")
                            .labelStyle(.iconOnly)
                            .font(.body.weight(.medium))
                            // Match the notification mute button's frame so both icons share a center line.
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TouchTargetButtonStyle())
                    .fixedSize()
                    .help("Quit MacMix")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .padding(.vertical, 4)
            }
            .padding(.top, showsDeviceSections ? 0 : 12)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct MenuBarPanelContent: View {
    let coordinator: MenuBarPanelCoordinator
    let audioModel: AudioModel
    let nowPlayingModel: NowPlayingModel
    let hasStudioAccess: Bool
    @ThemeAccentStorage private var accentColor

    var body: some View {
        Group {
            if coordinator.isTemporary, let feedback = coordinator.sceneFeedback {
                TemporarySceneFeedbackContent(feedback: feedback)
            } else if coordinator.isTemporary, let app = coordinator.volumeApp {
                TemporaryAppVolumeContent(app: app, audioModel: audioModel, coordinator: coordinator)
            } else {
            switch coordinator.mode {
            case .systemVolume:
                TemporarySystemVolumeContent(audioModel: audioModel)
            case .outputPanel:
                TemporaryOutputPanelContent(audioModel: audioModel)
            case .fullPanel:
                // Expansions inside animate their own height frame by frame
                // (`PanelReveal`), so the window follows them a few points at a time.
                PanelHeightLimit(maximumHeight: coordinator.maximumPanelHeight) {
                    MacMixPanel(
                        audioModel: audioModel,
                        nowPlayingModel: nowPlayingModel,
                        hasStudioAccess: hasStudioAccess,
                        maximumHeight: coordinator.maximumPanelHeight
                    )
                }
                .clipped()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    coordinator.panelHeightDidChange(height)
                }
            }
            }
        }
        .modifier(TemporaryPanelActivityModifier(outputState: audioModel.outputState, coordinator: coordinator))
        .tint(accentColor.resolvedColor(hasStudioAccess: hasStudioAccess))
        .environment(\.hasStudioAccess, hasStudioAccess)
        .environment(\.usesMenuBarSegmentLayout, true)
        .frame(width: coordinator.isTemporary && coordinator.sceneFeedback != nil ? ScenePanelFeedback.size.width : 320)
        .introspectMenuBarExtraWindow { window in
            coordinator.attachPanelWindow(window)
            audioModel.observeAudioInterfaceWindow(window, isMenuBarPanel: true)
        }
        .onAppear {
            coordinator.panelDidAppear()
        }
    }
}

/// Fits the panel to its content up to the screen's height and keeps the
/// content at its own height pinned to the top, cutting off what does not fit.
private struct PanelHeightLimit: Layout {
    let maximumHeight: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let fitting = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        // Older MenuBarExtra windows settle on whole-point frames. Report the
        // same height to the host and the resize callback, including on Retina.
        let height: CGFloat
        if #available(macOS 26.0, *) {
            height = fitting.height
        } else {
            height = fitting.height.rounded(.up)
        }
        return CGSize(width: fitting.width, height: min(height, maximumHeight ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

private struct TemporarySceneFeedbackContent: View {
    let feedback: ScenePanelFeedback

    var body: some View {
        ZStack {
            HStack {
                Image(systemName: feedback.symbol)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(SceneAppearance.color(feedback.color))
                    .frame(width: 32)
                Spacer(minLength: 0)
            }
            VStack(spacing: 2) {
                SceneFadingName(name: feedback.name, maximumWidth: 112)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(feedback.isEnabled ? "On" : "Off")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 36)
            .frame(maxWidth: .infinity)
        }
        .frame(height: ScenePanelFeedback.size.height)
        .padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
    }
}

private struct TemporarySystemVolumeContent: View {
    let audioModel: AudioModel

    var body: some View {
        SystemVolumeSection(
            audioModel: audioModel,
            title: .deviceName(
                audioModel.outputState.topology.currentDevice?.name
                    ?? String(localized: "Output")
            )
        )
        .padding(14)
    }
}

private struct TemporaryAppVolumeContent: View {
    let app: AudioAppState
    let audioModel: AudioModel
    let coordinator: MenuBarPanelCoordinator
    @AppStorage(MixVolumePreference.enables200PercentVolume) private var enablesBoost = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { audioModel.toggleAppMute(app) } label: {
                    AppIcon(image: app.icon, isMuted: app.isMuted)
                }
                .buttonStyle(TouchTargetButtonStyle())
                .accessibilityLabel(MuteAccessibility.label(isMuted: app.isMuted, name: app.name))
                .help(app.isMuted ? String(localized: "Unmute") : String(localized: "Mute"))
                Text(app.name)
                    .font(.headline.weight(.semibold))
                    .lineLimit(1)
            }
            VolumeSliderRow(
                accessibilityName: app.name,
                leadingIcon: app.isMuted ? "speaker.slash.fill" : "speaker.fill",
                trailingIcon: "speaker.wave.3.fill",
                percentage: app.volume,
                value: Binding(get: { app.volume }, set: { audioModel.setAppVolume($0, for: app) }),
                isMuted: app.isMuted,
                maximumVolume: min(enablesBoost ? 2 : 1, audioModel.maximumVolume(for: app.bundleID)),
                onLeadingIconTap: { audioModel.toggleAppMute(app) }
            )
        }
        .padding(14)
        .onChange(of: app.volume) { coordinator.noteTemporaryActivity() }
        .onChange(of: app.isMuted) { coordinator.noteTemporaryActivity() }
        .onChange(of: audioModel.outputAppsState.apps.map(\.id)) { _, ids in
            if !ids.contains(app.id) { coordinator.dismissTemporaryPanel() }
        }
    }
}

private struct TemporaryOutputPanelContent: View {
    let audioModel: AudioModel
    @AppStorage(PanelVisibilityPreference.showsMix) private var showsMixInPanel = true

    var body: some View {
        VStack(spacing: 12) {
            SystemVolumeSection(audioModel: audioModel)

            Divider()

            OutputSection(audioModel: audioModel)

            if showsMixInPanel {
                Divider()

                MixSection(audioModel: audioModel)
            }
        }
        .padding(14)
    }
}

private struct TemporaryPanelActivityModifier: ViewModifier {
    let outputState: OutputAudioState
    let coordinator: MenuBarPanelCoordinator

    func body(content: Content) -> some View {
        content
            .onHover(perform: coordinator.setPointerInside)
            .onChange(of: outputState.systemVolume) { coordinator.noteTemporaryActivity() }
    }
}

private enum PanelVisibilityPreference {
    static let showsNowPlaying = "MacMix.ShowsNowPlayingInPanel"
    static let showsOutput = "MacMix.ShowsOutputInPanel"
    static let showsInput = "MacMix.ShowsInputInPanel"
    static let showsMix = "MacMix.ShowsMixInPanel"
}

enum AccessoryDetailsVisibilityPreference {
    static let showsAccessoryDetails = "MacMix.ShowsAccessoryDetails"
}

enum MacMixTint {
    static let yellow = Color(nsColor: .systemYellow)
    static let gray = Color(nsColor: .systemGray)
}

struct MacMixControlPanel: View {
    let audioModel: AudioModel
    let systemAudioPermissionStatus: SystemAudioPermissionStatusModel
    @Binding var selection: ControlPanelPage
    let menuBarVisibility: MenuBarVisibilityModel
    let menuBarIconModel: MenuBarIconModel
    let hasStudioAccess: Bool
    let inputDeviceLock: InputDeviceLockController
    let systemVolumeTakeover: SystemVolumeTakeoverModel
    @ThemeAccentStorage private var accentColor
    @State private var searchText = ""

    private var resolvedAccentColor: Color {
        accentColor.resolvedColor(hasStudioAccess: hasStudioAccess)
    }

    var body: some View {
        Edition.shared.controlPanel(AnyView(content))
    }

    private var content: some View {
        NavigationSplitView {
            ControlPanelSidebar(
                selection: $selection,
                searchText: $searchText
            )
        } detail: {
            ControlPanelDetail(
                selection: selection,
                audioModel: audioModel,
                systemAudioPermissionStatus: systemAudioPermissionStatus,
                menuBarVisibility: menuBarVisibility,
                menuBarIconModel: menuBarIconModel,
                accentColor: _accentColor.selectionBinding,
                customAccentColorHex: _accentColor.customColorHexBinding,
                hasStudioAccess: hasStudioAccess,
                inputDeviceLock: inputDeviceLock,
                systemVolumeTakeover: systemVolumeTakeover
            )
        }
        .tint(resolvedAccentColor)
        .navigationSplitViewStyle(.balanced)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            // Before macOS 26 a centred item pulls the trailing page buttons in
            // beside it now that the window title is hidden.
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .principal) {
                    Text(verbatim: "")
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(
            minWidth: ControlPanelLayout.windowWidth,
            idealWidth: ControlPanelLayout.windowWidth,
            maxWidth: ControlPanelLayout.windowWidth,
            maxHeight: .infinity
        )
        .modifier(MainInterfaceWindowBackgroundModifier())
        .background { ControlPanelTransparentTitlebar() }
        .environment(\.hasStudioAccess, hasStudioAccess)
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didBecomeActiveNotification
            )
        ) { _ in
            systemVolumeTakeover.refreshAccessibilityPermission()
        }
        .onChange(of: hasStudioAccess) { _, hasAccess in
            if !hasAccess {
                ThemeCustomColorCommitter.shared.cancelPending()
            }
        }
        .onDisappear {
            ThemeCustomColorCommitter.shared.flushPending()
        }
    }
}

/// Before macOS 26 the window keeps an opaque toolbar with a separator line even
/// with its toolbar background hidden, so pages never scroll under it and the
/// top edge fade has nothing to soften. The window's own titlebar settings clear
/// both; macOS 26 already draws the toolbar this way.
private struct ControlPanelTransparentTitlebar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { TitlebarView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class TitlebarView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard #unavailable(macOS 26.0), let window else { return }
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

enum ControlPanelLayout {
    static let windowWidth: CGFloat = 770
    static let sidebarWidth: CGFloat = 200
    /// The floating Liquid Glass sidebar sits this far from the window's edge, and
    /// its column is that much wider. A detail column that leaves no room for it
    /// overflows the window, which shifts the split view and halves the inset.
    static var sidebarInset: CGFloat {
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass { return 8 }
        return 0
    }
    static var detailMinWidth: CGFloat { windowWidth - sidebarWidth - sidebarInset }
    static var detailIdealWidth: CGFloat { detailMinWidth }
    static let mixSliderMinimumWidth: CGFloat = 240
    /// Gap between the page icon and the page title in the toolbar.
    static let pageTitleSpacing: CGFloat = 8
    // The top edge fade follows the soft scroll edge effect of macOS 26.
    /// How far below the toolbar the top edge fade reaches.
    static let topEdgeFadeExtent: CGFloat = 28
    /// How far above the toolbar's bottom edge the fade is at half strength.
    static let topEdgeFadeMidpointInset: CGFloat = 8
    /// Standard deviation of the fade's Gaussian edge.
    static let topEdgeFadeSoftness: CGFloat = 15
    /// Opacity of the background wash where the fade is at full strength.
    static let topEdgeFadeOpacity: Double = 0.85
    static let topEdgeFadeDarkOpacity: Double = 0.9633
}

private struct ControlPanelSidebar: View {
    @Binding var selection: ControlPanelPage
    @Binding var searchText: String
    // The list takes the window's first focus, so opening the window does not
    // put the cursor in the search field.
    @FocusState private var isListFocused: Bool

    /// The feature pages, then after a gap the app's own pages.
    private var groups: [[ControlPanelPage]] {
        [
            [.panel, .scenes, .autoDucking, .blacklist, .personalization],
            [.settings, .about] + (Edition.shared.licensePage() == nil ? [] : [.license])
        ]
    }

    private var items: [ControlPanelPage] { groups.flatMap { $0 } }

    var body: some View {
        Group {
            if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // The column stays native; the rows are drawn here so the
                // selection is neutral instead of taking the window's accent tint.
                ScrollView {
                    VStack(spacing: ControlPanelSidebarMetrics.groupSpacing) {
                        ForEach(groups, id: \.self) { group in
                            VStack(spacing: ControlPanelSidebarMetrics.rowSpacing) {
                                ForEach(group, id: \.self) { item in
                                    row(for: item)
                                }
                            }
                        }
                    }
                    // One highlight that slides between rows; every row has the
                    // same height, so its offset follows from the selected index.
                    .background(alignment: .top) {
                        ControlPanelSidebarSelectionBackground()
                            .frame(height: ControlPanelSidebarMetrics.rowHeight)
                            .offset(y: selectionOffset)
                    }
                    .padding(.horizontal, ControlPanelSidebarMetrics.rowOuterInset)
                    .padding(.vertical, ControlPanelSidebarMetrics.listVerticalInset)
                    .animation(.spring(response: 0.35, dampingFraction: 0.78), value: selection)
                }
                .focusable()
                .focused($isListFocused)
                .focusEffectDisabled()
                .onKeyPress(.upArrow) { moveSelection(by: -1) }
                .onKeyPress(.downArrow) { moveSelection(by: 1) }
            } else {
                ControlPanelSearchResults(query: searchText) { page in
                    selection = page
                }
            }
        }
        .modifier(ControlPanelSidebarSearch(text: $searchText))
        .defaultFocus($isListFocused, true)
        // AppKit hands a new window's first focus to its first text field after
        // SwiftUI applies the default, so take it back once the window is up.
        .onAppear {
            DispatchQueue.main.async { isListFocused = true }
        }
        .listStyle(.sidebar)
        .toolbar(removing: .sidebarToggle)
        .navigationSplitViewColumnWidth(ControlPanelLayout.sidebarWidth)
        .background { FixedSidebarLock() }
        .background { ControlPanelSearchFocusDismiss() }
    }

    private func row(for item: ControlPanelPage) -> some View {
        ControlPanelSidebarRow(page: item)
            .padding(.horizontal, ControlPanelSidebarMetrics.rowContentInset)
            .frame(
                maxWidth: .infinity,
                minHeight: ControlPanelSidebarMetrics.rowHeight,
                maxHeight: ControlPanelSidebarMetrics.rowHeight,
                alignment: .leading
            )
            .contentShape(Rectangle())
            // Select on press, like a native sidebar row.
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if selection != item { selection = item }
                    }
            )
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selection == item ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { selection = item }
    }

    private var selectionOffset: CGFloat {
        var offset: CGFloat = 0
        for group in groups {
            if let index = group.firstIndex(of: selection) {
                return offset + CGFloat(index) * (ControlPanelSidebarMetrics.rowHeight + ControlPanelSidebarMetrics.rowSpacing)
            }
            offset += CGFloat(group.count) * ControlPanelSidebarMetrics.rowHeight
                + CGFloat(max(group.count - 1, 0)) * ControlPanelSidebarMetrics.rowSpacing
                + ControlPanelSidebarMetrics.groupSpacing
        }
        return 0
    }

    private func moveSelection(by offset: Int) -> KeyPress.Result {
        let items = items
        guard let index = items.firstIndex(of: selection) else { return .ignored }
        let target = index + offset
        guard items.indices.contains(target) else { return .handled }
        selection = items[target]
        return .handled
    }
}

/// Uses the system sidebar search field with Liquid Glass. Earlier systems get a
/// drawn capsule in the same place.
private struct ControlPanelSidebarSearch: ViewModifier {
    @Binding var text: String

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
            content.searchable(text: $text, placement: .sidebar)
        } else {
            // Like the sidebar header in System Settings before macOS 26: the
            // header covers rows scrolled under it with the sidebar's own
            // material, and shows a shadow along its bottom edge only then.
            content
                .background { ControlPanelScrollOffsetProbe { isScrolledUnder = $0 } }
                .safeAreaInset(edge: .top, spacing: 0) {
                    ControlPanelSidebarSearchField(text: $text)
                        .padding(.horizontal, ControlPanelSidebarMetrics.rowOuterInset)
                        .padding(.top, ControlPanelSidebarMetrics.searchFieldTopInset)
                        .padding(.bottom, ControlPanelSidebarMetrics.searchFieldBottomInset)
                        .background {
                            ControlPanelSidebarMaterial()
                                .ignoresSafeArea(edges: .top)
                        }
                        .overlay(alignment: .bottom) {
                            ControlPanelSidebarHeaderShadow()
                                .opacity(isScrolledUnder ? 1 : 0)
                                .animation(.easeOut(duration: 0.15), value: isScrolledUnder)
                        }
                }
        }
    }

    @State private var isScrolledUnder = false
}

/// The sidebar's behind-window material, for the header before macOS 26.
private struct ControlPanelSidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// A hairline with a short soft shadow below it, hanging under the header.
private struct ControlPanelSidebarHeaderShadow: View {
    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 0.5)
            LinearGradient(colors: [.black.opacity(0.06), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 3)
        }
        .frame(height: 0, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Reports whether the scroll view the sidebar shows is scrolled away from its top.
/// It sits beside the scroll view, so it finds it by position in the window: the
/// sidebar swaps between a scroll view and a list as the search text changes.
private struct ControlPanelScrollOffsetProbe: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
        DispatchQueue.main.async { view.attach() }
    }

    final class ProbeView: NSView {
        var onChange: ((Bool) -> Void)?
        private weak var scrollView: NSScrollView?
        private var observer: NSObjectProtocol?
        private var isScrolled = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            attach()
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        func attach() {
            guard let window, let found = Self.scrollView(in: window.contentView, at: convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)) else { return }
            if found !== scrollView {
                if let observer { NotificationCenter.default.removeObserver(observer) }
                scrollView = found
                found.contentView.postsBoundsChangedNotifications = true
                observer = NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification, object: found.contentView, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.update() }
                }
            }
            update()
        }

        private func update() {
            guard let scrollView else { return }
            // SwiftUI's scroll views report the header as a top content inset
            // but rest at zero instead of at minus the inset, as AppKit does.
            let scrolled = scrollView.contentView.bounds.minY > 0.5
            guard scrolled != isScrolled else { return }
            isScrolled = scrolled
            onChange?(scrolled)
        }

        /// The innermost scroll view under `point`, in window coordinates.
        private static func scrollView(in view: NSView?, at point: NSPoint) -> NSScrollView? {
            guard let view, !view.isHidden,
                  view.convert(view.bounds, to: nil).contains(point) else { return nil }
            for subview in view.subviews.reversed() {
                if let found = scrollView(in: subview, at: point) { return found }
            }
            return view as? NSScrollView
        }
    }
}

private struct ControlPanelSidebarSearchField: View {
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField("Search", text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onExitCommand {
                    text = ""
                    isFocused = false
                }

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear Search"))
            }
        }
        .font(.body)
        .padding(.horizontal, 10)
        .frame(height: ControlPanelSidebarMetrics.searchFieldHeight)
        .background {
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(Color.primary.opacity(isFocused ? 0.18 : 0.08), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
        }
        .contentShape(Capsule(style: .continuous))
        .onTapGesture { isFocused = true }
    }
}

private struct ControlPanelSearchFocusDismiss: NSViewRepresentable {
    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ nsView: MonitorView, context: Context) {}

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.removeMonitor()
    }

    final class MonitorView: NSView {
        nonisolated(unsafe) private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installMonitorIfNeeded()
            } else {
                removeMonitor()
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private func installMonitorIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                self?.handleMouseDown(event)
                return event
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handleMouseDown(_ event: NSEvent) {
            guard let window, event.window === window else { return }
            guard let editor = window.firstResponder as? NSTextView,
                  let field = editor.delegate as? NSView,
                  isSidebarSearchField(field, in: window) else { return }
            let fieldRect = field.convert(field.bounds, to: nil)
            let hitRect = field is NSSearchField ? fieldRect : fieldRect.insetBy(dx: -32, dy: -6)
            if !hitRect.contains(event.locationInWindow) {
                window.makeFirstResponder(nil)
            }
        }

        private func isSidebarSearchField(_ field: NSView, in window: NSWindow) -> Bool {
            if field is NSSearchField { return true }
            guard field is NSTextField else { return false }
            let rect = field.convert(field.bounds, to: nil)
            let sidebarLimit = ControlPanelLayout.sidebarWidth + ControlPanelLayout.sidebarInset + 24
            if window.contentView?.userInterfaceLayoutDirection == .rightToLeft {
                return rect.minX >= window.frame.width - sidebarLimit
            }
            return rect.maxX <= sidebarLimit
        }
    }
}

private enum ControlPanelSidebarMetrics {
    static let searchFieldHeight: CGFloat = 28
    static let searchFieldTopInset: CGFloat = 6
    static let searchFieldBottomInset: CGFloat = 8
    static let rowHeight: CGFloat = 32
    static let rowSpacing: CGFloat = 3
    /// Gap between the feature pages and the app's own pages.
    static let groupSpacing: CGFloat = 16
    static let rowOuterInset: CGFloat = 10
    static let rowContentInset: CGFloat = 8
    static let listVerticalInset: CGFloat = 6
    static let selectionCornerRadius: CGFloat = 10
}

private struct ControlPanelSidebarSelectionBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: ControlPanelSidebarMetrics.selectionCornerRadius, style: .continuous)
            .fill(Color.primary.opacity(0.1))
    }
}

private struct ControlPanelSearchResults: View {
    let query: String
    let onSelect: (ControlPanelPage) -> Void
    @State private var selectedEntryID: String?
    @Namespace private var selectionHighlight

    private struct Entry: Identifiable {
        let id: String
        let page: ControlPanelPage
        let pageTitle: LocalizedStringResource
        let title: String
    }

    // Only cache fixed labels. A region change can also change formatted
    // search terms, such as the percentage in the volume setting.
    private static var cachedEntries: (locale: Locale, entries: [Entry])?

    private static func localizedEntries() -> [Entry] {
        let locale = Locale.current
        if let cachedEntries, cachedEntries.locale == locale { return cachedEntries.entries }
        let pages: [(ControlPanelPage, LocalizedStringResource, [LocalizedStringResource])] = [
            (.panel, "Panel", [
                "System Volume", "Output", "Input", "Input Volume", "Mix",
                "Listening Mode", "Spatial Audio", "Hidden"
            ]),
            (.personalization, "Personalization", [
                "Appearance", "Theme Color", "Menu Bar Icon", "Volume", "Output Device", "Scene",
                "Dynamically Switch Icon", "Now Playing",
                "Show at Top of Menu Bar Panel", "Show on Lock Screen"
            ]),
            (.settings, "Settings", [
                "General", "Open at Login", "Show in Menu Bar",
                "Enable \(2.0, format: .percent.precision(.fractionLength(0))) Volume",
                "Advanced",
                "Show Battery, Listening Mode, and Spatial Audio", "Custom EQ",
                LocalizedStringResource("Multi-Device Output", table: "AppOutputRouting"),
                "Lock Input Device", "Accessibility", "Take Over System Volume Controls",
                "Mix Shortcuts", "Connect Devices Through Control Center (Experimental)",
                "System Volume Only", "Output Panel",
                "Full Panel", "Open Accessibility Settings", "Accessibility Permission Required"
            ]),
            (.scenes, "Scene", [
                "Scene Presets", "New Scene", "Settings", "Output", "Input", "Mix",
                "Show at Top of Panel",
                "Automatically Launch Mixed Apps", "1–9 activate scenes in order. 0 turns scenes off."
            ]),
            (.autoDucking, "Audio Focus", [
                "Microphone Trigger",
                "Automatically lowers other apps while the microphone is in use.",
                "App Trigger",
                "Automatically lowers other apps while selected apps play sound.",
                "Lower To", "Ignored Apps"
            ]),
            (.blacklist, "Blacklist", [
                "Current", "Add Selected to Blacklist", "Remove Selected from Blacklist"
            ]),
            (.about, "About", [
                "Version", "System Audio Recording", "Go to Authorize",
                "Bluetooth", "Accessibility", "Local Network", "Not Authorized",
                "Privacy Information", "Feedback", "Logs and Feedback", "Show in Finder", "Clear Logs",
                "Mixes app audio locally. Never recorded or uploaded.",
                "Shows battery levels and finds nearby headphones.",
                "Finds AirPlay speakers such as HomePod.",
                "Responds to the volume keys and can select audio devices in Control Center. Other keystrokes are never recorded."
            ])
        ] + (Edition.shared.licensePage().map { [(.license, $0.title, $0.searchLabels)] } ?? [])

        let entries = pages.flatMap { page, pageTitle, labels -> [Entry] in
            func entry(_ label: LocalizedStringResource) -> Entry {
                Entry(id: "\(page):label:\(label.key)", page: page, pageTitle: pageTitle, title: String(localized: label))
            }
            var items = ([pageTitle] + labels).map(entry)
            if page == .about {
                items.append(Entry(id: "\(page):contact:MacMix", page: page, pageTitle: pageTitle, title: "MacMix"))
                items += Edition.shared.aboutSearchLabels.map(entry)
            }
            return items
        }
        cachedEntries = (locale, entries)
        return entries
    }

    private var matches: [Entry] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.localizedEntries().filter { $0.title.localizedStandardContains(query) }
    }

    var body: some View {
        let matches = matches
        ScrollView {
            VStack(spacing: ControlPanelSidebarMetrics.rowSpacing) {
                ForEach(matches) { item in
                    row(for: item)
                }
            }
            .padding(.horizontal, ControlPanelSidebarMetrics.rowOuterInset)
            .padding(.vertical, ControlPanelSidebarMetrics.listVerticalInset)
            .animation(.spring(response: 0.35, dampingFraction: 0.78), value: selectedEntryID)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if matches.isEmpty {
                ContentUnavailableView.search(text: query)
                    .controlSize(.small)
            }
        }
        .onChange(of: query) {
            if let selectedEntryID, !self.matches.contains(where: { $0.id == selectedEntryID }) {
                self.selectedEntryID = nil
            }
        }
    }

    private func row(for item: Entry) -> some View {
        let isSelected = selectedEntryID == item.id
        return ControlPanelSearchResultRow(
            title: item.title,
            pageTitle: item.pageTitle,
            page: item.page
        )
        .padding(.horizontal, ControlPanelSidebarMetrics.rowContentInset)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isSelected {
                ControlPanelSidebarSelectionBackground()
                    .matchedGeometryEffect(id: "selection", in: selectionHighlight)
            }
        }
        .contentShape(Rectangle())
        // Select on press, matching the sidebar rows.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    select(item)
                }
        )
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select(item) }
    }

    private func select(_ item: Entry) {
        if selectedEntryID != item.id {
            selectedEntryID = item.id
        }
        onSelect(item.page)
    }
}

private struct ControlPanelSearchResultRow: View {
    let title: String
    let pageTitle: LocalizedStringResource
    let page: ControlPanelPage

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            ControlPanelSidebarIcon(page: page)
                .alignmentGuide(.firstTextBaseline) { dimensions in
                    dimensions[VerticalAlignment.center]
                        + NSFont.preferredFont(forTextStyle: .body).capHeight / 2
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .fixedSize(horizontal: false, vertical: true)
                Text(pageTitle)
                    .foregroundStyle(.secondary)
            }
            .font(.body)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ControlPanelSidebarRow: View {
    let page: ControlPanelPage

    var body: some View {
        HStack(spacing: 10) {
            ControlPanelSidebarIcon(page: page)

            Text(page.sidebarTitle)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

private struct ControlPanelSidebarIcon: View {
    let page: ControlPanelPage

    var body: some View {
        Image(page.iconAssetName)
            .resizable()
            .interpolation(.high)
            .frame(width: 22, height: 22)
            .shadow(color: .black.opacity(0.16), radius: 1, y: 1)
            .accessibilityHidden(true)
    }
}

private struct ControlPanelDetail: View {
    let selection: ControlPanelPage
    let audioModel: AudioModel
    let systemAudioPermissionStatus: SystemAudioPermissionStatusModel
    let menuBarVisibility: MenuBarVisibilityModel
    let menuBarIconModel: MenuBarIconModel
    @Binding var accentColor: ThemeAccentColor
    @Binding var customAccentColorHex: String
    let hasStudioAccess: Bool
    let inputDeviceLock: InputDeviceLockController
    let systemVolumeTakeover: SystemVolumeTakeoverModel

    var body: some View {
        Group {
            switch selection {
            case .panel:
                ControlPanelPanelPage(audioModel: audioModel)
            case .scenes:
                AudioScenesPage(audioModel: audioModel, isStudioEnabled: hasStudioAccess)
            case .autoDucking:
                AutoDuckingPage(audioModel: audioModel, hasStudioAccess: hasStudioAccess)
            case .blacklist:
                ControlPanelBlacklistPage(audioModel: audioModel)
            case .personalization:
                ControlPanelPersonalizationPage(
                    accentColor: $accentColor,
                    customAccentColorHex: $customAccentColorHex,
                    menuBarIconModel: menuBarIconModel,
                    hasStudioAccess: hasStudioAccess
                )
            case .settings:
                ControlPanelSettingsPage(
                    audioModel: audioModel,
                    menuBarVisibility: menuBarVisibility,
                    hasStudioAccess: hasStudioAccess,
                    inputDeviceLock: inputDeviceLock,
                    systemVolumeTakeover: systemVolumeTakeover
                )
            case .about:
                ControlPanelAboutPage(
                    audioModel: audioModel,
                    systemAudioPermissionStatus: systemAudioPermissionStatus,
                    systemVolumeTakeover: systemVolumeTakeover
                )
            case .license:
                Edition.shared.licensePage()?.makeContent()
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationSplitViewColumnWidth(
            min: ControlPanelLayout.detailMinWidth,
            ideal: ControlPanelLayout.detailIdealWidth
        )
        .overlay {
            ControlPanelTopEdgeFade()
        }
        .toolbar {
            // The page title is drawn with its icon as one item: the system
            // title is laid out apart from toolbar items, and with labels shown
            // under the items it stays centred while the icon rises with them.
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .navigation) {
                    // Keeps the icon where the system placed it beside its own title.
                    ControlPanelToolbarTitle(page: selection)
                        .padding(.leading, 7)
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .navigation) {
                    ControlPanelToolbarTitle(page: selection)
                }
                // Without the system title earlier toolbars have no flexible
                // space, so the page's buttons would follow the title.
                ToolbarItem(placement: .navigation) {
                    Spacer()
                }
            }
        }
    }
}

/// The page's sidebar icon and title, in the system title's font. The window
/// keeps the page title for the Window menu and Mission Control.
private struct ControlPanelToolbarTitle: View {
    let page: ControlPanelPage

    var body: some View {
        HStack(spacing: ControlPanelLayout.pageTitleSpacing) {
            ControlPanelSidebarIcon(page: page)
            Text(page.sidebarTitle)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Softens content scrolling under the transparent toolbar like the soft scroll
/// edge effect of macOS 26, built the same way: a variable blur of what is behind,
/// under a wash of the page background. Both follow one mask, a solid band from
/// the top edge to just above the toolbar's bottom edge, blurred with a Gaussian;
/// it reaches a little below the toolbar. The window's hidden toolbar background
/// turns the system effect off, so this is the only one. It never takes clicks.
private struct ControlPanelTopEdgeFade: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let toolbarHeight = proxy.safeAreaInsets.top
            let height = toolbarHeight + ControlPanelLayout.topEdgeFadeExtent
            ZStack {
                // Before macOS 26 the variable blur only reaches under the opaque
                // toolbar, and the half-resolution backdrop would soften the rows
                // below it, so there the fade is only the wash.
                if #available(macOS 26.0, *) {
                    ControlPanelEdgeBlur(toolbarHeight: toolbarHeight)
                }
                Rectangle()
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .opacity(colorScheme == .dark
                        ? ControlPanelLayout.topEdgeFadeDarkOpacity
                        : ControlPanelLayout.topEdgeFadeOpacity)
                    .mask { Self.falloff(toolbarHeight: toolbarHeight, height: height) }
            }
            .frame(height: height)
            .offset(y: -toolbarHeight)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The system mask: a black band from `extent` above the top edge down to
    /// `midpointInset` above the toolbar's bottom edge, blurred with a Gaussian
    /// of `softness` standard deviation. `y` is measured down from the top edge.
    static func coverage(atY y: Double, toolbarHeight: CGFloat) -> Double {
        let softness = Double(ControlPanelLayout.topEdgeFadeSoftness)
        let bandTop = -Double(ControlPanelLayout.topEdgeFadeExtent)
        let bandBottom = Double(toolbarHeight - ControlPanelLayout.topEdgeFadeMidpointInset)
        func cdf(_ x: Double) -> Double { 0.5 * (1 + erf(x / (softness * 2.0.squareRoot()))) }
        return cdf(bandBottom - y) - cdf(bandTop - y)
    }

    /// The mask sampled every two points.
    private static func falloff(toolbarHeight: CGFloat, height: CGFloat) -> LinearGradient {
        let count = max(Int((height / 2).rounded(.up)), 1)
        let stops = (0...count).map { index -> Gradient.Stop in
            let location = Double(index) / Double(count)
            let coverage = coverage(atY: location * Double(height), toolbarHeight: toolbarHeight)
            return .init(color: .black.opacity(coverage), location: location)
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }
}

/// The blur of the top edge fade: the system effect's backdrop layer and variable
/// blur with the same settings, which pixel comparisons on macOS 26 match. They
/// are private Core Animation classes, looked up by name; without them the fade
/// keeps only its wash.
struct ControlPanelEdgeBlur: NSViewRepresentable {
    let toolbarHeight: CGFloat

    func makeNSView(context: Context) -> ControlPanelEdgeBlurView {
        ControlPanelEdgeBlurView()
    }

    func updateNSView(_ view: ControlPanelEdgeBlurView, context: Context) {
        view.toolbarHeight = toolbarHeight
    }
}

final class ControlPanelEdgeBlurView: NSView {
    var toolbarHeight: CGFloat = 0 {
        didSet { if toolbarHeight != oldValue { needsLayout = true } }
    }

    private var maskedHeight: CGFloat = 0
    private var maskedToolbarHeight: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeBackingLayer() -> CALayer {
        guard let backdrop = NSClassFromString("CABackdropLayer") as? CALayer.Type else { return CALayer() }
        let layer = backdrop.init()
        // Captures what is behind at half resolution, as the system effect does.
        layer.setValue(0.5, forKey: "scale")
        return layer
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard let layer, bounds.height > 0,
              bounds.height != maskedHeight || toolbarHeight != maskedToolbarHeight else { return }
        maskedHeight = bounds.height
        maskedToolbarHeight = toolbarHeight
        guard let filter = Self.variableBlur(maskHeight: bounds.height, toolbarHeight: toolbarHeight) else { return }
        layer.filters = [filter]
    }

    private static func variableBlur(maskHeight: CGFloat, toolbarHeight: CGFloat) -> NSObject? {
        guard let filterClass = NSClassFromString("CAFilter") as? NSObject.Type,
              filterClass.responds(to: NSSelectorFromString("filterWithType:")),
              let filter = filterClass.perform(NSSelectorFromString("filterWithType:"), with: "variableBlur")?
                .takeUnretainedValue() as? NSObject,
              let mask = blurMask(height: maskHeight, toolbarHeight: toolbarHeight) else { return nil }
        filter.setValue(1, forKey: "inputRadius")
        filter.setValue(true, forKey: "inputNormalizeEdges")
        filter.setValue(true, forKey: "inputFade")
        filter.setValue(mask, forKey: "inputMaskImage")
        return filter
    }

    /// The fade's mask through the system effect's color matrix, alpha × 1.25 − 0.25,
    /// so the blur is strongest under the toolbar and clear where the wash is light.
    private static func blurMask(height: CGFloat, toolbarHeight: CGFloat) -> CGImage? {
        let rows = 256
        var pixels = [UInt8](repeating: 0, count: rows * 4)
        for row in 0..<rows {
            let y = (Double(row) + 0.5) / Double(rows) * Double(height)
            let coverage = ControlPanelTopEdgeFade.coverage(atY: y, toolbarHeight: toolbarHeight)
            pixels[row * 4 + 3] = UInt8((min(max(coverage * 1.25 - 0.25, 0), 1) * 255).rounded())
        }
        return pixels.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: 1, height: rows, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage()
        }
    }
}

/// Section header with the switch that shows or hides the section in the menu bar panel.
private struct ControlPanelVisibilityHeader: View {
    let title: LocalizedStringKey
    let accessibilityLabel: LocalizedStringKey
    @Binding var isShown: Bool

    var body: some View {
        // The switch sits at the trailing edge in the form's mini switch size,
        // lined up with the switches on the card below.
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 0)
            Toggle("Show in Panel", isOn: $isShown)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("Show in Panel")
                .accessibilityLabel(accessibilityLabel)
        }
    }
}

enum ControlPanelPage: Hashable {
    case scenes
    case autoDucking
    case panel
    case blacklist
    case personalization
    case settings
    case license
    case about

    var sidebarTitle: LocalizedStringResource {
        switch self {
        case .panel: "Panel"
        case .scenes: "Scene"
        case .autoDucking: "Audio Focus"
        case .blacklist: "Blacklist"
        case .personalization: "Personalization"
        case .settings: "Settings"
        case .license: Edition.shared.licensePage()?.title ?? "Settings"
        case .about: "About"
        }
    }

    /// Light and dark renditions exported from the Icon Composer documents.
    var iconAssetName: String {
        switch self {
        case .panel: "SidebarPanel"
        case .scenes: "SidebarScene"
        case .autoDucking: "SidebarAudioFocus"
        case .blacklist: "SidebarBlacklist"
        case .personalization: "SidebarPersonalization"
        case .settings: "SidebarSettings"
        case .license: Edition.shared.licensePage()?.iconAssetName ?? "SidebarSettings"
        case .about: "SidebarAbout"
        }
    }
}

private struct ControlPanelPanelPage: View {
    let audioModel: AudioModel
    @AppStorage(PanelVisibilityPreference.showsOutput) private var showsOutputInPanel = true
    @AppStorage(PanelVisibilityPreference.showsMix) private var showsMixInPanel = true
    @AppStorage(PanelVisibilityPreference.showsInput) private var showsInputInPanel = true
    @State private var isHiddenSectionExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section {
                ControlPanelVolumeRow(title: "System Volume") {
                    SystemVolumeControl(
                        state: audioModel.outputState,
                        expandsToFill: true,
                        onVolumeChange: audioModel.setSystemOutputVolume,
                        onToggleMute: audioModel.toggleSystemOutputMute
                    )
                }
            }

            ControlPanelOutputs(audioModel: audioModel, showsOutputInPanel: $showsOutputInPanel)
            ControlPanelMix(audioModel: audioModel, showsMixInPanel: $showsMixInPanel)
            ControlPanelInputs(audioModel: audioModel, showsInputInPanel: $showsInputInPanel)
            ControlPanelHiddenItems(audioModel: audioModel, isHiddenSectionExpanded: $isHiddenSectionExpanded)
        }
        .formStyle(.grouped)
        .animation(reduceMotion ? nil : PanelExpansionTiming.animation, value: showsOutputInPanel)
        .animation(reduceMotion ? nil : PanelExpansionTiming.animation, value: showsMixInPanel)
        .animation(reduceMotion ? nil : PanelExpansionTiming.animation, value: showsInputInPanel)
        .animation(reduceMotion ? nil : PanelExpansionTiming.animation, value: isHiddenSectionExpanded)
        .safeAreaInset(edge: .top, spacing: 0) {
            ScenePanelSelectionRow(audio: audioModel)
                .padding(.horizontal, 16)
        }
        .frame(
            minWidth: ControlPanelLayout.detailMinWidth,
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .navigationTitle("Panel")
        .toolbar {
            ToolbarItem(id: "notification-sound", placement: .primaryAction) {
                NotificationSoundMuteButton(isMuted: audioModel.notificationSound.isMuted, toggleMute: audioModel.notificationSound.toggleMute, inToolbar: true)
            }
        }
    }
}

private struct ControlPanelOutputs: View {
    let audioModel: AudioModel
    @Binding var showsOutputInPanel: Bool

    var body: some View {
        let state = audioModel.outputState
        let organization = audioModel.panelOrganization
        let rows = state.panelRows
        let (pinned, unpinned) = organization.partitionedOutputs(rows, key: \.orderKey)
        PanelPinSections(
            pinned: pinned, unpinned: unpinned, id: \.id,
            naturalOrder: rows.map(\.id),
            showRows: showsOutputInPanel && (!pinned.isEmpty || !unpinned.isEmpty),
            togglePin: { organization.togglePinOutput($0.orderKey) }
        ) {
            outputHeader
        } row: { row, isPinned, togglePin in
            let canHide: Bool = switch row {
            case let .device(device): !device.isCurrent
            case .nearby, .airPlay: true
            }
            outputRowView(row, state: state)
                .panelRowOrganizationActions(
                    isPinned: isPinned,
                    onTogglePin: togglePin,
                    onHide: canHide ? { organization.hideOutput(row.hiddenPanelDevice) } : nil
                )
        } placeholder: {
            if showsOutputInPanel {
                EmptyRow(iconName: "app.dashed", title: "No available devices")
            } else {
                EmptyRow(iconName: "eye.slash", title: "Output Hidden in Panel")
            }
        } tail: {
            EmptyView()
        }
    }

    private var outputHeader: some View {
        ControlPanelVisibilityHeader(
            title: "Output",
            accessibilityLabel: "Show output in panel",
            isShown: $showsOutputInPanel
        )
    }

    @ViewBuilder
    private func outputRowView(_ row: OutputRow, state: OutputAudioState) -> some View {
        switch row {
        case let .device(device):
            AudioDeviceRow(
                device: device,
                level: state.panelLevel(for: device),
                battery: state.batteryByDeviceUID[device.uid],
                accessoryControls: state.accessoryControlsByDeviceUID[device.uid],
                reservesAccessoryControlSpace: true,
                onSelect: audioModel.selectOutputDevice,
                onSetListeningMode: audioModel.setListeningMode,
                onSetSpatialAudioMode: audioModel.setSpatialAudioMode
            )
        case let .nearby(accessory):
            NearbyAccessoryRow(
                accessory: accessory,
                state: state,
                onConnect: audioModel.connectNearbyAccessory
            )
        case let .airPlay(receiver):
            AirPlayReceiverRow(
                receiver: receiver,
                reservesAccessoryControlSpace: true,
                startControlCenterConnection: audioModel.startAirPlayConnectionThroughControlCenter
            )
        }
    }
}

private struct ControlPanelMix: View {
    let audioModel: AudioModel
    @Binding var showsMixInPanel: Bool
    @AppStorage(MixVolumePreference.enables200PercentVolume) private var enables200PercentVolume = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let organization = audioModel.panelOrganization
        let apps = audioModel.outputAppsState.apps
        let (pinned, unpinned) = organization.partitionedMixApps(apps, id: \.id)
        let needsPermission = audioModel.outputAppsState.needsSystemAudioPermission
        PanelPinSections(
            pinned: pinned, unpinned: unpinned, id: \.id,
            naturalOrder: apps.map(\.id),
            showRows: showsMixInPanel && !needsPermission && (!pinned.isEmpty || !unpinned.isEmpty),
            togglePin: { organization.togglePinMixApp($0.id) }
        ) {
            mixHeader
        } row: { app, isPinned, togglePin in
            mixRow(app, isPinned: isPinned, onTogglePin: togglePin)
        } placeholder: {
            if !showsMixInPanel {
                EmptyRow(iconName: "eye.slash", title: "Mix Hidden in Panel")
            } else if needsPermission {
                PermissionRequestRow(action: audioModel.requestSystemAudioPermission)
            } else {
                EmptyRow(iconName: "app.dashed", title: "No apps are playing audio")
            }
        } tail: {
            EmptyView()
        }
    }

    private var mixHeader: some View {
        ControlPanelVisibilityHeader(
            title: "Mix",
            accessibilityLabel: "Show mix in panel",
            isShown: $showsMixInPanel
        )
    }

    private func mixRow(
        _ app: AudioAppState, isPinned: Bool, onTogglePin: @escaping () -> Void
    ) -> some View {
        AppVolumeRow(
            app: app,
            maximumVolume: enables200PercentVolume ? 2 : 1,
            audioModel: audioModel,
            layout: .controlPanel,
            isPinned: isPinned,
            onTogglePin: onTogglePin,
            onHide: {
                PanelListMotion.perform(reduceMotion: reduceMotion) {
                    audioModel.addAppToBlacklist(app)
                }
            },
            onToggleMute: audioModel.toggleAppMute,
            onVolumeChange: { volume, app in
                audioModel.setAppVolume(volume, for: app)
            }
        )
    }
}

private struct ControlPanelInputs: View {
    let audioModel: AudioModel
    @Binding var showsInputInPanel: Bool

    var body: some View {
        let organization = audioModel.panelOrganization
        let devices = audioModel.inputState.topology.devices
        let (pinned, unpinned) = organization.partitionedInputs(devices, key: \.panelInputKey)
        PanelPinSections(
            pinned: pinned, unpinned: unpinned, id: \.selectionID,
            naturalOrder: devices.map(\.selectionID),
            showRows: showsInputInPanel && (!pinned.isEmpty || !unpinned.isEmpty),
            togglePin: { organization.togglePinInput($0.panelInputKey) }
        ) {
            inputHeader
        } row: { device, isPinned, togglePin in
            AudioDeviceRow(
                device: device,
                level: audioModel.inputState.topology.level(for: device),
                battery: nil,
                accessoryControls: nil,
                reservesAccessoryControlSpace: false,
                onSelect: audioModel.selectInputDevice
            )
            .panelRowOrganizationActions(
                isPinned: isPinned,
                onTogglePin: togglePin,
                onHide: device.isCurrent ? nil : { organization.hideInput(device.hiddenPanelInputDevice) }
            )
        } placeholder: {
            if showsInputInPanel {
                EmptyRow(iconName: "app.dashed", title: "No available devices")
            } else {
                EmptyRow(iconName: "eye.slash", title: "Input Hidden in Panel")
            }
        } tail: {
            if showsInputInPanel { inputVolumeRow }
        }
    }

    private var inputHeader: some View {
        ControlPanelVisibilityHeader(
            title: "Input",
            accessibilityLabel: "Show input in panel",
            isShown: $showsInputInPanel
        )
    }

    private var inputVolumeRow: some View {
        ControlPanelVolumeRow(title: "Input Volume") {
            InputVolumeControl(
                state: audioModel.inputState,
                showsPercentage: true,
                expandsToFill: true,
                onVolumeChange: audioModel.setInputVolume,
                onToggleMute: audioModel.toggleInputMute
            )
        }
    }
}

private struct ControlPanelHiddenItems: View {
    let audioModel: AudioModel
    @Binding var isHiddenSectionExpanded: Bool
    @State private var hiddenMixPickerAnchor: NSView?
    @ThemeAccentStorage private var accentColor
    @Environment(\.hasStudioAccess) private var hasStudioAccess
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var resolvedAccent: Color {
        accentColor.resolvedColor(hasStudioAccess: hasStudioAccess)
    }

    private var organization: PanelItemOrganizationStore { audioModel.panelOrganization }

    private var hiddenSectionToggleHeader: some View {
        Button {
            isHiddenSectionExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Text("Hidden")
                DisclosureChevron(isExpanded: isHiddenSectionExpanded, font: .caption2.weight(.semibold))
                    .frame(width: 16, height: 16)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TouchTargetButtonStyle(insets: EdgeInsets(), highlightsPress: true))
        .accessibilityValue(isHiddenSectionExpanded ? Text("Expanded") : Text("Collapsed"))
    }

    var body: some View {
        Section {
            if isHiddenSectionExpanded {
                hiddenDevices(organization.hiddenOutputs, devices: audioModel.outputState.panelDevices,
                              key: { OutputRow.orderKey($0) }, remove: organization.unhideOutput)
            }
        } header: {
            VStack(alignment: .leading, spacing: 14) {
                hiddenSectionToggleHeader
                if isHiddenSectionExpanded {
                    Text("Output").foregroundStyle(.secondary)
                }
            }
        }

        if isHiddenSectionExpanded {
            Section {
                if audioModel.audioAppBlacklistState.apps.isEmpty {
                    EmptyRow(iconName: "app.dashed", title: "No hidden apps")
                        .transition(.opacity)
                } else {
                    ForEach(audioModel.audioAppBlacklistState.apps) { entry in
                        HiddenPanelAppRow(
                            name: entry.name,
                            icon: entry.icon ?? PanelItemOrganizationStore.icon(for: entry.bundleID),
                            accentColor: resolvedAccent
                        ) {
                            PanelListMotion.perform(reduceMotion: reduceMotion) {
                                audioModel.removeAppFromBlacklist(entry)
                            }
                        }
                        .transition(PanelListMotion.rowTransition(reduceMotion: reduceMotion))
                    }
                }
                Button("Choose Other App…") {
                    presentHiddenMixAppMenu()
                }
                .buttonStyle(.bordered)
                .foregroundStyle(.primary)
                .tint(.secondary)
                .background { SceneWindowAnchor { hiddenMixPickerAnchor = $0 } }
            } header: {
                Text("Mix").foregroundStyle(.secondary)
            }

            Section {
                hiddenDevices(organization.hiddenInputs, devices: audioModel.inputState.topology.devices,
                              key: { $0.panelInputKey }, remove: organization.unhideInput)
            } header: {
                Text("Input").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func hiddenDevices(
        _ entries: [HiddenPanelDevice], devices: [AudioDevice],
        key: (AudioDevice) -> String, remove: @escaping (String) -> Void
    ) -> some View {
        if entries.isEmpty {
            EmptyRow(iconName: "app.dashed", title: "No hidden devices")
                .transition(.opacity)
        } else {
            let live = Dictionary(devices.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
            ForEach(entries) { entry in
                HiddenPanelDeviceRow(
                    name: entry.name,
                    symbolName: live[entry.id]?.iconName ?? entry.iconName,
                    systemIcon: live[entry.id]?.systemIcon,
                    accentColor: resolvedAccent
                ) {
                    PanelListMotion.perform(reduceMotion: reduceMotion) { remove(entry.id) }
                }
                .transition(PanelListMotion.rowTransition(reduceMotion: reduceMotion))
            }
        }
    }

    private func presentHiddenMixAppMenu() {
        let excludedIDs = Set(audioModel.audioAppBlacklistState.apps.map(\.id))
        let candidates = QuickAddAppMenu.openAppCandidates(
            excluding: excludedIDs,
            audioApps: audioModel.outputAppsState.apps
        )
        QuickAddAppMenu.present(
            from: hiddenMixPickerAnchor,
            candidates: candidates,
            onSelectCandidate: { candidate in
                PanelListMotion.perform {
                    audioModel.addAppsToBlacklist(entries: [
                        AudioAppBlacklistEntry(
                            id: candidate.id,
                            bundleID: candidate.bundleID,
                            name: candidate.name,
                            icon: candidate.icon
                        )
                    ])
                }
            },
            onChooseURLs: { urls in
                PanelListMotion.perform {
                    audioModel.addApplicationsToBlacklist(at: urls)
                }
            }
        )
    }
}

private extension View {

    func panelRowOrganizationContextMenu(
        isPinned: Bool,
        onTogglePin: @escaping () -> Void,
        onHide: (() -> Void)?
    ) -> some View {
        contextMenu {
            Button(action: onTogglePin) {
                Label(
                    isPinned ? "Unpin" : "Pin",
                    systemImage: isPinned ? "pin.slash" : "pin"
                )
            }
            Button {
                onHide?()
            } label: {
                Label("Hide", systemImage: "eye.slash")
            }
            .disabled(onHide == nil)
        }
    }

    func panelRowOrganizationActions(
        isPinned: Bool,
        onTogglePin: @escaping () -> Void,
        onHide: (() -> Void)?
    ) -> some View {
        let hideAction = onHide.map { action in
            { PanelListMotion.perform { action() } }
        }
        return modifier(PanelRowOrganizationActions(isPinned: isPinned, onTogglePin: onTogglePin, onHide: hideAction))
            // A menu inside the List draws AppKit's contextual row outline.
            .panelRowOrganizationContextMenu(
                isPinned: isPinned,
                onTogglePin: onTogglePin,
                onHide: hideAction
            )
    }
}

private struct PanelRowOrganizationActions: ViewModifier {
    let isPinned: Bool
    let onTogglePin: () -> Void
    let onHide: (() -> Void)?

    @State private var rowHeight: CGFloat = 28

    func body(content: Content) -> some View {
        // Keep Form's row insets and separators. A bare List gets special
        // full-width treatment in a grouped Form, so wrap it in a stack.
        HStack(spacing: 0) {
            List {
                swipeRow(content)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if height > 0 { rowHeight = height }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 1)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .frame(height: rowHeight)
            // Plain macOS table cells retain a 6 pt margin even with zero row insets.
            .padding(.horizontal, -6)
        }
    }

    private func swipeRow(_ content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button(action: onTogglePin) {
                    Label(
                        isPinned ? "Unpin" : "Pin",
                        systemImage: isPinned ? "pin.slash.fill" : "pin.fill"
                    )
                }
                .tint(.orange)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if let onHide {
                    Button(action: onHide) {
                        Label("Hide", systemImage: "eye.slash.fill")
                    }
                    .tint(MacMixTint.gray)
                }
            }
    }
}

private struct HiddenPanelDeviceRow: View {
    let name: String
    let symbolName: String
    let systemIcon: NSImage?
    let accentColor: Color
    let onUnhide: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            DeviceIcon(
                symbolName: symbolName,
                systemIcon: systemIcon,
                isCurrent: false
            )

            Text(verbatim: name)
                .font(.body.weight(.medium))
                .lineLimit(1)

            Spacer(minLength: 12)

            HiddenItemRemoveButton(
                accentColor: accentColor,
                accessibilityName: name,
                action: onUnhide
            )
        }
        .padding(.vertical, 3)
    }
}

private struct HiddenPanelAppRow: View {
    let name: String
    let icon: NSImage?
    let accentColor: Color
    let onUnhide: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(image: icon, isMuted: false)

            Text(verbatim: name)
                .font(.body.weight(.medium))
                .lineLimit(1)

            Spacer(minLength: 12)

            HiddenItemRemoveButton(
                accentColor: accentColor,
                accessibilityName: name,
                action: onUnhide
            )
        }
        .padding(.vertical, 3)
    }
}

private struct HiddenItemRemoveButton: View {
    let accentColor: Color
    let accessibilityName: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(accentColor, in: Circle())
        }
        .buttonStyle(TouchTargetButtonStyle())
        .accessibilityLabel(
            Text(
                "Unhide \(accessibilityName)",
                comment: "Accessibility label for unhiding a hidden device or app in the Panel."
            )
        )
        .help(Text("Unhide", comment: "Tooltip for removing an item from the Hidden list in the Panel."))
    }
}

struct QuickAddAppCandidate: Identifiable {
    let id: String
    let bundleID: String
    let name: String
    let icon: NSImage?
}

@MainActor
enum QuickAddAppMenu {
    static func openAppCandidates(
        excluding excludedIDs: Set<String>,
        audioApps: [AudioAppState]
    ) -> [QuickAddAppCandidate] {
        let ownBundleID = Bundle.main.bundleIdentifier
        var byBundleID: [String: QuickAddAppCandidate] = [:]

        for app in audioApps {
            guard !app.bundleID.hasPrefix("pid."),
                  app.bundleID != ownBundleID,
                  !excludedIDs.contains(app.id),
                  !excludedIDs.contains(app.bundleID) else {
                continue
            }
            byBundleID[app.bundleID] = QuickAddAppCandidate(
                id: app.bundleID,
                bundleID: app.bundleID,
                name: app.name,
                icon: app.icon ?? PanelItemOrganizationStore.icon(for: app.bundleID)
            )
        }

        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            guard let bundleID = running.bundleIdentifier,
                  !bundleID.isEmpty,
                  bundleID != ownBundleID,
                  !excludedIDs.contains(bundleID),
                  byBundleID[bundleID] == nil else {
                continue
            }
            let name = running.localizedName
                ?? running.bundleURL.map { FileManager.default.displayName(atPath: $0.path) }
                ?? bundleID
            let icon = running.icon
                ?? running.bundleURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
            byBundleID[bundleID] = QuickAddAppCandidate(
                id: bundleID,
                bundleID: bundleID,
                name: name,
                icon: icon
            )
        }

        return byBundleID.values.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.bundleID < rhs.bundleID : order == .orderedAscending
        }
    }

    static func present(
        from anchor: NSView?,
        candidates: [QuickAddAppCandidate],
        onSelectCandidate: @escaping (QuickAddAppCandidate) -> Void,
        onChooseURLs: @escaping ([URL]) -> Void
    ) {
        guard let anchor else {
            chooseApps(in: nil, onChooseURLs: onChooseURLs)
            return
        }

        let target = MenuTarget()
        let menu = NSMenu()

        for candidate in candidates {
            let item = target.makeItem(title: candidate.name) {
                onSelectCandidate(candidate)
            }
            if let icon = candidate.icon?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
                if #available(macOS 27.0, *) {
                    item.preferredImageVisibility = .visible
                }
            }
            menu.addItem(item)
        }

        if !candidates.isEmpty {
            menu.addItem(.separator())
        }

        let chooseTitle = String(localized: "Choose Other App…")
        let window = anchor.window
        menu.addItem(target.makeItem(title: chooseTitle) {
            chooseApps(in: window, onChooseURLs: onChooseURLs)
        })

        let origin = NSPoint(
            x: 0,
            y: anchor.isFlipped ? anchor.bounds.maxY + 4 : anchor.bounds.minY - 4
        )
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: origin, in: anchor)
        }
    }

    static func chooseApps(in window: NSWindow?, onChooseURLs: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            onChooseURLs(panel.urls)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    @MainActor
    private final class MenuTarget: NSObject {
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
}

/// Lets per-app mix volume sliders go up to 200 percent; turning it off brings
/// louder apps back to 100 percent.
private struct MixVolumeBoostToggle: View {
    let audioModel: AudioModel
    @AppStorage(MixVolumePreference.enables200PercentVolume) private var isEnabled = false

    var body: some View {
        Toggle(isOn: $isEnabled) {
            Text("Enable \(2.0, format: .percent.precision(.fractionLength(0))) Volume",
                 comment: "Settings toggle that lets per-app mix volume sliders boost above 100 percent.")
        }
        .onChange(of: isEnabled) { _, isEnabled in
            if !isEnabled {
                audioModel.clampAppVolumesToUnity()
            }
        }
    }
}

private struct ControlCenterConnectionToggle: View {
    @AppStorage(ControlCenterConnectionPreference.isEnabled) private var isEnabled = false
    @State private var isTrusted = ControlCenterAudioOutputSwitcher.isTrusted

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $isEnabled) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(
                        "Connect Devices Through Control Center (Experimental)",
                        comment: "Studio settings toggle that connects nearby headphones and AirPlay receivers by selecting them in Control Center with Accessibility."
                    )
                    Text(
                        "Uses Accessibility to switch Bluetooth headphones and AirPlay devices faster. Control Center opens briefly.",
                        comment: "Description below the setting that connects devices through Control Center."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            // Like taking over the volume keys: turning it on asks for access.
            .onChange(of: isEnabled) { _, isOn in
                if isOn, !ControlCenterAudioOutputSwitcher.isTrusted {
                    isTrusted = SystemVolumeKeyInterceptor.requestAccessibilityPermission()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                isTrusted = ControlCenterAudioOutputSwitcher.isTrusted
            }

            if isEnabled, !isTrusted {
                AccessibilityPermissionRow {
                    isTrusted = SystemVolumeKeyInterceptor.requestAccessibilityPermission()
                    guard let url = URL(
                        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                    ) else { return }
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}

private struct ControlPanelBlacklistPage: View {
    let audioModel: AudioModel
    @State private var isEditing = false
    @State private var selectedCurrentAppIDs: Set<String> = []
    @State private var selectedBlacklistedAppIDs: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            Form {
                CurrentAudioAppsBlacklistSection(
                    apps: audioModel.outputAppsState.apps,
                    isEditing: isEditing,
                    // Selection stays within one section, so only one batch action applies.
                    allowsSelection: selectedBlacklistedAppIDs.isEmpty,
                    selectedAppIDs: selectedCurrentAppIDs,
                    onToggleSelection: toggleCurrentAppSelection,
                    onAdd: addToBlacklist
                )
                BlacklistedAudioAppsSection(
                    apps: audioModel.audioAppBlacklistState.apps,
                    audioApps: audioModel.outputAppsState.apps,
                    isEditing: isEditing,
                    allowsSelection: selectedCurrentAppIDs.isEmpty,
                    selectedAppIDs: selectedBlacklistedAppIDs,
                    onToggleSelection: toggleBlacklistedAppSelection,
                    onRemove: removeFromBlacklist,
                    onAddCandidate: addCandidateToBlacklist,
                    onChooseApps: addApplicationsToBlacklist
                )
            }
            .formStyle(.grouped)
        }
        .frame(
            minWidth: ControlPanelLayout.detailMinWidth,
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .navigationTitle("Blacklist")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if isEditing {
                    Button(action: addSelectedAppsToBlacklist) {
                        Label("Add", systemImage: "plus")
                    }
                    .labelStyle(.iconOnly)
                    .tint(.red)
                    .disabled(selectedCurrentAppIDs.isEmpty)
                    .help("Add Selected to Blacklist")

                    Button(action: removeSelectedAppsFromBlacklist) {
                        Label("Remove", systemImage: "minus")
                    }
                    .labelStyle(.iconOnly)
                    .tint(.green)
                    .disabled(selectedBlacklistedAppIDs.isEmpty)
                    .help("Remove Selected from Blacklist")
                }

                Button {
                    isEditing.toggle()
                    if !isEditing {
                        selectedCurrentAppIDs.removeAll()
                        selectedBlacklistedAppIDs.removeAll()
                    }
                } label: {
                    if isEditing {
                        Text(
                            "Done",
                            comment: "Toolbar button that finishes editing the audio app blacklist."
                        )
                    } else {
                        Text(
                            "Edit",
                            comment: "Toolbar button that enters batch editing for the audio app blacklist."
                        )
                    }
                }
            }
        }
    }

    private func addSelectedAppsToBlacklist() {
        PanelListMotion.perform {
            audioModel.addAppsToBlacklist(appIDs: selectedCurrentAppIDs)
            selectedCurrentAppIDs.removeAll()
        }
    }

    private func removeSelectedAppsFromBlacklist() {
        PanelListMotion.perform {
            audioModel.removeAppsFromBlacklist(appIDs: selectedBlacklistedAppIDs)
            selectedBlacklistedAppIDs.removeAll()
        }
    }

    private func toggleCurrentAppSelection(_ appID: String) {
        if !selectedCurrentAppIDs.insert(appID).inserted {
            selectedCurrentAppIDs.remove(appID)
        }
    }

    private func toggleBlacklistedAppSelection(_ appID: String) {
        if !selectedBlacklistedAppIDs.insert(appID).inserted {
            selectedBlacklistedAppIDs.remove(appID)
        }
    }

    private func addToBlacklist(_ app: AudioAppState) {
        PanelListMotion.perform {
            selectedCurrentAppIDs.remove(app.id)
            audioModel.addAppToBlacklist(app)
        }
    }

    private func addCandidateToBlacklist(_ candidate: QuickAddAppCandidate) {
        PanelListMotion.perform {
            selectedCurrentAppIDs.remove(candidate.id)
            audioModel.addAppsToBlacklist(entries: [
                AudioAppBlacklistEntry(
                    id: candidate.id,
                    bundleID: candidate.bundleID,
                    name: candidate.name,
                    icon: candidate.icon
                )
            ])
        }
    }

    private func removeFromBlacklist(_ app: AudioAppBlacklistEntry) {
        PanelListMotion.perform {
            selectedBlacklistedAppIDs.remove(app.id)
            audioModel.removeAppFromBlacklist(app)
        }
    }

    private func addApplicationsToBlacklist(_ urls: [URL]) {
        PanelListMotion.perform {
            audioModel.addApplicationsToBlacklist(at: urls)
        }
    }
}

private struct CurrentAudioAppsBlacklistSection: View {
    let apps: [AudioAppState]
    let isEditing: Bool
    let allowsSelection: Bool
    let selectedAppIDs: Set<String>
    let onToggleSelection: (String) -> Void
    let onAdd: (AudioAppState) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Section {
            if apps.isEmpty {
                EmptyRow(
                    iconName: "app.dashed",
                    title: "No current audio apps"
                )
                .padding(.vertical, 1)
                .transition(.opacity)
            } else {
                ForEach(apps) { app in
                    CurrentAudioAppBlacklistRow(
                        name: app.name,
                        icon: app.icon,
                        isEditing: isEditing,
                        allowsSelection: allowsSelection,
                        isSelected: selectedAppIDs.contains(app.id),
                        onToggleSelection: {
                            onToggleSelection(app.id)
                        },
                        onAdd: {
                            onAdd(app)
                        }
                    )
                    .transition(PanelListMotion.rowTransition(reduceMotion: reduceMotion))
                }
            }
        } header: {
            Text("Current")
        }
    }
}

private struct BlacklistedAudioAppsSection: View {
    let apps: [AudioAppBlacklistEntry]
    let audioApps: [AudioAppState]
    let isEditing: Bool
    let allowsSelection: Bool
    let selectedAppIDs: Set<String>
    let onToggleSelection: (String) -> Void
    let onRemove: (AudioAppBlacklistEntry) -> Void
    let onAddCandidate: (QuickAddAppCandidate) -> Void
    let onChooseApps: ([URL]) -> Void
    @State private var pickerAnchor: NSView?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Section {
            if apps.isEmpty {
                EmptyRow(
                    iconName: "app.dashed",
                    title: "No blacklisted apps"
                )
                .padding(.vertical, 1)
                .transition(.opacity)
            } else {
                ForEach(apps) { app in
                    BlacklistedAudioAppRow(
                        name: app.name,
                        icon: app.icon,
                        isEditing: isEditing,
                        allowsSelection: allowsSelection,
                        isSelected: selectedAppIDs.contains(app.id),
                        onToggleSelection: {
                            onToggleSelection(app.id)
                        },
                        onRemove: {
                            onRemove(app)
                        }
                    )
                    .transition(PanelListMotion.rowTransition(reduceMotion: reduceMotion))
                }
            }
            Button("Choose Other App…") {
                let candidates = QuickAddAppMenu.openAppCandidates(
                    excluding: Set(apps.map(\.id)),
                    audioApps: audioApps
                )
                QuickAddAppMenu.present(
                    from: pickerAnchor,
                    candidates: candidates,
                    onSelectCandidate: onAddCandidate,
                    onChooseURLs: onChooseApps
                )
            }
            .foregroundStyle(.primary)
            .tint(.secondary)
            .background { SceneWindowAnchor { pickerAnchor = $0 } }
        } header: {
            Text("Blacklist")
        }
    }
}

private struct CurrentAudioAppBlacklistRow: View {
    let name: String
    let icon: NSImage?
    let isEditing: Bool
    let allowsSelection: Bool
    let isSelected: Bool
    let onToggleSelection: () -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if isEditing {
                AudioAppBlacklistSelectionButton(
                    isSelected: isSelected,
                    action: onToggleSelection
                )
                .disabled(!allowsSelection)
            }

            AppIcon(image: icon, isMuted: false)

            Text(name)
                .font(.body.weight(.medium))
                .lineLimit(1)

            Spacer(minLength: 12)

            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(.red, in: Circle())
            }
            .buttonStyle(TouchTargetButtonStyle())
            .accessibilityLabel("Add to Blacklist")
            .help("Add to Blacklist")
        }
        .padding(.vertical, 3)
        .modifier(BlacklistRowSelectionTap(isEditing: isEditing && allowsSelection, action: onToggleSelection))
    }
}

private struct BlacklistedAudioAppRow: View {
    let name: String
    let icon: NSImage?
    let isEditing: Bool
    let allowsSelection: Bool
    let isSelected: Bool
    let onToggleSelection: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if isEditing {
                AudioAppBlacklistSelectionButton(
                    isSelected: isSelected,
                    action: onToggleSelection
                )
                .disabled(!allowsSelection)
            }

            AppIcon(image: icon, isMuted: false)

            Text(name)
                .font(.body.weight(.medium))
                .lineLimit(1)

            Spacer(minLength: 12)

            Button(action: onRemove) {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(.green, in: Circle())
            }
            .buttonStyle(TouchTargetButtonStyle())
            .accessibilityLabel("Remove from Blacklist")
            .help("Remove from Blacklist")
        }
        .padding(.vertical, 3)
        .modifier(BlacklistRowSelectionTap(isEditing: isEditing && allowsSelection, action: onToggleSelection))
    }
}

private struct AudioAppBlacklistSelectionButton: View {
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            DrawSwapSymbol(name: isSelected ? "checkmark.circle.fill" : "circle") {
                Image(systemName: $0)
                    .font(.title3)
                    .foregroundStyle(
                        isSelected ? Color.accentColor : Color.secondary
                    )
            }
        }
        .buttonStyle(TouchTargetButtonStyle(insets: EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 5)))
        .accessibilityLabel("Toggle Selection")
    }
}

/// While editing, a tap anywhere on the row toggles its selection, as in
/// system lists; the row's own buttons still take their taps first.
private struct BlacklistRowSelectionTap: ViewModifier {
    let isEditing: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(TapGesture().onEnded(action), including: isEditing ? .all : .subviews)
    }
}

extension EnvironmentValues {
    @Entry var usesCompactSettingsLayout = false
}

struct ControlPanelVolumeRow<Control: View>: View {
    let title: LocalizedStringKey
    private let control: Control
    @Environment(\.usesCompactSettingsLayout) private var compactSettings

    init(title: LocalizedStringKey, @ViewBuilder control: () -> Control) {
        self.title = title
        self.control = control()
    }

    var body: some View {
        HStack(spacing: compactSettings ? 12 : 16) {
            Text(title)
                .font(.body)
                .lineLimit(1)
                .frame(width: compactSettings ? 72 : 105, alignment: .leading)

            control
                .labelsHidden()
                .frame(maxWidth: .infinity)
        }
    }
}

private struct ControlPanelPersonalizationPage: View {
    @Binding var accentColor: ThemeAccentColor
    @Binding var customAccentColorHex: String
    @Bindable var menuBarIconModel: MenuBarIconModel
    let hasStudioAccess: Bool
    @AppStorage(PanelVisibilityPreference.showsNowPlaying) private var showsNowPlayingInPanel = true

    var body: some View {
        Form {
            Section {
                ThemeColorPicker(
                    selection: $accentColor,
                    customColorHex: $customAccentColorHex
                )
                .disabled(!hasStudioAccess)
            } header: {
                StudioPromptHeader(title: "Appearance")
            }

            Section {
                MenuBarIconStylePicker(
                    selection: $menuBarIconModel.style
                )

                Toggle(isOn: $menuBarIconModel.dynamicallySwitchesIcon) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            "Dynamically Switch Icon",
                            comment: "Personalization toggle that briefly displays the corresponding icon in the menu bar when switching output devices or scenes."
                        )
                        Text(
                            "Briefly shows the corresponding icon when switching output devices or scenes.",
                            comment: "Subtitle explaining the Dynamically Switch Icon toggle in Personalization settings."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
            } header: {
                Text(
                    "Menu Bar Icon",
                    comment: "Section title for customizing the MacMix menu bar icon."
                )
            }
            .disabled(!hasStudioAccess)

            Section {
                Toggle(isOn: $showsNowPlayingInPanel) {
                    Text(
                        "Show at Top of Menu Bar Panel",
                        comment: "Settings toggle that controls whether current media sessions appear at the top of the menu bar panel."
                    )
                }
                .toggleStyle(.switch)
                .disabled(!hasStudioAccess)

                LockScreenNowPlayingSettingsToggle()
                    .disabled(!hasStudioAccess)
                #if DEBUG
                LockScreenNowPlayingPreviewPicker()
                    .disabled(!hasStudioAccess)
                #endif
            } header: {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Now Playing")
                    LockScreenNowPlayingInteractivePreview()
                        // Grouped form headers inset content 10 pt beyond the 20 pt card margin.
                        .padding(.horizontal, -10)
                }
                .padding(.bottom, 6)
            }
        }
        .formStyle(.grouped)
        .frame(
            minWidth: ControlPanelLayout.detailMinWidth,
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .navigationTitle("Personalization")
    }
}

/// A section title with the edition's badge for settings that need Studio.
private struct StudioRequirementHeader: View {
    let title: LocalizedStringKey

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            Edition.shared.studioPrompt(.requirementBadge)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ControlPanelSettingsPage: View {
    let audioModel: AudioModel
    let menuBarVisibility: MenuBarVisibilityModel
    let hasStudioAccess: Bool
    let inputDeviceLock: InputDeviceLockController
    let systemVolumeTakeover: SystemVolumeTakeoverModel
    @AppStorage(AccessoryDetailsVisibilityPreference.showsAccessoryDetails) private var showsAccessoryDetails = true

    var body: some View {
        Form {
            Section {
                OpenAtLoginToggle()
                ShowInMenuBarToggle(menuBarVisibility: menuBarVisibility)
                MixVolumeBoostToggle(audioModel: audioModel)
                Toggle(isOn: $showsAccessoryDetails) {
                    Text(
                        "Show Battery, Listening Mode, and Spatial Audio",
                        comment: "Settings toggle that controls whether output device rows show battery status and expandable listening mode and Spatial Audio controls."
                    )
                }
                .toggleStyle(.switch)
            } header: {
                Text("General")
            }

            AdvancedSettingsSection(
                audioModel: audioModel,
                inputDeviceLock: inputDeviceLock
            )
            .disabled(!hasStudioAccess)

            AccessibilitySettingsSection(systemVolumeTakeover: systemVolumeTakeover)
                .disabled(!hasStudioAccess)
        }
        .formStyle(.grouped)
        .frame(
            minWidth: ControlPanelLayout.detailMinWidth,
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .navigationTitle("Settings")
    }
}

private struct AdvancedSettingsSection: View {
    let audioModel: AudioModel
    let inputDeviceLock: InputDeviceLockController

    var body: some View {
        @Bindable var inputDeviceLock = inputDeviceLock

        Section {
            CustomEqualizerSettingsToggle(audioModel: audioModel)
            MultiOutputSettingsToggle(audioModel: audioModel)

            Toggle(isOn: $inputDeviceLock.isEnabled) {
                Text(
                    "Lock Input Device",
                    comment: "Pro settings toggle that prevents newly connected input devices from replacing the user's selected input device."
                )
            }
            .toggleStyle(.switch)
        } header: {
            StudioRequirementHeader(title: "Advanced")
        }
    }
}

private struct AccessibilitySettingsSection: View {
    @Bindable var systemVolumeTakeover: SystemVolumeTakeoverModel

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $systemVolumeTakeover.isEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            "Take Over System Volume Controls",
                            comment: "Pro settings toggle that lets MacMix handle the system volume media keys."
                        )
                        Text("When you press a volume key on the keyboard, MacMix adjusts the volume and shows the volume panel you selected.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)

                if systemVolumeTakeover.isEnabled {
                    SystemVolumePanelModePicker(
                        selection: $systemVolumeTakeover.panelMode
                    )

                    if !systemVolumeTakeover.hasAccessibilityPermission {
                        AccessibilityPermissionRow(
                            onOpenSettings: {
                                systemVolumeTakeover.requestAccessibilityPermission()
                                systemVolumeTakeover.openAccessibilitySettings()
                            }
                        )
                    }
                }
            }
            MixVolumeShortcutPicker(model: systemVolumeTakeover)
            ControlCenterConnectionToggle()
        } header: {
            StudioRequirementHeader(title: "Accessibility")
        }
        .animation(.smooth(duration: 0.2), value: systemVolumeTakeover.isEnabled)
    }
}

private struct LockScreenNowPlayingSettingsToggle: View {
    @AppStorage(LockScreenNowPlayingController.enabledKey) private var isEnabled = false

    var body: some View {
        Toggle(isOn: $isEnabled) {
            Text(
                "Show on Lock Screen",
                comment: "Settings toggle that controls whether a Now Playing card with media controls appears on the lock screen."
            )
        }
        .toggleStyle(.switch)
    }
}

#if DEBUG
/// Shows the lock screen card on the desktop too, with its text forced light or dark,
/// to check its look without locking. Debug builds only.
private struct LockScreenNowPlayingPreviewPicker: View {
    @AppStorage(LockScreenNowPlayingController.previewModeKey) private var mode = LockScreenNowPlayingController.PreviewMode.off.rawValue

    var body: some View {
        Picker(selection: $mode) {
            Text(verbatim: "Off").tag(LockScreenNowPlayingController.PreviewMode.off.rawValue)
            Text(verbatim: "Light").tag(LockScreenNowPlayingController.PreviewMode.light.rawValue)
            Text(verbatim: "Dark").tag(LockScreenNowPlayingController.PreviewMode.dark.rawValue)
        } label: {
            Text(verbatim: "Preview (debug)")
        }
        .pickerStyle(.menu)
        .tint(nil)
    }
}
#endif

private struct SystemVolumePanelModePicker: View {
    @Binding var selection: SystemVolumePanelMode

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(SystemVolumePanelMode.allCases) { mode in
                SystemVolumePanelModeOption(
                    mode: mode,
                    isSelected: selection == mode,
                    action: { selection = mode }
                )
            }
        }
        .padding(.vertical, 8)
    }
}

private struct SystemVolumePanelModeOption: View {
    let mode: SystemVolumePanelMode
    let isSelected: Bool
    let action: () -> Void

    private static let ringWidth: CGFloat = 3
    private static let ringGap: CGFloat = 1

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                // Like the Appearance previews: the selected one has an accent ring
                // around it and a bold title.
                SystemVolumePanelModePreview(mode: mode)
                    .overlay {
                        if isSelected {
                            let inset = Self.ringWidth + Self.ringGap
                            RoundedRectangle(cornerRadius: 8 + inset, style: .continuous)
                                .strokeBorder(.tint, lineWidth: Self.ringWidth)
                                .padding(-inset)
                        }
                    }

                Text(mode.title)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(mode.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(
            isSelected
                ? Text("Selected", comment: "Accessibility value for the selected temporary panel mode.")
                : Text("Not Selected", comment: "Accessibility value for an unselected temporary panel mode.")
        )
    }
}

private struct AccessibilityPermissionRow: View {
    let onOpenSettings: () -> Void

    var body: some View {
        // An HStack keeps the label centred on the button; LabeledContent
        // aligned it to the first text baseline, which sat high in the row.
        HStack(alignment: .center) {
            Label(
                "Accessibility Permission Required",
                systemImage: "exclamationmark.triangle.fill"
            )
            .foregroundStyle(.orange)

            Spacer(minLength: 12)

            Button(
                "Open Accessibility Settings",
                action: onOpenSettings
            )
        }
    }
}

private extension SystemVolumePanelMode {
    var title: LocalizedStringResource {
        switch self {
        case .systemVolume:
            "System Volume Only"
        case .outputPanel:
            "Output Panel"
        case .fullPanel:
            "Full Panel"
        }
    }
}

private struct ThemeColorPicker: View {
    private static let swatchColumnWidth: CGFloat = 36
    private static let swatchCircleDiameter: CGFloat = 22

    @Binding var selection: ThemeAccentColor
    @Binding var customColorHex: String
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var hoveredColor: ThemeAccentColor?
    @State private var showsCustomColorPopover = false
    @State private var popoverInitialColor = CustomThemeAccentColor(nsColor: .controlAccentColor)
        ?? CustomThemeAccentColor(red: 0, green: 0.478431, blue: 1)

    private var displayedLabelColor: ThemeAccentColor {
        isEnabled ? (hoveredColor ?? selection) : selection
    }

    private var customColor: Color {
        ThemeAccentColor.customColor(forHex: customColorHex)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("Theme Color")

            Spacer(minLength: 12)

            HStack(spacing: 0) {
                ForEach(ThemeAccentColor.allCases) { accentColor in
                    ThemeColorSwatch(
                        accentColor: accentColor,
                        ringColor: accentColor == .custom ? customColor : accentColor.color,
                        columnWidth: Self.swatchColumnWidth,
                        circleDiameter: Self.swatchCircleDiameter,
                        isSelected: selection == accentColor,
                        showsLabel: displayedLabelColor == accentColor,
                        showsPopover: accentColor == .custom ? $showsCustomColorPopover : nil,
                        popoverInitialColor: popoverInitialColor
                    ) {
                        selectAccentColor(accentColor)
                    }
                }
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                handleContinuousHover(phase)
            }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled {
                hoveredColor = nil
                showsCustomColorPopover = false
                ThemeCustomColorCommitter.shared.cancelPending()
            }
        }
        .onDisappear {
            hoveredColor = nil
            showsCustomColorPopover = false
        }
    }

    private func selectAccentColor(_ accentColor: ThemeAccentColor) {
        if accentColor == .custom {
            popoverInitialColor = resolvedInitialCustomColor()
            showsCustomColorPopover = true
        } else {
            showsCustomColorPopover = false
            ThemeCustomColorCommitter.shared.cancelPending()
            selection = accentColor
        }
    }

    private func resolvedInitialCustomColor() -> CustomThemeAccentColor {
        if selection == .custom,
           let stored = CustomThemeAccentColor(hex: customColorHex) {
            return stored
        }
        return CustomThemeAccentColor(nsColor: selection.nsColor)
            ?? CustomThemeAccentColor(nsColor: .controlAccentColor)
            ?? CustomThemeAccentColor(red: 0, green: 0.478431, blue: 1)
    }

    private func handleContinuousHover(_ phase: HoverPhase) {
        guard isEnabled else {
            hoveredColor = nil
            return
        }

        switch phase {
        case .active(let location):
            guard location.y >= 0, location.y <= Self.swatchCircleDiameter else {
                hoveredColor = nil
                return
            }

            let colors = ThemeAccentColor.allCases
            let totalWidth = CGFloat(colors.count) * Self.swatchColumnWidth
            let outerInset = (Self.swatchColumnWidth - Self.swatchCircleDiameter) / 2
            let x = layoutDirection == .rightToLeft ? totalWidth - location.x : location.x
            guard x >= outerInset, x <= totalWidth - outerInset else {
                hoveredColor = nil
                return
            }

            let index = min(max(Int(x / Self.swatchColumnWidth), 0), colors.count - 1)
            let offsetInColumn = x - CGFloat(index) * Self.swatchColumnWidth
            if offsetInColumn >= outerInset && offsetInColumn <= Self.swatchColumnWidth - outerInset {
                hoveredColor = colors[index]
            }
            // Otherwise the pointer is in the horizontal buffer between two circles:
            // keep the currently displayed label unchanged.
        case .ended:
            hoveredColor = nil
        }
    }
}

private struct ThemeColorSwatch: View {
    let accentColor: ThemeAccentColor
    let ringColor: Color
    let columnWidth: CGFloat
    let circleDiameter: CGFloat
    let isSelected: Bool
    let showsLabel: Bool
    let showsPopover: Binding<Bool>?
    let popoverInitialColor: CustomThemeAccentColor
    let action: () -> Void

    private static let customWheelGradient = AngularGradient(
        gradient: Gradient(stops: [
            .init(color: Color(red: 1.00, green: 0.23, blue: 0.19), location: 0.00),
            .init(color: Color(red: 1.00, green: 0.58, blue: 0.00), location: 0.12),
            .init(color: Color(red: 1.00, green: 0.80, blue: 0.00), location: 0.22),
            .init(color: Color(red: 0.20, green: 0.78, blue: 0.35), location: 0.33),
            .init(color: Color(red: 0.00, green: 0.78, blue: 0.75), location: 0.44),
            .init(color: Color(red: 0.00, green: 0.48, blue: 1.00), location: 0.54),
            .init(color: Color(red: 0.35, green: 0.34, blue: 0.84), location: 0.66),
            .init(color: Color(red: 0.69, green: 0.32, blue: 0.87), location: 0.77),
            .init(color: Color(red: 1.00, green: 0.18, blue: 0.52), location: 0.89),
            .init(color: Color(red: 1.00, green: 0.23, blue: 0.19), location: 1.00),
        ]),
        center: .center
    )

    private var fillStyle: AnyShapeStyle {
        accentColor == .custom
            ? AnyShapeStyle(Self.customWheelGradient)
            : AnyShapeStyle(accentColor.color)
    }

    private var swatchButton: some View {
        Button(action: action) {
            Circle()
                .fill(fillStyle)
                .frame(width: circleDiameter, height: circleDiameter)
                .overlay {
                    Circle()
                        .stroke(
                            isSelected ? ringColor : .clear,
                            lineWidth: 3
                        )
                        .padding(-3)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(accentColor.localizedName))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    var body: some View {
        VStack(spacing: 5) {
            if let showsPopover {
                swatchButton
                    .popover(isPresented: showsPopover, arrowEdge: .bottom) {
                        ThemeColorPopover(initialColor: popoverInitialColor)
                    }
            } else {
                swatchButton
            }

            Text(accentColor.localizedName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .opacity(showsLabel ? 1 : 0)
                .accessibilityHidden(true)
        }
        .frame(width: columnWidth)
    }
}

private struct ShowInMenuBarToggle: View {
    let menuBarVisibility: MenuBarVisibilityModel

    var body: some View {
        @Bindable var menuBarVisibility = menuBarVisibility

        Toggle(
            "Show in Menu Bar",
            isOn: $menuBarVisibility.isVisible
        )
        .toggleStyle(.switch)
    }
}

private struct PanelVisibilityHeader: View {
    let title: LocalizedStringKey
    let accessibilityLabel: LocalizedStringKey
    @Binding var isVisible: Bool

    var body: some View {
        HStack {
            Text(title)
                .font(.headline.weight(.semibold))

            Spacer()

            Toggle(accessibilityLabel, isOn: $isVisible)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

private struct ControlPanelAboutPage: View {
    let audioModel: AudioModel
    let systemAudioPermissionStatus: SystemAudioPermissionStatusModel
    let systemVolumeTakeover: SystemVolumeTakeoverModel
    @State private var bluetoothPermission = BluetoothPermissionModel()
    @State private var localNetworkPermission = LocalNetworkPermissionModel()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section {
                AboutVersionRow()
                Edition.shared.aboutSettingsRows()
            } header: {
                Group {
                    if let header = Edition.shared.aboutHeader() {
                        header
                    } else {
                        AboutBrandHeader()
                    }
                }
                .padding(.vertical, 16)
                .foregroundStyle(.primary)
            }

            Section {
                PermissionAccessRow(
                    title: "System Audio Recording",
                    description: "Mixes app audio locally. Never recorded or uploaded.",
                    isAuthorized: systemAudioPermissionStatus.isAuthorized,
                    isRequired: true,
                    action: audioModel.openSystemAudioRecordingSettingsForAuthorization
                )

                PermissionAccessRow(
                    title: "Bluetooth",
                    description: "Shows battery levels and finds nearby headphones.",
                    isAuthorized: bluetoothPermission.isAuthorized,
                    isBusy: bluetoothPermission.isRequesting
                ) {
                    Task { await bluetoothPermission.requestOrOpenSettings() }
                }

                PermissionAccessRow(
                    title: "Accessibility",
                    description: "Responds to the volume keys and can select audio devices in Control Center. Other keystrokes are never recorded.",
                    isAuthorized: systemVolumeTakeover.hasAccessibilityPermission,
                    action: systemVolumeTakeover.requestAccessibilityPermission
                )

                PermissionAccessRow(
                    title: "Local Network",
                    description: "Finds AirPlay speakers such as HomePod.",
                    isAuthorized: localNetworkPermission.isAuthorized,
                    action: localNetworkPermission.openSettings
                )
            } header: {
                Text("Privacy Information")
            }
            .onAppear {
                bluetoothPermission.refresh()
                systemVolumeTakeover.refreshAccessibilityPermission()
                localNetworkPermission.refresh()
            }
            .onDisappear { localNetworkPermission.stop() }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: NSApplication.didBecomeActiveNotification
                )
            ) { _ in
                bluetoothPermission.refresh()
                localNetworkPermission.refresh()
            }

            DiagnosticAboutSection()
            AboutCredits()
        }
        .formStyle(.grouped)
        .frame(minWidth: ControlPanelLayout.detailMinWidth, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("About")
        .toolbar {
            ToolbarItem(id: "feedback", placement: .primaryAction) {
                Button { openWindow(id: DiagnosticFeedbackView.windowID) } label: {
                    Label("Feedback", systemImage: "exclamationmark.bubble")
                }
                .labelStyle(.iconOnly)
                .help("Feedback")
                .tint(nil)
                .foregroundStyle(.primary)
                .disabled(DiagnosticFeedbackModel.shared.isWorking)
            }
            if let button = Edition.shared.aboutToolbarButton() {
                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
                ToolbarItem(id: "edition", placement: .primaryAction) {
                    button
                }
            }
        }
    }
}

struct AboutBrandHeader: View {
    /// Size of "MacMix" under the icon, shared with editions that draw their own header.
    static let titleSize: CGFloat = 34

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 10) {
            AboutAppIcon(name: colorScheme == .dark ? "AboutAppIconDark" : "AboutAppIconDefault")

            Text(verbatim: "MacMix")
                .font(.system(size: Self.titleSize, weight: .semibold))
        }
        .frame(maxWidth: .infinity)
    }
}

struct AboutAppIcon: View {
    let name: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(name)
            .resizable()
            .interpolation(.high)
            .antialiased(true)
            .scaledToFit()
            .frame(width: 112, height: 112)
            .compositingGroup()
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.22), radius: 18, x: 0, y: 10)
            .accessibilityHidden(true)
    }
}

private struct AboutVersionRow: View {
    var body: some View {
        LabeledContent {
            Text(verbatim: Self.versionText)
        } label: {
            Text("Version")
        }
    }

    private static var versionText: String {
        let version = Edition.shared.displayVersion
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

        let text: String
        switch (version?.isEmpty == false ? version : nil, build?.isEmpty == false ? build : nil) {
        case let (.some(version), .some(build)):
            text = "\(version) (\(build))"
        case let (.some(version), .none):
            text = version
        case let (.none, .some(build)):
            text = build
        case (.none, .none):
            return "—"
        }
        return architectureName.map { "\(text) (\($0))" } ?? text
    }

    // Read from the executable itself, so it names the package that is actually installed.
    private static var architectureName: String? {
        let architectures = Set((Bundle.main.executableArchitectures ?? []).map(\.intValue))
        switch (architectures.contains(NSBundleExecutableArchitectureARM64),
                architectures.contains(NSBundleExecutableArchitectureX86_64)) {
        case (true, true): return "Universal"
        case (true, false): return "Apple Silicon"
        case (false, true): return "Intel"
        case (false, false): return nil
        }
    }
}

private struct PermissionAccessRow: View {
    let title: LocalizedStringResource
    let description: LocalizedStringResource
    let isAuthorized: Bool
    // Missing required permissions are shown in red; optional ones stay quiet.
    var isRequired = false
    var isBusy = false
    let action: () -> Void

    var body: some View {
        if isAuthorized {
            row
                .accessibilityElement(children: .combine)
        } else {
            Button(action: action) {
                row
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
        }
    }

    private var row: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            if isAuthorized {
                Text("Authorized")
                    .foregroundStyle(.green)
            } else if isRequired {
                Text("Go to Authorize")
                    .foregroundStyle(.red)
            } else {
                Text("Not Authorized")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct OpenAtLoginToggle: View {
    @State private var isEnabled = OpenAtLoginToggle.currentStatus
    @State private var isUpdating = false
    @AppStorage("MacMix.HasConfiguredOpenAtLoginDefault") private var hasConfiguredDefault = false

    var body: some View {
        Toggle(
            "Open at Login",
            isOn: Binding(
                get: { isEnabled },
                set: updateLoginItem
            )
        )
        .toggleStyle(.switch)
        .disabled(isUpdating)
        .onAppear {
            enableByDefaultIfNeeded()
        }
    }

    private func enableByDefaultIfNeeded() {
        guard !hasConfiguredDefault else {
            isEnabled = Self.currentStatus
            return
        }

        hasConfiguredDefault = true

        do {
            try SMAppService.mainApp.register()
        } catch {
            hasConfiguredDefault = false
        }

        isEnabled = Self.currentStatus
    }

    private func updateLoginItem(_ shouldEnable: Bool) {
        isUpdating = true
        defer {
            isEnabled = Self.currentStatus
            isUpdating = false
        }

        do {
            if shouldEnable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            return
        }
    }

    private static var currentStatus: Bool {
        switch SMAppService.mainApp.status {
        case .enabled, .requiresApproval:
            true
        default:
            false
        }
    }
}

private enum SystemVolumeSectionTitle {
    case systemVolume
    case deviceName(String)
}

private struct SystemVolumeSection: View {
    let audioModel: AudioModel
    var title: SystemVolumeSectionTitle = .systemVolume

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch title {
            case .systemVolume:
                HStack {
                    Text("System Volume")
                        .font(.headline.weight(.semibold))
                    Spacer()
                    NotificationSoundMuteButton(isMuted: audioModel.notificationSound.isMuted, toggleMute: audioModel.notificationSound.toggleMute)
                }
            case let .deviceName(name):
                Text(name)
                    .font(.headline.weight(.semibold))
            }

            SystemVolumeControl(
                state: audioModel.outputState,
                onVolumeChange: audioModel.setSystemOutputVolume,
                onToggleMute: audioModel.toggleSystemOutputMute
            )
        }
    }
}

/// Mutes and unmutes notification sounds; the bell swings like the iOS silent mode
/// toggle's.
struct NotificationSoundMuteButton: View {
    let isMuted: Bool
    let toggleMute: () -> Void
    /// The toolbar draws its own button around the bell.
    var inToolbar = false

    var body: some View {
        let label = isMuted
            ? String(localized: "Unmute Notification Sounds")
            : String(localized: "Mute Notification Sounds")
        // While ringing, the colours of what it replaced: the panel's secondary
        // symbols, the toolbar's quit button.
        let bell = BellGlyph(isSilent: isMuted, glyphHeight: inToolbar ? 16 : 15)
            .foregroundStyle(inToolbar ? .primary : .secondary)
        if inToolbar {
            // A label, so the toolbar has the text for its overflow menu,
            // customisation and icon-and-text display.
            // Named for the current state, like iOS Control Center's toggle.
            Button(action: toggleMute) {
                Label {
                    Text(isMuted ? "Silent" : "Ring")
                } icon: {
                    bell.frame(width: 24, height: 24)
                }
            }
            .help(label)
        } else {
            Button(action: toggleMute) {
                bell
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TouchTargetButtonStyle())
            .help(label)
            .accessibilityLabel(Text(label))
        }
    }
}

private struct OutputSection: View {
    let audioModel: AudioModel
    @AppStorage("MacMix.OutputSectionExpanded") private var isOutputExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CollapsibleHeader(title: "Output", isExpanded: $isOutputExpanded, animatesToggle: false)

            PanelReveal(isExpanded: isOutputExpanded, spacing: 12) {
                OutputDeviceGroup(
                    state: audioModel.outputState,
                    organization: audioModel.panelOrganization,
                    onSelect: audioModel.selectOutputDevice,
                    onSetListeningMode: audioModel.setListeningMode,
                    onSetSpatialAudioMode: audioModel.setSpatialAudioMode,
                    onConnectNearby: audioModel.connectNearbyAccessory,
                    startAirPlayConnection: audioModel.startAirPlayConnectionThroughControlCenter
                )
            }
        }
    }
}

private struct InputSection: View {
    let audioModel: AudioModel
    @AppStorage("MacMix.InputSectionExpanded") private var isInputExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CollapsibleHeader(title: "Input", isExpanded: $isInputExpanded, animatesToggle: false)

            PanelReveal(isExpanded: isInputExpanded, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    InputDeviceGroup(
                        state: audioModel.inputState,
                        organization: audioModel.panelOrganization,
                        onSelect: audioModel.selectInputDevice
                    )

                    InputVolumeControl(
                        state: audioModel.inputState,
                        onVolumeChange: audioModel.setInputVolume,
                        onToggleMute: audioModel.toggleInputMute
                    )
                    .panelRevealRow()
                }
            }
        }
    }
}

struct SystemVolumeControl: View {
    let state: OutputAudioState
    var expandsToFill = false
    let onVolumeChange: (Double) -> Void
    let onToggleMute: () -> Void

    var body: some View {
        VolumeSliderRow(
            accessibilityName: String(localized: "System Volume"),
            leadingIcon: state.isSystemMuted ? "speaker.slash.fill" : "speaker.fill",
            trailingIcon: "speaker.wave.3.fill",
            percentage: state.systemVolume,
            value: Binding(
                get: { state.systemVolume ?? 0 },
                set: onVolumeChange
            ),
            isEnabled: state.systemVolume != nil,
            isMuted: state.isSystemMuted,
            expandsToFill: expandsToFill,
            onLeadingIconTap: onToggleMute
        )
    }
}

private struct OutputDeviceGroup: View {
    let state: OutputAudioState
    let organization: PanelItemOrganizationStore
    let onSelect: (AudioDevice) -> Void
    let onSetListeningMode: (ListeningMode, AudioDevice) -> Void
    let onSetSpatialAudioMode: (SpatialAudioMode, AudioDevice) -> Void
    let onConnectNearby: (NearbyAudioAccessory) -> Void
    let startAirPlayConnection: (DiscoveredAirPlayReceiver) -> Task<Bool, Never>?

    var body: some View {
        let visibleRows = organization.orderedVisibleOutputs(
            state.panelRows,
            key: \.orderKey
        )
        VStack(alignment: .leading, spacing: 8) {
            if visibleRows.isEmpty {
                EmptyRow(iconName: "app.dashed", title: "No available devices")
                    .panelRevealRow()
            } else {
                ForEach(visibleRows) { row in
                    let isPinned = organization.isOutputPinned(row.orderKey)
                    let canHide: Bool = switch row {
                    case let .device(device): !device.isCurrent
                    case .nearby, .airPlay: true
                    }
                    Group {
                        switch row {
                        case let .device(device):
                            AudioDeviceRow(
                                device: device,
                                level: state.panelLevel(for: device),
                                battery: state.batteryByDeviceUID[device.uid],
                                accessoryControls: state.accessoryControlsByDeviceUID[device.uid],
                                reservesAccessoryControlSpace: true,
                                accessoryControlsPresentation: .menuBarPanel,
                                onSelect: onSelect,
                                onSetListeningMode: onSetListeningMode,
                                onSetSpatialAudioMode: onSetSpatialAudioMode
                            )
                        case let .nearby(accessory):
                            NearbyAccessoryRow(accessory: accessory, state: state, onConnect: onConnectNearby)
                        case let .airPlay(receiver):
                            AirPlayReceiverRow(
                                receiver: receiver,
                                reservesAccessoryControlSpace: true,
                                startControlCenterConnection: startAirPlayConnection
                            )
                        }
                    }
                    .panelRowOrganizationContextMenu(
                        isPinned: isPinned,
                        onTogglePin: {
                            PanelListMotion.perform {
                                organization.togglePinOutput(row.orderKey)
                            }
                        },
                        onHide: canHide ? {
                            PanelListMotion.perform {
                                organization.hideOutput(row.hiddenPanelDevice)
                            }
                        } : nil
                    )
                }
            }
        }
    }
}

// Paired headphones that are advertising nearby but have no output on this Mac.
struct NearbyAccessoryRow: View {
    let accessory: NearbyAudioAccessory
    let state: OutputAudioState
    let onConnect: (NearbyAudioAccessory) -> Void

    private var isConnecting: Bool {
        state.connectingAccessoryAddress == NearbyAudioAccessoryMatcher.canonical(accessory.address)
    }

    private var isDisabled: Bool {
        state.connectingAccessoryAddress != nil
    }

    var body: some View {
        Button {
            onConnect(accessory)
        } label: {
            HStack(spacing: 12) {
                DeviceIcon(
                    symbolName: AudioDeviceCatalog.shared.symbolName(forModelUID: accessory.modelUID) ?? "headphones",
                    systemIcon: nil,
                    isCurrent: false
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(accessory.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)

                    // Same line metrics as DeviceBatterySummary under connected devices.
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isConnecting {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled && !isConnecting ? 0.5 : 1)
        .help(Text("Connect to This Mac"))
        .panelRevealRow()
    }

    private var statusText: String {
        if isConnecting, accessory.availability == .linkedWithoutOutput {
            return String(localized: "Waiting for audio…", comment: "Status of Bluetooth headphones still linked to this Mac, such as AirPods taken out of the ears, while MacMix waits for their audio output to return.")
        }
        if isConnecting {
            return String(localized: "Connecting…", comment: "Status of nearby Bluetooth headphones while this Mac connects to them.")
        }
        switch accessory.availability {
        case .available:
            return String(localized: "Nearby, not connected", comment: "Status of paired Bluetooth headphones that are nearby but connected to no device.")
        case .linkedWithoutOutput:
            return String(localized: "Connected, not used for audio", comment: "Status of Bluetooth headphones still linked to this Mac without an audio output, such as AirPods taken out of the ears.")
        case let .inUse(byDeviceNamed: name?):
            return String(localized: "In use by \(name)", comment: "Status of nearby Bluetooth headphones connected to another device; the placeholder is that device's name.")
        case .inUse(byDeviceNamed: nil):
            return String(localized: "In use by another device", comment: "Status of nearby Bluetooth headphones connected to a device this Mac does not know.")
        }
    }
}

// An AirPlay receiver on the network with no Core Audio output yet. The whole
// row toggles the system picker, and connecting through it also makes the
// receiver the system output.
struct AirPlayReceiverRow: View {
    let receiver: DiscoveredAirPlayReceiver
    var reservesAccessoryControlSpace = false
    // Returns nil when the row should open the system picker.
    var startControlCenterConnection: (DiscoveredAirPlayReceiver) -> Task<Bool, Never>? = { _ in nil }
    var onConnect: () -> Void = {}
    @State private var picker = AirPlayRoutePickerController()
    @State private var isConnecting = false
    @Environment(\.isEnabled) private var isEnabled
    @AppStorage(AccessoryDetailsVisibilityPreference.showsAccessoryDetails) private var showsAccessoryDetails = true

    var body: some View {
        Button {
            connect()
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 12) {
                    DeviceIcon(symbolName: receiver.symbolName, systemIcon: nil, isCurrent: false)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(receiver.name)
                            .font(.body.weight(.medium))
                            .lineLimit(1)

                        Text("AirPlay, not connected", comment: "Status of an AirPlay receiver such as a HomePod that is on the network but not connected to this Mac.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // The picker stays in the hierarchy so a failed attempt can still open it.
                    AirPlayRoutePicker(controller: picker, onPresent: onConnect)
                        .frame(width: OutputRowMetrics.trailingColumnWidth, height: 28)
                        .allowsHitTesting(false)
                        .opacity(isConnecting ? 0 : 1)
                        .overlay {
                            if isConnecting {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                }

                if showsAccessoryDetails, reservesAccessoryControlSpace {
                    Color.clear
                        .frame(width: 18, height: 28)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
        .help(Text("Connect with AirPlay", comment: "Tooltip of an AirPlay receiver row, which opens the system AirPlay picker."))
        .accessibilityLabel(Text(receiver.name))
        .panelRevealRow()
    }

    private func connect() {
        guard !isConnecting else { return }
        let connection = startControlCenterConnection(receiver)
        DiagnosticLog.shared.record("route", "airplay_receiver_tapped", fields: [
            "device": DiagnosticLog.shared.anonymous(receiver.id), "members": String(receiver.memberNames.count),
            "path": connection == nil ? "picker" : "control_center"])
        guard let connection else {
            picker.toggle()
            return
        }
        isConnecting = true
        onConnect()
        Task {
            let connected = await connection.value
            isConnecting = false
            if !connected { picker.toggle() }
        }
    }
}

private struct MixSection: View {
    let audioModel: AudioModel
    @AppStorage("MacMix.MixSectionExpanded") private var isMixExpanded = true
    @AppStorage(MixVolumePreference.enables200PercentVolume) private var enables200PercentVolume = false

    private var maximumVolume: Double {
        enables200PercentVolume ? 2 : 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CollapsibleHeader(title: "Mix", isExpanded: $isMixExpanded, animatesToggle: false)

            PanelReveal(isExpanded: isMixExpanded, spacing: 12) {
                let visibleApps = audioModel.panelOrganization.orderedVisibleMixApps(
                    audioModel.outputAppsState.apps,
                    id: \.id
                )
                VStack(alignment: .leading, spacing: 12) {
                    if audioModel.outputAppsState.needsSystemAudioPermission {
                        PermissionRequestRow(action: audioModel.requestSystemAudioPermission)
                            .panelRevealRow()
                    } else if visibleApps.isEmpty {
                        EmptyRow(iconName: "app.dashed", title: "No apps are playing audio")
                            .panelRevealRow()
                    } else {
                        ForEach(visibleApps) { app in
                            AppVolumeRow(
                                app: app,
                                maximumVolume: maximumVolume,
                                audioModel: audioModel,
                                isPinned: audioModel.panelOrganization.isMixAppPinned(app.id),
                                onTogglePin: {
                                    PanelListMotion.perform {
                                        audioModel.panelOrganization.togglePinMixApp(app.id)
                                    }
                                },
                                onHide: {
                                    PanelListMotion.perform {
                                        audioModel.addAppToBlacklist(app)
                                    }
                                },
                                onToggleMute: audioModel.toggleAppMute,
                                onVolumeChange: { volume, app in
                                    audioModel.setAppVolume(volume, for: app)
                                }
                            )
                        }
                    }
                }
            }
        }
    }
}

private struct InputDeviceGroup: View {
    let state: InputAudioState
    let organization: PanelItemOrganizationStore
    let onSelect: (AudioDevice) -> Void

    var body: some View {
        let visibleDevices = organization.orderedVisibleInputs(state.topology.devices, key: \.panelInputKey)
        VStack(alignment: .leading, spacing: 8) {
            if visibleDevices.isEmpty {
                EmptyRow(iconName: "app.dashed", title: "No available devices")
                    .panelRevealRow()
            } else {
                ForEach(visibleDevices, id: \.selectionID) { device in
                    AudioDeviceRow(
                        device: device,
                        level: state.topology.level(for: device),
                        battery: nil,
                        accessoryControls: nil,
                        reservesAccessoryControlSpace: false,
                        onSelect: onSelect
                    )
                    .panelRowOrganizationContextMenu(
                        isPinned: organization.isInputPinned(device.panelInputKey),
                        onTogglePin: {
                            PanelListMotion.perform {
                                organization.togglePinInput(device.panelInputKey)
                            }
                        },
                        onHide: device.isCurrent ? nil : {
                            PanelListMotion.perform {
                                organization.hideInput(device.hiddenPanelInputDevice)
                            }
                        }
                    )
                }
            }
        }
    }
}

private struct InputVolumeControl: View {
    let state: InputAudioState
    var showsPercentage = false
    var expandsToFill = false
    let onVolumeChange: (Double) -> Void
    let onToggleMute: () -> Void

    var body: some View {
        VolumeSliderRow(
            accessibilityName: String(localized: "Input Volume"),
            leadingIcon: state.isInputMuted ? "mic.slash.fill" : "mic.fill",
            trailingIcon: "mic.and.signal.meter.fill",
            percentage: showsPercentage ? state.inputVolume : nil,
            value: Binding(
                get: { state.inputVolume ?? 0 },
                set: onVolumeChange
            ),
            isEnabled: state.inputVolume != nil,
            isMuted: state.isInputMuted,
            expandsToFill: expandsToFill,
            onLeadingIconTap: onToggleMute
        )
    }
}

private extension EnvironmentValues {
    /// Whether the enclosing `TouchTargetButtonStyle(highlightsPress: true)`
    /// button is pressed, so its glyph can brighten like Control Center's.
    @Entry var isButtonPressed = false
}

/// Passes the press state to the label instead of dimming it like `.plain`.
private struct PressHighlightButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.isButtonPressed, configuration.isPressed)
            .contentShape(Rectangle())
    }
}

/// Disclosure arrow matching system Control Center: shrinks to its center,
/// swaps between `chevron.down` and `chevron.right`, grows back and brightens
/// while pressed. Both symbols stay stacked at one center, since
/// `.symbolEffect(.replace)` pins the outgoing glyph to the new one's corner.
struct DisclosureChevron: View {
    let isExpanded: Bool
    var font: Font = .caption.weight(.semibold)
    @Environment(\.isButtonPressed) private var isPressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedExpanded: Bool
    @State private var progress: CGFloat = 1
    @State private var transitionID = 0

    init(isExpanded: Bool, font: Font = .caption.weight(.semibold)) {
        self.isExpanded = isExpanded
        self.font = font
        _displayedExpanded = State(initialValue: isExpanded)
    }

    var body: some View {
        ZStack {
            Image(systemName: "chevron.down")
                .opacity(displayedExpanded ? 1 : 0)
            Image(systemName: "chevron.right")
                .opacity(displayedExpanded ? 0 : 1)
        }
        .animation(nil, value: displayedExpanded)
        .font(font)
        .foregroundStyle(isPressed ? .primary : .secondary)
        .scaleEffect(0.5 + 0.5 * progress)
        .opacity(0.5 + 0.5 * progress)
        .accessibilityHidden(true)
        .onChange(of: isExpanded) { _, newValue in
            animateChange(to: newValue)
        }
    }

    private func animateChange(to newValue: Bool) {
        transitionID &+= 1
        let currentID = transitionID

        guard !reduceMotion else {
            displayedExpanded = newValue
            progress = 1
            return
        }

        if displayedExpanded == newValue {
            withAnimation(.easeOut(duration: 0.15)) {
                progress = 1
            }
            return
        }

        withAnimation(.easeIn(duration: 0.095), completionCriteria: .logicallyComplete) {
            progress = 0
        } completion: {
            guard transitionID == currentID else { return }
            displayedExpanded = newValue
            withAnimation(.easeOut(duration: 0.15)) {
                progress = 1
            }
        }
    }
}

struct CollapsibleHeader: View {
    private static let expansionAnimation = Animation.smooth(duration: 0.24)

    let title: LocalizedStringKey
    @Binding var isExpanded: Bool
    /// Off where `PanelReveal` animates the content, which a SwiftUI animation
    /// of the toggle would move a second time.
    var animatesToggle = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            if animatesToggle && !reduceMotion {
                withAnimation(Self.expansionAnimation) { isExpanded.toggle() }
            } else {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .font(.headline.weight(.semibold))

                DisclosureChevron(isExpanded: isExpanded, font: .caption2.weight(.semibold))
                    .frame(width: 16, height: 16)

                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TouchTargetButtonStyle(insets: EdgeInsets(), highlightsPress: true))
    }
}

private struct DeviceGroup: View {
    let title: LocalizedStringKey?
    let devices: [AudioDevice]
    let batteryByDeviceUID: [String: AudioDeviceBattery]
    let accessoryControlsByDeviceUID: [String: AudioAccessoryControlState]
    let reservesAccessoryControlSpace: Bool
    var accessoryControlsPresentation: AudioAccessoryControlsPresentation = .plain
    let onSelect: (AudioDevice) -> Void
    var onSetListeningMode: ((ListeningMode, AudioDevice) -> Void)? = nil
    var onSetSpatialAudioMode: ((SpatialAudioMode, AudioDevice) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }

            if devices.isEmpty {
                EmptyRow(iconName: "app.dashed", title: "No available devices")
                    .panelRevealRow()
            } else {
                ForEach(devices, id: \.selectionID) { device in
                    AudioDeviceRow(
                        device: device,
                        battery: batteryByDeviceUID[device.uid],
                        accessoryControls: accessoryControlsByDeviceUID[device.uid],
                        reservesAccessoryControlSpace: reservesAccessoryControlSpace,
                        accessoryControlsPresentation: accessoryControlsPresentation,
                        onSelect: onSelect,
                        onSetListeningMode: onSetListeningMode,
                        onSetSpatialAudioMode: onSetSpatialAudioMode
                    )
                }
            }
        }
    }
}

private enum AccessoryControlsExpansionPreference {
    static func key(for deviceUID: String) -> String {
        "MacMix.AccessoryControlsExpanded.\(deviceUID)"
    }
}

enum AudioAccessoryControlsPresentation {
    case plain
    case menuBarPanel
}

enum OutputRowMetrics {
    // Volume percentages and the AirPlay button share this column.
    static let trailingColumnWidth: CGFloat = 34
}

private struct AudioDeviceRow: View {
    let device: AudioDevice
    let level: AudioDeviceLevel?
    let battery: AudioDeviceBattery?
    let accessoryControls: AudioAccessoryControlState?
    let reservesAccessoryControlSpace: Bool
    var accessoryControlsPresentation: AudioAccessoryControlsPresentation = .plain
    let onSelect: (AudioDevice) -> Void
    var onSetListeningMode: ((ListeningMode, AudioDevice) -> Void)? = nil
    var onSetSpatialAudioMode: ((SpatialAudioMode, AudioDevice) -> Void)? = nil
    @AppStorage(AccessoryDetailsVisibilityPreference.showsAccessoryDetails) private var showsAccessoryDetails = true
    @AppStorage private var isAccessoryControlsExpanded: Bool

    init(
        device: AudioDevice,
        level: AudioDeviceLevel? = nil,
        battery: AudioDeviceBattery?,
        accessoryControls: AudioAccessoryControlState?,
        reservesAccessoryControlSpace: Bool,
        accessoryControlsPresentation: AudioAccessoryControlsPresentation = .plain,
        onSelect: @escaping (AudioDevice) -> Void,
        onSetListeningMode: ((ListeningMode, AudioDevice) -> Void)? = nil,
        onSetSpatialAudioMode: ((SpatialAudioMode, AudioDevice) -> Void)? = nil
    ) {
        self.device = device
        self.level = level
        self.battery = battery
        self.accessoryControls = accessoryControls
        self.reservesAccessoryControlSpace = reservesAccessoryControlSpace
        self.accessoryControlsPresentation = accessoryControlsPresentation
        self.onSelect = onSelect
        self.onSetListeningMode = onSetListeningMode
        self.onSetSpatialAudioMode = onSetSpatialAudioMode
        _isAccessoryControlsExpanded = AppStorage(
            wrappedValue: false,
            AccessoryControlsExpansionPreference.key(for: device.uid)
        )
    }

    var body: some View {
        AudioDeviceRowContent(
            device: level?.applying(to: device) ?? device, battery: battery, accessoryControls: accessoryControls,
            reservesAccessoryControlSpace: reservesAccessoryControlSpace,
            accessoryControlsPresentation: accessoryControlsPresentation,
            onSelect: onSelect, onSetListeningMode: onSetListeningMode,
            onSetSpatialAudioMode: onSetSpatialAudioMode,
            showsAccessoryDetails: showsAccessoryDetails,
            isAccessoryControlsExpanded: $isAccessoryControlsExpanded
        )
    }
}

struct AudioDeviceRowContent: View {
    let device: AudioDevice
    let battery: AudioDeviceBattery?
    let accessoryControls: AudioAccessoryControlState?
    let reservesAccessoryControlSpace: Bool
    var accessoryControlsPresentation: AudioAccessoryControlsPresentation = .plain
    let onSelect: (AudioDevice) -> Void
    var onSetListeningMode: ((ListeningMode, AudioDevice) -> Void)? = nil
    var onSetSpatialAudioMode: ((SpatialAudioMode, AudioDevice) -> Void)? = nil
    let showsAccessoryDetails: Bool
    @Binding var isAccessoryControlsExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    onSelect(device)
                } label: {
                    HStack(spacing: 12) {
                        DeviceIcon(
                            symbolName: device.iconName,
                            systemIcon: device.systemIcon,
                            isCurrent: device.isCurrent
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                                .font(.body.weight(.medium))
                                .lineLimit(1)

                            if showsAccessoryDetails,
                               let battery,
                               battery.hasValue {
                                DeviceBatterySummary(
                                    deviceSymbolName: device.iconName,
                                    battery: battery
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if let volume = device.volume {
                            Text(volume, format: .percent.precision(.fractionLength(0)))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: OutputRowMetrics.trailingColumnWidth, alignment: .center)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(device.isCurrent ? .isSelected : [])

                if showsAccessoryDetails,
                   reservesAccessoryControlSpace {
                    accessoryDisclosureButton
                        .frame(width: 18, height: 28)
                }
            }
            .panelRevealRow()

            PanelReveal(isExpanded: showsAccessoryDetails && isAccessoryControlsExpanded
                            && accessoryControls != nil, spacing: 10) {
                if let accessoryControls {
                    AudioAccessoryControlsPanel(
                        state: accessoryControls,
                        onSetListeningMode: { mode in
                            onSetListeningMode?(mode, device)
                        },
                        onSetSpatialAudioMode: { mode in
                            onSetSpatialAudioMode?(mode, device)
                        }
                    )
                }
            } background: {
                // Drawn by the reveal so the card keeps its settled tint while it opens.
                if accessoryControlsPresentation == .menuBarPanel {
                    RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.5))
                }
            }
        }
    }

    @ViewBuilder
    private var accessoryDisclosureButton: some View {
        if accessoryControls != nil {
            Button {
                isAccessoryControlsExpanded.toggle()
            } label: {
                DisclosureChevron(isExpanded: isAccessoryControlsExpanded)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TouchTargetButtonStyle(insets: EdgeInsets(), highlightsPress: true))
            .accessibilityLabel(Text(device.name))
            .accessibilityValue(isAccessoryControlsExpanded ? Text("Expanded") : Text("Collapsed"))
        } else {
            Color.clear
                .accessibilityHidden(true)
        }
    }
}

struct AudioAccessoryControlsPanel: View {
    let state: AudioAccessoryControlState
    let onSetListeningMode: (ListeningMode) -> Void
    let onSetSpatialAudioMode: (SpatialAudioMode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !state.supportedListeningModes.isEmpty {
                ListeningModeControl(
                    supportedModes: state.supportedListeningModes,
                    selection: state.listeningMode,
                    onSelect: onSetListeningMode
                )
            }

            if !state.supportedListeningModes.isEmpty && state.supportsSpatialAudio {
                Divider().panelRevealRow()
            }

            if state.supportsSpatialAudio {
                SpatialAudioControl(
                    contentKind: state.spatialAudioContentKind,
                    selection: state.spatialAudioMode,
                    isEnabled: state.canSetSpatialAudio,
                    onSelect: onSetSpatialAudioMode
                )
            }
        }
        .padding(12)
    }
}

private struct ListeningModeControl: View {
    let supportedModes: [ListeningMode]
    let selection: ListeningMode?
    let onSelect: (ListeningMode) -> Void

    private let displayOrder: [ListeningMode] = [
        .transparency,
        .adaptive,
        .noiseCancellation,
    ]

    var body: some View {
        let modes = displayOrder.filter(supportedModes.contains)

        VStack(alignment: .leading, spacing: 8) {
            Text("Listening Mode")
                .font(.subheadline.weight(.semibold))
                .panelRevealRow()

            AccessorySegmentedControl(
                options: modes.map { AccessorySegmentOption.listeningMode($0) },
                selection: selection,
                onSelect: onSelect
            )
        }
    }
}

private struct SpatialAudioControl: View {
    let contentKind: SpatialAudioContentKind
    let selection: SpatialAudioMode?
    let isEnabled: Bool
    let onSelect: (SpatialAudioMode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(contentKind.localizedTitle)
                .font(.subheadline.weight(.semibold))
                .panelRevealRow()

            AccessorySegmentedControl(
                options: SpatialAudioMode.allCases.map {
                    AccessorySegmentOption.spatialAudioMode($0)
                },
                selection: selection,
                isEnabled: isEnabled,
                onSelect: onSelect
            )
        }
    }
}

private extension SpatialAudioContentKind {
    var localizedTitle: LocalizedStringKey {
        switch self {
        case .spatialAudio:
            "Spatial Audio"
        case .spatializeStereo:
            "Spatialize Stereo"
        }
    }
}

private struct AccessorySegmentOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: LocalizedStringResource
    let iconName: String

    var id: Value { value }
}

private extension AccessorySegmentOption where Value == ListeningMode {
    static func listeningMode(_ mode: ListeningMode) -> Self {
        switch mode {
        case .transparency:
            Self(value: mode, title: "Transparency", iconName: "person.open.fill")
        case .adaptive:
            Self(value: mode, title: "Adaptive", iconName: "person.and.sparkles.fill")
        case .noiseCancellation:
            Self(value: mode, title: "Noise Cancellation", iconName: "person.closed.fill")
        }
    }
}

private extension AccessorySegmentOption where Value == SpatialAudioMode {
    static func spatialAudioMode(_ mode: SpatialAudioMode) -> Self {
        switch mode {
        case .off:
            Self(value: mode, title: "Off", iconName: "person.spatialaudio.stereo.fill")
        case .fixed:
            Self(value: mode, title: "Fixed", iconName: "person.spatialaudio.stereo.fill")
        case .headTracked:
            Self(value: mode, title: "Head Tracked", iconName: "person.spatialaudio.stereo.3d.fill")
        }
    }
}

private struct AccessorySegmentedControl<Value: Hashable>: View {
    let options: [AccessorySegmentOption<Value>]
    let selection: Value?
    var isEnabled = true
    let onSelect: (Value) -> Void
    @ThemeAccentStorage private var accentColor
    @Environment(\.hasStudioAccess) private var hasStudioAccess

    var body: some View {
        VStack(spacing: 6) {
            if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
                NativeSegmentedControl(
                    segments: options.map {
                        .init(title: String(localized: $0.title), imageName: $0.iconName)
                    },
                    selectedIndex: Binding(
                        get: { options.firstIndex { $0.value == selection } ?? -1 },
                        set: { index in
                            if options.indices.contains(index) {
                                onSelect(options[index].value)
                            }
                        }
                    ),
                    isEnabled: isEnabled,
                    controlSize: .large
                )
                .frame(maxWidth: .infinity)
                .panelRevealRow()
            } else {
                legacyControl
            }

            HStack(alignment: .top, spacing: 0) {
                ForEach(options) { option in
                    Text(option.title)
                        .font(.subheadline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .accessibilityHidden(true)
                }
            }
            .panelRevealRow()
        }
        .opacity(isEnabled ? 1 : 0.5)
    }

    private var legacyControl: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                Button {
                    onSelect(option.value)
                } label: {
                    Image(option.iconName)
                        .font(.body.weight(.semibold))
                        .imageScale(.medium)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .foregroundStyle(selection == option.value ? .white : .primary)
                        .background {
                            if selection == option.value {
                                Capsule(style: .continuous)
                                    .fill(accentColor.resolvedColor(hasStudioAccess: hasStudioAccess))
                                    .padding(2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)
                .accessibilityLabel(Text(option.title))
                .accessibilityAddTraits(selection == option.value ? .isSelected : [])
                .panelRevealRow()
            }
        }
        .background(.quaternary.opacity(0.8), in: Capsule(style: .continuous))
    }
}

struct DeviceBatterySummary: View {
    let deviceSymbolName: String
    let battery: AudioDeviceBattery

    var body: some View {
        let usesEarbudsPresentation = AudioDeviceSFSymbols.usesEarbudsPresentation(
            deviceSymbolName: deviceSymbolName
        )

        HStack(spacing: 10) {
            if let leftLevel = battery.left {
                BatteryMetric(
                    symbolName: AudioDeviceSFSymbols.earbudSymbol(deviceSymbolName: deviceSymbolName, side: .left),
                    level: leftLevel,
                    symbolPlacement: .leading,
                    symbolSize: .compact,
                    accessibilityLabel: "Left earbud battery"
                )
            }

            if let rightLevel = battery.right {
                BatteryMetric(
                    symbolName: AudioDeviceSFSymbols.earbudSymbol(deviceSymbolName: deviceSymbolName, side: .right),
                    level: rightLevel,
                    symbolPlacement: .leading,
                    symbolSize: .compact,
                    accessibilityLabel: "Right earbud battery"
                )
            }

            if battery.left == nil, battery.right == nil, let pairedLevel = battery.pairedLevel {
                BatteryMetric(
                    symbolName: AudioDeviceSFSymbols.pairedBatterySymbol(
                        deviceSymbolName: deviceSymbolName,
                        level: pairedLevel
                    ),
                    level: pairedLevel,
                    symbolPlacement: .leading,
                    symbolSize: .compact,
                    accessibilityLabel: usesEarbudsPresentation
                        ? "Earbuds battery"
                        : "Device battery"
                )
            }

            if battery.left == nil, battery.right == nil, let mainLevel = battery.main {
                BatteryMetric(
                    symbolName: AudioDeviceSFSymbols.batterySymbol(level: mainLevel),
                    level: mainLevel,
                    symbolPlacement: .trailing,
                    symbolSize: .regular,
                    accessibilityLabel: "Device battery"
                )
            }

            if let caseLevel = battery.caseLevel {
                BatteryMetric(
                    symbolName: AudioDeviceSFSymbols.caseBatterySymbol(
                        deviceSymbolName: deviceSymbolName,
                        level: caseLevel
                    ),
                    level: caseLevel,
                    symbolPlacement: .leading,
                    symbolSize: .compact,
                    accessibilityLabel: "Charging case battery"
                )
            }
        }
        .font(.subheadline.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}

private enum BatteryMetricSymbolPlacement {
    case leading
    case trailing
}

private enum BatteryMetricSymbolSize {
    case compact
    case regular

    var font: Font {
        switch self {
        case .compact:
            .subheadline
        case .regular:
            .body
        }
    }
}

private struct BatteryMetric: View {
    let symbolName: String
    let level: Int
    let symbolPlacement: BatteryMetricSymbolPlacement
    let symbolSize: BatteryMetricSymbolSize
    let accessibilityLabel: LocalizedStringKey

    var body: some View {
        HStack(spacing: 3) {
            if symbolPlacement == .leading {
                BatteryMetricIcon(symbolName: symbolName, size: symbolSize)
            }

            Text(Double(level) / 100, format: .percent.precision(.fractionLength(0)))

            if symbolPlacement == .trailing {
                BatteryMetricIcon(symbolName: symbolName, size: symbolSize)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityValue(
            Text(Double(level) / 100, format: .percent.precision(.fractionLength(0)))
        )
    }
}

private struct BatteryMetricIcon: View {
    let symbolName: String
    let size: BatteryMetricSymbolSize

    var body: some View {
        Image(systemName: symbolName)
            .font(size.font)
            .imageScale(.medium)
    }
}

struct AppVolumeRow: View {
    let app: AudioAppState
    let maximumVolume: Double
    var audioModel: AudioModel? = nil
    var layout: AppVolumeRowLayout = .compact
    var isPinned: Bool? = nil
    var onTogglePin: (() -> Void)? = nil
    var onHide: (() -> Void)? = nil
    let onToggleMute: (AudioAppState) -> Void
    let onVolumeChange: (Double, AudioAppState) -> Void

    var body: some View {
        if let audioModel {
            AppEqualizerRow(app: app, audioModel: audioModel, maximumVolume: maximumVolume, layout: layout,
                isPinned: isPinned, onTogglePin: onTogglePin, onHide: onHide,
                onToggleMute: { onToggleMute(app) }, onVolumeChange: { onVolumeChange($0, app) })
        } else { controls }
    }
    private var controls: some View {
        AppVolumeControls(name: app.name, icon: app.icon, levels: { (app.volume, app.isMuted) },
                          maximumVolume: maximumVolume, layout: layout,
                          isPinned: isPinned, onTogglePin: onTogglePin, onHide: onHide,
                          onToggleMute: { onToggleMute(app) },
                          onVolumeChange: { onVolumeChange($0, app) })
    }
}

struct AppVolumeControls: View {
    let name: String
    let icon: NSImage?
    let levels: () -> (volume: Double, isMuted: Bool)
    let maximumVolume: Double
    var layout: AppVolumeRowLayout = .compact
    var audioControlsExpanded: Binding<Bool>? = nil
    var isPinned: Bool? = nil
    var onTogglePin: (() -> Void)? = nil
    var onHide: (() -> Void)? = nil
    let onToggleMute: () -> Void
    let onVolumeChange: (Double) -> Void
    @State private var interaction = Interaction()
    @ThemeAccentStorage private var accentColor
    @Environment(\.hasStudioAccess) private var hasStudioAccess
    @Environment(\.usesCompactSettingsLayout) private var compactSettings

    @Observable fileprivate final class Interaction {
        var isAtUnity = false
        var restoreAnimationTrigger = 0
    }

    private func sliderTint(isMuted: Bool) -> Color {
        if isMuted {
            return MacMixTint.gray
        }

        return accentColor.resolvedColor(hasStudioAccess: hasStudioAccess)
    }

    var body: some View {
        swipeableControls
            .contextMenu { RowContent { menu } }
    }

    @ViewBuilder
    private var menu: some View {
        let (volume, isMuted) = levels()
        Button(action: onToggleMute) {
            Label {
                isMuted ? Text("Unmute") : Text("Mute")
            } icon: {
                Image(systemName: isMuted ? "speaker.wave.2" : "speaker.slash")
            }
        }
        Button {
            restoreVolume()
        } label: {
            Label(MixVolumeRestoreControl.restoreTitle, systemImage: "arrow.clockwise")
        }
        .disabled(abs(volume - 1) < 0.005)
        if let audioControlsExpanded {
            Toggle(isOn: audioControlsExpanded) {
                Text("Audio Controls", tableName: "AppOutputRouting")
            }
        }
        if onTogglePin != nil || onHide != nil {
            Divider()
            if let onTogglePin {
                Button(action: onTogglePin) {
                    Label(
                        isPinned == true ? "Unpin" : "Pin",
                        systemImage: isPinned == true ? "pin.slash" : "pin"
                    )
                }
            }
            if let onHide {
                Button(action: onHide) {
                    Label("Hide", systemImage: "eye.slash")
                }
            }
        }
    }

    // Read live levels inside the cell and menu. Updating the enclosing swipe
    // List on each change makes the native slider thumb move ahead of its track.
    private struct RowContent<Content: View>: View {
        @ViewBuilder let content: () -> Content
        var body: some View { content() }
    }

    @ViewBuilder
    private var swipeableControls: some View {
        if layout == .controlPanel, let isPinned, let onTogglePin, let onHide {
            RowContent { controls }.modifier(PanelRowOrganizationActions(
                isPinned: isPinned, onTogglePin: onTogglePin, onHide: onHide
            ))
        } else {
            controls
        }
    }

    private var controls: some View {
        let (volume, isMuted) = levels()
        return HStack(spacing: 10) {
            Button {
                onToggleMute()
            } label: {
                AppIcon(image: icon, isMuted: isMuted)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TouchTargetButtonStyle(insets: EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 5)))
            .help(isMuted ? String(localized: "Unmute") : String(localized: "Mute"))
            .accessibilityLabel(MuteAccessibility.label(isMuted: isMuted, name: name))

            Text(name)
                .font(.body.weight(.medium))
                .lineLimit(1)
                .frame(
                    minWidth: layout == .controlPanel ? (compactSettings ? 62 : 90) : 60,
                    idealWidth: layout == .controlPanel ? (compactSettings ? 72 : 110) : 60,
                    maxWidth: layout == .controlPanel ? (compactSettings ? 82 : 130) : 60,
                    alignment: .leading
                )

            AppMixVolumeSlider(value: volumeBinding(volume), maximumVolume: maximumVolume,
                               layout: layout, tint: sliderTint(isMuted: isMuted),
                               boostTint: isMuted ? nil : MacMixTint.yellow,
                               restoreAnimationTrigger: interaction.restoreAnimationTrigger)
                .accessibilityLabel(Text(name))

            MixVolumeRestoreControl(value: volume) {
                restoreVolume()
            }
            if let audioControlsExpanded {
                Button { audioControlsExpanded.wrappedValue.toggle() } label: {
                    DisclosureChevron(isExpanded: audioControlsExpanded.wrappedValue)
                        .frame(width: 18, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TouchTargetButtonStyle(
                    insets: EdgeInsets(top: 0, leading: 5, bottom: 0, trailing: 8),
                    highlightsPress: true
                ))
                .accessibilityLabel(Text("Audio Controls", tableName: "AppOutputRouting"))
                .accessibilityValue(audioControlsExpanded.wrappedValue ? Text("Expanded") : Text("Collapsed"))
            }
        }
        .padding(.vertical, 2)
        .frame(
            minWidth: layout == .controlPanel ? 0 : nil,
            maxWidth: layout == .controlPanel ? .infinity : nil
        )
        .panelRevealRow()
        .sensoryFeedback(.alignment, trigger: interaction.isAtUnity) { _, isAtUnity in
            isAtUnity
        }
    }

    private func restoreVolume() {
        interaction.restoreAnimationTrigger &+= 1
        updateVolume(1)
    }

    private func updateVolume(_ volume: Double) {
        interaction.isAtUnity = abs(volume - 1) < 0.005
        onVolumeChange(volume)
    }

    private func volumeBinding(_ volume: Double) -> Binding<Double> {
        Binding(
            get: { min(volume, maximumVolume) },
            set: { updateVolume($0) }
        )
    }

}

extension AppVolumeControls {
    init(name: String, icon: NSImage?, volume: Double, isMuted: Bool, maximumVolume: Double,
         layout: AppVolumeRowLayout = .compact, audioControlsExpanded: Binding<Bool>? = nil,
         onToggleMute: @escaping () -> Void, onVolumeChange: @escaping (Double) -> Void) {
        self.init(name: name, icon: icon, levels: { (volume, isMuted) }, maximumVolume: maximumVolume,
                  layout: layout, audioControlsExpanded: audioControlsExpanded,
                  onToggleMute: onToggleMute, onVolumeChange: onVolumeChange)
    }
}

private struct AnimatableSliderState<Content: View>: View, Animatable {
    var restoreProgress: Double
    var boostWeight: Double
    @ViewBuilder let content: (Double, Double) -> Content

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(restoreProgress, boostWeight) }
        set {
            restoreProgress = newValue.first
            boostWeight = newValue.second
        }
    }

    var body: some View {
        content(restoreProgress, boostWeight)
    }
}

struct AppMixVolumeSlider: View {
    private static let restoreAnimation = Animation.timingCurve(0.30, 0.0, 0.15, 1.0, duration: 0.28)
    private static let tintTransitionAnimation = Animation.easeInOut(duration: 0.24)

    @Binding var value: Double
    let maximumVolume: Double
    var layout: AppVolumeRowLayout = .controlPanel
    var tint: Color = .accentColor
    /// Optional tint used while the displayed value sits above unity.
    var boostTint: Color? = nil
    /// Increment when restoring to unity so the thumb glides along a nonlinear
    /// curve matching `MixVolumeRestoreControl`'s spin while audio updates immediately.
    var restoreAnimationTrigger = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.usesCompactSettingsLayout) private var compactSettings
    @State private var isAnimatingRestore = false
    @State private var restoreFrom: Double = 1
    @State private var restoreTo: Double = 1
    @State private var restoreStep = 0
    @State private var restoreProgress: Double = 0
    @State private var boostWeight: Double
    @State private var restoreAnimationID = 0

    init(
        value: Binding<Double>,
        maximumVolume: Double,
        layout: AppVolumeRowLayout = .controlPanel,
        tint: Color = .accentColor,
        boostTint: Color? = nil,
        restoreAnimationTrigger: Int = 0
    ) {
        self._value = value
        self.maximumVolume = maximumVolume
        self.layout = layout
        self.tint = tint
        self.boostTint = boostTint
        self.restoreAnimationTrigger = restoreAnimationTrigger
        let initiallyBoosted = boostTint != nil && value.wrappedValue > 1.005
        self._boostWeight = State(initialValue: initiallyBoosted ? 1 : 0)
    }

    private struct SyncState: Equatable {
        let value: Double
        let restoreTrigger: Int
        let hasBoostTint: Bool
    }

    var body: some View {
        AnimatableSliderState(restoreProgress: restoreProgress, boostWeight: boostWeight) { animatedProgress, animatedBoostWeight in
            let activeValue = activeValue(for: animatedProgress)
            slider(
                value: Binding(
                    get: { activeValue },
                    set: { newValue in
                        cancelRestore()
                        value = newValue
                    }
                ),
                tint: resolvedTint(boostWeight: animatedBoostWeight)
            )
        }
        .frame(minWidth: layout == .controlPanel ? (compactSettings ? 120 : ControlPanelLayout.mixSliderMinimumWidth) : nil)
        .onChange(of: SyncState(value: value, restoreTrigger: restoreAnimationTrigger, hasBoostTint: boostTint != nil)) { old, new in
            let targetBoostWeight: Double = new.hasBoostTint && new.value > 1.005 ? 1 : 0
            if new.restoreTrigger != old.restoreTrigger {
                animateRestore(from: min(max(old.value, 0), maximumVolume), targetBoostWeight: targetBoostWeight)
            } else if boostWeight != targetBoostWeight {
                // Values that arrive mid-glide (a device reporting its volume
                // back) show once the glide ends; only a drag cuts it short.
                if !reduceMotion && old.hasBoostTint && new.hasBoostTint {
                    withAnimation(Self.tintTransitionAnimation) {
                        boostWeight = targetBoostWeight
                    }
                } else {
                    boostWeight = targetBoostWeight
                }
            }
        }
    }

    private func activeValue(for animatedProgress: Double) -> Double {
        guard isAnimatingRestore else {
            return min(max(value, 0), maximumVolume)
        }
        let p = min(max(animatedProgress - Double(restoreStep - 1), 0), 1)
        return min(max(restoreFrom + (restoreTo - restoreFrom) * p, 0), maximumVolume)
    }

    private func resolvedTint(boostWeight: Double) -> Color {
        guard let boostTint else { return tint }
        let weight = min(max(boostWeight, 0), 1)
        if weight <= 0.001 { return tint }
        if weight >= 0.999 { return boostTint }
        if #available(macOS 15.0, *) {
            return tint.mix(with: boostTint, by: weight, in: .perceptual)
        } else {
            let base = NSColor(tint).usingColorSpace(.sRGB)
            let boost = NSColor(boostTint).usingColorSpace(.sRGB)
            if let base, let boost, let blended = base.blended(withFraction: weight, of: boost) {
                return Color(nsColor: blended)
            }
            return weight > 0.5 ? boostTint : tint
        }
    }

    @ViewBuilder
    private func slider(value: Binding<Double>, tint: Color) -> some View {
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass, maximumVolume > 1 {
            if layout == .controlPanel {
                boostedSlider(value: value, tint: tint).labelsHidden()
            } else {
                boostedSlider(value: value, tint: tint)
            }
        } else {
            Slider(value: value, in: 0...maximumVolume)
                .labelsHidden()
                .tint(tint)
        }
    }

    @available(macOS 26.0, *)
    private func boostedSlider(value: Binding<Double>, tint: Color) -> some View {
        Slider(value: value, in: 0...maximumVolume, label: { EmptyView() }, ticks: { SliderTick(1) })
            .tint(tint)
    }

    /// Ends a glide the user cut short and parks `restoreProgress` at its
    /// target, so the next glide starts from its own beginning.
    private func cancelRestore() {
        guard isAnimatingRestore else { return }
        restoreAnimationID &+= 1
        isAnimatingRestore = false
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            restoreProgress = Double(restoreStep)
        }
    }

    private func animateRestore(from startValue: Double, targetBoostWeight: Double) {
        let target = min(1.0, maximumVolume)
        if isAnimatingRestore { return }
        guard !reduceMotion, abs(startValue - target) > 0.005 else {
            boostWeight = targetBoostWeight
            return
        }

        restoreAnimationID &+= 1
        let currentID = restoreAnimationID
        restoreFrom = startValue
        restoreTo = target
        restoreStep += 1
        isAnimatingRestore = true

        withAnimation(Self.restoreAnimation, completionCriteria: .logicallyComplete) {
            restoreProgress = Double(restoreStep)
            boostWeight = targetBoostWeight
        } completion: {
            guard restoreAnimationID == currentID else { return }
            isAnimatingRestore = false
        }
    }
}

enum AppVolumeRowLayout {
    case compact
    case controlPanel
}

struct MixVolumeRestoreControl: View {
    let value: Double
    let onRestore: () -> Void
    @State private var isHovering = false
    @State private var isRevealedByTap = false
    @State private var rotateTrigger = 0
    /// Keeps the glyph up until its spin ends when the pointer leaves mid-spin.
    @State private var isSpinning = false
    @FocusState private var isFocused

    /// How long the glyph stays after a restore: the spin (about 0.3 s) plus
    /// a pause, so it doesn't vanish the moment it stops.
    private static let spinDuration = Duration.milliseconds(800)

    /// Keyboard focus reveals the glyph like hover does, so the action is visible.
    private var showsRestore: Bool { isHovering || isRevealedByTap || isFocused || isSpinning }

    var body: some View {
        Button(action: activate) {
            ZStack {
                PercentageText(value: value)
                    .opacity(showsRestore ? 0 : 1)

                RestoreGlyph(rotateTrigger: rotateTrigger)
                    .opacity(showsRestore ? 1 : 0)
            }
            .animation(.easeInOut(duration: 0.15), value: showsRestore)
            .frame(width: OutputRowMetrics.trailingColumnWidth, height: 28, alignment: .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressHighlightButtonStyle())
        .focused($isFocused)
        .onHover { isHovering = $0 }
        // A 28 pt target that lays out at 24 pt, so rows without a 28 pt
        // disclosure arrow keep the height of the 24 pt app icon.
        .padding(.vertical, -2)
        .task(id: isRevealedByTap) {
            guard isRevealedByTap, (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            isRevealedByTap = false
        }
        .task(id: rotateTrigger) {
            guard isSpinning, (try? await Task.sleep(for: Self.spinDuration)) != nil else { return }
            isSpinning = false
        }
        .help(Self.restoreTitle)
        .accessibilityLabel(Text(Self.restoreTitle))
        .accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
    }

    /// A pointer always hovers before it clicks. A click without hover comes
    /// from touch, which only reveals the hidden glyph; the next tap restores.
    private func activate() {
        let type = NSApp.currentEvent?.type
        if !showsRestore, type == .leftMouseUp || type == .leftMouseDown {
            isRevealedByTap = true
            return
        }
        isRevealedByTap = false
        isSpinning = true
        rotateTrigger &+= 1
        onRestore()
    }

    private struct RestoreGlyph: View {
        let rotateTrigger: Int
        @Environment(\.isButtonPressed) private var isPressed
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let symbol = Image(systemName: "arrow.clockwise")
                .font(.caption.weight(.semibold))
                .imageScale(.medium)
                .foregroundStyle(isPressed ? .primary : .secondary)

            if #available(macOS 15.0, *) {
                symbol
                    .symbolEffect(.rotate.byLayer, options: .nonRepeating.speed(2.8), value: rotateTrigger)
            } else {
                symbol
                    .rotationEffect(.degrees(Double(rotateTrigger) * 360))
                    .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: rotateTrigger)
            }
        }
    }

    static var restoreTitle: String {
        String(
            localized: "Restore to \(1.0, format: .percent.precision(.fractionLength(0)))",
            comment: "Tooltip and accessibility label for the per-app mix volume restore button."
        )
    }
}

/// Names the audio a mute button acts on, since a panel shows several of them.
enum MuteAccessibility {
    static func label(isMuted: Bool, name: String) -> Text {
        isMuted
            ? Text("Unmute \(name)", comment: "Accessibility label for unmuting the named app or audio, for example an app name or System Volume.")
            : Text("Mute \(name)", comment: "Accessibility label for muting the named app or audio, for example an app name or System Volume.")
    }
}

private struct VolumeSliderRow: View {
    /// What VoiceOver calls the slider and its mute button.
    let accessibilityName: String
    let leadingIcon: String
    let trailingIcon: String
    var percentage: Double? = nil
    @Binding var value: Double
    var isEnabled = true
    var isMuted = false
    var expandsToFill = false
    var maximumVolume: Double = 1
    var onLeadingIconTap: (() -> Void)?
    @ThemeAccentStorage private var accentColor
    @Environment(\.hasStudioAccess) private var hasStudioAccess

    var body: some View {
        HStack(spacing: 10) {
            if let onLeadingIconTap {
                Button(action: onLeadingIconTap) {
                    DrawSwapSymbol(name: leadingIcon) { SliderSymbol(name: $0, isMuted: isMuted) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(TouchTargetButtonStyle(insets: EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 5)))
                .help(isMuted ? String(localized: "Unmute") : String(localized: "Mute"))
                .accessibilityLabel(MuteAccessibility.label(isMuted: isMuted, name: accessibilityName))
            } else {
                SliderSymbol(name: leadingIcon)
            }

            Slider(value: $value, in: 0...maximumVolume)
                .tint(
                    isMuted
                        ? MacMixTint.gray
                        : accentColor.resolvedColor(hasStudioAccess: hasStudioAccess)
                )
                .disabled(!isEnabled)
                .accessibilityLabel(Text(accessibilityName))

            SliderSymbol(name: trailingIcon)

            if let percentage {
                PercentageText(value: percentage)
            }
        }
        .frame(maxWidth: expandsToFill ? .infinity : nil)
        .frame(height: 28)
    }
}

struct PercentageText: View {
    let value: Double

    var body: some View {
        Text(value.formatted(.percent.precision(.fractionLength(0))))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 34, alignment: .center)
    }
}

/// A plain button whose hit area reaches past its visual bounds, since touch
/// on Mac tends to land slightly outside small controls. The label is padded
/// inside the button and the padding is taken back outside, so layout and
/// appearance stay those of `.plain`. A contentShape alone cannot do this:
/// macOS clips a button's hit testing to its own frame.
///
/// With `highlightsPress`, the label is not dimmed on press; instead
/// `isButtonPressed` lets a `DisclosureChevron` or restore glyph brighten.
struct TouchTargetButtonStyle: PrimitiveButtonStyle {
    var insets = EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
    var highlightsPress = false

    func makeBody(configuration: Configuration) -> some View {
        let button = Button(action: configuration.trigger) {
            configuration.label
                .padding(insets)
                .contentShape(Rectangle())
        }
        Group {
            if highlightsPress {
                button.buttonStyle(PressHighlightButtonStyle())
            } else {
                button.buttonStyle(.plain)
            }
        }
        .padding(EdgeInsets(top: -insets.top, leading: -insets.leading,
                            bottom: -insets.bottom, trailing: -insets.trailing))
    }
}

struct SliderSymbol: View {
    let name: String
    var isMuted = false

    var body: some View {
        Image(systemName: name)
            .font(.body.weight(.semibold))
            .imageScale(.medium)
            .foregroundStyle(isMuted ? .red : .secondary)
            .frame(width: 24, height: 24, alignment: .center)
    }
}

/// Swaps symbols by drawing the old one off and the new one on; systems
/// before macOS 26 fall back to the replace effect.
struct DrawSwapSymbol<Content: View>: View {
    let name: String
    @ViewBuilder let content: (String) -> Content

    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                ZStack {
                    content(name)
                        .id(name)
                        .transition(AsymmetricTransition(
                            insertion: .symbolEffect(.drawOn),
                            removal: .symbolEffect(.drawOff)
                        ))
                }
            } else {
                content(name)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .animation(.default, value: name)
    }
}

struct DeviceIcon: View {
    let symbolName: String
    let systemIcon: NSImage?
    let isCurrent: Bool
    var showsBackground = true
    @ThemeAccentStorage private var accentColor
    @Environment(\.hasStudioAccess) private var hasStudioAccess
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            if showsBackground {
                Circle()
                    .fill(
                        isCurrent
                            ? accentColor.resolvedColor(hasStudioAccess: hasStudioAccess)
                            : Color.secondary.opacity(contrast == .increased ? 0.32 : 0.16)
                    )
            }

            if let systemIcon {
                Image(nsImage: systemIcon)
                    .resizable()
                    .scaledToFit()
                    .padding(4)
            } else {
                Image(systemName: AudioDeviceSFSymbols.deviceSymbol(preferredName: symbolName))
                    .font(.body.weight(.semibold))
                    .imageScale(.medium)
                    .foregroundStyle(isCurrent && showsBackground ? .white : .secondary)
                    .frame(width: 24, height: 24)
            }
        }
        .frame(width: 26, height: 26)
    }
}

struct AppIcon: View {
    let image: NSImage?
    let isMuted: Bool

    var body: some View {
        ZStack {
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                } else {
                    Image(systemName: "app.fill")
                        .resizable()
                        .foregroundStyle(.secondary)
                }
            }
            .scaledToFit()
            .frame(width: 24, height: 24)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .saturation(isMuted ? 0 : 1)
            .opacity(isMuted ? 0.3 : 1)

            muteBadge
        }
        .frame(width: 24, height: 24)
        .animation(.default, value: isMuted)
    }

    @ViewBuilder
    private var muteBadge: some View {
        let badge = Image(systemName: "speaker.slash.fill")
            .font(.caption.weight(.bold))
            .imageScale(.medium)
            .foregroundStyle(.red)
        if #available(macOS 26.0, *) {
            if isMuted {
                badge.transition(AsymmetricTransition(
                    insertion: .symbolEffect(.drawOn),
                    removal: .symbolEffect(.drawOff)
                ))
            }
        } else {
            badge.opacity(isMuted ? 1 : 0)
        }
    }
}

struct EmptyRow: View {
    let iconName: String
    let title: LocalizedStringKey

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: iconName)
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Color.secondary.opacity(0.12), in: Circle())

            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)

            Spacer()
        }
    }
}

private struct PermissionRequestRow: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.badge.mic")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.red)
                    .frame(width: 28, height: 28)
                    .background(Color.red.opacity(0.12), in: Circle())

                Text("System audio recording permission required")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.red)

                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    MacMixPanel(
        audioModel: AudioModel(),
        nowPlayingModel: NowPlayingModel(startsListening: false),
        hasStudioAccess: true
    )
}

