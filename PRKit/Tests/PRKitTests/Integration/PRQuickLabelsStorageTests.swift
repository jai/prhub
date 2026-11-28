import Foundation
@testable import PRKit
import PRKitCore
import SwiftUI
import Testing

@MainActor
struct PRQuickLabelsStorageTests {
    private let preferences = TestPreferences()

    @Test func quickLabelsDefaultToEmptyAndPersistInUserDefaults() {
        let defaults = preferences.defaults
        #expect(AppStorage(quickLabelsIn: defaults).wrappedValue == .empty)

        let configured = PRQuickLabels.parseList("auto-merge, bot:*, needs-qa")
        AppStorage(quickLabelsIn: defaults).wrappedValue = configured
        #expect(AppStorage(quickLabelsIn: defaults).wrappedValue == configured)
        #expect(PRQuickLabels.load(from: defaults) == configured)

        // Corrupt stored value falls back cleanly to empty.
        defaults.set("{not-an-array", forKey: PRQuickLabels.storageKey)
        #expect(AppStorage(quickLabelsIn: defaults).wrappedValue == .empty)
    }

    @Test func seenLabelsDefaultToEmptyAndPersistInUserDefaults() {
        let defaults = preferences.defaults
        #expect(AppStorage(seenLabelsIn: defaults).wrappedValue == .empty)

        let seen = PRSeenLabels(labels: [
            PRSeenLabel(name: "needs-qa", color: "5319e7"),
            PRSeenLabel(name: "auto-merge", color: "0e8a16"),
        ])
        AppStorage(seenLabelsIn: defaults).wrappedValue = seen
        #expect(AppStorage(seenLabelsIn: defaults).wrappedValue == seen)
        #expect(PRSeenLabels.load(from: defaults).labels.map(\.name) == ["auto-merge", "needs-qa"])
    }
}
