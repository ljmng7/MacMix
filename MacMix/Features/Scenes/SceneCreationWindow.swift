import AppKit
import SwiftUI

/// Shared shadow metrics for scene creation, appearance editing and action buttons.
enum ScenePresentationFeatures {
    static let shadowOpacity = 0.12
    static let shadowRadius: CGFloat = 7
    static let shadowOffset: CGFloat = 2
}

struct SceneCreationSheet: View {
    private static let appearanceSize = CGSize(width: 380, height: 510)
    private static let defaultSettingsSize = CGSize(width: 540, height: 620)

    @State private var scene: AudioScenePreset
    let defaultName: String
    let color: Color
    let audio: any SceneAudioSource
    let sceneIndex: Int
    let onComplete: (AudioScenePreset) -> Void

    @State private var showsSettings = false
    @State private var isResizing = false
    @State private var resizeGeneration = 0
    @State private var hasCompleted = false
    @State private var sheetWindow: NSWindow?
    @State private var parentCenterOffset = CGSize.zero
    @State private var settingsSize = SceneCreationSheet.defaultSettingsSize
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(scene: AudioScenePreset, defaultName: String, color: Color, audio: any SceneAudioSource,
         sceneIndex: Int, onComplete: @escaping (AudioScenePreset) -> Void) {
        _scene = State(initialValue: scene)
        self.defaultName = defaultName
        self.color = color
        self.audio = audio
        self.sceneIndex = sceneIndex
        self.onComplete = onComplete
    }

    private var backAction: (() -> Void)? {
        guard showsSettings else { return nil }
        return { transitionStep(toSettings: false) }
    }

    private var lockedSize: CGSize {
        showsSettings ? settingsSize : Self.appearanceSize
    }

    var body: some View {
        ZStack(alignment: .top) {
            ZStack {
                if showsSettings {
                    AudioSceneEditor(scene: $scene, sceneIndex: sceneIndex, audio: audio, isCreating: true)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                } else {
                    SceneAppearanceEditor(scene: $scene, defaultName: defaultName,
                                          actionColor: color, reservesActionsSpace: true)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            SceneCreationActions(color: color, onComplete: advance, onCancel: { dismiss() },
                                 isValid: true, isNextStep: !showsSettings,
                                 onBack: backAction)
                .padding(.horizontal, 16)
                .padding(.top, 12)
        }
        .frame(
            minWidth: isResizing ? Self.appearanceSize.width : lockedSize.width,
            maxWidth: isResizing ? settingsSize.width : lockedSize.width,
            minHeight: isResizing ? Self.appearanceSize.height : lockedSize.height,
            maxHeight: isResizing ? settingsSize.height : lockedSize.height
        )
        .background {
            SceneWindowAnchor { view in
                guard let window = view.window, sheetWindow !== window else { return }
                sheetWindow = window
                settingsSize = expandedSize(for: window)
                if let parent = window.sheetParent {
                    parentCenterOffset = CGSize(
                        width: window.frame.midX - parent.frame.midX,
                        height: window.frame.midY - parent.frame.midY
                    )
                }
            }
        }
    }

    private func advance() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        if showsSettings {
            guard !hasCompleted else { return }
            hasCompleted = true
            var preset = scene
            preset.name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
            onComplete(preset)
        } else {
            transitionStep(toSettings: true)
        }
    }

    private func transitionStep(toSettings: Bool) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard showsSettings != toSettings else { return }

        if reduceMotion {
            if let window = sheetWindow {
                settingsSize = expandedSize(for: window)
            }
            withAnimation(.smooth(duration: 0.16)) {
                showsSettings = toSettings
            }
            return
        }

        let duration = 0.32
        if let window = sheetWindow {
            let expanded = expandedSize(for: window)
            settingsSize = expanded
            let targetFrame = sheetFrame(for: window, size: toSettings ? expanded : Self.appearanceSize)

            resizeGeneration += 1
            let generation = resizeGeneration
            isResizing = true

            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(targetFrame, display: true)
            }, completionHandler: {
                Task { @MainActor in
                    if resizeGeneration == generation {
                        isResizing = false
                    }
                }
            })
        }

        withAnimation(.smooth(duration: duration)) {
            showsSettings = toSettings
        }
    }

    private func expandedSize(for window: NSWindow) -> CGSize {
        let visible = window.screen?.visibleFrame ?? window.sheetParent?.frame ?? window.frame
        return CGSize(
            width: min(Self.defaultSettingsSize.width, max(Self.appearanceSize.width, visible.width - 24)),
            height: min(Self.defaultSettingsSize.height, max(Self.appearanceSize.height, visible.height - 24))
        )
    }

    private func sheetFrame(for window: NSWindow, size: CGSize) -> NSRect {
        let visible = window.screen?.visibleFrame ?? window.sheetParent?.frame ?? window.frame
        let center: CGPoint
        if let parent = window.sheetParent {
            center = CGPoint(
                x: parent.frame.midX + parentCenterOffset.width,
                y: parent.frame.midY + parentCenterOffset.height
            )
        } else {
            center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        }
        let cx = min(max(center.x, visible.minX + size.width / 2 + 12), visible.maxX - size.width / 2 - 12)
        let cy = min(max(center.y, visible.minY + size.height / 2 + 12), visible.maxY - size.height / 2 - 12)
        return NSRect(x: round(cx - size.width / 2), y: round(cy - size.height / 2),
                      width: size.width, height: size.height)
    }
}

struct SceneWindowAnchor: NSViewRepresentable {
    let onResolve: (NSView) -> Void
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onResolve(view) }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct SceneSurfaceShadow: ViewModifier {
    func body(content: Content) -> some View {
        content.shadow(color: .black.opacity(ScenePresentationFeatures.shadowOpacity),
                       radius: ScenePresentationFeatures.shadowRadius,
                       y: ScenePresentationFeatures.shadowOffset)
    }
}
