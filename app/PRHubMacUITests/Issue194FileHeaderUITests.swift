import XCTest

@MainActor
final class Issue194FileHeaderUITests: PRHubMacUITestCase {
    func testIssue194LightHeader() throws {
        try checkHeader("light", initial: "dark")
    }

    func testIssue194DarkHeader() throws {
        try checkHeader("dark", initial: "light")
    }

    private func checkHeader(_ appearance: String, initial: String) throws {
        app.launchArguments = [
            "-ApplePersistenceIgnoreState", "YES",
            "-PRHubAppearance", initial,
            "-PRHubPaired",
        ]
        app.launch()
        let card = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "Show a retry button when checkout fails")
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
        // AppKit animates the change. Sample the settled window, including the original header.
        RunLoop.current.run(until: Date.now.addingTimeInterval(1))
        let windowImage = app.windows.firstMatch.screenshot()
        let window = XCTAttachment(screenshot: windowImage)
        window.name = "Issue194-\(appearance)"
        window.lifetime = .keepAlways
        add(window)

        // Verify the toolbar switched independently of the file header.
        let image = try XCTUnwrap(windowImage.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let toolbar = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: image.height / 16)))
        let toolbarPixels = try luminances(toolbar)
        let ground = toolbarPixels[toolbarPixels.count / 2]
        XCTAssertTrue(appearance == "light" ? ground > 0.5 : ground < 0.2, "window did not switch to \(appearance)")

        let screenshot = path.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Issue194-path-\(appearance)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let pathImage = try XCTUnwrap(screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let pixels = try luminances(pathImage)
        // The path occupies a small part of the label. Its median is the background and the
        // darkest or lightest ink comes from the bold filename, away from the colored counts.
        let background = pixels[pixels.count / 2]
        let ink = appearance == "light" ? pixels[0] : pixels[pixels.count - 1]
        let contrast = (max(ink, background) + 0.05) / (min(ink, background) + 0.05)
        let details = "\(appearance) header: background \(background), ink \(ink), contrast \(contrast)"
        print("Issue194 \(details)")
        XCTAssertTrue(appearance == "light" ? background > 0.5 : background < 0.2, details)
        XCTAssertGreaterThanOrEqual(contrast, 4.5, details)
        XCTFail("Keep the verified screenshots in the CI artifact")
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
