import XCTest

/// Run on a newly created simulator with the unmodified PulseDemo installed alongside PulsePersonal.
@MainActor
final class PersonalJourneyUITests: XCTestCase {
    private let app = XCUIApplication()
    private let sunday = "2026-11-23T06:30:00Z"  // Sunday 23:30 in Mazatlán
    private let monday = "2026-11-23T16:00:00Z"

    private func launch(_ instant: String) {
        app.launchEnvironment["PULSE_PERSONAL_NOW"] = instant
        app.launchEnvironment["PULSE_PERSONAL_TIME_ZONE"] = "America/Mazatlan"
        app.launch()
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        // Lists build rows as they scroll into view.
        if !element.waitForExistence(timeout: 5) {
            for _ in 0..<5 where !element.exists { app.swipeUp() }
        }
        XCTAssertTrue(element.waitForExistence(timeout: 8), file: file, line: line)
        if !element.isHittable {
            for _ in 0..<4 where !element.isHittable { app.swipeUp() }
            for _ in 0..<5 where !element.isHittable { app.swipeDown() }
        }
        XCTAssertTrue(element.isHittable, file: file, line: line)
        element.tap()
    }

    private func tab(_ title: String) { tap(app.tabBars.buttons[title]) }

    /// Today's summary sits above the entries: scroll down to a text, then back to the top.
    private func assertShown(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.staticTexts[text]
        for _ in 0..<4 where !element.exists { app.swipeUp() }
        XCTAssertTrue(element.exists, file: file, line: line)
        for _ in 0..<3 { app.swipeDown() }
    }

    private func capture(_ name: String, from application: XCUIApplication? = nil) {
        let attachment = XCTAttachment(screenshot: (application ?? app).screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private var rows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "personal.workout."))
    }

    private func assertMetric(
        _ id: String, _ count: Int, file: StaticString = #filePath, line: UInt = #line
    ) {
        let field = item("personal.week" + id)
        XCTAssertTrue(field.waitForExistence(timeout: 5), file: file, line: line)
        let parts =
            [field.label, field.value as? String ?? ""]
            + field.staticTexts.allElementsBoundByIndex.map(\.label)
        let units = parts.joined(separator: " ").split(whereSeparator: { !$0.isNumber })
        XCTAssertEqual(Set(units.map(String.init)), [String(count)], file: file, line: line)
    }

    private func selectExercise(query: String, id: String) {
        let field = app.textFields["catalog-search"]
        if app.buttons["catalog-clear-search"].exists { tap(app.buttons["catalog-clear-search"]) }
        tap(field)
        field.typeText(query)
        if app.buttons["keyboard-done"].exists { tap(app.buttons["keyboard-done"]) }
        tap(app.buttons["catalog-pick-" + id])
    }

    private func demoHistory() -> [String] {
        let demo = XCUIApplication(bundleIdentifier: "org.pulseproject.demo")
        demo.launch()
        XCTAssertTrue(demo.staticTexts["sample-log-context"].waitForExistence(timeout: 8))
        if demo.buttons["workout-destination-menu"].exists {
            demo.buttons["workout-destination-menu"].tap()
        }
        demo.buttons["history"].tap()
        let entries = demo.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "session-"))
        XCTAssertTrue(entries.firstMatch.waitForExistence(timeout: 8))
        capture("demo-seeded-history", from: demo)
        let history = entries.allElementsBoundByIndex.map { $0.identifier + "|" + $0.label }
        demo.terminate()
        return history
    }

    func testOrdinaryLaunchUsesLiveSimulatorDayAndZone() {
        continueAfterFailure = false
        app.launch()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        XCTAssertTrue(item("personal.day").waitForExistence(timeout: 8))
        XCTAssertEqual(item("personal.zone").label, TimeZone.current.identifier)
        XCTAssertEqual(item("personal.day").label, formatter.string(from: Date()))
        capture("personal-live-device-day")
    }

    func testPersonalJournalAcrossMondayAndRelaunch() throws {
        continueAfterFailure = false
        let originalDemo = demoHistory()
        launch(sunday)
        XCTAssertEqual(item("personal.day").label, "2026-11-22")
        XCTAssertEqual(item("personal.zone").label, "America/Mazatlan")
        assertShown("No entries today.")
        capture("personal-empty-sunday")
        tab("History")
        XCTAssertTrue(app.staticTexts["No workouts yet."].exists)
        tab("Today")
        tap(item("personal.addWorkout"))
        tap(item("personal.exercise"))
        tap(app.buttons["catalog-all"])
        selectExercise(query: "Seated Cable Row", id: "seated-cable-row")
        selectExercise(query: "Lat Pulldown", id: "lat-pulldown")
        tap(app.buttons["catalog-confirm"])
        tap(item("personal.save"))
        tab("History")
        XCTAssertEqual(rows.count, 1)
        let identity = rows.firstMatch.identifier
        let session = app.buttons[identity]
        for name in ["2026-11-22", "Seated Cable Row", "Lat Pulldown"] {
            XCTAssertTrue(session.label.contains(name), session.label)
        }
        app.terminate()
        launch(monday)
        XCTAssertEqual(item("personal.day").label, "2026-11-23")
        assertShown("No entries today.")
        tap(item("personal.addWeight"))
        let weight = app.textFields["personal.weight"]
        tap(weight)
        weight.typeText("70")
        tap(item("personal.save"))
        tap(item("personal.addCheckIn"))
        tap(app.buttons["3"])
        tap(item("personal.save"))
        tab("Week")
        XCTAssertEqual(item("personal.weekRange").label, "2026-11-23 – 2026-11-29")
        assertMetric("Workouts", 0)
        assertMetric("Weights", 1)
        assertMetric("Mornings", 1)
        capture("personal-current-week")
        tap(app.buttons["Previous week"])
        XCTAssertEqual(item("personal.weekRange").label, "2026-11-16 – 2026-11-22")
        assertMetric("Workouts", 1)
        assertMetric("Weights", 0)
        assertMetric("Mornings", 0)
        tap(session)
        correctWorkout()
        app.terminate()
        launch(monday)
        tab("History")
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(session.label.contains("34 min"), session.label)
        XCTAssertTrue(session.label.contains("Revision 2"), session.label)
        XCTAssertTrue(session.label.contains("2026-11-22"), session.label)
        XCTAssertTrue(session.label.contains("Seated Cable Row"), session.label)
        XCTAssertTrue(session.label.contains("Lat Pulldown"), session.label)
        let correctedLabel = session.label
        tap(session)
        let save = item("personal.save")
        if save.isEnabled { tap(save) }
        app.terminate()
        launch(monday)
        tab("Week")
        tap(app.buttons["Previous week"])
        assertMetric("Workouts", 1)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(session.label, correctedLabel)
        capture("personal-corrected-previous-week")
        app.terminate()
        XCTAssertEqual(demoHistory(), originalDemo)
    }

    private func correctWorkout() {
        tap(item("personal.duration"))
        item("personal.duration").typeText("34")
        tap(item("personal.save"))
    }
}
