#if DEBUG
    import Foundation
    import PRKit

    /// `-PRHubIssue218Links` (jai/prhub#218): links in an Ask answer and in the checkout PR's description, to its own
    /// comments and to another PR, all on the generic `acme/*` samples.
    extension PRHubFixtureEnvironment {
        /// jai/prhub#218's links and what they name, on the checkout PR (`acme/web#412`).
        enum Issue218 {
            static let threadLink = "https://github.com/acme/web/pull/412#discussion_r5001"
            static let commentLink = "https://github.com/acme/web/pull/412#issuecomment-4201"
            static let otherPRLink = "https://github.com/acme/mobile/pull/57"
            /// The linked line comment's words: its thread is resolved, so folded until the link opens it.
            static let threadWords = "Stop retrying after three tries."
        }

        /// `-PRHubIssue218Links`: the checkout PR with GitHub's numbers on its comment, an older resolved thread at the
        /// foot of its conversation, and a description that links to the comment (jai/prhub#218).
        static func issue218LinkSamples(from base: PRSampleSet) -> PRSampleSet {
            let samples = base.samples.map { sample -> PRSampleSet.Sample in
                guard sample.row.repo == "acme/web", sample.row.number == 412,
                      var detail = (try? JSONSerialization.jsonObject(with: Data(sample.detail.utf8))) as? [String: Any],
                      var comments = (detail["comments"] as? [String: Any])?["nodes"] as? [[String: Any]]
                else {
                    return sample
                }
                for index in comments.indices {
                    comments[index]["databaseId"] = 4201
                }
                detail["comments"] = ["nodes": comments]
                let twoDaysAgo = Date.now.addingTimeInterval(-2 * 86400).ISO8601Format()
                detail["reviewThreads"] = ["nodes": [[
                    "id": "sample-thread-412", "isResolved": true, "isOutdated": false, "viewerCanResolve": true,
                    "viewerCanUnresolve": true, "path": "src/checkout/payments.ts", "line": 13, "diffSide": "RIGHT",
                    "comments": ["nodes": [[
                        "id": "sample-thread-412-1", "databaseId": 5001,
                        "author": ["login": "ada-l", "avatarUrl": NSNull()],
                        "body": Issue218.threadWords, "createdAt": twoDaysAgo,
                    ]]],
                ]]]
                let body = detail["body"] as? String ?? ""
                detail["body"] = body + "\n\nSee [the question on this PR](\(Issue218.commentLink))."
                guard let data = try? JSONSerialization.data(withJSONObject: detail) else {
                    return sample
                }
                return PRSampleSet.Sample(
                    row: sample.row, detail: String(decoding: data, as: UTF8.self), diff: sample.diff,
                    keyLines: sample.keyLines, changeRequestCheck: sample.changeRequestCheck, files: sample.files
                )
            }
            return PRSampleSet(
                samples: samples, mergedReviewed: base.mergedReviewed, mergedMine: base.mergedMine,
                answersOnPhone: base.answersOnPhone
            )
        }

        /// The answer with the links, bare as the agent writes them: two of this PR's comments and another PR.
        static func issue218AskChat(after question: PRAskChat.Message) -> PRAskChat {
            let linked = PRAskChat.Message(
                id: "issue218-a1", role: "agent",
                text: """
                I posted both comments.

                1. `payments.ts:13`: the retry limit. \(Issue218.threadLink)
                2. The question on the PR: \(Issue218.commentLink)
                3. The cart fix it builds on: \(Issue218.otherPRLink)
                """,
                anchor: nil
            )
            return PRAskChat(messages: [question, linked], isWorking: false, activity: nil, problem: nil, costCents: 12)
        }
    }
#endif
