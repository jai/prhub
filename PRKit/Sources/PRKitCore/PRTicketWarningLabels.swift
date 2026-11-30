import Foundation

/// One rule flagging Linear tickets whose labels indicate the ticket needs attention (e.g. `not-ready`, `blocked`).
/// Contains rules match any label containing `pattern` (case-insensitively), so a plain phrase catches emoji-prefixed
/// or compound Linear labels; exact rules match a single label name (case-insensitively).
public struct PRTicketWarningRule: Codable, Hashable, Identifiable, Sendable {
    public enum Match: String, Codable, Hashable, CaseIterable, Identifiable, Sendable {
        case contains
        case exact

        public var id: Self {
            self
        }

        public var title: String {
            switch self {
            case .contains: "Contains"
            case .exact: "Exact"
            }
        }
    }

    public let match: Match
    public let pattern: String

    public var id: String {
        "\(match.rawValue):\(pattern.lowercased())"
    }

    /// How the rule reads in Settings.
    public var displayText: String {
        pattern
    }

    /// Trims surrounding whitespace; returns `nil` when empty.
    public init?(match: Match = .contains, pattern: String) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        self.match = match
        self.pattern = trimmed
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let match = try container.decode(Match.self, forKey: .match)
        let pattern = try container.decode(String.self, forKey: .pattern)
        guard let normalized = PRTicketWarningRule(match: match, pattern: pattern) else {
            throw DecodingError.dataCorruptedError(
                forKey: .pattern, in: container, debugDescription: "Ticket warning pattern cannot be empty."
            )
        }
        self = normalized
    }

    public func matches(_ labelName: String) -> Bool {
        switch match {
        case .contains:
            labelName.localizedCaseInsensitiveContains(pattern)
        case .exact:
            labelName.caseInsensitiveCompare(pattern) == .orderedSame
        }
    }

    private enum CodingKeys: String, CodingKey {
        case match, pattern
    }
}

/// The device's configured Ticket Warning Labels rules, kept as JSON under `storageKey`. Empty by default so no
/// team-specific conventions are built into the app.
public struct PRTicketWarningLabels: Hashable, Sendable, RawRepresentable {
    public static let storageKey = "prkit.ticketWarningLabels"
    public static let empty = PRTicketWarningLabels(rules: [])

    public let rules: [PRTicketWarningRule]

    public var isEmpty: Bool {
        rules.isEmpty
    }

    /// Deduplicates rules by case-insensitive identity while preserving insertion order.
    public init(rules: [PRTicketWarningRule]) {
        var seen: Set<String> = []
        var unique: [PRTicketWarningRule] = []
        for rule in rules where seen.insert(rule.id).inserted {
            unique.append(rule)
        }
        self.rules = unique
    }

    public init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            self = .empty
            return
        }
        guard let decoded = try? JSONDecoder().decode([PRTicketWarningRule].self, from: Data(trimmed.utf8)) else {
            return nil
        }
        self.init(rules: decoded)
    }

    public var rawValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(rules) else {
            return "[]"
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Parses a comma-separated list of rules (e.g. `"not-ready, =blocked"`). A leading `=` creates an exact rule;
    /// anything else creates a contains rule.
    public static func parseList(_ text: String) -> PRTicketWarningLabels {
        let parsed: [PRTicketWarningRule] = text.split(separator: ",").compactMap { entry in
            let trimmed = String(entry).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("=") {
                return PRTicketWarningRule(match: .exact, pattern: String(trimmed.dropFirst()))
            }
            return PRTicketWarningRule(match: .contains, pattern: trimmed)
        }
        return PRTicketWarningLabels(rules: parsed)
    }

    public func matches(_ labelName: String) -> Bool {
        rules.contains { $0.matches(labelName) }
    }

    /// Every label in `labels` matching at least one rule, in Linear's order and deduplicated case-insensitively.
    public func matchingLabels(in labels: [String]) -> [String] {
        guard !rules.isEmpty, !labels.isEmpty else {
            return []
        }
        var seen: Set<String> = []
        var matched: [String] = []
        for label in labels {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, matches(trimmed), seen.insert(trimmed.lowercased()).inserted else {
                continue
            }
            matched.append(trimmed)
        }
        return matched
    }

    /// The exact-match rule for `labelName`, if one is configured.
    public func exactRule(for labelName: String) -> PRTicketWarningRule? {
        rules.first { $0.match == .exact && $0.pattern.caseInsensitiveCompare(labelName) == .orderedSame }
    }

    public func adding(_ rule: PRTicketWarningRule) -> PRTicketWarningLabels {
        PRTicketWarningLabels(rules: rules + [rule])
    }

    public func removing(_ rule: PRTicketWarningRule) -> PRTicketWarningLabels {
        PRTicketWarningLabels(rules: rules.filter { $0.id != rule.id })
    }

    /// Adds an exact rule for `labelName`, or removes it if one already exists.
    public func togglingExact(_ labelName: String) -> PRTicketWarningLabels {
        if let existing = exactRule(for: labelName) {
            return removing(existing)
        }
        guard let rule = PRTicketWarningRule(match: .exact, pattern: labelName) else {
            return self
        }
        return adding(rule)
    }

    public static func load(from store: any PRKeyValueStore) -> PRTicketWarningLabels {
        (store.object(forKey: storageKey) as? String).flatMap(PRTicketWarningLabels.init(rawValue:)) ?? .empty
    }

    public func save(to store: any PRKeyValueStore) {
        store.set(rawValue, forKey: Self.storageKey)
    }
}

/// Recently seen Linear ticket labels, kept sorted and deduplicated under `storageKey` so Settings can offer one-tap
/// quick-add without typing exact names or emoji prefixes.
public struct PRSeenTicketLabels: Hashable, Sendable, RawRepresentable {
    public static let storageKey = "prkit.seenTicketLabels"
    public static let empty = PRSeenTicketLabels(labels: [])
    public static let limit = 200

    public let labels: [String]

    public var isEmpty: Bool {
        labels.isEmpty
    }

    public init(labels: [String]) {
        var byKey: [String: String] = [:]
        for label in labels {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                continue
            }
            let key = trimmed.lowercased()
            if byKey[key] == nil {
                byKey[key] = trimmed
            }
        }
        let sorted = byKey.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        self.labels = Array(sorted.prefix(Self.limit))
    }

    public init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            self = .empty
            return
        }
        guard let decoded = try? JSONDecoder().decode([String].self, from: Data(trimmed.utf8)) else {
            return nil
        }
        self.init(labels: decoded)
    }

    public var rawValue: String {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(labels) else {
            return "[]"
        }
        return String(decoding: data, as: UTF8.self)
    }

    public func merged(with incoming: [String]) -> PRSeenTicketLabels {
        PRSeenTicketLabels(labels: labels + incoming)
    }

    public static func load(from store: any PRKeyValueStore) -> PRSeenTicketLabels {
        (store.object(forKey: storageKey) as? String).flatMap(PRSeenTicketLabels.init(rawValue:)) ?? .empty
    }

    public func save(to store: any PRKeyValueStore) {
        store.set(rawValue, forKey: Self.storageKey)
    }
}
