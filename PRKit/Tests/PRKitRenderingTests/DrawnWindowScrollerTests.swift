#if os(macOS)
    import AppKit
    import Foundation
    @testable import PRKit
    import SwiftUI
    import Testing

    /// Guards `DrawnWindow` against macOS legacy scrollbars (for example on headless CI runners where
    /// `NSScroller.preferredScrollerStyle == .legacy` and SwiftUI ignores `.scrollIndicators(.hidden)`).
    @MainActor
    @Suite(.serialized)
    struct DrawnWindowScrollerTests {
        @Test func pictureNormalizesLegacyScrollViewBackToFullWidth() async throws {
            let suiteName = "DrawnWindowScrollerTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let detail = try PRSamplePage.detail()
            let (session, _) = try await PRSamplePage.session(detail)
            let view = NavigationStack {
                PRDescriptionView(session: session, detail: detail, showDiff: {}, reviewChanges: {})
                    .navigationTitle(session.label)
                    .inlineNavigationTitle()
                    .scrollIndicators(.hidden)
            }
            .defaultAppStorage(defaults)
            .environment(\.loadsAuthorAvatars, false)

            let size = CGSize(width: 393, height: 852)
            let baselineWindow = try DrawnWindow(view, size: size, in: .light)
            let baseline: Bitmap
            do {
                defer { baselineWindow.close() }
                baseline = try await baselineWindow.picture()
            }

            let legacyWindow = try DrawnWindow(view, size: size, in: .light)
            defer { legacyWindow.close() }
            let scroll = try #require(legacyWindow.scrollViews().first, "expected PRDescriptionView NSScrollView")
            scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .legacy
            scroll.verticalScroller?.isHidden = false
            scroll.tile()

            let normalized = try await legacyWindow.picture()
            #expect(scroll.scrollerStyle == .overlay)
            #expect(!scroll.hasVerticalScroller)
            #expect(scroll.contentView.bounds.width == size.width)
            #expect(scroll.documentView?.frame.width == size.width)
            #expect(normalized.bytes == baseline.bytes, "legacy scroller normalization keeps full-width pixels identical")
        }
    }
#endif
