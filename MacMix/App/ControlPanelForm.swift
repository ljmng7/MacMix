import SwiftUI

/// Measurements of the grouped `Form` on macOS 27, which the drawn form matches.
enum ControlPanelFormMetrics {
    /// Space between the page edges and the cards.
    static let pageInset: CGFloat = 20
    static let cornerRadius: CGFloat = 12
    /// Inset of row content, headers, footers and separators from the card edges.
    static let contentInset: CGFloat = 10
    static let rowVerticalPadding: CGFloat = 10
    /// A one-line row is 36.5 points tall, half a point more than its text or
    /// switch plus padding.
    static let rowMinimumContentHeight: CGFloat = 16.5
    static let headerSpacing: CGFloat = 10
    static let footerSpacing: CGFloat = 10
    /// Space between one section's last element and the next section's first.
    static let sectionSpacing: CGFloat = 30
    /// Space between a row's title and the subtitle under it.
    static let subtitleSpacing: CGFloat = 2
    /// A grouped form draws its switches at the mini size.
    static let switchControlSize: ControlSize = .mini
}

/// A scrolling page of grouped sections, drawn instead of a grouped `Form` so the
/// cards can take the page's own colors.
struct ControlPanelForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ControlPanelFormMetrics.sectionSpacing) {
                content
            }
            .padding(ControlPanelFormMetrics.pageInset)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

/// A section of a `ControlPanelForm`: an optional header, its rows on a card with
/// separators between them, and an optional footer. A section without rows draws
/// no card.
struct ControlPanelSection<Content: View, Header: View, Footer: View>: View {
    private let content: Content
    private let header: Header
    private let footer: Footer

    init(
        @ViewBuilder content: () -> Content,
        @ViewBuilder header: () -> Header,
        @ViewBuilder footer: () -> Footer
    ) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if Header.self != EmptyView.self {
                VStack(alignment: .leading, spacing: 4) { header }
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ControlPanelFormMetrics.contentInset)
                    .padding(.bottom, ControlPanelFormMetrics.headerSpacing)
            }

            // Row children keep the environment of where they are written, so the
            // row styles are set around the rows rather than on each child.
            _VariadicView.Tree(ControlPanelSectionRows()) {
                content
            }
            .toggleStyle(ControlPanelFormToggleStyle())
            .labeledContentStyle(ControlPanelFormLabeledContentStyle())

            if Footer.self != EmptyView.self {
                VStack(alignment: .leading, spacing: 4) { footer }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ControlPanelFormMetrics.contentInset)
                    .padding(.top, ControlPanelFormMetrics.footerSpacing)
            }
        }
    }
}

extension ControlPanelSection where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension ControlPanelSection where Header == Text, Footer == EmptyView {
    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(title) }, footer: { EmptyView() })
    }
}

extension ControlPanelSection where Footer == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        self.init(content: content, header: header, footer: { EmptyView() })
    }
}

extension ControlPanelSection where Header == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(content: content, header: { EmptyView() }, footer: footer)
    }
}

/// Lays out a section's rows on its card, with a separator between each pair.
private struct ControlPanelSectionRows: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        if !children.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                    child.modifier(ControlPanelFormRow())
                    if index + 1 < children.count,
                       !children[index + 1][ControlPanelFormRowHidesSeparatorAbove.self] {
                        Divider()
                            .padding(.horizontal, ControlPanelFormMetrics.contentInset)
                    }
                }
            }
            .background(
                ControlPanelColors.secondaryGroupedBackground,
                in: RoundedRectangle(cornerRadius: ControlPanelFormMetrics.cornerRadius, style: .continuous)
            )
        }
    }
}

/// Pads a row to the card's content inset.
private struct ControlPanelFormRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(
                maxWidth: .infinity,
                minHeight: ControlPanelFormMetrics.rowMinimumContentHeight,
                alignment: .leading
            )
            .padding(.horizontal, ControlPanelFormMetrics.contentInset)
            .padding(.vertical, ControlPanelFormMetrics.rowVerticalPadding)
    }
}

/// A form row's toggle: its label, then a switch at the trailing edge.
struct ControlPanelFormToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            ControlPanelFormLabel { configuration.label }
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(ControlPanelFormMetrics.switchControlSize)
        }
    }
}

/// A form row's labeled content: the label, then the content at the trailing edge
/// in the secondary color.
struct ControlPanelFormLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            ControlPanelFormLabel { configuration.label }
            Spacer(minLength: 0)
            configuration.content
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Stacks a row label's views: the first is the title, any after it are subtitles
/// in a smaller, secondary style.
private struct ControlPanelFormLabel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        _VariadicView.Tree(ControlPanelFormLabelStack()) {
            content
        }
    }
}

private struct ControlPanelFormLabelStack: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        VStack(alignment: .leading, spacing: ControlPanelFormMetrics.subtitleSpacing) {
            ForEach(children) { child in
                if child.id == children.first?.id {
                    child
                } else {
                    child
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Whether the row continues the one above it, without a separator between them.
private struct ControlPanelFormRowHidesSeparatorAbove: _ViewTraitKey {
    static let defaultValue = false
}

extension View {
    /// Joins a `ControlPanelForm` row to the row above it, as content that the
    /// toggle above reveals, without a separator between them.
    func controlPanelFormContinuesRowAbove() -> some View {
        _trait(ControlPanelFormRowHidesSeparatorAbove.self, true)
    }
}

extension ToggleStyle where Self == ControlPanelFormToggleStyle {
    /// The toggle layout of a `ControlPanelForm` row.
    static var controlPanelFormRow: ControlPanelFormToggleStyle { ControlPanelFormToggleStyle() }
}
