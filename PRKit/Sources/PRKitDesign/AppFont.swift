import SwiftUI
#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

/// The app's text styles, from DESIGN.md's `typography` (DesignTokens): one family, and a size and weight per style.
/// On iPhone each follows Settings → Display & Brightness → Text Size, and with the system font at Apple's sizes it is
/// exactly the system's Dynamic Type style. The Mac has no text size an app can follow — its Accessibility → Text Size
/// reaches Apple's own apps only — so there each style is its Mac size (`x-mac-typography`, `DesignTokens.macStyles`)
/// times `MacTextSize.scale`, which View → Make Text Bigger and Make Text Smaller change.
public extension Font {
    static var appLargeTitle: Font {
        app(.largeTitle)
    }

    static var appTitle2: Font {
        app(.title2)
    }

    static var appTitle3: Font {
        app(.title3)
    }

    static var appHeadline: Font {
        app(.headline)
    }

    static var appSubheadline: Font {
        app(.subheadline)
    }

    static var appBody: Font {
        app(.body)
    }

    static var appCallout: Font {
        app(.callout)
    }

    static var appFootnote: Font {
        app(.footnote)
    }

    static var appCaption: Font {
        app(.caption)
    }

    static var appCaption2: Font {
        app(.caption2)
    }

    static func app(_ style: TextStyle, design: Design? = nil, weight: Weight? = nil) -> Font {
        #if os(macOS)
            app(style, design: design, weight: weight, macScale: MacTextSize.scale)
        #else
            let family = design == .monospaced ? DesignTokens.codeFontFamily : DesignTokens.fontFamily
            let token = DesignTokens.styles[style] ?? DesignTokens.Style(size: 17, weight: .regular)
            if let family {
                return .custom(family, size: token.size, relativeTo: style).weight(weight ?? token.weight)
            }
            if token.size == appleSize(style) {
                return .system(style, design: design, weight: weight ?? defaultWeight(token, style))
            }
            let scaled = UIFontMetrics(forTextStyle: style.uiKit).scaledValue(for: token.size)
            return .system(size: scaled, weight: weight ?? token.weight, design: design)
        #endif
    }

    #if os(macOS)
        /// `app(_:design:weight:)` at an explicit macOS text `macScale`, for scale-keyed caches and tests.
        static func app(_ style: TextStyle, design: Design? = nil, weight: Weight? = nil, macScale: Double) -> Font {
            let family = design == .monospaced ? DesignTokens.codeFontFamily : DesignTokens.fontFamily
            let token = DesignTokens.macStyles[style] ?? DesignTokens.Style(size: 14, weight: .regular)
            let size = token.size * MacTextSize.scale(stored: macScale)
            if let family {
                return .custom(family, fixedSize: size).weight(weight ?? token.weight)
            }
            return .system(size: size, weight: weight ?? token.weight, design: design)
        }
    #endif

    /// The system's own weight for a style is left to it, so an unchanged token draws exactly the system style.
    private static func defaultWeight(_ token: DesignTokens.Style, _ style: TextStyle) -> Weight? {
        let systemWeight: Weight = style == .headline ? .semibold : .regular
        return token.weight == systemWeight ? nil : token.weight
    }

    /// The iPhone's point sizes at its default text size, Large.
    static func appleSize(_ style: TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        @unknown default: 17
        }
    }

    /// The current platform's base point size for `style` at its default text scale (1.0 on macOS, Large on iOS).
    static func baseSize(_ style: TextStyle) -> CGFloat {
        #if os(macOS)
            DesignTokens.macStyles[style]?.size ?? 14
        #else
            DesignTokens.styles[style]?.size ?? appleSize(style)
        #endif
    }
}

#if os(iOS)
    private extension Font.TextStyle {
        var uiKit: UIFont.TextStyle {
            switch self {
            case .largeTitle: .largeTitle
            case .title: .title1
            case .title2: .title2
            case .title3: .title3
            case .headline: .headline
            case .subheadline: .subheadline
            case .body: .body
            case .callout: .callout
            case .footnote: .footnote
            case .caption: .caption1
            case .caption2: .caption2
            @unknown default: .body
            }
        }
    }
#endif

#if os(macOS)
    /// The Mac's text size: a scale on the Mac's sizes (`DesignTokens.macStyles`), kept between launches. 1 is Actual Size.
    public enum MacTextSize {
        public static let key = "macTextScale"
        public static let standard = 1.0
        public static let scales = [0.8, 0.9, 1.0, 1.1, 1.2, 1.35, 1.5]

        /// The stored scale, or `standard` when none is stored or it is not one of `scales`.
        public static var scale: Double {
            scale(in: .standard)
        }

        public static func scale(in defaults: UserDefaults) -> Double {
            scale(stored: defaults.double(forKey: key))
        }

        /// `stored` when it is one of `scales`, else `standard`.
        public static func scale(stored: Double) -> Double {
            scales.contains(stored) ? stored : standard
        }

        public static func points(_ style: Font.TextStyle, defaults: UserDefaults = .standard) -> CGFloat {
            points(style, scale: scale(in: defaults))
        }

        /// `style`'s Mac size at `scale`.
        public static func points(_ style: Font.TextStyle, scale: Double) -> CGFloat {
            (DesignTokens.macStyles[style]?.size ?? 14) * scale
        }

        /// Native AppKit controls use the same type scale as their SwiftUI labels.
        public static func nativeFont(_ style: Font.TextStyle, scale: Double) -> NSFont {
            let size = points(style, scale: scale)
            if let family = DesignTokens.fontFamily, let font = NSFont(name: family, size: size) {
                return font
            }
            return NSFont.systemFont(ofSize: size)
        }

        /// For what is sized beside the text in iPhone points (an avatar, a mark): the Mac's body over the iPhone's, times
        /// the chosen scale, so it keeps its size next to the words.
        public static var layoutScale: Double {
            layoutScale(in: .standard)
        }

        public static func layoutScale(in defaults: UserDefaults) -> Double {
            layoutScale(scale: scale(in: defaults))
        }

        /// `layoutScale` at the text size `scale`.
        public static func layoutScale(scale: Double) -> Double {
            let mac = DesignTokens.macStyles[.body]?.size ?? 14
            let phone = DesignTokens.styles[.body]?.size ?? 17
            return scale * Double(mac / phone)
        }

        /// For code, whose size is the diff font's in iPhone points: the Mac's code size over the iPhone's, times the scale.
        public static var codeScale: Double {
            scale * Double(DesignTokens.macCodeFontSize / DesignTokens.codeFontSize)
        }

        public static func bigger(than scale: Double) -> Double? {
            scales.first { $0 > scale }
        }

        public static func smaller(than scale: Double) -> Double? {
            scales.last { $0 < scale }
        }
    }

    /// View → Make Text Bigger (⌘=), Make Text Smaller (⌘−) and Actual Size (⌘0).
    public struct MacTextSizeCommands: Commands {
        @AppStorage private var scale: Double

        public init(store: UserDefaults? = nil) {
            _scale = AppStorage(wrappedValue: MacTextSize.standard, MacTextSize.key, store: store)
        }

        public var body: some Commands {
            CommandGroup(after: .toolbar) {
                Button("Make Text Bigger") {
                    scale = MacTextSize.bigger(than: scale) ?? scale
                }
                .keyboardShortcut("=")
                .disabled(MacTextSize.bigger(than: scale) == nil)
                Button("Make Text Smaller") {
                    scale = MacTextSize.smaller(than: scale) ?? scale
                }
                .keyboardShortcut("-")
                .disabled(MacTextSize.smaller(than: scale) == nil)
                Button("Actual Size") {
                    scale = MacTextSize.standard
                }
                .keyboardShortcut("0")
                .disabled(scale == MacTextSize.standard)
            }
        }
    }

    public extension View {
        /// Keeps a macOS window, sheet, or popover synchronized with View → Make Text Bigger / Smaller / Actual Size.
        /// Set `rebuildsIdentity` to `false` on a shell whose child already rebuilds on text scale so window-scoped
        /// lifecycle hooks (`onAppear`/`onDisappear`) are not re-fired during a text-size step.
        func macTextScaled(defaultStyle: Font.TextStyle = .body, rebuildsIdentity: Bool = true) -> some View {
            modifier(MacTextScaleModifier(defaultStyle: defaultStyle, rebuildsIdentity: rebuildsIdentity))
        }
    }

    private struct MacTextScaleModifier: ViewModifier {
        let defaultStyle: Font.TextStyle
        let rebuildsIdentity: Bool
        @AppStorage(MacTextSize.key) private var textScale = MacTextSize.standard

        func body(content: Content) -> some View {
            if rebuildsIdentity {
                content
                    .font(.app(defaultStyle, macScale: textScale))
                    .id(textScale)
            } else {
                content
                    .font(.app(defaultStyle, macScale: textScale))
            }
        }
    }
#endif
