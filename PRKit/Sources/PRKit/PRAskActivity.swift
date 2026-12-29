import PRKitCore
import PRKitDesign
import SwiftUI

/// A PR's Ask AI chat status: still going, answered and unread, or an existing active chat on that PR.
/// One per PR; several can go at once. Kept while the app runs.
struct PRAskActivity: Equatable {
    enum Phase: Equatable {
        /// The agent at work, in its own words ("Reading the repo").
        case working(String)
        /// It answered while the sheet was away, and the answer has not been read.
        case answered
        /// An existing Ask AI chat on this PR, idle and already read (or hydrated on PR open).
        case active

        var isWorking: Bool {
            if case .working = self {
                true
            } else {
                false
            }
        }
    }

    let ref: PullRequestRef
    var phase: Phase
    var updatedAt: Date?

    var words: String {
        words(now: .now)
    }

    func words(now: Date, format: ThreadTimeFormat = ThreadTimeFormat()) -> String {
        switch phase {
        case let .working(activity): activity.hasSuffix("…") ? activity : activity + "…"
        case .answered: "Answer ready"
        case .active:
            if let updatedAt {
                "Active chat · \(format.age(updatedAt, now: now))"
            } else {
                "Active chat"
            }
        }
    }

    var isWorking: Bool {
        phase.isWorking
    }

    /// Only in-flight work and unread answers claim a line on the PR list's rows; an already-read active chat shows on
    /// the PR's own page and diff (toolbar button and lower status bar).
    var showsOnListRow: Bool {
        phase != .active
    }
}

extension PRsModel {
    /// Marks Ask AI chat activity on `ref` locally so Active reviews updates immediately ahead of the next list sync.
    func noteAskChat(on ref: PullRequestRef, at date: Date = .now, onlyIfMissing: Bool = false) {
        let key = ref.normalizedAskKey
        if onlyIfMissing {
            let alreadyMarked = localAskChats[key] != nil || rows.contains {
                $0.repo.caseInsensitiveCompare(ref.repo) == .orderedSame
                    && $0.number == ref.number && $0.hasAskChat
            }
            if alreadyMarked {
                return
            }
        }
        let iso = date.ISO8601Format()
        if let existing = localAskChats[key],
           let existingDate = try? Date(existing, strategy: .iso8601), existingDate >= date
        {
            return
        }
        localAskChats[key] = iso
    }

    /// The sheet went away with the agent still at work: the model keeps reading the chat, as the sheet did, until it
    /// answers, and the answer then waits as unread. Each PR's chat is read on its own.
    func followAskAway(_ ref: PullRequestRef) {
        askAwayFollows[ref]?.cancel()
        askAwayFollows[ref] = Task { [weak self] in
            var failures = 0
            var version: String?
            while !Task.isCancelled {
                guard let self else {
                    return
                }
                do {
                    let read = try await readAsk(ref, after: version)
                    failures = 0
                    guard !Task.isCancelled else {
                        return
                    }
                    guard let chat = read?.chat else {
                        try? await sleep(PRSession.askPollWait(afterFailures: 0, isHeld: true))
                        continue
                    }
                    version = read?.version
                    let next: PRAskActivity? = if chat.isWorking {
                        PRAskActivity(ref: ref, phase: .working(chat.activity ?? "Thinking"))
                    } else if !chat.messages.isEmpty {
                        PRAskActivity(ref: ref, phase: .answered)
                    } else {
                        nil
                    }
                    // Read again and again: the PR list is drawn again only when the line says something else.
                    if askActivities[ref] != next {
                        withAnimation(AppMotion.swap) { askActivities[ref] = next }
                    }
                    if !chat.isWorking {
                        askAwayFollows[ref] = nil
                        return
                    }
                } catch {
                    guard !Task.isCancelled else {
                        return
                    }
                    failures += 1
                    version = nil
                }
                try? await sleep(PRSession.askPollWait(afterFailures: failures, isHeld: version != nil))
            }
        }
    }

    /// Wakes every background Ask chat follower (on foreground resume or network return) so none sit in backoff.
    func wakeAskAwayFollows() {
        for ref in Array(askAwayFollows.keys) {
            followAskAway(ref)
        }
    }

    /// The sheet shows this PR's chat again: it reads the chat itself, and an unread answer becomes an active chat.
    func askSheetOpened(_ ref: PullRequestRef) {
        askAwayFollows.removeValue(forKey: ref)?.cancel()
        if askActivities[ref]?.phase == .answered {
            withAnimation(AppMotion.swap) { askActivities[ref] = PRAskActivity(ref: ref, phase: .active) }
        }
    }

    /// What the sheet last read, while it shows: working, active when messages exist, or nothing when empty.
    func askSheetRead(_ ref: PullRequestRef, chat: PRAskChat?, isOnItsWay: Bool) {
        if chat?.messages.contains(where: \.isJai) == true {
            noteAskChat(on: ref, onlyIfMissing: true)
        }
        let next: PRAskActivity? = if chat?.isWorking == true || isOnItsWay {
            PRAskActivity(ref: ref, phase: .working(chat?.activity ?? "Thinking"))
        } else if let chat, !chat.messages.isEmpty {
            PRAskActivity(ref: ref, phase: .active)
        } else {
            nil
        }
        if askActivities[ref] != next {
            withAnimation(AppMotion.swap) { askActivities[ref] = next }
        }
    }

    /// Hydrates a PR's Ask AI status when its screen opens: reflects working or existing chats without requiring the
    /// user to open the Ask sheet first, preserves an unread answer until opened, and follows a working chat in the
    /// background when the sheet is closed.
    func askHydrated(
        _ ref: PullRequestRef, chat: PRAskChat, isOnItsWay: Bool, isSheetOpen: Bool, startsFollowIfWorking: Bool = true
    ) {
        if chat.messages.contains(where: \.isJai) {
            noteAskChat(on: ref, onlyIfMissing: true)
        }
        if isSheetOpen {
            askSheetRead(ref, chat: chat, isOnItsWay: isOnItsWay)
            return
        }
        let next: PRAskActivity? = if chat.isWorking || isOnItsWay {
            PRAskActivity(ref: ref, phase: .working(chat.activity ?? "Thinking"))
        } else if !chat.messages.isEmpty {
            PRAskActivity(ref: ref, phase: askActivities[ref]?.phase == .answered ? .answered : .active)
        } else {
            nil
        }
        if askActivities[ref] != next {
            withAnimation(AppMotion.swap) { askActivities[ref] = next }
        }
        if startsFollowIfWorking, chat.isWorking, askAwayFollows[ref] == nil {
            followAskAway(ref)
        }
    }
}

public extension PRKitController {
    /// Whether the PR on top of the PRs tab has a chat working or answered and unread: the host's bar shows it there,
    /// and nowhere else.
    var hasAskActivityOnScreen: Bool {
        askActivityOnScreen != nil
    }

    internal var askActivityOnScreen: PRAskActivity? {
        navigation.routes.last.flatMap { model.askActivities[$0.session.ref] }
    }

    /// Opens the chat of the PR on top.
    internal func openAskOnScreen() {
        navigation.routes.last?.session.openAsk()
    }

    #if DEBUG
        /// A UI test's live chat on `ref`: working, or answered and unread.
        func showAskActivity(on ref: PullRequestRef, answered: Bool) {
            model.noteAskChat(on: ref)
            model.askActivities[ref] = PRAskActivity(ref: ref, phase: answered ? .answered : .working("Reading the repo"))
        }
    #endif
}

/// The chat of the PR on screen in one line: a spinner and what the agent is doing, or a green tick and Answer ready.
/// The tab bar's bottom accessory holds it, on a PR's pages only; a tap opens the chat.
public struct PRAskStatusBar: View {
    let kit: PRKitController
    #if os(iOS)
        @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    #endif

    public init(_ kit: PRKitController) {
        self.kit = kit
    }

    private var isInline: Bool {
        #if os(iOS)
            placement == .inline
        #else
            false
        #endif
    }

    public var body: some View {
        if let activity = kit.askActivityOnScreen {
            PRSelectableAction { kit.openAskOnScreen() } label: {
                HStack(spacing: Space.sm) {
                    PRAskStatusMark(phase: activity.phase, font: .appFootnote.weight(.semibold))
                    Text(activity.words)
                        .font(.appFootnote.weight(.semibold))
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                    Spacer(minLength: Space.xs)
                    if !isInline {
                        Text("Ask AI")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, Space.lg)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .animation(AppMotion.swap, value: activity.phase)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Ask AI: \(activity.words)")
            .accessibilityHint("Opens the chat")
            .accessibilityIdentifier("pr-ask-status-bar")
        }
    }
}

/// The spinner while the agent works; a green tick once it has answered unread; an accent chat bubble for an active chat.
struct PRAskStatusMark: View {
    let phase: PRAskActivity.Phase
    var font: Font = .appFootnote.weight(.semibold)

    var body: some View {
        Group {
            switch phase {
            case .working:
                ProgressView()
                    .controlSize(.small)
            case .answered:
                Image(AppIcon.done)
                    .font(font)
                    .foregroundStyle(Color.toneGood)
            case .active:
                Image(AppIcon.awaitingReply)
                    .font(font)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .transition(.opacity)
    }
}

/// The chats a list's rows show, by PR, and the way to open one: set by the PRs tab (`PRsView`), empty elsewhere.
struct PRAskLines {
    var activities: [PullRequestRef: PRAskActivity] = [:]
    var open: (PullRequestRef) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var askLines = PRAskLines()
}

/// A PR's live chat on its row's rail, as the ticket line is: the bar's mark and words, then Ask AI. The whole line
/// opens the PR with its chat, 44 pt tall at least.
struct PRAskLine: View {
    let activity: PRAskActivity
    var now: Date = .now
    let open: () -> Void

    var body: some View {
        let words = activity.words(now: now)
        PRSelectableAction(action: open) {
            HStack(spacing: Space.sm) {
                PRAskStatusMark(phase: activity.phase, font: .appCaption.weight(.semibold))
                    .frame(width: PrListGrid.state)
                Text(words)
                    .font(.appCaption.weight(.semibold))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                Spacer(minLength: Space.xs)
                Text("Ask AI")
                    .font(.appCaption)
                    .foregroundStyle(Color.secondary)
            }
            .frame(minHeight: PRStyle.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(AppMotion.swap, value: activity.phase)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Ask AI: \(words)")
        .accessibilityHint("Opens the chat")
        .accessibilityIdentifier("pr-row-ask-\(activity.ref.repo)#\(activity.ref.number)")
    }
}
