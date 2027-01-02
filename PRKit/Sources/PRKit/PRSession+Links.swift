import PRKitCore
import SwiftUI

/// A comment a tapped link named, waiting for the PR's page to show it (jai/prhub#218). Each ask is new, so the same
/// link tapped twice still brings the comment back.
struct PRLinkedComment: Equatable {
    let anchor: PRCommentAnchor
    private let ask = UUID()

    init(_ anchor: PRCommentAnchor) {
        self.anchor = anchor
    }
}

/// Where a PR's words are when one of their links is tapped.
enum PRLinkPlace {
    /// Its page: the description, the conversation and the cards on it.
    case page
    /// Its diff, pushed over its page.
    case diff
    /// Its Ask AI sheet, over the page or the diff.
    case ask
}

extension PRSession {
    /// A link tapped in this PR's words (jai/prhub#218). Every link opens. One of this PR's comments shows on its page,
    /// scrolled to and marked, with the Ask sheet closed and the diff popped to get there; this PR itself shows its page
    /// or its diff as the link says; another PR opens over this one (from Ask, once the sheet has gone: `linkAfterAsk`);
    /// anything else goes `onward`, to the system, which
    /// opens GitHub's other pages in the browser. A page of this PR that PRHub doesn't show, and a comment its detail
    /// doesn't have, open on GitHub (`external`), with the screen left as it is.
    ///
    /// Before this, every PR link went to the stack's handler (`PullRequestLinks`), which pushed the PR under the Ask
    /// sheet, or on the iPad put it in place of itself: the sheet stayed up and the tap did nothing anyone could see.
    func follow(
        _ url: URL, from place: PRLinkPlace, opener: PullRequestOpener?, onward: OpenURLAction,
        external: @MainActor (URL) -> Void = { PRPlatform.openExternally($0) }
    ) {
        let onDiff = place == .diff || (place == .ask && isDiffOnScreen)
        switch PRLinkTarget(url, from: ref) {
        case let .comment(anchor):
            if let detail = content?.detail, detail.entryID(for: anchor) == nil {
                // Not in what PRHub has read: GitHub shows it, and the diff and the chat stay where they are.
                external(URL(string: "\(detail.url)#\(anchor.fragment)") ?? url)
                return
            }
            leave(place)
            if onDiff {
                opener?.stack.back()
            }
            linkedComment = PRLinkedComment(anchor)
        case let .thisPullRequest(showsDiff):
            leave(place)
            if showsDiff, !onDiff {
                opener?.showDiff(of: self)
            } else if !showsDiff, onDiff {
                opener?.stack.back()
            }
        case .gitHubPage:
            // Not `onward`: the stack's handler would push this PR again.
            external(url)
        case .pullRequest where place == .ask:
            // The screen under the sheet opens it once the sheet has gone (`PRAskSheetPresenter`). On the Mac, opened
            // from inside the sheet, the PR never came up: Ask closed and nothing else happened.
            linkAfterAsk = url
            leave(place)
        case .pullRequest:
            onward(url)
        case .elsewhere:
            onward(url)
        }
    }

    /// Out of the Ask sheet, keyboard first, so the screen under it is what the link shows.
    private func leave(_ place: PRLinkPlace) {
        guard place == .ask else {
            return
        }
        PRPlatform.endEditing()
        isShowingAsk = false
    }
}

extension View {
    /// Links in this PR's words go where `PRSession.follow` says, seen from `place`. Goes inside the stack's
    /// `PullRequestLinks`, which then takes another PR's link, and the system anything else.
    func pullRequestLinks(_ session: PRSession, from place: PRLinkPlace) -> some View {
        modifier(PRSessionLinks(session: session, place: place))
    }
}

private struct PRSessionLinks: ViewModifier {
    let session: PRSession
    let place: PRLinkPlace
    /// The stack's handler, or the system's outside a stack.
    @Environment(\.openURL) private var onward
    @Environment(\.pullRequestOpener) private var opener

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { [session, place, opener, onward] url in
            session.follow(url, from: place, opener: opener, onward: onward)
            return .handled
        })
    }
}
