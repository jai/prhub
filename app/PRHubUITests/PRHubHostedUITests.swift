import XCTest

/// Sign in with GitHub against the fake hosted Worker (`PRHubFixtureLaunch`): sign-in to the list, the Anthropic key and
/// Delete Account, and a new install read again on the way back from GitHub. The connection's logic is
/// `HostedConnectionTests`'.
@MainActor
final class PRHubHostedUITests: PRHubUITestCase {
    override func setUpUI() {
        XCUIDevice.shared.appearance = .light
    }

    func testIssue213ReviewDiagnosticsAreOffUntilEnabled() {
        app.launch(["-PRHubHosted", "-PRHubSettings"], appearance: .light)
        let toggle = app.switches["prhub-share-review-diagnostics"]
        XCTAssertTrue(app.scrollSettings(to: toggle))
        XCTAssertEqual(toggle.value as? String, "0")
        recordScreenshot("issue-213-review-diagnostics")
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "0")
    }

    func testSignInSetAKeyThenDeleteTheAccount() {
        app.launchArguments = ["-PRHubFirstRun"]
        app.launch()
        XCTAssertFalse(app.buttons["onboardingOwnWorker"].exists, "self-hosted Workers are off in this build")
        let signIn = app.buttons["onboardingSignIn"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 10))
        signIn.tap()
        XCTAssertTrue(app.staticTexts["Show a retry button when checkout fails"].waitForExistence(timeout: 10))

        app.go(to: .settings)
        let login = app.descendants(matching: .any)["prhub-account-login"]
        XCTAssertTrue(login.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["github-installation-octocat"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["github-installation-acme"].exists)
        let addAccount = app.descendants(matching: .any)["github-access-add-account"]
        XCTAssertTrue(addAccount.exists)
        XCTAssertEqual(addAccount.label, "Manage or install on more orgs")
        XCTAssertTrue(app.buttons["github-access-refresh"].exists)

        let field = app.secureTextFields["prhub-anthropic-key-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        type("key-0123456789abcdefghij", into: field)
        app.buttons["prhub-anthropic-key-save"].tap()
        let keySet = app.descendants(matching: .any)["prhub-anthropic-key-set"]
        XCTAssertTrue(keySet.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["key-0123456789abcdefghij"].exists, "the key is never shown back")
        app.buttons["prhub-anthropic-key-remove"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))

        let delete = app.buttons["prhub-delete-account"]
        XCTAssertTrue(app.scrollSettings(to: delete))
        delete.tap()
        let confirm = app.buttons["prhub-delete-account-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(signIn.waitForExistence(timeout: 10), "back on onboarding, with nothing kept")
    }

    func testIssue168SettingsAndAskShowWhyManagedAgentsIsUnavailable() throws {
        app.launch(["-PRHubHosted", "-PRHubSettings", "-PRHubAskSetupDenied"], appearance: .light)
        let field = app.secureTextFields["prhub-anthropic-key-field"]
        XCTAssertTrue(app.scrollSettings(to: field))
        type("key-0123456789abcdefghij", into: field)
        app.buttons["prhub-anthropic-key-save"].tap()

        let settingsProblem = app.descendants(matching: .any)["prhub-ask-setup-problem"].firstMatch
        XCTAssertTrue(settingsProblem.waitForExistence(timeout: 10))
        XCTAssertTrue(app.scrollSettings(to: settingsProblem))
        XCTAssertTrue(settingsProblem.label.contains("Claude Managed Agents"))
        XCTAssertEqual(app.buttons["prhub-anthropic-key-save"].label, "Replace key")
        recordScreenshot("issue-168-settings-ask-setup")

        try XCUIDevice.shared.system.open(handoff("https://github.com/acme/web/pull/412"))
        let ask = app.buttons["pr-ask"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 10))
        let generate = app.buttons["pr-review-generate"]
        XCTAssertTrue(app.reveal(generate))
        XCTAssertTrue(app.staticTexts["pr-review-status"].label.contains("Anthropic credits"))
        recordScreenshot("issue-168-key-lines-on-demand")
        generate.tap()
        let summary = app.descendants(matching: .any)["key-lines-summary-risk"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))

        ask.tap()
        let askProblem = app.staticTexts["pr-ask-setup-problem"]
        XCTAssertTrue(askProblem.waitForExistence(timeout: 5))
        XCTAssertTrue(askProblem.label.contains("Ask your Anthropic admin"))
        recordScreenshot("issue-168-ask-setup")
    }

    func testANewInstallShowsWhenTheAppComesBackFromGitHub() {
        app.launchArguments = ["-PRHubHosted", "-PRHubSettings", "-PRHubInstallations", "onReturn"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["github-installation-octocat"].waitForExistence(timeout: 10))
        let acme = app.descendants(matching: .any)["github-installation-acme"]
        XCTAssertFalse(acme.exists)
        let add = app.descendants(matching: .any)["github-access-add-account"]
        XCTAssertTrue(app.scrollSettings(to: add))
        add.tap()
        // GitHub's install page opens in Safari, which can take half a minute to start on a CI Simulator; Home leaves
        // the app at once on an iPhone and an iPad alike. The person installs on acme there and comes back.
        XCUIDevice.shared.press(.home)
        let left = expectation(for: NSPredicate { _, _ in self.app.state != .runningForeground }, evaluatedWith: nil)
        wait(for: [left], timeout: 30)
        app.activate()
        XCTAssertTrue(acme.waitForExistence(timeout: 10), "the config is read again on the way back")
    }

    func testSettingsAutoDetectsInstalledOrgsAndShowsInstallCTAOnlyWhenNoneFound() {
        app.launchArguments = ["-PRHubHosted", "-PRHubSettings", "-PRHubInstallations", "onRefresh"]
        app.launch()
        let acme = app.descendants(matching: .any)["github-installation-acme"]
        XCTAssertTrue(acme.waitForExistence(timeout: 10), "Settings scans for already-installed orgs when unread")
        XCTAssertTrue(acme.label.contains("Connected"))
        let manage = app.descendants(matching: .any)["github-access-add-account"]
        XCTAssertEqual(manage.label, "Manage or install on more orgs")
        XCTAssertTrue(app.buttons["github-access-refresh"].exists)
        app.terminate()

        app.launchArguments = ["-PRHubHosted", "-PRHubSettings", "-PRHubInstallations", "none"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["github-access-none"].waitForExistence(timeout: 10))
        let install = app.descendants(matching: .any)["github-access-add-account"]
        XCTAssertEqual(install.label, "Install PRHub App on your orgs")
    }
}
