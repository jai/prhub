import PRKitCore
import PRKitDesign
import SwiftUI

/// Which line-number columns the diff's left gutter shows, kept on the device.
/// - `compact`: one tight column showing the new line number (or the old one on a deletion). Default on iOS.
/// - `both`: old and new line-number columns side by side. Default on macOS.
/// - `off`: no line numbers, giving the full row width to code.
public enum DiffLineNumbers: String, CaseIterable, Identifiable, Sendable {
    case compact
    case both
    case off

    public static let storageKey = "prkit.diffLineNumbers"

    public static var standard: DiffLineNumbers {
        #if os(iOS)
            .compact
        #else
            .both
        #endif
    }

    public var id: Self {
        self
    }

    public var name: String {
        switch self {
        case .compact: "Compact"
        case .both: "Both"
        case .off: "Off"
        }
    }
}

public extension AppStorage where Value == DiffLineNumbers {
    /// The device's diff line-number gutter mode, `.standard` until someone picks another.
    init(diffLineNumbersIn store: UserDefaults? = nil) {
        self.init(wrappedValue: .standard, DiffLineNumbers.storageKey, store: store)
    }
}

/// Quick font-size presets offered in the diff display popover, mapped onto `DiffFont.size`.
public enum DiffFontPreset: String, CaseIterable, Identifiable, Sendable {
    case compact
    case standard
    case large

    public var id: Self {
        self
    }

    public var name: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Default"
        case .large: "Large"
        }
    }

    public var size: CGFloat {
        switch self {
        case .compact: 10
        case .standard: DesignTokens.codeFontSize
        case .large: 15
        }
    }
}

/// The diff toolbar's `Aa` button: opens a compact popover for line wrapping, line numbers, and font size, synced live
/// with the open diff and Settings.
struct DiffDisplayButton: View {
    @Bindable var session: PRSession
    @State private var isShowing = false

    var body: some View {
        Button {
            isShowing.toggle()
        } label: {
            Label("Display options", systemImage: AppIcon.diffDisplay.symbol)
        }
        .accessibilityIdentifier("diff-display-menu")
        .popover(isPresented: $isShowing, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            DiffDisplayPopover(session: session)
                .frame(width: PanelStyle.diffDisplayPopoverWidth)
                .presentationCompactAdaptation(.popover)
        }
    }
}

private struct DiffDisplayPopover: View {
    @Bindable var session: PRSession
    @AppStorage(diffFontIn: nil) private var diffFont
    @AppStorage(diffLineNumbersIn: nil) private var diffLineNumbers

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            wrappingSection
            lineNumbersSection
            fontSizeSection
        }
        .padding(PRStyle.inset)
        .prKitMacTextScaled()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-display-popover")
    }

    private var wrappingSection: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text("Line wrapping")
                .font(.appCaption.weight(.semibold))
                .foregroundStyle(Color.inkQuiet)
            Picker("Line wrapping", selection: wrapsBinding) {
                Text("Wrap").tag(true)
                Text("Scroll").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("diff-display-wrapping")
        }
    }

    private var lineNumbersSection: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text("Line numbers")
                .font(.appCaption.weight(.semibold))
                .foregroundStyle(Color.inkQuiet)
            Picker("Line numbers", selection: lineNumbersBinding) {
                ForEach(DiffLineNumbers.allCases) { mode in
                    Text(mode.name).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("diff-display-line-numbers")
        }
    }

    private var fontSizeSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.sm) {
                Text("Font size")
                    .font(.appCaption.weight(.semibold))
                    .foregroundStyle(Color.inkQuiet)
                Spacer(minLength: 0)
                Text("\(Int(diffFont.size)) pt")
                    .font(.appFootnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.ink)
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("diff-display-size-value")
                sizeButton("Smaller", icon: .smaller, step: -1, id: "diff-display-size-smaller")
                sizeButton("Bigger", icon: .bigger, step: 1, id: "diff-display-size-bigger")
            }
            HStack(spacing: Space.xs) {
                ForEach(DiffFontPreset.allCases) { preset in
                    presetButton(preset)
                }
            }
        }
    }

    private func sizeButton(_ label: String, icon: AppIcon, step: CGFloat, id: String) -> some View {
        let next = diffFont.size + step
        return Button(label, systemImage: icon.symbol) {
            withAnimation(AppMotion.swap) { diffFont = diffFont.with(size: next) }
        }
        .buttonStyle(PRButtonStyle(.secondary, iconOnly: true))
        .disabled(!DiffFont.sizes.contains(next))
        .accessibilityIdentifier(id)
    }

    private func presetButton(_ preset: DiffFontPreset) -> some View {
        let isSelected = diffFont.size == preset.size
        return Button(preset.name) {
            withAnimation(AppMotion.swap) { diffFont = diffFont.with(size: preset.size) }
        }
        .buttonStyle(PRButtonStyle(isSelected ? .primary : .secondary))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("diff-display-size-\(preset.rawValue)")
    }

    private var wrapsBinding: Binding<Bool> {
        Binding(
            get: { session.longLines.wraps },
            set: { wraps in
                guard session.longLines.wraps != wraps else {
                    return
                }
                session.setWrapsLongLines(wraps)
            }
        )
    }

    private var lineNumbersBinding: Binding<DiffLineNumbers> {
        Binding(
            get: { diffLineNumbers },
            set: { mode in withAnimation(AppMotion.swap) { diffLineNumbers = mode } }
        )
    }
}
