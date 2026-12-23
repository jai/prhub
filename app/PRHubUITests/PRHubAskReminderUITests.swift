import XCTest

@MainActor
final class PRHubAskReminderUITests: PRHubUITestCase {
    func testAnAskReminderOpensItsPRFromTheHomeScreen() {
        app.launch(["-PRHubPaired", "-PRHubAskReminderProof"], appearance: .light)
        let row = app.staticTexts["Show a retry button when checkout fails"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let explain = app.buttons["pr-explain"].firstMatch
        XCTAssertTrue(explain.waitForExistence(timeout: 10))
        explain.tap()

        // The proof fixture answers the Ask locally but uses the real notification permission and scheduler.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 5) {
            allow.tap()
        }
        // The reminder starts when the outbox accepts the Ask, regardless of when a chat answer is rendered.
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        app.go(to: .settings)
        XCTAssertTrue(app.scrollViews["prhub-settings"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)

        let banner = springboard.staticTexts["PR review reminder"].firstMatch
        if !banner.waitForExistence(timeout: 30) {
            // A notification banner may have passed; open Notification Center to tap its delivered alert.
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01))
                .press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)))
        }
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "iOS delivered the scheduled local reminder")
        recordScreenshot("ask-reminder-notification")
        banner.tap()
        XCTAssertTrue(app.buttons["pr-review-changes"].waitForExistence(timeout: 15), "tap opened the PR screen")
        XCTAssertTrue(app.navigationBars["acme/web#412"].waitForExistence(timeout: 5), "tap opened the same PR")
        recordScreenshot("ask-reminder-opened-pr")

        app.go(to: .settings)
        let setting = app.descendants(matching: .any).matching(identifier: "prhub-ask-reminder-delay").firstMatch
        XCTAssertTrue(app.scrollSettings(to: setting))
        XCTAssertTrue(setting.label.contains("Ask reminder"), "the delay has a setting name")
        recordScreenshot("ask-reminder-setting")
        setting.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        let off = app.buttons["Off"].firstMatch
        XCTAssertTrue(off.waitForExistence(timeout: 5))
        recordScreenshot("ask-reminder-options")
        off.tap()
        XCTAssertTrue(waitFor { setting.label.contains("Off") })
    }
}
