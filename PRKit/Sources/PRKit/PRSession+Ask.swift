import Foundation
import PRKitCore
import PRKitDesign
import SwiftUI

extension PRSession {
    static let askPollInterval: Duration = .seconds(2)
    /// Between reads the Worker holds: it answers when the chat changes, and an agent's steps can follow in a burst.
    static let askHeldPause: Duration = .seconds(1)
    /// The longest wait between reads that keep failing: offline, a read every 2 seconds would keep the radio up.
    static let askPollLongest: Duration = .seconds(30)
    /// Short pause before the first quiet reconnect retry after a transient socket drop in the foreground.
    static let askReconnectPause: Duration = .seconds(1)
    /// Minimum consecutive foreground unreachable failures before surfacing `"Can't reach the Worker"`.
    static let askUnreachableMinFailures = 2
    /// Maximum consecutive foreground unreachable failures tolerated silently during fast drops before surfacing.
    static let askUnreachableMaxQuietFailures = 3
    /// Minimum elapsed time since the first unreachable failure before surfacing once `askUnreachableMinFailures`
    /// is met (so slow timeouts surface after 2 failures while fast resume drops get a 3s grace window).
    static let askUnreachableGrace: Duration = .seconds(3)

    /// The wait before the next read: 2 seconds, doubled for each read in a row that failed, at most 30. A second when
    /// the Worker holds it until the chat changes.
    static func askPollWait(afterFailures failures: Int, isHeld: Bool = false) -> Duration {
        guard !isHeld || failures > 0 else {
            return askHeldPause
        }
        return min(askPollInterval * (1 << min(failures, 5)), askPollLongest)
    }

    /// Whether Ask live polling should run in `phase`. On iOS, `.inactive` precedes suspension and socket teardown,
    /// so polling pauses immediately; on macOS, an unfocused visible window stays live until `.background`.
    static func isAskPollingPhase(_ phase: ScenePhase) -> Bool {
        #if os(iOS)
            phase == .active
        #else
            phase != .background
        #endif
    }

    var isAskPollingActive: Bool {
        Self.isAskPollingPhase(askFollow.scenePhase)
    }

    /// Updates the Ask sheet's scene phase: pauses polling on background so suspended sockets do not count as Worker
    /// outages, and reconnects immediately with zero backoff on return to `.active`.
    func askScenePhaseChanged(_ phase: ScenePhase) {
        let previous = askFollow.scenePhase
        guard phase != previous else {
            return
        }
        askFollow.scenePhase = phase
        if !Self.isAskPollingPhase(phase) {
            askFollow.cancelActiveStep()
        } else if phase == .active {
            let resumedFromPause = !Self.isAskPollingPhase(previous)
            if askFollow.isFollowing {
                if resumedFromPause || askError != nil || askFollow.sleepTask != nil {
                    wakeAskFollow()
                }
            } else if resumedFromPause || askError != nil {
                askFollowGeneration += 1
            }
        }
    }

    /// Called when device connectivity returns (`PRNetwork.isOnline` becomes `true`): interrupts backoff immediately.
    func askNetworkReturned() {
        if askFollow.isFollowing {
            wakeAskFollow()
        } else if askError != nil {
            askFollowGeneration += 1
        }
    }

    /// Interrupts any active backoff sleep, in-flight read, or background pause so `followAsk()` reconnects at once
    /// with zero backoff delay.
    func wakeAskFollow() {
        askFollow.reconnectNow = true
        askFollow.cancelActiveStep()
        askFollow.resumeWaiter()
    }

    /// True while this PR's Ask AI chat is open in a standalone macOS window.
    var isAskWindowOpen: Bool {
        model.askWindowSession(for: ref) === self
    }

    /// True while Ask AI is visible either in the modal sheet or in a standalone macOS window.
    var isAskPresented: Bool {
        isShowingAsk || isAskWindowOpen
    }

    /// The chat, about a line when there is one. Words already written go at once, as asked from `origin`.
    /// When this PR's Ask chat is already open in a standalone macOS window, focuses that window instead of opening a
    /// duplicate sheet.
    func openAsk(about anchor: PRAskQuestion.Anchor? = nil, words: String = "", origin: PRAskOrigin? = nil) {
        askAnchor = anchor ?? askAnchor
        // Left by a close that never finished, it would open on this Ask's plain close (jai/prhub#218).
        linkAfterAsk = nil
        if isAskWindowOpen, let openWindow = model.onOpenAskWindow {
            isShowingAsk = false
            openWindow(ref)
        } else {
            isShowingAsk = true
        }
        if !words.isEmpty {
            askDraft = words
            Task { await sendAsk(origin: origin) }
        }
    }

    /// Moves this live Ask AI chat from its modal sheet into an independent macOS window without losing state.
    func popOutAsk(_ openWindow: (PullRequestRef) -> Void) {
        model.prepareAskWindow(self)
        isShowingAsk = false
        openWindow(ref)
    }

    /// The sheet went away. With the agent still at work, or a question still on its way, the model keeps reading the
    /// chat, so the toolbar and the bar say when it answers — unless a standalone Ask window is still showing it.
    func askSheetClosed() {
        guard !isAskPresented else {
            return
        }
        if isAskWorking || isSendingAsk || askSend.isOnItsWay {
            model.followAskAway(ref)
        }
    }

    /// A standalone Ask window closed. Unregisters its token and resumes background follow if no Ask UI stays open.
    func askWindowClosed(token: UUID) {
        if model.unregisterAskWindow(self, token: token) {
            askSheetClosed()
        }
    }

    /// The chat about a key line, asked to explain it, with its code and why it was picked.
    func explain(_ item: PRKeyLines.Item, in document: DiffDocument) {
        let isOld = item.side == PRDiffSide.left.rawValue
        let line = document.lines.first {
            document.files[$0.file] == item.path && (isOld ? $0.oldLine : $0.newLine) == item.line
                && (isOld ? $0.kind != .added : $0.kind != .removed)
        }
        let code = line.map { String(document.text(of: $0).dropFirst().prefix(500)) }
        let anchor = PRAskQuestion.Anchor(path: item.path, line: item.line, side: item.side, code: code)
        openAsk(
            about: anchor, words: "Explain this line. It was picked as a key line: \(item.why)", origin: .explainLine
        )
    }

    /// The chat about the whole PR, asked to sum it up and explain it: the description's ? button.
    func explainPR() {
        askAnchor = nil
        openAsk(
            words: "Summarize this PR and explain it in plain words: what it changes, why, and how it works. "
                + "Then say what a reviewer should look at closely.",
            origin: .explainPR
        )
    }

    /// Where the model keeps this PR's unsent question about `askAnchor`.
    var askDraftKey: String {
        let about = askAnchor.map { "|\($0.path):\($0.line):\($0.side)" } ?? ""
        return "\(ref.repo)#\(ref.number)\(about)"
    }

    /// The question is about the whole PR from now. Its words come along: he dropped the line, not what he wrote.
    func askAboutWholePR() {
        let words = askDraft
        askDraft = ""
        askAnchor = nil
        if !words.isEmpty {
            askDraft = words
        }
    }

    /// A question's words back in the box, about what it was asked about.
    func redraft(_ words: String, about anchor: PRAskQuestion.Anchor?) {
        askAnchor = anchor ?? askAnchor
        askDraft = words
    }

    func askAnchor(for target: PRComposerTarget, code: String) -> PRAskQuestion.Anchor? {
        guard case let .line(path, line, side) = target else {
            return nil
        }
        return PRAskQuestion.Anchor(path: path, line: line, side: side.rawValue, code: String(code.prefix(500)))
    }

    /// The words leave the box at once, as a sent message. The anchor goes with one question: the next is about the PR
    /// unless he picks a line. `origin` is what asked it; nil is words he typed.
    func sendAsk(origin: PRAskOrigin? = nil) async {
        let words = askDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let head = content?.detail.head, !words.isEmpty, !isSendingAsk else {
            return
        }
        // "go" under a drafted review, or a proposed Linear comment, posts it: it is on screen, so the word is his yes.
        if Self.postWords.contains(words.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            if let message = pendingAskReview {
                askDraft = ""
                postAskReview(message)
                return
            }
            if let (message, index) = pendingAskLinear {
                askDraft = ""
                await postAskLinear(message, index: index)
                return
            }
        }
        askDraft = ""
        let choice = askModelChoice
        let question = PRAskQuestion(
            question: words, head: head, anchor: askAnchor, model: choice?.model, effort: choice?.effort,
            autoApprove: askAutoApprove
        )
        let origin = origin ?? (askAnchor == nil ? .typed : .typedLine)
        askAnchor = nil
        await send(question, origin: origin)
    }

    /// A question that could not go, sent again: from the phone, or one the Worker could not hand to the agent.
    func retryAsk() async {
        let choice = askModelChoice
        if case let .failed(question, _) = askSend {
            let retried = PRAskQuestion(
                question: question.question, head: question.head, anchor: question.anchor,
                model: choice?.model, effort: choice?.effort, autoApprove: askAutoApprove
            )
            await send(retried, origin: .retry)
        } else if let failed = askChat?.unsentQuestion, let head = content?.detail.head {
            await send(
                PRAskQuestion(
                    question: failed.text, head: head, anchor: failed.askedAbout,
                    model: choice?.model, effort: choice?.effort, autoApprove: askAutoApprove
                ),
                origin: .retry
            )
        }
    }

    /// A failed question's words back in the box, to change before they go again. Sent, they take its place.
    func editFailedAsk() {
        guard let failed = askChat?.unsentQuestion else {
            return
        }
        redraft(failed.text, about: failed.askedAbout)
    }

    /// How it went goes to the host (`PRKitEvent.askSent`).
    private func send(_ question: PRAskQuestion, origin: PRAskOrigin) async {
        guard !isSendingAsk else {
            return
        }
        isSendingAsk = true
        askError = nil
        withAnimation(AppMotion.swap) { askSend = .sending(question) }
        model.noteAskChat(on: ref)
        model.askSheetRead(ref, chat: askChat, isOnItsWay: true)
        defer { isSendingAsk = false }
        let outcome: Result<PRAskOutcome, any Error>
        do {
            outcome = try .success(await model.ask(question, about: ref))
        } catch {
            outcome = .failure(error)
        }
        withAnimation(AppMotion.swap) {
            if case let .success(.answered(chat)) = outcome {
                askChat = chat
                if chat.model != nil {
                    askModelOverride = nil
                }
            }
            askSend = .after(outcome, of: question, isOnline: model.isOnline())
        }
        if let chat = askChat {
            model.askHydrated(ref, chat: chat, isOnItsWay: askSend.isOnItsWay, isSheetOpen: isAskPresented)
        } else {
            model.askSheetRead(ref, chat: nil, isOnItsWay: askSend.isOnItsWay)
        }
        let told: PRActionOutcome? = switch outcome {
        case .success(.answered): .done
        case .success(.queued): .queued
        case let .failure(error): PRActionOutcome(error: error)
        }
        if let told {
            model.onEvent(.askSent(origin, told))
        }
        if case let .success(.answered(chat)) = outcome {
            reportAnswerFailure(in: chat)
        }
    }

    /// A question the Worker could not hand to the agent, or whose turn failed (`PRAskChat.unsentQuestion`): told once
    /// for each such question, however often the chat is read.
    func reportAnswerFailure(in chat: PRAskChat) {
        guard let failed = chat.unsentQuestion, failed.id != reportedAskFailure else {
            return
        }
        reportedAskFailure = failed.id
        model.onEvent(.askAnswerFailed)
    }

    /// Hydrates an existing Ask AI chat when the PR opens so the toolbar button and lower status bar reflect it
    /// without waiting for the user to open the Ask sheet first.
    func hydrateAskIfNeeded() async {
        guard offersAsk else {
            return
        }
        if askChat == nil, let kept = model.keptAskChat(ref) {
            askChat = kept
            model.askHydrated(
                ref, chat: kept, isOnItsWay: isSendingAsk || askSend.isOnItsWay, isSheetOpen: isAskPresented
            )
        }
        guard !isAskPresented, model.samples != nil || model.network.isOnline else {
            return
        }
        do {
            if let read = try await model.readAsk(ref) {
                askChat = read.chat
                if askError != nil {
                    askError = nil
                }
                model.askHydrated(
                    ref, chat: read.chat, isOnItsWay: isSendingAsk || askSend.isOnItsWay, isSheetOpen: isAskPresented
                )
            }
        } catch {
            // Hydration is best-effort; opening the Ask sheet reports any read problem directly.
        }
    }

    /// While the sheet shows: the conversation, until the agent has answered. While it works, the Worker holds each read
    /// until the chat changes; one that can't is read every 2 seconds, as is the chat while a question is on its way. A
    /// transient socket drop retries quietly inside a short grace window, backgrounding pauses polling cleanly, and
    /// returning to the foreground resets backoff and reconnects immediately.
    func followAsk() async {
        askFollow.run += 1
        let run = askFollow.run
        askFollow.isFollowing = true
        defer { finishAskFollow(run: run) }

        var state = PRAskFollowState()
        // The chat as last read shows at once; the Worker's answer replaces it.
        if askChat == nil {
            askChat = model.keptAskChat(ref)
        }
        while !Task.isCancelled, askFollow.run == run {
            if !isAskPollingActive {
                await waitUntilAskActive(run: run)
                guard !Task.isCancelled, askFollow.run == run else {
                    return
                }
                state.resetForReconnect()
                askFollow.reconnectNow = false
            }
            if askFollow.reconnectNow {
                state.resetForReconnect()
                askFollow.reconnectNow = false
            }
            let outcome = await performAskFollowStep(state: &state, run: run)
            guard outcome != .stopped, !Task.isCancelled, askFollow.run == run else {
                return
            }
            if outcome == .retryNow {
                continue
            }
            syncAskSendFromOutbox()
            // A failed or grace-window read is read again: the chat shows once the Worker answers.
            guard askChat?.isWorking == true || isSendingAsk || askSend.isOnItsWay
                || askError != nil || state.hasPendingRetry
            else {
                return
            }
            let isSending = isSendingAsk || askSend.isOnItsWay
            if isSending {
                state.version = nil
            }
            await sleepAsk(for: state.nextWait(askError: askError, isSending: isSending), run: run)
        }
    }

    private enum AskStepOutcome {
        case completed, retryNow, stopped
    }

    private func performAskFollowStep(state: inout PRAskFollowState, run: Int) async -> AskStepOutcome {
        do {
            if let read = try await performAskRead(after: state.version, run: run) {
                state.recordSuccess(version: read.version)
                askFollow.reconnectNow = false
                withAnimation(AppMotion.swap) {
                    askChat = read.chat
                    askError = nil
                }
                reportAnswerFailure(in: read.chat)
            } else {
                state.recordSuccess(version: state.version)
                askFollow.reconnectNow = false
                if askError != nil {
                    withAnimation(AppMotion.swap) { askError = nil }
                }
            }
            model.askSheetRead(ref, chat: askChat, isOnItsWay: isSendingAsk || askSend.isOnItsWay)
            return .completed
        } catch {
            guard !Task.isCancelled, askFollow.run == run else {
                return .stopped
            }
            if !isAskPollingActive {
                state.resetForReconnect()
                return .retryNow
            }
            if askFollow.reconnectNow {
                askFollow.reconnectNow = false
                state.resetForReconnect()
                return .retryNow
            }
            let problem = PRAskReadProblem(error)
            let shown = state.recordFailure(problem, now: model.now(), currentError: askError)
            if askError != shown {
                withAnimation(AppMotion.swap) { askError = shown }
            }
            return .completed
        }
    }

    private func syncAskSendFromOutbox() {
        guard !isSendingAsk else {
            return
        }
        let next = askSend.following(isQueued: model.hasQueuedQuestion(about: ref), isOnline: model.isOnline())
        if next != askSend {
            withAnimation(AppMotion.swap) { askSend = next }
        }
    }

    private func performAskRead(after version: String?, run: Int) async throws -> (chat: PRAskChat, version: String?)? {
        let ref = ref
        let model = model
        let task = Task { @MainActor in
            try await model.readAsk(ref, after: version)
        }
        askFollow.readTask = task
        defer {
            if askFollow.run == run, askFollow.readTask == task {
                askFollow.readTask = nil
            }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func sleepAsk(for duration: Duration, run: Int) async {
        guard !Task.isCancelled, askFollow.run == run, !askFollow.reconnectNow, isAskPollingActive else {
            return
        }
        let sleep = model.sleep
        let task = Task<Void, Never> {
            _ = try? await sleep(duration)
        }
        askFollow.sleepTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if askFollow.run == run, askFollow.sleepTask == task {
            askFollow.sleepTask = nil
        }
    }

    private func waitUntilAskActive(run: Int) async {
        while !Task.isCancelled, askFollow.run == run, !isAskPollingActive {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled || askFollow.run != run || isAskPollingActive {
                        continuation.resume()
                        return
                    }
                    askFollow.resumeWait = continuation
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.askFollow.resumeWaiter()
                }
            }
        }
    }

    private func finishAskFollow(run: Int) {
        guard askFollow.run == run else {
            return
        }
        askFollow.isFollowing = false
        askFollow.cancelActiveStep()
        askFollow.resumeWaiter()
    }
}

/// Runtime task handles and scene-phase state for `PRSession.followAsk()`.
@MainActor
final class PRAskFollowControl {
    var scenePhase = ScenePhase.active
    var run = 0
    var isFollowing = false
    var readTask: Task<(chat: PRAskChat, version: String?)?, any Error>?
    var sleepTask: Task<Void, Never>?
    var resumeWait: CheckedContinuation<Void, Never>?
    var reconnectNow = false

    func cancelActiveStep() {
        readTask?.cancel()
        readTask = nil
        sleepTask?.cancel()
        sleepTask = nil
    }

    func resumeWaiter() {
        guard let wait = resumeWait else {
            return
        }
        resumeWait = nil
        wait.resume()
    }
}

/// Per-loop retry and transient-disconnect grace state for `PRSession.followAsk()`.
@MainActor
private struct PRAskFollowState {
    var backoffFailures = 0
    var unreachableFailures = 0
    var firstUnreachableAt: ContinuousClock.Instant?
    var version: String?

    var hasPendingRetry: Bool {
        unreachableFailures > 0
    }

    mutating func resetForReconnect() {
        backoffFailures = 0
        unreachableFailures = 0
        firstUnreachableAt = nil
        version = nil
    }

    mutating func recordSuccess(version: String?) {
        self.version = version
        backoffFailures = 0
        unreachableFailures = 0
        firstUnreachableAt = nil
    }

    /// Returns the error to display (`nil` while inside the transient-disconnect grace window).
    mutating func recordFailure(
        _ problem: PRAskReadProblem, now: ContinuousClock.Instant, currentError: PRAskReadProblem?
    ) -> PRAskReadProblem? {
        version = nil
        guard problem == .unreachable else {
            unreachableFailures = 0
            firstUnreachableAt = nil
            backoffFailures += 1
            return problem
        }
        unreachableFailures += 1
        if firstUnreachableAt == nil {
            firstUnreachableAt = now
        }
        let elapsed = firstUnreachableAt.map { now - $0 } ?? .zero
        let isSustained = unreachableFailures >= PRSession.askUnreachableMaxQuietFailures
            || (unreachableFailures >= PRSession.askUnreachableMinFailures && elapsed >= PRSession.askUnreachableGrace)
        if isSustained || currentError == .unreachable {
            backoffFailures += 1
            return .unreachable
        }
        return nil
    }

    func nextWait(askError: PRAskReadProblem?, isSending: Bool) -> Duration {
        if askError != nil {
            return PRSession.askPollWait(afterFailures: backoffFailures)
        }
        if unreachableFailures > 0 {
            return unreachableFailures == 1 ? PRSession.askReconnectPause : PRSession.askPollInterval
        }
        return PRSession.askPollWait(afterFailures: 0, isHeld: !isSending && version != nil)
    }
}

// MARK: - Model and reasoning

extension PRSession {
    static let askModelKey = "prAskModel"
    static let askEffortKey = "prAskEffort"
    static let askAutoApproveKey = "prAskAutoApprove"

    /// Whether Ask AI executes GitHub and Linear actions directly without confirmation cards, persisted across chats.
    var askAutoApprove: Bool {
        get { model.askAutoApprove }
        set { model.askAutoApprove = newValue }
    }

    /// What the Worker allows for Ask AI; nil on older Workers or when Ask AI is off.
    var askModels: PRAIFeatureModels? {
        guard let offered = model.configuration.askModels, !offered.allowed.isEmpty else {
            return nil
        }
        return offered
    }

    /// The user's saved Ask AI model and reasoning preference, if any.
    private var savedAskModelChoice: PRAIModelChoice? {
        guard let modelID = model.settings.object(forKey: Self.askModelKey) as? String, !modelID.isEmpty else {
            return nil
        }
        return PRAIModelChoice(model: modelID, effort: model.settings.object(forKey: Self.askEffortKey) as? String)
    }

    /// The active chat's model and reasoning as the Worker reports them, when the chat has started.
    var askChatModelChoice: PRAIModelChoice? {
        guard let chat = askChat, let modelID = chat.model, !modelID.isEmpty else {
            return nil
        }
        return PRAIModelChoice(model: modelID, effort: chat.effort)
    }

    /// The model and reasoning level the next Ask turn will use, strictly clamped to what the Worker allows.
    /// Follows an explicit pick in this sheet, else an existing chat's active session, else the saved preference,
    /// else the Worker's default.
    var askModelChoice: PRAIModelChoice? {
        guard let offered = askModels else {
            return nil
        }
        let preferred = askModelOverride ?? askChatModelChoice ?? savedAskModelChoice ?? offered.default
        return offered.clamped(preferred)
    }

    /// True when the chat already has messages on a different model or reasoning level than the next turn's pick:
    /// the Worker starts a fresh chat when a question asks for another model or effort.
    var askModelStartsNewChat: Bool {
        guard !askMessages.isEmpty, let active = askChatModelChoice, let chosen = askModelChoice else {
            return false
        }
        return active.model != chosen.model || (active.effort != nil && active.effort != chosen.effort)
    }

    /// AgentChatKit's model and reasoning options for `SessionComposer(modelPicker:)`. Nil when the Worker advertises
    /// no allowed models.
    var askModelReasoning: ModelReasoning? {
        guard let offered = askModels, let chosen = askModelChoice else {
            return nil
        }
        let models = offered.allowed.map { option in
            ModelReasoning.Model(
                id: option.model,
                label: option.label,
                efforts: option.efforts.map { ModelReasoning.Effort(id: $0, label: Self.effortLabel($0)) }
            )
        }
        return ModelReasoning(models: models, model: chosen.model, effort: chosen.effort)
    }

    /// `ModelPicker` for `SessionComposer`: strictly enforces the harness's allowed models and reasoning levels.
    var askModelPicker: ModelPicker? {
        guard let reasoning = askModelReasoning else {
            return nil
        }
        return ModelPicker(options: reasoning) { [weak self] pick in
            self?.applyAskModelPick(pick)
        }
    }

    /// Applies a pick from `ModelReasoningChip`, clamped strictly to what the Worker allows, and remembers it.
    func applyAskModelPick(_ pick: ModelReasoning.Pick) {
        guard let offered = askModels else {
            return
        }
        let current = askModelChoice
        let next: PRAIModelChoice? = switch pick {
        case let .model(id): offered.selecting(model: id, from: current)
        case let .effort(id): offered.selecting(effort: id, from: current)
        }
        guard let next else {
            return
        }
        askModelOverride = next
        model.settings.set(next.model, forKey: Self.askModelKey)
        if let effort = next.effort {
            model.settings.set(effort, forKey: Self.askEffortKey)
        } else {
            model.settings.removeObject(forKey: Self.askEffortKey)
        }
    }

    /// Readable label for a Worker reasoning effort id (`low` → `Low`, `medium` → `Medium`, `high` → `High`).
    static func effortLabel(_ effort: String) -> String {
        switch effort {
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "Extra High"
        default: effort.capitalized
        }
    }
}

// MARK: - A review Ask drafted

extension PRSession {
    /// What, said under a drafted review, posts it.
    static let postWords: Set<String> = ["go", "post", "post it", "send", "send it", "ship it"]
    /// The answers whose drafted review he added or posted, by message id: on this device for good, so a draft is used
    /// once, whenever the chat opens again.
    private static let usedReviewsKey = "PRAskUsedReviews"
    private static let usedReviewsKept = 200

    func isUsed(_ message: PRAskChat.Message) -> Bool {
        _ = askReviewsUsed
        return model.settings.stringArray(forKey: Self.usedReviewsKey)?.contains(message.id) ?? false
    }

    /// The newest answer, when it drafted a review not yet used: what "go" posts.
    var pendingAskReview: PRAskChat.Message? {
        guard let last = askChat?.messages.last(where: { !$0.isJai }), last.draft?.reviewEvent != nil,
              !isUsed(last)
        else {
            return nil
        }
        return last
    }

    /// Its line comments join his drafts, and its words wait in the review box on the PR, open on its answer, to change
    /// before they go. The box is one for every answer (jai/prhub#185), so the answer is the open box's, not the words'.
    func addAskReviewToDrafts(_ message: PRAskChat.Message) {
        guard let draft = message.draft, let event = draft.reviewEvent else {
            return
        }
        addDrafts(draft.draftComments)
        openText(for: .review(event)).wrappedValue = draft.body
        descriptionReviewAction = PRReviewAction(event)
        markUsed(message)
        isShowingAsk = false
        model.onEvent(.askReviewUsed(.addedToDrafts))
    }

    /// Posted as Jai's review, from his account, with its line comments and any of his own drafts: the review's way
    /// (`submitReview`), so the toast follows it and a refusal puts it all back in his drafts and the box.
    func postAskReview(_ message: PRAskChat.Message) {
        guard let draft = message.draft, let event = draft.reviewEvent else {
            return
        }
        addDrafts(draft.draftComments)
        markUsed(message)
        model.onEvent(.askReviewUsed(.posted))
        do {
            try submitReview(draft.body, to: .review(event))
        } catch {
            askError = PRAskReadProblem(error)
        }
    }

    private func markUsed(_ message: PRAskChat.Message) {
        var used = model.settings.stringArray(forKey: Self.usedReviewsKey) ?? []
        used.append(message.id)
        model.settings.set(Array(used.suffix(Self.usedReviewsKept)), forKey: Self.usedReviewsKey)
        askReviewsUsed += 1
    }
}

// MARK: - A Linear comment Ask proposed

extension PRSession {
    /// One card's name: its answer, then its place under it.
    static func askLinearKey(_ message: PRAskChat.Message, _ index: Int) -> String {
        "\(message.id):\(index)"
    }

    /// The newest answer's one Linear comment that can post: what "go" posts. Nil with none, or more than one.
    var pendingAskLinear: (PRAskChat.Message, Int)? {
        guard let last = askChat?.messages.last(where: { !$0.isJai }), let cards = last.linear else {
            return nil
        }
        let ready = cards.indices.filter { cards[$0].canPost && cards[$0].state == .proposed }
        return ready.count == 1 ? (last, ready[0]) : nil
    }

    /// Posted as Jai with his Linear key, by the Worker, once. The chat comes back with the card posted, or failed with
    /// Linear's reason and a Retry.
    func postAskLinear(_ message: PRAskChat.Message, index: Int) async {
        let key = Self.askLinearKey(message, index)
        guard !askLinearPosting.contains(key) else {
            return
        }
        askLinearPosting.insert(key)
        askLinearProblems[key] = nil
        defer { askLinearPosting.remove(key) }
        do {
            let chat = try await model.postAskLinear(message: message.id, index: index, about: ref)
            withAnimation(AppMotion.swap) { askChat = chat }
            // Linear's refusal comes back on the card, in Linear's words.
            let card = chat.messages.first { $0.id == message.id }?.linear.flatMap { $0.indices.contains(index) ? $0[index] : nil }
            model.onEvent(.askLinearPosted(card?.state == .failed ? .failed(.refused) : .done))
        } catch {
            withAnimation(AppMotion.swap) { askLinearProblems[key] = error.localizedDescription }
            if let outcome = PRActionOutcome(error: error) {
                model.onEvent(.askLinearPosted(outcome))
            }
        }
    }
}

extension PRAskChat {
    /// The last question when it got no answer: one the Worker could not hand to the agent (`ask-queue.ts`), or a turn
    /// that failed (`ask-subscription.ts`). Retry sends its words again, and the Worker puts them in its place.
    var unsentQuestion: Message? {
        guard !isWorking, problem != nil, let last = messages.last, last.isJai else {
            return nil
        }
        return last
    }
}

extension PRAskChat.Message {
    /// The line a question was about, from its `path:line` and side, so a Retry asks about the same line.
    var askedAbout: PRAskQuestion.Anchor? {
        guard let anchor, let colon = anchor.lastIndex(of: ":"),
              let line = Int(anchor[anchor.index(after: colon)...])
        else {
            return nil
        }
        return PRAskQuestion.Anchor(path: String(anchor[..<colon]), line: line, side: side ?? PRDiffSide.right.rawValue)
    }
}

extension PullRequestRef {
    /// Case-insensitive key for matching a PR across standalone macOS Ask windows and routes.
    var normalizedAskKey: String {
        "\(repo.lowercased())#\(number)"
    }
}
