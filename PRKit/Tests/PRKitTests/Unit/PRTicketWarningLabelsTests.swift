import DurableNetworking
import Foundation
@testable import PRKit
import PRKitCore
import PRKitTestSupport
import Testing

/// Ticket Warning Labels: rule normalization/matching, persistence in `PRKeyValueStore`, seen ticket labels, and
/// ticket warning evaluation & VoiceOver output.
@MainActor
struct PRTicketWarningLabelsTests {
    @Test func containsAndExactRulesNormalizeAndMatchCaseInsensitively() throws {
        let contains = try #require(PRTicketWarningRule(match: .contains, pattern: "  not ready  "))
        #expect(contains.match == .contains && contains.pattern == "not ready" && contains.displayText == "not ready")
        #expect(contains.matches("Not Ready"))
        #expect(contains.matches("🚫 NOT READY"))
        #expect(contains.matches("still not ready yet"))
        #expect(!contains.matches("ready"))

        let exact = try #require(PRTicketWarningRule(match: .exact, pattern: " blocked "))
        #expect(exact.match == .exact && exact.pattern == "blocked" && exact.displayText == "blocked")
        #expect(exact.matches("blocked") && exact.matches("BLOCKED"))
        #expect(!exact.matches("unblocked") && !exact.matches("blocked-by-api"))

        #expect(PRTicketWarningRule(match: .contains, pattern: "   ") == nil)
        #expect(PRTicketWarningRule(match: .exact, pattern: "\n\t") == nil)
    }

    @Test func warningLabelsDeduplicateParseToggleAndRoundTrip() throws {
        let notReady = try #require(PRTicketWarningRule(match: .contains, pattern: "not-ready"))
        let notReadyUpper = try #require(PRTicketWarningRule(match: .contains, pattern: "NOT-READY"))
        let blocked = try #require(PRTicketWarningRule(match: .exact, pattern: "blocked"))

        let configured = PRTicketWarningLabels(rules: [notReady, notReadyUpper, blocked])
        #expect(configured.rules == [notReady, blocked])
        #expect(configured.matches("not-ready") && configured.matches("blocked") && !configured.matches("unblocked"))
        #expect(configured.exactRule(for: "BLOCKED") == blocked)
        #expect(configured.exactRule(for: "not-ready") == nil)

        let roundTripped = try #require(PRTicketWarningLabels(rawValue: configured.rawValue))
        #expect(roundTripped == configured)
        #expect(PRTicketWarningLabels(rawValue: "") == .empty)
        #expect(PRTicketWarningLabels(rawValue: "not json") == nil)

        let store = InMemoryKeyValueStore()
        #expect(PRTicketWarningLabels.load(from: store) == .empty)
        configured.save(to: store)
        #expect(PRTicketWarningLabels.load(from: store) == configured)

        let toggledOff = configured.togglingExact("BLOCKED")
        #expect(toggledOff.rules == [notReady])
        let toggledOn = toggledOff.togglingExact("needs-spec")
        #expect(toggledOn.exactRule(for: "needs-spec") != nil)

        let parsed = PRTicketWarningLabels.parseList("not-ready, =blocked, , needs spec")
        #expect(parsed.rules.map(\.id) == ["contains:not-ready", "exact:blocked", "contains:needs spec"])
    }

    @Test func ticketMatchingPreservesOrderIgnoresUnfoundAndSpeaksWarnings() {
        let rules = PRTicketWarningLabels.parseList("not-ready, =blocked")
        let found = PRListTicket(
            key: "WEB-31", url: "https://linear.app/acme/issue/WEB-31", title: "Retry checkout",
            state: "In Review", stateType: "started", assignee: "Alex Doe",
            labels: ["checkout", "not-ready", "NOT-READY", "unblocked", "blocked"], found: true
        )
        let matched = found.matchingWarningLabels(using: rules)
        #expect(matched == ["not-ready", "blocked"])
        #expect(
            found.spokenLine(warningLabels: matched)
                == "Linear ticket WEB-31, Warning: not-ready, blocked, Retry checkout, assigned to Alex Doe, In Review"
        )
        #expect(
            found.spokenLine == "Linear ticket WEB-31, Retry checkout, assigned to Alex Doe, In Review",
            "no warning prefix when nothing matches"
        )

        let unresolved = PRListTicket(key: "WEB-32", labels: ["not-ready"], found: nil)
        let missing = PRListTicket(key: "WEB-33", labels: ["not-ready"], found: false)
        #expect(unresolved.matchingWarningLabels(using: rules).isEmpty)
        #expect(missing.matchingWarningLabels(using: rules).isEmpty)
        #expect(found.matchingWarningLabels(using: .empty).isEmpty)
    }

    @Test func seenTicketLabelsMergeSortDeduplicateAndClearOnForget() {
        let store = InMemoryKeyValueStore()
        let client = PRViewerClient(access: .offline, transport: UnexpectedTransport())
        let model = PRsModel(client: client, storage: .inMemory(settings: store), network: PRNetwork(isOnline: true))

        let first = PRListTicket(key: "WEB-31", labels: ["not-ready", "checkout"], found: true)
        let second = PRListTicket(key: "API-88", labels: ["NOT-READY", "blocked", "   "], found: true)
        model.recordSeenTicketLabels([first, second])

        let saved = PRSeenTicketLabels.load(from: store)
        #expect(saved.labels == ["blocked", "checkout", "not-ready"])

        model.forgetEverything()
        #expect(PRSeenTicketLabels.load(from: store).isEmpty)
    }
}
