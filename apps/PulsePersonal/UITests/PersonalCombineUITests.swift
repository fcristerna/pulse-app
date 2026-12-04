import XCTest

/// One walk recorded by two apps, with the generated reader. The simulator runner gives this
/// suite a fresh Personal app container.
@MainActor
final class PersonalCombineUITests: XCTestCase {
    private let app = XCUIApplication()
    private let evening = "2026-12-09T03:00:00Z"  // Tuesday, December 8, 20:00 in Mazatlán

    private func launch(twoApps: Bool = false) {
        if twoApps { app.launchEnvironment["PULSE_PERSONAL_TWO_APPS"] = "1" }
        app.launchEnvironment["PULSE_PERSONAL_NOW"] = evening
        app.launchEnvironment["PULSE_PERSONAL_TIME_ZONE"] = "America/Mazatlan"
        app.launchEnvironment["PULSE_PERSONAL_HEALTH"] = "synthetic"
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
        XCTAssertTrue(element.waitForExistence(timeout: 10), file: file, line: line)
        if !element.isHittable {
            for _ in 0..<4 where !element.isHittable { app.swipeUp() }
            for _ in 0..<5 where !element.isHittable { app.swipeDown() }
        }
        XCTAssertTrue(element.isHittable, file: file, line: line)
        element.tap()
    }

    private func text(_ element: XCUIElement) -> String {
        ([element.label, element.value as? String ?? ""]
            + element.staticTexts.allElementsBoundByIndex.map(\.label))
            .joined(separator: " ")
    }

    private func waitFor(
        _ element: XCUIElement, toContain fragment: String, timeout: TimeInterval = 15,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        // Today's summary pushes Apple Health below the fold.
        if !element.waitForExistence(timeout: 5) {
            for _ in 0..<5 where !element.exists { app.swipeUp() }
        }
        XCTAssertTrue(element.waitForExistence(timeout: timeout), file: file, line: line)
        let deadline = Date().addingTimeInterval(timeout)
        while !text(element).localizedCaseInsensitiveContains(fragment) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(
            text(element).localizedCaseInsensitiveContains(fragment),
            "Expected “\(fragment)” in “\(text(element))”", file: file, line: line)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testTwoRecordingsOfOneWalkCombineAndCountOnce() throws {
        launch(twoApps: true)
        waitFor(item("personal.health.review"), toContain: "6 workouts")
        tap(item("personal.health.review"))
        let copy = app.buttons.matching(
            NSPredicate(
                format:
                    "identifier BEGINSWITH 'personal.health.pending.' AND label CONTAINS 'Route Recorder'"
            )
        ).firstMatch
        tap(copy)
        XCTAssertTrue(item("personal.health.combine").waitForExistence(timeout: 10))
        capture("combine-form")

        // Saving without an answer asks whether the two recordings are one workout.
        tap(item("personal.save"))
        let combine = app.buttons["Combine and count once"]
        XCTAssertTrue(combine.waitForExistence(timeout: 10))
        capture("combine-question")
        combine.tap()
        XCTAssertTrue(app.navigationBars["Review workouts"].waitForExistence(timeout: 10))
        for _ in 0..<5 where !item("personal.health.undo").exists { app.swipeUp() }
        XCTAssertTrue(item("personal.health.undo").waitForExistence(timeout: 10))
        tap(app.navigationBars.buttons.element(boundBy: 0))
        waitFor(item("personal.health.review"), toContain: "4 workouts")

        // One workout in History, with each total from the app that has it.
        tap(app.tabBars.buttons["History"])
        let rows = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'personal.workout.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(rows.count, 1)
        for fragment in ["96 kcal", "102 bpm", "1.64 km", "Apple Workout and Route Recorder"] {
            XCTAssertTrue(rows.firstMatch.label.contains(fragment), rows.firstMatch.label)
        }
        capture("combined-history")
        rows.firstMatch.tap()
        waitFor(item("personal.health.fact.distance"), toContain: "Route Recorder")
        waitFor(item("personal.health.fact.energy"), toContain: "Apple Workout")
        capture("combined-detail")
        app.buttons["Cancel"].tap()
        tap(app.tabBars.buttons["Week"])
        waitFor(item("personal.weekWorkouts"), toContain: "1")

        // Undo returns the copy to review.
        tap(app.tabBars.buttons["Today"])
        tap(item("personal.health.review"))
        tap(item("personal.health.undo"))
        tap(app.navigationBars.buttons.element(boundBy: 0))
        waitFor(item("personal.health.review"), toContain: "5 workouts")
    }
}
