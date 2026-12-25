import XCTest

@MainActor
final class PRHubMacIssue194FileHeaderUITests: PRHubMacUITestCase {
    func testIssue194LightHeader() throws {
        try checkHeader(.light)
    }

    func testIssue194DarkHeader() throws {
        try checkHeader(.dark)
    }

    private enum Appearance: String {
        case light, dark

        var opposite: Appearance {
            self == .light ? .dark : .light
        }

        func matches(_ ground: Double) -> Bool {
            self == .light ? ground > 0.5 : ground < 0.2
        }
    }

    private func checkHeader(_ appearance: Appearance) throws {
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES",
            "-PRHubAppearance", appearance.opposite.rawValue,
            "-PRHubPaired",
        ]
        app.launch()
        let card = app.buttons.matching(
            NSPredicate(format: "identifier == 'list-pr-row' AND label BEGINSWITH 'Open, acme/web#412, '")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        app.activate()
        card.click()
        let review = app.buttons["pr-review-changes"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 15))
        review.click()
        let path = app.descendants(matching: .any)["file-header-0"].firstMatch
        XCTAssertTrue(path.waitForExistence(timeout: 15))
        app.typeKey("a", modifierFlags: [.command, .shift, .option])
        let window = try XCTAttachment(screenshot: switchedWindow(appearance))
        window.name = "Issue194-\(appearance)"
        window.lifetime = .keepAlways
        add(window)

        let screenshot = path.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Issue194-path-\(appearance)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let pathImage = try XCTUnwrap(screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let pixels = try luminances(pathImage)
        // The median is background. Use the 1st or 99th percentile for the filename's ink
        // so a stray pixel cannot make an unreadable path pass.
        let background = pixels[pixels.count / 2]
        let tail = pixels.count / 100
        let ink = appearance == .light ? pixels[tail] : pixels[pixels.count - 1 - tail]
        let contrast = (max(ink, background) + 0.05) / (min(ink, background) + 0.05)
        let details = "\(appearance) header: background \(background), ink \(ink), contrast \(contrast)"
        print("Issue194 \(details)")
        XCTAssertTrue(appearance.matches(background), details)
        XCTAssertGreaterThanOrEqual(contrast, 4.5, details)
        XCTFail("Keep the verified screenshots in the CI artifact")
    }

    /// Wait for the toolbar independently of the header under test. AppKit animates the change.
    private func switchedWindow(_ appearance: Appearance) throws -> XCUIScreenshot {
        let deadline = Date.now.addingTimeInterval(5)
        let window = app.windows.firstMatch
        var previousGround: Double?
        while true {
            let screenshot = window.screenshot()
            let image = try XCTUnwrap(screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let top = CGRect(x: 0, y: 0, width: image.width, height: image.height / 16)
            let toolbar = try luminances(XCTUnwrap(image.cropping(to: top)))
            let ground = toolbar[toolbar.count / 2]
            // Wait for the transition to settle, not just for a mid-fade sample to cross the threshold.
            if appearance.matches(ground), previousGround == ground {
                return screenshot
            }
            previousGround = ground
            if Date.now >= deadline {
                XCTFail("Toolbar did not switch to \(appearance), luminance \(ground)")
                return screenshot
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
        }
    }

    private func luminances(_ image: CGImage) throws -> [Double] {
        let count = image.width * image.height
        var bytes = [UInt8](repeating: 0, count: count * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return stride(from: 0, to: bytes.count, by: 4).map { index in
            0.2126 * linear(bytes[index]) + 0.7152 * linear(bytes[index + 1]) + 0.0722 * linear(bytes[index + 2])
        }.sorted()
    }

    private func linear(_ byte: UInt8) -> Double {
        let value = Double(byte) / 255
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
}
