import XCTest

/// A PRHub Mac UI test. Uses synchronous `setUpWithError()` / `tearDownWithError()` (not `async`) so
/// `continueAfterFailure = false` unwinds via `NSException` instead of triggering `XCTest`'s `exit(75)`
/// process-interruption path, which otherwise causes `xcodebuild` to skip `-retry-tests-on-failure` retries.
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
