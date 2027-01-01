import AppKit
import Foundation
@testable import PRHubCore
@testable import PRKit
import PRKitCore
import SwiftUI
import Testing

/// Measure the actual review composer in a host at two window heights, using the same session for all three actions.
@MainActor
struct PRHubReviewComposerTests {
    private let resources = IntegrationResources()

    private func session() -> PRSession {
        let worker = StandInWorker(samples: .prHub, staging: resources.directory(), isOffline: true)
        let client = PRViewerClient(access: .offline, transport: worker)
        let storage = PRKitStorage.onDisk(
            directory: resources.directory(), draftDirectory: resources.directory(), defaults: resources.defaults()
        )
        let model = PRsModel(client: client, storage: storage, network: PRNetwork(isOnline: false))
        return PRSession(
            ref: PullRequestRef(repo: "acme/web", number: 412), title: nil, content: nil, tappedAt: 0, model: model
        )
    }

    @Test func issue200OnlyAnEmptyReviewTakesFocusOnOpen() throws {
        let session = session()
        for words in ["", "Retained draft"] {
            let binding = session.text(for: .review(.requestChanges))
            binding.wrappedValue = words
            let view = PRReviewComposer(
                session: session, action: .requestChanges, showsPending: false, heightLimit: 300
            ) {}
            let window = host(NSHostingController(rootView: view))
            defer { close(window) }
            window.contentView?.layoutSubtreeIfNeeded()
            if words.isEmpty {
                let editor = try #require(window.firstResponder as? NSTextView)
                editor.insertText("First keystroke", replacementRange: NSRange(location: NSNotFound, length: 0))
                #expect(binding.wrappedValue == "First keystroke")
            } else {
                #expect(!(window.firstResponder is NSTextView))
                #expect(binding.wrappedValue == words)
            }
        }
    }

    @Test func issue200ReviewDraftKeepsDoubleSpace() throws {
        try withReview { editor, draft in
            for character in ["a", " ", " ", "b"] {
                editor.insertText(character, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            #expect(draft.wrappedValue == "a  b")
        }
    }

    @Test func issue200ReviewDraftKeepsPasteAfterWord() throws {
        try checkPaste("x", into: "a", expected: "ax")
    }

    @Test func issue200ReviewDraftKeepsPasteInsideWord() throws {
        try checkPaste("foo(bar)", into: "ab", expected: "afoo(bar)b")
    }

    private func checkPaste(_ text: String, into initial: String, expected: String) throws {
        try withReview { editor, draft in
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let source = NSTextView(frame: .zero)
            source.smartInsertDeleteEnabled = true
            source.string = text
            source.selectAll(nil)
            source.selectionGranularity = .selectByWord
            try #require(source.writeSelection(to: board, types: source.writablePasteboardTypes))
            editor.insertText(initial, replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.setSelectedRange(NSRange(location: 1, length: 0))
            try #require(editor.readSelection(from: board))
            #expect(draft.wrappedValue == expected)
        }
    }

    private func withReview(_ check: (NSTextView, Binding<String>) throws -> Void) throws {
        let session = session()
        let view = PRReviewComposer(session: session, action: .requestChanges, showsPending: false, heightLimit: 300) {}
        let window = host(NSHostingController(rootView: view))
        defer { close(window) }
        window.contentView?.layoutSubtreeIfNeeded()
        let editor = try #require(window.firstResponder as? NSTextView)
        try check(editor, session.text(for: .review(.requestChanges)))
    }

    @Test func longReviewFitsTheWindowAndSurvivesSwitchingActions() {
        let session = session()
        let words = (1 ... 40).map { "Review line \($0)" }.joined(separator: "\n")
        session.text(for: .review(.approve)).wrappedValue = words
        for action in [PRReviewAction.approve, .requestChanges, .comment] {
            #expect(session.text(for: action.target(hasDrafts: false)).wrappedValue == words)
            let short = height(session, action: action, limit: 150)
            let tall = height(session, action: action, limit: 600)
            #expect(short > 0 && short <= 150)
            #expect(tall > short && tall < 600)
        }
    }

    /// jai/prhub#220: under the diff the bar offers the box all the height above the keyboard. Approve on an iPhone Duo
    /// took all of it, the note's field in its middle and the diff gone behind it. Offered more room than its words need,
    /// each box stays as tall as its words; its limit only makes it shorter.
    @Test func issue220AReviewBoxTakesOnlyTheHeightItsWordsNeed() {
        let session = session()
        for action in [PRReviewAction.approve, .requestChanges, .comment] {
            let view = PRReviewComposer(session: session, action: action, heightLimit: 600) {}
            let controller = NSHostingController(rootView: view)
            let offeredLittle = controller.sizeThatFits(in: CGSize(width: size.width, height: 300)).height
            let offeredMuch = controller.sizeThatFits(in: size).height
            #expect(offeredLittle > 0 && offeredLittle < 200, "\(action.title): \(offeredLittle) pt with 300 offered")
            #expect(abs(offeredMuch - offeredLittle) < 1, "\(action.title): \(offeredMuch) pt with 800 offered")
            // Offered no height, as a scroll view (the PR's page) offers none: the same box.
            let offeredNone = height(session, action: action, limit: 600, showsPending: true)
            #expect(abs(offeredNone - offeredLittle) < 1, "\(action.title): \(offeredNone) pt with no height offered")
        }
        // A review longer than the room: the limit holds whether a height is offered or not, and the box is not made
        // shorter than its limit.
        let words = (1 ... 40).map { "Review line \($0)" }.joined(separator: "\n")
        session.text(for: .review(.approve)).wrappedValue = words
        let view = PRReviewComposer(session: session, action: .approve, heightLimit: 300) {}
        let underTheDiff = NSHostingController(rootView: view).sizeThatFits(in: size).height
        let offeredNone = height(session, action: .approve, limit: 300, showsPending: true)
        #expect(underTheDiff > 200 && underTheDiff <= 300, "A long review offered 800 pt: \(underTheDiff) pt")
        #expect(abs(offeredNone - underTheDiff) < 1, "A long review offered no height: \(offeredNone) pt")
    }

    /// jai/prhub#220: a box still taller than its cap (a long draft before its lines are measured, the largest text in
    /// landscape) reports the cap and keeps its bottom, where Send and Cancel are, at the cap's bottom.
    @Test func issue220AnOverTallBoxKeepsItsBottomAtTheCapsBottom() {
        let frames = CapFrames()
        let space = "issue220-cap"
        let content = VStack(spacing: 0) {
            Spacer(minLength: 0)
            PRHeightCap(limit: 100) {
                Color.clear
                    .frame(width: 200, height: 300)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frames.box = $0 }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frames.cap = $0 }
        }
        .frame(width: 200, height: 400)
        .coordinateSpace(.named(space))
        _ = NSApplication.shared
        let view = NSHostingView(rootView: content)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 200, height: 400), styleMask: .borderless, backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer {
            window.contentView = nil
            window.close()
        }
        view.layoutSubtreeIfNeeded()
        let deadline = Date().addingTimeInterval(2)
        while frames.box == nil || frames.cap == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let cap = frames.cap ?? .zero
        let box = frames.box ?? .zero
        #expect(abs(cap.height - 100) < 1, "The cap reports its limit: \(cap)")
        #expect(abs(cap.maxY - 400) < 1, "The cap sits at the bottom: \(cap)")
        #expect(abs(box.height - 300) < 1, "The box keeps its own height: \(box)")
        #expect(abs(box.maxY - cap.maxY) < 1, "The box's bottom is the cap's bottom: \(box) in \(cap)")
    }

    private func height(
        _ session: PRSession, action: PRReviewAction, limit: CGFloat, showsPending: Bool = false
    ) -> CGFloat {
        let view = PRReviewComposer(session: session, action: action, showsPending: showsPending, heightLimit: limit) {}
        let controller = NSHostingController(rootView: view)
        #expect(controller.sizeThatFits(in: size).height <= limit)
        let window = host(controller)
        defer { close(window) }
        controller.view.layoutSubtreeIfNeeded()
        return controller.view.fittingSize.height
    }

    private let size = CGSize(width: 390, height: 800)

    private func host(_ controller: NSHostingController<PRReviewComposer>) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = controller.view
        return window
    }

    private func close(_ window: NSWindow) {
        window.contentView = nil
        window.close()
    }
}

/// The frames a test reads back from a laid-out view.
@MainActor
private final class CapFrames {
    var cap: CGRect?
    var box: CGRect?
}
