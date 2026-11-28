import Foundation

/// One rule selecting which repo labels appear directly as one-tap checkboxes on a PR's page.
/// Exact rules match a single label name (case-insensitively); prefix rules match any label starting with `pattern`.
public struct PRQuickLabelRule: Codable, Hashable, Identifiable, Sendable {
    public enum Match: String, Codable, Hashable, CaseIterable, Identifiable, Sendable {
        case exact
        case prefix

        public var id: Self {
            self
        }

        public var title: String {
            switch self {
            case .exact: "Exact"
            case .prefix: "Prefix"
            }
        }
    }

    public let match: Match
    public let pattern: String

    public var id: String {
        "\(match.rawValue):\(pattern.lowercased())"
    }

    /// How the rule reads in Settings: `auto-merge` for an exact name, `bot:*` for a prefix.
    public var displayText: String {
        match == .prefix ? "\(pattern)*" : pattern
    }

    /// Normalizes whitespace and treats a trailing `*` as a prefix rule even when `match` is `.exact`.
    /// Returns `nil` when the resulting pattern is empty.
    public init?(match: Match = .exact, pattern: String) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        let hasWildcard = trimmed.hasSuffix("*")
        let resolvedMatch: Match = match == .prefix || hasWildcard ? .prefix : .exact
        var cleaned = trimmed
        if resolvedMatch == .prefix {
            while cleaned.hasSuffix("*") {
                cleaned.removeLast()
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else {
            return nil
        }
        self.match = resolvedMatch
        self.pattern = cleaned
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let match = try container.decode(Match.self, forKey: .match)
        let pattern = try container.decode(String.self, forKey: .pattern)
        guard let normalized = PRQuickLabelRule(match: match, pattern: pattern) else {
            throw DecodingError.dataCorruptedError(
                forKey: .pattern, in: container, debugDescription: "Quick label pattern cannot be empty."
            )
        }
        self = normalized
    }

    public func matches(_ labelName: String) -> Bool {
        switch match {
        case .exact:
            labelName.caseInsensitiveCompare(pattern) == .orderedSame
        case .prefix:
            labelName.lowercased().hasPrefix(pattern.lowercased())
        }
    }

    private enum CodingKeys: String, CodingKey {
        case match, pattern
    }
}

/// The device's configured Quick Labels rules, kept as JSON under `storageKey`. Empty by default.
public struct PRQuickLabels: Hashable, Sendable, RawRepresentable {
    public static let storageKey = "prkit.quickLabels"
    public static let empty = PRQuickLabels(rules: [])

    public let rules: [PRQuickLabelRule]

    public var isEmpty: Bool {
        rules.isEmpty
    }

    /// Deduplicates rules by case-insensitive identity while preserving insertion order.
    public init(rules: [PRQuickLabelRule]) {
        var seen: Set<String> = []
        var unique: [PRQuickLabelRule] = []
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
        guard let decoded = try? JSONDecoder().decode([PRQuickLabelRule].self, from: Data(trimmed.utf8)) else {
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

    /// Parses a comma-separated list of rules (e.g. `"auto-merge, bot:*, needs-qa"`).
    public static func parseList(_ text: String) -> PRQuickLabels {
        let parsed = text.split(separator: ",").compactMap { PRQuickLabelRule(pattern: String($0)) }
        return PRQuickLabels(rules: parsed)
    }

    public func matches(_ labelName: String) -> Bool {
        rules.contains { $0.matches(labelName) }
    }

    /// The exact-match rule for `labelName`, if one is configured.
    public func exactRule(for labelName: String) -> PRQuickLabelRule? {
        rules.first { $0.match == .exact && $0.pattern.caseInsensitiveCompare(labelName) == .orderedSame }
    }

    public func adding(_ rule: PRQuickLabelRule) -> PRQuickLabels {
        PRQuickLabels(rules: rules + [rule])
    }

    public func removing(_ rule: PRQuickLabelRule) -> PRQuickLabels {
        PRQuickLabels(rules: rules.filter { $0.id != rule.id })
    }

    /// Adds an exact rule for `labelName`, or removes it if one already exists.
    public func togglingExact(_ labelName: String) -> PRQuickLabels {
        if let existing = exactRule(for: labelName) {
            return removing(existing)
        }
        guard let rule = PRQuickLabelRule(match: .exact, pattern: labelName) else {
            return self
        }
        return adding(rule)
    }

    public static func load(from store: any PRKeyValueStore) -> PRQuickLabels {
        (store.object(forKey: storageKey) as? String).flatMap(PRQuickLabels.init(rawValue:)) ?? .empty
    }

    public func save(to store: any PRKeyValueStore) {
        store.set(rawValue, forKey: Self.storageKey)
    }
}

/// A label observed across the user's repositories, kept so Settings can offer one-tap quick-add.
public struct PRSeenLabel: Codable, Hashable, Identifiable, Sendable {
    public let name: String
    /// Six hex digits, no `#`, as GitHub sends it.
    public let color: String

    public var id: String {
        name.lowercased()
    }

    public init(name: String, color: String) {
        self.name = name
        self.color = color
    }
}

/// Recently seen repository labels, kept sorted and deduplicated under `storageKey`.
public struct PRSeenLabels: Hashable, Sendable, RawRepresentable {
    public static let storageKey = "prkit.seenLabels"
    public static let empty = PRSeenLabels(labels: [])
    public static let limit = 200

    public let labels: [PRSeenLabel]

    public var isEmpty: Bool {
        labels.isEmpty
    }

    public init(labels: [PRSeenLabel]) {
        var byKey: [String: PRSeenLabel] = [:]
        for label in labels {
            let trimmed = label.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                continue
            }
            let key = trimmed.lowercased()
            if let existing = byKey[key] {
                if existing.color.isEmpty, !label.color.isEmpty {
                    byKey[key] = PRSeenLabel(name: existing.name, color: label.color)
                }
            } else {
                byKey[key] = PRSeenLabel(name: trimmed, color: label.color)
            }
        }
        let sorted = byKey.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        self.labels = Array(sorted.prefix(Self.limit))
    }

    public init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            self = .empty
            return
        }
        guard let decoded = try? JSONDecoder().decode([PRSeenLabel].self, from: Data(trimmed.utf8)) else {
            return nil
        }
        self.init(labels: decoded)
    }

    public var rawValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(labels) else {
            return "[]"
        }
        return String(decoding: data, as: UTF8.self)
    }

    public func merged(with incoming: [PRSeenLabel]) -> PRSeenLabels {
        // Put incoming first so a fresh color replaces a blank one while preserving canonical names.
        var byKey: [String: PRSeenLabel] = [:]
        for label in labels {
            byKey[label.id] = label
        }
        for label in incoming {
            let trimmed = label.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                continue
            }
            let key = trimmed.lowercased()
            if let existing = byKey[key] {
                let color = label.color.isEmpty ? existing.color : label.color
                byKey[key] = PRSeenLabel(name: existing.name, color: color)
            } else {
                byKey[key] = PRSeenLabel(name: trimmed, color: label.color)
            }
        }
        return PRSeenLabels(labels: Array(byKey.values))
    }

    public func color(for labelName: String) -> String? {
        let color = labels.first { $0.name.caseInsensitiveCompare(labelName) == .orderedSame }?.color
        return color?.isEmpty == false ? color : nil
    }

    public static func load(from store: any PRKeyValueStore) -> PRSeenLabels {
        (store.object(forKey: storageKey) as? String).flatMap(PRSeenLabels.init(rawValue:)) ?? .empty
    }

    public func save(to store: any PRKeyValueStore) {
        store.set(rawValue, forKey: Self.storageKey)
    }
}
