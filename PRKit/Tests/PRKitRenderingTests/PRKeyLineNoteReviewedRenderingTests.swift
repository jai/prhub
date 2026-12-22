import Foundation
@testable import PRKit
import SwiftUI
import Testing
#if os(iOS)
    import UIKit
#endif

extension Color.Resolved {
    /// Composites this colour over an opaque `ground`, matching on-screen alpha blending.
    func composited(over ground: Color.Resolved) -> Color.Resolved {
        Color.Resolved(
            red: red * opacity + ground.red * (1 - opacity),
            green: green * opacity + ground.green * (1 - opacity),
            blue: blue * opacity + ground.blue * (1 - opacity)
        )
    }
}

/// Rendering tests for the key-line note's Reviewed done state (Variant A):
/// marking Reviewed fades only the note body text and turns the Reviewed button's circle and label faded green,
/// keeping all frames identical and leaving Key lines rows and Files list done ticks at full brightness.
@MainActor
struct PRKeyLineNoteReviewedRenderingTests {
    private static let width: CGFloat = 370
    private static let scale: CGFloat = 2
    private static let item = PRKeyLines.Item(
        path: "src/checkout/CheckoutError.tsx", line: 9, side: "RIGHT", kind: "risk",
        why: "If retryPayment throws, retrying stays true and the button stays disabled."
    )
    private static let file = DiffRows.File(
        path: "src/checkout/CheckoutError.tsx", change: .init(added: 12, removed: 3), rows: []
    )

    private func actions(reviewed: @escaping () -> Bool) -> DiffActions {
        DiffActions(
            folds: FoldSet(), setViewed: { _, _ in }, openURL: OpenURLAction { _ in .handled },
            text: { _ in .constant("") }, replyText: { _ in .constant(nil) }, compose: { _ in }, closeNote: {},
            isReviewed: { _ in reviewed() }, setReviewed: { _, _ in }, explain: { _ in }, setBarsHidden: { _ in },
            setKeyboardUp: { _ in }, pending: .none, reply: { _, _ in }, setResolved: { _, _ in },
            showsFileOnTop: { _ in }, showWholeLine: { _ in },
            keyLineDraft: PRKeyLineDraftActions(isAdded: { _ in false }, offers: { _ in true }, add: { _ in }),
            hidden: DiffHiddenActions()
        )
    }

    private func render(
        _ view: some View, width: CGFloat? = Self.width, in scheme: ColorScheme,
        textSize: DynamicTypeSize = .large, contrast: ColorSchemeContrast? = nil, nativeText: Bool = true
    ) throws -> (bitmap: Bitmap, image: CGImage) {
        let content = view
            .frame(width: width)
            .tint(Color.accentColor)
            .environment(\.colorScheme, scheme)
            .environment(\.dynamicTypeSize, textSize)
            .environment(\.keyLineContrastOverride, contrast)
        #if os(iOS)
            if nativeText, let width {
                let image = try DrawnWindow.fittedImage(content, width: width, in: scheme, scale: Self.scale)
                return try (Bitmap(image), image)
            }
        #endif
        let renderer = ImageRenderer(content: content)
        renderer.scale = Self.scale
        let image = try renderer.settledImage()
        return try (Bitmap(image), image)
    }

    private func pixel(_ points: CGFloat) -> Int {
        Int((points * Self.scale).rounded())
    }

    private func maxInkContrast(in bitmap: Bitmap, rows: Range<Int>, against ground: Pixel) -> Double {
        var best = 1.0
        for row in rows {
            for column in 0 ..< bitmap.width {
                best = max(best, bitmap[column, row].contrast(with: ground))
            }
        }
        return best
    }

    private func rowsDiffer(_ first: Bitmap, _ second: Bitmap, rows: Range<Int>, columns: Range<Int>) -> Bool {
        rows.contains { row in
            columns.contains { column in first[column, row].distance(to: second[column, row]) >= 12 }
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func markingReviewedFadesBodyAndReviewedButtonWithoutMovingAnything(_ scheme: ColorScheme) throws {
        let openDraw = try render(PRKeyLineNote(item: Self.item, actions: actions { false }), in: scheme)
        let reviewedDraw = try render(PRKeyLineNote(item: Self.item, actions: actions { true }), in: scheme)
        let unmarkedDraw = try render(PRKeyLineNote(item: Self.item, actions: actions { false }), in: scheme)
        try Attachment.record(openDraw.image.png(), named: "key-line-note-before-\(scheme).png")
        try Attachment.record(reviewedDraw.image.png(), named: "key-line-note-after-\(scheme).png")

        let open = openDraw.bitmap
        let reviewed = reviewedDraw.bitmap
        let unmarked = unmarkedDraw.bitmap
        #expect(open.width == reviewed.width && open.height == reviewed.height, "note size is identical before and after")
        #expect(open.width == unmarked.width && open.height == unmarked.height, "same size after un-marking")
        guard open.width == reviewed.width, open.height == reviewed.height,
              open.width == unmarked.width, open.height == unmarked.height
        else { return }
        #expect(!rowsDiffer(open, unmarked, rows: 0 ..< open.height, columns: 0 ..< open.width), "un-marking restores initial pixels")

        // Top header row (StatusChip, Copy, Close) stays unchanged.
        let headerEnd = pixel(Space.xs + PRStyle.rowHeight)
        #expect(!rowsDiffer(open, reviewed, rows: 0 ..< headerEnd, columns: 0 ..< open.width), "header unchanged")

        // Bottom-left action buttons (Explain, Add to review) stay unchanged.
        let footerStart = open.height - pixel(PRStyle.inset + PRStyle.controlHeight)
        let leftHalf = 0 ..< (open.width / 2)
        #expect(!rowsDiffer(open, reviewed, rows: footerStart ..< open.height, columns: leftHalf), "left buttons unchanged")

        // Body text fades smoothly toward groundCard while remaining clearly legible against it.
        let bodyRows = headerEnd ..< footerStart
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let card = Pixel(Color.groundCard.resolve(in: environment))
        let openBodyContrast = maxInkContrast(in: open, rows: bodyRows, against: card)
        let reviewedBodyContrast = maxInkContrast(in: reviewed, rows: bodyRows, against: card)
        #expect(reviewedBodyContrast < openBodyContrast, "body text fades when reviewed")
        #if os(iOS)
            #expect(reviewedBodyContrast >= 3.0, "faded body text stays legible in \(scheme): \(reviewedBodyContrast):1")
        #else
            #expect(reviewedBodyContrast >= 2.5, "faded body text stays legible on macOS in \(scheme): \(reviewedBodyContrast):1")
        #endif

        // Bottom-right Reviewed button changes in place.
        let rightHalf = (open.width / 2) ..< open.width
        #expect(rowsDiffer(open, reviewed, rows: footerStart ..< open.height, columns: rightHalf), "Reviewed button updates")
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func increaseContrastRaisesFadedBodyContrastAndKeepsSizeIdentical(_ scheme: ColorScheme) throws {
        let standard = try render(PRKeyLineNote(item: Self.item, actions: actions { true }), in: scheme)
        let increased = try render(
            PRKeyLineNote(item: Self.item, actions: actions { true }), in: scheme, contrast: .increased
        )
        try Attachment.record(increased.image.png(), named: "key-line-note-accessible-alt-\(scheme).png")
        try Attachment.record(proofSheet(in: scheme).png(), named: "variant-a-proof-\(scheme).png")
        try Attachment.record(accessibleAlternativeSheet(in: scheme).png(), named: "accessible-alternative-\(scheme).png")
        #expect(standard.bitmap.width == increased.bitmap.width && standard.bitmap.height == increased.bitmap.height)

        let headerEnd = pixel(Space.xs + PRStyle.rowHeight)
        let footerStart = standard.bitmap.height - pixel(PRStyle.inset + PRStyle.controlHeight)
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        let card = Pixel(Color.groundCard.resolve(in: environment))
        let standardContrast = maxInkContrast(in: standard.bitmap, rows: headerEnd ..< footerStart, against: card)
        let increasedContrast = maxInkContrast(in: increased.bitmap, rows: headerEnd ..< footerStart, against: card)
        #expect(increasedContrast > standardContrast, "Increase Contrast raises reviewed body contrast in \(scheme)")
        #expect(increasedContrast >= 4.5, "Increase Contrast reviewed body clears WCAG AA 4.5:1 in \(scheme): \(increasedContrast):1")
    }

    private func proofCaption(_ text: String) -> some View {
        Text(text).font(.appCaption).foregroundStyle(.secondary)
    }

    private func proofSheet(in scheme: ColorScheme) throws -> CGImage {
        let sheet = VStack(alignment: .leading, spacing: Space.sm) {
            proofCaption("Key-line note — Before (not reviewed)")
            PRKeyLineNote(item: Self.item, actions: actions { false })
            proofCaption("Key-line note — After (Variant A: 0.45)")
            PRKeyLineNote(item: Self.item, actions: actions { true })
            proofCaption("Key lines row — reviewed tick unchanged (full brightness)")
            PRKeyLineRow(
                item: Self.item, isSelected: false, isReviewed: true, show: {}, explain: {}, setReviewed: { _ in }
            )
            proofCaption("Files list — viewed tick unchanged (full brightness)")
            PRFileList(files: [Self.file], viewed: [Self.file.path], show: { _ in }).row(Self.file)
                .background(Color.groundCard)
                .clipShape(.rect(cornerRadius: PRStyle.cardRadius, style: .continuous))
        }
        .padding(Space.md)
        .background(Color.groundList)
        return try render(sheet, width: 402, in: scheme).image
    }

    private func accessibleAlternativeSheet(in scheme: ColorScheme) throws -> CGImage {
        let sheet = VStack(alignment: .leading, spacing: Space.sm) {
            proofCaption("Before (not reviewed)")
            PRKeyLineNote(item: Self.item, actions: actions { false })
            proofCaption("Variant A (approved: body 0.45, label 0.45)")
            PRKeyLineNote(item: Self.item, actions: actions { true })
            proofCaption("Accessible alternative (Increase Contrast: body 0.65, label 0.80)")
            PRKeyLineNote(item: Self.item, actions: actions { true })
                .environment(\.keyLineContrastOverride, .increased)
        }
        .padding(Space.md)
        .background(Color.groundList)
        return try render(sheet, width: 402, in: scheme).image
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func markingReviewedKeepsSizeIdenticalInLargestText(_ scheme: ColorScheme) throws {
        let open = try render(
            PRKeyLineNote(item: Self.item, actions: actions { false }), in: scheme, textSize: .accessibility5
        ).bitmap
        let reviewed = try render(
            PRKeyLineNote(item: Self.item, actions: actions { true }), in: scheme, textSize: .accessibility5
        ).bitmap
        #expect(open.width == reviewed.width && open.height == reviewed.height, "ViewThatFits keeps exact size at AX5")
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func keyLinesRowAndFilesListDoneTicksStayAtFullBrightness(_ scheme: ColorScheme) throws {
        let keyLineTick = try render(
            PRKeyLineCheck(isReviewed: true, toggle: {}, identifier: "tick").background(Color.groundCard),
            width: nil, in: scheme
        ).bitmap
        let fileList = try render(
            PRFileList(files: [Self.file], viewed: [Self.file.path], show: { _ in }).row(Self.file)
                .background(Color.groundCard),
            width: 340, in: scheme, nativeText: false
        ).bitmap
        let standaloneTick = try render(
            PRCheckCircle(isOn: true).padding(Space.sm).background(Color.groundCard),
            width: nil, in: scheme
        ).bitmap

        #expect(keyLineTick.width > 0 && fileList.width > 0 && standaloneTick.width > 0)

        #if os(iOS)
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            let fullGreen = Pixel(Color.toneGood.resolve(in: environment))
            let card = Color.groundCard.resolve(in: environment)
            let fadedGreen = Pixel(
                Color.Resolved(
                    red: Color.toneGood.resolve(in: environment).red,
                    green: Color.toneGood.resolve(in: environment).green,
                    blue: Color.toneGood.resolve(in: environment).blue,
                    opacity: Float(PRStyle.doneOpacity)
                ).composited(over: card)
            )

            let keyLineFull = countPixelsNear(fullGreen, in: keyLineTick, tolerance: 22)
            let fileListFull = countPixelsNear(fullGreen, in: fileList, columns: 0 ..< pixel(60), tolerance: 22)
            let standaloneFull = countPixelsNear(fullGreen, in: standaloneTick, tolerance: 22)
            #expect(keyLineFull >= 20, "Key lines row tick stays full brightness \(fullGreen) (not \(fadedGreen)): \(keyLineFull)")
            #expect(fileListFull >= 20, "Files list tick stays full brightness \(fullGreen) (not \(fadedGreen)): \(fileListFull)")
            #expect(standaloneFull >= 20, "PRCheckCircle stays full brightness \(fullGreen): \(standaloneFull)")

            let header = DiffFileHeader(reuseIdentifier: DiffFileHeader.identifier)
            let metrics = DiffMetrics(DiffFont(face: .system, size: 12), traits: UITraitCollection(preferredContentSizeCategory: .large))
            header.frame = CGRect(x: 0, y: 0, width: 340, height: metrics.fileHeaderHeight)
            header.configure(Self.file, section: 0, isCollapsed: false, isViewed: true, metrics: metrics)
            let viewedButton = try #require(
                allSubviews(of: header).compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "file-viewed-0" }
            )
            #expect(viewedButton.alpha == 1, "DiffFileHeader viewed tick stays at full brightness")
        #endif
    }

    #if os(iOS)
        private func countPixelsNear(
            _ target: Pixel, in bitmap: Bitmap, columns: Range<Int>? = nil, tolerance: Int
        ) -> Int {
            let columnRange = columns ?? (0 ..< bitmap.width)
            var count = 0
            for row in 0 ..< bitmap.height {
                for column in columnRange where bitmap[column, row].distance(to: target) <= tolerance {
                    count += 1
                }
            }
            return count
        }

        private func allSubviews(of view: UIView) -> [UIView] {
            view.subviews.flatMap { [$0] + allSubviews(of: $0) }
        }

        @Test func changingSelectableTextStyleKeepsTheNativeSelection() async throws {
            let state = SelectableTextStyleState()
            let words = "A retry 🧪 can pay twice if the server doesn't ignore repeats."
            let window = try DrawnWindow(
                SelectableTextStyleFixture(words: words, state: state),
                size: CGSize(width: 220, height: 200), in: .light
            )
            defer { window.close() }
            _ = try await window.picture()
            let text = try #require(window.views(UITextView.self).first { $0.text == words })
            let before = try #require(text.attributedText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            let selection = NSRange(location: 2, length: 38)
            text.selectedRange = selection

            state.quiet = true
            _ = try await window.picture()
            let after = try #require(text.attributedText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            #expect(before != after, "the representable applied the new color")
            #expect(text.selectedRange == selection, "style-only updates keep the selected range, including emoji")
        }

        @Test func liveToggleKeepsHostedNoteSizeAndControlFramesIdentical() throws {
            let state = KeyLineNoteReviewState()
            let note = PRKeyLineNote(item: Self.item, actions: actions { state.isReviewed })
            let controller = UIHostingController(rootView: note)
            controller.safeAreaRegions = []
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let targetWidth = Self.width
            let window = UIWindow(windowScene: scene)
            let initialFit = controller.sizeThatFits(in: CGSize(width: targetWidth, height: .infinity))
            window.frame = CGRect(origin: .zero, size: initialFit)
            window.rootViewController = controller
            window.isHidden = false
            defer {
                window.isHidden = true
                window.rootViewController = nil
                window.windowScene = nil
            }
            window.layoutIfNeeded()
            let initialSize = controller.sizeThatFits(in: CGSize(width: targetWidth, height: .infinity))
            let initialBounds = controller.view.bounds
            let explanation = try #require(allSubviews(of: controller.view).compactMap { $0 as? UITextView }.first)
            #expect(!explanation.isEditable && explanation.isSelectable && !explanation.isScrollEnabled)
            let selection = NSRange(location: 3, length: 25)
            explanation.selectedRange = selection

            state.isReviewed = true
            window.layoutIfNeeded()
            let reviewedSize = controller.sizeThatFits(in: CGSize(width: targetWidth, height: .infinity))
            #expect(reviewedSize == initialSize, "marking Reviewed changes no hosted size")
            #expect(controller.view.bounds == initialBounds, "marking Reviewed changes no bounds")
            #expect(explanation.selectedRange == selection, "unrelated updates preserve the selection")

            state.isReviewed = false
            window.layoutIfNeeded()
            let unmarkedSize = controller.sizeThatFits(in: CGSize(width: targetWidth, height: .infinity))
            #expect(unmarkedSize == initialSize, "un-marking Reviewed changes no hosted size")
        }
    #endif
}

#if os(iOS)
    @MainActor
    @Observable
    private final class SelectableTextStyleState {
        var quiet = false
    }

    private struct SelectableTextStyleFixture: View {
        let words: String
        let state: SelectableTextStyleState

        var body: some View {
            PRSelectableText(words, color: state.quiet ? .inkQuiet : .ink)
                .font(.appFootnote)
        }
    }

    @MainActor
    @Observable
    private final class KeyLineNoteReviewState {
        var isReviewed = false
    }
#endif
