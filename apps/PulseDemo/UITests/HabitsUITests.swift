import XCTest

@MainActor
final class HabitsUITests: XCTestCase {
    private var application: XCUIApplication?
    func testDefineMarkClearAndReopenKeepUnknownSeparateFromCleared() throws {
        continueAfterFailure = false
        let app = launch(empty: true)
        try openHabits(app)
        XCTAssertTrue(app.staticTexts["habits-empty"].waitForExistence(timeout: 5))
        try tap(app.buttons["habits-new"], in: list(app))
        let input = app.textFields["habit-name-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertTrue(isBlank(input))
        XCTAssertFalse(app.buttons["habit-save"].isEnabled)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture(app, "Habits01_BlankDefinition")
        try enter("Leer diez páginas", in: input, app: app)
        try tap(app.buttons["habit-save"])
        try assertText(app.staticTexts["habit-feedback"], "Habit added.")
        let row = try only(rowIDs(app)), id = habitID(row)
        try assertText(app.staticTexts["habit-state-" + id], "Not recorded")
        XCTAssertFalse(app.buttons["habit-clear-" + id].exists)
        try tap(app.buttons["habit-mark-" + id], in: list(app))
        try assertText(app.staticTexts["habit-state-" + id], "Marked done")
        try tap(app.buttons["habit-clear-" + id], in: list(app))
        try assertText(app.staticTexts["habit-state-" + id], "Mark cleared")
        try tap(app.buttons[row], in: list(app))
        try assertText(app.staticTexts["habit-detail-title"], "Leer diez páginas")
        try assertText(app.staticTexts["habit-detail-day"], "Feb 22, 2035")
        try assertText(app.staticTexts["habit-detail-zone"], "America/Mazatlan")
        try assertText(app.staticTexts["habit-detail-state"], "Mark cleared")
        try assertText(app.staticTexts["habit-checkin-version"], "2")
        try tap(app.buttons["habit-history"], in: detail(app))
        try reveal(element(app, "habit-observation-2"), in: detail(app))
        XCTAssertTrue(element(app, "habit-observation-2").waitForExistence(timeout: 5))
        try reveal(element(app, "habit-observation-1"), in: detail(app))
        XCTAssertTrue(element(app, "habit-observation-1").exists)
        try assertText(app.staticTexts["habit-definition-version"], "1")
        try assertText(app.staticTexts["habit-detail-id"], id)
        try reveal(element(app, "habit-observation-2"), in: detail(app))
        capture(app, "Habits02_ClearedMark_RetainedObservations")

        app.terminate()
        app.launch()
        try openHabits(app)
        try assertText(app.staticTexts["habit-state-" + id], "Mark cleared")
        XCTAssertEqual(rowIDs(app), [row])
        try tap(app.buttons["habits-day-previous"], in: list(app))
        try assertText(app.staticTexts["habits-day-label"], "Feb 21, 2035")
        XCTAssertTrue(app.staticTexts["habits-empty"].waitForExistence(timeout: 5))
        XCTAssertEqual(rowIDs(app), [])
        try tap(app.buttons["habits-day-next"], in: list(app))
        try assertText(app.staticTexts["habit-state-" + id], "Mark cleared")
        try tap(app.buttons["habit-mark-" + id], in: list(app))
        try assertText(app.staticTexts["habit-state-" + id], "Marked done")
        XCTAssertEqual(rowIDs(app), [row])
        try tap(app.buttons[row], in: list(app))
        try assertText(app.staticTexts["habit-checkin-version"], "3")
        capture(app, "Habits03_NewMark_SameHabitIdentity")
    }

    func testArchivePreservesObservedDatesAndCannotBeReseeded() throws {
        continueAfterFailure = false
        let app = launch(empty: false)
        let pages = "sample-habit-morning-pages", desk = "sample-habit-reset-desk"
        try openHabits(app)
        try assertText(app.staticTexts["habit-state-" + pages], "Not recorded")
        try assertText(app.staticTexts["habit-state-" + desk], "Marked done")
        try tap(app.buttons["habits-day-previous"], in: list(app))
        try assertText(app.staticTexts["habits-day-label"], "Feb 21, 2035")
        try assertText(app.staticTexts["habit-state-" + pages], "Mark cleared")
        try assertText(app.staticTexts["habit-state-" + desk], "Not recorded")
        try reveal(app.buttons["habit-row-" + pages], in: list(app))
        capture(app, "Habits04_DatedUnknownAndClearedStates")
        try tap(app.buttons["habits-day-next"], in: list(app))
        try assertText(app.staticTexts["habit-state-" + pages], "Not recorded")
        try tap(app.buttons["habit-mark-" + pages], in: list(app))
        try assertText(app.staticTexts["habit-state-" + pages], "Marked done")
        try tap(app.buttons["habit-row-" + pages], in: list(app))
        try tap(app.buttons["habit-archive"], in: detail(app))
        XCTAssertTrue(app.staticTexts["habit-archive-consequence"].waitForExistence(timeout: 5))
        try tap(app.buttons["habit-cancel-archive"])
        try assertText(app.staticTexts["habit-detail-title"], "Morning pages")
        XCTAssertFalse(app.staticTexts["habit-detail-archived"].exists)
        try archive(app)
        try assertText(app.staticTexts["habit-detail-archived"], "Archived")
        try assertText(app.staticTexts["habit-detail-state"], "Marked done")
        XCTAssertFalse(app.buttons["habit-mark-" + pages].exists)
        XCTAssertFalse(app.buttons["habit-clear-" + pages].exists)
        XCTAssertFalse(app.buttons["habit-rename"].exists)
        try tap(app.buttons["back"])
        try assertText(
            app.staticTexts["habit-archived-" + pages], "Archived · earlier check-in retained")
        try tap(app.buttons["habits-day-previous"], in: list(app))
        try assertText(app.staticTexts["habit-state-" + pages], "Mark cleared")
        try assertText(
            app.staticTexts["habit-archived-" + pages], "Archived · earlier check-in retained")
        try tap(app.buttons["habit-row-" + pages], in: list(app))
        try assertText(app.staticTexts["habit-detail-day"], "Feb 21, 2035")
        try assertText(app.staticTexts["habit-checkin-version"], "2")
        try assertText(app.staticTexts["habit-detail-archived"], "Archived")
        capture(app, "Habits05_ArchivedHabit_EarlierObservationRetained")
        try tap(app.buttons["back"])
        try tap(app.buttons["habits-day-previous"], in: list(app))
        try assertText(app.staticTexts["habits-day-label"], "Feb 20, 2035")
        try assertText(app.staticTexts["habit-state-" + desk], "Not recorded")
        XCTAssertFalse(app.buttons["habit-row-" + pages].exists)
        app.terminate()
        app.launch()
        try openHabits(app)
        try assertText(
            app.staticTexts["habit-archived-" + pages], "Archived · earlier check-in retained")
        try tap(app.buttons["habit-row-" + pages], in: list(app))
        try assertText(app.staticTexts["habit-detail-archived"], "Archived")
        try tap(app.buttons["habit-history"], in: detail(app))
        try assertText(app.staticTexts["habit-definition-version"], "2")
        XCTAssertFalse(app.buttons["habit-mark-" + pages].exists)
        XCTAssertFalse(app.buttons["habit-clear-" + pages].exists)
    }

    func testLargestDarkTextSupportsRenameAndScopedArchive() throws {
        continueAfterFailure = false
        let app = launch(empty: true, accessibility: true)
        try openHabits(app)
        try create("Reset desk", app: app)
        let row = try only(rowIDs(app)), id = habitID(row)
        try tap(app.buttons[row], in: list(app))
        try assertText(app.staticTexts["habit-detail-state"], "Not recorded")
        XCTAssertFalse(app.staticTexts["habit-checkin-version"].exists)
        capture(app, "HabitsAX01_UnknownCheckIn_DarkLargestText")
        try tap(app.buttons["habit-mark-" + id], in: detail(app))
        try assertText(app.staticTexts["habit-detail-state"], "Marked done")
        try assertText(app.staticTexts["habit-checkin-version"], "1")
        try tap(app.buttons["habit-rename"], in: detail(app))
        let input = app.textFields["habit-name-input"]
        XCTAssertEqual(input.value as? String, "Reset desk")
        XCTAssertFalse(app.buttons["habit-save"].isEnabled)
        capture(app, "HabitsAX02_NameEditor_DarkLargestText")
        try append(" PM", to: "Reset desk", in: input, app: app)
        try tap(app.buttons["habit-save"])
        try assertText(app.staticTexts["habit-detail-title"], "Reset desk PM")
        try assertText(app.staticTexts["habit-checkin-version"], "1")
        try tap(app.buttons["habit-archive"], in: detail(app))
        try reveal(
            app.staticTexts["habit-archive-consequence"],
            in: app.scrollViews["habit-archive-scroll"])
        capture(app, "HabitsAX03_ArchiveConsequence_DarkLargestText")
        try tap(app.buttons["habit-cancel-archive"])
        try assertText(app.staticTexts["habit-detail-title"], "Reset desk PM")
        try archive(app)
        try assertText(app.staticTexts["habit-detail-archived"], "Archived")
        try assertText(app.staticTexts["habit-detail-state"], "Marked done")
        XCTAssertFalse(app.buttons["habit-clear-" + id].exists)
        app.terminate()
        app.launch()
        try openHabits(app)
        try assertText(
            app.staticTexts["habit-archived-" + id], "Archived · earlier check-in retained")
        XCTAssertEqual(rowIDs(app), [row])
        try tap(app.buttons[row], in: list(app))
        try assertText(app.staticTexts["habit-detail-title"], "Reset desk PM")
        try assertText(app.staticTexts["habit-detail-archived"], "Archived")
        try assertText(app.staticTexts["habit-detail-state"], "Marked done")
        try reveal(app.staticTexts["habit-detail-archived"], in: detail(app))
        capture(app, "HabitsAX04_ArchivedReadOnly_DarkLargestText")
    }

    private func launch(empty: Bool, accessibility: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString]
        if empty { app.launchArguments.append("--ui-test-empty-habits") }
        if accessibility {
            app.launchArguments += ["--ui-test-dark", "--ui-test-accessibility-text"]
        }
        app.launch()
        application = app
        return app
    }
    private func list(_ app: XCUIApplication) -> XCUIElement {
        app.scrollViews["habits-list-scroll"]
    }
    private func detail(_ app: XCUIApplication) -> XCUIElement {
        app.scrollViews["habit-detail-scroll"]
    }
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    private func openHabits(_ app: XCUIApplication) throws {
        try tap(app.buttons["habit-journal"], in: app.scrollViews["workout-log-scroll"])
        XCTAssertTrue(app.buttons["habits-new"].waitForExistence(timeout: 5))
    }
    private func create(_ name: String, app: XCUIApplication) throws {
        try tap(app.buttons["habits-new"], in: list(app))
        let input = app.textFields["habit-name-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        try enter(name, in: input, app: app)
        try tap(app.buttons["habit-save"])
        try assertText(app.staticTexts["habit-feedback"], "Habit added.")
    }
    private func archive(_ app: XCUIApplication) throws {
        try tap(app.buttons["habit-archive"], in: detail(app))
        XCTAssertTrue(app.staticTexts["habit-archive-consequence"].waitForExistence(timeout: 5))
        try tap(app.buttons["habit-confirm-archive"])
        try assertText(app.staticTexts["habit-detail-archived"], "Archived")
    }
    private func enter(_ name: String, in input: XCUIElement, app: XCUIApplication) throws {
        try tap(input, in: app.scrollViews["habit-editor-scroll"])
        input.typeText(name)
        XCTAssertEqual(input.value as? String, name)
        try tap(app.buttons["habit-keyboard-done"])
    }
    private func append(
        _ suffix: String, to original: String, in input: XCUIElement, app: XCUIApplication
    ) throws {
        try reveal(input, in: app.scrollViews["habit-editor-scroll"])
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.46)).tap()
        input.typeText(suffix)
        XCTAssertEqual(input.value as? String, original + suffix)
        try tap(app.buttons["habit-keyboard-done"])
    }
    private func isBlank(_ input: XCUIElement) -> Bool {
        guard let value = input.value as? String else { return true }
        return value.isEmpty || value == "Name your habit"
    }
    private func rowIDs(_ app: XCUIApplication) -> [String] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "habit-row-"))
            .allElementsBoundByIndex.map(\.identifier)
    }
    private func habitID(_ row: String) -> String { String(row.dropFirst("habit-row-".count)) }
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
            XCTFail("A required habit control was not reachable: \(element)");
            throw UIContractFailure.unavailable
        }
        element.tap()
    }
    private func reveal(_ element: XCUIElement, in scroll: XCUIElement) throws {
        guard scroll.waitForExistence(timeout: 5) else { throw UIContractFailure.unavailable }
        for _ in 0..<10 {
            if element.exists && element.isHittable { return }
            if element.exists && !element.frame.isEmpty && element.frame.midY < scroll.frame.minY {
                scroll.swipeDown()
            } else {
                scroll.swipeUp()
            }
        }
        for _ in 0..<10 {
            if element.exists && element.isHittable { return }
            scroll.swipeDown()
        }
        XCTFail("A required habit element could not be reached: \(element)");
        throw UIContractFailure.unavailable
    }
    private func assertText(_ element: XCUIElement, _ text: String) throws {
        // Reveal the raw query before requiring AX materialization of an offscreen fact.
        if let app = application, !element.exists || !element.isHittable {
            let ids = [
                "habit-editor-scroll", "habit-archive-scroll", "habit-detail-scroll",
                "habits-list-scroll",
            ]
            if let scroll = ids.map({ app.scrollViews[$0] }).first(where: {
                $0.exists && $0.isHittable
            }) {
                try reveal(element, in: scroll)
            }
        }
        guard element.waitForExistence(timeout: 5) else { throw UIContractFailure.unavailable }
        if element.label == text { return }
        let match = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", text), object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [match], timeout: 5), .completed,
            "Expected \(text), got \(element.label)")
    }
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private enum UIContractFailure: Error { case unavailable }
}
