import AppKit
import Observation

private final class CountingDefaults: UserDefaults, @unchecked Sendable {
    var saves = 0
    override func set(_ value: Any?, forKey key: String) {
        if key == "MacMix.AudioScenes.v1" { saves += 1 }
        super.set(value, forKey: key)
    }
}

private final class CountingImage: NSImage {
    nonisolated(unsafe) var reads = 0
    override var tiffRepresentation: Data? {
        reads += 1
        return Data([1, 2, 3])
    }
}

@main
struct AudioRefreshTests {
    @MainActor static func main() {
        checkSceneIcons()
        checkApps()
        print("PASS: scene icon batching, persistence, app comparison and row reuse")
    }

    @MainActor private static func checkSceneIcons() {
        let suite = "MacMix.IconTests.\(UUID().uuidString)"
        let defaults = CountingDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AudioSceneStore(defaults: defaults)
        let saved = AudioSceneDevice(uid: "shared", name: "Test", volume: 0.4)
        for _ in 0..<AudioSceneStore.limit { store.add(output: saved, input: saved) }
        let image = CountingImage(size: NSSize(width: 4, height: 4))
        func device(_ symbol: String, _ image: NSImage?) -> AudioDevice {
            AudioDevice(id: 1, uid: saved.uid, name: saved.name, manufacturer: nil, modelUID: nil,
                        iconName: symbol, systemIconURL: nil, systemIcon: image, transportType: nil,
                        isCurrent: true, volume: 0.7)
        }
        let initial = SceneIconDevices(outputs: [device("speaker", image)], inputs: [device("mic", image)])
        let before = store.presets
        defaults.saves = 0
        initial.cacheIcons(in: store, from: initial)
        precondition(defaults.saves == 1 && image.reads == 1)
        precondition(store.presets.elementsEqual(before) { $0.id == $1.id && $0.hasSameAudioSettings(as: $1) })
        precondition(store.presets.allSatisfy {
            $0.input?.iconName == "mic" && $0.output?.iconName == "speaker"
                && $0.input?.systemIconData == Data([1, 2, 3]) && $0.output?.systemIconData == Data([1, 2, 3])
        })
        initial.cacheIcons(in: store, from: initial)
        precondition(defaults.saves == 1 && image.reads == 1, "Reopening with cached icons should do no work")
        var edited = store.presets[0]
        edited.output?.volume = 0.17
        store.updateFromAudio(edited, at: 0)
        let changed = SceneIconDevices(outputs: [device("headphones", nil)], inputs: [])
        changed.cacheIcons(in: store, from: initial)
        store.flushPendingAudioEdits()
        let restored = AudioSceneStore(defaults: defaults)
        precondition(defaults.saves == 2 && restored.presets == store.presets)
        precondition(restored.presets[0].output?.volume == 0.17)
        precondition(restored.presets.allSatisfy {
            $0.output?.iconName == "headphones" && $0.output?.systemIconData == nil
                && $0.input?.systemIconData == Data([1, 2, 3])
        }, "A changed symbol clears stale data while an offline device keeps its cache")
    }

    @MainActor private static func checkApps() {
        func app(_ id: String, pid: Int32 = 1, icon: NSImage? = nil) -> AudioApp {
            AudioApp(id: id, pid: pid, bundleID: id, name: id, audioObjectIDs: [1],
                     icon: icon, volume: 0.5, isMuted: false)
        }
        let state = OutputAppsState()
        var detected = [app("a"), app("b")]
        state.replaceApps(with: detected)
        let rows = state.apps
        func checkMatch(_ expected: Bool) {
            precondition(OutputAppsState.matches(state.apps, detected) == expected)
            precondition(OutputAppsState.matches(state.snapshots, detected) == expected)
        }
        detected[0].volume = 0.5001
        checkMatch(true)
        detected[0].volume = 0
        checkMatch(false)
        let changed = DispatchSemaphore(value: 0)
        withObservationTracking { _ = state.apps } onChange: { changed.signal() }
        state.replaceApps(with: detected)
        detected[0].volume = 0.0001
        checkMatch(false)
        state.replaceApps(with: detected)
        detected[1].isMuted = true
        checkMatch(false)
        state.replaceApps(with: detected)
        precondition(changed.wait(timeout: .now()) == .timedOut)
        precondition(rows[0].volume == 0.0001 && rows[1].isMuted)
        detected.reverse()
        checkMatch(false)
        state.replaceApps(with: detected)
        precondition(changed.wait(timeout: .now()) == .success)
        precondition(state.apps[0] === rows[1] && state.apps[1] === rows[0])
        detected[0] = app("b", pid: 2)
        checkMatch(false)
        state.replaceApps(with: detected)
        precondition(state.apps[0] !== rows[1])
        let replacement = state.apps[0]
        detected[0] = app("b", pid: 2, icon: NSImage(size: NSSize(width: 4, height: 4)))
        checkMatch(true)
        detected[1].volume = 1
        state.replaceApps(with: detected)
        precondition(state.apps[0] !== replacement && state.apps[0].icon != nil)
        state.removeApps(withIDs: ["b"])
        precondition(state.apps.count == 1 && state.apps[0] === rows[0])
    }
}
