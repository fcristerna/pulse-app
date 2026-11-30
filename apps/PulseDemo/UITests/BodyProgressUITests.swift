import XCTest

@MainActor
final class BodyProgressUITests: XCTestCase {
    func testDatedHistoryAndDisplayUnitsPreserveOriginalReadings() throws {
        continueAfterFailure = false
        let app = launch()
        try openBodyProgress(app)
        XCTAssertTrue(app.staticTexts["body-latest-value"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["body-latest-value"].label, "81.9 kg")
        XCTAssertTrue(app.staticTexts["body-latest-measured-at"].label.contains("Feb 21, 2035"))
        XCTAssertTrue(app.staticTexts["body-latest-measured-at"].label.contains("07:15"))
        capture(app, "P4f01_ObservedWeights_ThreeDatedSamples")

        let oldest = app.buttons["body-weigh-in-sample-body-feb08"]
        try reveal(oldest, in: app.scrollViews["body-progress-scroll"])
        XCTAssertEqual(
            historyIDs(app),
            [
                "body-weigh-in-sample-body-feb21",
                "body-weigh-in-sample-body-feb15",
                "body-weigh-in-sample-body-feb08",
            ])
        XCTAssertEqual(app.staticTexts["body-active-count"].label, "3 active weigh-ins")

        try tap(
            app.buttons["body-weigh-in-sample-body-feb15"],
            in: app.scrollViews["body-progress-scroll"])
        try assertText(app.staticTexts["body-original-value"], equals: "181.4 lb")
        XCTAssertEqual(app.staticTexts["body-revision"].label, "1")
        XCTAssertEqual(app.staticTexts["body-source"].label, "Entered manually")
        XCTAssertTrue(app.staticTexts["body-measured-detail"].label.contains("Feb 15, 2035"))
        capture(app, "P4f02_OriginalPoundReading_Provenance")
        try tapBack(app)

        try tap(app.buttons["body-display-unit"], in: app.scrollViews["body-progress-scroll"])
        try tap(app.buttons["body-display-lb"])
        try assertText(app.staticTexts["body-latest-value"], equals: "≈ 180.56 lb")
        capture(app, "P4f03_DisplayInPounds_SameMeasurements")
        try tap(
            app.buttons["body-weigh-in-sample-body-feb15"],
            in: app.scrollViews["body-progress-scroll"])
        try assertText(app.staticTexts["body-original-value"], equals: "181.4 lb")
        XCTAssertEqual(app.staticTexts["body-revision"].label, "1")

        app.terminate()
        app.launch()
        try openBodyProgress(app)
        try tap(
            app.buttons["body-weigh-in-sample-body-feb15"],
            in: app.scrollViews["body-progress-scroll"])
        try assertText(app.staticTexts["body-original-value"], equals: "181.4 lb")
        XCTAssertEqual(app.staticTexts["body-revision"].label, "1")
        try tapBack(app)
        try reveal(
            app.staticTexts["body-active-count"], in: app.scrollViews["body-progress-scroll"])
        XCTAssertEqual(app.staticTexts["body-active-count"].label, "3 active weigh-ins")
        XCTAssertEqual(historyIDs(app).count, 3)
    }

    func testPoundEntryCorrectionKeepsOneIdentityAndOriginalInput() throws {
        continueAfterFailure = false
        let app = launch(empty: true)
        try openBodyProgress(app)
        XCTAssertTrue(app.staticTexts["body-empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["body-latest-value"].exists)
        try tap(app.buttons["body-add-weigh-in"], in: app.scrollViews["body-progress-scroll"])
        let input = app.textFields["body-weight-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertTrue(isBlank(input))
        XCTAssertFalse(app.buttons["body-save-weigh-in"].isEnabled)
        capture(app, "P4f04_BlankManualWeightEntry")
        try tap(
            app.segmentedControls["body-entry-unit"].buttons["lb"],
            in: app.scrollViews["body-editor-scroll"])
        try enter("185.2", in: input, app: app)
        capture(app, "P4f05_PoundsInput_ExplicitUnit")
        try tap(app.buttons["body-save-weigh-in"])
        try assertText(app.staticTexts["body-original-value"], equals: "185.2 lb")
        XCTAssertEqual(app.staticTexts["body-converted-value"].label, "≈ 84.01 kg")
        XCTAssertEqual(app.staticTexts["body-revision"].label, "1")
        let measuredLabel = app.staticTexts["body-measured-detail"].label
        try tapBack(app)
        try reveal(
            app.staticTexts["body-active-count"], in: app.scrollViews["body-progress-scroll"])
        let originalIDs = historyIDs(app)
        XCTAssertEqual(originalIDs.count, 1)
        let identity = try only(originalIDs)
        try tap(app.buttons[identity], in: app.scrollViews["body-progress-scroll"])
        try tap(app.buttons["body-edit-weigh-in"], in: app.scrollViews["body-progress-scroll"])
        XCTAssertEqual(input.value as? String, "185.2")
        XCTAssertTrue(app.segmentedControls["body-entry-unit"].buttons["lb"].isSelected)

        // Switching a populated entry must not silently reinterpret its number.
        try tap(
            app.segmentedControls["body-entry-unit"].buttons["kg"],
            in: app.scrollViews["body-editor-scroll"])
        XCTAssertTrue(app.buttons["body-confirm-unit-change"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["body-confirm-unit-change"].label, "Use 185.2 kg")
        try tap(app.buttons["body-unit-change-cancel"])
        XCTAssertEqual(input.value as? String, "185.2")
        XCTAssertTrue(app.segmentedControls["body-entry-unit"].buttons["lb"].isSelected)
        try replace("185.2", with: "185.0", in: input, app: app)
        try tap(app.buttons["body-save-weigh-in"])
        try assertText(app.staticTexts["body-original-value"], equals: "185.0 lb")
        XCTAssertEqual(app.staticTexts["body-revision"].label, "2")
        XCTAssertEqual(app.staticTexts["body-measured-detail"].label, measuredLabel)
        capture(app, "P4f06_CorrectedPoundReading_Revision2")

        app.terminate()
        app.launch()
        try openBodyProgress(app)
        try reveal(
            app.staticTexts["body-active-count"], in: app.scrollViews["body-progress-scroll"])
        XCTAssertEqual(app.staticTexts["body-active-count"].label, "1 active weigh-in")
        XCTAssertEqual(historyIDs(app), [identity])
        try tap(app.buttons[identity], in: app.scrollViews["body-progress-scroll"])
        try assertText(app.staticTexts["body-original-value"], equals: "185.0 lb")
        XCTAssertEqual(app.staticTexts["body-revision"].label, "2")
        XCTAssertEqual(app.staticTexts["body-measured-detail"].label, measuredLabel)
    }

    func testLargestDarkTextSameDayReadingsAndExplicitVoidPersist() throws {
        continueAfterFailure = false
        let app = launch(empty: true, accessibility: true)
        try openBodyProgress(app)
        try add("84.2", app: app, screenshot: "BodyAX01_WeightEntry_DarkLargestText")
        try assertText(app.staticTexts["body-original-value"], equals: "84.2 kg")
        let firstMeasuredLabel = app.staticTexts["body-measured-detail"].label
        try tapBack(app)
        try add("84.0", app: app)
        try assertText(app.staticTexts["body-original-value"], equals: "84.0 kg")
        XCTAssertEqual(app.staticTexts["body-measured-detail"].label, firstMeasuredLabel)
        try tapBack(app)
        try reveal(
            app.staticTexts["body-active-count"], in: app.scrollViews["body-progress-scroll"])
        XCTAssertEqual(app.staticTexts["body-active-count"].label, "2 active weigh-ins")
        let identities = historyIDs(app)
        XCTAssertEqual(identities.count, 2)
        XCTAssertEqual(Set(identities).count, 2)
        capture(app, "BodyAX02_TwoSameDayReadings_DarkLargestText")
        let removedIdentity = try first(identities)
        try tap(app.buttons[removedIdentity], in: app.scrollViews["body-progress-scroll"])
        try tap(app.buttons["body-void-weigh-in"], in: app.scrollViews["body-progress-scroll"])
        XCTAssertTrue(app.staticTexts["body-void-consequence"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["body-void-consequence"].label.contains("Earlier edits stay"))
        try reveal(
            app.staticTexts["body-void-consequence"], in: app.scrollViews["body-void-scroll"])
        capture(app, "BodyAX03_ScopedVoidConfirmation_DarkLargestText")
        try tap(app.buttons["body-confirm-cancel"])
        try tapBack(app)
        try reveal(
            app.staticTexts["body-active-count"], in: app.scrollViews["body-progress-scroll"])
        XCTAssertEqual(historyIDs(app), identities)
        XCTAssertEqual(app.staticTexts["body-active-count"].label, "2 active weigh-ins")
        try tap(app.buttons[removedIdentity], in: app.scrollViews["body-progress-scroll"])
        try confirmVoid(app)
        try reveal(
            app.staticTexts["body-active-count"], in: app.scrollViews["body-progress-scroll"])
        XCTAssertEqual(app.staticTexts["body-active-count"].label, "1 active weigh-in")
        let survivor = try only(historyIDs(app))
        XCTAssertNotEqual(survivor, removedIdentity)

        app.terminate()
        app.launch()
        try openBodyProgress(app)
        try reveal(
            app.staticTexts["body-active-count"], in: app.scrollViews["body-progress-scroll"])
        XCTAssertEqual(historyIDs(app), [survivor])
        try tap(app.buttons[survivor], in: app.scrollViews["body-progress-scroll"])
        try confirmVoid(app)
        XCTAssertTrue(app.staticTexts["body-empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["body-latest-value"].exists)
        XCTAssertEqual(historyIDs(app), [])
        capture(app, "BodyAX04_EmptyActiveHistory_AfterVoid")
        app.terminate()
        app.launch()
        try openBodyProgress(app)
        XCTAssertTrue(app.staticTexts["body-empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["body-latest-value"].exists)
        XCTAssertEqual(historyIDs(app), [])
    }

    private func launch(empty: Bool = false, accessibility: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString]
        if empty { app.launchArguments.append("--ui-test-empty-body") }
        if accessibility {
            app.launchArguments += ["--ui-test-dark", "--ui-test-accessibility-text"]
        }
        app.launch()
        return app
    }

    private func openBodyProgress(_ app: XCUIApplication) throws {
        try tap(app.buttons["body-progress"], in: app.scrollViews["workout-log-scroll"])
        XCTAssertTrue(app.buttons["body-add-weigh-in"].waitForExistence(timeout: 5))
    }

    private func add(_ value: String, app: XCUIApplication, screenshot: String? = nil) throws {
        try tap(app.buttons["body-add-weigh-in"], in: app.scrollViews["body-progress-scroll"])
        let input = app.textFields["body-weight-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertTrue(isBlank(input))
        XCTAssertFalse(app.buttons["body-save-weigh-in"].isEnabled)
        try enter(value, in: input, app: app)
        if let screenshot {
            XCTAssertTrue(app.staticTexts["body-measured-label"].exists)
            capture(app, screenshot)
        }
        try tap(app.buttons["body-save-weigh-in"])
        XCTAssertTrue(app.staticTexts["body-original-value"].waitForExistence(timeout: 5))
    }

    private func confirmVoid(_ app: XCUIApplication) throws {
        try tap(app.buttons["body-void-weigh-in"], in: app.scrollViews["body-progress-scroll"])
        XCTAssertTrue(app.staticTexts["body-void-consequence"].waitForExistence(timeout: 5))
        try tap(app.buttons["body-confirm-void"])
        XCTAssertTrue(app.staticTexts["body-save-feedback"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["body-save-feedback"].label, "Weigh-in removed.")
    }

    private func enter(_ value: String, in field: XCUIElement, app: XCUIApplication) throws {
        try tap(field, in: app.scrollViews["body-editor-scroll"])
        field.typeText(value)
        XCTAssertEqual(field.value as? String, value)
        try tap(app.buttons["body-keyboard-done"])
    }

    private func replace(
        _ old: String, with new: String, in field: XCUIElement, app: XCUIApplication
    ) throws {
        try tap(field, in: app.scrollViews["body-editor-scroll"])
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 2))
        guard isBlank(field) else {
            XCTFail("The weight field did not clear; the replacement was not entered.")
            throw UIContractFailure.unavailable
        }
        field.typeText(new)
        XCTAssertEqual(field.value as? String, new)
        try tap(app.buttons["body-keyboard-done"])
    }

    private func isBlank(_ field: XCUIElement) -> Bool {
        guard let value = field.value as? String else { return true }
        return value.isEmpty || value == "Enter weight"
    }

    private func historyIDs(_ app: XCUIApplication) -> [String] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "body-weigh-in-"))
            .allElementsBoundByIndex.map(\.identifier)
    }

    private func tapBack(_ app: XCUIApplication) throws { try tap(app.buttons["back"]) }

    private func tap(_ element: XCUIElement, in scroll: XCUIElement? = nil) throws {
        if let scroll { try reveal(element, in: scroll) }
        guard element.waitForExistence(timeout: 5),
            XCTWaiter.wait(
                for: [
                    XCTNSPredicateExpectation(
                        predicate: NSPredicate(format: "hittable == true AND enabled == true"),
                        object: element)
                ], timeout: 5) == .completed
        else {
            XCTFail("A required control was not reachable: \(element)")
            throw UIContractFailure.unavailable
        }
        element.tap()
    }

    private func reveal(_ element: XCUIElement, in scroll: XCUIElement) throws {
        guard scroll.waitForExistence(timeout: 5) else {
            XCTFail("The expected native scroll view is unavailable.")
            throw UIContractFailure.unavailable
        }
        _ = element.waitForExistence(timeout: 3)
        for _ in 0..<9 {
            if element.exists && element.isHittable { return }
            if element.exists && !element.frame.isEmpty && element.frame.midY < scroll.frame.minY {
                scroll.swipeDown()
            } else {
                scroll.swipeUp()
            }
        }
        // A hidden accessibility frame may not report its offscreen direction.
        for _ in 0..<9 {
            if element.exists && element.isHittable { return }
            scroll.swipeDown()
        }
        XCTFail("A required element could not be reached by scrolling: \(element)")
        throw UIContractFailure.unavailable
    }

    private func assertText(_ element: XCUIElement, equals text: String) throws {
        guard element.waitForExistence(timeout: 5) else {
            XCTFail("Expected text was unavailable: \(text)")
            throw UIContractFailure.unavailable
        }
        XCTAssertEqual(element.label, text)
    }

    private func first(_ values: [String]) throws -> String {
        guard let value = values.first else { throw UIContractFailure.unavailable }
        return value
    }

    private func only(_ values: [String]) throws -> String {
        XCTAssertEqual(values.count, 1)
        return try first(values)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private enum UIContractFailure: Error { case unavailable }
}
