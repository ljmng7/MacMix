//
//  AppearanceTheme.swift
//  MacMix
//

import AppKit
import SwiftUI

enum ThemePreference {
    static let accentColor = "MacMix.AccentColor"
    static let customAccentColor = "MacMix.CustomAccentColor"
    static let savedCustomAccentColors = "MacMix.SavedCustomAccentColors"

    /// The main window background material choice was removed; every window now
    /// uses the default background, so drop the stored value.
    static func removeRetiredPreferences() {
        UserDefaults.standard.removeObject(forKey: "MacMix.MainInterfaceBackgroundMaterial")
    }
}

struct CustomThemeAccentColor: Equatable, Hashable {
    let red: Double
    let green: Double
    let blue: Double

    static let defaultHex = ""

    init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    init?(hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            return nil
        }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }

    init?(nsColor: NSColor) {
        var resolvedRGB: NSColor?
        if let appearance = NSApp?.effectiveAppearance {
            appearance.performAsCurrentDrawingAppearance {
                resolvedRGB = nsColor.usingColorSpace(.sRGB) ?? nsColor.usingColorSpace(.deviceRGB)
            }
        } else {
            resolvedRGB = nsColor.usingColorSpace(.sRGB) ?? nsColor.usingColorSpace(.deviceRGB)
        }
        guard let rgb = resolvedRGB else {
            return nil
        }
        self.init(
            red: Double(rgb.redComponent),
            green: Double(rgb.greenComponent),
            blue: Double(rgb.blueComponent)
        )
    }

    init(hue: Double, saturation: Double, brightness: Double) {
        let h = (hue.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)
        let s = min(max(saturation, 0), 1)
        let v = min(max(brightness, 0), 1)

        let sector = h * 6
        let index = Int(floor(sector)) % 6
        let fraction = sector - floor(sector)
        let p = v * (1 - s)
        let q = v * (1 - fraction * s)
        let t = v * (1 - (1 - fraction) * s)

        switch index {
        case 0: self.init(red: v, green: t, blue: p)
        case 1: self.init(red: q, green: v, blue: p)
        case 2: self.init(red: p, green: v, blue: t)
        case 3: self.init(red: p, green: q, blue: v)
        case 4: self.init(red: t, green: p, blue: v)
        default: self.init(red: v, green: p, blue: q)
        }
    }

    var hsb: (hue: Double, saturation: Double, brightness: Double) {
        let maxComponent = max(red, max(green, blue))
        let minComponent = min(red, min(green, blue))
        let delta = maxComponent - minComponent

        let brightness = maxComponent
        let saturation = maxComponent == 0 ? 0 : delta / maxComponent

        let hue: Double
        if delta == 0 {
            hue = 0
        } else if maxComponent == red {
            hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) / 6
        } else if maxComponent == green {
            hue = ((blue - red) / delta + 2) / 6
        } else {
            hue = ((red - green) / delta + 4) / 6
        }

        return (hue < 0 ? hue + 1 : hue, saturation, brightness)
    }

    var hexString: String {
        String(
            format: "#%02X%02X%02X",
            Int((red * 255).rounded()),
            Int((green * 255).rounded()),
            Int((blue * 255).rounded())
        )
    }

    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue)
    }

    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}

struct ThemeAccentValue: Equatable {
    let accentColor: ThemeAccentColor
    let customColorHex: String

    func resolvedColor(hasStudioAccess: Bool) -> Color {
        accentColor.resolvedColor(
            customColorHex: customColorHex,
            hasStudioAccess: hasStudioAccess
        )
    }
}

@propertyWrapper
struct ThemeAccentStorage: DynamicProperty {
    @AppStorage(ThemePreference.accentColor) private var accentColor: ThemeAccentColor = .system
    @AppStorage(ThemePreference.customAccentColor) private var customColorHex: String = CustomThemeAccentColor.defaultHex

    var wrappedValue: ThemeAccentValue {
        ThemeAccentValue(accentColor: accentColor, customColorHex: customColorHex)
    }

    var selectionBinding: Binding<ThemeAccentColor> {
        $accentColor
    }

    var customColorHexBinding: Binding<String> {
        $customColorHex
    }
}

@MainActor
final class ThemeCustomColorCommitter {
    static let shared = ThemeCustomColorCommitter()

    private static let coalesceInterval: Duration = .milliseconds(120)

    private var pendingHex: String?
    private var applyTask: Task<Void, Never>?

    func scheduleApply(hex: String) {
        pendingHex = hex
        guard applyTask == nil else { return }

        applyTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                // Coalesce continuous drags before writing UserDefaults
                // and invalidating SwiftUI views across windows.
                do { try await Task.sleep(for: Self.coalesceInterval) } catch { break }
                guard let nextHex = pendingHex else { break }
                pendingHex = nil
                commit(hex: nextHex)
            }
            applyTask = nil
        }
    }

    func commitImmediately(hex: String) {
        applyTask?.cancel()
        applyTask = nil
        pendingHex = nil
        commit(hex: hex)
    }

    func flushPending() {
        applyTask?.cancel()
        applyTask = nil
        if let nextHex = pendingHex {
            pendingHex = nil
            commit(hex: nextHex)
        }
    }

    func cancelPending() {
        applyTask?.cancel()
        applyTask = nil
        pendingHex = nil
    }

    private func commit(hex: String) {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: ThemePreference.customAccentColor) != hex {
            defaults.set(hex, forKey: ThemePreference.customAccentColor)
        }
        if defaults.string(forKey: ThemePreference.accentColor) != ThemeAccentColor.custom.rawValue {
            defaults.set(ThemeAccentColor.custom.rawValue, forKey: ThemePreference.accentColor)
        }
    }
}

struct MainInterfaceWindowBackgroundModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.containerBackground(Color(nsColor: .windowBackgroundColor), for: .window)
        } else {
            content
        }
    }
}

enum ThemeAccentColor: String, CaseIterable, Identifiable {
    case system
    case blue
    case purple
    case pink
    case red
    case orange
    case yellow
    case green
    case gray
    case custom

    var id: Self { self }

    func resolvedColor(
        customColorHex: String = CustomThemeAccentColor.defaultHex,
        hasStudioAccess: Bool
    ) -> Color {
        let effective = hasStudioAccess ? self : .system
        switch effective {
        case .system:
            // On macOS 15, a tint of Color(nsColor: .controlAccentColor) renders
            // switch toggles red; Color.accentColor follows the same system accent.
            return .accentColor
        case .custom:
            return Self.customColor(forHex: customColorHex)
        default:
            return effective.color
        }
    }

    static func customColor(forHex hex: String) -> Color {
        CustomThemeAccentColor(hex: hex)?.color ?? Color(nsColor: .controlAccentColor)
    }

    var color: Color {
        switch self {
        case .system:
            Color(nsColor: .controlAccentColor)
        case .blue:
            Color(nsColor: .systemBlue)
        case .purple:
            Color(nsColor: .systemPurple)
        case .pink:
            Color(
                .sRGB,
                red: 0.968627,
                green: 0.309804,
                blue: 0.619608
            )
        case .red:
            Color(nsColor: .systemRed)
        case .orange:
            Color(nsColor: .systemOrange)
        case .yellow:
            Color(nsColor: .systemYellow)
        case .green:
            Color(nsColor: .systemGreen)
        case .gray:
            Color(nsColor: .systemGray)
        case .custom:
            Color(nsColor: .controlAccentColor)
        }
    }

    var nsColor: NSColor {
        switch self {
        case .system:
            .controlAccentColor
        case .blue:
            .systemBlue
        case .purple:
            .systemPurple
        case .pink:
            NSColor(srgbRed: 0.968627, green: 0.309804, blue: 0.619608, alpha: 1)
        case .red:
            .systemRed
        case .orange:
            .systemOrange
        case .yellow:
            .systemYellow
        case .green:
            .systemGreen
        case .gray:
            .systemGray
        case .custom:
            .controlAccentColor
        }
    }

    var localizedName: LocalizedStringResource {
        switch self {
        case .system:
            "System"
        case .blue:
            "Blue"
        case .purple:
            "Purple"
        case .pink:
            "Pink"
        case .red:
            "Red"
        case .orange:
            "Orange"
        case .yellow:
            "Yellow"
        case .green:
            "Green"
        case .gray:
            "Gray"
        case .custom:
            "Custom"
        }
    }
}
