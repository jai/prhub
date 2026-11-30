import Foundation

/// A model and reasoning effort pair (`worker/src/models.ts`, `ModelChoice`).
public struct PRAIModelChoice: Codable, Equatable, Hashable, Sendable {
    public var model: String
    public var effort: String?

    public init(model: String, effort: String? = nil) {
        self.model = model
        self.effort = effort
    }
}

/// What a Worker allows for one AI feature (`ai.features.<feature>` of `GET /device/config`, docs/api.md).
public struct PRAIFeatureModels: Codable, Equatable, Sendable {
    public struct Option: Codable, Equatable, Identifiable, Sendable {
        public var id: String {
            model
        }

        public let model: String
        public let label: String
        public let efforts: [String]

        public init(model: String, label: String, efforts: [String]) {
            self.model = model
            self.label = label
            self.efforts = efforts
        }
    }

    public let `default`: PRAIModelChoice
    public let allowed: [Option]

    public init(default defaultChoice: PRAIModelChoice, allowed: [Option]) {
        self.default = defaultChoice
        self.allowed = allowed
    }

    public func option(for model: String) -> Option? {
        allowed.first { $0.model == model }
    }

    /// Clamps `choice` to what this Worker allows, falling back to the feature's default and then the first allowed
    /// model. Returns `nil` when no models are allowed.
    public func clamped(_ choice: PRAIModelChoice?) -> PRAIModelChoice? {
        guard let fallback = option(for: `default`.model) ?? allowed.first else {
            return nil
        }
        let chosen = choice.flatMap { option(for: $0.model) } ?? fallback
        guard !chosen.efforts.isEmpty else {
            return PRAIModelChoice(model: chosen.model, effort: nil)
        }
        if let choice, choice.model == chosen.model, let wanted = choice.effort, chosen.efforts.contains(wanted) {
            return PRAIModelChoice(model: chosen.model, effort: wanted)
        }
        if chosen.model == `default`.model, let defaultEffort = `default`.effort,
           chosen.efforts.contains(defaultEffort)
        {
            return PRAIModelChoice(model: chosen.model, effort: defaultEffort)
        }
        return PRAIModelChoice(model: chosen.model, effort: chosen.efforts.last)
    }

    /// Switches from `current` to `model`, keeping the current effort when valid, else preserving its relative position
    /// along the previous model's ordered effort list, using the default effort for the default model, or clamping to
    /// the highest allowed effort. Ignores models outside `allowed`.
    public func selecting(model nextModel: String, from current: PRAIModelChoice?) -> PRAIModelChoice? {
        guard let next = option(for: nextModel) else {
            return clamped(current)
        }
        guard !next.efforts.isEmpty else {
            return PRAIModelChoice(model: next.model, effort: nil)
        }
        if let previousEffort = current?.effort, next.efforts.contains(previousEffort) {
            return PRAIModelChoice(model: next.model, effort: previousEffort)
        }
        if let previousModel = current?.model, let previousOption = option(for: previousModel),
           let previousEffort = current?.effort,
           let previousIndex = previousOption.efforts.firstIndex(of: previousEffort)
        {
            let clampedIndex = min(previousIndex, next.efforts.count - 1)
            return PRAIModelChoice(model: next.model, effort: next.efforts[clampedIndex])
        }
        if next.model == `default`.model, let defaultEffort = `default`.effort, next.efforts.contains(defaultEffort) {
            return PRAIModelChoice(model: next.model, effort: defaultEffort)
        }
        return PRAIModelChoice(model: next.model, effort: next.efforts.last)
    }

    /// Switches `current`'s reasoning effort to `effort` when allowed by the active model; ignores unsupported values.
    public func selecting(effort nextEffort: String, from current: PRAIModelChoice?) -> PRAIModelChoice? {
        guard let active = clamped(current), let option = option(for: active.model) else {
            return nil
        }
        guard option.efforts.contains(nextEffort) else {
            return active
        }
        return PRAIModelChoice(model: active.model, effort: nextEffort)
    }

    /// The Worker's standard Claude 5.5 models, for sample and fixture environments.
    public static let sampleAsk = PRAIFeatureModels(
        default: PRAIModelChoice(model: "claude-opus-5-5", effort: "medium"),
        allowed: [
            Option(model: "claude-haiku-5-5", label: "Haiku 5.5", efforts: ["low", "medium", "high"]),
            Option(model: "claude-sonnet-5-5", label: "Sonnet 5.5", efforts: ["low", "medium", "high"]),
            Option(model: "claude-opus-5-5", label: "Opus 5.5", efforts: ["low", "medium", "high"]),
        ]
    )
}
