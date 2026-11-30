//
//  AppearanceTheme.swift
//  MacMix
//

import AppKit
import SwiftUI

enum ThemePreference {
    static let accentColor = "MacMix.AccentColor"

    /// The main window background material choice was removed; every window now
    /// uses the default background, so drop the stored value.
    static func removeRetiredPreferences() {
        UserDefaults.standard.removeObject(forKey: "MacMix.MainInterfaceBackgroundMaterial")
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

    var id: Self { self }

    func resolvedColor(hasStudioAccess: Bool) -> Color {
        let effective = hasStudioAccess ? self : .system
        // On macOS 15, a tint of Color(nsColor: .controlAccentColor) renders
        // switch toggles red; Color.accentColor follows the same system accent.
        return effective == .system ? .accentColor : effective.color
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
        }
    }
}
