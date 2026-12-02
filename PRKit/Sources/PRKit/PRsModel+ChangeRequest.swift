import DurableNetworking
import Foundation
import PRKitCore

extension PRsModel {
    func localChangeRequestCheck(_ row: PullRequestRow) -> PRChangeRequestCheck? {
        row.changeRequestCheckFileName
            .flatMap { mirror.files.read($0) }
            .flatMap { try? JSONDecoder().decode(PRChangeRequestCheck.self, from: $0) }
    }

    /// Live standing change-request metadata for `ref` from the mirrored list, if present.
    func changeRequestInfo(for ref: PullRequestRef) -> PRChangeRequestInfo? {
        rows.first {
            $0.repo.caseInsensitiveCompare(ref.repo) == .orderedSame && $0.number == ref.number
        }?.status?.changeRequest
    }

    /// Reflects an in-flight, ready, or failed change-request check on the matching list row so returning to the list
    /// shows the latest state immediately without waiting for the next poll.
    func updateChangeRequestCheck(
        _ summary: PRChangeRequestCheckSummary, for ref: PullRequestRef, checkKey: String
    ) {
        guard let index = rows.firstIndex(where: {
            $0.repo.caseInsensitiveCompare(ref.repo) == .orderedSame && $0.number == ref.number
        }), let status = rows[index].status, let info = status.changeRequest, info.checkKey == checkKey
        else {
            return
        }
        rows[index] = rows[index].with(status.with(changeRequest: info.with(check: summary)))
    }

    /// Polls `GET /prs/:owner/:repo/:n/change-request-check` until the Worker's job answers, reporting analytics and
    /// caching the result in `kept`.
    func changeRequestCheck(
        ref: PullRequestRef, head: String, info: PRChangeRequestInfo, checkKey: String,
        retry: Bool, keep key: InboxKey? = nil
    ) async throws -> PRChangeRequestCheck {
        let started = ContinuousClock.now
        let report = { (outcome: PRActionOutcome) in
            self.onEvent(.aiAnswered(
                .changeRequestCheck, outcome, milliseconds: (ContinuousClock.now - started).milliseconds, slop: nil
            ))
        }
        do {
            let answer = try await readChangeRequestCheck(
                ref: ref, head: head, info: info, checkKey: checkKey, retry: retry, keep: key
            )
            report(.done)
            return answer
        } catch {
            if let outcome = PRActionOutcome(error: error) {
                report(outcome)
            }
            throw error
        }
    }

    private func readChangeRequestCheck(
        ref: PullRequestRef, head: String, info: PRChangeRequestInfo, checkKey: String,
        retry: Bool, keep key: InboxKey?
    ) async throws -> PRChangeRequestCheck {
        if let samples {
            guard let data = samples.changeRequestCheck(for: ref) else {
                throw PRLocalRefusal.sampleAI
            }
            return try JSONDecoder().decode(PRChangeRequestCheck.self, from: data)
        }
        let path = "prs/\(ref.repo)/\(ref.number)/change-request-check"
        var isFirst = true
        while !Task.isCancelled {
            let asksAgain = retry && isFirst
            isFirst = false
            let data: Data?
            do {
                data = try await client.changeRequestCheck(
                    for: ref, head: head, checkKey: checkKey,
                    requestedAt: info.requestedAt, reRequestedAt: info.reRequestedAt, retry: asksAgain
                )
            } catch where error.isPassingAIFailure {
                try await Task.sleep(for: .seconds(5))
                continue
            }
            if let data {
                if let failure = try? JSONDecoder().decode(PRAIFailure.self, from: data) {
                    if failure.moved == true {
                        throw PRAIHeadMoved()
                    }
                    throw PRWorkerError.refused(failure.error)
                }
                let answer = try client.decode(PRChangeRequestCheck.self, from: data, path: path)
                if let key {
                    keep(data, as: key)
                }
                return answer
            }
            try await Task.sleep(for: .seconds(3))
        }
        throw CancellationError()
    }
}
