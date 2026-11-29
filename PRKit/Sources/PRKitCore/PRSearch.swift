import Foundation

/// A PR's lifecycle state in the D1 search index.
public enum PRSearchState: String, Codable, Hashable, CaseIterable, Sendable {
    case open
    case merged
    case closed

    public var title: String {
        switch self {
        case .open: "Open"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }
}

/// Filter chips on the Search tab (`All`, `Open`, `Merged`, `Closed`).
public enum PRSearchFilter: String, CaseIterable, Hashable, Identifiable, Sendable {
    case all
    case open
    case merged
    case closed

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .all: "All"
        case .open: "Open"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }

    public var queryValue: String? {
        self == .all ? nil : rawValue
    }
}

/// One indexed PR returned by `GET /prs/search`.
public struct PRSearchItem: Codable, Hashable, Identifiable, Sendable {
    public let repo: String
    public let number: Int
    public let title: String
    public let state: PRSearchState
    public let author: String
    public let updatedAt: String

    public init(
        repo: String, number: Int, title: String, state: PRSearchState, author: String, updatedAt: String
    ) {
        self.repo = repo
        self.number = number
        self.title = title
        self.state = state
        self.author = author
        self.updatedAt = updatedAt
    }

    public var id: String {
        "\(repo)#\(number)"
    }

    public var ref: PullRequestRef {
        PullRequestRef(repo: repo, number: number)
    }

    public var updatedDate: Date? {
        ISO8601DateFormatter.prSearchFractional.date(from: updatedAt)
            ?? ISO8601DateFormatter.prSearchBasic.date(from: updatedAt)
    }

    private enum CodingKeys: String, CodingKey {
        case repo, number, title, state, author
        case updatedAt = "updated_at"
    }
}

/// Response payload from `GET /prs/search`.
public struct PRSearchResponse: Codable, Equatable, Sendable {
    public let items: [PRSearchItem]
    public let indexedCount: Int
    public let backfilledAt: Double?
    public let syncing: Bool
    public let rateLimitedUntil: Double?

    public init(
        items: [PRSearchItem], indexedCount: Int, backfilledAt: Double? = nil, syncing: Bool = false,
        rateLimitedUntil: Double? = nil
    ) {
        self.items = items
        self.indexedCount = indexedCount
        self.backfilledAt = backfilledAt
        self.syncing = syncing
        self.rateLimitedUntil = rateLimitedUntil
    }

    private enum CodingKeys: String, CodingKey {
        case items, syncing
        case indexedCount = "indexed_count"
        case backfilledAt = "backfilled_at"
        case rateLimitedUntil = "rate_limited_until"
    }
}

/// Response payload from `POST /prs/search/sync`.
public struct PRSearchSyncResponse: Codable, Equatable, Sendable {
    public let synced: Int
    public let indexedCount: Int
    public let backfilledAt: Double?
    public let rateLimitedUntil: Double?

    public init(synced: Int, indexedCount: Int, backfilledAt: Double? = nil, rateLimitedUntil: Double? = nil) {
        self.synced = synced
        self.indexedCount = indexedCount
        self.backfilledAt = backfilledAt
        self.rateLimitedUntil = rateLimitedUntil
    }

    private enum CodingKeys: String, CodingKey {
        case synced
        case indexedCount = "indexed_count"
        case backfilledAt = "backfilled_at"
        case rateLimitedUntil = "rate_limited_until"
    }
}

private extension ISO8601DateFormatter {
    nonisolated(unsafe) static let prSearchFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) static let prSearchBasic: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
