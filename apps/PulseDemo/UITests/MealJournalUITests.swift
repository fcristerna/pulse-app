import XCTest

@MainActor
final class MealJournalUITests: XCTestCase {
    func testEnteredDescriptionTimeAndIdentitySurviveRelaunch() throws {
        continueAfterFailure = false
        let app = launch()
        try openMeals(app)
        XCTAssertTrue(app.staticTexts["meal-empty"].waitForExistence(timeout: 5))
        try tap(app.buttons["meal-new"], in: list(app))
        let input = descriptionInput(app)
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertTrue(isBlank(input))
        XCTAssertFalse(app.buttons["meal-save"].isEnabled)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture(app, "P4g01_BlankMealEditor")
        let description = "Yogur griego con avena y café."
        try enter(description, in: input, app: app)
        try save(app)
        let rowID = try only(rowIDs(app))
        try tap(app.buttons[rowID], in: list(app))
        try assertText(app.staticTexts["meal-description"], equals: description)
        XCTAssertEqual(app.staticTexts["meal-detail-slot"].label, "Breakfast")
        XCTAssertEqual(app.staticTexts["meal-detail-time"].label, "Feb 22, 2035 · 08:00")
        XCTAssertEqual(app.staticTexts["meal-detail-zone"].label, "America/Mazatlan")
        XCTAssertEqual(app.staticTexts["meal-detail-revision"].label, "1")
        capture(app, "P4g02_EnteredMeal_TimeAndZone")
        try openOriginalDetails(app)
        XCTAssertEqual(app.staticTexts["meal-original-time"].label, "2035-02-22T08:00:00-07:00")
        XCTAssertEqual(app.staticTexts["meal-entry-id"].label, entryID(rowID))
        XCTAssertTrue(app.staticTexts["meal-origin-manual"].exists)
        let recorded = app.staticTexts["meal-recorded-update"].label
        XCTAssertNotEqual(recorded, app.staticTexts["meal-detail-time"].label)
        app.terminate()
        app.launch()
        try openMeals(app)
        try waitForEntries(app)
        XCTAssertEqual(rowIDs(app), [rowID])
        try tap(app.buttons[rowID], in: list(app))
        try assertText(app.staticTexts["meal-description"], equals: description)
        XCTAssertEqual(app.staticTexts["meal-detail-revision"].label, "1")
        XCTAssertEqual(app.staticTexts["meal-detail-time"].label, "Feb 22, 2035 · 08:00")
        try openOriginalDetails(app)
        XCTAssertEqual(app.staticTexts["meal-original-time"].label, "2035-02-22T08:00:00-07:00")
        XCTAssertEqual(app.staticTexts["meal-entry-id"].label, entryID(rowID))
    }

    func testRepeatKeepsLineageWhenCopyIsEditedAndOriginalRemoved() throws {
        continueAfterFailure = false
        let app = launch()
        try openMeals(app)
        let originalText = "Chicken with rice"
        try create(originalText, app: app)
        let originalRow = try only(rowIDs(app))
        let originalID = entryID(originalRow)
        try tap(app.buttons["meal-day-previous"], in: list(app))
        XCTAssertTrue(app.staticTexts["meal-empty"].waitForExistence(timeout: 5))
        try tap(app.buttons["meal-repeat-" + originalID], in: list(app))
        try assertText(app.staticTexts["meal-repeat-description"], equals: originalText)
        XCTAssertFalse(descriptionInput(app).exists)
        capture(app, "P4g03_RepeatMeal_OnEarlierDate")
        try save(app)
        let copyRow = try only(rowIDs(app))
        XCTAssertNotEqual(copyRow, originalRow)
        try tap(app.buttons[copyRow], in: list(app))
        try assertText(app.staticTexts["meal-description"], equals: originalText)
        XCTAssertEqual(app.staticTexts["meal-detail-time"].label, "Feb 21, 2035 · 08:00")
        XCTAssertEqual(app.staticTexts["meal-detail-revision"].label, "1")
        try openOriginalDetails(app)
        try reveal(app.staticTexts["meal-lineage-source"], in: detail(app))
        XCTAssertEqual(app.staticTexts["meal-entry-id"].label, entryID(copyRow))
        XCTAssertEqual(app.staticTexts["meal-lineage-source"].label, originalID)
        XCTAssertEqual(app.staticTexts["meal-lineage-revision"].label, "1")
        capture(app, "P4g04_RepeatLineage_DistinctIdentity")
        try tap(app.buttons["meal-edit"], in: detail(app))
        let input = descriptionInput(app)
        XCTAssertEqual(input.value as? String, originalText)
        let corrected = "Chicken with rice and salsa"
        try append(" and salsa", to: originalText, in: input, app: app)
        try save(app)
        XCTAssertEqual(rowIDs(app), [copyRow])
        try tap(app.buttons[copyRow], in: list(app))
        try assertText(app.staticTexts["meal-description"], equals: corrected)
        XCTAssertEqual(app.staticTexts["meal-detail-revision"].label, "2")
        XCTAssertEqual(app.staticTexts["meal-detail-time"].label, "Feb 21, 2035 · 08:00")
        try openOriginalDetails(app)
        XCTAssertEqual(app.staticTexts["meal-lineage-source"].label, originalID)
        XCTAssertEqual(app.staticTexts["meal-lineage-revision"].label, "1")
        try tap(app.buttons["back"])
        try tap(app.buttons["meal-day-next"], in: list(app))
        try waitForEntries(app)
        XCTAssertEqual(rowIDs(app), [originalRow])
        try tap(app.buttons[originalRow], in: list(app))
        try assertText(app.staticTexts["meal-description"], equals: originalText)
        XCTAssertEqual(app.staticTexts["meal-detail-revision"].label, "1")
        try tap(app.buttons["meal-remove"], in: detail(app))
        XCTAssertTrue(app.staticTexts["meal-removal-consequence"].waitForExistence(timeout: 5))
        try tap(app.buttons["meal-cancel-remove"])
        try assertText(app.staticTexts["meal-description"], equals: originalText)
        try confirmRemoval(app)
        XCTAssertTrue(app.staticTexts["meal-empty"].waitForExistence(timeout: 5))
        XCTAssertEqual(rowIDs(app), [])
        app.terminate()
        app.launch()
        try openMeals(app)
        XCTAssertTrue(app.staticTexts["meal-empty"].waitForExistence(timeout: 5))
        try tap(app.buttons["meal-day-previous"], in: list(app))
        try waitForEntries(app)
        XCTAssertEqual(rowIDs(app), [copyRow])
        try tap(app.buttons[copyRow], in: list(app))
        try assertText(app.staticTexts["meal-description"], equals: corrected)
        XCTAssertEqual(app.staticTexts["meal-detail-revision"].label, "2")
        try openOriginalDetails(app)
        XCTAssertEqual(app.staticTexts["meal-lineage-source"].label, originalID)
        XCTAssertEqual(app.staticTexts["meal-lineage-revision"].label, "1")
        capture(app, "P4g05_CorrectedCopy_AfterOriginalRemoval")
    }

    func testLargestDarkTextEntryAndScopedRemovalRemainReachable() throws {
        continueAfterFailure = false
        let app = launch(accessibility: true)
        try openMeals(app)
        XCTAssertTrue(app.staticTexts["meal-empty"].waitForExistence(timeout: 5))
        try tap(app.buttons["meal-new"], in: list(app))
        let input = descriptionInput(app)
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["meal-save"].isEnabled)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture(app, "MealAX01_MealEditor_DarkLargestText")
        let description = "Frijoles y tortillas"
        try enter(description, in: input, app: app)
        try save(app)
        let identity = try only(rowIDs(app))
        try tap(app.buttons[identity], in: list(app))
        try assertText(app.staticTexts["meal-description"], equals: description)
        capture(app, "MealAX02_SavedDescription_DarkLargestText")
        try tap(app.buttons["meal-remove"], in: detail(app))
        try reveal(
            app.staticTexts["meal-removal-consequence"], in: app.scrollViews["meal-removal-scroll"])
        capture(app, "MealAX03_RemovalScope_DarkLargestText")
        try tap(app.buttons["meal-cancel-remove"])
        try assertText(app.staticTexts["meal-description"], equals: description)
        try confirmRemoval(app)
        XCTAssertTrue(app.staticTexts["meal-empty"].waitForExistence(timeout: 5))
        XCTAssertEqual(rowIDs(app), [])
        app.terminate()
        app.launch()
        try openMeals(app)
        XCTAssertTrue(app.staticTexts["meal-empty"].waitForExistence(timeout: 5))
        XCTAssertEqual(rowIDs(app), [])
        capture(app, "MealAX04_EmptyDate_AfterRemoval")
        try tap(app.buttons["meal-new"], in: list(app))
        XCTAssertTrue(isBlank(input))
        XCTAssertFalse(app.buttons["meal-save"].isEnabled)
    }

    private func launch(accessibility: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-test-store", UUID().uuidString, "--ui-test-empty-meals", "--ui-test-empty-log",
        ]
        if accessibility {
            app.launchArguments += ["--ui-test-dark", "--ui-test-accessibility-text"]
        }
        app.launch()
        return app
    }

    private func descriptionInput(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "meal-text-input").firstMatch
    }

    private func list(_ app: XCUIApplication) -> XCUIElement { app.scrollViews["meal-list-scroll"] }
    private func detail(_ app: XCUIApplication) -> XCUIElement {
        app.scrollViews["meal-detail-scroll"]
    }

    private func openMeals(_ app: XCUIApplication) throws {
        try tap(app.buttons["meal-journal"], in: app.scrollViews["workout-log-scroll"])
        XCTAssertTrue(app.buttons["meal-new"].waitForExistence(timeout: 5))
    }

    private func create(_ description: String, app: XCUIApplication) throws {
        try tap(app.buttons["meal-new"], in: list(app))
        let input = descriptionInput(app)
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        try enter(description, in: input, app: app)
        try save(app)
    }

    private func save(_ app: XCUIApplication) throws {
        try tap(app.buttons["meal-save"])
        try assertText(app.staticTexts["meal-save-feedback"], equals: "Meal saved.")
        try waitForEntries(app)
    }

    private func confirmRemoval(_ app: XCUIApplication) throws {
        try tap(app.buttons["meal-remove"], in: detail(app))
        XCTAssertTrue(app.staticTexts["meal-removal-consequence"].waitForExistence(timeout: 5))
        try tap(app.buttons["meal-confirm-remove"])
        try assertText(app.staticTexts["meal-save-feedback"], equals: "Meal removed.")
    }

    private func openOriginalDetails(_ app: XCUIApplication) throws {
        try tap(app.buttons["meal-original-details"], in: detail(app))
        XCTAssertTrue(app.staticTexts["meal-original-time"].waitForExistence(timeout: 5))
    }

    private func enter(_ description: String, in input: XCUIElement, app: XCUIApplication) throws {
        try tap(input, in: app.scrollViews["meal-editor-scroll"])
        input.typeText(description)
        XCTAssertEqual(input.value as? String, description)
        try tap(app.buttons["meal-keyboard-done"])
    }

    private func append(
        _ suffix: String, to original: String, in input: XCUIElement, app: XCUIApplication
    ) throws {
        try reveal(input, in: app.scrollViews["meal-editor-scroll"])
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.46)).tap()
        input.typeText(suffix)
        XCTAssertEqual(input.value as? String, original + suffix)
        try tap(app.buttons["meal-keyboard-done"])
    }

    private func isBlank(_ input: XCUIElement) -> Bool {
        guard let value = input.value as? String else { return true }
        return value.isEmpty || value == "What did you have?"
    }

    private func entryID(_ rowID: String) -> String { String(rowID.dropFirst("meal-row-".count)) }

    private func rowIDs(_ app: XCUIApplication) -> [String] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "meal-row-"))
            .allElementsBoundByIndex.map(\.identifier)
    }

    private func waitForEntries(_ app: XCUIApplication) throws {
        guard app.staticTexts["meal-entry-count"].waitForExistence(timeout: 5) else {
            XCTFail("The meal snapshot did not show its saved entries.")
            throw UIContractFailure.unavailable
        }
    }

    private func only(_ values: [String]) throws -> String {
        XCTAssertEqual(values.count, 1)
        guard let value = values.first else { throw UIContractFailure.unavailable }
        return value
    }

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
            XCTFail("A required native control was not reachable: \(element)")
            throw UIContractFailure.unavailable
        }
        element.tap()
    }

    private func reveal(_ element: XCUIElement, in scroll: XCUIElement) throws {
        guard scroll.waitForExistence(timeout: 5) else {
            XCTFail("The expected scroll view is unavailable: \(scroll)")
            throw UIContractFailure.unavailable
        }
        func centerIsReachable() -> Bool {
            guard element.exists, element.isHittable else { return false }
            let frame = element.frame
            return scroll.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        _ = element.waitForExistence(timeout: 3)
        for _ in 0..<9 {
            if centerIsReachable() { return }
            if element.exists && !element.frame.isEmpty && element.frame.midY < scroll.frame.minY {
                scroll.swipeDown()
            } else {
                scroll.swipeUp()
            }
        }
        for _ in 0..<9 {
            if centerIsReachable() { return }
            scroll.swipeDown()
        }
        XCTFail("A required meal element could not be reached by scrolling: \(element)")
        throw UIContractFailure.unavailable
    }

    private func assertText(_ element: XCUIElement, equals value: String) throws {
        guard element.waitForExistence(timeout: 5) else { throw UIContractFailure.unavailable }
        XCTAssertEqual(element.label, value)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private enum UIContractFailure: Error { case unavailable }
}
