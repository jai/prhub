import PRKitCore
import PRKitDesign
import SwiftUI

/// The diff, with as little else on screen as can be: the bars leave as you read, Files and Key lines wait in a panel,
/// and a small capsule steps through the key lines. The panel is over the code on a phone, and a column beside it where
/// the screen has room. The comment box sits above the keyboard, with the line just over it. The review bar (Approve,
/// Request changes, Comment) sits under the code and leaves with the bars; what it opens takes its place.
struct PRDiffPage: View {
    @Bindable var session: PRSession
    let document: DiffDocument
    let rows: DiffRows
    /// What the review bar opened, while its box is open.
    @State private var reviewAction: PRReviewAction?
    @State private var containerWidth: CGFloat = 0
    @State private var reviewViewport: CGFloat = .greatestFiniteMagnitude
    /// The key lines strip's height, measured: the table's pinned file header sits under it.
    @State private var stripHeight: CGFloat = 0
    @Environment(\.openURL) private var openURL
    @Environment(\.pullRequestOpener) private var opener
    @Environment(\.handedness) private var handedness
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @AppStorage(diffFontIn: nil) private var diffFont
    @AppStorage(diffLineNumbersIn: nil) private var diffLineNumbers
    @AppStorage(PRSession.scrollsLongLinesKey) private var scrollsLongLines = false
    #if os(macOS)
        /// Read so the diff redraws when View → Make Text Bigger changes it.
        @AppStorage(MacTextSize.key) private var macTextScale = MacTextSize.standard
    #endif

    var body: some View {
        let panelAtLeading = HandednessPolicy.diffPanelEdge(for: handedness) == .leading
        HStack(spacing: 0) {
            if panelAtLeading, session.panelPlacement == .column, session.isPanelOpen {
                navigatorColumn(edge: .leading)
                Divider()
                    .ignoresSafeArea()
            }
            diff
            if !panelAtLeading, session.panelPlacement == .column, session.isPanelOpen {
                Divider()
                    .ignoresSafeArea()
                navigatorColumn(edge: .trailing)
            }
        }
        .background {
            // The diff uses a native table. Measure the same scroll viewport as the description
            // behind the table, without changing its scrolling or the bottom bar's safe area.
            if reviewAction != nil {
                ScrollView { Color.clear }
                    .onReviewViewportChange { reviewViewport = $0 }
                    .scrollDisabled(true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onGeometryChange(for: PanelGeometry.self) { [isRegularWidth, prefersColumn] proxy in
            let width = proxy.size.width
            return PanelGeometry(
                width: width,
                placement: .fitting(width: width, isRegularWidth: isRegularWidth, prefersColumn: prefersColumn)
            )
        } action: { geometry in
            containerWidth = geometry.width
            session.placePanel(geometry.placement)
        }
        .onChange(of: isRegularWidth) { _, isRegular in
            session.placePanel(.fitting(width: containerWidth, isRegularWidth: isRegular, prefersColumn: prefersColumn))
        }
        #if os(iOS)
        .sidePanel(
            isPresented: session.panelPlacement == .overlay && session.isShowingNavigator,
            edge: handedness.primaryEdge,
            close: session.closeNavigator
        ) {
            PRNavigator(session: session, document: document, files: rows.files)
        }
        #else
        .onAppear {
            session.placePanel(.column)
        }
        .macSidebarSwipe(
            isOpen: { session.isPanelOpen },
            open: { session.openPanel() },
            close: { session.closePanel() }
        )
        #endif
        .sensoryFeedback(.selection, trigger: session.selectedKeyLine?.id)
        // Again once key lines turn on, as when the person adds their Anthropic key with the diff open.
        .task(id: KeyLinesAsk(context: session.contextLines, isOffered: session.offersKeyLines)) {
            await session.loadKeyLines()
        }
        // Each time the diff shows, and at each new head: the ticks made on his other devices.
        .task(id: session.content?.detail.head) { await session.loadReviewedKeyLines() }
        // A Settings change to Wrap lines redraws an open diff live.
        .onChange(of: scrollsLongLines) { _, scrolls in
            if session.longLines.wraps == scrolls {
                session.setWrapsLongLines(!scrolls)
            }
        }
    }

    private var isRegularWidth: Bool {
        #if os(iOS)
            sizeClass == .regular
        #else
            true
        #endif
    }

    private var prefersColumn: Bool {
        #if os(macOS)
            true
        #else
            false
        #endif
    }

    private var showsFloatingControls: Bool {
        guard session.composingLine == nil, session.composingOffDiff == nil, reviewAction == nil,
              !session.isKeyboardUp
        else {
            return false
        }
        #if os(macOS)
            return !session.keyLineItems.isEmpty
        #else
            return true
        #endif
    }

    private var diff: some View {
        #if os(macOS)
            // Stack the review/composer strip below the table on macOS: safeAreaBar overlaps the table's bottom
            // overlay there, which pushed the floating key-line stepper on top of Request changes.
            VStack(spacing: 0) {
                if showsStrip {
                    keyLinesStrip
                        .background(Color.groundCard)
                }
                diffTable
                    .overlay(alignment: .bottom) {
                        if showsFloatingControls {
                            controls
                                .transition(.opacity)
                        }
                    }
                bottomBar
            }
        #else
            diffTable
                .overlay(alignment: .bottom) {
                    if showsFloatingControls {
                        controls
                            .transition(.opacity)
                    }
                }
                .safeAreaBar(edge: .bottom) {
                    bottomBar
                }
        #endif
    }

    private var extendsBelowBars: Bool {
        session.barsHidden && showsFloatingControls
    }

    private var diffTable: some View {
        GeometryReader { proxy in
            table(in: proxy)
        }
    }

    private func table(in proxy: GeometryProxy) -> some View {
        let table = DiffTableView(
            document: document, rows: rows, viewed: session.viewedFiles, jump: session.jump,
            composing: session.composingLine, topInset: proxy.safeAreaInsets.top + stripRoom, font: diffFont,
            lineNumbers: diffLineNumbers, onContent: { session.timer.contentLaidOut() }, actions: actions
        )
        #if os(iOS)
            var phoneTable = table
            phoneTable.bottomInset = extendsBelowBars ? proxy.safeAreaInsets.bottom : 0
            return phoneTable
                .overlay(alignment: .top) {
                    // The table runs behind the clock. Its inset keeps the pinned header below it.
                    Rectangle()
                        .fill(.bar)
                        .frame(height: proxy.safeAreaInsets.top)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .top) {
                    if showsStrip {
                        pinnedStrip(below: proxy.safeAreaInsets.top)
                    }
                }
                .ignoresSafeArea(.container, edges: extendsBelowBars ? .bottom : [])
                // A line comment can remove the bottom extension just as UIKit raises the keyboard.
                .transaction(value: extendsBelowBars) { @Sendable transaction in transaction.animation = nil }
                .diffExtendsUnderBars()
        #else
            return table
        #endif
    }

    private var bottomBar: some View {
        Group {
            if session.composingLine != nil {
                composer
            } else if let item = session.composingOffDiff {
                offDiffComposer(item)
            } else if let reviewAction {
                // A review sent from the diff is the end of the PR: back to the list, where the toast follows
                // it (Jai's feedback, build 305).
                PRReviewComposer(
                    session: session, action: reviewAction,
                    heightLimit: reviewViewport - Space.sm - Space.md,
                    sent: { opener?.stack.leaveDiff() },
                    close: { closeReview() }
                )
                .bottomStrip()
            } else if !session.barsHidden, let detail = session.content?.detail {
                PRReviewActions(session: session, isAuthor: detail.isAuthor, action: $reviewAction)
                    .bottomStrip()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(AppMotion.fold, value: session.barsHidden)
    }

    private func closeReview() {
        PRPlatform.endEditing()
        withAnimation(AppMotion.fold) { reviewAction = nil }
    }

    private var actions: DiffActions {
        DiffActions(
            folds: session.folds,
            setViewed: { session.setViewed($0, path: $1) },
            openURL: openURL,
            text: { line in PRComposerTarget(document, line: line).map(session.text(for:)) ?? .constant("") },
            replyText: { session.openText(for: .reply(thread: $0)) },
            compose: { line in
                withAnimation(AppMotion.fold) {
                    session.composingOffDiff = nil
                    session.compose(line, in: document)
                }
            },
            closeNote: { session.closeKeyLine() },
            isReviewed: { session.isReviewed($0) },
            setReviewed: { session.setReviewed($1, $0) },
            explain: session.offersAsk ? { session.explain($0, in: document) } : nil,
            setBarsHidden: { isHidden in
                guard session.barsHidden != isHidden else {
                    return
                }
                withAnimation(AppMotion.fold) { session.barsHidden = isHidden }
            },
            setKeyboardUp: { isUp in
                guard session.isKeyboardUp != isUp || session.barsHidden != isUp else { return }
                // UIKit already animates the keyboard and the safe area. Folding the bars again
                // during that transition starts a second animation on the same viewport.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    session.isKeyboardUp = isUp
                    session.barsHidden = isUp
                }
            },
            pending: PRPendingActions(session),
            reply: { thread, text in try await session.send(text, to: .reply(thread: thread)) },
            setResolved: { thread, resolved in try await session.setResolved(resolved, thread: thread) },
            showsFileOnTop: { file in
                if session.topFile != file {
                    session.topFile = file
                }
            },
            showWholeLine: { index in
                if document.lines.indices.contains(index) {
                    session.showWhole(document.lines[index], in: document)
                }
            },
            keyLineDraft: PRKeyLineDraftActions(
                isAdded: { session.pendingComment(on: $0) != nil },
                offers: { session.offersAddToReview($0) },
                add: { addToReview($0) }
            ),
            hidden: DiffHiddenActions(
                toggle: { session.toggle($0) },
                showAll: { session.showAll(of: $0) },
                retry: { session.retry($0) },
                setWholeFile: { session.setWholeFile($0, path: $1) }
            ),
            initialScrollAnchor: { session.diffScrollAnchor },
            recordScrollAnchor: { session.diffScrollAnchor = $0 }
        )
    }

    /// A key line's Add to review, from its note. A comment the review already has with no line in the diff is on
    /// the PR's page: back to it.
    private func addToReview(_ item: PRKeyLines.Item) {
        if session.addToReview(item) == .listedOnThePage {
            opener?.stack.back()
        }
    }

    /// The box for a key line whose line the diff does not show: the line's box, for a comment on the file.
    private func offDiffComposer(_ item: PRKeyLines.Item) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text("This line isn't in the diff, so the comment goes on the file.")
                .font(.appCaption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("key-line-box-off-diff")
            InlineComposer(
                text: session.offDiffText(for: item), placeholder: "Comment on this file",
                buttonTitle: PRPendingWords.addTitle(
                    usesPendingReview: session.usesPendingReview, hasPending: !session.pending.isEmpty
                ),
                sendAtLeading: HandednessPolicy.sendButtonAtLeading(for: handedness, isApproveAction: false),
                lines: 1 ... 6,
                send: { words in
                    PRPlatform.endEditing()
                    session.addToFile(words, for: item)
                },
                cancel: {
                    PRPlatform.endEditing()
                    session.closeOffDiffBox(for: item)
                }
            )
        }
        .bottomStrip()
    }

    private func closeComposer() {
        withAnimation(AppMotion.fold) { session.composingLine = nil }
    }

    @ViewBuilder private var composer: some View {
        if let index = session.composingLine, document.lines.indices.contains(index),
           let target = PRComposerTarget(document, line: document.lines[index])
        {
            if document.lines[index].isOutsideDiff {
                fileComposer(document.lines[index], target: target)
            } else {
                lineComposer(document.lines[index], target: target)
            }
        }
    }

    /// The box of a line the diff does not show. GitHub takes no comment on such a line, so the comment is kept for
    /// the review on the line's file, its words saying which line; the box says so.
    private func fileComposer(_ line: DiffDocument.Line, target: PRComposerTarget) -> some View {
        let text = session.text(for: target)
        return VStack(alignment: .leading, spacing: Space.sm) {
            Text(PRSession.onFileCaption)
                .font(.appFootnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("composer-on-file")
            InlineComposer(
                text: text,
                placeholder: "Comment on this file",
                buttonTitle: PRPendingWords.addTitle(
                    usesPendingReview: session.usesPendingReview, hasPending: !session.pending.isEmpty
                ),
                lines: 1 ... 6,
                send: { words in
                    PRPlatform.endEditing()
                    session.addPendingOnFile(words, path: document.files[line.file], line: line.newLine)
                    closeComposer()
                },
                cancel: {
                    text.wrappedValue = ""
                    PRPlatform.endEditing()
                    closeComposer()
                }
            )
        }
        .bottomStrip()
    }

    private func lineComposer(_ line: DiffDocument.Line, target: PRComposerTarget) -> some View {
        let text = session.text(for: target)
        let ask: ((String) -> Void)? = session.offersAsk ? { words in
            let anchor = session.askAnchor(for: target, code: document.text(of: line))
            text.wrappedValue = ""
            PRPlatform.endEditing()
            closeComposer()
            session.openAsk(about: anchor, words: words)
        } : nil
        return InlineComposer(
            text: text,
            placeholder: "Comment on this line",
            buttonTitle: PRPendingWords.addTitle(
                usesPendingReview: session.usesPendingReview, hasPending: !session.pending.isEmpty
            ),
            // Wrapped, the whole line is on screen over the box. Scrolled, a cut line is read here, as far as a
            // box can hold.
            context: !rows.wraps && document.isClipped(line)
                ? document.text(of: line, limit: DiffDocument.pieceBytes) : nil,
            lines: 1 ... 6,
            // The box closes at once and the toast follows the comment to GitHub, as a review's does.
            alternate: .init(title: "Comment now") { words in
                PRPlatform.endEditing()
                try session.submitReview(words, to: target)
                closeComposer()
            },
            ask: ask,
            send: { words in
                PRPlatform.endEditing()
                session.addDraft(words, on: target)
                closeComposer()
            },
            cancel: {
                text.wrappedValue = ""
                PRPlatform.endEditing()
                closeComposer()
            }
        )
        .bottomStrip()
    }
}

private extension PRDiffPage {
    /// The key line stepper (and on iOS, the panel button), floating cleanly over the bottom clearance above the
    /// review bar inside one unified Liquid Glass container, aligned to the user's chosen `Handedness` side.
    var controls: some View {
        let isLeftHanded = handedness == .left
        return GlassEffectContainer(spacing: Space.sm) {
            HStack(spacing: Space.sm) {
                if !isLeftHanded {
                    Spacer(minLength: 0)
                }
                #if os(iOS)
                    if isLeftHanded {
                        panelButton
                    }
                #endif
                if !session.keyLineItems.isEmpty {
                    stepper
                }
                #if os(iOS)
                    if !isLeftHanded {
                        panelButton
                    }
                #endif
                if isLeftHanded {
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, Space.md)
        .padding(.bottom, Space.md)
    }

    #if os(iOS)
        var panelButton: some View {
            let viewed = rows.files.filter { session.viewedFiles.contains($0.path) }.count
            let symbol = handedness == .left ? AppIcon.sidebarLeft.symbol : AppIcon.details.symbol
            return Button {
                session.togglePanel()
            } label: {
                Image(systemName: symbol)
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("\(viewed) of \(rows.files.count) viewed")
            .accessibilityIdentifier("diff-files")
        }
    #endif

    var stepper: some View {
        let items = session.keyLineItems
        let current = items.firstIndex { $0.id == session.selectedKeyLine?.id }
        return HStack(spacing: 0) {
            stepButton("Previous key line", symbol: "chevron.left", id: "key-line-previous", step: -1)
            Button {
                session.openPanel(on: .keyLines)
            } label: {
                Text(current.map { "\($0 + 1) of \(items.count)" } ?? PRKeyLines.counted(items.count))
                    .font(.appFootnote.weight(.semibold).monospacedDigit())
                    .contentTransition(.numericText())
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("key-line-position")
            stepButton("Next key line", symbol: "chevron.right", id: "key-line-next", step: 1)
        }
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    func stepButton(_ label: String, symbol: String, id: String, step: Int) -> some View {
        Button {
            session.stepKeyLine(by: step)
        } label: {
            Image(systemName: symbol)
                .font(.appFootnote.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    func navigatorColumn(edge: Edge) -> some View {
        PRNavigator(session: session, document: document, files: rows.files) {
            session.closePanel()
        }
        .frame(width: PRPanelPlacement.columnWidth(in: containerWidth))
        .transition(.move(edge: edge).combined(with: .opacity))
    }
}

/// The key lines strip (PRKeyLinesStrip): where it sits, and the room the table keeps for it.
private extension PRDiffPage {
    /// The key lines strip, once there are key lines (PRKeyLinesStrip).
    var showsStrip: Bool {
        !session.keyLineItems.isEmpty
    }

    var keyLinesStrip: some View {
        PRKeyLinesStrip(
            items: session.keyLineItems, selected: session.selectedKeyLine?.id,
            isReviewed: { session.isReviewed($0) }, show: { session.show($0) }, isRegularWidth: isRegularWidth
        )
    }

    /// Room the table keeps above its pinned file header for the strip, which is over the table on a phone and
    /// above it on the Mac.
    var stripRoom: CGFloat {
        #if os(iOS)
            showsStrip ? stripHeight : 0
        #else
            0
        #endif
    }

    #if os(iOS)
        /// The strip under the bars, over the table, whose inset keeps the pinned file header under it. With the bars
        /// gone its fill reaches up behind the clock, as the topmost pinned thing. It moves with the table's inset,
        /// which changes at once: an animated strip would slide over the header (jai/prhub#212).
        func pinnedStrip(below top: CGFloat) -> some View {
            keyLinesStrip
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stripHeight = $0 }
                .background(alignment: .top) {
                    Color.groundCard
                        .padding(.top, session.barsHidden ? -top : 0)
                        .allowsHitTesting(false)
                }
                .padding(.top, top)
                .transaction(value: top) { @Sendable transaction in transaction.animation = nil }
                .transaction(value: session.barsHidden) { @Sendable transaction in transaction.animation = nil }
        }
    #endif
}

private struct KeyLinesAsk: Hashable {
    let context: Int
    let isOffered: Bool
}

private struct PanelGeometry: Equatable {
    let width: CGFloat
    let placement: PRPanelPlacement
}

private extension View {
    /// What sits under the code: the review bar, the review box or a line's comment box, cleanly separated from code
    /// lines with generous breathing room above the floating Liquid Glass tab bar.
    func bottomStrip() -> some View {
        padding(.horizontal, Space.md)
            .padding(.top, Space.sm)
            .padding(.bottom, Space.md)
            .background(Color.groundCard)
            .overlay(alignment: .top) { Divider() }
    }
}
