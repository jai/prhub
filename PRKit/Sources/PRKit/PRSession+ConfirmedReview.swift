import PRKitCore

extension PRSession {
    func descriptionAppeared() {
        hasShownDescription = true
        model.reviewControl.follows.watch(ref, self)
    }

    /// The Worker's stored copy with a review GitHub confirmed (`PRsModel.followConfirmedReview`, jai/prhub#234): on
    /// screen, so the timeline shows the review without the PR being opened again, unless the copy there already holds
    /// it (a pull brought it from GitHub).
    func showStored(_ stored: PRContent, holdsReview: (PullRequestDetail) -> Bool) {
        guard let shown = content, !holdsReview(shown.detail) else {
            return
        }
        swapInNewer(stored)
    }
}
