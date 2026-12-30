#if os(iOS)
    @testable import PRKit
    import SwiftUI
    import Testing
    import UIKit

    @MainActor
    struct ReviewInputTests {
        @Test func issue200ReviewKeepsSpellingMarksWithoutChangingText() throws {
            let composer = InlineComposer(
                text: .constant("Draft"), placeholder: "Comment", buttonTitle: "Send", reviewHeight: 220,
                send: { _ in }, cancel: {}
            )
            let reply = InlineComposer(
                text: .constant("Reply"), placeholder: "Reply", buttonTitle: "Send",
                send: { _ in }, cancel: {}
            )
            let content = ZStack {
                reply
                composer
            }
            let drawn = try DrawnWindow(content, size: CGSize(width: 320, height: 220), in: .light)
            let previous = drawn.window.windowScene?.keyWindow
            drawn.window.makeKeyAndVisible()
            defer {
                drawn.close()
                previous?.makeKey()
            }
            let fields = drawn.views(UITextView.self)
            let editor = try #require(fields.first { $0.text == "Draft" })
            let other = try #require(fields.first { $0.text == "Reply" })
            #expect(other.smartQuotesType == .default)
            #expect(other.smartDashesType == .default)
            #expect(other.smartInsertDeleteType == .default)
            #expect(editor.becomeFirstResponder())
            #expect(editor.autocorrectionType == .no)
            #expect(editor.autocapitalizationType == .none)
            #expect(editor.smartQuotesType == .no)
            #expect(editor.smartDashesType == .no)
            #expect(editor.smartInsertDeleteType == .no)
            #expect(editor.spellCheckingType == .yes)
        }
    }
#endif
