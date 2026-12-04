import PRKitCore
import PRKitDesign
import SwiftUI

/// Button anchoring the Add reviewer picker: a popover on macOS and regular-width iPad, and a sheet on compact iPhone.
struct PRAddReviewerButton: View {
    let session: PRSession
    let compact: Bool
    #if os(macOS)
        private var isShowingBinding: Binding<Bool> {
            Binding(
                get: { session.reviewerEditing.isShowing },
                set: { isShowing in
                    if isShowing {
                        session.openReviewers()
                    } else {
                        session.closeReviewers()
                    }
                }
            )
        }
    #else
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass

        private var isCompactWidth: Bool {
            horizontalSizeClass == .compact
        }

        private var isCompactSheetBinding: Binding<Bool> {
            Binding(
                get: { isCompactWidth && session.reviewerEditing.isShowing },
                set: { isShowing in
                    if isShowing {
                        session.openReviewers()
                    } else if isCompactWidth {
                        session.closeReviewers()
                    }
                }
            )
        }

        private var isPopoverBinding: Binding<Bool> {
            Binding(
                get: { !isCompactWidth && session.reviewerEditing.isShowing },
                set: { isShowing in
                    if isShowing {
                        session.openReviewers()
                    } else if !isCompactWidth {
                        session.closeReviewers()
                    }
                }
            )
        }
    #endif

    private var button: some View {
        Button {
            if session.reviewerEditing.isShowing {
                session.closeReviewers()
            } else {
                session.openReviewers()
            }
        } label: {
            Label("Add reviewer", systemImage: AppIcon.addReviewer.symbol)
        }
        .buttonStyle(PRButtonStyle(compact ? .secondary : .plain))
        .tint(Color.accentColor)
        .accessibilityLabel("Add reviewer")
        .accessibilityIdentifier("pr-reviewers-add")
    }

    var body: some View {
        #if os(macOS)
            button
                .popover(isPresented: isShowingBinding, attachmentAnchor: .rect(.bounds)) {
                    PRReviewersPanel(session: session)
                        .frame(width: PanelStyle.reviewerPopoverWidth, height: PanelStyle.reviewerPopoverHeight)
                        .presentationCompactAdaptation(.popover)
                }
        #else
            button
                .popover(isPresented: isPopoverBinding, attachmentAnchor: .rect(.bounds)) {
                    PRReviewersPanel(session: session)
                        .frame(width: PanelStyle.reviewerPopoverWidth, height: PanelStyle.reviewerPopoverHeight)
                        .presentationCompactAdaptation(.popover)
                }
                .sheet(isPresented: isCompactSheetBinding) {
                    PRReviewersPanel(session: session)
                        .presentationDetents([.medium, .large])
                }
        #endif
    }
}

/// Picker for requesting a reviewer on a PR: search by name or handle, pick a suggested collaborator/team (including
/// re-requesting someone who already reviewed), or enter any GitHub handle directly.
struct PRReviewersPanel: View {
    let session: PRSession
    @State private var query = ""
    @FocusState private var isSearching: Bool

    private var isOnline: Bool {
        session.model.network.isOnline
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.sm) {
                Text("Add reviewer")
                    .font(.appSubheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(action: session.closeReviewers) {
                    Label("Close", systemImage: AppIcon.close.symbol)
                        .labelStyle(.iconOnly)
                        .font(.appFootnote)
                        .foregroundStyle(Color.inkQuiet)
                        .frame(width: PRStyle.rowHeight, height: PRStyle.rowHeight)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pr-reviewers-close")
            }
            .padding(.leading, Space.lg)
            Divider()
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.groundCard)
        .prKitMacTextScaled()
        .presentedScrollMargins()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pr-reviewers-panel")
        .onChange(of: isOnline) { _, online in
            if online {
                Task { await session.loadReviewers(retry: true) }
            }
        }
        .task(id: query) {
            let trimmed = PRSession.normalizedHandle(query)
            guard trimmed.count >= 2 else {
                if !session.reviewerEditing.searchQuery.isEmpty
                    || session.reviewerEditing.searchResults != nil
                    || session.reviewerEditing.isSearching
                {
                    await session.searchReviewers(query: "")
                }
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else {
                return
            }
            await session.searchReviewers(query: trimmed)
        }
    }

    @ViewBuilder private var content: some View {
        switch session.reviewerEditing.load {
        case let .ready(repo):
            if let detail = session.content?.detail {
                picker(detail: detail, canEdit: repo.canEdit)
            } else {
                note("Reviewers can't be changed here.")
                    .accessibilityIdentifier("pr-reviewers-unavailable")
            }
        case .unavailable:
            note("Reviewers can't be changed here.")
                .accessibilityIdentifier("pr-reviewers-unavailable")
        case .notRead where !isOnline, .reading where !isOnline, .failed where !isOnline:
            Label("Reviewers need a network. They show when it's back.", systemImage: AppIcon.offline.symbol)
                .font(.appCaption)
                .foregroundStyle(Color.toneWaiting)
                .padding(Space.lg)
                .accessibilityIdentifier("pr-reviewers-offline")
        case .notRead, .reading:
            HStack(spacing: Space.sm) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading reviewers…")
                    .font(.appCaption)
                    .foregroundStyle(Color.inkQuiet)
            }
            .padding(Space.lg)
            .accessibilityIdentifier("pr-reviewers-loading")
        case let .failed(reason):
            VStack(alignment: .leading, spacing: Space.sm) {
                Text(reason)
                    .font(.appFootnote)
                    .foregroundStyle(Color.toneBad)
                    .accessibilityIdentifier("pr-reviewers-failed")
                Button("Try again") { Task { await session.loadReviewers(retry: true) } }
                    .buttonStyle(PRButtonStyle(.secondary))
                    .accessibilityIdentifier("pr-reviewers-retry")
            }
            .padding(Space.lg)
        }
    }

    private func note(_ words: String) -> some View {
        Text(words)
            .font(.appCaption)
            .foregroundStyle(Color.inkQuiet)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.lg)
    }

    private func picker(detail: PullRequestDetail, canEdit: Bool) -> some View {
        let suggestions = session.suggestedReviewers(in: detail, query: query)
        let directHandle = canEdit
            ? session.directReviewerHandle(for: query, in: detail, suggestions: suggestions)
            : nil

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Space.sm) {
                searchField(canEdit: canEdit, directHandle: directHandle, suggestions: suggestions)
                if !canEdit {
                    Text("You can't request reviewers on this PR.")
                        .font(.appCaption)
                        .foregroundStyle(Color.inkQuiet)
                        .accessibilityIdentifier("pr-reviewers-read-only")
                }
                if session.model.outbox != nil, !isOnline {
                    Label(
                        "You're offline. A change goes to GitHub when you're back online.",
                        systemImage: AppIcon.offline.symbol
                    )
                    .font(.appCaption)
                    .foregroundStyle(Color.toneWaiting)
                    .accessibilityIdentifier("pr-reviewers-waiting")
                }
                if let problem = session.reviewerEditing.problem {
                    Text(problem)
                        .font(.appFootnote)
                        .foregroundStyle(Color.toneBad)
                        .accessibilityIdentifier("pr-reviewers-problem")
                        .transition(.fold)
                }
            }
            .padding(PRStyle.inset)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let directHandle {
                        directHandleRow(directHandle)
                        Divider()
                    }
                    ForEach(suggestions) { candidate in
                        candidateRow(candidate, detail: detail, canEdit: canEdit)
                        Divider()
                    }
                    if suggestions.isEmpty, directHandle == nil {
                        emptyRow
                    }
                }
            }
        }
    }

    private func searchField(
        canEdit: Bool, directHandle: String?, suggestions: [PRRepoReviewers.Reviewer]
    ) -> some View {
        HStack(spacing: Space.xs) {
            Image(AppIcon.search)
                .font(.appCaption)
                .foregroundStyle(Color.inkQuiet)
            TextField("Search or enter GitHub handle", text: $query)
                .textFieldStyle(.plain)
                .font(.appFootnote)
                .autocorrectionDisabled()
            #if os(iOS)
                .textInputAutocapitalization(.never)
            #endif
                .focused($isSearching)
                .onSubmit {
                    guard canEdit else {
                        return
                    }
                    if let first = suggestions.first,
                       first.login.caseInsensitiveCompare(PRSession.normalizedHandle(query)) == .orderedSame
                    {
                        session.addReviewer(first)
                        query = ""
                    } else if let directHandle {
                        session.addReviewer(handle: directHandle)
                        query = ""
                    } else if suggestions.count == 1, let only = suggestions.first {
                        session.addReviewer(only)
                        query = ""
                    }
                }
                .accessibilityIdentifier("pr-reviewers-search")
            if session.reviewerEditing.isSearching {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .prField(isFocused: isSearching)
    }

    private func directHandleRow(_ handle: String) -> some View {
        let isSending = session.isSendingReviewer(handle.lowercased())
        return Button {
            session.addReviewer(handle: handle)
            query = ""
        } label: {
            HStack(spacing: Space.sm) {
                Image(AppIcon.addReviewer)
                    .font(.appFootnote)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: Space.lg)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text("Request @\(handle)")
                        .font(.appFootnote.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                    Text("Enter any GitHub username")
                        .font(.appCaption)
                        .foregroundStyle(Color.inkQuiet)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if isSending {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.sm)
            .frame(maxWidth: .infinity, minHeight: PRStyle.rowHeight, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isSending)
        .accessibilityLabel("Request \(handle)")
        .accessibilityIdentifier("pr-reviewer-direct-\(handle)")
    }

    @ViewBuilder
    private func candidateRow(
        _ candidate: PRRepoReviewers.Reviewer, detail: PullRequestDetail, canEdit: Bool
    ) -> some View {
        let isSending = session.isSendingReviewer(candidate.id)
        let isReRequest = session.isReRequest(candidate, in: detail)
        let line = HStack(spacing: Space.sm) {
            if candidate.team {
                PRTeamAvatar()
            } else {
                PRAvatar(author: .init(login: candidate.login, avatarUrl: candidate.avatarUrl))
            }
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(candidate.displayName)
                    .font(.appFootnote.weight(.semibold))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                if candidate.team {
                    Text("@\(candidate.login)")
                        .font(.appCaption)
                        .foregroundStyle(Color.inkQuiet)
                        .lineLimit(1)
                } else if let name = candidate.name, !name.isEmpty,
                          name.caseInsensitiveCompare(candidate.login) != .orderedSame
                {
                    Text(name)
                        .font(.appCaption)
                        .foregroundStyle(Color.inkQuiet)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Space.xs)
            if isSending {
                ProgressView()
                    .controlSize(.mini)
            } else if isReRequest {
                Text("Re-request")
                    .font(.appCaption)
                    .foregroundStyle(Color.inkQuiet)
            } else if candidate.recent {
                Text("Recent")
                    .font(.appCaption)
                    .foregroundStyle(Color.inkQuiet)
            }
            if canEdit, !isSending {
                Image(AppIcon.add)
                    .font(.appCaption.weight(.semibold))
                    .foregroundStyle(Color.inkQuiet)
            }
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.sm)
        .frame(maxWidth: .infinity, minHeight: PRStyle.rowHeight, alignment: .leading)
        .contentShape(.rect)

        if canEdit {
            Button { session.addReviewer(candidate) } label: { line }
                .buttonStyle(.plain)
                .disabled(isSending)
                .reviewerCandidateRow(candidate, isReRequest: isReRequest)
        } else {
            line
                .accessibilityElement(children: .ignore)
                .reviewerCandidateRow(candidate, isReRequest: isReRequest)
        }
    }

    @ViewBuilder private var emptyRow: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            note("No suggested reviewers. Type a GitHub handle above.")
                .accessibilityIdentifier("pr-reviewers-empty")
        } else {
            note("No reviewer matches \"\(trimmed)\".")
                .accessibilityIdentifier("pr-reviewers-no-match")
        }
    }
}

/// Circular team badge matching `PRAvatar`'s size for team reviewers in the Reviews card and picker.
struct PRTeamAvatar: View {
    #if os(macOS)
        private var size: CGFloat {
            20 * MacTextSize.layoutScale
        }
    #else
        @ScaledMetric(relativeTo: .caption2) private var size: CGFloat = 20
    #endif

    var body: some View {
        Image(AppIcon.team)
            .font(.appCaption2)
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .background(Color.groundFill, in: Circle())
    }
}

private extension View {
    func reviewerCandidateRow(_ candidate: PRRepoReviewers.Reviewer, isReRequest: Bool) -> some View {
        let label = isReRequest ? "Re-request \(candidate.displayName)" : "Request \(candidate.displayName)"
        return accessibilityLabel(label)
            .accessibilityIdentifier("pr-reviewer-option-\(candidate.login)")
    }
}
