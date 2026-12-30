import Foundation

/// Outcome of the Worker's AI check on whether a PR's updates addressed the viewer's standing change request.
public enum PRChangeRequestVerdict: String, Codable, Hashable, Sendable {
    case addressed
    case partlyFixed = "partly_fixed"
    case notAddressed = "not_addressed"
    case unclear

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unclear
    }

    /// Plain, scannable wording used on both the PR list box and detail card.
    public var label: String {
        switch self {
        case .addressed: "Changes addressed"
        case .partlyFixed: "Partly fixed"
        case .notAddressed: "Not addressed"
        case .unclear: "Could not determine"
        }
    }
}

/// Compact lifecycle + verdict summary carried directly on a `PullRequestRow` so the PR list renders without extra fetches.
public struct PRChangeRequestCheckSummary: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Hashable, Sendable {
        case checking
        case ready
        case failed

        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .failed
        }
    }

    public let status: Status
    public let verdict: PRChangeRequestVerdict?
    public let summary: String?
    public let checkedAt: String?
    public let error: String?

    public init(
        status: Status, verdict: PRChangeRequestVerdict? = nil, summary: String? = nil,
        checkedAt: String? = nil, error: String? = nil
    ) {
        self.status = status
        self.verdict = verdict
        self.summary = summary
        self.checkedAt = checkedAt
        self.error = error
    }

    public var checkedDate: Date? {
        checkedAt.flatMap { try? Date($0, strategy: .iso8601) }
    }
}

/// Viewer's standing `CHANGES_REQUESTED` state on an open PR, including re-request metadata and the latest AI check summary.
public struct PRChangeRequestInfo: Codable, Hashable, Sendable {
    public let requestedAt: String?
    public let reRequested: Bool
    public let reRequestedAt: String?
    public let checkKey: String?
    public var check: PRChangeRequestCheckSummary?

    public init(
        requestedAt: String? = nil, reRequested: Bool, reRequestedAt: String? = nil,
        checkKey: String? = nil, check: PRChangeRequestCheckSummary? = nil
    ) {
        self.requestedAt = requestedAt
        self.reRequested = reRequested
        self.reRequestedAt = reRequestedAt
        self.checkKey = checkKey
        self.check = check
    }

    public var requestedDate: Date? {
        requestedAt.flatMap { try? Date($0, strategy: .iso8601) }
    }

    public var reRequestedDate: Date? {
        reRequestedAt.flatMap { try? Date($0, strategy: .iso8601) }
    }

    public func with(check: PRChangeRequestCheckSummary?) -> PRChangeRequestInfo {
        PRChangeRequestInfo(
            requestedAt: requestedAt, reRequested: reRequested, reRequestedAt: reRequestedAt,
            checkKey: checkKey, check: check
        )
    }
}

/// Full structured AI check result returned by `GET /prs/:owner/:repo/:n/change-request-check`.
public struct PRChangeRequestCheck: Codable, Hashable, Sendable {
    public enum ItemStatus: String, Codable, Hashable, Sendable {
        case fixed
        case replied
        case open
        case unclear

        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .unclear
        }

        public var label: String {
            switch self {
            case .fixed: "Fixed"
            case .replied: "Replied"
            case .open: "Still open"
            case .unclear: "Unclear"
            }
        }
    }

    public struct Item: Codable, Hashable, Sendable {
        public let point: String
        public let status: ItemStatus
        public let note: String

        public init(point: String, status: ItemStatus, note: String) {
            self.point = point
            self.status = status
            self.note = note
        }
    }

    public let verdict: PRChangeRequestVerdict
    public let summary: String
    public let items: [Item]
    public let checkedAt: String
    public let head: String
    public let checkKey: String
    public let requestedChangesAt: String?
    public let reRequestedAt: String?

    public init(
        summary: String, items: [Item], checkedAt: String,
        head: String, checkKey: String, requestedChangesAt: String? = nil, reRequestedAt: String? = nil
    ) {
        let outcome = Self.verdict(for: items)
        verdict = outcome
        self.summary = Self.summary(summary, for: outcome)
        self.items = items
        self.checkedAt = checkedAt
        self.head = head
        self.checkKey = checkKey
        self.requestedChangesAt = requestedChangesAt
        self.reRequestedAt = reRequestedAt
    }

    /// Full checks can predate point-based verdicts, including checks stored offline.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            summary: values.decode(String.self, forKey: .summary),
            items: values.decode([Item].self, forKey: .items),
            checkedAt: values.decode(String.self, forKey: .checkedAt),
            head: values.decode(String.self, forKey: .head),
            checkKey: values.decode(String.self, forKey: .checkKey),
            requestedChangesAt: values.decodeIfPresent(String.self, forKey: .requestedChangesAt),
            reRequestedAt: values.decodeIfPresent(String.self, forKey: .reRequestedAt)
        )
    }

    private static func verdict(for items: [Item]) -> PRChangeRequestVerdict {
        guard !items.allSatisfy({ $0.status == .unclear }) else { return .unclear }
        if items.allSatisfy({ $0.status == .fixed }) {
            return .addressed
        }
        return items.contains { $0.status == .fixed } ? .partlyFixed : .notAddressed
    }

    /// Only replace the worker's stock text. A specific explanation may still be useful after a verdict changes.
    private static func summary(_ text: String, for verdict: PRChangeRequestVerdict) -> String {
        let defaults: [PRChangeRequestVerdict: String] = [
            .addressed: "All requested changes were addressed.",
            .partlyFixed: "Some requested changes were addressed.",
            .notAddressed: "One or more requested changes remain unaddressed.",
            .unclear: "Could not determine whether the requested changes were addressed.",
        ]
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || defaults.values.contains(trimmed) else { return trimmed }
        return defaults[verdict] ?? trimmed
    }

    public var checkedDate: Date? {
        try? Date(checkedAt, strategy: .iso8601)
    }

    /// Compact summary written back onto the PR list row once this check finishes.
    public var summaryRow: PRChangeRequestCheckSummary {
        PRChangeRequestCheckSummary(status: .ready, verdict: verdict, summary: summary, checkedAt: checkedAt)
    }
}
