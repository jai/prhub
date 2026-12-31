import UIKit
import XCTest

/// The diff's nav bar and tab bar leave as you scroll down a long file, and nothing can leave them gone with no way out:
/// the status bar brings them back, and the edge swipe goes back to the PR while they are gone (when they leave and
/// come back is PRKit's `DiffBarsTests`). On
/// `-PRHubLongDiff`, whose first PR has one file longer than the screen.
@MainActor
final class PRKitDiffBarsUITests: PRHubUITestCase {
    func testIssue212DiffReachesBothEdgesInLightMode() throws {
        openLongDiff(.light)
        try checkEdges(.light)
    }

    func testIssue212DiffReachesBothEdgesInDarkMode() throws {
        openLongDiff(.dark)
        try checkEdges(.dark)
    }

    func testIssue212LeftHandedIPadDiffReachesBothEdges() throws {
        try checkLeftHandedIPad(.light)
    }

    func testIssue212LeftHandedIPadDiffReachesBothEdgesInDarkMode() throws {
        try checkLeftHandedIPad(.dark)
    }

    private func checkLeftHandedIPad(_ appearance: XCUIDevice.Appearance) throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad split view")
        openLongDiff(appearance, arguments: ["-PRHubHandedness", "left"])
        try checkEdges(appearance)
    }

    private func checkEdges(_ appearance: XCUIDevice.Appearance) throws {
        let header = app.buttons["file-header-0"]
        let files = app.buttons["diff-files"]
        let table = app.tables.firstMatch
        app.waitForStill(header)
        let originalTop = table.frame.minY
        hideBars()
        app.waitForStill(files)
        XCTAssertTrue(header.isHittable)
        XCTAssertTrue(files.isHittable)
        let screen = app.windows.firstMatch.frame
        let shot = XCUIScreen.main.screenshot()
        // The fixture is all additions. Compare the edges with the same column of unobstructed code.
        let image = try XCTUnwrap(UIImage(data: shot.pngRepresentation)?.cgImage)
        let scale = CGFloat(image.width) / screen.width
        // The iPad can have a navigator column beside the diff.
        let width = 0.2 * header.frame.width
        let left = header.frame.midX - screen.minX
        let top = CGRect(x: left, y: header.frame.minY - screen.minY - 10, width: width, height: 6)
        let middle = CGRect(x: left, y: screen.height / 2, width: width, height: 6)
        let bottom = CGRect(x: left, y: screen.height - 10, width: width, height: 6)
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        let above = try greenTint(in: image, band: top.applying(transform))
        let reference = try greenTint(in: image, band: middle.applying(transform))
        let below = try greenTint(in: image, band: bottom.applying(transform))
        let attachment = XCTAttachment(screenshot: shot)
        let mode = appearance == .dark ? "dark" : "light"
        attachment.name = "issue-212-\(mode)-top-\(above)-code-\(reference)-bottom-\(below)"
        attachment.lifetime = .keepAlways
        add(attachment)
        continueAfterFailure = true
        XCTAssertEqual(table.frame.minY, originalTop, accuracy: 1, "The bars leave without moving the table")
        XCTAssertEqual(table.frame.minY, screen.minY, accuracy: 1)
        XCTAssertEqual(table.frame.maxY, screen.maxY, accuracy: 1)
        XCTAssertGreaterThan(reference, 0, "The code has the tint of added lines")
        // Halfway between the plain gap (zero) and the faintest bar in five runs per layout (3 of 22).
        let minimumBarTint = 0.5 * (3.0 / 22.0)
        XCTAssertGreaterThanOrEqual(Double(above), minimumBarTint * Double(reference), "The status bar shows the diff")
        XCTAssertGreaterThanOrEqual(Double(below), 0.3 * Double(reference), "The additions reach the home indicator")
    }

    private func greenTint(in image: CGImage, band: CGRect) throws -> Int {
        let strip = try XCTUnwrap(image.cropping(to: band.integral))
        var pixel = [UInt8](repeating: 0, count: 4)
        return try pixel.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.interpolationQuality = .high
            context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let channels = buffer.bindMemory(to: UInt8.self)
            return Int(channels[1]) - Int(channels[0])
        }
    }

    func testTheStatusBarBringsTheBarsBack() {
        openLongDiff(.light)
        hideBars()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01)).tap()
        waitForBars(shown: true, "a tap on the status bar goes to the top")
    }

    func testTheEdgeSwipeGoesBackWhileTheBarsAreHidden() {
        openLongDiff(.light)
        hideBars()
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        let review = app.buttons["pr-review-changes"]
        XCTAssertTrue(waitFor { review.exists && review.isHittable }, "back on the PR, not the list")
    }

    private func openLongDiff(_ appearance: XCUIDevice.Appearance, arguments: [String] = []) {
        app.launch(["-PRHubPaired", "-PRHubLongDiff"] + arguments, appearance: appearance)
        let row = app.staticTexts["Give the deploy team access to staging"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        // Files changed: the diff with its panel waiting, the code all there is.
        let diff = app.buttons["pr-files-changed"]
        XCTAssertTrue(diff.waitForExistence(timeout: 5))
        diff.tap()
        XCTAssertTrue(app.buttons["file-header-0"].waitForExistence(timeout: 5))
        waitForBars(shown: true, "the diff opens with its bars")
    }

    private func hideBars() {
        app.tables.firstMatch.swipeUp(velocity: .slow)
        waitForBars(shown: false, "scrolling down the code hides the bars")
    }

    /// The Settings tab stands for both bars, a phone's tab bar or an iPad's tabs at the top: they leave and come back
    /// together.
    private func waitForBars(shown: Bool, _ message: String) {
        let settings = app.tab(.settings)
        XCTAssertTrue(waitFor { (settings.exists && settings.isHittable) == shown }, message)
    }
}
