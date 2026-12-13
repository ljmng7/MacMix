import AppKit
import SwiftUI

/// Keeps the control panel's sidebar from being collapsed by dragging its divider,
/// the way System Settings pins its sidebar.
///
/// System Settings uses SwiftUI's SPI `View.fixedSidebar(_:)`. That modifier is not in
/// the public interface, so this does the AppKit-level equivalent: it finds the
/// `NSSplitViewItem` that hosts the sidebar column and turns off `canCollapse`.
struct FixedSidebarLock: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Anchor() }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? Anchor)?.scheduleLock()
    }

    private final class Anchor: NSView {
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleLock()
        }

        func scheduleLock() {
            guard window != nil else { return }
            // SwiftUI installs the split view items after the first layout pass.
            DispatchQueue.main.async { [weak self] in self?.lock() }
        }

        private func lock() {
            guard let item = sidebarItem() else { return }
            if item.canCollapse { item.canCollapse = false }
            item.canCollapseFromWindowResize = false
            if item.isCollapsed { item.isCollapsed = false }
            // SwiftUI may reapply its own value when the split view updates.
            if observation == nil {
                observation = item.observe(\.canCollapse, options: [.new]) { item, _ in
                    guard item.canCollapse else { return }
                    DispatchQueue.main.async { item.canCollapse = false }
                }
            }
        }

        private func sidebarItem() -> NSSplitViewItem? {
            var view: NSView? = superview
            while let current = view {
                if let splitView = current as? NSSplitView,
                   let controller = splitView.delegate as? NSSplitViewController {
                    return controller.splitViewItems.first { $0.behavior == .sidebar }
                        ?? controller.splitViewItems.first
                }
                view = current.superview
            }
            return nil
        }
    }
}
