import AppKit
import SwiftUI

/// A picture of a temporary panel mode: MacMix's panel under its menu bar item, over
/// the top-right corner of the macOS 27 wallpaper. Each mode has a light and a dark
/// picture in the asset catalog, drawn ahead of time, so every system shows the same
/// pictures and nothing is decoded or blurred at run time.
struct SystemVolumePanelModePreview: View {
    let mode: SystemVolumePanelMode

    private static let size = CGSize(width: 84, height: 112)
    private static let cornerRadius: CGFloat = 8

    var body: some View {
        Image(decorative: imageName)
            .resizable()
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
            }
            // A soft shadow under the picture, like the Appearance previews.
            .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
            .accessibilityHidden(true)
    }

    private var imageName: String {
        switch mode {
        case .systemVolume: "PanelModePreviewSystemVolume"
        case .outputPanel: "PanelModePreviewOutputPanel"
        case .fullPanel: "PanelModePreviewFullPanel"
        }
    }
}
