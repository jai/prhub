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
        waitForTableToSettle(table)
        let originalTop = table.frame.minY
        hideBars()
        waitForTableToSettle(table)
        XCTAssertTrue(header.isHittable)
        XCTAssertTrue(files.isHittable)
        let screen = app.windows.firstMatch.frame
        let shot = XCUIScreen.main.screenshot()
        // The fixture is all additions. Compare the edges with the same column of unobstructed code.
        let image = try screenImage(shot)
        let scale = CGFloat(image.width) / screen.width
        // The iPad can have a navigator column beside the diff.
        let width = 0.2 * header.frame.width
        let left = header.frame.midX - screen.minX
        let edgeInset: CGFloat = 10
        let bandHeight: CGFloat = 6
        let openCodeY = screen.height / 2
        let headerTop = header.frame.minY - screen.minY
        let top = CGRect(x: left, y: headerTop - edgeInset, width: width, height: bandHeight)
        let middle = CGRect(x: left, y: openCodeY, width: width, height: bandHeight)
        let bottom = CGRect(x: left, y: screen.height - edgeInset, width: width, height: bandHeight)
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        let above = try greenTint(in: image, band: top.applying(transform))
        let reference = try greenTint(in: image, band: middle.applying(transform))
        let below = try greenTint(in: image, band: bottom.applying(transform))
        let viewport = table.frame
        let bar = CGRect(x: viewport.minX - screen.minX, y: 0, width: viewport.width, height: headerTop)
        let (change, first, next) = try barChange(afterScrolling: table, from: image, band: bar.applying(transform))
        let attachment = XCTAttachment(screenshot: shot)
        let mode = appearance == .dark ? "dark" : "light"
        let delta = String(format: "%.3f", change)
        attachment.name = "issue-212-\(mode)-top-\(above)-code-\(reference)-bottom-\(below)-change-\(delta)-lines-\(first)-\(next)"
        attachment.lifetime = .keepAlways
        add(attachment)
        continueAfterFailure = true
        XCTAssertEqual(viewport.minY, originalTop, accuracy: 1, "The bars leave without moving the table")
        XCTAssertEqual(viewport.minY, screen.minY, accuracy: 1)
        XCTAssertEqual(viewport.maxY, screen.maxY, accuracy: 1)
        XCTAssertGreaterThan(reference, 0, "The code has the tint of added lines")
        // Halfway between the plain gap (zero) and the faintest bar in five runs per layout (3 of 22).
        let minimumBarTint = 0.5 * (3.0 / 22.0)
        XCTAssertGreaterThanOrEqual(Double(above), minimumBarTint * Double(reference), "The status bar shows the diff")
        XCTAssertGreaterThanOrEqual(Double(below), 0.3 * Double(reference), "The additions reach the home indicator")
        // Mean absolute change on a 0...255 channel scale. A solid fill stays at zero.
        XCTAssertGreaterThanOrEqual(change, 0.02, "The status bar shows the code moving behind it")
    }

    private func screenImage(_ shot: XCUIScreenshot) throws -> CGImage {
        let image = try XCTUnwrap(UIImage(data: shot.pngRepresentation))
        guard image.imageOrientation != .up else { return try XCTUnwrap(image.cgImage) }
        // Landscape screenshots store portrait pixels with an orientation tag.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let upright = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(at: .zero)
        }
        return try XCTUnwrap(upright.cgImage)
    }

    private func waitForTableToSettle(_ table: XCUIElement) {
        // The viewport can be still while its rows are moving.
        let line = table.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'diff-line-'")).firstMatch
        var previous: (CGRect, String, CGRect)?
        var stable = 0
        XCTAssertTrue(waitFor {
            let current = (table.frame, line.identifier, line.frame)
            if let previous, previous == current, !current.2.isEmpty {
                stable += 1
            } else {
                stable = 0
            }
            previous = current
            return stable >= 2
        }, "The diff table and its first code row must settle before sampling")
    }

    private func firstVisibleLineIndex(in table: XCUIElement) throws -> Int {
        let top = app.buttons["file-header-0"].frame.maxY
        let bottom = table.frame.maxY
        let lines = table.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'diff-line-'"))
        let first = lines.allElementsBoundByIndex.first { line in
            let frame = line.frame
            return frame.maxY > top && frame.minY < bottom
        }
        let id = try XCTUnwrap(first, "A code line is visible below the pinned header").identifier
        // A cell can also have a suffix, such as diff-line-40-rest.
        let index = id.dropFirst("diff-line-".count).prefix(while: \.isNumber)
        return try XCTUnwrap(Int(index), "Expected a line index in \(id)")
    }

    private func barChange(
        afterScrolling table: XCUIElement, from image: CGImage, band: CGRect
    ) throws -> (change: Double, first: Int, next: Int) {
        let first = try firstVisibleLineIndex(in: table)
        let start = table.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        let end = start.withOffset(CGVector(dx: 0, dy: -42))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        waitForTableToSettle(table)
        waitForBars(shown: false, "the bars stay hidden while scrolling down")
        let nextLine = try firstVisibleLineIndex(in: table)
        // The fixture repeats every five lines. A whole repeat can look identical through the bar.
        let linesPerMember = 5
        XCTAssertNotEqual((nextLine - first) % linesPerMember, 0, "The drag must reveal a different part of the fixture")
        let shot = XCUIScreen.main.screenshot()
        let next = try screenImage(shot)
        let before = try barPixels(in: image, band: band)
        let after = try barPixels(in: next, band: band)
        // Average the absolute change in each color channel over every pixel, skipping alpha.
        var total = 0
        for offset in stride(from: 0, to: before.count, by: 4) {
            for channel in offset ..< offset + 3 {
                total += abs(Int(before[channel]) - Int(after[channel]))
            }
        }
        return (Double(total) / Double(before.count / 4 * 3), first, nextLine)
    }

    private func barPixels(in image: CGImage, band: CGRect) throws -> [UInt8] {
        let strip = try XCTUnwrap(image.cropping(to: band.integral))
        var pixels = [UInt8](repeating: 0, count: strip.width * strip.height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: strip.width, height: strip.height, bitsPerComponent: 8,
                bytesPerRow: strip.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(strip, in: CGRect(x: 0, y: 0, width: strip.width, height: strip.height))
        }
        return pixels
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

    func testIssue212LineComposerSettlesWithBarsHidden() {
        openLongDiff(.light)
        hideBars()
        let table = app.tables.firstMatch
        waitForTableToSettle(table)
        let line = table.cells["diff-line-40"]
        XCTAssertTrue(line.isHittable)
        let field = app.descendants(matching: .any)["inline-composer-field"].firstMatch
        let start = ProcessInfo.processInfo.systemUptime
        line.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        type("One suggestion.", into: field)
        XCTAssertEqual(field.value as? String, "One suggestion.")
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertLessThan(elapsed, 30, "The table and keyboard must settle after opening a line comment")
        recordScreenshot("issue-212-hidden-bars-composer")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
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
        let review = app.buttons["pr-review-changes"].firstMatch
        XCTAssertTrue(waitFor { review.isHittable }, "back on the PR, not the list")
    }

    private func openLongDiff(_ appearance: XCUIDevice.Appearance, arguments: [String] = []) {
        app.launch(["-PRHubPaired", "-PRHubLongDiff"] + arguments, appearance: appearance)
        let row = app.staticTexts["Give the deploy team access to staging"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        // Files changed: the diff with its panel waiting, the code all there is.
        let diff = app.buttons["pr-files-changed"].firstMatch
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
