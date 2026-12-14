import Foundation
@testable import PRKit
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

    @Test func onlyAConfirmedSendShowsTheBar() {
        let toast = { (phase: PRReviewToast.Phase) in
            PRReviewToast(ref: ref, write: approve, drafts: [], head: "h", answer: nil, phase: phase) { _, _ in }
        }
        #expect(!toast(.sending).showsConfirmationBar)
        #expect(toast(.done).showsConfirmationBar)
        #expect(!toast(.waitingForNetwork).showsConfirmationBar)
        #expect(!toast(.failed("no")).showsConfirmationBar)
    }

    @Test func issue162PendingSegmentMovesWithoutFillingTheTrack() {
        let start = PRReviewActivityBarStyle.segment(trackWidth: 100, time: 0, reduceMotion: false)
        let turnaround = PRReviewActivityBarStyle.segment(trackWidth: 100, time: 0.8, reduceMotion: false)
        let loop = PRReviewActivityBarStyle.segment(trackWidth: 100, time: 1.6, reduceMotion: false)
        let stillStart = PRReviewActivityBarStyle.segment(trackWidth: 100, time: 0, reduceMotion: true)
        let stillTurnaround = PRReviewActivityBarStyle.segment(trackWidth: 100, time: 0.8, reduceMotion: true)
        #expect(start.width == 30 && turnaround.width == start.width)
        #expect(start.offset == 0 && turnaround.offset == 70 && loop.offset == start.offset)
        #expect(stillStart.width == start.width && stillStart.offset == stillTurnaround.offset)
        #expect(stillStart.offset == 35)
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
