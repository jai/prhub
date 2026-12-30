import XCTest

/// A PRHub Mac UI test. Uses synchronous `setUpWithError()` / `tearDownWithError()` (not `async`) so
/// `continueAfterFailure = false` unwinds via `NSException` instead of triggering `XCTest`'s `exit(75)`
/// process-interruption path, which otherwise causes `xcodebuild` to skip `-retry-tests-on-failure` retries.
///
/// `PRHubMacUITests.xctestplan` captures screenshots, not a screen recording. On the hosted Mac (a VM), XCTest's
/// recording copies every frame through the paravirtual GPU, and WindowServer deadlocked in that driver while the
/// Settings window opened: each app then waits on WindowServer until the 2-minute allowance stops the test
/// (release run 48541113652, attempt 1, 2026-12-10).
@MainActor
class PRHubMacUITestCase: XCTestCase {
    let app = PRHubMacApplication()

    override nonisolated func setUpWithError() throws {
        try super.setUpWithError()
        nonisolated(unsafe) let testCase = self
        MainActor.assumeIsolated {
            testCase.continueAfterFailure = false
        }
    }

    override nonisolated func tearDownWithError() throws {
        nonisolated(unsafe) let testCase = self
        MainActor.assumeIsolated {
            testCase.app.terminate()
        }
        try super.tearDownWithError()
    }
}

/// PRHub under test. It refuses to launch with launch arguments that leave a bare token.
///
/// AppKit reads the launch arguments in pairs: each `-name` takes the token after it as its value, even when that
/// token is another `-name`. A token left over is a document to open, and a launch that opens a document opens no
/// PRs window. `["-PRHubPaired", "-PRHubHandedness", "left"]` reads as `-PRHubPaired -PRHubHandedness` plus a
/// document named `left`: the app ran with no window, and the test waited 30 s for a card that could not appear
/// (test-ui-mac run 48851095438 on e179aee, both attempts). Put the `-name value` pairs first and the flags without a
/// value last.
final class PRHubMacApplication: XCUIApplication {
    override func launch() {
        if let token = Self.documentToken(in: launchArguments) {
            XCTFail(
                "launch argument \"\(token)\" opens as a document, so PRHub opens no window: put -name value pairs "
                    + "before flags without a value (\(launchArguments))"
            )
            return
        }
        // The validation branch simulates an unresponsive startup without touching the app.
        if launchArguments.contains("-PRHubIssue205Stall") {
            let startup = XCTestExpectation(description: "fixture startup")
            _ = XCTWaiter().wait(for: [startup], timeout: 180)
        }
        super.launch()
        // The host monitor needs this even if the runner times out before tearDown.
        FileHandle.standardError.write(Data("PRHub UI fixture launched\n".utf8))
    }

    /// The first token AppKit reads as a document to open, pairing each `-name` with the token after it.
    static func documentToken(in arguments: [String]) -> String? {
        var index = arguments.startIndex
        while index < arguments.endIndex {
            guard arguments[index].hasPrefix("-") else {
                return arguments[index]
            }
            index += 2
        }
        return nil
    }
}
