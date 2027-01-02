#if os(macOS)
    import AppKit
    import PRKitDesign
    import SwiftUI

    /// AppKit normally forwards the rest of a wheel gesture to the enclosing page at either end of the editor.
    /// A review owns that gesture, so its buttons stay put while the reader finds the first and last lines.
    struct MacReviewEditor: NSViewRepresentable {
        @Binding var text: String
        @Binding var focused: Bool
        @Binding var composing: Bool
        let placeholder: String
        var heightLimit: CGFloat = .greatestFiniteMagnitude
        @Environment(\.isEnabled) private var enabled
        @AppStorage(MacTextSize.key) private var scale = MacTextSize.standard

        func makeNSView(context _: Context) -> ReviewScrollView {
            let scroll = ReviewScrollView()
            let editor = ReviewTextView(frame: .zero)
            editor.focusOnAttach = enabled && text.isEmpty
            scroll.focused = $focused
            scroll.composing = $composing
            editor.isRichText = false
            editor.allowsUndo = true
            editor.isContinuousSpellCheckingEnabled = true
            editor.smartInsertDeleteEnabled = false
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.drawsBackground = false
            editor.isHorizontallyResizable = false
            editor.isVerticallyResizable = true
            editor.autoresizingMask = [.width]
            editor.textContainer?.widthTracksTextView = true
            editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
            editor.setAccessibilityIdentifier("inline-composer-field")
            editor.setAccessibilityLabel(placeholder)
            scroll.documentView = editor
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.drawsBackground = false
            scroll.setAccessibilityIdentifier("review-editor-viewport")
            editor.delegate = scroll
            return scroll
        }

        /// Measure in the same type as the actual text view, including wrapped and trailing blank lines.
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReviewScrollView, context _: Context) -> CGSize? {
            guard let editor = nsView.documentView as? NSTextView else { return nil }
            let width = proposal.width ?? nsView.bounds.width
            let font = MacTextSize.nativeFont(.footnote, scale: scale)
            let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
            let padding = editor.textContainer?.lineFragmentPadding ?? 0
            let available = max(1, width - 2 * padding)
            let content = NSAttributedString(string: text + " ", attributes: [.font: font])
            let size = CGSize(width: available, height: lineHeight * 10)
            let bounds = content.boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading])
            let linesHeight = min(max(ceil(bounds.height), lineHeight), 10 * lineHeight)
            return CGSize(width: width, height: min(heightLimit, linesHeight))
        }

        func updateNSView(_ scroll: ReviewScrollView, context _: Context) {
            guard let editor = scroll.documentView as? NSTextView else { return }
            scroll.text = $text
            scroll.focused = $focused
            scroll.composing = $composing
            editor.isEditable = enabled
            editor.setAccessibilityLabel(placeholder)
            let font = MacTextSize.nativeFont(.footnote, scale: scale)
            if editor.font != font {
                editor.font = font
            }
            if !editor.hasMarkedText(), editor.string != text {
                editor.string = text
            }
        }
    }

    private final class ReviewTextView: NSTextView {
        var focusOnAttach = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard focusOnAttach, let window else { return }
            focusOnAttach = false
            window.makeFirstResponder(self)
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            // The first focus arrives while SwiftUI is attaching the view. Publish it after layout.
            DispatchQueue.main.async { [weak self] in
                guard let self, window?.firstResponder === self else { return }
                PRInputProbe.shared?.focus(true)
                (delegate as? ReviewScrollView)?.focused?.wrappedValue = true
            }
            return true
        }

        // apple-lint: allow raw-keyboard-dismissal: AppKit calls this override when focus moves away from the editor.
        override func resignFirstResponder() -> Bool {
            // apple-lint: allow raw-keyboard-dismissal: AppKit decides whether the text view can give up focus.
            guard super.resignFirstResponder() else { return false }
            PRInputProbe.shared?.focus(false)
            (delegate as? ReviewScrollView)?.focused?.wrappedValue = false
            return true
        }

        override func keyDown(with event: NSEvent) {
            let selection = selectedRange()
            // Keep the second space out of the input system's double-space shortcut.
            guard isEditable, event.characters == " ",
                  event.modifierFlags.isDisjoint(with: [.command, .control, .option, .function]),
                  !hasMarkedText(), selection.length == 0, selection.location > 0, selection.location != NSNotFound,
                  (string as NSString).character(at: selection.location - 1) == 0x20
            else {
                super.keyDown(with: event)
                return
            }
            insertText(" ", replacementRange: selection)
        }

        override func insertTab(_ sender: Any?) {
            window?.selectNextKeyView(sender)
        }

        override func insertBacktab(_ sender: Any?) {
            window?.selectPreviousKeyView(sender)
        }

        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            (delegate as? ReviewScrollView)?.composing?.wrappedValue = hasMarkedText()
        }

        override func unmarkText() {
            let wasMarked = hasMarkedText()
            super.unmarkText()
            if wasMarked, let scroll = delegate as? ReviewScrollView {
                scroll.composing?.wrappedValue = false
                scroll.publishCommittedText(self)
            }
        }
    }

    final class ReviewScrollView: NSScrollView, NSTextViewDelegate {
        var text: Binding<String>?
        var focused: Binding<Bool>?
        var composing: Binding<Bool>?

        /// AppKit controls capitalization through the spell checker, separately from spelling correction.
        func textView(
            _: NSTextView, willCheckTextIn _: NSRange, options: [NSSpellChecker.OptionKey: Any],
            types _: UnsafeMutablePointer<NSTextCheckingTypes>
        ) -> [NSSpellChecker.OptionKey: Any] {
            var options = options
            options[.automaticCapitalizationEnabledKey] = false
            return options
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            publishCommittedText(editor)
        }

        func publishCommittedText(_ editor: NSTextView) {
            guard !editor.hasMarkedText() else { return }
            if composing?.wrappedValue == true {
                composing?.wrappedValue = false
            }
            guard text?.wrappedValue != editor.string else { return }
            text?.wrappedValue = editor.string
        }

        func textDidBeginEditing(_ notification: Notification) {
            // The window supplies an undo manager only once the text view starts editing. Undo can
            // change its storage without calling textDidChange, leaving SwiftUI with the old draft.
            guard let editor = notification.object as? NSTextView, let manager = editor.undoManager else { return }
            let center = NotificationCenter.default
            for event in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                center.addObserver(self, selector: #selector(undoHistoryChanged), name: event, object: manager)
            }
        }

        @objc private func undoHistoryChanged() {
            guard let editor = documentView as? NSTextView else { return }
            publishCommittedText(editor)
        }

        func textDidEndEditing(_: Notification) {
            NotificationCenter.default.removeObserver(self, name: .NSUndoManagerDidUndoChange, object: nil)
            NotificationCenter.default.removeObserver(self, name: .NSUndoManagerDidRedoChange, object: nil)
        }

        override func scrollWheel(with event: NSEvent) {
            guard let editor = documentView as? NSTextView, editor.frame.height > contentView.bounds.height else {
                nextResponder?.scrollWheel(with: event)
                return
            }
            var delta = event.scrollingDeltaY
            if !event.hasPreciseScrollingDeltas, let font = editor.font {
                delta *= NSLayoutManager().defaultLineHeight(for: font)
            }
            var destination = contentView.bounds
            destination.origin.y -= delta
            contentView.scroll(to: contentView.constrainBoundsRect(destination).origin)
            reflectScrolledClipView(contentView)
        }
    }
#endif
