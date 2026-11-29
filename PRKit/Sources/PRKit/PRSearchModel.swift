import Foundation
import Observation
import PRKitCore

/// Drives the Search tab on iOS and macOS: debounced queries against `GET /prs/search` (D1 FTS5) and manual
/// rate-limit-aware backfill (`POST /prs/search/sync`), or offline local filtering when running on sample PRs.
@MainActor
@Observable
public final class PRSearchModel {
    public var query = ""
    public var filter: PRSearchFilter = .all
    public private(set) var items: [PRSearchItem] = []
    public private(set) var indexedCount = 0
    public private(set) var backfilledAt: Date?
    public private(set) var isLoading = false
    public private(set) var isSyncing = false
    public private(set) var rateLimitedUntil: Date?
    public private(set) var errorMessage: String?
    public private(set) var hasLoadedOnce = false

    @ObservationIgnored private let client: PRViewerClient
    @ObservationIgnored private let sampleItems: [PRSearchItem]?
    @ObservationIgnored private let debounceDuration: Duration
    @ObservationIgnored private var pendingTask: Task<Void, Never>?

    public init(
        client: PRViewerClient, samples: PRSampleSet? = nil, debounceDuration: Duration = .milliseconds(220)
    ) {
        self.client = client
        sampleItems = samples.map(Self.items(from:))
        self.debounceDuration = debounceDuration
    }

    /// Loads the initial recent indexed PRs the first time the search screen appears.
    public func loadIfNeeded() async {
        guard !hasLoadedOnce else {
            return
        }
        await searchNow()
    }

    /// Cancels any in-flight debounced search and runs a new one after `debounceDuration`.
    public func scheduleSearch() {
        pendingTask?.cancel()
        if sampleItems != nil {
            applySampleSearch()
            return
        }
        let delay = debounceDuration
        pendingTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self else {
                return
            }
            await self.searchNow()
        }
    }

    /// Immediately queries the Worker's D1 FTS5 index (or sample data).
    public func searchNow() async {
        pendingTask?.cancel()
        pendingTask = nil
        if sampleItems != nil {
            applySampleSearch()
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            let response = try await client.searchPullRequests(query: query, state: filter)
            items = response.items
            indexedCount = response.indexedCount
            backfilledAt = response.backfilledAt.map { Date(timeIntervalSince1970: $0 / 1000) }
            isSyncing = response.syncing
            rateLimitedUntil = response.rateLimitedUntil.map { Date(timeIntervalSince1970: $0 / 1000) }
            hasLoadedOnce = true
        } catch is CancellationError {
            // Superseded by a newer keystroke.
        } catch {
            errorMessage = error.localizedDescription
            hasLoadedOnce = true
        }
        isLoading = false
    }

    /// Triggers a rate-limit-aware historical backfill on the Worker, then refreshes the current query.
    public func syncIndex() async {
        if sampleItems != nil {
            applySampleSearch()
            return
        }
        guard !isSyncing else {
            return
        }
        isSyncing = true
        errorMessage = nil
        do {
            let result = try await client.syncPullRequestSearch(force: true)
            indexedCount = result.indexedCount
            backfilledAt = result.backfilledAt.map { Date(timeIntervalSince1970: $0 / 1000) }
            rateLimitedUntil = result.rateLimitedUntil.map { Date(timeIntervalSince1970: $0 / 1000) }
            isSyncing = false
            await searchNow()
        } catch is CancellationError {
            isSyncing = false
        } catch {
            errorMessage = error.localizedDescription
            isSyncing = false
        }
    }

    public func clear() {
        query = ""
        scheduleSearch()
    }

    /// Converts sample open & merged PRs into `PRSearchItem` rows for offline sample mode and UI tests.
    public static func items(from sampleSet: PRSampleSet) -> [PRSearchItem] {
        var byID: [String: PRSearchItem] = [:]
        for sample in sampleSet.samples {
            let row = sample.row
            let item = PRSearchItem(
                repo: row.repo, number: row.number, title: row.title, state: .open,
                author: row.status?.author ?? "octocat", updatedAt: "2026-11-29T05:00:00Z"
            )
            byID[item.id] = item
        }
        for row in sampleSet.mergedReviewed + sampleSet.mergedMine {
            let item = PRSearchItem(
                repo: row.repo, number: row.number, title: row.title, state: .merged,
                author: row.status?.author ?? "octocat",
                updatedAt: row.status?.mergedAt ?? "2026-11-28T12:00:00Z"
            )
            byID[item.id] = item
        }
        return byID.values.sorted { left, right in
            if left.updatedAt != right.updatedAt {
                return left.updatedAt > right.updatedAt
            }
            return left.number > right.number
        }
    }

    private func applySampleSearch() {
        let all = sampleItems ?? []
        let filteredByState: [PRSearchItem] = switch filter {
        case .all: all
        case .open: all.filter { $0.state == .open }
        case .merged: all.filter { $0.state == .merged }
        case .closed: all.filter { $0.state == .closed }
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            items = filteredByState
        } else if let number = Self.exactPRNumber(in: trimmed) {
            items = filteredByState.filter { $0.number == number }
        } else {
            let words = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            items = filteredByState.filter { item in
                let haystack = "\(item.title) \(item.repo) \(item.author) #\(item.number)".lowercased()
                return words.allSatisfy { haystack.contains($0) }
            }
        }
        indexedCount = all.count
        isLoading = false
        isSyncing = false
        errorMessage = nil
        hasLoadedOnce = true
    }

    private static func exactPRNumber(in text: String) -> Int? {
        let stripped = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard !stripped.isEmpty, stripped.allSatisfy(\.isNumber) else {
            return nil
        }
        return Int(stripped)
    }
}
