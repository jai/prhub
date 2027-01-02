import PRKitCore

extension PRSession {
    typealias ReviewSettle = @MainActor (PRReviewToast.Phase, PullRequestDetail?) -> Void

    /// `settle`, and then, for a review GitHub confirmed with no detail back (jai/prhub#109), the open PR follows the
    /// row as the list had it when the review went (`rowAfterConfirmedReview`). Once the Worker has stored the review
    /// and the row moves, the detail at the row's version goes on screen, so the timeline shows it without the PR
    /// being opened again: the copy the sync saved, else the Worker's stored copy, never GitHub. Nothing changes if the
    /// row does not move in time.
    func followingConfirmed(_ settle: @escaping ReviewSettle) -> ReviewSettle {
        let version = model.listedRow(ref)?.detail
        return { [weak self] phase, detail in
            settle(phase, detail)
            guard phase == .done, detail == nil, let self else {
                return
            }
            Task { [weak self, model, ref] in
                guard let row = await model.rowAfterConfirmedReview(ref, from: version), let self else {
                    return
                }
                if let saved = model.localContent(row) {
                    if case .ready = state {
                        swapIn(saved)
                    }
                } else {
                    await refresh(to: row)
                }
            }
        }
    }
}
