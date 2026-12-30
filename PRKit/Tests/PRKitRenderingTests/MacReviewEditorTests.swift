#if os(macOS)
    import AppKit
    @testable import PRKit
    import PRKitDesign
    import SwiftUI
    import Testing

    /// Exercise AppKit's input client in a private, offscreen hosting window.
    @MainActor
    @Suite(.serialized)
    struct MacReviewEditorTests {
        @Observable final class Draft {
            var words = ""
            var label = "Say something"
            var focused = false
            var composing = false
        }

        private final class Page: NSResponder {
            var wheelEvents = 0

            override func scrollWheel(with _: NSEvent) {
                wheelEvents += 1
            }
        }

        private final class Control: NSView {
            override var acceptsFirstResponder: Bool {
                true
            }
        }

        private struct Editor: View {
            @Bindable var draft: Draft

            var body: some View {
                MacReviewEditor(text: $draft.words, focused: $draft.focused, composing: $draft.composing, placeholder: draft.label)
            }
        }

        private func withEditor(
            focus: Bool = true,
            _ body: @MainActor (NSTextView, Draft, DrawnWindow) async throws -> Void
        ) async throws {
            let draft = Draft()
            let suite = "MacReviewEditorTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(1.35, forKey: MacTextSize.key)
            let view = Editor(draft: draft).defaultAppStorage(defaults)
            let window = try DrawnWindow(view, size: CGSize(width: 320, height: 150), in: .dark)
            defer { window.close() }
            let scroll = try #require(window.scrollViews().compactMap { $0 as? ReviewScrollView }.first)
            let editor = try #require(scroll.documentView as? NSTextView)
            if focus {
                #expect(window.window.makeFirstResponder(editor))
            }
            try await body(editor, draft, window)
        }

        @Test func openingAnEmptyReviewPlacesTheCaretWithoutAClick() async throws {
            try await withEditor(focus: false) { editor, draft, window in
                #expect(window.window.firstResponder === editor)
                #expect(!draft.focused)
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.async { continuation.resume() }
                }
                #expect(draft.focused)
                #expect(window.window.makeFirstResponder(nil))
                #expect(!draft.focused)
            }
        }

        @Test func tabAndBacktabMoveBetweenControlsWithoutEditingTheDraft() async throws {
            try await withEditor { editor, draft, window in
                let previous = Control(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
                let next = Control(frame: CGRect(x: 20, y: 0, width: 10, height: 10))
                let content = try #require(window.window.contentView)
                content.addSubview(previous)
                content.addSubview(next)
                window.window.autorecalculatesKeyViewLoop = false
                previous.nextKeyView = editor
                editor.nextKeyView = next
                next.nextKeyView = previous
                editor.insertTab(nil)
                #expect(window.window.firstResponder === next)
                #expect(draft.words.isEmpty)
                #expect(window.window.makeFirstResponder(editor))
                editor.insertBacktab(nil)
                #expect(window.window.firstResponder === previous)
                #expect(draft.words.isEmpty)
            }
        }

        @Test func aWheelNotchScrollsOneLineOrReachesThePage() async throws {
            try await withEditor { editor, _, window in
                let scroll = try #require(editor.enclosingScrollView as? ReviewScrollView)
                let page = Page()
                scroll.nextResponder = page
                let event = try #require(CGEvent(
                    scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0
                ))
                let wheel = try #require(NSEvent(cgEvent: event))
                #expect(!wheel.hasPreciseScrollingDeltas)
                scroll.scrollWheel(with: wheel)
                #expect(page.wheelEvents == 1)
                let text = String(repeating: "Review\n", count: 30)
                editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
                window.window.contentView?.layoutSubtreeIfNeeded()
                scroll.contentView.scroll(to: .zero)
                scroll.scrollWheel(with: wheel)
                let font = try #require(editor.font)
                #expect(scroll.contentView.bounds.minY == NSLayoutManager().defaultLineHeight(for: font))
                #expect(page.wheelEvents == 1)
            }
        }

        @Test func updatesKeepTheCaretAndRoundTripEdits() async throws {
            try await withEditor { editor, draft, window in
                let selection = NSRange(location: NSNotFound, length: 0)
                editor.insertText("Before after", replacementRange: selection)
                editor.setSelectedRange(NSRange(location: 7, length: 0))
                draft.label = "Add a note"
                window.window.contentView?.layoutSubtreeIfNeeded()
                #expect(editor.accessibilityLabel() == "Add a note")
                #expect(editor.selectedRange().location == 7)
                editor.insertText("and ", replacementRange: selection)
                #expect(draft.words == "Before and after")
                window.window.contentView?.layoutSubtreeIfNeeded()
                #expect(editor.selectedRange().location == 11)
                draft.words = "Restored review"
                window.window.contentView?.layoutSubtreeIfNeeded()
                #expect(editor.string == draft.words)
            }
        }

        @Test func emptyReviewHidesThePlaceholderDuringComposition() async throws {
            try await withEditor { editor, draft, _ in
                let selection = NSRange(location: NSNotFound, length: 0)
                editor.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0), replacementRange: selection)
                #expect(draft.composing)
                #expect(draft.words.isEmpty)
                editor.insertText("仮名", replacementRange: selection)
                #expect(!draft.composing)
                #expect(draft.words == "仮名")
            }
        }

        @Test func markedTextStaysLocalUntilCommitted() async throws {
            try await withEditor { editor, draft, window in
                let selection = NSRange(location: NSNotFound, length: 0)
                editor.insertText("Before ", replacementRange: selection)
                #expect(draft.words == "Before ")
                editor.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0), replacementRange: selection)
                draft.label = "Add a note"
                window.window.contentView?.layoutSubtreeIfNeeded()
                #expect(editor.accessibilityLabel() == "Add a note")
                #expect(editor.hasMarkedText())
                #expect(draft.words == "Before ")
                editor.insertText("仮名", replacementRange: selection)
                #expect(!editor.hasMarkedText())
                #expect(draft.words == "Before 仮名")
                #expect(editor.selectedRange().location == draft.words.utf16.count)
            }
        }

        @Test func pasteUsesPlainTextAndUndoRestoresTheDraft() async throws {
            try await withEditor { editor, draft, _ in
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                let text = "Plain review\nSecond line"
                let styled = NSAttributedString(string: text, attributes: [.foregroundColor: NSColor.red])
                let range = NSRange(location: 0, length: styled.length)
                let rich = try #require(styled.rtf(from: range, documentAttributes: [:]))
                #expect(board.setData(rich, forType: .rtf))
                #expect(board.setString(text, forType: .string))
                #expect(editor.readSelection(from: board))
                #expect(draft.words == text)
                #expect(editor.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != .red)
                let undo = try #require(editor.undoManager)
                undo.undo()
                #expect(draft.words.isEmpty)
                undo.redo()
                #expect(draft.words == text)
            }
        }

        @Test func issue200ReviewKeepsSpellingMarksWithoutChangingText() async throws {
            try await withEditor { editor, _, _ in
                #expect(editor.isContinuousSpellCheckingEnabled)
                #expect(!editor.isAutomaticQuoteSubstitutionEnabled)
                #expect(!editor.isAutomaticDashSubstitutionEnabled)
                #expect(!editor.isAutomaticTextReplacementEnabled)
                #expect(!editor.isAutomaticSpellingCorrectionEnabled)
                #expect(!editor.smartInsertDeleteEnabled)
                var types = editor.enabledTextCheckingTypes
                let options = editor.delegate?.textView?(
                    editor, willCheckTextIn: NSRange(location: 0, length: 0), options: [:], types: &types
                )
                #expect(options?[.automaticCapitalizationEnabledKey] as? Bool == false)
            }
        }

        @Test func issue200SecondSpacePreservesTheCaretAndIntentionalPeriods() async throws {
            try await withEditor { editor, draft, window in
                editor.insertText("ab. c", replacementRange: NSRange(location: NSNotFound, length: 0))
                editor.setSelectedRange(NSRange(location: 1, length: 0))
                for flags in [NSEvent.ModifierFlags(), .capsLock, .shift] {
                    let space = try #require(NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                        windowNumber: window.window.windowNumber, context: nil, characters: " ",
                        charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
                    ))
                    editor.keyDown(with: space)
                }
                #expect(draft.words == "a   b. c")
                #expect(editor.selectedRange() == NSRange(location: 4, length: 0))
            }
        }

        @Test func issue200ReplyUsesTheStandardComposer() throws {
            let reply = InlineComposer(
                text: .constant("Reply"), placeholder: "Reply", buttonTitle: "Send",
                send: { _ in }, cancel: {}
            )
            let window = try DrawnWindow(reply, size: CGSize(width: 320, height: 150), in: .dark)
            defer { window.close() }
            #expect(!window.scrollViews().contains { $0 is ReviewScrollView })
        }

        @Test func nativeEditorUsesScaledTypeAndAccessibility() async throws {
            try await withEditor { editor, _, window in
                #expect(editor.accessibilityIdentifier() == "inline-composer-field")
                #expect(editor.accessibilityLabel() == "Say something")
                #expect(editor.font?.pointSize == MacTextSize.points(.footnote, scale: 1.35))
                #expect(editor.isContinuousSpellCheckingEnabled)
                #expect(editor.allowsUndo)
                #expect(!editor.isRichText)
                #expect(!editor.drawsBackground)
                #expect(window.window.appearance?.name == .darkAqua)
                #expect(editor.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            }
        }
    }
#endif
