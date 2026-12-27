import SwiftUI

/// Never creates a separate purchase or activation window.
enum EditionURLDestination: Hashable {
    case existingInterface
    case licensePage
}

/// Where a build that sells Studio may show its own Studio UI.
enum StudioPromptPlacement {
    /// Above the first section on pages that require Studio.
    case sectionHeader
    /// The Scenes page while Studio is unavailable.
    case scenesPage
    /// Next to the title of a setting that needs Studio.
    case requirementBadge
}

/// A control panel page that only an edition provides.
struct EditionControlPanelPage {
    let title: LocalizedStringResource
    /// Asset with the light and dark sidebar icon renditions.
    let iconAssetName: String
    /// Extra terms that find the page in control panel search.
    var searchLabels: [LocalizedStringResource] = []
    /// Sidebar and search only need the metadata above.
    let makeContent: @MainActor () -> AnyView
}

/// What an edition's own windows need from the app.
struct EditionSceneContext {
    /// Nil until the app has finished launching.
    let systemAudioPermissionStatus: SystemAudioPermissionStatusModel?
    let showControlPanel: () -> Void
    let restoreActivationPolicy: () -> Void
}

/// Everything that differs between the open-source build and the official build.
///
/// The open-source edition unlocks every Studio feature and adds nothing else. The
/// official edition adds licensing, purchases, onboarding and updates. Business code
/// reads the entitlement only through `entitlements` and never checks the edition.
@MainActor
protocol AppEdition: AnyObject {
    associatedtype Scenes: Scene

    static var shared: Self { get }

    var entitlements: any EntitlementProvider { get }

    // MARK: Launch

    /// When true, the app waits for `authorizeLaunch` before creating its audio runtime.
    var requiresLaunchAuthorization: Bool { get }
    func authorizeLaunch(onAuthorized: @escaping @MainActor () -> Void) async
    /// Shown when the user opens the app before launch authorization has finished.
    func showLaunchAuthorization()
    /// Called once the audio runtime exists.
    func runtimeDidStart()
    /// Called whenever a primary window or the menu bar panel appears.
    func interfaceDidAppear()
    func entitlementDidChange(from previous: Bool, to current: Bool)
    /// A recognized external URL may request an existing surface or the license page.
    func handleExternalURL(_ url: URL, route: @escaping @MainActor (EditionURLDestination) -> Void)

    /// A window to show before the control panel, such as a first-run introduction.
    var pendingIntroWindowID: String? { get }
    /// Whether the first-run introduction is done. Later introductions, such as what's new
    /// in a release, don't delay work that waits for the first run.
    var hasCompletedFirstRunIntro: Bool { get }

    // MARK: Interface

    @SceneBuilder func scenes(_ context: EditionSceneContext) -> Scenes
    func appMenuItems() -> AnyView?
    func controlPanel(_ content: AnyView) -> AnyView
    func studioPrompt(_ placement: StudioPromptPlacement) -> AnyView?
    /// The License page, listed in the sidebar between Settings and About.
    func licensePage() -> EditionControlPanelPage?
    func aboutHeader() -> AnyView?
    func aboutSettingsRows() -> AnyView?
    func aboutToolbarButton() -> AnyView?
    /// Extra terms that find the About page in control panel search.
    var aboutSearchLabels: [LocalizedStringResource] { get }
    var displayVersion: String? { get }
    /// Reported in diagnostics, so feedback from self-built copies can be told apart.
    var releaseChannel: String { get }
}


extension AppEdition {
    func handleExternalURL(_ url: URL, route: @escaping @MainActor (EditionURLDestination) -> Void) {}
}

@MainActor
final class OpenSourceEdition: AppEdition {
    static let shared = OpenSourceEdition()

    let entitlements: any EntitlementProvider = UnlockedEntitlementProvider()

    var requiresLaunchAuthorization: Bool { false }
    func authorizeLaunch(onAuthorized: @escaping @MainActor () -> Void) async { onAuthorized() }
    func showLaunchAuthorization() {}
    func runtimeDidStart() {}
    func interfaceDidAppear() {}
    func entitlementDidChange(from previous: Bool, to current: Bool) {}
    var pendingIntroWindowID: String? { nil }
    var hasCompletedFirstRunIntro: Bool { true }

    func scenes(_ context: EditionSceneContext) -> some Scene { Group {} }
    func appMenuItems() -> AnyView? { nil }
    func controlPanel(_ content: AnyView) -> AnyView { content }
    func studioPrompt(_ placement: StudioPromptPlacement) -> AnyView? { nil }
    func licensePage() -> EditionControlPanelPage? { nil }
    func aboutHeader() -> AnyView? { nil }
    func aboutSettingsRows() -> AnyView? { nil }
    func aboutToolbarButton() -> AnyView? { nil }
    var aboutSearchLabels: [LocalizedStringResource] { [] }
    var displayVersion: String? { nil }
    var releaseChannel: String { "source" }
}

/// A section header that shows the edition's Studio prompt, if any, above its title.
struct StudioPromptHeader: View {
    let title: LocalizedStringKey

    var body: some View {
        if let prompt = Edition.shared.studioPrompt(.sectionHeader) {
            VStack(alignment: .leading, spacing: 28) {
                prompt
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(.primary)
                Text(title)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text(title)
        }
    }
}
