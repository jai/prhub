#if DEBUG
    import PRKit

    /// `-PRHubAskState working|answered|active`: the checkout PR's Ask AI chat, a question and, once answered, its answer;
    /// `-PRHubIssue218Links` answers with links (`PRHubFixtureEnvironment+Issue218.swift`), and
    /// `-PRHubIssue162ApprovalDraft` with a drafted approval.
    extension PRHubFixtureEnvironment {
        static func configureAskSamples(
            _ samples: inout PRSampleSet, for askRef: PullRequestRef, arguments: [String]
        ) {
            let question = PRAskChat.Message(
                id: "q1", role: "you", text: "Does the retry button prevent duplicate submissions?", anchor: nil
            )
            let answer = PRAskChat.Message(
                id: "a1", role: "agent",
                text: """
                Yes. CheckoutView disables the retry button while a retry request is in flight.

                **How duplicate charges are blocked**
                - `CheckoutError.tsx` keeps `isRetrying` true until the promise settles, preventing rapid \
                double-taps from queueing a second request.
                - `payments.ts` reuses the original cart `idempotencyKey` across retries so the gateway \
                returns the cached outcome instead of creating a new charge.
                """,
                anchor: nil
            )
            switch askStateArgument(arguments) {
            case "working":
                samples.askChats[askRef] = PRAskChat(
                    messages: [question], isWorking: true, activity: "Reading the repo", problem: nil, costCents: nil
                )
            case "answered", "active":
                samples.askChats[askRef] = PRAskChat(
                    messages: [question, answer], isWorking: false, activity: nil, problem: nil, costCents: 12
                )
            default:
                break
            }
            if arguments.contains("-PRHubIssue218Links") {
                samples.askChats[askRef] = issue218AskChat(after: question)
            }
            if arguments.contains("-PRHubIssue162ApprovalDraft") {
                let draft = PRAskDraft(event: .approve, body: "Sample approval note.", comments: [])
                let proposed = PRAskChat.Message(
                    id: "approval-fixture", role: "agent", text: "Here is the approval draft.",
                    anchor: nil, draft: draft
                )
                samples.askChats[askRef] = PRAskChat(
                    messages: [proposed], isWorking: false, activity: nil, problem: nil, costCents: nil
                )
            }
        }
    }
#endif
