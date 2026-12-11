import Foundation
@testable import PRKit
import PRKitTestSupport
import Testing

struct PRReviewToastPolicyTests {
    private let ref = PullRequestRef(repo: "acme/toast", number: 7)
    private let approve = PRWrite.review(.approve, body: "", commit: "c", comments: [])

    @Test func aLinesCommentNowIsAComment() {
        let line = PRWrite.line(path: "a.swift", line: 3, side: .right, body: "nit", commit: "c")
        let toast = { (phase: PRReviewToast.Phase) in
            PRReviewToast(ref: ref, write: line, drafts: [], head: "h", answer: nil, phase: phase) { _, _ in }
        }
        #expect(toast(.sending).words == "Posting comment…")
        #expect(toast(.done).words == "Comment posted")
        #expect(toast(.failed("no")).words == "Comment not sent. no")
    }

    @Test func theBarFollowsAReviewGoingOrLandedOnly() {
        let toast = { (phase: PRReviewToast.Phase) in
            PRReviewToast(ref: ref, write: approve, drafts: [], head: "h", answer: nil, phase: phase) { _, _ in }
        }
        #expect(toast(.sending).showsProgress)
        #expect(toast(.done).showsProgress)
        #expect(!toast(.waitingForNetwork).showsProgress)
        #expect(!toast(.failed("no")).showsProgress)
    }

    @Test func eachKindSaysWhatLanded() {
        let toast = { (write: PRWrite) in
            PRReviewToast(ref: ref, write: write, drafts: [], head: "h", answer: nil, phase: .done) { _, _ in }.words
        }
        #expect(toast(approve) == "Approved")
        #expect(toast(.review(.requestChanges, body: "x", commit: "c", comments: [])) == "Changes requested")
        #expect(toast(.review(.comment, body: "x", commit: "c", comments: [])) == "Comment posted")
        #expect(toast(.comment(body: "x")) == "Comment posted")
        let comment = PRReviewToast(ref: ref, write: .comment(body: "x"), drafts: [], head: "h", answer: nil) { _, _ in }
        #expect(comment.words == "Posting comment…")
    }

    @Test func progressIsDerivedFromStartedAtAndStaysContinuousAcrossViews() {
        let clock = TestClock()
        let start = clock.now
        let toast = PRReviewToast(
            ref: ref, write: approve, drafts: [], head: "h", answer: nil, phase: .sending, startedAt: start
        ) { _, _ in }

        // Clamped at zero at or before start.
        #expect(toast.progress(at: start) == 0)
        #expect(toast.progress(at: start - .seconds(1)) == 0)
        #expect(toast.remainingProgressDuration(at: start) == ToastStyle.progressDuration)

        // Monotonically increases with ease-out deceleration as time advances, and a re-created view reading the same
        // toast at a later timestamp picks up from the elapsed progress instead of restarting at zero.
        let atOne = toast.progress(at: start + .seconds(1))
        let atTwo = toast.progress(at: start + .seconds(2))
        let atThree = toast.progress(at: start + .seconds(3))
        let atCap = toast.progress(at: start + ToastStyle.progressDuration)
        let pastCap = toast.progress(at: start + ToastStyle.progressDuration + .seconds(10))

        #expect(atOne > 0 && atOne < atTwo)
        #expect(atTwo < atThree)
        #expect(atThree < atCap)
        #expect(abs(atCap - ToastStyle.progressWhileSending) < 1e-9)
        #expect(abs(pastCap - ToastStyle.progressWhileSending) < 1e-9)
        // Ease-out: first second covers more ground than the last second.
        #expect(atOne > (atCap - atThree))

        // Remaining duration counts down to zero at the cap so the view's animation schedule pauses.
        #expect(toast.remainingProgressDuration(at: start + .seconds(1)) == ToastStyle.progressDuration - .seconds(1))
        #expect(toast.remainingProgressDuration(at: start + ToastStyle.progressDuration) == .zero)
        #expect(toast.remainingProgressDuration(at: start + ToastStyle.progressDuration + .seconds(5)) == .zero)

        // Non-sending phases never restart from zero or keep ticking.
        var done = toast
        done.phase = .done
        #expect(done.progress(at: start) == 1)
        #expect(done.progress(at: start + .seconds(2)) == 1)
        #expect(done.remainingProgressDuration(at: start) == .zero)

        var waiting = toast
        waiting.phase = .waitingForNetwork
        #expect(waiting.progress(at: start + .seconds(2)) == 0)
        #expect(waiting.remainingProgressDuration(at: start) == .zero)

        var failed = toast
        failed.phase = .failed("locked")
        #expect(failed.progress(at: start + .seconds(2)) == 0)
        #expect(failed.remainingProgressDuration(at: start) == .zero)
    }

    @Test func hasLandedMatchesNewReviewAndIgnoresPreExistingOrOtherAuthors() throws {
        let submitted = Date(timeIntervalSince1970: 1_700_000_100)
        let toast = PRReviewToast(
            ref: ref, write: .pendingSubmit(.approve, body: "Ship it"), drafts: [], head: "h", answer: "approved",
            submittedAt: submitted, knownIDs: ["R_old"]
        ) { _, _ in }

        let oldOnly = try PullRequestDetail.decode(Data("""
        {"url":"u","head":"h","base":"main","headBranch":"b","author":null,"isAuthor":false,"body":"","additions":0,
        "deletions":0,"changedFiles":0,"reviewDecision":null,"mergeState":"CLEAN","labels":[],"checks":[],
        "comments":{"nodes":[]},"reviews":{"nodes":[
            {"id":"R_old","author":{"login":"octocat","avatarUrl":null},"state":"APPROVED","body":"Ship it","submittedAt":"2023-11-14T22:15:00Z"},
            {"id":"R_other","author":{"login":"teammate","avatarUrl":null},"state":"APPROVED","body":"Ship it","submittedAt":"2023-11-14T22:15:05Z"},
            {"id":"R_stale","author":{"login":"octocat","avatarUrl":null},"state":"APPROVED","body":"Ship it","submittedAt":"2023-11-14T22:10:00Z"}
        ]},"reviewThreads":{"nodes":[]},"title":null}
        """.utf8))
        #expect(!toast.hasLanded(in: oldOnly, login: "octocat"), "known IDs, other authors, and older reviews do not match")

        let landed = try PullRequestDetail.decode(Data("""
        {"url":"u","head":"h","base":"main","headBranch":"b","author":null,"isAuthor":false,"body":"","additions":0,
        "deletions":0,"changedFiles":0,"reviewDecision":null,"mergeState":"CLEAN","labels":[],"checks":[],
        "comments":{"nodes":[]},"reviews":{"nodes":[
            {"id":"R_new","author":{"login":"OctoCat","avatarUrl":null},"state":"APPROVED","body":"Ship it","submittedAt":"2023-11-14T22:15:02Z"}
        ]},"reviewThreads":{"nodes":[]},"title":null}
        """.utf8))
        #expect(toast.hasLanded(in: landed, login: "octocat"), "new review by the same login after submit matches")
        #expect(toast.postedReviewAt(in: landed, login: "octocat") == submitted.addingTimeInterval(2))
    }
}
