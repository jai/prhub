import PRKitCore
import PRKitDesign
import QuartzCore
import SwiftUI

/// Times one open of the diff: from the tap to the first screen tick after rows are laid out. That tick means the frame
/// is committed and the main thread is free.
@MainActor
@Observable
final class DiffOpenTimer {
    private(set) var milliseconds: Double?
    private var startedAt: CFTimeInterval
    private var link: CADisplayLink?

    init(startedAt: CFTimeInterval) {
        self.startedAt = startedAt
    }

    func restart() {
        startedAt = CACurrentMediaTime()
        milliseconds = nil
    }

    func contentLaidOut() {
        guard link == nil, milliseconds == nil else {
            return
        }
        #if os(iOS)
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        #else
            // The Mac has no display link here; the next turn of the run loop is after the frame is drawn.
            DispatchQueue.main.async { self.milliseconds = (CACurrentMediaTime() - self.startedAt) * 1000 }
        #endif
    }

    @objc private func tick() {
        milliseconds = (CACurrentMediaTime() - startedAt) * 1000
        link?.invalidate()
        link = nil
    }
}

/// One PR: its description and conversation, with a way into its diff (`PRDiffScreen`), which is pushed over it. All of
/// it comes from the session. Anything below that keeps state of its own, such as a half-typed comment, goes when the
/// session does, through the `.id`.
struct PRScreen: View {
    @Bindable var session: PRSession
    @Environment(\.pullRequestOpener) private var opener

    var body: some View {
        PRLoadedContent(session: session) { content in
            PRDescriptionView(
                session: session, detail: content.detail,
                showDiff: { opener?.showDiff(of: session) }, reviewChanges: { opener?.reviewChanges(of: session) }
            )
            .heldRefreshable(
                report: { [session] in session.model.onEvent($0) }, action: { [session] in await session.pullToRefresh() }
            )
        }
        // Inside the Ask sheet's modifier, so the sheet has its own (`pullRequestActions`).
        .pullRequestLinks(session, from: .page)
        .id(ObjectIdentifier(session))
        .navigationTitle(session.label)
        .inlineNavigationTitle()
        .macBackButton { opener?.stack.backFromPullRequest() }
        .pullRequestActions(session, showsAsk: !session.isDiffOnScreen)
        .duoPrefersToolbarItems()
        .onAppear { session.hasShownDescription = true }
        .task(id: ObjectIdentifier(session)) { await session.loadIfNeeded() }
    }
}

/// A PR's diff, pushed over its PR: Back is the PR. The bars leave as the code is read, and the panel of files and key
/// lines is over it on a phone and beside it where there is room.
struct PRDiffScreen: View {
    @Bindable var session: PRSession
    @Environment(\.pullRequestOpener) private var opener

    var body: some View {
        PRLoadedContent(session: session) { content in
            switch content.diff {
            case let .document(document, rows):
                PRDiffPage(session: session, document: document, rows: rows)
            case .tooLarge:
                ContentUnavailableView(
                    "Diff too large", systemImage: "doc.text.magnifyingglass",
                    description: Text("GitHub won't supply a diff this big. Use Open in GitHub.")
                )
            }
        }
        .pullRequestLinks(session, from: .diff)
        .id(ObjectIdentifier(session))
        .navigationTitle("Files changed")
        .navigationSubtitle(session.label)
        .inlineNavigationTitle()
        .macBackButton { opener?.stack.back() }
        .toolbar {
            if session.content != nil {
                ToolbarItem(placement: .primaryAction) {
                    DiffDisplayButton(session: session)
                }
                .duoHighPriority()
                #if os(macOS)
                    ToolbarItem(placement: .primaryAction) {
                        DiffPanelToggleButton(session: session)
                    }
                #endif
            }
        }
        .pullRequestActions(session, showsAsk: session.isDiffOnScreen)
        .duoPrefersToolbarItems()
        .phoneBarsHidden(session.barsHidden)
        .animation(AppMotion.fold, value: session.barsHidden)
        .onAppear { session.diffAppeared() }
        .onDisappear {
            PRPlatform.endEditing()
            session.diffDisappeared()
        }
        .onChange(of: session.timer.milliseconds) { report() }
        .task(id: ObjectIdentifier(session)) { await session.loadIfNeeded() }
    }

    private func report() {
        guard case let .document(document, _) = session.content?.diff,
              let milliseconds = session.timer.milliseconds
        else {
            return
        }
        #if DEBUG
            print("PRBENCH \(session.summary(document))")
        #endif
        session.report(document: document, milliseconds: milliseconds)
    }
}

/// A PR's screen while it is read from GitHub, when that fails, and once it is there.
private struct PRLoadedContent<Content: View>: View {
    let session: PRSession
    @ViewBuilder let content: (PRContent) -> Content

    var body: some View {
        Group {
            switch session.state {
            case .reading:
                Text("Reading this PR from GitHub")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed where session.isNotSavedOffline:
                // A PR never read on this device, opened with no network: it comes once the network does.
                ContentUnavailableView {
                    Label("This PR isn't saved on this device", systemImage: AppIcon.offline.symbol)
                } description: {
                    Text("It opens when you're back online.")
                }
                .accessibilityIdentifier("pr-not-saved-offline")
            case let .failed(reason):
                ContentUnavailableView {
                    Label("Couldn't read this PR", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(reason)
                } actions: {
                    Button("Try again") { Task { await session.retry() } }
                        .buttonStyle(PRButtonStyle(.secondary))
                }
            case let .ready(content):
                self.content(content)
                    .transition(.opacity)
            }
        }
        .onChange(of: session.model.network.isOnline) { _, isOnline in
            if isOnline, case .failed = session.state {
                Task { await session.retry() }
            }
        }
    }
}

private extension View {
    /// Ask AI and Open in GitHub, on the PR and on its diff. Only the screen on top shows the Ask sheet: the PR stays
    /// under its diff, and two sheets on one flag would fight.
    func pullRequestActions(_ session: PRSession, showsAsk: Bool) -> some View {
        modifier(PRAskSheetPresenter(session: session, showsAsk: showsAsk))
            .task(id: AskHydrationKey(session: ObjectIdentifier(session), isOffered: session.offersAsk, isTop: showsAsk)) {
                if showsAsk {
                    await session.hydrateAskIfNeeded()
                }
            }
            .toolbar {
                if session.content != nil, session.offersAsk || session.askSetupProblem != nil {
                    ToolbarItem(placement: .primaryAction) {
                        PRAskToolbarButton(session: session)
                    }
                    .duoHighPriority()
                }
                if let url = session.content.flatMap({ URL(string: $0.detail.url) }) {
                    ToolbarItem(placement: .primaryAction) {
                        // A tap opens GitHub. A long press, or a click and hold on the Mac, offers the link itself.
                        Menu {
                            Button("Copy link", systemImage: AppIcon.copyLink.symbol) { Pasteboard.copy(url.absoluteString) }
                                .accessibilityIdentifier("pr-link-copy")
                            ShareLink(item: url)
                                .accessibilityIdentifier("pr-link-share")
                        } label: {
                            Label("Open in GitHub", systemImage: AppIcon.openInGitHub.symbol)
                        } primaryAction: {
                            PRPlatform.openExternally(url)
                        }
                        .menuIndicator(.hidden)
                        .accessibilityIdentifier("open-in-github")
                        .accessibilityValue(url.absoluteString)
                    }
                }
            }
    }

    /// The system's Back and Forward on the Mac walk a history, which is not where a PR came from. This is one Back, which
    /// does what the stack says.
    @ViewBuilder func macBackButton(_ back: @escaping () -> Void) -> some View {
        #if os(macOS)
            modifier(MacBackButton(back: back))
        #else
            self
        #endif
    }
}

/// The Ask sheet. An answer's links: a comment on this PR closes the sheet onto it, and another PR opens on this screen's
/// stack once the sheet has gone (jai/prhub#218). Opened from inside the sheet, on the Mac the PR never came up: Ask
/// closed and the page stayed as it was. Either the push was lost while the sheet closed, or the handler the sheet had
/// wasn't the stack's; opening after the sheet has gone, with the opener handed on by name, is right for both.
private struct PRAskSheetPresenter: ViewModifier {
    let session: PRSession
    let showsAsk: Bool
    /// Handed on by name to a pushed screen (`PullRequestDestination`): on the Mac a pushed screen doesn't get what is
    /// set on its stack, the stack's link handler included.
    @Environment(\.pullRequestOpener) private var opener
    /// This screen's link handler: only for a link the opener can't read.
    @Environment(\.openURL) private var onward

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: Binding(get: { showsAsk && session.isShowingAsk }, set: { session.isShowingAsk = $0 }),
            onDismiss: { [session, opener, onward] in
                guard let url = session.linkAfterAsk else {
                    return
                }
                session.linkAfterAsk = nil
                if let link = PRLink(url: url), let opener {
                    opener.open(link)
                } else {
                    onward(url)
                }
            },
            content: {
                PRAskSheet(session: session)
                    .pullRequestLinks(session, from: .ask)
            }
        )
    }
}

#if os(macOS)
    private struct MacBackButton: ViewModifier {
        let back: () -> Void

        func body(content: Content) -> some View {
            content
                .navigationBarBackButtonHidden(true)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        Button("Back", systemImage: "chevron.left", action: back)
                            .keyboardShortcut("[", modifiers: .command)
                    }
                }
        }
    }

    /// Toggles the diff's Files & Key lines sidebar from the macOS window toolbar.
    private struct DiffPanelToggleButton: View {
        let session: PRSession
        @Environment(\.handedness) private var handedness

        var body: some View {
            let isOpen = session.isPanelOpen
            Group {
                if isOpen {
                    button(isOpen: isOpen)
                        .buttonStyle(.glassProminent)
                        .tint(.accentColor)
                } else {
                    button(isOpen: isOpen)
                }
            }
            .help(isOpen ? "Hide files and key lines (⌥⌘S)" : "Show files and key lines (⌥⌘S)")
            .accessibilityLabel(isOpen ? "Hide panel" : "Show panel")
            .accessibilityValue(isOpen ? "open" : "closed")
            .accessibilityIdentifier("diff-files")
        }

        private func button(isOpen: Bool) -> some View {
            let symbol = handedness == .left ? AppIcon.sidebarLeft.symbol : AppIcon.details.symbol
            return Button { session.togglePanel() } label: {
                Label(isOpen ? "Hide panel" : "Show panel", systemImage: symbol)
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
        }
    }

    struct MacNextPullRequestAction: Equatable {
        let target: PullRequestRef
        let perform: @MainActor () -> Void

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.target == rhs.target
        }
    }

    extension FocusedValues {
        @Entry var nextPullRequestAction: MacNextPullRequestAction?
    }

    /// Pull Request → Next PR (⌘]) synchronized with the active PRs window.
    public struct MacPullRequestCommands: Commands {
        @FocusedValue(\.nextPullRequestAction) private var nextPullRequest

        public init() {}

        public var body: some Commands {
            CommandMenu("Pull Request") {
                Button("Next PR") {
                    nextPullRequest?.perform()
                }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(nextPullRequest == nil)
            }
        }
    }
#endif

private struct AskHydrationKey: Hashable {
    let session: ObjectIdentifier
    let isOffered: Bool
    let isTop: Bool
}

/// Ask AI in a PR's toolbar. Highlighted in the accent's prominent glass whenever this PR has an Ask AI chat — pulsing
/// while the agent works, badged once it has answered unread, and cleanly highlighted for an existing active chat.
private struct PRAskToolbarButton: View {
    let session: PRSession

    private var phase: PRAskActivity.Phase? {
        session.model.askActivities[session.ref]?.phase
    }

    private var statusValue: String {
        switch phase {
        case .working: "Working"
        case .answered: "Answer ready"
        case .active: "Active chat"
        case nil: ""
        }
    }

    private var buttonLabel: String {
        statusValue.isEmpty ? "Ask AI" : "Ask AI, \(statusValue)"
    }

    var body: some View {
        let phase = phase
        let isWorking = phase?.isWorking == true
        Group {
            if phase != nil {
                button(isWorking: isWorking)
                    .buttonStyle(.glassProminent)
                    .tint(.accentColor)
            } else {
                button(isWorking: false)
            }
        }
        .badge(phase == .answered ? Text(verbatim: "1") : nil)
    }

    private func button(isWorking: Bool) -> some View {
        Button { session.openAsk() } label: {
            Label("Ask AI", systemImage: AppIcon.awaitingReply.symbol)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: isWorking)
        }
        .accessibilityLabel(buttonLabel)
        .accessibilityValue(statusValue)
        .accessibilityIdentifier("pr-ask")
    }
}
