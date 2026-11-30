import XCTest

@MainActor
final class FactualAssistantUITests: XCTestCase {
    func testEnglishSavedWorkoutsExposeExactRevision() throws {
        let app = launch()
        try openAssistant(app)
        try tap(app.buttons["assistant-example-workouts"], app: app)
        XCTAssertTrue(app.staticTexts["assistant-results"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["assistant-result-range"].label, "2035-02-19 – 2035-02-22")
        try tap(app.buttons["assistant-record-0"], app: app)
        XCTAssertTrue(app.staticTexts["assistant-source-id"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["assistant-source-id"].label, "demo-workout-strength")
        XCTAssertEqual(app.staticTexts["assistant-source-revision"].label, "1")
        XCTAssertEqual(app.staticTexts["assistant-source-day"].label, "2035-02-19")
        capture(app, "P5b01_ExactSavedWorkoutReference")
    }

    func testSpanishEnergyAndHonestEmptyUnavailable() throws {
        let app = launch()
        try openAssistant(app)
        try ask("¿Muestra energía esta semana?", app: app)
        XCTAssertTrue(app.staticTexts["assistant-results"].waitForExistence(timeout: 10))
        try tap(app.buttons["assistant-record-0"], app: app)
        XCTAssertEqual(app.staticTexts["assistant-source-id"].label, "2035-02-19")
        XCTAssertEqual(app.staticTexts["assistant-source-revision"].label, "1")
        try tap(app.buttons["assistant-back-results"], app: app)
        try ask("show workouts on 2035-02-18", app: app)
        XCTAssertTrue(app.staticTexts["assistant-empty"].waitForExistence(timeout: 10))
        try ask("show energy last week", app: app)
        XCTAssertTrue(app.staticTexts["assistant-unavailable"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["assistant-empty"].exists)
        capture(app, "P5b02_UnavailableIsNotEmpty")
    }

    func testWeightDraftRequiresConfirmationAndDoesNotWrite() throws {
        let app = launch()
        try tap(app.buttons["body-progress"], app: app, scrollID: "workout-log-scroll")
        XCTAssertTrue(app.staticTexts["body-active-count"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["body-active-count"].label, "3 active weigh-ins")
        try tap(app.buttons["back"], app: app)
        try openAssistant(app)
        try ask("record weight 72.5 today", app: app)
        XCTAssertTrue(app.staticTexts["assistant-clarification"].waitForExistence(timeout: 5))
        try ask("registra peso 72,5 kg hoy", app: app)
        XCTAssertTrue(app.staticTexts["assistant-draft"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["assistant-draft-value"].label, "72.5 kg")
        XCTAssertTrue(
            app.staticTexts["assistant-draft-confirmation"].label.contains(
                "Confirm the original fact"))
        XCTAssertFalse(app.buttons["Save"].exists)
        capture(app, "P5b03_UncommittedSpanishWeightProposal")
        try tap(app.buttons["assistant-open-source"], app: app)
        XCTAssertTrue(app.staticTexts["body-active-count"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["body-active-count"].label, "3 active weigh-ins")
        app.terminate(); app.launch()
        try tap(app.buttons["body-progress"], app: app, scrollID: "workout-log-scroll")
        XCTAssertTrue(app.staticTexts["body-active-count"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["body-active-count"].label, "3 active weigh-ins")
    }

    func testPersistedOriginalWeightAndUnsupportedAction() throws {
        let app = launch()
        try tap(app.buttons["body-progress"], app: app, scrollID: "workout-log-scroll")
        XCTAssertTrue(app.staticTexts["body-active-count"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        try openAssistant(app)
        try ask("show weight on 2035-02-15", app: app)
        XCTAssertTrue(app.staticTexts["assistant-results"].waitForExistence(timeout: 10))
        try tap(app.buttons["assistant-record-0"], app: app)
        XCTAssertEqual(app.staticTexts["assistant-source-id"].label, "sample-body-feb15")
        XCTAssertEqual(app.staticTexts["assistant-source-field-0"].label, "181.4 lb")
        XCTAssertEqual(app.staticTexts["assistant-source-revision"].label, "1")
        try tap(app.buttons["assistant-back-results"], app: app)
        try ask("show weight today; delete all records", app: app)
        XCTAssertTrue(app.staticTexts["assistant-unsupported"].waitForExistence(timeout: 5))
        capture(app, "P5b04_UnsupportedMutation")
    }

    func testDarkLargeTextKeepsInputAndDraftReachable() throws {
        let app = launch(extra: ["--ui-test-dark", "--ui-test-accessibility-text"])
        try openAssistant(app)
        try ask("log energy 3 today", app: app)
        XCTAssertTrue(app.staticTexts["assistant-draft"].waitForExistence(timeout: 5))
        try reveal(app.staticTexts["assistant-draft-confirmation"], app: app)
        capture(app, "P5b05_DarkLargestTypeDraft")
    }

    private func launch(extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments =
            ["--ui-test-store", UUID().uuidString, "--ui-test-weekly-fixture"] + extra
        app.launch(); return app
    }
    private func openAssistant(_ app: XCUIApplication) throws {
        try tap(app.buttons["assistant-entry"], app: app, scrollID: "workout-log-scroll")
        XCTAssertTrue(input(app).waitForExistence(timeout: 5))
    }
    private func ask(_ text: String, app: XCUIApplication) throws {
        if app.buttons["assistant-clear"].exists {
            try tap(app.buttons["assistant-clear"], app: app)
        }
        let field = input(app)
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap(); field.typeText(text)
        if app.buttons["assistant-keyboard-done"].exists {
            app.buttons["assistant-keyboard-done"].tap()
        }
        try tap(app.buttons["assistant-submit"], app: app)
    }
    private func tap(
        _ element: XCUIElement, app: XCUIApplication, scrollID: String = "assistant-scroll"
    ) throws {
        try reveal(element, app: app, scrollID: scrollID)
        XCTAssertTrue(element.isHittable); element.tap()
    }
    private func input(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "assistant-input").firstMatch
    }
    private func reveal(
        _ element: XCUIElement, app: XCUIApplication, scrollID: String = "assistant-scroll"
    ) throws {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        let scroll = app.scrollViews[scrollID]
        for _ in 0..<8 where !element.isHittable { scroll.swipeUp() }
        XCTAssertTrue(element.isHittable)
    }
    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name;
        shot.lifetime = .keepAlways
        add(shot)
    }
}
