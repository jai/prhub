@_exported import AgentChatKit
import os
import PRKitDesign
import SwiftUI
#if os(macOS)
    import AppKit
#endif

public extension ChatTheme {
    /// DESIGN.md's chat: its text styles, colour roles, semantic typography roles, and icons, with fenced code blocks
    /// in the diff's font. On macOS, cached per `MacTextSize.scale` so `Box` identity stays stable across normal
    /// redraws while switching cleanly whenever View → Make Text Bigger / Smaller runs.
    static var prHub: ChatTheme {
        #if os(macOS)
            PRHubChatThemeCache.standard(for: MacTextSize.scale)
        #else
            PRHubChatThemeCache.iosTheme
        #endif
    }

    #if os(macOS)
        /// PRHub's chat theme at an explicit macOS `scale`, cached per scale for stable SwiftUI identity.
        static func prHub(macScale scale: Double) -> ChatTheme {
            PRHubChatThemeCache.standard(for: MacTextSize.scale(stored: scale))
        }

        /// PRHub's chat theme tuned for macOS `List` selection rows (Feedback), keeping system label colours so
        /// selected cards never turn white-on-white, while still tracking `MacTextSize.scale` live.
        static var prHubMacList: ChatTheme {
            PRHubChatThemeCache.macList(for: MacTextSize.scale)
        }
    #endif
}

extension View {
    /// Applies PRHub's macOS text scale (`MacTextSize`) and matching `ChatTheme` to a sheet, popover, or window.
    /// No-op on iOS, where Dynamic Type scales `Font.app` automatically.
    @ViewBuilder func prKitMacTextScaled(defaultStyle: Font.TextStyle = .body) -> some View {
        #if os(macOS)
            modifier(PRKitMacTextScaleModifier(defaultStyle: defaultStyle))
        #else
            self
        #endif
    }
}

#if os(macOS)
    private struct PRKitMacTextScaleModifier: ViewModifier {
        let defaultStyle: Font.TextStyle
        @AppStorage(MacTextSize.key) private var textScale = MacTextSize.standard

        func body(content: Content) -> some View {
            content
                .font(.app(defaultStyle, macScale: textScale))
                .chatTheme(.prHub(macScale: textScale))
                .id(textScale)
        }
    }
#endif

private enum PRHubChatThemeCache {
    #if os(macOS)
        private static let standardCache = OSAllocatedUnfairLock(initialState: [Double: ChatTheme]())
        private static let macListCache = OSAllocatedUnfairLock(initialState: [Double: ChatTheme]())

        static func standard(for scale: Double) -> ChatTheme {
            standardCache.withLock { cache in
                if let cached = cache[scale] {
                    return cached
                }
                let built = makePRHubTheme(macScale: scale)
                cache[scale] = built
                return built
            }
        }

        static func macList(for scale: Double) -> ChatTheme {
            macListCache.withLock { cache in
                if let cached = cache[scale] {
                    return cached
                }
                var built = makePRHubTheme(macScale: scale)
                built.ink = Color(nsColor: .labelColor)
                built.inkQuiet = Color(nsColor: .secondaryLabelColor)
                cache[scale] = built
                return built
            }
        }

        private static func makePRHubTheme(macScale scale: Double) -> ChatTheme {
            ChatTheme(
                font: { Font.app($0, macScale: scale) },
                code: { AnyView($0.diffCodeFont(step: Font.baseSize(.footnote) - DiffFont.standard.size)) },
                ink: .ink, inkQuiet: .inkQuiet, onBubble: .onBubble, groundPage: .groundPage, groundCard: .groundCard,
                groundFill: .groundFill, line: .line, toneGood: .toneGood, toneBad: .toneBad, toneWaiting: .toneWaiting,
                symbols: makeSymbols(),
                typography: ChatTypography(
                    meta: ChatTextStyle(font: .app(.caption, macScale: scale)),
                    objectTitle: ChatTextStyle(font: .app(.subheadline, weight: .semibold, macScale: scale)),
                    body: ChatTextStyle(font: .app(.footnote, macScale: scale), lineSpacing: PRStyle.bodyLineSpacing),
                    control: ChatTextStyle(font: .app(.footnote, weight: .semibold, macScale: scale))
                )
            )
        }
    #else
        static let iosTheme = makePRHubTheme()

        private static func makePRHubTheme() -> ChatTheme {
            ChatTheme(
                font: { Font.app($0) },
                code: { AnyView($0.diffCodeFont(step: Font.baseSize(.footnote) - DiffFont.standard.size)) },
                ink: .ink, inkQuiet: .inkQuiet, onBubble: .onBubble, groundPage: .groundPage, groundCard: .groundCard,
                groundFill: .groundFill, line: .line, toneGood: .toneGood, toneBad: .toneBad, toneWaiting: .toneWaiting,
                symbols: makeSymbols(),
                typography: ChatTypography(
                    meta: ChatTextStyle(font: .appCaption),
                    objectTitle: ChatTextStyle(font: .appSubheadline.weight(.semibold)),
                    body: ChatTextStyle(font: .appFootnote, lineSpacing: PRStyle.bodyLineSpacing),
                    control: ChatTextStyle(font: .appFootnote.weight(.semibold))
                )
            )
        }
    #endif

    private static func makeSymbols() -> ChatTheme.Symbols {
        var symbols = ChatTheme.Symbols()
        symbols.toolCall = AppIcon.toolCall.symbol
        symbols.copy = AppIcon.copy.symbol
        symbols.askAI = AppIcon.askAI.symbol
        symbols.close = AppIcon.close.symbol
        symbols.problem = AppIcon.problem.symbol
        symbols.attach = AppIcon.attach.symbol
        symbols.attachPhoto = AppIcon.attachPhoto.symbol
        symbols.attachFile = AppIcon.attachFile.symbol
        symbols.taskOpen = AppIcon.taskOpen.symbol
        symbols.taskDone = AppIcon.taskDone.symbol
        symbols.fold = AppIcon.fold.symbol
        symbols.back = AppIcon.back.symbol
        symbols.compose = AppIcon.compose.symbol
        symbols.conversation = AppIcon.conversation.symbol
        symbols.drillIn = AppIcon.drillIn.symbol
        symbols.paused = AppIcon.paused.symbol
        return symbols
    }
}
