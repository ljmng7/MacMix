//
//  MenuBarIconSettingsView.swift
//  MacMix
//

import AppKit
import SwiftUI

struct MenuBarIconStylePicker: View {
    @Binding var selection: MenuBarIconStyle

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(MenuBarIconStyle.allCases) { style in
                MenuBarIconStyleOption(
                    style: style,
                    isSelected: selection == style,
                    action: { selection = style }
                )
            }
        }
        .padding(.vertical, 8)
    }
}

private struct MenuBarIconStyleOption: View {
    let style: MenuBarIconStyle
    let isSelected: Bool
    let action: () -> Void

    private static let ringWidth: CGFloat = 3
    private static let ringGap: CGFloat = 1
    private static let cornerRadius: CGFloat = 12

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                MenuBarIconPreviewTile(style: style)
                    .overlay {
                        if isSelected {
                            let inset = Self.ringWidth + Self.ringGap
                            RoundedRectangle(cornerRadius: Self.cornerRadius + inset, style: .continuous)
                                .strokeBorder(.tint, lineWidth: Self.ringWidth)
                                .padding(-inset)
                        }
                    }

                Text(style.title)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(style.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(
            isSelected
                ? Text("Selected", comment: "Accessibility value for the selected menu bar icon style.")
                : Text("Not Selected", comment: "Accessibility value for an unselected menu bar icon style.")
        )
    }
}

private struct MenuBarIconPreviewTile: View {
    let style: MenuBarIconStyle

    private static let cornerRadius: CGFloat = 12
    private static let tileHeight: CGFloat = 68

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        ZStack {
            Image(decorative: style.previewAssetName)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity, minHeight: Self.tileHeight, maxHeight: Self.tileHeight)
                .clipped()

            MenuBarIconPreviewGlyph(style: style)
                .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.tileHeight)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
        .accessibilityHidden(true)
    }
}

private struct MenuBarIconPreviewGlyph: View {
    let style: MenuBarIconStyle

    private static var airPodsSymbolName: String {
        if #available(macOS 15.0, *) { return "airpods.pro" }
        return "airpodspro"
    }

    var body: some View {
        switch style {
        case .volume:
            AnimatedMenuBarVolumeGlyph()
        case .macMix:
            Image("macmix")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.white)
        case .outputDevice:
            Image(systemName: Self.airPodsSymbolName)
                .font(.system(size: 23, weight: .medium))
                .foregroundStyle(.white)
        case .scene:
            Image(systemName: "briefcase.fill")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white)
        }
    }
}

/// Cycles the volume icon from full -> half -> min -> mute -> min -> half -> full,
/// pausing 5 seconds between cycles.
private struct AnimatedMenuBarVolumeGlyph: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var level: MediaVolumeLevel = .max

    var body: some View {
        VolumeGlyph(level: reduceMotion ? .max : level, glyphHeight: 21, colorScheme: .dark, usesPureWhite: true)
            .frame(width: 44, height: 32)
            .task(id: reduceMotion) {
                guard !reduceMotion else {
                    level = .max
                    return
                }
                level = .max
                do {
                    try await Task.sleep(for: .milliseconds(800))
                } catch {
                    return
                }
                while !Task.isCancelled {
                    do {
                        level = .half
                        try await Task.sleep(for: .milliseconds(500))
                        guard !Task.isCancelled else { break }

                        level = .min
                        try await Task.sleep(for: .milliseconds(500))
                        guard !Task.isCancelled else { break }

                        level = .mute
                        try await Task.sleep(for: .milliseconds(1100))
                        guard !Task.isCancelled else { break }

                        level = .min
                        try await Task.sleep(for: .milliseconds(500))
                        guard !Task.isCancelled else { break }

                        level = .half
                        try await Task.sleep(for: .milliseconds(500))
                        guard !Task.isCancelled else { break }

                        level = .max
                        try await Task.sleep(for: .seconds(5))
                    } catch {
                        break
                    }
                }
            }
    }
}
