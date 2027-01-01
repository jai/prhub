import PRKitCore
import PRKitDesign
import SwiftUI

/// A PR's screen on a navigation stack: the PR, or its diff pushed over it, so Back from the diff is the PR.
enum PRRoute: Hashable {
    case pullRequest(PRSession)
    case diff(PRSession)

    var session: PRSession {
        switch self {
        case let .pullRequest(session), let .diff(session): session
        }
    }

    /// What opening a PR pushes: the PR, and its diff over it when the diff was asked for.
    static func opening(_ session: PRSession, showsDiff: Bool) -> [PRRoute] {
        showsDiff ? [.pullRequest(session), .diff(session)] : [.pullRequest(session)]
    }
}

/// What a PR's screens do to the stack they are on.
@MainActor
struct PRStack {
    /// Puts these screens on the stack: on top of it, or from the iPad's list in place of the PR on show.
    let show: ([PRRoute]) -> Void
    /// One screen back: from a diff to its PR.
    let back: () -> Void
    /// Back from a PR, on the Mac: the PRs tab's returns to the list, another tab's goes one step.
    let backFromPullRequest: () -> Void
    /// Off a diff and its PR together, once its review is sent: the PRs tab's returns to the list, another tab's to the
    /// screen the PR was opened from (Jai's feedback, build 305).
    let leaveDiff: () -> Void
}

extension PRStack {
    /// A tab's stack of any screens, which a PR goes on top of.
    static func path(_ path: Binding<NavigationPath>, backGoesToRoot: Bool) -> PRStack {
        let back = {
            if !path.wrappedValue.isEmpty {
                path.wrappedValue.removeLast()
            }
        }
        return PRStack(
            show: { routes in
                var next = path.wrappedValue
                routes.forEach { next.append($0) }
                path.wrappedValue = next
            },
            back: back,
            backFromPullRequest: {
                if backGoesToRoot {
                    path.wrappedValue = NavigationPath()
                } else {
                    back()
                }
            },
            leaveDiff: {
                if backGoesToRoot {
                    path.wrappedValue = NavigationPath()
                } else {
                    // A diff is always pushed over its PR.
                    path.wrappedValue.removeLast(min(2, path.wrappedValue.count))
                }
            }
        )
    }

    /// The PRs tab's own stack: a PR goes on top, and Back from a PR is the list.
    static func routes(_ routes: Binding<[PRRoute]>) -> PRStack {
        PRStack(
            show: { routes.wrappedValue += $0 },
            back: { _ = routes.wrappedValue.popLast() },
            backFromPullRequest: { routes.wrappedValue = [] },
            leaveDiff: { routes.wrappedValue = [] }
        )
    }

    /// The iPad's list: a PR picked there replaces the one in the detail, and whatever was over it.
    static func replacing(_ routes: Binding<[PRRoute]>) -> PRStack {
        PRStack(
            show: { next in withAnimation(AppMotion.swap) { routes.wrappedValue = next } },
            back: { routes.wrappedValue = [] },
            backFromPullRequest: { routes.wrappedValue = [] },
            leaveDiff: { routes.wrappedValue = [] }
        )
    }
}

/// Opens PRs on the stack it belongs to: a PR link, a row's Review shortcut, a PR's own Review changes, and Next PR.
@MainActor
struct PullRequestOpener {
    let model: PRsModel
    let stack: PRStack
    let nextInQueue: ((PullRequestRef) -> PullRequestRef?)?
    let replaceWithPullRequest: (([PRRoute]) -> Void)?

    init(
        model: PRsModel,
        stack: PRStack,
        nextInQueue: ((PullRequestRef) -> PullRequestRef?)? = nil,
        replaceWithPullRequest: (([PRRoute]) -> Void)? = nil
    ) {
        self.model = model
        self.stack = stack
        self.nextInQueue = nextInQueue
        self.replaceWithPullRequest = replaceWithPullRequest
    }

    /// A PR a link names, on its page scrolled to the comment the link names, if any (jai/prhub#218).
    func open(_ link: PRLink, source: PROpenReport.Source = .link) {
        let session = model.session(for: link.ref, source: source)
        session.linkedComment = link.comment.map(PRLinkedComment.init)
        stack.show(PRRoute.opening(session, showsDiff: link.showsDiff))
    }

    /// The Review shortcut: the PR with its diff on top, and the panel open on its key lines.
    func review(_ ref: PullRequestRef, source: PROpenReport.Source = .link) {
        let session = model.session(for: ref, source: source)
        session.opensPanelOnArrival = true
        stack.show(PRRoute.opening(session, showsDiff: true))
    }

    /// Files changed: the diff over its PR, the panel waiting for its button.
    func showDiff(of session: PRSession) {
        stack.show([.diff(session)])
    }

    /// A PR's Review changes: its diff with the panel open on the key lines, as the Review shortcut lands.
    func reviewChanges(of session: PRSession) {
        session.opensPanelOnArrival = true
        stack.show([.diff(session)])
    }

    /// The next PR in the active queue after `ref`, if any.
    func nextPullRequest(after ref: PullRequestRef) -> PullRequestRef? {
        nextInQueue?(ref)
    }

    /// Moves directly from `ref` to the next PR in the queue, replacing the open PR route so Back still returns to the list.
    @discardableResult
    func openNext(after ref: PullRequestRef) -> Bool {
        guard let nextRef = nextPullRequest(after: ref) else {
            return false
        }
        let session = model.session(for: nextRef, source: .list)
        let route = PRRoute.opening(session, showsDiff: false)
        if let replaceWithPullRequest {
            replaceWithPullRequest(route)
        } else {
            stack.show(route)
        }
        return true
    }
}

extension EnvironmentValues {
    @Entry var pullRequestOpener: PullRequestOpener?
}

/// Goes on a `NavigationStack`, not inside it: pushed screens take their environment from the stack. A PR link in any of
/// them then pushes the PR on this stack, so Back returns to where the link was.
struct PullRequestLinks: ViewModifier {
    @Environment(PRsModel.self) private var model
    @Environment(\.openURL) private var openURL
    let stack: PRStack
    var nextInQueue: ((PullRequestRef) -> PullRequestRef?)?
    var replaceWithPullRequest: (([PRRoute]) -> Void)?

    func body(content: Content) -> some View {
        let opener = PullRequestOpener(
            model: model,
            stack: stack,
            nextInQueue: nextInQueue,
            replaceWithPullRequest: replaceWithPullRequest
        )
        content
            .environment(\.openURL, OpenURLAction { url in
                guard let link = PRLink(url: url) else {
                    openURL(url)
                    return .handled
                }
                opener.open(link)
                return .handled
            })
            .environment(\.pullRequestOpener, opener)
    }
}

/// Goes inside the `NavigationStack`: a PR and its diff.
struct PullRequestDestination: ViewModifier {
    /// Handed on by name: on the Mac a pushed screen doesn't get what is set on its stack.
    @Environment(\.pullRequestOpener) private var opener

    func body(content: Content) -> some View {
        content.navigationDestination(for: PRRoute.self) { route in
            Group {
                switch route {
                case let .pullRequest(session): PRScreen(session: session)
                case let .diff(session): PRDiffScreen(session: session)
                }
            }
            .reviewToast(route.session.model, isVisible: !route.session.isShowingAsk)
            .environment(\.pullRequestOpener, opener)
            .pushedOnMac()
        }
    }
}

extension View {
    /// On a `NavigationStack` with `PRRoute`s in it, which its PR links push onto.
    func opensPullRequestLinks(
        on stack: PRStack,
        nextInQueue: ((PullRequestRef) -> PullRequestRef?)? = nil,
        replaceWithPullRequest: (([PRRoute]) -> Void)? = nil
    ) -> some View {
        modifier(
            PullRequestLinks(
                stack: stack,
                nextInQueue: nextInQueue,
                replaceWithPullRequest: replaceWithPullRequest
            )
        )
    }
}
