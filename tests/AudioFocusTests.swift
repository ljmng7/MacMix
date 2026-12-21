import Foundation

struct DiagnosticLog {
    static let shared = DiagnosticLog()
    func record(_ category: String, _ event: String, fields: [String: String]) {}
}

@main
struct AudioFocusTests {
    @MainActor static func main() async throws {
        let suite = "MacMix.FocusTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let safari = AutoDuckingApp(bundleID: "com.apple.Safari", name: "Safari")
        let music = "com.apple.Music"
        let store = AutoDuckingStore(defaults: defaults)
        var activity = AudioProcessActivity()
        activity.includeOutput(owner: safari.id, bundleID: "com.apple.WebKit.GPU", triggers: [safari.id])
        activity.includeOutput(owner: music, bundleID: music, triggers: [safari.id])
        store.activityProvider = { (activity, Array(activity.outputAppIDs)) }
        var gains: [Double] = []
        store.onGainsChange = { [unowned store] in gains.append(store.gain(for: music)) }
        store.updateAccess(true)
        store.isAppTriggerEnabled = true
        store.addTriggerApps([safari])
        try await Task.sleep(for: .milliseconds(350))
        precondition(gains.last == 0.3 && store.gain(for: safari.id) == 1)
        precondition(AutoDuckingStore(defaults: defaults).triggerApps == [safari])
        store.removeTriggerApp(safari)
        try await Task.sleep(for: .milliseconds(700))
        precondition(gains.last == 1 && !store.isDucking)

        let chrome = "com.google.Chrome"
        var helper = AudioProcessActivity()
        helper.includeOutput(owner: "helper", bundleID: chrome + ".helper", triggers: [chrome])
        precondition(helper.outputAppIDs.contains(chrome) && helper.outputAliases[chrome] == ["helper"])
        helper.includeOutput(owner: nil, bundleID: safari.id, triggers: [safari.id])
        precondition(helper.outputAppIDs.contains(safari.id))

        store.isMicrophoneTriggerEnabled = true
        let apps = [music, safari.id]
        store.update(activity: .init(inputAppIDs: [safari.id]), appIDs: apps, now: 10)
        try await Task.sleep(for: .milliseconds(350))
        precondition(store.gain(for: music) == 0.3)
        store.update(activity: .init(), appIDs: apps, now: 10.9)
        precondition(store.isDucking)
        store.update(activity: .init(), appIDs: apps, now: 11.1)
        try await Task.sleep(for: .milliseconds(700))
        store.update(activity: .init(), appIDs: apps, now: 12)
        precondition(!store.isDucking && store.gain(for: music) == 1)

        // The graph keeps its starting profile until it is replaced.
        var media = BluetoothProfileWatch(.media)
        precondition(!media.needsRebuild(.media, now: 0))
        precondition(!media.needsRebuild(.call, now: 1))
        precondition(!media.needsRebuild(.media, now: 1.5))
        precondition(!media.needsRebuild(.call, now: 2))
        precondition(!media.needsRebuild(nil, now: 2.5))
        precondition(!media.needsRebuild(.call, now: 3))
        precondition(!media.needsRebuild(.call, now: 3.5))
        precondition(media.needsRebuild(.call, now: 4))
        var call = BluetoothProfileWatch(.call)
        precondition(!call.needsRebuild(.call, now: 10))
        precondition(!call.needsRebuild(.media, now: 20))
        precondition(!call.needsRebuild(.media, now: 20.5))
        precondition(call.needsRebuild(.media, now: 21))
        var unknown = BluetoothProfileWatch(nil)
        precondition(!unknown.needsRebuild(nil, now: 0))
        precondition(!unknown.needsRebuild(.call, now: 1))
        precondition(!unknown.needsRebuild(.call, now: 2))

        // Fallback only when the output does not expose avcp.
        var recovery = FocusHeadsetRecovery()
        func observe(_ time: Double, mic: Bool = false, uid: String = "A", generation: UInt64 = 1) -> Bool {
            recovery.observe(outputUID: uid, routeGeneration: generation, usingHeadsetMic: mic, now: time)
        }
        // Replay the measured call. The old rebuild preceded A2DP by 1.67 s.
        precondition(!observe(11.633, mic: true))
        precondition(!observe(20.500))
        precondition(!observe(21.725))
        precondition(!observe(23.394))
        precondition(observe(24))
        precondition(!observe(25))
        precondition(!observe(26, mic: true))
        precondition(!observe(27))
        precondition(!observe(30, mic: true))
        precondition(!observe(31))
        precondition(!observe(32))
        precondition(!observe(35, uid: "B"))
        precondition(!observe(36, mic: true))
        precondition(!observe(37))
        precondition(!observe(41, generation: 2))
        precondition(!observe(45, generation: 2))
        print("Audio focus tests passed")
    }
}
