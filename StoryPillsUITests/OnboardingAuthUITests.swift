import XCTest

/// System (GUI) tests: launch the real app in the simulator and drive it like a user.
/// They cover onboarding and the account screens, up to the point where the app would
/// contact Supabase, so they need no account and send nothing to the server.
final class OnboardingAuthUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    /// `-story-pills-onboarding <value>` overrides UserDefaults for this launch only.
    private func launch(onboardingDone: Bool) {
        app.launchArguments = ["-story-pills-onboarding", onboardingDone ? "complete" : "new"]
        app.launch()
    }

    private func screenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func text(_ label: String) -> XCUIElement { app.staticTexts[label] }

    @discardableResult
    private func waitFor(_ element: XCUIElement, _ seconds: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: seconds), "missing: \(element)", file: file, line: line)
        return element
    }

    // MARK: Onboarding

    func test_UI01_onboardingWalksThroughThreeStepsToSignUp() {
        launch(onboardingDone: false)
        waitFor(text("Your story. Your rules."))
        XCTAssertFalse(app.buttons["Back"].isEnabled, "no Back on the first step")
        screenshot("UI01-1 onboarding step 1")

        app.buttons["Get Started"].tap()
        waitFor(text("One pill. A new possibility."))
        screenshot("UI01-2 onboarding step 2")

        app.buttons["Next"].tap()
        waitFor(text("No two stories unfold the same."))
        screenshot("UI01-3 onboarding step 3")

        app.buttons["Create My Account"].tap()
        waitFor(text("Create your account"))
        screenshot("UI01-4 sign up")
    }

    func test_UI02_backReturnsToThePreviousStep() {
        launch(onboardingDone: false)
        app.buttons["Get Started"].tap()
        waitFor(text("One pill. A new possibility."))
        app.buttons["Back"].tap()
        waitFor(text("Your story. Your rules."))
    }

    func test_UI03_skipGoesStraightToLogIn() {
        launch(onboardingDone: false)
        waitFor(app.buttons["Skip"]).tap()
        waitFor(text("Return to your stories"))
        XCTAssertTrue(app.buttons["Log In"].exists)
    }

    func test_UI04_returningVisitorStartsAtTheAccountScreen() {
        launch(onboardingDone: true)
        waitFor(text("Create your account"))
        XCTAssertFalse(text("Your story. Your rules.").exists)
    }

    // MARK: Sign up / log in validation (US-01)

    func test_UI05_emptySignUpShowsAllThreeErrors() {
        launch(onboardingDone: true)
        waitFor(app.buttons["Create Account"]).tap()
        waitFor(text("Enter your name."))
        XCTAssertTrue(text("Enter a valid email address.").exists)
        XCTAssertTrue(text("Use at least 8 characters.").exists)
        screenshot("UI05 sign-up validation")
    }

    func test_UI06_badEmailAndShortPasswordAreRejected() {
        launch(onboardingDone: true)
        let name = waitFor(app.textFields["Alex Morgan"])
        name.tap(); name.typeText("Maya")
        let email = app.textFields["you@example.com"]
        email.tap(); email.typeText("maya@nowhere")
        let password = app.secureTextFields["At least 8 characters"]
        password.tap(); password.typeText("short")
        app.buttons["Create Account"].tap()

        waitFor(text("Enter a valid email address."))
        XCTAssertTrue(text("Use at least 8 characters.").exists)
        XCTAssertFalse(text("Enter your name.").exists, "a valid name has no error")
    }

    /// Runs on Log In: on Sign Up the field uses `.newPassword`, and iOS AutoFill's strong-password
    /// handling swallows keystrokes sent by UI automation in the simulator (see F-08).
    func test_UI07_showAndHidePassword() {
        launch(onboardingDone: true)
        waitFor(app.buttons["Log In"]).tap()
        let secure = waitFor(app.secureTextFields["At least 8 characters"])
        secure.tap(); secure.typeText("hunter22")
        app.buttons["Show"].tap()
        let plain = waitFor(app.textFields["At least 8 characters"])
        XCTAssertEqual(plain.value as? String, "hunter22")
        app.buttons["Hide"].tap()
        waitFor(app.secureTextFields["At least 8 characters"])
    }

    func test_UI08_switchBetweenSignUpLogInAndReset() {
        launch(onboardingDone: true)
        waitFor(text("Create your account"))

        app.buttons["Log In"].tap()
        waitFor(text("Return to your stories"))
        XCTAssertFalse(app.textFields["Alex Morgan"].exists, "log in has no name field")

        app.buttons["Forgot Password?"].tap()
        waitFor(text("Reset your password"))
        XCTAssertFalse(app.secureTextFields["At least 8 characters"].exists, "reset asks only for the email")
        screenshot("UI08 reset password")

        app.buttons["Send Reset Link"].tap()
        waitFor(text("Enter a valid email address."))

        app.buttons["Return to Log In"].tap()
        waitFor(text("Return to your stories"))
        XCTAssertFalse(text("Enter a valid email address.").exists, "errors clear when switching")

        app.buttons["Sign Up"].tap()
        waitFor(text("Create your account"))
    }

    func test_UI09_backFromAccountScreenReturnsToOnboarding() {
        launch(onboardingDone: true)
        waitFor(app.buttons["Go back"]).tap()
        waitFor(text("No two stories unfold the same."))
    }

    /// FINDING F-05: the email is checked before spaces are trimmed, so an address that
    /// autofill ends with a space is rejected.
    func test_UI10_FINDING_trailingSpaceInEmailIsRejected() {
        launch(onboardingDone: true)
        app.buttons["Log In"].tap()
        let email = waitFor(app.textFields["you@example.com"])
        email.tap(); email.typeText("maya@example.com ")
        let password = app.secureTextFields["At least 8 characters"]
        password.tap(); password.typeText("longenough")
        // Validation fails locally, so this never reaches the server.
        app.buttons["Log In"].firstMatch.tap()
        waitFor(text("Enter a valid email address."))
    }

    func test_UI11_securityNoteIsVisible() {
        launch(onboardingDone: true)
        waitFor(text("Your account is secured by Supabase. Your password is never stored on this device."))
    }

    // MARK: Non-functional: launch time (target: app opens in under 3 s)

    func test_UI12_launchPerformance() {
        app.launchArguments = ["-story-pills-onboarding", "complete"]
        measure(metrics: [XCTApplicationLaunchMetric()], options: {
            let o = XCTMeasureOptions(); o.iterationCount = 3; return o
        }()) {
            app.launch()
        }
    }
}
