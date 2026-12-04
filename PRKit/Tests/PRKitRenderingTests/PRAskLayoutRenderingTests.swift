import DurableNetworking
import Foundation
@testable import PRKit
import PRKitCore
import PRKitDesign
import SwiftUI
import Testing
#if SWIFT_PACKAGE
    import PRKitTestSupport
#endif

/// Verifies `PRAskSheet` and `PRAskWindowView` visual geometry and unified text scaling off screen:
/// 1. Assistant markdown messages expand across the full chat width (no 25% right-side dead band) in both the modal
///    sheet and a wide standalone macOS window.
/// 2. Text inside Ask chat scales cleanly with `MacTextSize` on macOS (1.0 vs 1.5) in both light and dark modes.
@MainActor
@Suite(.serialized)
struct PRAskLayoutRenderingTests {
    private static let sampleAnswer = """
    There are three separate clocks in the retry scheduler:

    **1. When the worker queues a job: 03:00 to 22:20**
    (`scheduleWindow`, lines 13–17)

    - Requests arriving between 22:20 and 03:00 are held in the outbox queue until the next morning window opens.
    - Anything submitted during the active window dispatches immediately with an idempotency key.
    - The cron job (`dispatchHeldJobs.ts:50`) runs every five minutes from 03:00 through 22:55 and exits early once the cutoff passes.

    **2. When confirmation expires: 20:00**
    (`confirmationDeadline`, lines 19–22)

    - Requests dispatched after 20:00 roll their confirmation deadline forward to 20:00 the next business day.
    """

    private static func makeSession() -> (PRKitController, PRSession) {
        let model = PRsModel(
            client: PRViewerClient(access: .offline, transport: UnexpectedAskRenderingTransport()),
            storage: .inMemory(),
            network: PRNetwork(isOnline: false)
        )
        let kit = PRKitController(model: model)
        let ref = PullRequestRef(repo: "acme/web", number: 412)
        let session = model.session(for: ref)
        session.askChat = PRAskChat(
            messages: [
                PRAskChat.Message(id: "q1", role: "you", text: "How do the scheduling windows interact?", anchor: nil),
                PRAskChat.Message(id: "a1", role: "agent", text: Self.sampleAnswer, anchor: nil),
            ],
            isWorking: false, activity: nil, problem: nil, costCents: 6
        )
        return (kit, session)
    }

    private struct HorizontalSpan {
        let minColumn: Int
        let maxColumn: Int
        let fraction: Double
        let trailingMarginFraction: Double
    }

    #if os(macOS)
        struct LayoutCase: Sendable {
            let name: String
            let width: CGFloat
            let height: CGFloat
            let standalone: Bool
            let scheme: ColorScheme
        }

        nonisolated static let layoutCases: [LayoutCase] = [
            LayoutCase(name: "ask-sheet-dark", width: 560, height: 640, standalone: false, scheme: .dark),
            LayoutCase(name: "ask-sheet-light", width: 560, height: 640, standalone: false, scheme: .light),
            LayoutCase(name: "ask-window-wide-dark", width: 860, height: 680, standalone: true, scheme: .dark),
            LayoutCase(name: "ask-window-wide-light", width: 860, height: 680, standalone: true, scheme: .light),
        ]

        /// In both the 560 pt modal sheet and a wide 860 pt standalone window, assistant messages must span the full
        /// inner width (well past AgentChatKit's old 75% cap) without a right-side dead band.
        @Test(arguments: Self.layoutCases)
        func assistantBubbleFillsFullChatWidthOnMac(_ scenario: LayoutCase) async throws {
            let suiteName = "PRAskLayoutRenderingTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            defaults.set(MacTextSize.standard, forKey: MacTextSize.key)

            let (kit, session) = Self.makeSession()
            let view = if scenario.standalone {
                AnyView(
                    PRAskWindowView(kit: kit, ref: session.ref)
                        .environment(kit.model)
                        .defaultAppStorage(defaults)
                )
            } else {
                AnyView(
                    PRAskSheet(session: session)
                        .environment(kit.model)
                        .environment(\.openAskWindow, OpenAskWindow { _ in })
                        .defaultAppStorage(defaults)
                )
            }
            if scenario.standalone {
                kit.model.prepareAskWindow(session)
            }

            let window = try DrawnWindow(
                view, size: CGSize(width: scenario.width, height: scenario.height), in: scenario.scheme
            )
            defer { window.close() }
            let bitmap = try await window.documentPicture(named: scenario.name, backdrop: .groundPage)
            let span = Self.assistantBubbleHorizontalSpan(in: bitmap)

            // Horizontal padding is Space.lg (16 pt) on each side, so full width is (width - 32) / width (> 93%).
            // AgentChatKit's old 75% cap stopped around ~71% of the sheet width.
            let spanNote = "\(scenario.name): assistant bubble spanned \(Int(span.fraction * 100))% of window width "
                + "(x=\(span.minColumn)..\(span.maxColumn) of \(bitmap.width)); expected >= 88%"
            let marginNote = "\(scenario.name): trailing margin was \(Int(span.trailingMarginFraction * 100))% of window width; "
                + "expected <= 8% (no dead right band)"
            #expect(span.fraction >= 0.88, Comment(rawValue: spanNote))
            #expect(span.trailingMarginFraction <= 0.08, Comment(rawValue: marginNote))
        }

        /// Scaling `MacTextSize` from 1.0 to 1.5 increases rendered Ask chat content height cleanly.
        @Test func askChatScalesCleanlyWithMacTextSize() async throws {
            let suiteName = "PRAskLayoutRenderingTests.scale.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }

            defaults.set(1.0, forKey: MacTextSize.key)
            let (kitSmall, sessionSmall) = Self.makeSession()
            let smallWindow = try DrawnWindow(
                PRAskSheet(session: sessionSmall)
                    .environment(kitSmall.model)
                    .environment(\.openAskWindow, OpenAskWindow { _ in })
                    .defaultAppStorage(defaults),
                size: CGSize(width: 560, height: 640),
                in: .dark
            )
            defer { smallWindow.close() }
            _ = try await smallWindow.documentPicture(named: "ask-sheet-scale-100", backdrop: .groundPage)
            let smallHeight = try smallWindow.pageHeight()

            defaults.set(1.5, forKey: MacTextSize.key)
            let (kitLarge, sessionLarge) = Self.makeSession()
            let largeWindow = try DrawnWindow(
                PRAskSheet(session: sessionLarge)
                    .environment(kitLarge.model)
                    .environment(\.openAskWindow, OpenAskWindow { _ in })
                    .defaultAppStorage(defaults),
                size: CGSize(width: 560, height: 640),
                in: .dark
            )
            defer { largeWindow.close() }
            _ = try await largeWindow.documentPicture(named: "ask-sheet-scale-150", backdrop: .groundPage)
            let largeHeight = try largeWindow.pageHeight()

            #expect(
                largeHeight > smallHeight * 1.25,
                "Ask content height should scale substantially from 1.0x (\(Int(smallHeight)) pt) to 1.5x (\(Int(largeHeight)) pt)"
            )
        }

        /// `PRAskAutoApproveChip` renders cleanly beside the composer and is visually distinct between OFF and ON
        /// in both light and dark modes on macOS.
        @Test(arguments: [ColorScheme.light, .dark])
        func autoApproveChipRendersDistinctOffAndOnStatesOnMac(_ scheme: ColorScheme) async throws {
            let offWindow = try DrawnWindow(
                PRAskAutoApproveChip(isOn: .constant(false))
                    .chatTheme(.prHub)
                    .padding(Space.sm)
                    .background(Color.groundPage),
                size: CGSize(width: 200, height: 60),
                in: scheme
            )
            defer { offWindow.close() }
            let offBitmap = try await offWindow.picture(named: "mac-auto-approve-off-\(scheme)")

            let onWindow = try DrawnWindow(
                PRAskAutoApproveChip(isOn: .constant(true))
                    .chatTheme(.prHub)
                    .padding(Space.sm)
                    .background(Color.groundPage),
                size: CGSize(width: 200, height: 60),
                in: scheme
            )
            defer { onWindow.close() }
            let onBitmap = try await onWindow.picture(named: "mac-auto-approve-on-\(scheme)")

            #expect(
                Self.changedPixelCount(offBitmap, onBitmap) > 100,
                "Auto-approve chip ON state must be visually distinct from OFF in \(scheme) mode on macOS"
            )
        }
    #else
        @Test(arguments: [ColorScheme.dark, .light])
        func assistantBubbleFillsFullChatWidthOnIOS(_ scheme: ColorScheme) async throws {
            let (kit, session) = Self.makeSession()
            let window = try DrawnWindow(
                PRAskSheet(session: session)
                    .environment(kit.model)
                    .chatTheme(.prHub),
                size: CGSize(width: 393, height: 852),
                in: scheme
            )
            defer { window.close() }
            let bitmap = try await window.picture(named: "ios-ask-sheet-\(scheme)")
            let span = Self.assistantBubbleHorizontalSpan(in: bitmap)

            let spanNote = "ios-ask-sheet-\(scheme): assistant bubble spanned \(Int(span.fraction * 100))% of width; "
                + "expected >= 86%"
            let marginNote = "ios-ask-sheet-\(scheme): trailing margin was \(Int(span.trailingMarginFraction * 100))%; "
                + "expected <= 9%"
            #expect(span.fraction >= 0.86, Comment(rawValue: spanNote))
            #expect(span.trailingMarginFraction <= 0.09, Comment(rawValue: marginNote))
        }

        @Test func askChatScalesCleanlyWithDynamicTypeOnIOS() async throws {
            let (kitSmall, sessionSmall) = Self.makeSession()
            let smallWindow = try DrawnWindow(
                PRAskSheet(session: sessionSmall)
                    .environment(kitSmall.model)
                    .chatTheme(.prHub),
                size: CGSize(width: 393, height: 852),
                in: .dark,
                textSize: .large
            )
            defer { smallWindow.close() }
            _ = try await smallWindow.picture(named: "ios-ask-sheet-large")
            let smallHeight = try smallWindow.pageHeight()

            let (kitLarge, sessionLarge) = Self.makeSession()
            let largeWindow = try DrawnWindow(
                PRAskSheet(session: sessionLarge)
                    .environment(kitLarge.model)
                    .chatTheme(.prHub),
                size: CGSize(width: 393, height: 852),
                in: .dark,
                textSize: .accessibility2
            )
            defer { largeWindow.close() }
            _ = try await largeWindow.picture(named: "ios-ask-sheet-a11y2")
            let largeHeight = try largeWindow.pageHeight()

            #expect(
                largeHeight > smallHeight * 1.25,
                "iOS Ask height should scale substantially from Large (\(Int(smallHeight)) pt) to Accessibility2 (\(Int(largeHeight)) pt)"
            )
        }

        @Test(arguments: [ColorScheme.light, .dark])
        func autoApproveChipRendersDistinctOffAndOnStatesOnIOS(_ scheme: ColorScheme) async throws {
            let offWindow = try DrawnWindow(
                PRAskAutoApproveChip(isOn: .constant(false))
                    .chatTheme(.prHub)
                    .padding(Space.sm)
                    .background(Color.groundPage),
                size: CGSize(width: 200, height: 60),
                in: scheme
            )
            defer { offWindow.close() }
            let offBitmap = try await offWindow.picture(named: "ios-auto-approve-off-\(scheme)")

            let onWindow = try DrawnWindow(
                PRAskAutoApproveChip(isOn: .constant(true))
                    .chatTheme(.prHub)
                    .padding(Space.sm)
                    .background(Color.groundPage),
                size: CGSize(width: 200, height: 60),
                in: scheme
            )
            defer { onWindow.close() }
            let onBitmap = try await onWindow.picture(named: "ios-auto-approve-on-\(scheme)")

            #expect(
                Self.changedPixelCount(offBitmap, onBitmap) > 100,
                "Auto-approve chip ON state must be visually distinct from OFF in \(scheme) mode on iOS"
            )
        }
    #endif

    /// Measures the horizontal extent of the assistant card surface in the middle band of the chat viewport.
    private static func assistantBubbleHorizontalSpan(in bitmap: Bitmap) -> HorizontalSpan {
        let sampleRow = bitmap.height / 2
        let pagePixel = bitmap[4, sampleRow]
        var minColumn = bitmap.width
        var maxColumn = 0
        for row in (bitmap.height / 3) ..< (bitmap.height * 2 / 3) where row % 4 == 0 {
            for column in 0 ..< bitmap.width where Self.differs(bitmap[column, row], from: pagePixel) {
                if column < minColumn {
                    minColumn = column
                }
                if column > maxColumn {
                    maxColumn = column
                }
            }
        }
        guard maxColumn >= minColumn else {
            return HorizontalSpan(minColumn: 0, maxColumn: 0, fraction: 0, trailingMarginFraction: 1)
        }
        let span = Double(maxColumn - minColumn + 1) / Double(bitmap.width)
        let trailing = Double(bitmap.width - 1 - maxColumn) / Double(bitmap.width)
        return HorizontalSpan(
            minColumn: minColumn, maxColumn: maxColumn, fraction: span, trailingMarginFraction: trailing
        )
    }

    private static func differs(_ lhs: Pixel, from rhs: Pixel) -> Bool {
        abs(lhs.red - rhs.red) + abs(lhs.green - rhs.green) + abs(lhs.blue - rhs.blue) > 12
    }

    private static func changedPixelCount(_ lhs: Bitmap, _ rhs: Bitmap) -> Int {
        let width = min(lhs.width, rhs.width)
        let height = min(lhs.height, rhs.height)
        var changed = 0
        for row in 0 ..< height {
            for column in 0 ..< width where Self.differs(lhs[column, row], from: rhs[column, row]) {
                changed += 1
            }
        }
        return changed
    }
}

private struct UnexpectedAskRenderingTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        Issue.record("Unexpected rendering request: \(request.httpMethod ?? "GET") \(request.url?.path ?? "")")
        throw URLError(.unsupportedURL)
    }
}
