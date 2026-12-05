import Foundation
@testable import PRKit
import SwiftUI
import Testing

/// The top of a PR's page, drawn in a phone's window on a made-up PR: the line under the title says when the PR was
/// opened, and each of its tickets is a line a finger can hit. The words for when are `PRDetailOpenedTests`'.
@MainActor
@Suite(.serialized)
struct PRPageHeaderRenderingTests {
    private static let size = CGSize(width: 393, height: 852)

    /// The PR's page under its title, as `PRScreen` shows it.
    private func page(_ detail: PullRequestDetail) async throws -> DrawnWindow {
        let (session, _) = try await PRSamplePage.session(detail)
        let view = NavigationStack {
            PRDescriptionView(session: session, detail: detail, showDiff: {}, reviewChanges: {})
                .navigationTitle(session.label)
                .inlineNavigationTitle()
                .scrollIndicators(.hidden)
        }
        .environment(\.loadsAuthorAvatars, false)
        return try DrawnWindow(view, size: Self.size, in: .light)
    }

    /// Jai's feedback, 2026-11-26: the PR did not say when it was opened. A PR that has the date says more on the
    /// line that says which PR it is, after those words, on the page's first screen; nothing else on the page moves.
    @Test func theLineUnderTheTitleSaysWhenThePRWasOpened() async throws {
        let silent = try await page(PRSamplePage.detail())
        defer { silent.close() }
        let dated = try await page(PRSamplePage.detail(opened: .now.addingTimeInterval(-3 * 86400)))
        defer { dated.close() }
        let before = try await silent.picture(named: "pr-page-not-dated")
        let after = try await dated.picture(named: "pr-page-opened")
        try #require(before.width == after.width && before.height == after.height)

        var rows: [Int] = [], columns: [Int] = []
        for row in 0 ..< after.height {
            let changed = (0 ..< after.width).filter { after[$0, row].distance(to: before[$0, row]) >= 24 }
            if let first = changed.first {
                rows.append(row)
                columns.append(first)
            }
        }
        let scale = dated.scale(of: after)
        let top = try #require(rows.first, "a PR that says when it was opened shows it") / Int(scale)
        let bottom = try #require(rows.last) / Int(scale)
        #expect(bottom - top <= 24, "one line of small words, and nothing under it moved: \(top) to \(bottom)")
        #expect(CGFloat(bottom) < Self.size.height - dated.footInset, "on screen as the page opens")
        // "acme/web#412" stays where it was: the date comes after it.
        let start = try #require(columns.min()) / Int(scale)
        #expect(start >= 60, "the date follows which PR it is: it starts at \(start)")
    }

    /// Jai's feedback, 2026-11-24: "I can't tap on the Linear ticket on a PR view." The line was as tall as its words,
    /// 16 pt. Each ticket on the page is a row high: a second ticket makes the page that much longer.
    @Test func eachTicketOnThePageIsARowHigh() async throws {
        let one = try await page(PRSamplePage.detail(tickets: [PRSamplePage.ticket]))
        defer { one.close() }
        let two = try await page(PRSamplePage.detail(tickets: [PRSamplePage.ticket, PRSamplePage.secondTicket]))
        defer { two.close() }
        _ = try await one.picture()
        _ = try await two.picture(named: "pr-page-tickets")
        let line = try two.pageHeight() - one.pageHeight()
        #expect(line >= PRStyle.rowHeight, "a ticket's line is \(line) pt tall, a finger's height at least")
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func quickLabelsRenderAsCheckboxesInTheHeader(_ scheme: ColorScheme) async throws {
        let suiteName = "PRPageHeaderRenderingTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let detail = try PRSamplePage.detail()
        let (session, _) = try await PRSamplePage.session(detail)
        session.labelEditing.load = .ready(PRRepoLabels(labels: PRSampleSet.sampleLabels, canEdit: true))

        func render(named name: String) async throws -> (Bitmap, CGFloat) {
            let view = NavigationStack {
                PRDescriptionView(session: session, detail: detail, showDiff: {}, reviewChanges: {})
                    .navigationTitle(session.label)
                    .inlineNavigationTitle()
            }
            .defaultAppStorage(defaults)
            .environment(\.loadsAuthorAvatars, false)
            let window = try DrawnWindow(view, size: Self.size, in: scheme)
            defer { window.close() }
            let bitmap = try await window.picture(named: name)
            return try (bitmap, window.pageHeight())
        }

        let (withoutQuick, heightWithout) = try await render(named: "pr-header-ellipsis-\(scheme)")
        PRQuickLabels.parseList("auto-merge, bot:*, needs-qa").save(to: defaults)
        let (withQuick, heightWith) = try await render(named: "pr-header-quick-labels-\(scheme)")

        try #require(withoutQuick.width == withQuick.width && withoutQuick.height == withQuick.height)
        var changedPixels = 0
        for row in 0 ..< withQuick.height {
            for col in 0 ..< withQuick.width where withQuick[col, row].distance(to: withoutQuick[col, row]) >= 24 {
                changedPixels += 1
            }
        }
        #expect(changedPixels > 200, "quick label checkboxes draw in the header: \(changedPixels) changed pixels")
        #expect(heightWith >= heightWithout, "the header makes room for quick label checkboxes")
    }

    private func renderHeaderLabels(
        _ labels: [PullRequestDetail.Label],
        defaults: UserDefaults,
        named name: String
    ) async throws -> Bitmap {
        let detail = try PRSamplePage.detail(labels: labels)
        let (session, _) = try await PRSamplePage.session(detail)
        session.labelEditing.load = .ready(PRRepoLabels(labels: PRSampleSet.sampleLabels, canEdit: true))
        let view = PRHeaderLabels(session: session, detail: detail)
            .padding(Space.md)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.groundPage)
            .defaultAppStorage(defaults)
        let window = try DrawnWindow(view, size: CGSize(width: 393, height: 120), in: .light)
        defer { window.close() }
        return try await window.picture(named: name)
    }

    @Test func labelMenuButtonRendersAfterLabelChips() async throws {
        let suiteName = "PRPageHeaderRenderingTests.LabelOrder.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let labels = [
            PullRequestDetail.Label(name: "size/L", color: "e11d48"),
            PullRequestDetail.Label(name: "ai-assisted", color: "0e8a16"),
        ]
        let chipsAndMenu = try await renderHeaderLabels(labels, defaults: defaults, named: "pr-labels-chips-and-menu")

        let background = chipsAndMenu[0, 0]
        var allColumns: [Int] = []
        var firstChipColumns: [Int] = []
        var lastChipColumns: [Int] = []
        for row in 0 ..< chipsAndMenu.height {
            for col in 0 ..< chipsAndMenu.width {
                let pixel = chipsAndMenu[col, row]
                if pixel.distance(to: background) >= 24 {
                    allColumns.append(col)
                }
                if pixel.red > pixel.green + 15, pixel.red > pixel.blue + 15 {
                    firstChipColumns.append(col)
                }
                if pixel.green > pixel.red + 15, pixel.green > pixel.blue + 15 {
                    lastChipColumns.append(col)
                }
            }
        }

        let allMinX = try #require(allColumns.min(), "label strip draws content")
        let allMaxX = try #require(allColumns.max())
        let firstChipMinX = try #require(firstChipColumns.min(), "first label chip draws")
        let firstChipMaxX = try #require(firstChipColumns.max())
        let lastChipMinX = try #require(lastChipColumns.min(), "last label chip draws")
        let lastChipMaxX = try #require(lastChipColumns.max())

        #expect(
            firstChipMinX - allMinX <= 6,
            "first label chip starts at the strip's leading edge (\(firstChipMinX) vs \(allMinX)), not after the ellipsis button"
        )
        #expect(firstChipMaxX < lastChipMinX, "second chip follows the first (\(firstChipMaxX) < \(lastChipMinX))")
        #expect(
            allMaxX > lastChipMaxX + 20,
            "ellipsis button draws after the last chip (strip ends at \(allMaxX), last chip ends at \(lastChipMaxX))"
        )
        #expect(
            allMaxX < chipsAndMenu.width - 40,
            "ellipsis button sits right after the chips (\(allMaxX) < \(chipsAndMenu.width - 40)), not pinned to the far right"
        )
    }

    @Test func labelMenuButtonStaysVisibleWithZeroLabels() async throws {
        let suiteName = "PRPageHeaderRenderingTests.EmptyLabels.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let emptyWithMenu = try await renderHeaderLabels([], defaults: defaults, named: "pr-labels-empty-menu")
        let emptyBackground = emptyWithMenu[0, 0]
        var emptyMenuPixels = 0
        for row in 0 ..< emptyWithMenu.height {
            for col in 0 ..< emptyWithMenu.width where emptyWithMenu[col, row].distance(to: emptyBackground) >= 24 {
                emptyMenuPixels += 1
            }
        }
        #expect(emptyMenuPixels > 20, "ellipsis button stays visible with zero labels: \(emptyMenuPixels) pixels")
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func ticketWarningChipsRenderOnFlaggedTicketsInTheHeader(_ scheme: ColorScheme) async throws {
        let suiteName = "PRPageHeaderRenderingTests.Warnings.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let flagged = PRListTicket(
            key: "WEB-31", url: "https://linear.app/acme/issue/WEB-31", title: "Let shoppers retry a failed payment",
            state: "In Review", stateType: "started", assignee: "Alex Doe", labels: ["not-ready", "checkout"], found: true
        )
        let detail = try PRSamplePage.detail(tickets: [flagged, PRSamplePage.secondTicket])
        let (session, _) = try await PRSamplePage.session(detail)

        func render(named name: String) async throws -> (Bitmap, CGFloat) {
            let view = NavigationStack {
                PRDescriptionView(session: session, detail: detail, showDiff: {}, reviewChanges: {})
                    .navigationTitle(session.label)
                    .inlineNavigationTitle()
            }
            .defaultAppStorage(defaults)
            .environment(\.loadsAuthorAvatars, false)
            let window = try DrawnWindow(view, size: Self.size, in: scheme)
            defer { window.close() }
            let bitmap = try await window.picture(named: name)
            return try (bitmap, window.pageHeight())
        }

        let (withoutRule, heightWithout) = try await render(named: "pr-header-ticket-plain-\(scheme)")
        PRTicketWarningLabels.parseList("not-ready").save(to: defaults)
        let (withRule, heightWith) = try await render(named: "pr-header-ticket-warning-\(scheme)")

        try #require(withoutRule.width == withRule.width && withoutRule.height == withRule.height)
        var changedPixels = 0
        for row in 0 ..< withRule.height {
            for col in 0 ..< withRule.width where withRule[col, row].distance(to: withoutRule[col, row]) >= 24 {
                changedPixels += 1
            }
        }
        #expect(changedPixels > 200, "a flagged ticket renders its warning chip: \(changedPixels) changed pixels")
        #expect(heightWith > heightWithout, "the flagged ticket row expands for the warning chip")
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func ticketWarningSettingsSectionDrawsRulesAndSeenChips(_ scheme: ColorScheme) async throws {
        let suiteName = "PRPageHeaderRenderingTests.Settings.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        PRTicketWarningLabels.parseList("not-ready, =blocked").save(to: defaults)
        PRSeenTicketLabels(labels: ["not-ready", "blocked", "checkout", "backend"]).save(to: defaults)

        let view = ScrollView {
            TicketWarningLabelsSection()
                .padding(.vertical, Space.md)
        }
        .background(Color.groundPage)
        .defaultAppStorage(defaults)
        let window = try DrawnWindow(view, size: CGSize(width: 393, height: 540), in: scheme)
        defer { window.close() }
        let bitmap = try await window.picture(named: "settings-ticket-warning-labels-\(scheme)")
        #expect(bitmap.width > 0 && bitmap.height > 0)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func prListRowsShowTappableTicketsAndWarningChips(_ scheme: ColorScheme) async throws {
        let suiteName = "PRPageHeaderRenderingTests.Rows.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let flaggedStatus = PullRequestStatus(
            repo: "acme/web", number: 412, url: "https://github.com/acme/web/pull/412",
            title: "Show a retry button when checkout fails", state: .open, checks: .passing, merge: .clean,
            review: .required
        )
        let flaggedTicket = PRListTicket(
            key: "WEB-31", url: "https://linear.app/acme/issue/WEB-31", title: "Let shoppers retry a failed payment",
            state: "In Review", stateType: "started", assignee: "Alex Doe", labels: ["not-ready", "checkout"], found: true
        )
        let normalStatus = PullRequestStatus(
            repo: "acme/api", number: 88, url: "https://github.com/acme/api/pull/88",
            title: "Rate-limit the password reset endpoint", state: .open, checks: .failing, merge: .behind,
            review: .required
        )
        let normalTicket = PRListTicket(
            key: "API-88", url: "https://linear.app/acme/issue/API-88", title: "Throttle password reset emails",
            state: "In Progress", stateType: "started", assignee: "Mona Lisa", labels: ["security"], found: true
        )

        PRTicketWarningLabels.parseList("not-ready").save(to: defaults)
        let list = ScrollView {
            VStack(spacing: Space.sm) {
                PrListBlock(
                    item: PRListItem(
                        ticket: flaggedTicket,
                        pullRequests: [PRListPullRequest(status: flaggedStatus, author: "mona", found: true)]
                    ),
                    id: "412", sentAt: now, now: now, folds: FoldSet()
                )
                .prListRow(isSelected: false)
                PrListBlock(
                    item: PRListItem(
                        ticket: normalTicket,
                        pullRequests: [PRListPullRequest(status: normalStatus, author: "hubot", found: true)]
                    ),
                    id: "88", sentAt: now, now: now, folds: FoldSet()
                )
                .prListRow(isSelected: false)
            }
            .padding(.vertical, Space.sm)
        }
        .background(Color.groundList)
        .defaultAppStorage(defaults)
        .environment(\.loadsAuthorAvatars, false)

        let window = try DrawnWindow(list, size: CGSize(width: 393, height: 340), in: scheme)
        defer { window.close() }
        let bitmap = try await window.picture(named: "pr-list-rows-ticket-warning-\(scheme)")
        #expect(bitmap.width > 0 && bitmap.height > 0)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func unhydratedTicketInHeaderDrawsTappableAffordance(_ scheme: ColorScheme) async throws {
        let unhydrated = PRListTicket(key: "WEB-42", url: nil, found: nil)
        let invalid = PRListTicket(key: "not-a-key", url: nil, found: nil)

        func render(_ ticket: PRListTicket, named name: String) async throws -> Bitmap {
            let detail = try PRSamplePage.detail(tickets: [ticket])
            let (session, _) = try await PRSamplePage.session(detail)
            let view = NavigationStack {
                PRDescriptionView(session: session, detail: detail, showDiff: {}, reviewChanges: {})
                    .navigationTitle(session.label)
                    .inlineNavigationTitle()
            }
            .environment(\.loadsAuthorAvatars, false)
            let window = try DrawnWindow(view, size: Self.size, in: scheme)
            defer { window.close() }
            return try await window.picture(named: name)
        }

        let tappable = try await render(unhydrated, named: "pr-header-unhydrated-ticket-\(scheme)")
        let nonTappable = try await render(invalid, named: "pr-header-invalid-ticket-\(scheme)")
        try #require(tappable.width == nonTappable.width && tappable.height == nonTappable.height)
        // Trailing quarter of the header holds the `↗` openExternally affordance when openable.
        var trailingDiff = 0
        for row in 0 ..< (tappable.height / 2) {
            for col in (tappable.width * 3 / 4) ..< tappable.width
                where tappable[col, row].distance(to: nonTappable[col, row]) >= 24
            {
                trailingDiff += 1
            }
        }
        #expect(trailingDiff > 15, "unhydrated ticket draws trailing openExternally cue: \(trailingDiff) pixels")
    }
}
