import SwiftUI

struct ShortcutPicker<Option: Equatable>: NSViewRepresentable {
    let title: LocalizedStringResource
    @Binding var selection: Option
    let options: [Option]
    let ranges: [String]
    let modifiers: (Option) -> [String]

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.selectOption(_:))
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.picker = self
        let isEnabled = context.environment.isEnabled
        button.isEnabled = isEnabled
        button.alignment = context.environment.layoutDirection == .rightToLeft ? .left : .right
        button.setAccessibilityLabel(String(localized: title))
        let scheme = context.environment.colorScheme
        let choices = options.map { option in
            let keys = modifiers(option)
            return keys.isEmpty ? [] : keys + ranges
        }
        if context.coordinator.scheme != scheme
            || context.coordinator.isEnabled != isEnabled
            || context.coordinator.choices != choices {
            let menu = NSMenu()
            for keys in choices {
                menu.addItem(item(for: keys, scheme: scheme, isEnabled: isEnabled))
            }
            button.menu = menu
            context.coordinator.scheme = scheme
            context.coordinator.isEnabled = isEnabled
            context.coordinator.choices = choices
            button.invalidateIntrinsicContentSize()
        }
        if let index = options.firstIndex(of: selection), button.indexOfSelectedItem != index {
            button.selectItem(at: index)
        }
    }

    private func item(for keys: [String], scheme: ColorScheme, isEnabled: Bool) -> NSMenuItem {
        let label = keys.isEmpty ? String(localized: "Off") : keys.joined(separator: " ")
        let item = NSMenuItem(title: label, action: nil, keyEquivalent: "")
        if !keys.isEmpty, let image = ShortcutKeycaps.image(for: keys, scheme: scheme, isEnabled: isEnabled) {
            item.title = ""
            item.image = image
            item.setAccessibilityLabel(label)
        }
        return item
    }

    @MainActor final class Coordinator: NSObject {
        var picker: ShortcutPicker
        var scheme: ColorScheme?
        var isEnabled: Bool?
        var choices: [[String]] = []

        init(_ picker: ShortcutPicker) { self.picker = picker }

        @objc func selectOption(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            guard picker.options.indices.contains(index) else { return }
            picker.selection = picker.options[index]
            if let actual = picker.options.firstIndex(of: picker.selection), actual != index {
                sender.selectItem(at: actual)
            }
        }
    }
}

private struct ShortcutKeycaps: View {
    private struct CacheKey: Hashable {
        let keys: [String]
        let scheme: ColorScheme
        let isEnabled: Bool
    }

    // Native menu items accept images. Render each fixed combination once per appearance.
    @MainActor private static var images: [CacheKey: NSImage] = [:]

    @MainActor static func image(for keys: [String], scheme: ColorScheme, isEnabled: Bool) -> NSImage? {
        let cacheKey = CacheKey(keys: keys, scheme: scheme, isEnabled: isEnabled)
        if let image = images[cacheKey] { return image }
        let renderer = ImageRenderer(
            content: ShortcutKeycaps(keys: keys, isEnabled: isEnabled).environment(\.colorScheme, scheme)
        )
        renderer.scale = 2
        guard let image = renderer.nsImage else { return nil }
        images[cacheKey] = image
        return image
    }

    let keys: [String]
    let isEnabled: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { key in
                legend(for: key)
                    .foregroundStyle(Color(white: scheme == .dark ? 0.93 : 0.19))
                    .frame(minWidth: 21, minHeight: 19)
                    .background { keySurface }
            }
        }
        .fixedSize()
        .padding(2)
        .opacity(isEnabled ? 1 : 0.42)
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder private func legend(for key: String) -> some View {
        let symbol = switch key {
        case "⌃": "control"
        case "⌥": "option"
        case "⇧": "shift"
        case "⌘": "command"
        default: ""
        }
        if symbol.isEmpty {
            Text(verbatim: key)
                .font(.system(size: 11, weight: .regular, design: .rounded))
                .padding(.horizontal, 6)
        } else {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .medium))
        }
    }

    private var keySurface: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        let inner = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        let face = dark ? [Color(white: 0.33), Color(white: 0.27)] : [.white, Color(white: 0.974)]
        let rim = dark
            ? [Color.white.opacity(0.22), .white.opacity(0.045)]
            : [Color.black.opacity(0.09), .black.opacity(0.155)]

        return shape
            .fill(LinearGradient(colors: face, startPoint: .top, endPoint: .bottom))
            .shadow(
                color: .black.opacity(dark ? 0.28 : 0.065),
                radius: 0.85,
                x: 0,
                y: 0.6
            )
            .overlay {
                if !dark {
                    inner
                        .strokeBorder(
                            LinearGradient(colors: [.white.opacity(0.95), .clear], startPoint: .top, endPoint: .center),
                            lineWidth: 0.5
                        )
                        .padding(0.5)
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: rim, startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.5
                )
            }
    }
}
