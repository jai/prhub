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
            let drawn = try DrawnWindow(composer, size: CGSize(width: 320, height: 220), in: .light)
            let previous = drawn.window.windowScene?.keyWindow
            drawn.window.makeKeyAndVisible()
            defer {
                drawn.close()
                previous?.makeKey()
            }
            let editor = try #require(drawn.views(UITextView.self).first)
            #expect(editor.becomeFirstResponder())
            #expect(editor.autocorrectionType == .no)
            #expect(editor.autocapitalizationType == .none)
            #expect(editor.smartQuotesType == .no)
            #expect(editor.smartDashesType == .no)
            #expect(editor.spellCheckingType == .yes)
        }
    }
#endif
