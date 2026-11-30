import Foundation
import XCTest

final class PulseDemoUITests: XCTestCase {
    private let timeout: TimeInterval = 12

    @MainActor
    func testWorkoutsPersistThroughReviewCorrectionAndRelaunch() throws {
        continueAfterFailure = false

        let app = XCUIApplication()
        // A unique synthetic database for this run; retain the same key on relaunch.
        app.launchArguments = ["--ui-test-store", UUID().uuidString]
        app.launch()

        navigate(app, to: "today")
        waitFor(app.buttons["log-workout"])
        waitFor(app.buttons["review-workout"])
        attachScreenshot(app, named: "01 Today - fresh synthetic workouts")

        let manualExercise = "Acceptance Row"
        tap(app.buttons["log-workout"], in: app)
        addCustomExercise(in: app)
        let name = app.textFields["exercise-name-0"]
        waitFor(name)
        assertBlank(name)
        attachScreenshot(app, named: "02 Manual editor - optional recording")
        tap(name, in: app)
        name.typeText(manualExercise)
        dismissKeyboardIfAvailable(app)

        let exerciseDetails = app.buttons["exercise-details-0"]
        tap(exerciseDetails, in: app)
        let load = app.textFields["exercise-load-0"]
        let reps = app.textFields["exercise-reps-0"]
        reveal(load, in: app)
        reveal(reps, in: app)
        assertBlank(load)
        assertBlank(reps)
        tap(exerciseDetails, in: app)
        XCTAssertFalse(load.exists)
        XCTAssertFalse(reps.exists)
        tap(app.buttons["feeling-steady"], in: app)
        tap(app.buttons["save-workout"], in: app)
        waitFor(app.staticTexts["save-feedback"])
        assertDetail(
            app, source: "Manual", revision: 1,
            exercise: manualExercise, feeling: "Steady")
        let manualStart = identified(app, "session-start").label

        navigate(app, to: "history")
        let manualRow = historyRow(app, containing: manualExercise)
        let manualIdentifier = manualRow.identifier
        XCTAssertTrue(manualIdentifier.hasPrefix("session-"))
        assertSingleRow(app, identifier: manualIdentifier)

        app.terminate()
        app.launch()
        navigate(app, to: "history")
        assertSingleRow(app, identifier: manualIdentifier)
        tap(app.buttons[manualIdentifier], in: app)
        assertDetail(
            app, source: "Manual", revision: 1,
            exercise: manualExercise, feeling: "Steady")
        XCTAssertEqual(identified(app, "session-start").label, manualStart)

        tap(app.buttons["correct-session"], in: app)
        waitFor(app.textFields["exercise-name-0"])
        XCTAssertEqual(app.textFields["exercise-name-0"].value as? String, manualExercise)
        tap(app.buttons["feeling-hard"], in: app)
        tap(app.buttons["save-workout"], in: app)
        waitFor(app.staticTexts["save-feedback"])
        assertDetail(
            app, source: "Manual", revision: 2,
            exercise: manualExercise, feeling: "Hard")
        XCTAssertEqual(
            identified(app, "session-start").label, manualStart,
            "An effort correction must preserve the recorded start")

        navigate(app, to: "history")
        assertSingleRow(app, identifier: manualIdentifier)
        XCTAssertEqual(
            rows(app, containing: manualExercise).count, 1,
            "Correction must not create another history row")
        attachScreenshot(app, named: "03 History - corrected manual session")

        app.terminate()
        app.launch()
        navigate(app, to: "history")
        assertSingleRow(app, identifier: manualIdentifier)
        tap(app.buttons[manualIdentifier], in: app)
        assertDetail(
            app, source: "Manual", revision: 2,
            exercise: manualExercise, feeling: "Hard")
        XCTAssertEqual(identified(app, "session-start").label, manualStart)

        navigate(app, to: "today")
        tap(app.buttons["review-workout"], in: app)
        addCustomExercise(in: app)
        waitFor(app.textFields["exercise-name-0"])
        assertLabel(app, "session-source", equals: "Apple Watch")
        assertLabel(app, "session-duration", equals: "65 min")
        let watchStart = identified(app, "session-start").label
        let watchDuration = identified(app, "session-duration").label
        attachScreenshot(app, named: "04 Watch review - preserved imported summary")

        let watchExercise = "Watch Acceptance Row"
        let watchName = app.textFields["exercise-name-0"]
        assertBlank(watchName)
        tap(watchName, in: app)
        watchName.typeText(watchExercise)
        dismissKeyboardIfAvailable(app)
        tap(app.buttons["feeling-steady"], in: app)
        tap(app.buttons["save-workout"], in: app)
        waitFor(app.staticTexts["save-feedback"])
        assertDetail(
            app, source: "Apple Watch", revision: 2,
            exercise: watchExercise, feeling: "Steady")
        XCTAssertEqual(identified(app, "session-start").label, watchStart)
        XCTAssertEqual(identified(app, "session-duration").label, watchDuration)

        navigate(app, to: "history")
        let watchIdentifier = historyRow(app, containing: watchExercise).identifier
        XCTAssertNotEqual(watchIdentifier, manualIdentifier)
        assertSingleRow(app, identifier: watchIdentifier)
        assertSingleRow(app, identifier: manualIdentifier)

        app.terminate()
        app.launch()
        navigate(app, to: "history")
        assertSingleRow(app, identifier: watchIdentifier)
        assertSingleRow(app, identifier: manualIdentifier)
        XCTAssertEqual(
            rows(app, containing: watchExercise).count, 1,
            "Watch review must retain one history identity after relaunch")
        tap(app.buttons[watchIdentifier], in: app)
        assertDetail(
            app, source: "Apple Watch", revision: 2,
            exercise: watchExercise, feeling: "Steady")
        XCTAssertEqual(identified(app, "session-start").label, watchStart)
        XCTAssertEqual(identified(app, "session-duration").label, watchDuration)
        navigate(app, to: "history")
        attachScreenshot(app, named: "05 History - manual and Watch sessions after relaunch")
        // Durable command retries and transaction faults are exercised by the WorkoutLog CLI
        // acceptance suite; this native screen does not expose a retry command.
    }

    @MainActor
    private func waitFor(
        _ element: XCUIElement,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(
            element.waitForExistence(timeout: timeout),
            "Expected accessible element: \(element)", file: file, line: line)
    }

    @MainActor
    private func identified(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        waitFor(element)
        return element
    }

    @MainActor
    private func reveal(
        _ element: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if element.exists && element.isHittable { return }
        let scroll = app.scrollViews["workout-editor-scroll"]
        if scroll.exists {
            for _ in 0..<6 {
                if element.exists && element.isHittable { return }
                scroll.swipeUp()
            }
        }
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [ready], timeout: timeout), .completed,
            "Element did not become hittable: \(element)", file: file, line: line)
    }

    @MainActor
    private func tap(
        _ element: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        reveal(element, in: app, file: file, line: line)
        element.tap()
    }

    @MainActor
    private func navigate(_ app: XCUIApplication, to identifier: String) {
        let back = app.buttons["back"]
        if back.exists { tap(back, in: app) }
        tap(app.buttons[identifier], in: app)
    }

    @MainActor
    private func addCustomExercise(in app: XCUIApplication) {
        tap(app.buttons["add-exercises"], in: app)
        tap(app.buttons["catalog-custom"], in: app)
    }

    @MainActor
    private func dismissKeyboardIfAvailable(_ app: XCUIApplication) {
        let toolbarDone = app.buttons["keyboard-done"]
        if toolbarDone.exists {
            tap(toolbarDone, in: app)
        } else {
            let keyboardDone = app.keyboards.buttons["Done"]
            if keyboardDone.exists { tap(keyboardDone, in: app) }
        }
    }

    @MainActor
    private func assertBlank(
        _ element: XCUIElement,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        waitFor(element, file: file, line: line)
        let value = element.value as? String ?? ""
        XCTAssertTrue(
            value.isEmpty || value == element.placeholderValue,
            "Optional input must be blank, not a supplied quantity: \(value)", file: file,
            line: line)
    }

    @MainActor
    private func rows(_ app: XCUIApplication, containing exercise: String) -> XCUIElementQuery {
        app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "session-", exercise))
    }

    @MainActor
    private func historyRow(_ app: XCUIApplication, containing exercise: String) -> XCUIElement {
        let row = rows(app, containing: exercise).firstMatch
        waitFor(row)
        return row
    }

    @MainActor
    private func assertSingleRow(_ app: XCUIApplication, identifier: String) {
        let matches = app.buttons.matching(identifier: identifier)
        waitFor(matches.firstMatch)
        XCTAssertEqual(matches.count, 1, "Expected exactly one row for the saved identity")
    }

    @MainActor
    private func assertLabel(_ app: XCUIApplication, _ identifier: String, equals value: String) {
        let element = identified(app, identifier)
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", value),
            object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expected], timeout: timeout), .completed,
            "Expected \(identifier) to read \(value), received \(element.label)")
    }

    @MainActor
    private func assertDetail(
        _ app: XCUIApplication, source: String, revision: Int,
        exercise: String, feeling: String
    ) {
        _ = identified(app, "session-detail")
        assertLabel(app, "session-source", equals: source)
        assertLabel(app, "session-version", equals: "Revision \(revision)")
        assertLabel(app, "session-feeling", equals: feeling)
        waitFor(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", exercise)).firstMatch)
    }

    @MainActor
    private func attachScreenshot(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
