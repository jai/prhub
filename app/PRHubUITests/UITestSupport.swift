import XCTest

/// A PRHub UI test. Each fixture launch starts on empty storage of its own.
///
/// Uses synchronous `setUpWithError()` / `tearDownWithError()` (not `async`) so `continueAfterFailure = false` unwinds
/// via `NSException` instead of triggering `XCTest`'s `exit(75)` process-interruption path, which otherwise causes
/// `xcodebuild` to treat a failed assertion as an unexpected crash and skip `-retry-tests-on-failure` retries.
@MainActor
class PRHubUITestCase: XCTestCase {
    let app = XCUIApplication()

    private var originalAppearance: XCUIDevice.Appearance?
    private var originalOrientation: UIDeviceOrientation?

    /// Synchronous subclass hooks executed on the main actor inside `setUpWithError()` / `tearDownWithError()`.
    func setUpUI() {}
    func tearDownUI() {}

    override nonisolated func setUpWithError() throws {
        try super.setUpWithError()
        nonisolated(unsafe) let testCase = self
        MainActor.assumeIsolated {
            testCase.continueAfterFailure = false
            testCase.originalAppearance = XCUIDevice.shared.appearance
            testCase.originalOrientation = XCUIDevice.shared.orientation
            testCase.setUpUI()
        }
    }

    override nonisolated func tearDownWithError() throws {
        nonisolated(unsafe) let testCase = self
        MainActor.assumeIsolated {
            testCase.tearDownUI()
            if let originalAppearance = testCase.originalAppearance {
                XCUIDevice.shared.appearance = originalAppearance
            }
            if let originalOrientation = testCase.originalOrientation {
                XCUIDevice.shared.orientation = originalOrientation
            }
            testCase.app.terminate()
        }
        try super.tearDownWithError()
    }

    /// Polls `condition` every 0.1 seconds until it holds or `timeout` passes.
    func waitFor(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while !condition() {
            guard Date.now < deadline else {
                return false
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
        }
        return true
    }

    /// Types `text` into `field`, tapping it again while it has no keyboard focus: on CI's Simulator a first tap
    /// sometimes left the keyboard elsewhere and `typeText` failed ("Neither element nor any descendant has keyboard
    /// focus").
    func type(_ text: String, into field: XCUIElement) {
        let focused = { (field.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        for _ in 0 ..< 3 {
            guard !focused() else { break }
            field.tap()
            _ = waitFor(timeout: 3, focused)
        }
        XCTAssertTrue(focused(), "the field has the keyboard")
        field.typeText(text)
    }

    /// The `prhub-pr://open` link another app uses to hand `target` (a PR's GitHub URL) to PRHub.
    func handoff(_ target: String) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "prhub-pr"
        parts.host = "open"
        parts.queryItems = [URLQueryItem(name: "url", value: target)]
        return try XCTUnwrap(parts.url)
    }

    /// A picture of the screen, kept in the test's result bundle.
    func recordScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// The app's places: its tabs, found by their accessibility identifiers (PRHubRootView). A phone shows them in the tab
/// bar at the bottom; an iPad's regular width shows them at the top, outside any tab bar. Tests reach a place with
/// `go(to:)` and never through `tabBars`.
enum PRHubPlace: String {
    case prs = "prhub-tab-prs"
    case search = "prhub-tab-search"
    case feedback = "prhub-tab-feedback"
    case settings = "prhub-tab-settings"
}

@MainActor
extension XCUIApplication {
    /// The place's tab item, on either idiom.
    func tab(_ place: PRHubPlace) -> XCUIElement {
        descendants(matching: .any).matching(identifier: place.rawValue).firstMatch
    }

    /// Goes to `place` by its tab.
    func go(to place: PRHubPlace) {
        let item = tab(place)
        // A first launch on CI's Simulator took longer than 5 seconds to show its tabs.
        XCTAssertTrue(item.waitForExistence(timeout: 15), "the \(place) tab")
        item.tap()
    }

    /// Back, by the navigation bar's back button; its first button where a bar has no `BackButton`.
    func back() {
        let button = navigationBars.buttons["BackButton"]
        if button.waitForExistence(timeout: 2) {
            button.tap()
        } else {
            navigationBars.buttons.element(boundBy: 0).tap()
        }
    }
}

@MainActor
extension XCUIApplication {
    /// Closes the diff's panel where it is over the code (a compact width), by a tap on the dim beside it. A column
    /// beside the code (a regular width) stays.
    func closePanelOverDiff() {
        guard windows.firstMatch.horizontalSizeClass != .regular,
              buttons["key-lines-context-100"].waitForExistence(timeout: 3)
        else {
            return
        }
        coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        let panel = buttons["key-lines-context-100"]
        for _ in 0 ..< 20 {
            guard panel.exists else { break }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
        }
    }
}

@MainActor
extension XCUIApplication {
    /// Launches PRHub in `appearance`. The app is told too (`-PRHubAppearance`): on CI's Simulator
    /// `XCUIDevice.shared.appearance` left the whole Simulator light.
    func launch(_ arguments: [String], appearance: XCUIDevice.Appearance) {
        terminate()
        XCUIDevice.shared.appearance = appearance
        launchArguments = arguments + ["-PRHubAppearance", appearance == .dark ? "dark" : "light"]
        launch()
    }
}

@MainActor
extension XCUIApplication {
    /// Scrolls Settings until `element` can be tapped, then waits for the page to stop: a tap on a page still moving
    /// only stops it.
    func scrollSettings(to element: XCUIElement, up: Bool = true) -> Bool {
        let page = scrollViews["prhub-settings"]
        for _ in 0 ..< 10 {
            guard !holdsOnceStill(element, { isClearOfBars(element) }) else { break }
            if up {
                page.swipeUp(velocity: .slow)
            } else {
                page.swipeDown(velocity: .slow)
            }
        }
        waitForStill(element)
        return isClearOfBars(element)
    }

    /// Scrolls the page whichever way `element` lies until it is out from under the bars, then waits for it to stop.
    /// Down the page while it is not drawn yet or sits below the bars; back up while it is above them. A PR's page puts
    /// its summary over Review changes (2026-11-14): in the largest text the button is several screens down, and the
    /// lazy page has not made it yet.
    func reveal(_ element: XCUIElement) -> Bool {
        // The review alerts offer comes up over the PRs when the app decides, and takes the tap meant for the page
        // (an iPad on CI, 2026-11-14): Not now, as someone reading would.
        let notNow = alerts.buttons["Not now"]
        if notNow.exists {
            notNow.tap()
        }
        for _ in 0 ..< 15 {
            if holdsOnceStill(element, { isTappable(element) }) {
                return true
            }
            if notNow.exists {
                notNow.tap()
            }
            let top = bars.top
            if element.exists, case let place = element.frame, place.maxY > 0, place.midY < top {
                swipeDown(velocity: .slow)
            } else {
                swipeUp(velocity: .slow)
            }
        }
        waitForStill(element)
        return isTappable(element)
    }

    /// Whether `condition` holds, and still holds once `element` has stopped moving: a scroll loop stops on that, not on
    /// a first look that the rest of the scroll can undo.
    func holdsOnceStill(_ element: XCUIElement, _ condition: () -> Bool) -> Bool {
        guard condition() else {
            return false
        }
        waitForStill(element)
        return condition()
    }

    func waitForStill(_ element: XCUIElement) {
        var frame = element.frame
        for _ in 0 ..< 10 {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.2))
            let current = element.frame
            if current == frame {
                break
            }
            frame = current
        }
    }

    /// Its middle, where a tap lands, on screen and out from under the bars: a row taller than a swipe's step (Files
    /// changed in the largest text) is never whole between them, and `reveal` went back and forth past it.
    private func isTappable(_ element: XCUIElement) -> Bool {
        guard element.exists, element.isHittable else {
            return false
        }
        let bars = bars, place = element.frame
        return place.midY > bars.top && place.midY < bars.bottom
    }

    /// On screen and out from under the nav bar and the tab bar, which take a tap meant for what scrolls under them.
    func isClearOfBars(_ element: XCUIElement) -> Bool {
        guard element.exists, element.isHittable else {
            return false
        }
        let bars = bars, place = element.frame
        return place.minY >= bars.top && place.maxY <= bars.bottom
    }

    /// The band between the nav bar's foot and the tab bar's top, each bar looked up once. A regular width shows its
    /// tabs at the top, outside any tab bar (`PRHubPlace`), so it has no tab bar to look for: looking for one that is
    /// not there reads the whole screen, and in the largest text over a long diff each look took up to a minute until
    /// XCTest gave up (CI's iPad, 2026-11-17).
    private var bars: (top: CGFloat, bottom: CGFloat) {
        let navigationBar = navigationBars.firstMatch
        let top = navigationBar.exists ? navigationBar.frame.maxY : 0
        guard windows.firstMatch.horizontalSizeClass != .regular else {
            return (top, frame.maxY)
        }
        let tabBar = tabBars.firstMatch
        return (top, tabBar.exists ? tabBar.frame.minY : frame.maxY)
    }
}

@MainActor
extension XCUIApplication {
    /// An iPad's regular width: the list beside the PR.
    var isWide: Bool {
        windows.firstMatch.horizontalSizeClass == .regular
    }

    /// A sample PR's row on For review, scrolled to and opened: at the largest text size a row is taller than half the
    /// screen.
    func openPR(_ title: String) {
        let row = staticTexts[title].firstMatch
        // Up to 30 s: right after a launch GitHub's Macs took over 10 s to show the tabs (release run 44207540993).
        XCTAssertTrue(tab(.settings).waitForExistence(timeout: 30))
        // On a wide screen, in the list's own column: the PR's page is beside it.
        let wide = isWide
        let list = coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.7))
        for _ in 0 ..< 25 {
            if holdsOnceStill(row, { row.exists && (wide || row.isHittable) }) {
                row.tap()
                return
            }
            if wide {
                list.press(forDuration: 0.05, thenDragTo: list.withOffset(CGVector(dx: 0, dy: -300)), withVelocity: .slow,
                           thenHoldForDuration: 0.1)
            } else {
                swipeUp(velocity: .slow)
            }
        }
        XCTAssertTrue(row.exists, title)
        row.tap()
    }
}
