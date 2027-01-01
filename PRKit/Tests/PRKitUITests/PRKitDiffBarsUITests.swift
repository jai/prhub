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
        // The fixture is all additions. Compare the bottom edge with the same column of unobstructed code.
        let image = try screenImage(shot)
        let scale = CGFloat(image.width) / screen.width
        // The iPad can have a navigator column beside the diff.
        let width = 0.2 * header.frame.width
        let left = header.frame.midX - screen.minX
        let edgeInset: CGFloat = 10
        let bandHeight: CGFloat = 6
        let openCodeY = screen.height / 2
        let headerTop = header.frame.minY - screen.minY
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        // Just above the header's top edge, below the Dynamic Island and the clock, and just inside it, above its path.
        let fill = HeaderFill(
            status: CGRect(x: left, y: headerTop - 6, width: width, height: 4).applying(transform),
            header: CGRect(x: left, y: headerTop + 2, width: width, height: 4).applying(transform)
        )
        // From the screen's top edge to just inside the header, across its path, above the path's text.
        let seam = Seam(
            scan: CGRect(x: header.frame.minX - screen.minX + 4, y: 0, width: header.frame.width - 8, height: headerTop + 6)
                .applying(transform),
            bandWidth: Int(8 * scale), rowsPerPoint: max(1, Int(scale.rounded()))
        )
        let middle = CGRect(x: left, y: openCodeY, width: width, height: bandHeight)
        let bottom = CGRect(x: left, y: screen.height - edgeInset, width: width, height: bandHeight)
        let mismatch = try fill.mismatch(in: image)
        let edge = try seam.measure(in: image)
        let reference = try greenTint(in: image, band: middle.applying(transform))
        let below = try greenTint(in: image, band: bottom.applying(transform))
        let viewport = table.frame
        let (later, first, next) = try HeaderFill.image(afterScrolling: table, test: self)
        let scrolled = try fill.mismatch(in: later)
        let laterEdge = try seam.measure(in: later)
        let attachment = XCTAttachment(screenshot: shot)
        let mode = appearance == .dark ? "dark" : "light"
        let top = String(format: "%.1f", headerTop)
        let steps = String(format: "%.2f-%.2f", edge.step, laterEdge.step)
        attachment.name = "issue-212-\(mode)-header-\(top)-fill-\(mismatch)-\(scrolled)-seam-\(steps)-bands-\(edge.bands)"
            + "-code-\(reference)-bottom-\(below)-lines-\(first)-\(next)"
        attachment.lifetime = .keepAlways
        add(attachment)
        continueAfterFailure = true
        XCTAssertEqual(viewport.minY, originalTop, accuracy: 1, "The bars leave without moving the table")
        XCTAssertEqual(viewport.minY, screen.minY, accuracy: 1)
        XCTAssertEqual(viewport.maxY, screen.maxY, accuracy: 1)
        XCTAssertGreaterThan(reference, 0, "The code has the tint of added lines")
        XCTAssertGreaterThanOrEqual(Double(below), 0.3 * Double(reference), "The additions reach the home indicator")
        assertHeaderReachesTop(
            appearance, headerTop: headerTop, seam: (edge, laterEdge), fill: (mismatch, scrolled)
        )
    }

    private func assertHeaderReachesTop(
        _ appearance: XCUIDevice.Appearance, headerTop: CGFloat, seam: (Seam.Result, Seam.Result), fill: (Int, Int)
    ) {
        let (edge, laterEdge) = seam
        let (mismatch, scrolled) = fill
        // No edge where the status bar ends, on a 0...255 channel scale. The bar's material over the code made a step of
        // 3.6 to 7.0 at the header's top edge. Two system layers stay over the header's own fill, which reaches the top:
        // the scroll edge effect's material dithers by 1 or 2 from one pixel row to the next (one-point means cancel
        // it), and the status bar's backdrop ends at the status bar's bottom, 32 points on an iPad and 62 on an iPhone,
        // a step of up to about 2.4 in dark mode that changes with the code under it. In dark mode the edge effect also
        // darkens the top of the screen, a smooth gradient.
        let seamLimit = 3.0
        XCTAssertGreaterThanOrEqual(edge.bands, 2, "Some of the header's width is clear of the status bar's glyphs")
        XCTAssertLessThanOrEqual(edge.step, seamLimit, "The pinned header's fill reaches the top of the screen")
        XCTAssertLessThanOrEqual(laterEdge.step, seamLimit, "The header's fill stays put while the code moves under it")
        // Largest difference of one averaged color channel, 0...255: the bar's material was 3 to 7. Dark mode's is looser,
        // for the system's darkening behind the clock.
        let fillLimit = appearance == .light ? 1 : 4
        XCTAssertLessThanOrEqual(mismatch, fillLimit, "The status bar has the header's fill")
        XCTAssertLessThanOrEqual(scrolled, fillLimit, "The status bar keeps the header's fill while the code moves")
        assertBelowTheClock(headerTop)
    }

    /// Nothing but the clock above the header, and the header's content below it: the safe area's top is the status bar,
    /// 24 to 32 points on an iPad and 44 to 62 on an iPhone. The right-handed iPad kept 54 more, empty.
    private func assertBelowTheClock(_ headerTop: CGFloat, _ message: String = "") {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCTAssertLessThanOrEqual(headerTop, isPad ? 40 : 64, "The pinned header starts right below the status bar. \(message)")
        XCTAssertGreaterThanOrEqual(headerTop, isPad ? 20 : 44, "The header's content stays below the clock. \(message)")
    }

    func testIssue212HeaderStaysBelowTheClockThroughATurn() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "The iPhone's status bar leaves in landscape")
        openLongDiff(.light)
        hideBars()
        let header = app.buttons["file-header-0"]
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        device.orientation = .landscapeLeft
        XCTAssertTrue(waitFor { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height })
        XCTAssertTrue(waitFor { header.isHittable }, "The header is there in landscape")
        device.orientation = .portrait
        XCTAssertTrue(waitFor { app.windows.firstMatch.frame.width < app.windows.firstMatch.frame.height })
        // A turn can bring the bars back when the layout settles; hidden again, the header must take the new inset.
        waitForTableToSettle(app.tables.firstMatch)
        if app.tab(.settings).isHittable {
            hideBars()
        }
        waitForBars(shown: false, "The bars are hidden again after the turn")
        assertBelowTheClock(header.frame.minY - app.windows.firstMatch.frame.minY, "After a turn with the bars hidden")
    }

    /// The status bar's band against the pinned header's own fill, in screenshot pixels.
    private struct HeaderFill {
        let status: CGRect
        let header: CGRect

        func mismatch(in image: CGImage) throws -> Int {
            let above = try averageColor(in: image, band: status)
            let inside = try averageColor(in: image, band: header)
            return zip(above, inside).map { abs(Int($0) - Int($1)) }.max() ?? .max
        }

        /// The screen after a short drag that brings a different part of the fixture under the header.
        @MainActor
        static func image(
            afterScrolling table: XCUIElement, test: PRKitDiffBarsUITests
        ) throws -> (image: CGImage, first: Int, next: Int) {
            let first = try test.firstVisibleLineIndex(in: table)
            let start = table.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let end = start.withOffset(CGVector(dx: 0, dy: -42))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            test.waitForTableToSettle(table)
            test.waitForBars(shown: false, "the bars stay hidden while scrolling down")
            let nextLine = try test.firstVisibleLineIndex(in: table)
            // The fixture repeats every five lines. A whole repeat can look identical through the bar.
            let linesPerMember = 5
            XCTAssertNotEqual((nextLine - first) % linesPerMember, 0, "The drag must reveal a different part of the fixture")
            return try (test.screenImage(XCUIScreen.main.screenshot()), first, nextLine)
        }

        private func averageColor(in image: CGImage, band: CGRect) throws -> [UInt8] {
            let strip = try XCTUnwrap(image.cropping(to: band.integral))
            var pixel = [UInt8](repeating: 0, count: 4)
            try pixel.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(
                    data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.interpolationQuality = .high
                context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return Array(pixel.prefix(3))
        }
    }

    /// The seam between the status bar and the pinned header: the largest step down the screen between the mean of one
    /// point of pixel rows and the next point's, averaged over bands a few points wide. A band that crosses a status-bar
    /// glyph or the Dynamic Island (a step over 20 between two pixels, in a row where most bands have none) is left out.
    private struct Seam {
        typealias Result = (step: Double, bands: Int)

        let scan: CGRect
        let bandWidth: Int
        /// Pixel rows to a point.
        let rowsPerPoint: Int

        func measure(in image: CGImage) throws -> Result {
            let strip = try XCTUnwrap(image.cropping(to: scan.integral))
            let width = strip.width
            let height = strip.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            try pixels.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            let bands = stride(from: 0, through: width - bandWidth, by: bandWidth).map { start in
                band(pixels, width: width, height: height, columns: start ..< start + bandWidth)
            }
            // A jump in most bands at the same row is an edge across the whole width: a seam, not a glyph.
            var jumps: [Int: Int] = [:]
            for band in bands {
                for row in band.jumps {
                    jumps[row, default: 0] += 1
                }
            }
            let seamRows = Set(jumps.filter { 2 * $0.value > bands.count }.keys)
            let clear = bands.filter { $0.jumps.isSubset(of: seamRows) }
            return (clear.map { largestStep($0.rows) }.max() ?? 0, clear.count)
        }

        /// Each row's mean color across the band, and the rows where one pixel jumps by more than 20 from the row above.
        private func band(
            _ pixels: [UInt8], width: Int, height: Int, columns: Range<Int>
        ) -> (rows: [[Double]], jumps: Set<Int>) {
            var rows: [[Double]] = []
            var jumps: Set<Int> = []
            for row in 0 ..< height {
                var sums = [0, 0, 0]
                for column in columns {
                    for channel in 0 ..< 3 {
                        let value = Int(pixels[(row * width + column) * 4 + channel])
                        sums[channel] += value
                        if row > 0, abs(value - Int(pixels[((row - 1) * width + column) * 4 + channel])) > 20 {
                            jumps.insert(row)
                        }
                    }
                }
                rows.append(sums.map { Double($0) / Double(columns.count) })
            }
            return (rows, jumps)
        }

        private func largestStep(_ rows: [[Double]]) -> Double {
            let span = rowsPerPoint
            var largest = 0.0
            for boundary in stride(from: span, through: rows.count - span, by: 1) {
                for channel in 0 ..< 3 {
                    let above = rows[(boundary - span) ..< boundary].reduce(0) { $0 + $1[channel] }
                    let below = rows[boundary ..< (boundary + span)].reduce(0) { $0 + $1[channel] }
                    largest = max(largest, abs(above - below) / Double(span))
                }
            }
            return largest
        }
    }

    func screenImage(_ shot: XCUIScreenshot) throws -> CGImage {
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

    func waitForTableToSettle(_ table: XCUIElement) {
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

    func firstVisibleLineIndex(in table: XCUIElement) throws -> Int {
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
    func waitForBars(shown: Bool, _ message: String) {
        let settings = app.tab(.settings)
        XCTAssertTrue(waitFor { (settings.exists && settings.isHittable) == shown }, message)
    }
}
