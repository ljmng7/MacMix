import AppKit
import CoreImage
import ImageIO
import Observation
import SwiftUI

/// The top-right corner of the system's default wallpaper, where the menu bar extra
/// and its panel appear, and the colour of the menu bar's items over it. The
/// default wallpaper comes with every macOS release, so the previews show the one
/// of the system they run on.
@MainActor
@Observable
final class DefaultWallpaperCorner {
    static let shared = DefaultWallpaperCorner()

    private(set) var image: CGImage?
    private(set) var menuBarImage: CGImage?
    /// Whether the menu bar draws dark items over this wallpaper.
    private(set) var menuBarHasDarkItems = false
    @ObservationIgnored private var isLoading = false

    private init() {}

    private nonisolated static let url = URL(filePath: "/System/Library/CoreServices/DefaultDesktop.heic")
    /// Size of the corner relative to the visible wallpaper's height.
    private nonisolated static let cornerHeightFraction: CGFloat = 0.6

    func load() {
        guard image == nil, !isLoading, let screen = NSScreen.main else { return }
        isLoading = true
        let screenAspect = screen.frame.width / max(screen.frame.height, 1)
        let menuBarFraction = NSStatusBar.system.thickness / max(screen.frame.height, 1)
        let previewAspect = SystemVolumePanelModePreview.size.width / SystemVolumePanelModePreview.size.height
        Task.detached(priority: .utility) { [weak self] in
            let corner = Self.loadCorner(
                screenAspect: screenAspect,
                menuBarFraction: menuBarFraction,
                previewAspect: previewAspect
            )
            await self?.apply(corner)
        }
    }

    private func apply(_ corner: (image: CGImage, menuBarImage: CGImage?, menuBarHasDarkItems: Bool)?) {
        isLoading = false
        image = corner?.image
        menuBarImage = corner?.menuBarImage
        menuBarHasDarkItems = corner?.menuBarHasDarkItems ?? false
    }

    private nonisolated static func loadCorner(
        screenAspect: CGFloat,
        menuBarFraction: CGFloat,
        previewAspect: CGFloat
    ) -> (image: CGImage, menuBarImage: CGImage?, menuBarHasDarkItems: Bool)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let full = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary)
        else { return nil }

        // The desktop fills the screen with the picture, so only part of it shows.
        let width = CGFloat(full.width)
        let height = CGFloat(full.height)
        var visible = CGRect(x: 0, y: 0, width: width, height: height)
        if width / height > screenAspect {
            visible.size.width = height * screenAspect
            visible.origin.x = (width - visible.width) / 2
        } else {
            visible.size.height = width / screenAspect
            visible.origin.y = (height - visible.height) / 2
        }

        let cornerHeight = visible.height * cornerHeightFraction
        let cornerWidth = min(cornerHeight * previewAspect, visible.width)
        let cornerRect = CGRect(
            x: visible.maxX - cornerWidth,
            y: visible.minY,
            width: cornerWidth,
            height: cornerHeight
        ).integral
        let menuBarRect = CGRect(
            x: visible.minX,
            y: visible.minY,
            width: visible.width,
            height: max(1, visible.height * menuBarFraction)
        ).integral
        guard let corner = full.cropping(to: cornerRect) else { return nil }
        // Sample the actual menu bar band before scaling it to the illustrative
        // preview height. A broad desktop-scale blur avoids pulling sharp trees
        // and sky from the panel area into the menu bar.
        let backdrop = CIImage(cgImage: full)
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: visible.height * 0.08])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.7])
        let blurred = CIContext().createCGImage(backdrop, from: CGRect(x: 0, y: 0, width: width, height: height))
        let barCornerRect = CGRect(
            x: cornerRect.minX,
            y: menuBarRect.minY,
            width: cornerRect.width,
            height: menuBarRect.height
        )
        return (
            corner,
            blurred?.cropping(to: barCornerRect),
            isLight(full.cropping(to: menuBarRect) ?? corner)
        )
    }

    /// Averages the strip under the menu bar in gamma space, as the menu bar does,
    /// and compares the luminance of that colour with the menu bar's threshold for
    /// switching to dark items.
    private nonisolated static func isLight(_ image: CGImage) -> Bool {
        guard let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let pixel = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        func linear(_ value: UInt8) -> Double {
            let c = Double(value) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(pixel[0]) + 0.7152 * linear(pixel[1]) + 0.0722 * linear(pixel[2])
        let threshold: Double
        if #available(macOS 26.0, *) { threshold = 0.354 } else { threshold = 0.33 }
        return luminance > threshold
    }
}

/// A drawn preview of a temporary panel mode: the menu bar extra over the corner of
/// the system's default wallpaper, and below it the panel as abstract rows on glass.
struct SystemVolumePanelModePreview: View {
    let mode: SystemVolumePanelMode
    private let wallpaper = DefaultWallpaperCorner.shared

    static let size = CGSize(width: 84, height: 112)
    private static let cornerRadius: CGFloat = 8

    var body: some View {
        PreviewWallpaper()
            .frame(width: Self.size.width, height: Self.size.height)
            .overlay(alignment: .top) { PreviewMenuBarBackground() }
            // The panel hangs from the menu bar; the full panel ends just above the bottom.
            .overlay(alignment: .topTrailing) {
                PreviewPanel(mode: mode)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Self.panelOrigin.y)
                    .padding(.trailing, Self.size.width - Self.panelOrigin.x - PreviewPanel.width)
            }
            .overlay(alignment: .topTrailing) {
                PreviewMenuBarItem(hasDarkItems: wallpaper.menuBarHasDarkItems)
                    .padding(.top, 1.5)
                    .padding(.trailing, 17)
            }
            .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
            }
            // A soft shadow under the picture, like the Appearance previews.
            .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
            .onAppear { wallpaper.load() }
            .accessibilityHidden(true)
    }

    static let menuBarHeight: CGFloat = 10.5
    /// Where the panel's top-left corner sits, just below the menu bar and 5 pt in
    /// from the right edge.
    static let panelOrigin = CGPoint(x: size.width - 5 - PreviewPanel.width, y: 12)
}

/// The corner of the default wallpaper, or a plain fill while it loads.
private struct PreviewWallpaper: View {
    private let wallpaper = DefaultWallpaperCorner.shared

    var body: some View {
        if let image = wallpaper.image {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFill()
        } else {
            Color(nsColor: .quaternaryLabelColor)
        }
    }
}

/// The wallpaper behind a view at `origin` in the preview, blurred and saturated
/// like the backdrop of a material, scaled down to the preview.
private struct PreviewBackdrop: View {
    let origin: CGPoint

    var body: some View {
        // Takes exactly the size offered, whatever the size of the wallpaper on it.
        Color.clear
            .overlay(alignment: .topLeading) {
                PreviewWallpaper()
                    .frame(width: SystemVolumePanelModePreview.size.width, height: SystemVolumePanelModePreview.size.height)
                    .saturation(1.9)
                    .blur(radius: 4)
                    .offset(x: -origin.x, y: -origin.y)
            }
            .clipped()
    }
}

/// The legacy menu bar samples a strongly blurred band of the desktop. Keep
/// this separate from the more saturated material behind the popup panel.
private struct PreviewMenuBarBackground: View {
    private let wallpaper = DefaultWallpaperCorner.shared

    var body: some View {
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
            EmptyView()
        } else {
            Color.clear
                .overlay {
                    if let image = wallpaper.menuBarImage {
                        Image(decorative: image, scale: 1)
                            .resizable()
                    }
                }
                .overlay(Color.white.opacity(0.1))
                .frame(height: SystemVolumePanelModePreview.menuBarHeight)
                .clipped()
        }
    }
}

/// MacMix's menu bar item, highlighted as while its panel is open.
private struct PreviewMenuBarItem: View {
    let hasDarkItems: Bool

    var body: some View {
        let color: Color = hasDarkItems ? .black : .white
        Image(systemName: "speaker.wave.2.fill")
            .font(.system(size: 5.5, weight: .semibold))
            .foregroundStyle(color.opacity(0.9))
            .padding(.horizontal, 2.5)
            .padding(.vertical, 1)
            .background { highlight.fill(color.opacity(0.18)) }
    }

    /// The menu bar highlights an open item with a capsule from macOS 26, a rounded
    /// rectangle before.
    private var highlight: some InsettableShape {
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
            return RoundedRectangle(cornerRadius: 100, style: .continuous)
        }
        return RoundedRectangle(cornerRadius: 1.5, style: .continuous)
    }
}

private struct PreviewPanel: View {
    let mode: SystemVolumePanelMode
    static let width: CGFloat = 58
    /// The glass panel from macOS 26 has much rounder corners than the menu bar
    /// panel before it, about 10 pt on a 320 pt wide panel.
    private static var cornerRadius: CGFloat {
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass { return 6 }
        return 2.5
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 3) {
            rows
        }
        .padding(5)
        .frame(width: Self.width, alignment: .leading)
        .modifier(PreviewPanelGlass(shape: shape))
    }

    @ViewBuilder
    private var rows: some View {
        PreviewVolumeRow()
        if mode != .systemVolume {
            PreviewSeparator()
            PreviewBar(width: 12, opacity: 0.3)
            PreviewDeviceRow(isSelected: true)
            PreviewBar(width: 8, opacity: 0.3)
            PreviewAppRow(color: .red, fraction: 0.8)
        }
        if mode == .fullPanel {
            PreviewBar(width: 10, opacity: 0.3)
            PreviewDeviceRow(isSelected: true)
            PreviewSlider(fraction: 0.9)
            PreviewSeparator()
            PreviewBar(width: 20, opacity: 0.18)
            PreviewBar(width: 14, opacity: 0.18)
        }
    }
}

private struct PreviewPanelGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
            content.glassEffect(.regular, in: shape)
        } else {
            // The menu bar panel's thin material blurs about 60 pt, which would turn
            // this small wallpaper into one flat colour. Draw it scaled down instead:
            // the wallpaper under the panel, blurred and saturated, under a light tint.
            content
                .background {
                    PreviewBackdrop(origin: SystemVolumePanelModePreview.panelOrigin)
                    .overlay(colorScheme == .dark ? Color(white: 0.12).opacity(0.55) : Color(white: 0.965).opacity(0.5))
                    .clipShape(shape)
                }
                .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        }
    }
}

private struct PreviewBar: View {
    let width: CGFloat
    var opacity: Double = 0.22

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(opacity))
            .frame(width: width, height: 2.5)
    }
}

private struct PreviewSeparator: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.1))
            .frame(height: 0.5)
    }
}

private struct PreviewSlider: View {
    let fraction: CGFloat
    private static let knobHeight: CGFloat = 5.5
    /// Sliders have a capsule knob from macOS 26 and a round one before.
    private static var knobWidth: CGFloat {
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass { return 9 }
        return knobHeight
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.14))
                    .frame(height: 2.5)
                Capsule()
                    .fill(.tint)
                    .frame(width: proxy.size.width * fraction, height: 2.5)
                Capsule()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 0.6, y: 0.3)
                    .frame(width: Self.knobWidth, height: Self.knobHeight)
                    .offset(x: min(max(proxy.size.width * fraction - Self.knobWidth / 2, 0), proxy.size.width - Self.knobWidth))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 6)
    }
}

private struct PreviewVolumeRow: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 2.5) {
            PreviewBar(width: 18, opacity: 0.3)
            PreviewSlider(fraction: 0.55)
        }
    }
}

private struct PreviewDeviceRow: View {
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 3) {
            Circle()
                .fill(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.18)))
                .frame(width: 6, height: 6)
            PreviewBar(width: 28)
        }
    }
}

private struct PreviewAppRow: View {
    let color: Color
    let fraction: CGFloat

    var body: some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(color)
                .frame(width: 6, height: 6)
            PreviewSlider(fraction: fraction)
        }
    }
}
