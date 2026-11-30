import Foundation
import XCTest

final class StrengthSetsUITests: XCTestCase {
    private let timeout: TimeInterval = 12

    @MainActor
    func testActualSetsAddRemoveReorderPersistAndCorrectWithoutNewSession() throws {
        continueAfterFailure = false
        let app = launch()
        startCustom("Synthetic set acceptance", app)
        tap(app.buttons["add-set-0"], app)
        choose(.exact, row: 0, app)
        type("8", into: app.textFields["set-reps-0-0"], app)
        type("20", into: app.textFields["set-load-0-0"], app)
        tap(app.buttons["add-set-0"], app)
        choose(.range, row: 1, app)
        type("7", into: app.textFields["set-range-lower-0-1"], app)
        type("9", into: app.textFields["set-range-upper-0-1"], app)
        tap(app.buttons["add-set-0"], app)
        assertBlank(app.textFields["set-load-0-2"])
        tap(app.buttons["remove-set-0-2"], app)
        tap(app.buttons["move-set-up-0-1"], app)
        XCTAssertEqual(app.textFields["set-range-lower-0-0"].value as? String, "7")
        capture(app, "StrengthSets01_RecordedRangeInEditor")
        tap(app.buttons["save-workout"], app)
        wait(app.staticTexts["save-feedback"])
        XCTAssertTrue(app.staticTexts["session-set-0-0"].label.contains("7–9 reps reported"))
        XCTAssertTrue(app.staticTexts["session-set-0-0"].label.contains("Load not recorded"))
        XCTAssertTrue(app.staticTexts["session-set-0-1"].label.contains("8 reps"))
        XCTAssertEqual(app.staticTexts["session-version"].label, "Revision 1")
        reveal(app.staticTexts["session-set-0-0"], app)
        capture(app, "StrengthSets02_ActualSetsOrder")
        navigate("history", app)
        let row = app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'session-' AND label CONTAINS %@",
                "Synthetic set acceptance")
        ).firstMatch
        wait(row); let stableSession = row.identifier
        app.terminate(); app.launch(); navigate("history", app)
        XCTAssertEqual(app.buttons.matching(identifier: stableSession).count, 1)
        tap(app.buttons[stableSession], app)
        XCTAssertTrue(app.staticTexts["session-set-0-0"].label.contains("7–9 reps reported"))
        tap(app.buttons["correct-session"], app)
        XCTAssertEqual(app.textFields["set-range-upper-0-0"].value as? String, "9")
        tap(app.buttons["remove-set-0-1"], app)
        tap(app.buttons["save-workout"], app)
        wait(app.staticTexts["save-feedback"])
        XCTAssertEqual(app.staticTexts["session-version"].label, "Revision 2")
        XCTAssertFalse(app.staticTexts["session-set-0-1"].exists)
        reveal(app.staticTexts["session-set-0-0"], app)
        capture(app, "StrengthSets03_CorrectedRevision")
        navigate("history", app)
        XCTAssertEqual(app.buttons.matching(identifier: stableSession).count, 1)
    }

    @MainActor
    func testReportedRangeValidationKeepsDraftAndSavesOnlyAfterCorrection() throws {
        continueAfterFailure = false
        let app = launch()
        startCustom("Synthetic range correction", app)
        tap(app.buttons["add-set-0"], app)
        choose(.range, row: 0, app)
        type("10", into: app.textFields["set-range-lower-0-0"], app)
        type("8", into: app.textFields["set-range-upper-0-0"], app)
        tap(app.buttons["save-workout"], app)
        let error = app.descendants(matching: .any).matching(identifier: "save-error").firstMatch
        wait(error)
        XCTAssertTrue(error.isHittable, "The form should reveal the validation message.")
        XCTAssertFalse(app.staticTexts["save-feedback"].exists)
        reveal(app.textFields["set-range-upper-0-0"], app)
        XCTAssertEqual(app.textFields["set-range-upper-0-0"].value as? String, "8")
        replace("12", in: app.textFields["set-range-upper-0-0"], app)
        tap(app.buttons["save-workout"], app)
        wait(app.staticTexts["save-feedback"])
        XCTAssertEqual(app.staticTexts["session-version"].label, "Revision 1")
        XCTAssertTrue(app.staticTexts["session-set-0-0"].label.contains("10–12 reps reported"))
    }

    @MainActor
    func testCatalogChoiceAndUnknownsSurviveSetCorrectionWithoutLegacyBackfill() throws {
        continueAfterFailure = false
        let app = launch(); navigate("today", app)
        tap(app.buttons["log-workout"], app); tap(app.buttons["add-exercises"], app)
        tap(app.buttons["catalog-pick-seated-cable-row"], app);
        tap(app.buttons["catalog-confirm"], app)
        XCTAssertEqual(app.staticTexts["exercise-catalog-name-0"].label, "Seated Cable Row")
        tap(app.buttons["add-set-0"], app)
        assertBlank(app.textFields["set-load-0-0"])
        XCTAssertEqual(app.buttons["set-rep-mode-0-0"].value as? String, "Not recorded")
        tap(app.buttons["save-workout"], app); wait(app.staticTexts["save-feedback"])
        XCTAssertTrue(app.staticTexts["session-set-0-0"].label.contains("Reps not recorded"))
        tap(app.buttons["correct-session"], app)
        XCTAssertEqual(app.staticTexts["exercise-catalog-name-0"].label, "Seated Cable Row")
        assertBlank(app.textFields["set-load-0-0"])
        tap(app.buttons["remove-set-0-0"], app)
        tap(app.buttons["save-workout"], app); wait(app.staticTexts["save-feedback"])
        XCTAssertEqual(app.staticTexts["session-exercise-sets-status-0"].label, "No set records")
        XCTAssertEqual(app.staticTexts["saved-exercise-0"].label, "Seated Cable Row")
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private enum Mode { case exact, range }
    @MainActor private func choose(_ mode: Mode, row: Int, _ app: XCUIApplication) {
        tap(app.buttons["set-rep-mode-0-\(row)"], app)
        let id = "set-mode-\(mode == .exact ? "exact" : "range")-0-\(row)"
        let item =
            app.buttons[id].exists
            ? app.buttons[id]
            : app.buttons[mode == .exact ? "Exact reps" : "Reported range"].firstMatch
        wait(item); item.tap()
    }
    @MainActor private func launch() -> XCUIApplication {
        let app = XCUIApplication(); app.launchArguments = ["--ui-test-store", UUID().uuidString]
        app.launch(); return app
    }
    @MainActor private func startCustom(_ name: String, _ app: XCUIApplication) {
        navigate("today", app); tap(app.buttons["log-workout"], app)
        tap(app.buttons["add-exercises"], app); tap(app.buttons["catalog-custom"], app)
        type(name, into: app.textFields["exercise-name-0"], app)
    }
    @MainActor private func navigate(_ destination: String, _ app: XCUIApplication) {
        if app.buttons["back"].exists { tap(app.buttons["back"], app) }
        tap(app.buttons[destination], app)
    }
    @MainActor private func wait(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), element.description)
    }
    @MainActor private func reveal(_ element: XCUIElement, _ app: XCUIApplication) {
        if element.exists && element.isHittable { return }
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<7 { if element.exists && element.isHittable { return }; scroll.swipeUp() }
        for _ in 0..<7 { if element.exists && element.isHittable { return }; scroll.swipeDown() }
        XCTAssertTrue(element.exists && element.isHittable, "Unreachable element: \(element)")
    }
    @MainActor private func tap(_ element: XCUIElement, _ app: XCUIApplication) {
        reveal(element, app); element.tap()
    }
    @MainActor private func type(_ value: String, into field: XCUIElement, _ app: XCUIApplication) {
        tap(field, app); field.typeText(value); dismissKeyboard(app)
    }
    @MainActor private func replace(_ value: String, in field: XCUIElement, _ app: XCUIApplication)
    {
        tap(field, app); let count = (field.value as? String ?? "").count
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count) + value);
        dismissKeyboard(app)
    }
    @MainActor private func dismissKeyboard(_ app: XCUIApplication) {
        if app.buttons["keyboard-done"].exists { app.buttons["keyboard-done"].tap() }
    }
    @MainActor private func assertBlank(_ field: XCUIElement) {
        wait(field); let value = field.value as? String ?? ""
        XCTAssertTrue(
            value.isEmpty || value == field.placeholderValue,
            "Optional actual must not be supplied: \(value)")
    }
}
