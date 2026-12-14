import Foundation
import PRKitCore

enum PRReviewJobStatus: Sendable {
    case idle
    case onDemand
    case generating
    case ready(PRKeyLines)
    case failed(String)
    case notConfigured
    case moved
    case takingLonger

    var isGenerating: Bool {
        if case .generating = self {
            return true
        }
        return false
    }
}

enum PRReviewSectionStatus: Equatable {
    case generating
    case ready
    case failed
    case hidden
}

enum PRReviewGenerationAction: Equatable {
    case generate
    case retry
}

struct PRReviewCardDetails {
    let scope: PRReviewSectionStatus
    let summary: PRReviewSectionStatus
    let keyLines: PRReviewSectionStatus
    let keyLineCount: Int?
    let notice: String?
    let aiSettingsURL: URL?
    let generationAction: PRReviewGenerationAction?

    init?(
        job: PRReviewJobStatus, hasTicket: Bool, hasScope: Bool, hasSummary: Bool, keyLineCount: Int?,
        aiSettingsURL: URL? = nil, allowsRetry: Bool = false
    ) {
        let missing: PRReviewSectionStatus = switch job {
        case .generating: .generating
        case .failed: .failed
        case .idle, .onDemand, .ready, .notConfigured, .moved, .takingLonger: .hidden
        }
        let action: PRReviewGenerationAction? = switch job {
        case .onDemand where !hasSummary && keyLineCount == nil: .generate
        case .failed where allowsRetry: .retry
        default: nil
        }
        generationAction = action
        notice = switch job {
        case let .failed(reason): reason
        case .notConfigured: "Add your Anthropic API key in Settings > AI."
        case .takingLonger: "The AI review is taking longer than usual. Reopen the PR to check again."
        case .onDemand where action == .generate: "Key lines use your Anthropic credits. Open the diff or tap Generate to start."
        case .onDemand, .idle, .generating, .ready, .moved: nil
        }
        guard missing != .hidden || hasScope || hasSummary || keyLineCount != nil || notice != nil else { return nil }
        scope = if hasScope {
            .ready
        } else {
            hasSummary && !hasTicket ? .hidden : missing
        }
        summary = hasSummary ? .ready : missing
        keyLines = keyLineCount == nil ? missing : .ready
        self.keyLineCount = keyLineCount
        if case .notConfigured = job {
            self.aiSettingsURL = aiSettingsURL
        } else {
            self.aiSettingsURL = nil
        }
    }
}

struct PRReviewWatch: Equatable {
    let head: String
    let wasQueued: Bool
}

enum PRReviewRequest: Equatable {
    case starting(String)
    case queued(String)
}

extension PRSession {
    var reviewWatch: PRReviewWatch? {
        guard offersKeyLines, model.network.isOnline, let head = content?.detail.head, reviewRequest != .starting(head) else {
            return nil
        }
        return PRReviewWatch(head: head, wasQueued: initiallyQueuedReviewHead == head || reviewRequest == .queued(head))
    }

    private var reviewJob: PRReviewJobStatus {
        if keyLinesHint != nil {
            return .notConfigured
        }
        if let head = content?.detail.head, reviewRequest == .starting(head) {
            return .generating
        }
        if let observedReview, observedReview.head == content?.detail.head {
            if case .idle = observedReview.status {
                return onDemandOrIdle
            }
            return observedReview.status.isGenerating && !model.network.isOnline ? .idle : observedReview.status
        }
        return reviewWatch?.wasQueued == true ? .generating : onDemandOrIdle
    }

    private var onDemandOrIdle: PRReviewJobStatus {
        model.configuration.keyLinesOnDemand && model.network.isOnline ? .onDemand : .idle
    }

    var backgroundReviewLines: PRKeyLines? {
        if let observedReview, observedReview.head == content?.detail.head, case let .ready(lines) = observedReview.status {
            return lines
        }
        return nil
    }

    var reviewCardDetails: PRReviewCardDetails? {
        guard offersKeyLines || keyLinesHint != nil else { return nil }
        let lines: PRKeyLines? = if case let .ready(lines) = keyLines {
            lines
        } else {
            backgroundReviewLines ?? heldKeyLines
        }
        let summary = self.summary
        return PRReviewCardDetails(
            job: reviewJob, hasTicket: content?.detail.tickets?.isEmpty == false,
            hasScope: summary?.requirements?.title != nil, hasSummary: summary != nil,
            keyLineCount: lines?.items.count, aiSettingsURL: model.configuration.aiSettingsURL,
            allowsRetry: model.configuration.keyLinesOnDemand && model.network.isOnline
        )
    }

    /// The description observes this head's review. Only Generate or opening the diff requests one.
    func watchReviewDetails(_ watch: PRReviewWatch) async {
        guard model.network.isOnline, watch.wasQueued || heldKeyLines?.context != PRKeyLines.defaultContext else { return }
        var connectionRetries = 0
        while !Task.isCancelled, model.network.isOnline, watch.head == content?.detail.head {
            do {
                let status = try await model.reviewJobStatus(for: ref, head: watch.head)
                guard !Task.isCancelled, model.network.isOnline, watch.head == content?.detail.head,
                      reviewRequest != .starting(watch.head)
                else { return }
                guard status.isGenerating else {
                    if case .moved = status {
                        await followMovedReview(from: watch.head)
                    } else if case .idle = status, reviewRequest == .queued(watch.head) {
                        reviewRequest = nil
                        observedReview = (watch.head, .failed("PR Hub lost track of this AI review. Reopen the PR to try again."))
                    } else {
                        observedReview = (watch.head, status)
                    }
                    return
                }
                let now = model.now()
                if reviewPollStart?.head != watch.head {
                    reviewPollStart = (watch.head, now)
                }
                let elapsed = (reviewPollStart?.time ?? now).duration(to: now)
                let remaining = Duration.seconds(600) - elapsed
                guard remaining > .zero else {
                    observedReview = (watch.head, .takingLonger)
                    return
                }
                if observedReview?.head != watch.head || observedReview?.status.isGenerating != true {
                    observedReview = (watch.head, status)
                }
                connectionRetries = 0
                try await model.sleep(min(.seconds(3), remaining))
            } catch {
                guard !Task.isCancelled, model.network.isOnline, watch.head == content?.detail.head,
                      reviewRequest != .starting(watch.head)
                else { return }
                let hadStarted = reviewJob.isGenerating || reviewRequest == .queued(watch.head)
                if hadStarted, error.isPassingAIFailure, connectionRetries < 2 {
                    connectionRetries += 1
                    guard (try? await model.sleep(.seconds(5))) != nil else { return }
                } else {
                    observedReview = (watch.head, hadStarted ? .failed(reviewFailureMessage(error)) : .idle)
                    return
                }
            }
        }
    }

    func generateReviewDetails() async {
        guard let head = content?.detail.head, let action = reviewCardDetails?.generationAction else { return }
        reviewRequest = .starting(head)
        defer {
            if reviewRequest == .starting(head) {
                reviewRequest = nil
            }
        }
        do {
            let status = try await model.startReviewJob(for: ref, head: head, retry: action == .retry)
            guard content?.detail.head == head else { return }
            if status.isGenerating {
                reviewRequest = .queued(head)
                reviewPollStart = nil
            }
            if case .moved = status {
                await followMovedReview(from: head)
            } else {
                observedReview = (head, status)
            }
        } catch {
            guard content?.detail.head == head else { return }
            observedReview = (head, .failed(reviewFailureMessage(error)))
        }
    }

    private func reviewFailureMessage(_ error: any Error) -> String {
        (error as? PRWorkerError)?.errorDescription
            ?? "PR Hub couldn't reach the AI review. Check your connection and reopen the PR."
    }

    private func followMovedReview(from head: String) async {
        observedReview = (head, .idle)
        guard reviewReloadedHead != head else { return }
        reviewReloadedHead = head
        if await readNewestCommit(after: head) {
            reviewReloadedHead = content?.detail.head
        }
    }
}

extension PRsModel {
    func reviewJobStatus(for ref: PullRequestRef, head: String) async throws -> PRReviewJobStatus {
        if let samples {
            return switch samples.reviewGeneration[ref] {
            case .generating: .generating
            case .failed: .failed("The review service couldn’t finish this PR.")
            case nil: .idle
            }
        }
        switch try await client.keyLinesStatus(for: ref, head: head) {
        case .idle: return .idle
        case .notConfigured:
            return configuration.keyLinesOnDemand
                ? .failed("PR Hub couldn't use your Anthropic key. Check Settings > AI, then reopen the PR.")
                : .idle
        case .generating: return .generating
        case let .finished(data): return try reviewResult(data, ref: ref, head: head, route: "key-lines-status")
        }
    }

    func startReviewJob(for ref: PullRequestRef, head: String, retry: Bool) async throws -> PRReviewJobStatus {
        let route = "key-lines"
        if let samples {
            guard let data = samples.keyLines(for: ref) else { throw PRLocalRefusal.sampleAI }
            return try reviewResult(data, ref: ref, head: head, route: route)
        }
        guard let data = try await client.aiAnswer(
            path: "prs/\(ref.repo)/\(ref.number)/\(route)", head: head, context: PRKeyLines.defaultContext, retry: retry
        ) else { return .generating }
        return try reviewResult(data, ref: ref, head: head, route: route)
    }

    private func reviewResult(_ data: Data, ref: PullRequestRef, head: String, route: String) throws -> PRReviewJobStatus {
        if let failure = try? JSONDecoder().decode(PRAIFailure.self, from: data) {
            if failure.moved == true {
                return .moved
            }
            if failure.code == "not_configured" || failure.error == "Sign in and set your Anthropic key to use AI." {
                return .idle
            }
            return .failed(failure.error)
        }
        let lines = try client.decode(PRKeyLines.self, from: data, path: "prs/\(ref.repo)/\(ref.number)/\(route)")
        keep(data, as: PRKeyLines.cacheKey(for: ref, head: head, context: lines.context))
        return .ready(lines)
    }
}
