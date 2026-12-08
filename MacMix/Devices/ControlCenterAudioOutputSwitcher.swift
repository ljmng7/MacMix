//
//  ControlCenterAudioOutputSwitcher.swift
//  MacMix
//

import AppKit
import ApplicationServices
import os

enum ControlCenterConnectionPreference {
    static let isEnabled = "MacMix.ConnectsDevicesThroughControlCenter"
}

// Public Bluetooth APIs can only open the baseband link. They cannot ask
// AirPods to move their audio from another device, or bring their output back
// while the link is already up, so a click could wait many seconds for nothing.
// AirPlay receivers can only be connected from the system picker. Control
// Center does all of this, so with the user's consent and Accessibility access
// MacMix presses the row there the way the user would.
nonisolated enum ControlCenterAudioOutputSwitcher {
    enum Route: Sendable {
        // Headphones and other outputs in the Sound list.
        case sound
        // Receivers listed after the AirPlay button in the Sound module.
        case airPlay
    }

    enum Failure: String, Error {
        case notTrusted = "not_trusted"
        case controlCenterUnavailable = "control_center_unavailable"
        case menuBarItemNotFound = "menu_bar_item_not_found"
        case panelDidNotOpen = "panel_did_not_open"
        case soundModuleNotFound = "sound_module_not_found"
        case airPlayButtonNotFound = "airplay_button_not_found"
        case deviceNotListed = "device_not_listed"
        case pressFailed = "press_failed"
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Selects the output named `deviceName` in Control Center's Sound list and
    /// closes Control Center again. Runs off the main thread: every
    /// Accessibility call is a synchronous round trip to another process.
    @MainActor
    static func selectOutput(named deviceName: String, route: Route) async -> Result<Void, Failure> {
        // Accessibility uses top-left coordinates with the primary display at
        // the origin; the menu bar is the strip above its visible frame.
        guard let screen = NSScreen.screens.first else { return .failure(.menuBarItemNotFound) }
        let menuBar = MenuBarGeometry(
            minX: screen.frame.minX,
            maxX: screen.frame.maxX,
            height: max(screen.frame.maxY - screen.visibleFrame.maxY, 24)
        )
        return await Task.detached(priority: .userInitiated) {
            Session(menuBar: menuBar).selectOutput(named: deviceName, route: route)
        }.value
    }

    private struct MenuBarGeometry: Sendable {
        let minX: CGFloat
        let maxX: CGFloat
        let height: CGFloat
    }

    /// Picks the Sound list entry for the paired name. Control Center lists
    /// the device's own name, which can differ from the paired name the way the
    /// LE name does ("AirPods Pro 3" for "AirPods Pro").
    static func matchingEntry(for deviceName: String, among names: [String]) -> String? {
        func normalized(_ name: String) -> String {
            name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .replacingOccurrences(of: "’", with: "'")
                .trimmingCharacters(in: .whitespaces)
        }
        let wanted = normalized(deviceName)
        guard !wanted.isEmpty else { return nil }
        if let exact = names.first(where: { normalized($0) == wanted }) {
            return exact
        }
        let related = names.filter {
            let name = normalized($0)
            return !name.isEmpty && (name.hasPrefix(wanted) || wanted.hasPrefix(name))
        }
        return related.count == 1 ? related[0] : nil
    }

    private static let menuBarItemIdentifier = "com.apple.menuextra.controlcenter"
    private static let soundModuleIdentifier = "module-Sound"
    private static let airPlayButtonIdentifier = "controlcenter-airplay"
    private static let soundDevicePrefix = "sound-device-"

    // The menu bar item moves only when menu bar items change; remember where
    // it was so the next connection skips the scan.
    private static let lastMenuBarItemPosition = OSAllocatedUnfairLock<CGPoint?>(initialState: nil)

    private struct Session {
        let menuBar: MenuBarGeometry

        func selectOutput(named deviceName: String, route: Route) -> Result<Void, Failure> {
            guard AXIsProcessTrusted() else { return .failure(.notTrusted) }
            guard let pid = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.controlcenter"
            ).first?.processIdentifier else {
                return .failure(.controlCenterUnavailable)
            }
            let controlCenter = AXUIElementCreateApplication(pid)
            guard let menuBarItem = findMenuBarItem() else { return .failure(.menuBarItemNotFound) }

            let wasOpen = isPanelOpen(controlCenter)
            if !wasOpen {
                guard press(menuBarItem) else { return .failure(.pressFailed) }
                guard waitUntil(timeout: 1.5, { isPanelOpen(controlCenter) }) else {
                    return .failure(.panelDidNotOpen)
                }
            }

            let result = selectInOpenPanel(controlCenter, deviceName: deviceName, route: route)
            close(controlCenter, using: menuBarItem)
            return result
        }

        private func selectInOpenPanel(
            _ controlCenter: AXUIElement,
            deviceName: String,
            route: Route
        ) -> Result<Void, Failure> {
            func matchingRow() -> (name: String, element: AXUIElement)? {
                let rows = soundDeviceRows(controlCenter)
                guard let name = matchingEntry(for: deviceName, among: rows.map(\.name)) else { return nil }
                return rows.first { $0.name == name }
            }

            if matchingRow() == nil {
                switch route {
                case .sound:
                    guard let module = first(in: windows(controlCenter), where: {
                        string($0, kAXIdentifierAttribute) == soundModuleIdentifier
                    }) else {
                        return .failure(.soundModuleNotFound)
                    }
                    guard press(module) else { return .failure(.pressFailed) }
                    _ = waitUntil(timeout: 1.5) { matchingRow() != nil }
                case .airPlay:
                    guard let button = first(in: windows(controlCenter), where: {
                        string($0, kAXIdentifierAttribute) == airPlayButtonIdentifier
                    }) else {
                        return .failure(.airPlayButtonNotFound)
                    }
                    guard press(button) else { return .failure(.pressFailed) }
                    // Receivers fill in as Control Center finds them on the network.
                    _ = waitUntil(timeout: 4) { matchingRow() != nil }
                }
            }

            guard let row = matchingRow() else { return .failure(.deviceNotListed) }
            if string(row.element, kAXValueAttribute) == "1" {
                // Already selected; pressing an AirPlay receiver again would drop it.
                return .success(())
            }
            return press(row.element) ? .success(()) : .failure(.pressFailed)
        }

        // The Sound details view sits one level above the main panel, so the
        // menu bar item may need a second press.
        private func close(_ controlCenter: AXUIElement, using menuBarItem: AXUIElement) {
            for _ in 0..<3 where isPanelOpen(controlCenter) {
                guard press(menuBarItem) else { return }
                _ = waitUntil(timeout: 0.4) { !isPanelOpen(controlCenter) }
            }
        }

        private func soundDeviceRows(_ controlCenter: AXUIElement) -> [(name: String, element: AXUIElement)] {
            var rows: [(String, AXUIElement)] = []
            visit(windows(controlCenter)) { element in
                // Each output also has a disclosure triangle with the same identifier.
                guard let identifier = string(element, kAXIdentifierAttribute),
                      identifier.hasPrefix(soundDevicePrefix),
                      string(element, kAXRoleAttribute) != kAXDisclosureTriangleRole as String,
                      actions(element).contains(kAXPressAction as String) else {
                    return
                }
                rows.append((String(identifier.dropFirst(soundDevicePrefix.count)), element))
            }
            return rows
        }

        private func isPanelOpen(_ controlCenter: AXUIElement) -> Bool {
            windows(controlCenter).contains {
                string($0, kAXSubroleAttribute) == kAXSystemDialogSubrole as String
            }
        }

        private func windows(_ controlCenter: AXUIElement) -> [AXUIElement] {
            children(controlCenter, attribute: kAXWindowsAttribute)
        }

        // Menu bar items belong to a separate agent process on current macOS,
        // and Control Center no longer exposes them, so hit-test the menu bar.
        private func findMenuBarItem() -> AXUIElement? {
            let system = AXUIElementCreateSystemWide()
            if let position = lastMenuBarItemPosition.withLock({ $0 }),
               let item = menuBarItem(at: position, system: system) {
                return item
            }
            let y = menuBar.height / 2
            for x in stride(from: menuBar.maxX - 6, through: menuBar.minX + 6, by: -8) {
                let point = CGPoint(x: x, y: y)
                if let item = menuBarItem(at: point, system: system) {
                    lastMenuBarItemPosition.withLock { $0 = point }
                    return item
                }
            }
            lastMenuBarItemPosition.withLock { $0 = nil }
            return nil
        }

        private func menuBarItem(at point: CGPoint, system: AXUIElement) -> AXUIElement? {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
                  var element = hit else {
                return nil
            }
            for _ in 0..<4 {
                if string(element, kAXIdentifierAttribute) == menuBarItemIdentifier {
                    return element
                }
                guard let parent = attribute(element, kAXParentAttribute),
                      CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                    return nil
                }
                element = parent as! AXUIElement
            }
            return nil
        }

        private func actions(_ element: AXUIElement) -> [String] {
            var names: CFArray?
            guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
            return (names as? [String]) ?? []
        }

        private func press(_ element: AXUIElement) -> Bool {
            AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        }

        private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() {
                guard Date() < deadline else { return false }
                Thread.sleep(forTimeInterval: 0.025)
            }
            return true
        }

        private func first(in roots: [AXUIElement], where match: (AXUIElement) -> Bool) -> AXUIElement? {
            var found: AXUIElement?
            visit(roots) { element in
                if match(element) {
                    found = element
                    return false
                }
                return true
            }
            return found
        }

        private func visit(_ roots: [AXUIElement], _ body: (AXUIElement) -> Void) {
            visit(roots) { element in
                body(element)
                return true
            }
        }

        // Breadth-first, bounded so an unexpected tree cannot stall the switch.
        private func visit(_ roots: [AXUIElement], _ body: (AXUIElement) -> Bool) {
            var queue = roots
            var index = 0
            while index < queue.count, index < 600 {
                let element = queue[index]
                index += 1
                guard body(element) else { return }
                queue.append(contentsOf: children(element))
            }
        }

        private func children(_ element: AXUIElement, attribute name: String = kAXChildrenAttribute) -> [AXUIElement] {
            (attribute(element, name) as? [AXUIElement]) ?? []
        }

        private func string(_ element: AXUIElement, _ name: String) -> String? {
            switch attribute(element, name) {
            case let value as String: value
            case let value as NSNumber: value.stringValue
            default: nil
            }
        }

        private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
    }
}
