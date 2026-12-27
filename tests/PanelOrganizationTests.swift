import Foundation
import Observation

private var failures = 0

private func expect(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition {
        FileHandle.standardError.write(Data("FAIL (line \(line)): \(message)\n".utf8))
        failures += 1
    }
}

@MainActor
private func runTests() {
    let suiteName = "com.macmix.tests.panel-organization.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    do {
        let store = PanelItemOrganizationStore(defaults: defaults)
        let outputs = ["speakers", "airpods", "display", "homepod"]

        // Initial partition preserves order and keeps pinned empty.
        var keyReads = 0
        let initial = store.partitionedOutputs(outputs) { keyReads += 1; return $0 }
        expect(keyReads == 0, "no keys are needed without pins or hidden rows")
        expect(initial.pinned.isEmpty, "initial pinned outputs should be empty")
        expect(initial.unpinned == outputs, "initial unpinned outputs should keep original order")

        // Pinning preserves pin order and separates pinned from unpinned.
        store.togglePinOutput("homepod")
        store.togglePinOutput("airpods")
        let afterPin = store.partitionedOutputs(outputs, key: { $0 })
        expect(afterPin.pinned == ["homepod", "airpods"], "pinned outputs should follow pin order")
        expect(afterPin.unpinned == ["speakers", "display"], "unpinned outputs should preserve order")
        expect(
            store.orderedVisibleOutputs(outputs, key: { $0 }) == ["homepod", "airpods", "speakers", "display"],
            "menu bar panel order should place pinned items first without splitting"
        )

        // Hiding a pinned item removes it from pinned and hides it from visible lists.
        store.hideOutput(HiddenPanelDevice(id: "airpods", name: "AirPods Pro", iconName: "airpods.pro"))
        expect(!store.isOutputPinned("airpods"), "hiding a pinned output should clear its pin state")
        expect(store.isOutputHidden("airpods"), "hidden output should be marked hidden")
        let afterHide = store.partitionedOutputs(outputs, key: { $0 })
        expect(afterHide.pinned == ["homepod"], "remaining pinned output should stay pinned")
        expect(afterHide.unpinned == ["speakers", "display"], "hidden output should not appear in unpinned")
        expect(
            store.orderedVisibleOutputs(outputs, key: { $0 }) == ["homepod", "speakers", "display"],
            "hidden output should be excluded from menu bar panel list"
        )

        // Metadata update refreshes renamed hidden devices without reordering wrongly.
        store.updateHiddenOutputMetadata(from: [
            HiddenPanelDevice(id: "airpods", name: "Jazmin's AirPods", iconName: "airpods.pro"),
            HiddenPanelDevice(id: "speakers", name: "Speakers", iconName: "macbook")
        ])
        expect(store.hiddenOutputs.count == 1, "metadata update must not add unhidden devices")
        expect(store.hiddenOutputs.first?.name == "Jazmin's AirPods", "hidden output metadata should update")

        // Unhiding restores item to unpinned list.
        let outputsChanged = DispatchSemaphore(value: 0)
        withObservationTracking {
            _ = store.orderedVisibleOutputs(outputs, key: { $0 })
        } onChange: { outputsChanged.signal() }
        store.unhideOutput(id: "airpods")
        expect(outputsChanged.wait(timeout: .now()) == .success, "restoring Output must invalidate visible rows")
        expect(!store.isOutputHidden("airpods"), "unhidden output should no longer be hidden")
        let afterUnhide = store.partitionedOutputs(outputs, key: { $0 })
        expect(afterUnhide.pinned == ["homepod"], "unhidden output should not re-pin automatically")
        expect(afterUnhide.unpinned == ["speakers", "airpods", "display"], "unhidden output should return to unpinned order")

        // Mix and Input pin/hide work independently and persist across store instances.
        store.togglePinMixApp("com.spotify.client")
        store.togglePinMixApp("com.apple.Safari")
        store.unpinMixApps(["com.apple.Safari"])
        store.togglePinInput("usb-mic")
        store.hideInput(HiddenPanelDevice(id: "iphone-mic", name: "iPhone Microphone", iconName: "iphone"))

        let reloaded = PanelItemOrganizationStore(defaults: defaults)
        expect(reloaded.isOutputPinned("homepod"), "pinned output should persist")
        expect(reloaded.isMixAppPinned("com.spotify.client"), "pinned mix app should persist")
        expect(!reloaded.isMixAppPinned("com.apple.Safari"), "unpinned mix app should stay unpinned after reload")
        expect(reloaded.isInputPinned("usb-mic"), "pinned input should persist")
        expect(reloaded.isInputHidden("iphone-mic"), "hidden input should persist")

        let apps = ["com.apple.Music", "com.spotify.client"]
        let mixSplit = reloaded.partitionedMixApps(apps, id: { $0 })
        expect(mixSplit.pinned == ["com.spotify.client"], "reloaded mix pinned split should match")
        expect(mixSplit.unpinned == ["com.apple.Music"], "reloaded mix unpinned split should match")

        let inputs = ["built-in-mic", "iphone-mic", "usb-mic"]
        let inputSplit = reloaded.partitionedInputs(inputs, key: { $0 })
        expect(inputSplit.pinned == ["usb-mic"], "reloaded input pinned split should match")
        expect(inputSplit.unpinned == ["built-in-mic"], "reloaded input unpinned split should omit hidden input")

        let inputsChanged = DispatchSemaphore(value: 0)
        withObservationTracking {
            _ = reloaded.orderedVisibleInputs(inputs, key: { $0 })
        } onChange: { inputsChanged.signal() }
        reloaded.unhideInput(id: "iphone-mic")
        expect(inputsChanged.wait(timeout: .now()) == .success, "restoring Input must invalidate visible rows")
    }

    if failures == 0 {
        print("PASS: panel organization tests")
    } else {
        exit(1)
    }
}

@main
struct PanelOrganizationTestsMain {
    static func main() {
        runTests()
    }
}
