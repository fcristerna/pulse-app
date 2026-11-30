import XCTest

/// The simulator runner gives this suite a fresh Personal app container.
@MainActor
final class PersonalPlanningUITests: XCTestCase {
    private let app = XCUIApplication()
    private let beforeClass = "2026-12-07T15:00:00Z"  // Monday 08:00, Mazatlán
    private let trainingTime = "2026-12-07T16:05:00Z"  // Same Monday 09:05, Mazatlán

    private func launch(at date: String) {
        app.launchEnvironment["PULSE_PERSONAL_NOW"] = date
        app.launchEnvironment["PULSE_PERSONAL_TIME_ZONE"] = "America/Mazatlan"
        app.launch()
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func rowQuery(_ prefix: String) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        if !element.isHittable {
            for _ in 0..<4 where !element.isHittable { app.swipeUp() }
            for _ in 0..<5 where !element.isHittable { app.swipeDown() }
        }
        XCTAssertTrue(element.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(element.isHittable, file: file, line: line)
        element.tap()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func showWeek() { tap(app.tabBars.buttons["Week"]) }

    private func assertOneWorkout(file: StaticString = #filePath, line: UInt = #line) {
        let field = item("personal.weekWorkouts")
        XCTAssertTrue(field.waitForExistence(timeout: 5), file: file, line: line)
        let labels =
            [field.label, field.value as? String ?? ""]
            + field.staticTexts.allElementsBoundByIndex.map(\.label)
        let numbers = labels.joined(separator: " ").split { !$0.isNumber }.map(String.init)
        XCTAssertEqual(Set(numbers), ["1"], file: file, line: line)
    }

    private func assertLocalTime(
        _ subject: String, twentyFourHour: String, twelveHour: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let display = subject.lowercased().replacingOccurrences(of: "\u{202f}", with: " ")
        let twentyFour =
            "(?<![0-9])0?" + NSRegularExpression.escapedPattern(for: twentyFourHour)
            + "(?![0-9]|\\s*[ap]m)"
        let twelve =
            "(?<![0-9])0?" + NSRegularExpression.escapedPattern(for: twelveHour) + "(?![a-z0-9])"
        XCTAssertNotNil(
            display.range(of: twentyFour + "|" + twelve, options: .regularExpression),
            subject, file: file, line: line)
    }

    func testCancelledClassFreesSlotAndCompletedPlanKeepsOneTwoExerciseWorkout() throws {
        continueAfterFailure = false
        launch(at: beforeClass)
        XCTAssertEqual(item("personal.day").label, "2026-12-07")
        showWeek()
        XCTAssertEqual(rowQuery("personal.plan.").count, 0)
        tap(item("personal.schedule"))
        tap(item("personal.saveAvailability"))
        tap(item("personal.addClass"))
        let cancel = rowQuery("personal.cancelClass.").firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        tap(item("personal.propose"))
        let proposed = item("personal.proposedTime")
        XCTAssertTrue(proposed.waitForExistence(timeout: 5))
        assertLocalTime(proposed.label, twentyFourHour: "10:00", twelveHour: "10:00 am")
        XCTAssertEqual(rowQuery("personal.schedulePlan.").count, 0)
        XCTAssertTrue(item("personal.accept").exists)
        capture("planning-class-blocks-slot")
        tap(cancel)
        tap(item("personal.propose"))
        XCTAssertTrue(item("personal.accept").waitForExistence(timeout: 5))
        assertLocalTime(proposed.label, twentyFourHour: "9:00", twelveHour: "9:00 am")
        XCTAssertEqual(rowQuery("personal.schedulePlan.").count, 0)
        capture("planning-proposed-slot")
        tap(item("personal.accept"))
        XCTAssertTrue(rowQuery("personal.schedulePlan.").firstMatch.waitForExistence(timeout: 5))
        app.terminate()

        launch(at: trainingTime)
        showWeek()
        let plans = rowQuery("personal.plan.")
        XCTAssertEqual(plans.count, 1)
        let plan = plans.firstMatch
        let planID = plan.identifier
        assertLocalTime(plan.label, twentyFourHour: "9:00", twelveHour: "9:00 am")
        tap(plan)
        tap(item("personal.startPlanned"))
        tap(item("personal.exercise"))
        let squat = app.buttons["catalog-pick-goblet-squat"]
        let row = app.buttons["catalog-pick-seated-cable-row"]
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        tap(squat)
        tap(row)
        XCTAssertEqual(squat.value as? String, "Selected")
        XCTAssertEqual(row.value as? String, "Selected")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertEqual(app.buttons["catalog-confirm"].label, "Add 2 exercises")
        capture("planning-two-catalog-exercises")
        tap(app.buttons["catalog-confirm"])
        tap(item("personal.save"))
        app.terminate()

        launch(at: trainingTime)
        showWeek()
        XCTAssertEqual(item("personal.weekRange").label, "2026-12-07 – 2026-12-13")
        assertOneWorkout()
        XCTAssertEqual(plans.count, 1)
        XCTAssertEqual(plans.firstMatch.identifier, planID)
        XCTAssertEqual(
            rowQuery("personal.workout.").count, 0,
            "A workout linked from the completed plan must not appear a second time in Week.")
        let completed = plans.firstMatch.label
        for value in ["Completed", "Goblet Squat", "Seated Cable Row"] {
            XCTAssertTrue(completed.localizedCaseInsensitiveContains(value), completed)
        }
        assertLocalTime(plans.firstMatch.label, twentyFourHour: "9:00", twelveHour: "9:00 am")
        assertLocalTime(completed, twentyFourHour: "9:05", twelveHour: "9:05 am")
        capture("planning-completed-week")
        tap(plans.firstMatch)
        XCTAssertFalse(item("personal.startPlanned").exists)
        tap(item("personal.openLinkedWorkout"))
        for name in ["Goblet Squat", "Seated Cable Row"] {
            XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5))
        }
        capture("planning-linked-workout")
        app.terminate()

        launch(at: trainingTime)
        tap(app.tabBars.buttons["History"])
        let history = rowQuery("personal.workout.")
        XCTAssertEqual(history.count, 1)
        let label = history.firstMatch.label
        for value in ["2026-12-07", "Goblet Squat", "Seated Cable Row"] {
            XCTAssertTrue(label.contains(value), label)
        }
        assertLocalTime(label, twentyFourHour: "9:05", twelveHour: "9:05 am")
    }
}
