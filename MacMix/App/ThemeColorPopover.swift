//
//  ThemeColorPopover.swift
//  MacMix
//

import AppKit
import SwiftUI

struct ThemeColorPopover: View {
    private enum Mode: Int, CaseIterable, Identifiable {
        case grid = 0
        case spectrum = 1
        case sliders = 2

        var id: Self { self }

        var title: LocalizedStringResource {
            switch self {
            case .grid: "Grid"
            case .spectrum: "Spectrum"
            case .sliders: "Sliders"
            }
        }
    }

    private static let popoverWidth: CGFloat = 268
    private static let contentHeight: CGFloat = 200
    private static let maxSavedColors = 9

    @State private var mode: Mode = .grid
    @State private var hue: Double
    @State private var saturation: Double
    @State private var brightness: Double
    @State private var savedHexColors: [String]

    init(initialColor: CustomThemeAccentColor) {
        let hsb = initialColor.hsb
        _hue = State(initialValue: hsb.hue)
        _saturation = State(initialValue: hsb.saturation)
        _brightness = State(initialValue: hsb.brightness)
        let stored = UserDefaults.standard.string(forKey: ThemePreference.savedCustomAccentColors) ?? ""
        _savedHexColors = State(
            initialValue: stored
                .split(separator: ",")
                .map(String.init)
                .filter { CustomThemeAccentColor(hex: $0) != nil }
        )
    }

    private var currentCustomColor: CustomThemeAccentColor {
        CustomThemeAccentColor(hue: hue, saturation: saturation, brightness: brightness)
    }

    var body: some View {
        VStack(spacing: 12) {
            header

            NativeThemeModeSegmentedControl(
                labels: Mode.allCases.map { String(localized: $0.title) },
                selectedIndex: Binding(
                    get: { mode.rawValue },
                    set: { newIndex in
                        if let next = Mode(rawValue: newIndex) {
                            unfocusTextFields()
                            mode = next
                        }
                    }
                )
            )
            .frame(maxWidth: .infinity)

            Group {
                switch mode {
                case .grid:
                    ThemeColorGridView(
                        selectedHex: currentCustomColor.hexString,
                        onSelect: { color, isFinal in
                            updateFromRGB(color, isFinal: isFinal)
                        }
                    )
                case .spectrum:
                    ThemeColorSpectrumView(
                        hue: hue,
                        saturation: saturation,
                        brightness: brightness,
                        onHSBChange: { newHue, newSaturation, newBrightness, isFinal in
                            hue = newHue
                            saturation = newSaturation
                            brightness = newBrightness
                            applyColor(currentCustomColor, isFinal: isFinal)
                        }
                    )
                case .sliders:
                    ThemeColorSlidersView(
                        color: currentCustomColor,
                        onRGBChange: { updated, isFinal in
                            updateFromRGB(updated, isFinal: isFinal)
                        },
                        onSliderInteraction: unfocusTextFields
                    )
                }
            }
            .frame(height: Self.contentHeight)

            Divider()

            footer
        }
        .padding(14)
        .frame(width: Self.popoverWidth)
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    unfocusTextFields()
                }
        }
        .onDisappear {
            ThemeCustomColorCommitter.shared.flushPending()
        }
    }

    private var header: some View {
        HStack {
            Button(action: sampleColorFromScreen) {
                Image(systemName: "eyedropper")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(Text("Sample Color"))
            .accessibilityLabel(Text("Sample Color"))

            Spacer()

            Text("Theme Color")
                .font(.headline)

            Spacer()

            Color.clear
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        }
    }

    private var footer: some View {
        let previewColor = currentCustomColor

        return HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(previewColor.color)
                .frame(width: 44, height: 44)
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.primary.opacity(0.14), lineWidth: 1)
                }
                .accessibilityLabel(Text(verbatim: previewColor.hexString))

            SavedColorSwatchesGrid(
                savedHexColors: savedHexColors,
                activeSavedHex: savedHexColors.contains(previewColor.hexString)
                    ? previewColor.hexString
                    : nil,
                maxCount: Self.maxSavedColors,
                onSelect: { savedColor in
                    unfocusTextFields()
                    updateFromRGB(savedColor, isFinal: true)
                },
                onSaveCurrent: saveCurrentColor,
                onRemove: removeSavedColor
            )
            .equatable()
        }
    }

    private func updateFromRGB(_ updated: CustomThemeAccentColor, isFinal: Bool) {
        let hsb = updated.hsb
        // Keep the current hue when dragging into achromatic grays/white/black.
        if hsb.saturation > 0.001 && hsb.brightness > 0.001 {
            hue = hsb.hue
        }
        saturation = hsb.saturation
        brightness = hsb.brightness
        applyColor(updated, isFinal: isFinal)
    }

    private func applyColor(_ color: CustomThemeAccentColor, isFinal: Bool) {
        if isFinal {
            ThemeCustomColorCommitter.shared.commitImmediately(hex: color.hexString)
        } else {
            ThemeCustomColorCommitter.shared.scheduleApply(hex: color.hexString)
        }
    }

    private func unfocusTextFields() {
        if NSApp.keyWindow?.firstResponder is NSTextView {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    private func sampleColorFromScreen() {
        unfocusTextFields()
        NSColorSampler().show { sampled in
            guard let sampled else { return }
            Task { @MainActor in
                guard let custom = CustomThemeAccentColor(nsColor: sampled) else { return }
                updateFromRGB(custom, isFinal: true)
            }
        }
    }

    private func saveCurrentColor() {
        unfocusTextFields()
        let hex = currentCustomColor.hexString
        guard !savedHexColors.contains(hex) else { return }
        var updated = savedHexColors
        if updated.count >= Self.maxSavedColors {
            updated.removeFirst()
        }
        updated.append(hex)
        savedHexColors = updated
        UserDefaults.standard.set(
            updated.joined(separator: ","),
            forKey: ThemePreference.savedCustomAccentColors
        )
    }

    private func removeSavedColor(_ hex: String) {
        let updated = savedHexColors.filter { $0 != hex }
        savedHexColors = updated
        UserDefaults.standard.set(
            updated.joined(separator: ","),
            forKey: ThemePreference.savedCustomAccentColors
        )
    }
}

private struct NativeThemeModeSegmentedControl: NSViewRepresentable {
    let labels: [String]
    @Binding var selectedIndex: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(selectedIndex: $selectedIndex)
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: labels,
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(Coordinator.selectionChanged(_:))
        )
        control.segmentDistribution = .fillEqually
        control.controlSize = .regular
        control.selectedSegmentBezelColor = nil
        if #available(macOS 26.0, *), AppAppearanceFeatures.usesLiquidGlass {
            control.borderShape = .capsule
        }
        if #available(macOS 27.0, *), AppAppearanceFeatures.usesLiquidGlass {
            control.role = .tabs
        }
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.selectedSegment = selectedIndex
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selectedIndex = $selectedIndex
        for (index, label) in labels.enumerated() where index < control.segmentCount {
            if control.label(forSegment: index) != label {
                control.setLabel(label, forSegment: index)
            }
        }
        if control.selectedSegment != selectedIndex {
            control.selectedSegment = selectedIndex
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var selectedIndex: Binding<Int>

        init(selectedIndex: Binding<Int>) {
            self.selectedIndex = selectedIndex
        }

        @objc
        func selectionChanged(_ sender: NSSegmentedControl) {
            if selectedIndex.wrappedValue != sender.selectedSegment {
                selectedIndex.wrappedValue = sender.selectedSegment
            }
        }
    }
}

private struct ColorInputTextField: NSViewRepresentable {
    let text: String
    let width: CGFloat
    let accessibilityLabel: String
    let onCommit: (String) -> String?

    func makeCoordinator() -> Coordinator {
        Coordinator(latestText: text, onCommit: onCommit)
    }

    func makeNSView(context: Context) -> ClickToFocusTextField {
        let field = ClickToFocusTextField(width: width)
        field.bezelStyle = .roundedBezel
        field.controlSize = .regular
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        field.alignment = .center
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.stringValue = text
        field.delegate = context.coordinator
        field.setAccessibilityLabel(accessibilityLabel)
        return field
    }

    func updateNSView(_ field: ClickToFocusTextField, context: Context) {
        context.coordinator.latestText = text
        context.coordinator.onCommit = onCommit
        field.setAccessibilityLabel(accessibilityLabel)
        if field.currentEditor() == nil, field.stringValue != text {
            field.stringValue = text
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var latestText: String
        var onCommit: (String) -> String?
        private var didCancelEditing = false

        init(latestText: String, onCommit: @escaping (String) -> String?) {
            self.latestText = latestText
            self.onCommit = onCommit
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                didCancelEditing = false
                control.window?.makeFirstResponder(nil)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                didCancelEditing = true
                control.stringValue = latestText
                control.window?.makeFirstResponder(nil)
                return true
            }
            return false
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? ClickToFocusTextField else { return }
            field.isUserInitiatingFocus = false
            if didCancelEditing {
                didCancelEditing = false
                field.stringValue = latestText
                return
            }
            if let canonical = onCommit(field.stringValue) {
                latestText = canonical
                field.stringValue = canonical
            } else {
                field.stringValue = latestText
            }
        }
    }
}

private final class ClickToFocusTextField: NSTextField {
    private let preferredWidth: CGFloat
    var isUserInitiatingFocus = false

    init(width: CGFloat) {
        self.preferredWidth = width
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: preferredWidth, height: base.height)
    }

    override var acceptsFirstResponder: Bool {
        isUserInitiatingFocus
    }

    override func mouseDown(with event: NSEvent) {
        isUserInitiatingFocus = true
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        isUserInitiatingFocus = false
        return super.resignFirstResponder()
    }
}

private struct SavedColorSwatchesGrid: View, Equatable {
    let savedHexColors: [String]
    let activeSavedHex: String?
    let maxCount: Int
    let onSelect: (CustomThemeAccentColor) -> Void
    let onSaveCurrent: () -> Void
    let onRemove: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.savedHexColors == rhs.savedHexColors &&
        lhs.activeSavedHex == rhs.activeSavedHex &&
        lhs.maxCount == rhs.maxCount
    }

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(20), spacing: 10), count: 5),
            alignment: .leading,
            spacing: 8
        ) {
            ForEach(savedHexColors, id: \.self) { hex in
                if let savedColor = CustomThemeAccentColor(hex: hex) {
                    Button {
                        onSelect(savedColor)
                    } label: {
                        Circle()
                            .fill(savedColor.color)
                            .frame(width: 20, height: 20)
                            .overlay {
                                Circle()
                                    .strokeBorder(.primary.opacity(0.14), lineWidth: 0.75)
                            }
                            .overlay {
                                if hex == activeSavedHex {
                                    Circle()
                                        .stroke(savedColor.color, lineWidth: 2)
                                        .padding(-2.5)
                                }
                            }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: hex))
                    .contextMenu {
                        Button(role: .destructive) {
                            onRemove(hex)
                        } label: {
                            Text("Remove Color")
                        }
                    }
                }
            }

            if savedHexColors.count < maxCount {
                Button(action: onSaveCurrent) {
                    Circle()
                        .fill(.primary.opacity(0.08))
                        .frame(width: 20, height: 20)
                        .overlay {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(Text("Save Color"))
                .accessibilityLabel(Text("Save Color"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ThemeColorGridView: View {
    private static let columns = 12
    private static let rows = 10

    private static let palette: [[CustomThemeAccentColor]] = {
        let grayscale = (0..<columns).map { column in
            let level = 1.0 - Double(column) / Double(columns - 1)
            return CustomThemeAccentColor(red: level, green: level, blue: level)
        }

        // Apple-style 12-column hue progression: cyan-blue through purple, red, orange, yellow, green.
        let columnHues: [Double] = [
            0.54, 0.59, 0.66, 0.74, 0.83, 0.94,
            0.02, 0.08, 0.12, 0.16, 0.22, 0.34,
        ]
        let rowProfiles: [(saturation: Double, brightness: Double)] = [
            (1.00, 0.32),
            (1.00, 0.48),
            (1.00, 0.64),
            (1.00, 0.82),
            (1.00, 0.96),
            (0.82, 1.00),
            (0.62, 1.00),
            (0.42, 1.00),
            (0.22, 1.00),
        ]

        let chromaticRows = rowProfiles.map { profile in
            columnHues.map { hue in
                CustomThemeAccentColor(
                    hue: hue,
                    saturation: profile.saturation,
                    brightness: profile.brightness
                )
            }
        }
        return [grayscale] + chromaticRows
    }()

    let selectedHex: String
    let onSelect: (CustomThemeAccentColor, Bool) -> Void

    var body: some View {
        GeometryReader { geometry in
            let cellWidth = geometry.size.width / CGFloat(Self.columns)
            let cellHeight = geometry.size.height / CGFloat(Self.rows)

            ZStack(alignment: .topLeading) {
                ThemeColorGridBackdrop(palette: Self.palette)
                    .equatable()

                if let match = matchingCellIndex() {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .stroke(.white, lineWidth: 2.5)
                        .shadow(color: .black.opacity(0.45), radius: 1.5, y: 0.5)
                        .frame(width: cellWidth + 2, height: cellHeight + 2)
                        .offset(
                            x: CGFloat(match.column) * cellWidth - 1,
                            y: CGFloat(match.row) * cellHeight - 1
                        )
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        selectColor(at: value.location, in: geometry.size, isFinal: false)
                    }
                    .onEnded { value in
                        selectColor(at: value.location, in: geometry.size, isFinal: true)
                    }
            )
        }
    }

    private func selectColor(at location: CGPoint, in size: CGSize, isFinal: Bool) {
        guard size.width > 0, size.height > 0 else { return }
        let column = min(max(Int(location.x / (size.width / CGFloat(Self.columns))), 0), Self.columns - 1)
        let row = min(max(Int(location.y / (size.height / CGFloat(Self.rows))), 0), Self.rows - 1)
        onSelect(Self.palette[row][column], isFinal)
    }

    private func matchingCellIndex() -> (row: Int, column: Int)? {
        for row in 0..<Self.rows {
            for column in 0..<Self.columns {
                if Self.palette[row][column].hexString == selectedHex {
                    return (row, column)
                }
            }
        }
        return nil
    }
}

private struct ThemeColorGridBackdrop: View, Equatable {
    let palette: [[CustomThemeAccentColor]]

    static func == (lhs: Self, rhs: Self) -> Bool { true }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(palette.indices, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(palette[row].indices, id: \.self) { column in
                        Rectangle()
                            .fill(palette[row][column].color)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .drawingGroup()
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.primary.opacity(0.14), lineWidth: 1)
        }
    }
}

private struct ThemeColorSpectrumView: View {
    let hue: Double
    let saturation: Double
    let brightness: Double
    let onHSBChange: (Double, Double, Double, Bool) -> Void

    private var pureHueColor: Color {
        CustomThemeAccentColor(hue: hue, saturation: 1, brightness: 1).color
    }

    private var currentColor: Color {
        CustomThemeAccentColor(hue: hue, saturation: saturation, brightness: brightness).color
    }

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { geometry in
                let width = max(geometry.size.width, 1)
                let height = max(geometry.size.height, 1)

                ZStack {
                    SpectrumPadBackground(hue: hue)
                        .equatable()

                    ColorPickerThumb(fill: currentColor)
                        .position(
                            x: min(max(saturation, 0), 1) * width,
                            y: (1 - min(max(brightness, 0), 1)) * height
                        )
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let newSaturation = min(max(value.location.x / width, 0), 1)
                            let newBrightness = 1 - min(max(value.location.y / height, 0), 1)
                            onHSBChange(hue, newSaturation, newBrightness, false)
                        }
                        .onEnded { value in
                            let newSaturation = min(max(value.location.x / width, 0), 1)
                            let newBrightness = 1 - min(max(value.location.y / height, 0), 1)
                            onHSBChange(hue, newSaturation, newBrightness, true)
                        }
                )
            }

            GeometryReader { geometry in
                let thumbRadius: CGFloat = 9
                let usableWidth = max(geometry.size.width - thumbRadius * 2, 1)

                ZStack(alignment: .leading) {
                    HueBarTrack()
                        .equatable()

                    ColorPickerThumb(fill: pureHueColor)
                        .position(
                            x: thumbRadius + min(max(hue, 0), 1) * usableWidth,
                            y: geometry.size.height / 2
                        )
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let newHue = min(max((value.location.x - thumbRadius) / usableWidth, 0), 1)
                            onHSBChange(newHue, saturation, brightness, false)
                        }
                        .onEnded { value in
                            let newHue = min(max((value.location.x - thumbRadius) / usableWidth, 0), 1)
                            onHSBChange(newHue, saturation, brightness, true)
                        }
                )
            }
            .frame(height: 22)
        }
    }
}

private struct SpectrumPadBackground: View, Equatable {
    let hue: Double

    var body: some View {
        let pureHue = CustomThemeAccentColor(hue: hue, saturation: 1, brightness: 1).color
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(pureHue)
            .overlay {
                LinearGradient(
                    colors: [.white, .white.opacity(0)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .overlay {
                LinearGradient(
                    colors: [.black.opacity(0), .black],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .drawingGroup()
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.primary.opacity(0.14), lineWidth: 1)
            }
    }
}

private struct HueBarTrack: View, Equatable {
    private static let hueGradient = LinearGradient(
        colors: [
            Color(hue: 0.0 / 6.0, saturation: 1, brightness: 1),
            Color(hue: 1.0 / 6.0, saturation: 1, brightness: 1),
            Color(hue: 2.0 / 6.0, saturation: 1, brightness: 1),
            Color(hue: 3.0 / 6.0, saturation: 1, brightness: 1),
            Color(hue: 4.0 / 6.0, saturation: 1, brightness: 1),
            Color(hue: 5.0 / 6.0, saturation: 1, brightness: 1),
            Color(hue: 1.0, saturation: 1, brightness: 1),
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    var body: some View {
        Capsule(style: .continuous)
            .fill(Self.hueGradient)
            .frame(height: 14)
            .drawingGroup()
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(.primary.opacity(0.14), lineWidth: 0.75)
            }
    }
}

private struct ThemeColorSlidersView: View {
    let color: CustomThemeAccentColor
    let onRGBChange: (CustomThemeAccentColor, Bool) -> Void
    let onSliderInteraction: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            RGBChannelSliderRow(
                title: "Red",
                value: color.red,
                startColor: Color(.sRGB, red: 0, green: color.green, blue: color.blue),
                endColor: Color(.sRGB, red: 1, green: color.green, blue: color.blue),
                thumbColor: color.color,
                onSliderInteraction: onSliderInteraction
            ) { newRed, isFinal in
                onRGBChange(
                    CustomThemeAccentColor(red: newRed, green: color.green, blue: color.blue),
                    isFinal
                )
            }

            RGBChannelSliderRow(
                title: "Green",
                value: color.green,
                startColor: Color(.sRGB, red: color.red, green: 0, blue: color.blue),
                endColor: Color(.sRGB, red: color.red, green: 1, blue: color.blue),
                thumbColor: color.color,
                onSliderInteraction: onSliderInteraction
            ) { newGreen, isFinal in
                onRGBChange(
                    CustomThemeAccentColor(red: color.red, green: newGreen, blue: color.blue),
                    isFinal
                )
            }

            RGBChannelSliderRow(
                title: "Blue",
                value: color.blue,
                startColor: Color(.sRGB, red: color.red, green: color.green, blue: 0),
                endColor: Color(.sRGB, red: color.red, green: color.green, blue: 1),
                thumbColor: color.color,
                onSliderInteraction: onSliderInteraction
            ) { newBlue, isFinal in
                onRGBChange(
                    CustomThemeAccentColor(red: color.red, green: color.green, blue: newBlue),
                    isFinal
                )
            }

            Spacer(minLength: 0)

            HStack {
                Text(verbatim: "Hex")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Spacer()

                ColorInputTextField(
                    text: color.hexString,
                    width: 82,
                    accessibilityLabel: "Hex"
                ) { submitted in
                    guard let parsed = CustomThemeAccentColor(hex: submitted) else {
                        return nil
                    }
                    onRGBChange(parsed, true)
                    return parsed.hexString
                }
                .fixedSize()
            }
        }
        .padding(.vertical, 2)
    }
}

private struct RGBChannelSliderRow: View {
    let title: LocalizedStringResource
    let value: Double
    let startColor: Color
    let endColor: Color
    let thumbColor: Color
    let onSliderInteraction: () -> Void
    let onChange: (Double, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                GeometryReader { geometry in
                    let thumbRadius: CGFloat = 9
                    let usableWidth = max(geometry.size.width - thumbRadius * 2, 1)

                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [startColor, endColor],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(height: 14)
                            .overlay {
                                Capsule(style: .continuous)
                                    .strokeBorder(.primary.opacity(0.14), lineWidth: 0.75)
                            }

                        ColorPickerThumb(fill: thumbColor)
                            .position(
                                x: thumbRadius + min(max(value, 0), 1) * usableWidth,
                                y: geometry.size.height / 2
                            )
                            .allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                onSliderInteraction()
                                let updated = min(max((drag.location.x - thumbRadius) / usableWidth, 0), 1)
                                onChange(updated, false)
                            }
                            .onEnded { drag in
                                let updated = min(max((drag.location.x - thumbRadius) / usableWidth, 0), 1)
                                onChange(updated, true)
                            }
                    )
                }
                .frame(height: 22)

                ColorInputTextField(
                    text: "\(Int((value * 255).rounded()))",
                    width: 48,
                    accessibilityLabel: String(localized: title)
                ) { submitted in
                    guard let channel = Int(submitted.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                        return nil
                    }
                    let clamped = min(max(channel, 0), 255)
                    onChange(Double(clamped) / 255.0, true)
                    return "\(clamped)"
                }
                .fixedSize()
            }
        }
    }
}

private struct ColorPickerThumb: View {
    let fill: Color

    var body: some View {
        Circle()
            .fill(fill)
            .frame(width: 18, height: 18)
            .overlay {
                Circle()
                    .strokeBorder(.white, lineWidth: 2.5)
            }
            .shadow(color: .black.opacity(0.32), radius: 2, y: 1)
    }
}
