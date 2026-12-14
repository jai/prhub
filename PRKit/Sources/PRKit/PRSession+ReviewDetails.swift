import Foundation
import PRKitCore

enum PRReviewJobStatus: Sendable {
    case idle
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

struct PRReviewCardDetails {
    let scope: PRReviewSectionStatus
    let summary: PRReviewSectionStatus
    let keyLines: PRReviewSectionStatus
    let keyLineCount: Int?
    let notice: String?
    let aiSettingsURL: URL?

    init?(
        job: PRReviewJobStatus, hasTicket: Bool, hasScope: Bool, hasSummary: Bool, keyLineCount: Int?,
        aiSettingsURL: URL? = nil
    ) {
        let missing: PRReviewSectionStatus = switch job {
        case .generating: .generating
        case .failed: .failed
        case .idle, .ready, .notConfigured, .moved, .takingLonger: .hidden
        }
        notice = switch job {
        case let .failed(reason): reason
        case .notConfigured: "Add your Anthropic API key in Settings > AI."
        case .takingLonger: "Taking longer than usual"
        case .idle, .generating, .ready, .moved: nil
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

extension PRSession {
    var reviewWatch: PRReviewWatch? {
        guard offersKeyLines, model.network.isOnline, let head = content?.detail.head else {
            return nil
        }
        return PRReviewWatch(head: head, wasQueued: initiallyQueuedReviewHead == head)
    }

    private var reviewJob: PRReviewJobStatus {
        if keyLinesHint != nil {
            return .notConfigured
        }
        if let observedReview, observedReview.head == content?.detail.head {
            return observedReview.status.isGenerating && !model.network.isOnline ? .idle : observedReview.status
        }
        return reviewWatch?.wasQueued == true ? .generating : .idle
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
            keyLineCount: lines?.items.count, aiSettingsURL: model.configuration.aiSettingsURL
        )
    }

    /// The description only observes this head's background job. The diff still makes explicit requests.
    func watchReviewDetails(_ watch: PRReviewWatch) async {
        guard model.network.isOnline, watch.wasQueued || heldKeyLines?.context != PRKeyLines.defaultContext else { return }
        var connectionRetries = 0
        while !Task.isCancelled, model.network.isOnline, watch.head == content?.detail.head {
            do {
                let status = try await model.reviewJobStatus(for: ref, head: watch.head)
                guard !Task.isCancelled, model.network.isOnline, watch.head == content?.detail.head else { return }
                guard status.isGenerating else {
                    if case .moved = status {
                        await followMovedReview(from: watch.head)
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
                guard !Task.isCancelled, model.network.isOnline, watch.head == content?.detail.head else { return }
                let wasGenerating = reviewJob.isGenerating
                if wasGenerating, error.isPassingAIFailure, connectionRetries < 2 {
                    connectionRetries += 1
                    guard (try? await model.sleep(.seconds(5))) != nil else { return }
                } else {
                    observedReview = (watch.head, .idle)
                    return
                }
            }
        }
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
        case .idle, .notConfigured: return .idle
        case .generating: return .generating
        case let .finished(data):
            if let failure = try? JSONDecoder().decode(PRAIFailure.self, from: data) {
                if failure.moved == true {
                    return .moved
                }
                if failure.code == "not_configured" || failure.error == "Sign in and set your Anthropic key to use AI." {
                    return .idle
                }
                return .failed(failure.error)
            }
            let path = "prs/\(ref.repo)/\(ref.number)/key-lines-status"
            let lines = try client.decode(PRKeyLines.self, from: data, path: path)
            keep(data, as: PRKeyLines.cacheKey(for: ref, head: head, context: lines.context))
            return .ready(lines)
        }
    }
}
