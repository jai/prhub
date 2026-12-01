import DurableNetworking
import Foundation
@testable import PRKit
import PRKitTestSupport
import Testing

@MainActor
struct PRStatusCardTests {
    private func detail(checks: [String]) throws -> PullRequestDetail {
        try PullRequestDetail.decode(Data("""
        {"url":"https://github.com/acme/web/pull/7","head":"h","base":"main","headBranch":"b","author":null,
        "isAuthor":false,"body":"","additions":0,"deletions":0,"changedFiles":0,"reviewDecision":null,
        "mergeState":"BLOCKED","labels":[],"checks":[\(checks.joined(separator: ","))],
        "comments":{"nodes":[]},"reviews":{"nodes":[]},"reviewThreads":{"nodes":[]},"title":"Fix checks"}
        """.utf8))
    }

    private func session(for detail: PullRequestDetail) -> PRSession {
        let model = PRsModel(
            client: PRViewerClient(access: .offline, transport: UnexpectedTransport()), storage: .inMemory(),
            network: PRNetwork(isOnline: false)
        )
        return PRSession(
            ref: PullRequestRef(repo: "acme/web", number: 7), title: "Fix checks",
            content: PRContent(detail: detail, document: DiffDocument(data: Data())), tappedAt: 0, model: model
        )
    }

    private func checkJSON(_ name: String, state: String, required: Bool = true, workflow: String = "CI") -> String {
        #"{"name":"\#(name)","state":"\#(state)","url":"https://example.com/\#(name)","required":\#(required),"#
            + #""workflow":"\#(workflow)"}"#
    }

    @Test(arguments: ["success", "failure", "pending"])
    func checksListStartsCollapsedInAllStatesAndToggles(_ state: String) throws {
        let detail = try detail(checks: [
            checkJSON("test", state: state),
            checkJSON("lint", state: "success", required: false),
        ])
        let folds = FoldSet()
        let card = PRStatusCard(session: session(for: detail), detail: detail, folds: folds)

        #expect(!card.isOpen, "checks list starts collapsed when state is \(state)")
        folds.toggle("checks")
        #expect(card.isOpen, "tapping checks expands the list when state is \(state)")
        folds.toggle("checks")
        #expect(!card.isOpen, "tapping checks again collapses the list when state is \(state)")
    }

    @Test func failingCheckGroupStartsExpandedWhilePassingAndPendingGroupsStartCollapsed() throws {
        let detail = try detail(checks: [
            checkJSON("run-tests (1/2)", state: "failure"),
            checkJSON("run-tests (2/2)", state: "success"),
            checkJSON("visual-proof (1/2)", state: "success", required: false),
            checkJSON("visual-proof (2/2)", state: "success", required: false),
            checkJSON("e2e (1/2)", state: "pending", required: false),
            checkJSON("e2e (2/2)", state: "success", required: false),
        ])
        let folds = FoldSet()
        let card = PRStatusCard(session: session(for: detail), detail: detail, folds: folds)
        #expect(!card.isOpen, "top-level checks list starts collapsed even with a failing group")

        let failingGroup = try #require(detail.checkGroups.first { $0.name == "run-tests" })
        let passingGroup = try #require(detail.checkGroups.first { $0.name == "visual-proof" })
        let pendingGroup = try #require(detail.checkGroups.first { $0.name == "e2e" })

        let failingLines = PRCheckLines(group: failingGroup, folds: folds)
        let passingLines = PRCheckLines(group: passingGroup, folds: folds)
        let pendingLines = PRCheckLines(group: pendingGroup, folds: folds)

        #expect(failingLines.isOpen, "failing sub-group stays expanded once the user opens the checks list")
        #expect(!passingLines.isOpen, "passing sub-group starts collapsed")
        #expect(!pendingLines.isOpen, "pending sub-group starts collapsed")

        folds.toggle("check-group:\(failingGroup.id)")
        #expect(!failingLines.isOpen, "toggling a failing sub-group collapses it")
        folds.toggle("check-group:\(passingGroup.id)")
        #expect(passingLines.isOpen, "toggling a passing sub-group expands it")
    }
}
