//
//  LockScreenWallpaperTone.swift
//  MacMix
//

import CoreGraphics
import Foundation
import ImageIO

/// Whether the wallpaper behind the lock screen card is light or dark, decided the way
/// macOS picks the menu bar's text colour from the wallpaper under it.
///
/// Measured by setting generated wallpapers and reading a status item's appearance: the
/// pixels are averaged as stored, gamma encoded, and the average colour's relative
/// luminance is compared with a threshold. On macOS 27.3 grey 160 gives a dark menu bar
/// and 161 a light one, a luminance of about 0.354; macOS 15 switches at about 0.33.
///
/// The card cannot see what is behind it on the lock screen, so the wallpaper is read
/// from the system's wallpaper store and the provider's static picture. Anything that is
/// not understood returns nil, and the caller falls back.
nonisolated enum LockScreenWallpaperTone {
    enum Tone: Equatable {
        /// A light background: the card's text goes dark.
        case light
        case dark
    }

    enum Placement: Equatable {
        /// Scaled to cover the screen and centred, cropping the overflow.
        case fill
        /// Scaled to fit inside the screen and centred.
        case fit
        /// Stretched to the screen in both directions.
        case stretch
    }

    /// A picture to sample, or a plain colour.
    enum Source {
        case image(CGImage, Placement)
        case color(red: Double, green: Double, blue: Double)
    }

    static let luminanceThreshold = 0.354

    static var storeURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store", isDirectory: true)
    }

    /// The tone behind `region`, given in points from the screen's top-left corner.
    static func tone(
        behind region: CGRect,
        screenSize: CGSize,
        displayUUID: String?,
        prefersDark: Bool
    ) -> Tone? {
        guard let source = source(displayUUID: displayUUID, prefersDark: prefersDark) else {
            return nil
        }
        switch source {
        case let .color(red, green, blue):
            return tone(ofAverage: (red, green, blue))
        case let .image(image, placement):
            let imageSize = CGSize(width: image.width, height: image.height)
            let rect = imageRect(for: region, screenSize: screenSize, imageSize: imageSize, placement: placement)
            guard let average = averageColor(of: image, in: rect) else {
                return nil
            }
            return tone(ofAverage: average)
        }
    }

    // MARK: - Decision

    /// `average` is an sRGB colour, gamma encoded, each channel from 0 to 1.
    static func tone(ofAverage average: (Double, Double, Double)) -> Tone {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(average.0) + 0.7152 * linear(average.1) + 0.0722 * linear(average.2)
        return luminance > luminanceThreshold ? .light : .dark
    }

    /// The mean of the gamma-encoded sRGB values in `rect`, given in pixels from the
    /// image's top-left corner and clipped to the image.
    static func averageColor(of image: CGImage, in rect: CGRect) -> (Double, Double, Double)? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let clipped = rect.integral.intersection(bounds)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1,
              let crop = image.cropping(to: clipped),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        // Converting to sRGB as drawn keeps the values gamma encoded, so the mean is
        // taken the way the menu bar takes it.
        let width = min(crop.width, 64)
        let height = min(crop.height, 64)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .medium
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else {
            return nil
        }
        var sums = (0.0, 0.0, 0.0)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            sums.0 += Double(pixels[index])
            sums.1 += Double(pixels[index + 1])
            sums.2 += Double(pixels[index + 2])
        }
        let count = Double(width * height) * 255
        return (sums.0 / count, sums.1 / count, sums.2 / count)
    }

    /// Where a screen region, in points from the top-left corner, falls in the picture,
    /// in pixels from the picture's top-left corner.
    static func imageRect(for region: CGRect, screenSize: CGSize, imageSize: CGSize, placement: Placement) -> CGRect {
        guard screenSize.width > 0, screenSize.height > 0, imageSize.width > 0, imageSize.height > 0 else {
            return .null
        }
        switch placement {
        case .stretch:
            let scaleX = imageSize.width / screenSize.width
            let scaleY = imageSize.height / screenSize.height
            return CGRect(
                x: region.minX * scaleX, y: region.minY * scaleY,
                width: region.width * scaleX, height: region.height * scaleY
            )
        case .fill, .fit:
            let widthScale = screenSize.width / imageSize.width
            let heightScale = screenSize.height / imageSize.height
            let scale = placement == .fill ? max(widthScale, heightScale) : min(widthScale, heightScale)
            let originX = (screenSize.width - imageSize.width * scale) / 2
            let originY = (screenSize.height - imageSize.height * scale) / 2
            return CGRect(
                x: (region.minX - originX) / scale, y: (region.minY - originY) / scale,
                width: region.width / scale, height: region.height / scale
            )
        }
    }

    // MARK: - Wallpaper store

    private static let extensionsDirectory = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions", isDirectory: true)
    private static let desktopPicturesDirectory = URL(fileURLWithPath: "/System/Library/Desktop Pictures", isDirectory: true)

    /// The desktop wallpaper's picture, from the wallpaper store. The lock screen shows the
    /// desktop wallpaper of the screen.
    static func source(displayUUID: String?, prefersDark: Bool) -> Source? {
        let indexURL = storeURL.appendingPathComponent("Index.plist")
        guard let data = try? Data(contentsOf: indexURL),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return source(index: root, displayUUID: displayUUID, prefersDark: prefersDark)
    }

    /// The picture named by the store's index, already parsed.
    static func source(index root: [String: Any], displayUUID: String?, prefersDark: Bool) -> Source? {
        guard let content = desktopContent(in: root, displayUUID: displayUUID),
              let choice = (content["Choices"] as? [[String: Any]])?.first,
              let provider = choice["Provider"] as? String else {
            return nil
        }
        let options = decodedPlist(content["EncodedOptionValues"]).flatMap { $0["values"] as? [String: Any] } ?? [:]
        let configuration = decodedPlist(choice["Configuration"]) ?? [:]
        let files = (choice["Files"] as? [Any] ?? []).compactMap(fileURL)
        let placement = placement(in: options)
        let wantsDark = appearancePrefersDark(in: options, systemPrefersDark: prefersDark)

        switch provider {
        case "com.apple.wallpaper.choice.sequoia":
            let resources = extensionsDirectory.appendingPathComponent("WallpaperSequoiaExtension.appex/Contents/Resources")
            let name = wantsDark ? "thumbnail dark.heic" : "thumbnail light.heic"
            return image(at: resources.appendingPathComponent(name), prefersDark: wantsDark).map { .image($0, .fill) }
        case "com.apple.wallpaper.choice.sonoma":
            return image(at: desktopPicturesDirectory.appendingPathComponent("Sonoma.heic"), prefersDark: wantsDark)
                .map { .image($0, .fill) }
        case "com.apple.wallpaper.choice.aerials":
            guard let assetID = configuration["assetID"] as? String else {
                return nil
            }
            let thumbnail = storeURL.deletingLastPathComponent()
                .appendingPathComponent("aerials/thumbnails/\(assetID).png")
            return image(at: thumbnail, prefersDark: wantsDark).map { .image($0, .fill) }
        case "default":
            return image(at: URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic"), prefersDark: wantsDark)
                .map { .image($0, .fill) }
        default:
            if let file = files.first {
                return image(at: file, prefersDark: wantsDark).map { .image($0, placement) }
            }
            if provider.contains("color") || provider.contains("gradient"), let color = color(in: options) {
                return color
            }
            return nil
        }
    }

    private static func desktopContent(in root: [String: Any], displayUUID: String?) -> [String: Any]? {
        func content(of entry: Any?) -> [String: Any]? {
            guard let entry = entry as? [String: Any] else {
                return nil
            }
            let wallpaper = entry["Desktop"] as? [String: Any] ?? entry["Linked"] as? [String: Any]
            return wallpaper?["Content"] as? [String: Any]
        }
        if let displayUUID, let displays = root["Displays"] as? [String: Any],
           let match = displays.first(where: { $0.key.caseInsensitiveCompare(displayUUID) == .orderedSame }),
           let found = content(of: match.value) {
            return found
        }
        return content(of: root["AllSpacesAndDisplays"])
    }

    private static func decodedPlist(_ value: Any?) -> [String: Any]? {
        guard let data = value as? Data, !data.isEmpty else {
            return nil
        }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    /// A file entry is a dictionary holding a file URL string, or the string itself.
    private static func fileURL(_ entry: Any) -> URL? {
        let string = (entry as? [String: Any])?["relative"] as? String ?? entry as? String
        guard let string else {
            return nil
        }
        let url = string.hasPrefix("/") ? URL(fileURLWithPath: string) : URL(string: string)
        guard let url, url.isFileURL else {
            return nil
        }
        // A .madesktop file describes a system wallpaper and names its thumbnail.
        if url.pathExtension == "madesktop",
           let data = try? Data(contentsOf: url),
           let description = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let thumbnail = description["thumbnailPath"] as? String {
            return URL(fileURLWithPath: thumbnail)
        }
        return url
    }

    private static func pickerID(_ name: String, in options: [String: Any]) -> String? {
        let picker = (options[name] as? [String: Any])?["picker"] as? [String: Any]
        return (picker?["_0"] as? [String: Any])?["id"] as? String
    }

    private static func placement(in options: [String: Any]) -> Placement {
        switch pickerID("placement", in: options)?.lowercased() {
        case "fittoscreen", "fit", "center", "centered": .fit
        case "stretch", "stretchtofillscreen": .stretch
        default: .fill
        }
    }

    private static func appearancePrefersDark(in options: [String: Any], systemPrefersDark: Bool) -> Bool {
        switch pickerID("appearance", in: options) {
        case "dark": true
        case "light": false
        default: systemPrefersDark
        }
    }

    private static func color(in options: [String: Any]) -> Source? {
        let entry = (options["color"] as? [String: Any])?["color"] as? [String: Any]
        let color = ((entry?["_0"] as? [String: Any])?["color"]) as? [String: Any]
        // The wallpaper settings store the colour in Generic RGB.
        guard let components = color?["components"] as? [Double], components.count >= 3,
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let source = CGColor(
                colorSpace: CGColorSpace(name: "kCGColorSpaceGenericRGB" as CFString) ?? sRGB,
                components: (Array(components.prefix(3)) + [components.count > 3 ? components[3] : 1]).map { CGFloat($0) }
              ),
              let converted = source.converted(to: sRGB, intent: .defaultIntent, options: nil)?.components,
              converted.count >= 3 else {
            return nil
        }
        return .color(red: Double(converted[0]), green: Double(converted[1]), blue: Double(converted[2]))
    }

    // MARK: - Pictures

    /// A downscaled picture; for a light and dark wallpaper, the frame for the appearance.
    static func image(at url: URL, prefersDark: Bool) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let index = frameIndex(in: source, prefersDark: prefersDark)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
    }

    /// Dynamic desktop pictures name their light and dark frames in their metadata: the
    /// `apr` tag directly, the solar and time-of-day tags under `ap`.
    private static func frameIndex(in source: CGImageSource, prefersDark: Bool) -> Int {
        let count = CGImageSourceGetCount(source)
        guard count > 1, let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else {
            return 0
        }
        var appearance: [String: Any]?
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { _, tag in
            guard (CGImageMetadataTagCopyPrefix(tag) as String?) == "apple_desktop",
                  let name = CGImageMetadataTagCopyName(tag) as String?,
                  let encoded = CGImageMetadataTagCopyValue(tag) as? String,
                  let data = Data(base64Encoded: encoded),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                return true
            }
            appearance = name == "apr" ? plist : plist["ap"] as? [String: Any]
            return appearance == nil
        }
        let key = prefersDark ? "d" : "l"
        guard let index = (appearance?[key] as? NSNumber)?.intValue, index >= 0, index < count else {
            return 0
        }
        return index
    }
}
