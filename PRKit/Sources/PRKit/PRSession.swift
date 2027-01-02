import DurableNetworking
import Observation
import PRKitCore
import PRKitDesign
import QuartzCore
import SwiftUI

/// The diff side of a PR: either there is one, with its threads placed, or GitHub won't supply it.
enum PRDiff: Sendable {
    case document(DiffDocument, DiffRows)
    case tooLarge
}

/// What the screen shows, whole: a description and a diff that belong together.
struct PRContent: Sendable {
    let detail: PullRequestDetail
    let diff: PRDiff

    init(
        detail: PullRequestDetail, document: DiffDocument?, pending: [PRPendingComment] = [],
        changedLinesOnly: Bool = false, note: PRKeyLines.Item? = nil, keyLines: [PRKeyLines.Item] = [],
        longLines: DiffRows.LongLines = .init(), hidden: DiffRows.Hidden = .init()
    ) {
        self.detail = detail
        let threads = detail.reviewThreads.nodes
        diff = document.map {
            .document($0, DiffRows(
                document: $0, threads: threads, pending: pending, changedLinesOnly: changedLinesOnly, note: note,
                keyLines: keyLines, longLines: longLines, hidden: hidden
            ))
        } ?? .tooLarge
    }

    /// `hiddenLines`' texts join the document here, each once: a document that has them is passed on as it is.
    fileprivate func replacing(
        detail: PullRequestDetail? = nil, pending: [PRPendingComment], changedLinesOnly: Bool,
        note: PRKeyLines.Item? = nil, keyLines: [PRKeyLines.Item] = [], longLines: DiffRows.LongLines,
        hiddenLines: PRHiddenLines = .init()
    ) -> PRContent {
        guard case let .document(document, _) = diff else {
            return PRContent(detail: detail ?? self.detail, document: nil)
        }
        return PRContent(
            detail: detail ?? self.detail, document: document.showing(hiddenLines.texts), pending: pending,
            changedLinesOnly: changedLinesOnly, note: note, keyLines: keyLines, longLines: longLines,
            hidden: hiddenLines.shown
        )
    }
}

/// Saved scroll locations on a PR's description and diff, preserved across fold/unfold layout transitions.
struct PRScrollState: Equatable, Sendable {
    var descriptionOffsetY: CGFloat = 0
    var diffAnchor: DiffScrollAnchor?
}

/// Saved scroll location inside a PR's diff table, preserved across fold/unfold layout transitions.
struct DiffScrollAnchor: Equatable, Sendable {
    let section: Int
    let row: Int
    let offsetY: CGFloat
}

/// Asks the diff to show a place: a file, or a line in it. Each ask is new, so a second tap still moves it.
struct DiffJump: Equatable {
    let id = UUID()
    let path: String
    var line: Int?
    var side: PRDiffSide?
    /// A pending comment's id: its card is brought whole into view, its foot above the floating controls, and
    /// nothing else moves.
    var pending: String?
}

enum PRKeyLinesState: Sendable {
    case working
    case ready(PRKeyLines)
    case failed(String)

    /// The key lines' ids once ready: a new list redraws the diff's marks, the same one again does not.
    var itemIDs: [String] {
        guard case let .ready(lines) = self else {
            return []
        }
        return lines.items.map(\.id)
    }
}

enum PRChangeRequestCheckState: Equatable, Sendable {
    case idle
    case checking
    case ready(PRChangeRequestCheck)
    case failed(String)
}

enum PRSessionState: Sendable {
    case reading
    case failed(String)
    case ready(PRContent)
}

/// One open PR, and the only place its identity and content live: `ref` can't change, the content is only ever read for
/// that ref, and everything written goes to it. The screen holds no PR state of its own, so it can't show one PR under
/// another's name. Each tap makes a new session, and a session is equal only to itself.
@MainActor
@Observable
final class PRSession: Hashable {
    private static let changedLinesKey = "prChangedLinesOnly"
    /// Kept only once the reader turns wrapping off: wrapped is the default.
    static let scrollsLongLinesKey = "prScrollsLongLines"
    private static let contextKey = "prKeyLinesContext"

    let ref: PullRequestRef
    let timer: DiffOpenTimer
    let folds = FoldSet()
    let parseMilliseconds: Int
    let isPreloaded: Bool
    /// What opened it, what the phone had, and what its screen reads (`PRsModel.session`).
    let opening: PROpening
    private let tappedAt: CFTimeInterval
    private(set) var state: PRSessionState
    /// Said once, when content first shows (`PRKitEvent.contentShown`).
    private var hasReportedContent = false
    /// Line comments this device holds for the review they go out with, on a Worker without pending reviews. With
    /// one that has them, `pending` is the list and the device's part of it is `PRPendingSync`'s.
    private(set) var drafts: [PRDraftComment]
    /// Every comment of the review not submitted yet, GitHub's and this device's (`PRSession+Pending.swift`).
    private(set) var pending: [PRPendingComment]
    /// The diff has shown once: the timer counts from there, unless the PR opened on its diff.
    var hasShownDiff = false
    /// The PR's description has shown, so a diff after it was a tap of its own.
    var hasShownDescription = false
    /// The diff is the screen on top: it, and not the PR under it, shows the Ask sheet.
    var isDiffOnScreen = false
    /// The Review shortcut: the diff arrives with its panel open on the key lines.
    var opensPanelOnArrival = false
    /// Set here first, so a file folds under Jai's thumb. GitHub follows, and a refusal puts it back.
    var viewedFiles: Set<String> = []
    private(set) var changedLinesOnly: Bool
    /// Long lines wrapped or scrolled sideways, and the very long ones opened in full.
    private(set) var longLines: DiffRows.LongLines
    /// The lines the diff leaves out that the reader opened, and the files' texts read for them
    /// (`PRSession+Hidden.swift`).
    var hiddenLines = PRHiddenLines()
    private(set) var jump: DiffJump?
    var isShowingNavigator = false
    /// Key lines first; the panel shows Files alone where the Worker has none.
    var navigatorPage = PRNavigatorPage.keyLines
    /// Beside the diff where there is room, else over it (`PRPanelPlacement`). Set by the diff as its width changes.
    var panelPlacement = PRPanelPlacement.overlay
    /// The panel's column, put away by its button.
    var isPanelColumnHidden = false
    /// The file at the top of the diff's screen, as the reader scrolls: where Next file and Viewed start.
    var topFile: Int?
    /// Scroll state across description and diff, preserved across fold/unfold transitions without driving redraws.
    @ObservationIgnored var scrollState = PRScrollState()
    /// The key line being looked at: marked in the list and the diff, with its note under its line, until it's closed.
    private(set) var selectedKeyLine: PRKeyLines.Item?
    /// The key lines checked off, at the head they were checked at: one at another head shows none
    /// (`PRSession+Reviewed.swift`).
    var reviewedKeyLines: PRReviewedKeyLines?
    /// Ticks made on this device so far: an answer from the Worker asked for before the latest one would undo it.
    var keyLineMarks = 0
    /// The line of the document being commented on. The comment box sits above the keyboard, not in the diff.
    var composingLine: Int?
    /// The key line being commented on whose line the diff does not show: the same box, for a comment on its file
    /// (`PRSession+KeyLineDraft.swift`).
    var composingOffDiff: PRKeyLines.Item?
    /// Asks the PR's page to show its list of pending comments. Each ask is new, so a second one still moves it.
    var pendingListShows = 0
    /// The nav bar and tab bar have got out of the way of the code.
    var barsHidden = false
    /// Asking the PR's AI agent (`PRSession+Ask.swift`).
    var isShowingAsk = false
    /// The question being written. It belongs to what it is about, the PR or one line (`askAnchor`), so words
    /// written about the PR never go as a question about a line; and the model holds it, so it is still here when the
    /// PR opens again.
    var askDraft: String {
        get {
            access(keyPath: \.askDraft)
            return model.askDrafts[askDraftKey] ?? ""
        }
        set {
            withMutation(keyPath: \.askDraft) { model.askDrafts[askDraftKey] = newValue.isEmpty ? nil : newValue }
        }
    }

    /// The last question between its send and the chat having it, shown as sent meanwhile (`PRAskSend`).
    var askSend = PRAskSend.idle
    var askAnchor: PRAskQuestion.Anchor?
    var askChat: PRAskChat?
    /// Model and reasoning level explicitly picked in this Ask sheet; nil follows the active chat or saved default.
    var askModelOverride: PRAIModelChoice?
    var isSendingAsk = false
    /// Why the chat could not be read.
    var askError: PRAskReadProblem?
    /// Bumped when returning to foreground while idle so the Ask sheet refreshes once (`PRSession+Ask.swift`).
    var askFollowGeneration = 0
    /// Runtime handles for the active `followAsk()` loop (`PRSession+Ask.swift`).
    @ObservationIgnored let askFollow = PRAskFollowControl()
    /// Drafted reviews used on this device so far: a change redraws their cards (`PRSession+Ask.swift`).
    var askReviewsUsed = 0
    /// Linear comments on their way to Linear, by card (`PRSession+Ask.swift`).
    var askLinearPosting: Set<String> = []
    /// Why a Linear comment could not reach the Worker, by card; Linear's own refusals come back on the card.
    var askLinearProblems: [String: String] = [:]
    /// The unanswered question last told to the host (`PRKitEvent.askAnswerFailed`), so each is told once.
    var reportedAskFailure: String?
    var isKeyboardUp = false
    /// The line under the PR's actions: a write saved for later, a refusal, or a sample's note.
    var notice: PRNotice?
    /// The repo's labels as read for this PR, and what was put on or taken off here (`PRLabels.swift`).
    var labelEditing = PRLabelEditing()
    /// Suggested reviewers as read for this PR, and optimistic adds/removals (`PRReviewers.swift`).
    var reviewerEditing = PRReviewerEditing()
    private(set) var isUpdatingBranch = false
    private(set) var isMerged = false
    private(set) var isRewriting = false
    var changeRequestCheck = PRChangeRequestCheckState.idle
    let initialChangeRequestInfo: PRChangeRequestInfo?
    let initiallyQueuedReviewHead: String?
    var observedReview: (head: String, status: PRReviewJobStatus)?
    var reviewRequest: PRReviewRequest?
    @ObservationIgnored var reviewPollStart: (head: String, time: ContinuousClock.Instant)?
    @ObservationIgnored var reviewReloadedHead: String?
    @ObservationIgnored private var keyLinesWorkingHead: String?
    private(set) var keyLines = PRKeyLinesState.working {
        didSet { keyLinesChanged(from: oldValue) }
    }

    /// Lines of code the model sees either side of a change: 0 the diff alone, -1 the whole file.
    private(set) var contextLines: Int
    private var keyLinesByContext: [Int: PRKeyLines] = [:]
    /// Half-written comments, by `PRComposerTarget.key`. A key with no text is a box open and empty.
    var writing: [String: String] = [:]
    /// The review box open on the PR's page. It is kept here, not in the page, because the left-handed iPad split builds
    /// the page again when a diff closes (`PRsSplitView`).
    var descriptionReviewAction: PRReviewAction?
    private let rowTitle: String?
    let model: PRsModel
    let draftStore: PRDraftStore

    init(
        ref: PullRequestRef, title: String?, content: PRContent?, keyLines: PRKeyLines? = nil,
        initiallyQueuedReviewHead: String? = nil,
        changeRequestInfo: PRChangeRequestInfo? = nil, changeRequestCheck: PRChangeRequestCheck? = nil,
        tappedAt: CFTimeInterval, model: PRsModel, opening: PROpening? = nil
    ) {
        self.ref = ref
        self.model = model
        self.initiallyQueuedReviewHead = initiallyQueuedReviewHead
        draftStore = model.draftStore
        rowTitle = title
        initialChangeRequestInfo = changeRequestInfo
        if let changeRequestCheck {
            self.changeRequestCheck = .ready(changeRequestCheck)
        }
        isPreloaded = content != nil
        self.tappedAt = tappedAt
        self.opening = opening ?? PROpening(source: .link, cache: content == nil ? .miss : .hit, reads: nil)
        let drafts = draftStore.load(ref)
        self.drafts = drafts
        let changedLinesOnly = model.settings.bool(forKey: Self.changedLinesKey)
        self.changedLinesOnly = changedLinesOnly
        let longLines = DiffRows.LongLines(wraps: !model.settings.bool(forKey: Self.scrollsLongLinesKey))
        self.longLines = longLines
        contextLines = model.settings.object(forKey: Self.contextKey) as? Int ?? PRKeyLines.defaultContext
        let pending = content.map { Self.pending(in: $0.detail, on: ref, drafts: drafts, model: model) } ?? []
        self.pending = pending
        state = (content?.replacing(pending: pending, changedLinesOnly: changedLinesOnly, longLines: longLines))
            .map(PRSessionState.ready)
            ?? .reading
        viewedFiles = Set(content?.detail.viewedFiles ?? [])
        timer = DiffOpenTimer(startedAt: tappedAt)
        parseMilliseconds = Int(((CACurrentMediaTime() - tappedAt) * 1000).rounded())
        if let keyLines {
            keyLinesByContext[keyLines.context] = keyLines
        }
        if let labels = content?.detail.labels {
            model.recordSeenLabels(labels)
        }
        if offersAsk, let kept = model.keptAskChat(ref) {
            askChat = kept
            model.askHydrated(ref, chat: kept, isOnItsWay: false, isSheetOpen: false, startsFollowIfWorking: false)
        }
        model.pendingSync.follow(ref, self)
    }

    /// The PR's pending comments as `detail` and this device have them. With a Worker that reads pending reviews,
    /// GitHub's are checked against the device's first (`PRPendingSync.note`); without one they are the device's drafts.
    private static func pending(
        in detail: PullRequestDetail, on ref: PullRequestRef, drafts: [PRDraftComment], model: PRsModel
    ) -> [PRPendingComment] {
        guard detail.pendingReview.isSupported else {
            return drafts.map(PRPendingComment.init)
        }
        model.pendingSync.note(detail, for: ref)
        return model.pendingSync.comments(for: ref)
    }

    /// `content` with this session's pending comments, changed-lines choice and open key line.
    private func shown(_ content: PRContent) -> PRContent {
        pending = Self.pending(in: content.detail, on: ref, drafts: drafts, model: model)
        // A newer commit's diff leaves other lines out, of other texts.
        if hiddenLines.head != content.detail.head {
            hiddenLines = PRHiddenLines(head: content.detail.head)
        }
        return content.replacing(
            pending: pending, changedLinesOnly: changedLinesOnly, note: selectedKeyLine, keyLines: keyLineItems,
            longLines: longLines, hiddenLines: hiddenLines
        )
    }

    nonisolated static func == (lhs: PRSession, rhs: PRSession) -> Bool {
        lhs === rhs
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }

    var label: String {
        "\(ref.repo)#\(ref.number)"
    }

    var title: String {
        if case let .ready(content) = state, let title = content.detail.title {
            return title
        }
        return rowTitle ?? label
    }

    var content: PRContent? {
        if case let .ready(content) = state {
            return content
        }
        return nil
    }

    /// Reads a PR the phone doesn't hold. One the phone holds is on screen already, and when the phone holds an older
    /// copy the newer one is read behind it and swapped in: the screen never waits while it has something to show.
    func loadIfNeeded() async {
        switch state {
        case .reading:
            await read()
        case .ready:
            reportContent(networkMilliseconds: 0, decodeMilliseconds: parseMilliseconds)
            if opening.cache == .stale, let newer = opening.reads {
                await refresh(to: newer)
            } else if opening.readsLive {
                await refresh(to: nil)
            }
        case .failed:
            return
        }
    }

    private func read() async {
        do {
            let fetched = try await model.fetch(ref, row: opening.reads)
            let content = shown(fetched.content)
            model.recordSeenLabels(content.detail.labels)
            model.recordSeenTicketLabels(content.detail.tickets ?? [])
            viewedFiles = Set(content.detail.viewedFiles ?? [])
            withAnimation(AppMotion.swap) { state = .ready(content) }
            reportContent(networkMilliseconds: fetched.networkMilliseconds, decodeMilliseconds: fetched.decodeMilliseconds)
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return // The screen left mid-read. It reads again when it comes back.
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// The newer copy, over the one on screen: `newer` at its version, or nil for GitHub now. A failure leaves the older
    /// copy up: the next sync brings the new one.
    private func refresh(to newer: PullRequestRow?) async {
        guard let fetched = try? await model.fetch(ref, row: newer), case .ready = state else {
            return
        }
        swapIn(fetched.content)
    }

    /// A newer copy on screen, with this session's drafts, changed-lines choice and open key line.
    private func swapIn(_ fetched: PRContent) {
        let content = shown(fetched)
        model.recordSeenLabels(content.detail.labels)
        model.recordSeenTicketLabels(content.detail.tickets ?? [])
        viewedFiles = Set(content.detail.viewedFiles ?? [])
        withAnimation(AppMotion.swap) { state = .ready(content) }
    }

    /// From the tap to content on screen, once (`PRKitEvent.contentShown`).
    private func reportContent(networkMilliseconds: Int, decodeMilliseconds: Int) {
        guard !hasReportedContent else {
            return
        }
        hasReportedContent = true
        model.onEvent(.contentShown(PROpenReport(
            source: opening.source, cache: opening.cache,
            timeToContentMilliseconds: Int(((CACurrentMediaTime() - tappedAt) * 1000).rounded()),
            networkMilliseconds: networkMilliseconds, decodeMilliseconds: decodeMilliseconds
        )))
    }

    func retry() async {
        state = .reading
        await loadIfNeeded()
    }

    func updateBranch() async {
        guard let head = content?.detail.head else {
            return
        }
        isUpdatingBranch = await perform(.updateBranch(commit: head))
    }

    func merge() async {
        guard let detail = content?.detail else {
            return
        }
        isMerged = await perform(.merge(method: detail.mergeMethod?.lowercased() ?? "merge", commit: detail.head))
    }

    func setCheckbox(_ index: Int, checked: Bool) async {
        let task = content.flatMap { PRMarkdown.taskText(in: $0.detail.body, at: index) }
        await perform(.checkbox(index: index, checked: checked, task: task))
    }

    /// True when GitHub took it or it is saved to go. Otherwise it says why, where Jai can see it.
    @discardableResult private func perform(_ write: PRWrite) async -> Bool {
        notice = nil
        do {
            let outcome = try await model.write(write, to: ref)
            rebuildRows(detail: outcome.posted)
            show(outcome, of: write)
            return true
        } catch {
            withAnimation(AppMotion.fold) { notice = .failed(error.localizedDescription) }
            return false
        }
    }

    func setChangedLinesOnly(_ isOn: Bool) {
        changedLinesOnly = isOn
        model.settings.set(isOn, forKey: Self.changedLinesKey)
        rebuildRows()
    }

    /// Long lines wrap in the diff's width, or stay on one row that scrolls sideways.
    func setWrapsLongLines(_ isOn: Bool) {
        longLines.wraps = isOn
        model.settings.set(!isOn, forKey: Self.scrollsLongLinesKey)
        rebuildRows()
    }

    /// "Show full line": every piece of a very long line, for as long as this PR is open. "Show less" takes it back.
    func showWhole(_ line: DiffDocument.Line, in document: DiffDocument) {
        longLines.whole.formSymmetricDifference([DiffRows.LineID(line, in: document)])
        rebuildRows()
    }

    func show(file path: String) {
        selectedKeyLine = nil
        rebuildRows()
        closePanelOverDiff()
        jump = DiffJump(path: path)
    }

    func closeNavigator() {
        withAnimation(AppMotion.fold) { isShowingNavigator = false }
    }

    /// A pick in the panel shows its place: the panel over the diff goes, its column stays.
    func closePanelOverDiff() {
        if panelPlacement == .overlay {
            closeNavigator()
        }
    }

    func show(_ item: PRKeyLines.Item) {
        selectedKeyLine = item
        rebuildRows(jump: DiffJump(path: item.path, line: item.line, side: PRDiffSide(rawValue: item.side)))
        closePanelOverDiff()
    }

    func closeKeyLine() {
        selectedKeyLine = nil
        rebuildRows()
    }

    func discardText(for target: PRComposerTarget) {
        withAnimation(AppMotion.fold) { writing[target.key] = nil }
    }

    func send(_ text: String, to target: PRComposerTarget) async throws {
        guard let content else {
            throw PRLocalRefusal.notLoaded
        }
        var goingOut: [PRDraftComment] = []
        if case .review = target, !usesPendingReview {
            goingOut = drafts
        }
        let write = write(text, to: target, in: content.detail, with: goingOut)
        // Posted or saved to go, words and drafts with it: the box is done with them either way.
        let outcome = try await model.write(write, to: ref)
        show(outcome, of: write)
        discardText(for: target)
        if let answer = target.answer {
            model.noteAnswer(answer, on: ref, head: content.detail.head)
        }
        if usesPendingReview {
            rebuildRows(detail: outcome.posted)
        } else {
            setDrafts(drafts.filter { !goingOut.contains($0) }, detail: outcome.posted)
        }
    }

    /// Sends a review from its box, which closes at once (`PRsModel.submitReview`): its words and line comments go with
    /// it, and the toast follows it to GitHub. A refusal puts both back, so the box opens on the words again.
    func submitReview(_ text: String, to target: PRComposerTarget) throws {
        guard let content else {
            throw PRLocalRefusal.notLoaded
        }
        if usesPendingReview {
            submitPendingReview(text, to: target, in: content.detail)
            return
        }
        var goingOut: [PRDraftComment] = []
        if case .review = target {
            goingOut = drafts
        }
        let head = content.detail.head
        let write = target.write(body: text, head: head, drafts: goingOut, description: content.detail.body)
        let context = PRReviewContext(
            ref: ref, drafts: goingOut, head: head, answer: target.answer, knownIDs: content.detail.reviewEntryIDs
        )
        discardText(for: target)
        setDrafts(drafts.filter { !goingOut.contains($0) })
        notice = nil
        model.submitReview(write, context: context) { [weak self] phase, detail in
            guard let self else {
                return
            }
            switch phase {
            case .done:
                discardText(for: target)
                setDrafts(drafts, detail: detail)
                withAnimation(AppMotion.fold) { notice = model.writeNotice }
            case .failed:
                writing[target.key] = text
                setDrafts(draftStore.load(ref))
            case .sending:
                discardText(for: target)
                setDrafts(draftStore.load(ref))
            case .waitingForNetwork:
                break
            }
        }
    }

    func setResolved(_ resolved: Bool, thread: PullRequestDetail.Thread) async throws {
        let write = PRWrite.resolve(thread: thread.id, resolved: resolved)
        let outcome = try await model.write(write, to: ref)
        rebuildRows(detail: outcome.posted)
        show(outcome, of: write)
    }

    /// The device's drafts on a Worker without pending reviews: kept, and drawn under their lines.
    func setDrafts(_ next: [PRDraftComment], detail: PullRequestDetail? = nil) {
        drafts = next
        draftStore.save(next, for: ref)
        rebuildRows(detail: detail)
    }

    /// The rows again, over `detail` when a write or a read brought a newer one. `isNoted`: `PRPendingSync` has
    /// that detail's pending review already, as when it is the one telling.
    /// With `jump`, the jump goes with the rows, in their transaction: the table takes both in one update. Set after
    /// them, the jump's own change flushed the rows' transaction at once, and came to the table an update later, where
    /// it scrolled back a diff already scrolled by hand (test-ui-mac, jai/prhub#214).
    func rebuildRows(detail: PullRequestDetail? = nil, isNoted: Bool = false, jump: DiffJump? = nil) {
        guard let content else {
            if let jump {
                self.jump = jump
            }
            return
        }
        let before = pending
        defer {
            if let refused = pending.newlyFailed(since: before) {
                reveal(pending: refused)
            }
        }
        let shownDetail = detail ?? content.detail
        if detail != nil, !isNoted || !shownDetail.pendingReview.isSupported {
            pending = Self.pending(in: shownDetail, on: ref, drafts: drafts, model: model)
        } else if shownDetail.pendingReview.isSupported {
            pending = model.pendingSync.comments(for: ref)
        } else {
            pending = drafts.map(PRPendingComment.init)
        }
        withAnimation(AppMotion.fold) {
            state = .ready(content.replacing(
                detail: detail, pending: pending, changedLinesOnly: changedLinesOnly, note: selectedKeyLine,
                keyLines: keyLineItems, longLines: longLines, hiddenLines: hiddenLines
            ))
            if let jump {
                self.jump = jump
            }
        }
    }
}

extension PRSession {
    func text(for target: PRComposerTarget) -> Binding<String> {
        Binding { self.writing[target.key] ?? "" } set: { self.writing[target.key] = $0 }
    }

    /// Nil while nothing is open there.
    func openText(for target: PRComposerTarget) -> Binding<String?> {
        Binding { self.writing[target.key] } set: { self.writing[target.key] = $0 }
    }

    func editDescription() {
        withAnimation(AppMotion.fold) { writing[PRComposerTarget.description.key] = content?.detail.body ?? "" }
    }

    /// Brings a pending comment's card whole into view in the diff, when the diff is what is on screen: after GitHub
    /// refused it, or its edit box closed, its buttons could sit under the floating controls until a scroll.
    func reveal(pending comment: PRPendingComment) {
        guard isDiffOnScreen else {
            return
        }
        jump = DiffJump(path: comment.path, pending: comment.id)
    }

    /// Whether the diff contains `comment`'s file so tapping it in the Pending Comments sheet can jump straight there.
    func canJumpToDiff(for comment: PRPendingComment) -> Bool {
        guard case let .document(document, _) = content?.diff else {
            return false
        }
        return document.files.contains(comment.path)
    }

    /// Jumps straight to a pending comment's file and line in the diff when its file is in the diff, closing any
    /// overlay panel while keeping a side-by-side column open. Returns true when a diff jump was scheduled; otherwise
    /// asks the PR page to scroll to its pending list and returns false.
    @discardableResult
    func show(pending comment: PRPendingComment) -> Bool {
        guard case let .document(document, _) = content?.diff, document.files.contains(comment.path) else {
            pendingListShows += 1
            return false
        }
        var targetLine = comment.line
        var targetSide = comment.side
        if targetLine == nil, let threadID = comment.thread,
           let thread = content?.detail.reviewThreads.nodes.first(where: { $0.id == threadID })
        {
            targetLine = thread.line
            if let parsed = PRDiffSide(rawValue: thread.diffSide) {
                targetSide = parsed
            }
        }
        closePanelOverDiff()
        jump = DiffJump(path: comment.path, line: targetLine, side: targetLine != nil ? targetSide : nil)
        return true
    }

    func report(document: DiffDocument, milliseconds: Double) {
        let event = PROpenEvent(
            milliseconds: Int(milliseconds.rounded()), parseMilliseconds: parseMilliseconds, preloaded: isPreloaded,
            bytes: document.data.count, lines: document.diffLineCount
        )
        Task { await model.report(event) }
    }
}

private extension PRSession {
    /// What became of a write, under the PR's actions: a sample's note, or that it is saved and still going.
    func show(_ outcome: PRWriteOutcome, of write: PRWrite) {
        let next: PRNotice? = switch outcome {
        case .posted: model.writeNotice
        case let .queued(wait): write.saysWhenQueued ? .queued(noun: write.noun, wait) : nil
        }
        withAnimation(AppMotion.fold) { notice = next }
    }
}

// MARK: - Key lines and rewrites

extension PRSession {
    func setContextLines(_ context: Int) {
        contextLines = context
        model.settings.set(context, forKey: Self.contextKey)
    }

    /// From the phone if it has them, and otherwise from the Worker, which runs the model once for each commit and
    /// context. `retry` asks it to run again after a failure.
    func loadKeyLines(retry: Bool = false, afterMove: Bool = false) async {
        guard offersKeyLines, let head = content?.detail.head else {
            return
        }
        let context = contextLines
        if let known = keyLinesByContext[context], !retry {
            keyLines = .ready(known)
            return
        }
        // Read before at this commit and context, on this device: offline too.
        // v5: the AI slop check reads the author's words without the AI trace; one kept before it is asked for again.
        let key = PRKeyLines.cacheKey(for: ref, head: head, context: context)
        if !retry, let saved = model.kept(key, as: PRKeyLines.self) {
            keyLinesByContext[context] = saved
            keyLines = .ready(saved)
            return
        }
        keyLinesWorkingHead = head
        keyLines = .working
        do {
            let answer: PRKeyLines = try await model.aiAnswer(
                "key-lines", ref: ref, head: head, context: context, retry: retry, keep: key
            )
            guard acceptsKeyLinesResult(head: head, context: context) else { return }
            keyLinesByContext[context] = answer
            if context == contextLines {
                withAnimation(AppMotion.fold) { keyLines = .ready(answer) }
            }
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch is PRAIHeadMoved where !afterMove {
            guard acceptsKeyLinesResult(head: head, context: context) else { return }
            // The PR has a newer commit: show it, then its key lines. Once, so a PR moving every second can't loop.
            if await readNewestCommit() {
                await loadKeyLines(afterMove: true)
            } else if context == contextLines {
                showKeyLinesMoved()
            }
        } catch {
            if acceptsKeyLinesResult(head: head, context: context), context == contextLines {
                keyLines = .failed(error.localizedDescription)
            }
        }
    }

    private func acceptsKeyLinesResult(head: String, context: Int) -> Bool {
        if head == content?.detail.head {
            return true
        }
        // A newer copy may arrive while this diff is already open. End this request's spinner without touching a newer request.
        if context == contextLines, keyLinesWorkingHead == head, case .working = keyLines {
            showKeyLinesMoved()
        }
        return false
    }

    private func showKeyLinesMoved() {
        keyLines = .failed("This PR has moved on to a newer commit. Open it again to see that one.")
    }

    /// The PR as GitHub has it now, over the copy on screen, and no key lines kept from the older commit.
    func readNewestCommit(after previousHead: String? = nil) async -> Bool {
        guard let fetched = try? await model.fetch(ref, row: nil), case .ready = state else {
            return false
        }
        if let previousHead {
            guard !Task.isCancelled, content?.detail.head == previousHead, fetched.content.detail.head != previousHead else {
                return false
            }
            // The background status read swaps the PR without starting a diff request.
            showKeyLinesMoved()
        }
        keyLinesByContext = [:]
        changeRequestCheck = .idle
        swapIn(fetched.content)
        return true
    }

    /// Opens the description's box with the model's words in it. Nothing reaches GitHub until Jai taps Save.
    func rewriteDescription() async {
        guard let head = content?.detail.head else {
            return
        }
        isRewriting = true
        notice = nil
        defer { isRewriting = false }
        do {
            let rewrite: PRRewrite = try await model.aiAnswer("rewrite", ref: ref, head: head, retry: true)
            withAnimation(AppMotion.fold) {
                writing[PRComposerTarget.description.key] = rewrite.body
                notice = rewrite.hadTicket ? nil : .rewroteWithoutTicket
            }
        } catch {
            withAnimation(AppMotion.fold) { notice = .failed(error.localizedDescription) }
        }
    }
}

extension PRSession {
    /// A pull on the PR's page: the PR as GitHub has it now, over the copy on screen. At a new commit the older one's
    /// key lines go, and the diff asks for the new ones when it next shows. A failure leaves the copy up and says why,
    /// unless offline, where the app's banner already does. How it ended is for the pull's watch.
    @discardableResult
    func pullToRefresh() async -> PRListRefreshOutcome {
        guard let shown = content else {
            return .cancelled
        }
        do {
            let fetched = try await model.fetch(ref, row: nil)
            guard case .ready = state else {
                return .cancelled
            }
            if fetched.content.detail.head != shown.detail.head {
                keyLinesByContext = [:]
                keyLines = .working
                changeRequestCheck = .idle
            }
            swapIn(fetched.content)
            return .ok
        } catch is CancellationError {
            return .cancelled
        } catch let error as URLError where error.code == .cancelled {
            return .cancelled
        } catch {
            guard model.network.isOnline else {
                return .offline
            }
            withAnimation(AppMotion.fold) { notice = .failed("Didn't refresh. \(error.localizedDescription)") }
            return .error
        }
    }
}

extension PRSession {
    /// Key lines held without asking, at the chosen context or else any: `summary` reads the PR at a glance from them.
    var heldKeyLines: PRKeyLines? {
        keyLinesByContext[contextLines] ?? keyLinesByContext.min { $0.key < $1.key }?.value
    }
}
