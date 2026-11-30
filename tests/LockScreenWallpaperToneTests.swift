import CoreGraphics
import Foundation
import ImageIO

@main
struct LockScreenWallpaperToneTests {
    static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// An image with `left` filling the leftmost `fraction` of the width and `right` the rest.
    static func split(_ left: Int, _ right: Int, fraction: Double, width: Int = 200, height: Int = 40) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        func fill(_ grey: Int, _ rect: CGRect) {
            let value = CGFloat(grey) / 255
            context.setFillColor(CGColor(colorSpace: sRGB, components: [value, value, value, 1])!)
            context.fill(rect)
        }
        fill(right, CGRect(x: 0, y: 0, width: width, height: height))
        fill(left, CGRect(x: 0, y: 0, width: Double(width) * fraction, height: Double(height)))
        return context.makeImage()!
    }

    static func checkerboard(cell: Int = 4) -> CGImage {
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(colorSpace: sRGB, components: [0, 0, 0, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        context.setFillColor(CGColor(colorSpace: sRGB, components: [1, 1, 1, 1])!)
        for y in stride(from: 0, to: 64, by: cell) {
            for x in stride(from: (y / cell) % 2 == 0 ? 0 : cell, to: 64, by: cell * 2) {
                context.fill(CGRect(x: x, y: y, width: cell, height: cell))
            }
        }
        return context.makeImage()!
    }

    static func tone(of image: CGImage) -> LockScreenWallpaperTone.Tone? {
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return LockScreenWallpaperTone.averageColor(of: image, in: rect).map(LockScreenWallpaperTone.tone(ofAverage:))
    }

    static func main() throws {
        typealias Tone = LockScreenWallpaperTone.Tone

        // Greys either side of the threshold measured on macOS 27.3.
        func grey(_ value: Int) -> Tone {
            let channel = Double(value) / 255
            return LockScreenWallpaperTone.tone(ofAverage: (channel, channel, channel))
        }
        expect(grey(160) == .dark, "grey 160 is dark")
        expect(grey(161) == .light, "grey 161 is light")
        expect(grey(0) == .dark && grey(255) == .light, "black and white")
        // Colours the host's menu bar was checked against.
        expect(LockScreenWallpaperTone.tone(ofAverage: (0, 180.0 / 255, 0)) == .dark, "green 180 is dark")
        expect(LockScreenWallpaperTone.tone(ofAverage: (0, 190.0 / 255, 0)) == .light, "green 190 is light")
        expect(LockScreenWallpaperTone.tone(ofAverage: (1, 115.0 / 255, 115.0 / 255)) == .dark, "pink 115 is dark")
        expect(LockScreenWallpaperTone.tone(ofAverage: (1, 130.0 / 255, 130.0 / 255)) == .light, "pink 130 is light")
        expect(LockScreenWallpaperTone.tone(ofAverage: (1, 128.0 / 255, 0)) == .light, "orange is light")

        // Patterns are averaged gamma encoded, as the menu bar averages them.
        expect(tone(of: split(255, 0, fraction: 0.5)) == .dark, "half white is dark")
        expect(tone(of: split(255, 0, fraction: 0.62)) == .dark, "62% white is dark")
        expect(tone(of: split(255, 0, fraction: 0.64)) == .light, "64% white is light")
        expect(tone(of: split(200, 100, fraction: 0.5)) == .dark, "200/100 halves are dark")
        expect(tone(of: split(225, 115, fraction: 0.5)) == .light, "225/115 halves are light")
        expect(tone(of: checkerboard()) == .dark, "checkerboard is dark")
        // Only the region counts.
        let halves = split(255, 0, fraction: 0.5)
        let white = LockScreenWallpaperTone.averageColor(of: halves, in: CGRect(x: 0, y: 0, width: 80, height: 40))
        expect(white.map(LockScreenWallpaperTone.tone(ofAverage:)) == .light, "the white half alone is light")
        expect(LockScreenWallpaperTone.averageColor(of: halves, in: CGRect(x: 500, y: 0, width: 10, height: 10)) == nil,
               "a region outside the picture has no colour")

        // Placement.
        let screen = CGSize(width: 1000, height: 500)
        let region = CGRect(x: 400, y: 100, width: 200, height: 100)
        let fill = LockScreenWallpaperTone.imageRect(for: region, screenSize: screen,
                                                      imageSize: CGSize(width: 100, height: 100), placement: .fill)
        // Scale 10, the 1000 pt square overflows 250 pt above and below.
        expect(fill == CGRect(x: 40, y: 35, width: 20, height: 10), "fill maps \(fill)")
        let fit = LockScreenWallpaperTone.imageRect(for: region, screenSize: screen,
                                                     imageSize: CGSize(width: 100, height: 100), placement: .fit)
        // Scale 5, the 500 pt square starts 250 pt in.
        expect(fit == CGRect(x: 30, y: 20, width: 40, height: 20), "fit maps \(fit)")
        let stretch = LockScreenWallpaperTone.imageRect(for: region, screenSize: screen,
                                                         imageSize: CGSize(width: 100, height: 100), placement: .stretch)
        expect(stretch == CGRect(x: 40, y: 20, width: 20, height: 20), "stretch maps \(stretch)")

        // The store's index.
        func options(_ values: [String: Any]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: ["values": values], format: .binary, options: 0)
        }
        let colorOptions = try options([
            "color": ["color": ["_0": ["color": ["components": [1.0, 1.0, 1.0, 1.0]]]]],
        ])
        let colorIndex: [String: Any] = [
            "AllSpacesAndDisplays": ["Desktop": ["Content": [
                "Choices": [["Provider": "com.apple.wallpaper.choice.color", "Files": [], "Configuration": Data()]],
                "EncodedOptionValues": colorOptions,
            ]]],
        ]
        if case let .color(red, green, blue)? = LockScreenWallpaperTone.source(index: colorIndex, displayUUID: nil, prefersDark: false) {
            expect(LockScreenWallpaperTone.tone(ofAverage: (red, green, blue)) == .light, "white colour wallpaper is light")
        } else {
            expect(false, "colour wallpaper is read")
        }

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tone-test-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let destination = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, split(0, 255, fraction: 0.5, width: 400, height: 200), nil)
        CGImageDestinationFinalize(destination)
        let imageChoice: [String: Any] = ["Content": [
            "Choices": [["Provider": "com.apple.wallpaper.choice.image",
                         "Files": [["relative": file.absoluteString]], "Configuration": Data()]],
            "EncodedOptionValues": try options(["placement": ["picker": ["_0": ["id": "Stretch"]]]]),
        ]]
        let imageIndex: [String: Any] = [
            "AllSpacesAndDisplays": ["Desktop": ["Content": ["Choices": []]]],
            "Displays": ["ABCD-1234": ["Desktop": imageChoice]],
        ]
        if case let .image(image, placement)? = LockScreenWallpaperTone.source(index: imageIndex, displayUUID: "abcd-1234", prefersDark: false) {
            expect(placement == .stretch, "placement is read")
            let left = LockScreenWallpaperTone.imageRect(for: CGRect(x: 0, y: 0, width: 100, height: 100), screenSize: CGSize(width: 400, height: 200),
                                                          imageSize: CGSize(width: image.width, height: image.height), placement: placement)
            let right = LockScreenWallpaperTone.imageRect(for: CGRect(x: 300, y: 0, width: 100, height: 100), screenSize: CGSize(width: 400, height: 200),
                                                           imageSize: CGSize(width: image.width, height: image.height), placement: placement)
            expect(LockScreenWallpaperTone.averageColor(of: image, in: left).map(LockScreenWallpaperTone.tone(ofAverage:)) == .dark, "black side is dark")
            expect(LockScreenWallpaperTone.averageColor(of: image, in: right).map(LockScreenWallpaperTone.tone(ofAverage:)) == .light, "white side is light")
        } else {
            expect(false, "the display's own image wallpaper is read")
        }
        expect(LockScreenWallpaperTone.source(index: [:], displayUUID: nil, prefersDark: false) == nil, "an empty index has no source")

        if failures > 0 {
            print("\(failures) lock screen wallpaper tone test(s) failed")
            exit(1)
        }
        print("Lock screen wallpaper tone tests passed")
    }
}
