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
    let app = XCUIApplication()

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
