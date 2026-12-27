//
//  MacMixApp.swift
//  MacMix
//
//  Created by Jazmin on 2026/6/29.
//

import AppKit
import MacMixStudio
import MenuBarExtraAccess
import Observation
import SwiftUI

@main
struct MacMixApp: App {
    @NSApplicationDelegateAdaptor(MacMixApplicationDelegate.self) private var appDelegate
    @State private var runtime: MacMixRuntime?
    @State private var controlPanelSelection: ControlPanelPage = .panel
    @State private var isPresentingIntro = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    private let edition = Edition.shared

    init() {
        _ = DiagnosticFeedbackModel.shared
        if !Edition.shared.requiresLaunchAuthorization {
            _runtime = State(initialValue: MacMixRuntime(entitlements: Edition.shared.entitlements))
            Edition.shared.runtimeDidStart()
        }
    }

    private var entitlements: any EntitlementProvider { edition.entitlements }

    private var menuBarIsInserted: Binding<Bool> {
        Binding(get: { runtime?.menuBarVisibility.isVisible ?? false },
                set: { runtime?.menuBarVisibility.isVisible = $0 })
    }

    private var menuBarIsPresented: Binding<Bool> {
        Binding(get: { runtime?.menuBarPanelCoordinator.isPresented ?? false },
                set: { runtime?.menuBarPanelCoordinator.isPresented = $0 })
    }

    var body: some Scene {
        let _ = configureApplicationDelegate()

        MenuBarExtra(isInserted: menuBarIsInserted) {
            if let runtime {
                MenuBarPanelContent(
                    coordinator: runtime.menuBarPanelCoordinator,
                    audioModel: runtime.audioModel,
                    nowPlayingModel: runtime.nowPlayingModel,
                    hasStudioAccess: entitlements.hasStudioAccess
                )
            }
        } label: {
            if let runtime {
                MenuBarVolumeIcon(
                    state: runtime.audioModel.outputState,
                    activeSceneSymbol: activeMenuBarSceneSymbol,
                    iconModel: runtime.menuBarIconModel,
                    hasStudioAccess: entitlements.hasStudioAccess,
                    animator: runtime.menuBarPanelCoordinator.iconAnimator
                )
                    .accessibilityLabel(Text(verbatim: "MacMix"))
                    .onChange(of: entitlements.hasStudioAccess, initial: true) { previous, enabled in
                        edition.entitlementDidChange(from: previous, to: enabled)
                        runtime.updateStudioAccess(enabled)
                    }
                    .task {
                        edition.interfaceDidAppear()
                        await entitlements.refreshEntitlement()
                        runtime.updateStudioAccess(entitlements.hasStudioAccess)
                        await presentIntroIfNeeded()
                    }
                    .task(id: edition.hasCompletedFirstRunIntro) {
                        guard edition.hasCompletedFirstRunIntro else { return }
                        await runtime.systemAudioPermissionStatus.runPeriodicRefreshLoop()
                    }
            }
        }
        .menuBarExtraAccess(
            isPresented: menuBarIsPresented
        ) { statusItem in
            runtime?.menuBarPanelCoordinator.attachStatusItem(statusItem)
        }
        .menuBarExtraStyle(.window)

        Window("Control Panel", id: "control-panel") {
            if let runtime {
                MacMixControlPanel(
                    audioModel: runtime.audioModel,
                    systemAudioPermissionStatus: runtime.systemAudioPermissionStatus,
                    selection: $controlPanelSelection,
                    menuBarVisibility: runtime.menuBarVisibility,
                    menuBarIconModel: runtime.menuBarIconModel,
                    hasStudioAccess: entitlements.hasStudioAccess,
                    inputDeviceLock: runtime.inputDeviceLock,
                    systemVolumeTakeover: runtime.systemVolumeTakeover
                )
                    .environment(\.hasStudioAccess, entitlements.hasStudioAccess)
                    .background { DockWindowObserver() }
                    .background {
                        SceneWindowAnchor { view in
                            runtime.menuBarPanelCoordinator.mainWindow = view.window
                            if let window = view.window { runtime.audioModel.observeAudioInterfaceWindow(window) }
                        }
                    }
                    .onChange(of: entitlements.hasStudioAccess, initial: true) { previous, enabled in
                        edition.entitlementDidChange(from: previous, to: enabled)
                        runtime.updateStudioAccess(enabled)
                    }
                    .onAppear {
                        edition.interfaceDidAppear()
                        DiagnosticLog.shared.record("interface", "main_window_opened")
                        if NSApp.activationPolicy() != .regular {
                            NSApp.setActivationPolicy(.regular)
                        }
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .onDisappear {
                        DiagnosticLog.shared.record("interface", "main_window_closed")
                        ApplicationDockVisibility.shared.refresh()
                    }
            } else {
                PendingLaunchWindowPlaceholder()
            }
        }
        .defaultSize(width: ControlPanelLayout.windowWidth, height: 700)
        .windowResizability(.contentSize)
        .windowToolbarStyle(.unified(showsTitle: false))
        .handlesExternalEvents(matching: [])
        .commandsRemoved()
        .commands {
            CommandGroup(replacing: .sidebar) {}

            CommandGroup(replacing: .appInfo) {
                Button("About MacMix") {
                    controlPanelSelection = .about
                    showControlPanel()
                }
                .disabled(runtime == nil)
            }

            CommandGroup(after: .appInfo) {
                Divider()

                Button("Settings") {
                    controlPanelSelection = .settings
                    showControlPanel()
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(runtime == nil)

                if runtime != nil, let items = edition.appMenuItems() {
                    items
                }
            }
        }

        Window("Send Feedback", id: DiagnosticFeedbackView.windowID) {
            if runtime != nil {
                DiagnosticFeedbackView(model: .shared)
                    .environment(\.hasStudioAccess, entitlements.hasStudioAccess)
                    .background { DockWindowObserver() }
                    .onAppear {
                        NSApp.setActivationPolicy(.regular)
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .onDisappear {
                        ApplicationDockVisibility.shared.refresh()
                    }
            } else {
                PendingLaunchWindowPlaceholder()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()

        edition.scenes(EditionSceneContext(
            systemAudioPermissionStatus: runtime?.systemAudioPermissionStatus,
            showControlPanel: {
                controlPanelSelection = .panel
                showControlPanel()
            },
            restoreActivationPolicy: {
                guard runtime != nil else { return }
                ApplicationDockVisibility.shared.refresh()
            }
        ))
    }

    @MainActor
    private func presentIntroIfNeeded() async {
        guard !appDelegate.didRouteExternalLicense,
              let introWindowID = edition.pendingIntroWindowID, !isPresentingIntro else {
            return
        }

        isPresentingIntro = true
        controlPanelSelection = .panel
        dismissWindow(id: "control-panel")
        openWindow(id: introWindowID)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        await Task.yield()
        isPresentingIntro = false
    }

    private func showControlPanel() {
        guard runtime != nil else {
            edition.showLaunchAuthorization()
            return
        }
        NSApp.setActivationPolicy(.regular)
        if let introWindowID = edition.pendingIntroWindowID {
            dismissWindow(id: "control-panel")
            openWindow(id: introWindowID)
        } else {
            openWindow(id: "control-panel")
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private var activeMenuBarSceneSymbol: String? {
        guard let runtime, let id = runtime.audioModel.activeSceneID else { return nil }
        return runtime.audioModel.sceneStore.labels.first(where: { $0.id == id })?.symbol
    }

    private func configureApplicationDelegate() {
        let edition = edition
        appDelegate.beginLaunchAuthorization = edition.requiresLaunchAuthorization ? {
            Task { @MainActor in
                await edition.authorizeLaunch {
                    guard runtime == nil else { return }
                    runtime = MacMixRuntime(entitlements: edition.entitlements)
                    edition.runtimeDidStart()
                    NSApp.setActivationPolicy(runtime?.menuBarVisibility.isVisible == true ? .accessory : .regular)
                    if runtime?.menuBarVisibility.isVisible == false { showControlPanel() }
                }
            }
        } : nil

        let openWindow = openWindow
        let dismissWindow = dismissWindow
        let introWindowID = edition.pendingIntroWindowID
        appDelegate.openEditionWindow = { destination in
            let panel = runtime?.menuBarPanelCoordinator.mainWindow
            switch destination {
            case .licensePage:
                controlPanelSelection = .license
                if let panel, panel.isVisible || panel.isMiniaturized {
                    // Already running: selecting a page does not require another
                    // SwiftUI openWindow (which can close/recreate the window).
                    appDelegate.focusExistingWindow(panel)
                } else {
                    // Keep the verified cold-start path: create the real control panel.
                    if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
                    openWindow(id: "control-panel")
                    if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
                }
            case .existingInterface:
                // Prefer the sheet itself, never make its disabled parent key.
                let target = panel?.attachedSheet
                    ?? NSApp.keyWindow
                    ?? NSApp.orderedWindows.first(where: {
                        ($0.isVisible || $0.isMiniaturized) && $0.canBecomeKey && $0.level == .normal
                    })
                    ?? panel
                appDelegate.focusExistingWindow(target)
            }
        }
        appDelegate.openPrimaryInterface = {
            guard runtime != nil else {
                edition.showLaunchAuthorization()
                return
            }
            NSApp.setActivationPolicy(.regular)
            if let introWindowID {
                dismissWindow(id: "control-panel")
                openWindow(id: introWindowID)
            } else {
                openWindow(id: "control-panel")
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

@MainActor
private final class MacMixRuntime {
    let audioModel: AudioModel
    let nowPlayingModel: NowPlayingModel
    let lockScreenNowPlaying: LockScreenNowPlayingController
    let systemAudioPermissionStatus: SystemAudioPermissionStatusModel
    let inputDeviceLock: InputDeviceLockController
    let systemVolumeTakeover: SystemVolumeTakeoverModel
    let menuBarVisibility: MenuBarVisibilityModel
    let menuBarIconModel: MenuBarIconModel
    let menuBarPanelCoordinator: MenuBarPanelCoordinator
    private var hasStudioAccess: Bool

    func updateStudioAccess(_ enabled: Bool) {
        hasStudioAccess = enabled
        audioModel.updateSceneAccess(enabled)
        audioModel.updateEqualizerAccess(enabled)
        audioModel.updateAutoDuckingAccess(enabled)
        audioModel.updateOutputRoutingAccess(enabled)
        audioModel.updateControlCenterConnectionAccess(enabled)
        nowPlayingModel.updateStudioAccess(enabled)
        inputDeviceLock.updateProAccess(enabled)
        systemVolumeTakeover.updateStudioAccess(enabled)
        lockScreenNowPlaying.updateStudioAccess(enabled)
        menuBarIconModel.updateStudioAccess(enabled)
    }

    init(entitlements: any EntitlementProvider) {
        let defaults = UserDefaults.standard
        let audioModel = AudioModel()
        // Launch authorization, when a build needs it, has already resolved the entitlement.
        // Restore EQ now, rather than waiting for a menu-bar or window view to appear.
        audioModel.updateEqualizerAccess(entitlements.hasStudioAccess)
        audioModel.updateAutoDuckingAccess(entitlements.hasStudioAccess)
        let nowPlayingModel = NowPlayingModel(startsListening: false, defaults: defaults)
        nowPlayingModel.updateStudioAccess(entitlements.hasStudioAccess)
        audioModel.menuBarPanelVisibilityDidChange = { [weak nowPlayingModel] visible in
            nowPlayingModel?.setPanelVisible(visible)
        }
        let systemAudioPermissionStatus = SystemAudioPermissionStatusModel()
        let inputDeviceLock = InputDeviceLockController(
            defaults: defaults,
            currentDeviceUID: { [weak audioModel] in
                audioModel?.currentInputDevice?.uid
            },
            availableDeviceUIDs: { [weak audioModel] in
                audioModel?.inputState.devices.map(\.uid) ?? []
            },
            selectDevice: { [weak audioModel] uid in
                audioModel?.restoreInputDevice(uid: uid)
            }
        )
        let systemVolumeTakeover = SystemVolumeTakeoverModel(
            audioModel: audioModel,
            defaults: defaults
        )
        let menuBarPanelCoordinator = MenuBarPanelCoordinator()
        let menuBarIconModel = MenuBarIconModel(
            defaults: defaults,
            syncLegacyScenePreference: { [weak audioModel] showsScene in
                audioModel?.sceneStore.showsMenuBarScene = showsScene
            }
        )
        systemVolumeTakeover.menuBarPanelCoordinator = menuBarPanelCoordinator
        audioModel.inputDevicesDidChange = { [weak inputDeviceLock] in
            inputDeviceLock?.inputDevicesDidChange()
        }
        audioModel.inputDeviceUserSelectionDidChange = { [weak inputDeviceLock] uid in
            inputDeviceLock?.userSelectedDevice(uid: uid)
        }
        let isMenuBarVisible = defaults.object(forKey: MenuBarPreference.showsMenuBarItem) as? Bool ?? true

        DiagnosticFeedbackModel.shared.snapshot = { [weak audioModel, weak systemAudioPermissionStatus] in
            var state = audioModel?.diagnosticSnapshot() ?? [:]
            state["studioAccess"] = String(entitlements.hasStudioAccess)
            state["permissionCachedAuthorized"] = String(systemAudioPermissionStatus?.isAuthorized ?? false)
            return state
        }
        DiagnosticFeedbackModel.shared.configuration = { [weak audioModel, weak systemAudioPermissionStatus] in
            var capture = audioModel?.diagnosticConfiguration() ?? .init()
            capture.summary["studioAccess"] = String(entitlements.hasStudioAccess)
            capture.summary["permissionCachedAuthorized"] = String(systemAudioPermissionStatus?.isAuthorized ?? false)
            return capture
        }
        DiagnosticFeedbackModel.shared.identification = { [weak audioModel] in
            audioModel?.diagnosticIdentificationCandidates() ?? []
        }
        DiagnosticFeedbackModel.shared.affectedItems = { [weak audioModel] in
            audioModel?.diagnosticAffectedItems() ?? []
        }
        DiagnosticFeedbackModel.shared.mixerSnapshot = { id in
            AppAudioMixer.shared.requestDiagnosticSnapshot(diagnosticID: id)
        }
        self.audioModel = audioModel
        self.nowPlayingModel = nowPlayingModel
        self.lockScreenNowPlaying = LockScreenNowPlayingController(
            model: nowPlayingModel,
            audioModel: audioModel,
            defaults: defaults,
            hasStudioAccess: entitlements.hasStudioAccess
        )
        self.systemAudioPermissionStatus = systemAudioPermissionStatus
        self.inputDeviceLock = inputDeviceLock
        self.systemVolumeTakeover = systemVolumeTakeover

        self.hasStudioAccess = entitlements.hasStudioAccess
        self.menuBarVisibility = MenuBarVisibilityModel(isVisible: isMenuBarVisible, defaults: defaults)
        self.menuBarIconModel = menuBarIconModel
        self.menuBarPanelCoordinator = menuBarPanelCoordinator
        audioModel.sceneDidSwitch = { [weak self, weak menuBarPanelCoordinator, weak menuBarIconModel] feedback in
            guard defaults.object(forKey: MenuBarPreference.showsMenuBarItem) as? Bool ?? true else { return }
            menuBarPanelCoordinator?.presentSceneFeedback(feedback)
            menuBarIconModel?.notifySceneSwitched(
                symbol: feedback.symbol,
                hasStudioAccess: self?.hasStudioAccess ?? false
            )
        }
        if !isMenuBarVisible {
            NSApplication.shared.setActivationPolicy(.regular)
        }
    }

}

enum MenuBarPreference {
    static let showsMenuBarItem = "MacMix.ShowsMenuBarItem"
    static let iconStyle = "MacMix.MenuBarIcon.Style"
    static let dynamicallySwitchesIcon = "MacMix.MenuBarIcon.DynamicallySwitches"
}

@MainActor
@Observable
final class MenuBarVisibilityModel {
    private let defaults: UserDefaults

    var isVisible: Bool {
        didSet {
            guard isVisible != oldValue else {
                return
            }

            defaults.set(isVisible, forKey: MenuBarPreference.showsMenuBarItem)
            ApplicationDockVisibility.shared.refresh()
        }
    }

    init(
        isVisible: Bool,
        defaults: UserDefaults
    ) {
        self.isVisible = isVisible
        self.defaults = defaults
    }
}

@MainActor
private final class MacMixApplicationDelegate: NSObject, NSApplicationDelegate {
    var beginLaunchAuthorization: (() -> Void)? {
        didSet { if hasFinishedLaunching { requestLaunchAuthorizationIfReady() } }
    }
    private var hasFinishedLaunching = false
    private let diagnosticTermination = DiagnosticTerminationCoordinator()
    private var hasRequestedLaunchAuthorization = false

    private func requestLaunchAuthorizationIfReady() {
        guard !hasRequestedLaunchAuthorization, let beginLaunchAuthorization else { return }
        hasRequestedLaunchAuthorization = true
        beginLaunchAuthorization()
    }

    var openPrimaryInterface: (() -> Void)? {
        didSet {
            guard shouldOpenPrimaryInterfaceWhenReady,
                  let openPrimaryInterface else {
                return
            }

            shouldOpenPrimaryInterfaceWhenReady = false
            schedulePrimaryInterface(openPrimaryInterface)
        }
    }

    private var shouldOpenPrimaryInterfaceWhenReady = false
    private var pendingEditionWindows: Set<EditionURLDestination> = []
    private var editionRouteGeneration = 0
    private var didRouteDuringLaunch = false
    private(set) var didRouteExternalLicense = false
    var openEditionWindow: ((EditionURLDestination) -> Void)? {
        didSet {
            guard let openEditionWindow else { return }
            let pending = pendingEditionWindows
            pendingEditionWindows.removeAll()
            for id in pending { openEditionWindow(id) }
        }
    }

    func focusExistingWindow(_ window: NSWindow?) {
        guard let window else { return }
        let target = window.attachedSheet ?? window
        let parent = target.sheetParent
        guard target.isVisible || target.isMiniaturized
                || parent?.isVisible == true || parent?.isMiniaturized == true else {
            return
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if let parent, parent.isMiniaturized {
            parent.deminiaturize(nil)
        } else if target.isMiniaturized {
            target.deminiaturize(nil)
        }
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        if !target.isKeyWindow {
            if let parent {
                parent.orderFront(nil)
                target.makeKey()
            } else {
                target.makeKeyAndOrderFront(nil)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            Edition.shared.handleExternalURL(url) { [weak self] destination in
                guard let self else { return }
                editionRouteGeneration += 1
                if !hasFinishedLaunching { didRouteDuringLaunch = true }
                if destination == .licensePage { didRouteExternalLicense = true }
                shouldOpenPrimaryInterfaceWhenReady = false
                if let openEditionWindow { openEditionWindow(destination) }
                else { pendingEditionWindows.insert(destination) }
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableAutomaticTermination(
            "Keep MacMix available from the Dock when its windows are closed."
        )
        ThemePreference.removeRetiredPreferences()

        hasFinishedLaunching = true
        if Edition.shared.requiresLaunchAuthorization {
            requestLaunchAuthorizationIfReady()
            return
        }

        let defaults = UserDefaults.standard
        let isMenuBarVisible = defaults.object(forKey: MenuBarPreference.showsMenuBarItem) as? Bool ?? true
        if !isMenuBarVisible && !didRouteDuringLaunch {
            requestPrimaryInterface()
        }
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        guard !flag else {
            return true
        }

        requestPrimaryInterface()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if diagnosticTermination.didFinish { return .terminateNow }
        guard !diagnosticTermination.isPending else { return .terminateLater }
        DiagnosticActions.shared.flush()
        DiagnosticLog.shared.record("application", "exit", fields: ["normal": "true"])
        diagnosticTermination.begin(flush: {
            await DiagnosticLog.shared.flush()
        }, completion: { [weak sender] in
            sender?.reply(toApplicationShouldTerminate: true)
        })
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func requestPrimaryInterface() {
        guard pendingEditionWindows.isEmpty else { return }
        guard let openPrimaryInterface else {
            shouldOpenPrimaryInterfaceWhenReady = true
            return
        }
        schedulePrimaryInterface(openPrimaryInterface)
    }

    private func schedulePrimaryInterface(_ open: @escaping () -> Void) {
        let generation = editionRouteGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, editionRouteGeneration == generation else { return }
            open()
        }
    }

}

private struct MenuBarVolumeIcon: View {
    let state: OutputAudioState
    var activeSceneSymbol: String?
    let iconModel: MenuBarIconModel
    let hasStudioAccess: Bool
    let animator: MenuBarIconAnimator

    private var currentOutput: AudioDevice? {
        state.topology.currentDevice
    }

    var body: some View {
        // The visible symbol is drawn by the animator over the status item;
        // the label only reserves its space.
        Image(nsImage: MenuBarIconMetrics.placeholder(width: icon.placeholderWidth))
            .onChange(of: icon, initial: true) { animator.show(icon) }
            .onChange(of: currentOutput?.selectionID) { oldID, newID in
                guard oldID != nil, oldID != newID, let device = currentOutput else { return }
                iconModel.notifyOutputDeviceChanged(to: device, hasStudioAccess: hasStudioAccess)
            }
    }

    private var icon: MenuBarIcon {
        iconModel.resolvedIcon(
            outputState: state,
            currentOutput: currentOutput,
            activeSceneSymbol: activeSceneSymbol,
            hasStudioAccess: hasStudioAccess
        )
    }
}

enum MenuBarIconMetrics {
    /// Matches the system volume item, which draws its symbol at 14 pt medium
    /// rather than the 13 pt regular default.
    static let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)

    /// Fixed status item length: the audible symbol's own width (the menu bar
    /// adds the spacing between items), so mute changes never resize the item
    /// and shift an open panel. The muted symbol centres within it.
    static let statusItemLength: CGFloat = ceil(
        NSImage(systemSymbolName: "speaker.wave.3.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfiguration)?.size.width ?? 24
    )

    private static var placeholders: [CGFloat: NSImage] = [:]

    /// A transparent label image at least as wide as the volume symbol, so the
    /// label only changes when a wider scene symbol needs more room.
    @MainActor
    static func placeholder(width: CGFloat) -> NSImage {
        let width = max(statusItemLength, ceil(width))
        if let image = placeholders[width] { return image }
        let image = NSImage(size: NSSize(width: width, height: 16))
        image.isTemplate = true
        placeholders[width] = image
        return image
    }
}
