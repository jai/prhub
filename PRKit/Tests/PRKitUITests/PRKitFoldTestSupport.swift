import XCTest

@MainActor
extension PRHubUITestCase {
    /// The three-file PR's diff, scrolled into its second file until that file's header stays put: pinned.
    func openSecondFilePinned() -> XCUIElement {
        app.launch(["-PRHubPaired", "-PRHubLongDiff"], appearance: .light)
        let row = app.staticTexts["Give every team access to staging"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let diff = app.buttons["pr-files-changed"].firstMatch
        XCTAssertTrue(diff.waitForExistence(timeout: 5))
        diff.tap()
        let table = app.tables.firstMatch
        let first = table.buttons["file-header-0"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let header = table.buttons["file-header-1"].firstMatch
        var last: CGFloat?
        for _ in 0 ..< 20 {
            table.swipeUp(velocity: .slow)
            guard header.isHittable else {
                last = nil
                continue
            }
            app.waitForStill(header)
            let top = header.frame.minY
            if let last, abs(top - last) <= 1, !first.isHittable {
                return header
            }
            last = top
        }
        XCTFail("the second file's header never pinned")
        return header
    }
}
