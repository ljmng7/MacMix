import AppKit
import QuartzCore
import SwiftUI

extension EnvironmentValues {
    @Entry var usesMenuBarSegmentLayout = false
}

struct NativeSegmentedControl: NSViewRepresentable {
    struct Segment: Equatable {
        let title: String
        var imageName: String? = nil
    }

    let segments: [Segment]
    @Binding var selectedIndex: Int
    var isEnabled = true
    var controlSize: NSControl.ControlSize = .regular
    var accessibilityTitle: String? = nil
    @Environment(\.usesMenuBarSegmentLayout) private var usesMenuBarSegmentLayout

    func makeCoordinator() -> Coordinator {
        Coordinator(selectedIndex: $selectedIndex)
    }

    func makeNSView(context: Context) -> NSView {
        let control = NSSegmentedControl(
            labels: [],
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(Coordinator.selectionChanged(_:))
        )
        context.coordinator.control = control
        control.segmentDistribution = .fillEqually
        control.controlSize = controlSize
        control.selectedSegmentBezelColor = nil
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
            control.borderShape = .capsule
        }
        if #available(macOS 27.0, *), AppAppearanceFeatures.usesLiquidGlass {
            control.role = .tabs
        }
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configureSegments(in: control, coordinator: context.coordinator)
        control.selectedSegment = selectedIndex
        if usesMenuBarSegmentLayout {
            return MenuBarSegmentHost(control: control)
        }
        return control
    }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        guard let control = coordinator.control else { return }
        coordinator.selectedIndex = $selectedIndex
        let sizeChanged = control.controlSize != controlSize
        if sizeChanged {
            control.controlSize = controlSize
        }

        let segmentsChanged = configureSegments(in: control, coordinator: coordinator)
        if sizeChanged || segmentsChanged {
            (view as? MenuBarSegmentHost)?.invalidateIntrinsicContentSize()
        }
        control.isEnabled = isEnabled
        control.setAccessibilityLabel(accessibilityTitle)
        if control.selectedSegment != selectedIndex {
            if #available(macOS 26.0, *),
               AppAppearanceFeatures.usesLiquidGlass,
               context.transaction.animation != nil,
               control.window != nil,
               control.selectedSegment >= 0 {
                let targetIndex = selectedIndex
                coordinator.pendingAnimatedSelection = targetIndex
                DispatchQueue.main.async { [weak control, weak coordinator] in
                    guard let control, let coordinator,
                          coordinator.pendingAnimatedSelection == targetIndex,
                          control.selectedSegment != targetIndex else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(false)
                    NSAnimationContext.runAnimationGroup { animContext in
                        animContext.allowsImplicitAnimation = true
                        animContext.duration = 0.28
                        control.selectedSegment = targetIndex
                        control.layoutSubtreeIfNeeded()
                    }
                    CATransaction.commit()
                }
            } else {
                coordinator.pendingAnimatedSelection = nil
                control.selectedSegment = selectedIndex
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        guard let host = nsView as? MenuBarSegmentHost else { return nil }
        let ideal = host.intrinsicContentSize
        return CGSize(width: proposal.width ?? ideal.width, height: ideal.height)
    }

    @discardableResult
    private func configureSegments(in control: NSSegmentedControl, coordinator: Coordinator) -> Bool {
        guard coordinator.segments != segments else { return false }
        coordinator.segments = segments
        control.segmentCount = segments.count
        for (index, segment) in segments.enumerated() {
            let image = segment.imageName.flatMap { name in
                NSImage(named: NSImage.Name(name))?.copy() as? NSImage
            }
            image?.isTemplate = true
            image?.accessibilityDescription = segment.title
            control.setImage(image, forSegment: index)
            control.setImageScaling(.scaleProportionallyDown, forSegment: index)
            control.setLabel(image == nil ? segment.title : "", forSegment: index)
        }
        control.invalidateIntrinsicContentSize()
        return true
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var control: NSSegmentedControl?
        var selectedIndex: Binding<Int>
        var segments: [Segment] = []
        var pendingAnimatedSelection: Int?

        init(selectedIndex: Binding<Int>) {
            self.selectedIndex = selectedIndex
        }

        @objc
        func selectionChanged(_ sender: NSSegmentedControl) {
            pendingAnimatedSelection = nil
            let index = sender.selectedSegment
            guard segments.indices.contains(index), selectedIndex.wrappedValue != index else { return }
            selectedIndex.wrappedValue = index

            // Accessory selections can be rejected by hardware without a SwiftUI update.
            DispatchQueue.main.async { [weak self, weak sender] in
                guard let self, let sender, sender.selectedSegment == index else { return }
                let confirmedIndex = self.selectedIndex.wrappedValue
                if confirmedIndex != index {
                    sender.selectedSegment = confirmedIndex
                }
            }
        }
    }
}

private final class MenuBarSegmentHost: NSView {
    let control: NSSegmentedControl

    init(control: NSSegmentedControl) {
        self.control = control
        super.init(frame: .zero)
        clipsToBounds = true
        needsLayout = true
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { control.intrinsicContentSize }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0,
              control.superview == nil || control.frame != bounds else { return }

        // The status window changes height during the reveal. Install the
        // control at its real row bounds and suppress AppKit's redundant layout
        // animation so SwiftUI's moving clip reveals stationary artwork.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            control.frame = bounds
            if control.superview == nil {
                addSubview(control)
            }
            control.layoutSubtreeIfNeeded()
        }
    }
}
