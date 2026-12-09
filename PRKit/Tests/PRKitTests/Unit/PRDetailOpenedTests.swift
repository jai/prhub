import Foundation
@testable import PRKit
import PRKitTestSupport
import Testing

/// When a PR was opened, as its page's header says it (Jai's feedback, 2026-11-26: the PR did not say).
struct PRDetailOpenedTests {
    private func detail(createdAt: String?) throws -> PullRequestDetail {
        var payload = PRTestPayload.detail()
        if let createdAt {
            payload = "{\"createdAt\":\"\(createdAt)\"," + payload.dropFirst()
        }
        return try PullRequestDetail.decode(Data(payload.utf8))
    }

    @Test func aPRSaysHowLongAgoItWasOpened() throws {
        let detail = try detail(createdAt: "2026-11-23T07:02:00Z")
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-26T09:00:00Z"))
        let opened = try #require(detail.opened(now: now))
        #expect(opened.hasPrefix("opened "))
        #expect(opened.contains("3"), "three days before now: \(opened)")
        #expect(opened != detail.opened(now: now.addingTimeInterval(30 * 86400)), "it is told from now")
        #expect(detail.openedInFull?.contains("2026") == true, "the whole date names its year")
    }

    @Test func aDetailStoredBeforeTheWorkerSaidWhenSaysNothing() throws {
        let detail = try detail(createdAt: nil)
        #expect(detail.createdAt == nil)
        #expect(detail.opened() == nil)
        #expect(detail.openedInFull == nil)
    }

    @Test func openedUsesCompactAbbreviatedFormatAcrossAgesAndRespectsLocaleAndTimeZone() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let createdAt = try #require(ISO8601DateFormatter().date(from: "2025-12-26T09:00:00Z"))
        let detail = try detail(createdAt: "2025-12-26T09:00:00Z")

        let offsets: [TimeInterval] = [
            45,
            59 * 60,
            23 * 3600,
            3 * 86400,
            21 * 86400,
            335 * 86400,
            2 * 365 * 86400,
        ]
        for offset in offsets {
            let now = createdAt.addingTimeInterval(offset)
            let formatted = try #require(detail.opened(now: now, locale: locale, calendar: calendar))
            #expect(formatted.hasPrefix("opened "))
            #expect(formatted.count <= 24, "compact relative opened label stays short: \(formatted)")
        }

        let utcFull = try #require(detail.openedInFull(locale: locale, calendar: calendar, timeZone: .gmt))
        #expect(utcFull.contains("2025"), "full date in UTC includes year: \(utcFull)")
    }
}
