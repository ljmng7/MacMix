import AppKit
import DeveloperToolsSupport
import SwiftUI

struct AboutCredits: View {
    var body: some View {
        Section {
            ContributorAvatars()
        } header: {
            Text("Contributors")
        }

        Section {
            credit("Henrik", "https://x.com/henrikruscon", .creditHenrik,
                   LinkedCreditText(text: AttributedString(localized: "About.Thanks.Henrik")))
            credit("Oskar Groth", "https://x.com/oskargroth", .creditOskar,
                   LinkedCreditText(text: AttributedString(localized: "About.Thanks.Oskar")))
            credit("Rex by Superlogical", "https://www.superlogical.com/rex", .creditRex, appIcon: true,
                   Text("About.Thanks.Rex"))
            credit("Spotify", "https://open.spotify.com", .creditSpotify, appIcon: true,
                   Text("About.Thanks.Spotify"))
        } header: {
            Text("Special Thanks")
        }
    }

    private func credit<Detail: View>(_ name: String, _ url: String, _ image: ImageResource, appIcon: Bool = false, _ detail: Detail) -> some View {
        let destination = URL(string: url)!
        return HStack(alignment: .top, spacing: 10) {
            Link(destination: destination) {
                Image(image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: appIcon ? 7 : 15, style: .continuous))
            }
            .creditLinkPointer()
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Link(destination: destination) {
                    HStack {
                        Text(verbatim: name).fontWeight(.medium)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right")
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .creditLinkPointer()
                detail
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .tint(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.plain)
    }
}

private struct ContributorAvatars: View {
    private static let profiles: [(name: String, image: ImageResource)] = [
        ("chunye-shanhui", .creditChunyeShanhui),
        ("GruBianca", .creditGruBianca),
        ("Dashice", .creditDashice),
        ("Zuuux", .creditZuuux),
        ("augenstern0323", .creditAugenstern0323),
        ("Kectai", .creditKectai)
    ]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Self.profiles, id: \.name) { profile in
                Link(destination: URL(string: "https://github.com/\(profile.name)")!) {
                    Image(profile.image)
                        .resizable()
                        .frame(width: 30, height: 30)
                        .clipShape(Circle())
                        .overlay { Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 1) }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .creditLinkPointer()
                .help(Text(verbatim: profile.name))
                .accessibilityLabel(Text(verbatim: profile.name))
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension View {
    @ViewBuilder
    func creditLinkPointer() -> some View {
        if #available(macOS 15, *) {
            self.pointerStyle(.link)
        } else {
            self.onHover { inside in
                (inside ? NSCursor.pointingHand : NSCursor.arrow).set()
            }
        }
    }
}

private struct LinkedCreditText: NSViewRepresentable {
    let text: AttributedString

    final class CreditTextView: NSTextView {
        // Register each line fragment separately so wrapped links exclude surrounding prose.
        override func resetCursorRects() {
            guard let storage = textStorage, let layout = layoutManager,
                  let container = textContainer else { return }
            let origin = textContainerOrigin
            let clip = visibleRect
            storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { link, range, _ in
                guard link != nil else { return }
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                layout.enumerateEnclosingRects(forGlyphRange: glyphs,
                                               withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                               in: container) { rect, _ in
                    let visible = rect.offsetBy(dx: origin.x, dy: origin.y).intersection(clip)
                    if !visible.isEmpty { self.addCursorRect(visible, cursor: .pointingHand) }
                }
            }
        }
    }

    func makeNSView(context: Context) -> CreditTextView {
        let view = CreditTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.linkTextAttributes = [
            .foregroundColor: NSColor.labelColor,
            .cursor: NSCursor.pointingHand
        ]
        return view
    }

    func updateNSView(_ view: CreditTextView, context: Context) {
        let value = NSMutableAttributedString(attributedString: NSAttributedString(text))
        value.addAttributes([
            .font: NSFont.preferredFont(forTextStyle: .callout),
            .foregroundColor: NSColor.secondaryLabelColor,
            .cursor: NSCursor.arrow
        ], range: NSRange(location: 0, length: value.length))
        view.textStorage?.setAttributedString(value)
        view.window?.invalidateCursorRects(for: view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CreditTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite,
              let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }
}
