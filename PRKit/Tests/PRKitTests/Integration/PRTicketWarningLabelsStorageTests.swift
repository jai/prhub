import Foundation
@testable import PRKit
import PRKitCore
import SwiftUI
import Testing

@MainActor
struct PRTicketWarningLabelsStorageTests {
    private let preferences = TestPreferences()

    @Test func warningLabelsDefaultToEmptyAndPersistInUserDefaults() {
        let defaults = preferences.defaults
        #expect(AppStorage(ticketWarningLabelsIn: defaults).wrappedValue == .empty)

        let configured = PRTicketWarningLabels.parseList("not-ready, =blocked")
        AppStorage(ticketWarningLabelsIn: defaults).wrappedValue = configured
        #expect(AppStorage(ticketWarningLabelsIn: defaults).wrappedValue == configured)
        #expect(PRTicketWarningLabels.load(from: defaults) == configured)

        // Corrupt stored value falls back cleanly to empty.
        defaults.set("{not-an-array", forKey: PRTicketWarningLabels.storageKey)
        #expect(AppStorage(ticketWarningLabelsIn: defaults).wrappedValue == .empty)
    }

    @Test func seenTicketLabelsDefaultToEmptyAndPersistInUserDefaults() {
        let defaults = preferences.defaults
        #expect(AppStorage(seenTicketLabelsIn: defaults).wrappedValue == .empty)

        let seen = PRSeenTicketLabels(labels: ["not-ready", "blocked", "NOT-READY"])
        AppStorage(seenTicketLabelsIn: defaults).wrappedValue = seen
        #expect(AppStorage(seenTicketLabelsIn: defaults).wrappedValue == seen)
        #expect(PRSeenTicketLabels.load(from: defaults).labels == ["blocked", "not-ready"])
    }
}
