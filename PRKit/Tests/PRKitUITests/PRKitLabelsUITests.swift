import XCTest

/// A PR's labels put on and taken off on a real screen, over the sample PR acme/web#412, which comes with the label
/// "sample" on a repo of made-up labels (`PRSampleSet.sampleLabels`). The circular outlined ellipsis button in the
/// header opens the repo's labels in a dropdown popover with checkboxes; tapping a row toggles the label and updates
/// the PR's chips. Configured Quick Labels render directly as one-tap checkboxes on the PR header without opening the
/// popover.
///
/// What needs no running app is proven below this: the list drawn with the repo's labels and the PR's checked, and
/// the line that says so where they can't be changed, in light and dark, with their pictures
/// (`PRLabelsPanelRenderingTests`); what is checked, what is sent and what a refusal does (`PRLabelsTests`,
/// `PRQuickLabelsTests`).
@MainActor
final class PRKitLabelsUITests: PRHubUITestCase {
    private let checkout = "Show a retry button when checkout fails"

    override func setUpUI() {
        XCUIDevice.shared.orientation = .portrait
    }

    func testALabelIsPutOnAndTakenOffAndItsChipFollowsOnThePage() {
        app.launch(["-PRHubPaired", "-prhubAlertsDeclined", "YES"], appearance: .light)
        app.openPR(checkout)
        let edit = app.buttons["pr-labels-edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10), "Ellipsis labels button, in the PR's header")
        XCTAssertTrue(chip("sample").exists, "the PR's own label, as a chip")
        // PRCircleOutlineButtonStyle expands the 28 pt circle's tap area by Space.sm (8 pt) via contentShape,
        // so its accessibility frame reaches 4 pt across the Space.xs FlowLayout gap while its center sits after the chip.
        XCTAssertGreaterThan(
            edit.frame.midX, chip("sample").frame.maxX,
            "the ellipsis button (\(edit.frame)) sits after the label chip (\(chip("sample").frame))"
        )
        XCTAssertFalse(chip("bug").exists)

        // On: checked at once in the dropdown popover, and a chip on the page once it is closed.
        recordScreenshot("pr-labels-ellipsis-light")
        openTheList()
        let bug = row("bug")
        XCTAssertEqual(bug.label, "bug, off")
        XCTAssertEqual(row("sample").label, "sample, on", "the label the PR came with is checked")
        recordScreenshot("pr-labels-dropdown-light")
        bug.tap()
        XCTAssertTrue(waitFor { bug.label == "bug, on" }, "checked at once: \(bug.label)")
        XCTAssertEqual(row("sample").label, "sample, on", "the others stay as they were")
        closeTheList(afterChanging: bug)
        XCTAssertTrue(chip("bug").waitForExistence(timeout: 5), "its chip, on the PR's page")
        XCTAssertTrue(chip("sample").exists, "beside the one the PR came with")
        let lastChipMaxX = max(chip("sample").frame.maxX, chip("bug").frame.maxX)
        XCTAssertGreaterThan(
            edit.frame.midX, lastChipMaxX,
            "the ellipsis button (\(edit.frame)) stays after the last label chip (maxX \(lastChipMaxX))"
        )
        XCTAssertEqual(edit.label, "Labels", "the ellipsis button keeps its accessibility label")

        // Off: its check goes at once, and its chip leaves the page.
        openTheList()
        XCTAssertEqual(bug.label, "bug, on", "as it was left")
        bug.tap()
        XCTAssertTrue(waitFor { bug.label == "bug, off" }, "its check goes at once: \(bug.label)")
        closeTheList(afterChanging: bug)
        XCTAssertTrue(waitFor { !self.chip("bug").exists }, "its chip leaves the page")
        XCTAssertTrue(chip("sample").exists, "the PR's own label stays")
    }

    func testQuickLabelCheckboxesToggleDirectlyOnThePRPage() {
        app.launch(
            ["-PRHubPaired", "-prhubAlertsDeclined", "YES", "-PRHubQuickLabels", "auto-merge,bot:*,needs-qa"],
            appearance: .light
        )
        app.openPR(checkout)

        let autoMerge = quickLabel("auto-merge")
        let botReview = quickLabel("bot:review")
        let needsQA = quickLabel("needs-qa")
        XCTAssertTrue(autoMerge.waitForExistence(timeout: 10), "exact quick label checkbox on PR page")
        XCTAssertTrue(botReview.waitForExistence(timeout: 5), "prefix quick label checkbox on PR page")
        XCTAssertTrue(needsQA.exists, "second exact quick label checkbox on PR page")
        XCTAssertEqual(autoMerge.label, "auto-merge, off")
        XCTAssertEqual(botReview.label, "bot:review, off")

        // One-tap toggle on without opening the ellipsis dropdown.
        autoMerge.tap()
        XCTAssertTrue(waitFor { autoMerge.label == "auto-merge, on" }, "toggled on: \(autoMerge.label)")
        XCTAssertFalse(chip("auto-merge").exists, "quick labels do not duplicate as regular chips")

        botReview.tap()
        XCTAssertTrue(waitFor { botReview.label == "bot:review, on" }, "toggled on: \(botReview.label)")
        recordScreenshot("pr-quick-labels-light")

        // Ellipsis dropdown reflects the exact same checked state.
        openTheList()
        XCTAssertEqual(row("auto-merge").label, "auto-merge, on")
        XCTAssertEqual(row("bot:review").label, "bot:review, on")
        closeTheList()

        // One-tap toggle off directly on the PR page.
        autoMerge.tap()
        XCTAssertTrue(waitFor { autoMerge.label == "auto-merge, off" }, "toggled off: \(autoMerge.label)")
    }

    func testLabelsAndQuickLabelsInDarkMode() {
        app.launch(
            ["-PRHubPaired", "-prhubAlertsDeclined", "YES", "-PRHubQuickLabels", "auto-merge,bot:*,needs-qa"],
            appearance: .dark
        )
        app.openPR(checkout)
        let autoMerge = quickLabel("auto-merge")
        XCTAssertTrue(autoMerge.waitForExistence(timeout: 10))
        autoMerge.tap()
        XCTAssertTrue(waitFor { autoMerge.label == "auto-merge, on" })
        recordScreenshot("pr-quick-labels-dark")
        openTheList()
        recordScreenshot("pr-labels-dropdown-dark")
        closeTheList()
    }

    // MARK: - Steps

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// A label's row in the dropdown popover: a button where labels can be changed, else words.
    private func row(_ name: String) -> XCUIElement {
        element("pr-label-\(name)")
    }

    /// A quick-label checkbox directly on the PR's header.
    private func quickLabel(_ name: String) -> XCUIElement {
        app.buttons["pr-quick-label-\(name)"].firstMatch
    }

    /// A label's chip in the PR's header.
    private func chip(_ name: String) -> XCUIElement {
        app.staticTexts["pr-label-chip-\(name)"].firstMatch
    }

    /// Ellipsis button, on the PR's page: opens the dropdown popover with the repo's labels read.
    private func openTheList() {
        let edit = app.buttons["pr-labels-edit"]
        XCTAssertTrue(waitFor { edit.exists && edit.isHittable }, "Labels, in the PR's header")
        app.waitForStill(edit)
        edit.tap()
        XCTAssertTrue(row("bug").waitForExistence(timeout: 5), "the repo's labels")
        XCTAssertTrue(waitFor { self.row("bug").isHittable }, "the dropdown popover is open")
        app.waitForStill(row("bug"))
    }

    /// Close, in the popover's heading.
    private func closeTheList(afterChanging changedRow: XCUIElement? = nil) {
        let close = app.buttons["pr-labels-close"].firstMatch
        if let changedRow {
            // The checkmark changes optimistically. Adding or removing its chip also moves
            // the ellipsis and its popover, so resolve Close's hit point after the move.
            XCTAssertTrue(waitFor { changedRow.isEnabled }, "The label change has finished")
            app.waitForStill(close)
        }
        let frame = close.frame
        let place = "Close at \(frame)"
        XCTAssertGreaterThanOrEqual(frame.width, 44, "a finger's width. \(place)")
        XCTAssertGreaterThanOrEqual(frame.height, 44, "a finger's height. \(place)")
        XCTAssertTrue(close.isHittable, place)
        close.tap()
        let bug = row("bug")
        XCTAssertTrue(
            waitFor { !bug.exists || !bug.isHittable },
            "the dropdown has closed. \(place); the app is \(app.state == .runningForeground ? "in front" : "not in front")"
        )
    }
}
