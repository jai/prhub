@testable import PRKit
import PRKitCore
import SwiftUI
import Testing

/// The size compact layout is decided from. The title's size comes from it and takes room from the list, as a pull's
/// spinner does, so it must not change with either: a list that measured the room left to it went from a large title to
/// an inline one and back without end during a pull.
@MainActor
struct ViewportSizeTests {
    /// A phone's bars, in points: the status and navigation bars, a large title, a pull's spinner, the tab bar.
    private enum Bars {
        static let top: CGFloat = 116
        static let largeTitle: CGFloat = 52
        static let spinner: CGFloat = 60
        static let bottom: CGFloat = 83
    }

    private nonisolated static let phones: [CGSize] = [
        CGSize(width: 375, height: 667), CGSize(width: 375, height: 812), CGSize(width: 390, height: 844),
        CGSize(width: 393, height: 852), CGSize(width: 402, height: 874), CGSize(width: 440, height: 956),
    ]

    @Test(arguments: phones + [CGSize(width: 359, height: 523), CGSize(width: 874, height: 402)])
    func noBarChangesTheMeasuredSize(screen: CGSize) {
        for title in [0, Bars.largeTitle] {
            for spinner in [0, 0.1, 33.4, Bars.spinner] {
                for bottom in [0, Bars.bottom] {
                    let safeArea = EdgeInsets(top: Bars.top + title + spinner, leading: 0, bottom: bottom, trailing: 0)
                    let inside = CGSize(width: screen.width, height: screen.height - safeArea.top - safeArea.bottom)
                    #expect(PRCompactViewport.size(of: inside, safeArea: safeArea) == screen)
                }
            }
        }
    }

    /// The loop itself, in a laid-out window: the bar over the page is as tall as the title the page's size chose, and a
    /// pull adds its spinner's room. The title is chosen once, before and during the pull.
    @Test(arguments: phones)
    func aPullDoesNotFlipTheTitle(screen: CGSize) async throws {
        let page = Page()
        let window = try DrawnWindow(PageUnderABar(page: page), size: screen, in: .light)
        defer { window.close() }
        _ = try await window.picture()
        page.isPulled = true
        for _ in 0 ..< 10 {
            _ = try await window.picture()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!page.titles.isEmpty)
        #expect(page.titles.allSatisfy { !$0 }, "a tall phone's list is never short: \(page.titles)")
    }

    @MainActor
    @Observable
    final class Page {
        var isPulled = false
        /// Each choice made, in order: whether the page was short, which makes its title inline.
        @ObservationIgnored var titles: [Bool] = []
    }

    private struct PageUnderABar: View {
        let page: Page
        @State private var viewport = PRCompactViewport.standard

        var body: some View {
            Color.white
                .onViewportSizeChange { size in
                    viewport = .measure(width: size.width, height: size.height)
                    page.titles.append(viewport.isShortVertical)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    Color.black.frame(
                        height: Bars.top + (viewport.isShortVertical ? 0 : Bars.largeTitle)
                            + (page.isPulled ? Bars.spinner : 0)
                    )
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.black.frame(height: Bars.bottom) }
        }
    }
}
