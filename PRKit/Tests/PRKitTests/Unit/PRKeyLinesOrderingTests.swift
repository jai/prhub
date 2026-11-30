import Foundation
@testable import PRKit
import PRKitCore
import PRKitTestSupport
import Testing

/// Key lines are ordered deterministically top-to-bottom matching the diff's actual file order and ascending line
/// numbers, so both the Key lines sidebar and the bottom prev/next stepper flow smoothly down the diff.
@MainActor
struct PRKeyLinesOrderingTests {
    private let ref = PullRequestRef(repo: "acme/web", number: 412)

    private static let diff = """
    diff --git a/z/first_in_diff.swift b/z/first_in_diff.swift
    --- a/z/first_in_diff.swift
    +++ b/z/first_in_diff.swift
    @@ -1,3 +1,5 @@
     let a = 1
    +let b = 2
    +let c = 3
     let d = 4
    diff --git a/a/second_in_diff.swift b/a/second_in_diff.swift
    --- a/a/second_in_diff.swift
    +++ b/a/second_in_diff.swift
    @@ -10,2 +10,5 @@
     func run() {
    +    stepOne()
    +    stepTwo()
    +    stepThree()
     }

    """

    @Test func orderedFollowsDiffFileOrderAndAscendingLineNumbersWithUnmatchedLast() {
        let files = ["z/first_in_diff.swift", "a/second_in_diff.swift"]
        let items: [PRKeyLines.Item] = [
            .init(path: "unmatched/b.swift", line: 20, side: "RIGHT", kind: "logic", why: "unmatched b 20"),
            .init(path: "a/second_in_diff.swift", line: 14, side: "RIGHT", kind: "decision", why: "second 14"),
            .init(path: "z/first_in_diff.swift", line: 4, side: "RIGHT", kind: "risk", why: "first 4 right"),
            .init(path: "unmatched/a.swift", line: 5, side: "RIGHT", kind: "logic", why: "unmatched a 5"),
            .init(path: "a/second_in_diff.swift", line: 11, side: "RIGHT", kind: "risk", why: "second 11"),
            .init(path: "z/first_in_diff.swift", line: 2, side: "RIGHT", kind: "logic", why: "first 2"),
            .init(path: "z/first_in_diff.swift", line: 4, side: "LEFT", kind: "risk", why: "first 4 left"),
            .init(path: "unmatched/b.swift", line: 3, side: "RIGHT", kind: "logic", why: "unmatched b 3"),
        ]

        let sorted = PRKeyLines.ordered(items, files: files)

        #expect(sorted.map(\.id) == [
            "z/first_in_diff.swift:RIGHT:2",
            "z/first_in_diff.swift:LEFT:4",
            "z/first_in_diff.swift:RIGHT:4",
            "a/second_in_diff.swift:RIGHT:11",
            "a/second_in_diff.swift:RIGHT:14",
            "unmatched/a.swift:RIGHT:5",
            "unmatched/b.swift:RIGHT:3",
            "unmatched/b.swift:RIGHT:20",
        ])
    }

    @Test func sessionKeyLineItemsAndStepperFollowTheSameTopToBottomDiffOrder() async throws {
        let json = """
        {"items":[
          {"path":"a/second_in_diff.swift","line":13,"side":"RIGHT","kind":"decision","why":"second 13"},
          {"path":"z/first_in_diff.swift","line":3,"side":"RIGHT","kind":"risk","why":"first 3"},
          {"path":"a/second_in_diff.swift","line":11,"side":"RIGHT","kind":"logic","why":"second 11"},
          {"path":"z/first_in_diff.swift","line":2,"side":"RIGHT","kind":"risk","why":"first 2"}
        ],"context":100,"leftOut":[]}
        """
        let client = PRViewerClient(access: .offline, transport: UnexpectedTransport())
        let model = PRsModel(client: client, storage: .inMemory(), network: PRNetwork(isOnline: true))
        let detail = try PullRequestDetail.decode(Data(PRTestPayload.detail(head: "h").utf8))
        let document = DiffDocument(data: Data(Self.diff.utf8))
        let keyLines = try JSONDecoder().decode(PRKeyLines.self, from: Data(json.utf8))
        let session = PRSession(
            ref: ref, title: nil, content: PRContent(detail: detail, document: document), keyLines: keyLines,
            tappedAt: 0, model: model
        )
        session.setContextLines(PRKeyLines.defaultContext)
        await session.loadKeyLines()

        let expected = [
            "z/first_in_diff.swift:RIGHT:2",
            "z/first_in_diff.swift:RIGHT:3",
            "a/second_in_diff.swift:RIGHT:11",
            "a/second_in_diff.swift:RIGHT:13",
        ]
        #expect(session.keyLineItems.map(\.id) == expected)

        var stepped: [String] = []
        for _ in 0 ..< expected.count {
            session.stepKeyLine(by: 1)
            try stepped.append(#require(session.selectedKeyLine?.id))
        }
        #expect(stepped == expected, "stepper moves top-to-bottom matching sidebar list order")
    }
}
