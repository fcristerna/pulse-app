import XCTest

/// Apple Health review and Data health with the generated reader. The simulator runner gives this
/// suite a fresh Personal app container.
@MainActor
final class PersonalHealthUITests: XCTestCase {
    private let app = XCUIApplication()
    private let evening = "2026-12-09T03:00:00Z"  // Tuesday, December 8, 20:00 in Mazatlán

    private func launch() {
        app.launchEnvironment["PULSE_PERSONAL_NOW"] = evening
        app.launchEnvironment["PULSE_PERSONAL_TIME_ZONE"] = "America/Mazatlan"
        app.launchEnvironment["PULSE_PERSONAL_HEALTH"] = "synthetic"
        app.launch()
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Lists build rows as they scroll into view; Today's summary pushes Apple Health below the fold.
    private func find(_ element: XCUIElement) {
        if !element.waitForExistence(timeout: 5) {
            for _ in 0..<5 where !element.exists { app.swipeUp() }
        }
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        find(element)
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
        find(element)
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

    func testImportedWorkoutsWaitForReviewAndDataHealthExplainsEachMetric() throws {
        launch()

        // Opening Pulse syncs the generated reader. Five workouts wait for review; none counts yet.
        waitFor(item("personal.health.open"), toContain: "up to date")
        waitFor(item("personal.health.review"), toContain: "5 workouts")
        capture("health-today")
        tap(app.tabBars.buttons["Week"])
        waitFor(item("personal.weekWorkouts"), toContain: "0")
        tap(app.tabBars.buttons["Today"])

        // Review the most recent strength session; its exact source duration is shown.
        tap(item("personal.health.review"))
        let strength = app.buttons.matching(
            NSPredicate(
                format:
                    "identifier BEGINSWITH 'personal.health.pending.' AND label CONTAINS 'Strength'"
            )
        ).firstMatch
        tap(strength)
        waitFor(item("personal.health.duration"), toContain: "1 h 0 min 5.25 s")
        capture("health-review-form")
        tap(item("personal.save"))
        XCTAssertTrue(app.navigationBars["Review workouts"].waitForExistence(timeout: 10))

        // A workout from before the 30-day window waits apart and is optional.
        waitFor(item("personal.health.older"), toContain: "1")
        tap(item("personal.health.older"))
        XCTAssertTrue(app.navigationBars["Older workouts"].waitForExistence(timeout: 10))
        let older = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'personal.health.olderPending.'"))
        XCTAssertTrue(older.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(older.count, 1)
        XCTAssertTrue(older.firstMatch.label.contains("Run"), older.firstMatch.label)
        capture("health-older")
        tap(older.firstMatch)
        XCTAssertTrue(item("personal.save").waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()
        tap(app.navigationBars.buttons.element(boundBy: 0))
        XCTAssertTrue(app.navigationBars["Review workouts"].waitForExistence(timeout: 10))
        tap(app.navigationBars.buttons.element(boundBy: 0))
        waitFor(item("personal.health.review"), toContain: "4 workouts")

        // The confirmed workout appears once in History and counts in this week.
        tap(app.tabBars.buttons["History"])
        let confirmed = app.buttons.matching(
            NSPredicate(
                format:
                    "identifier BEGINSWITH 'personal.workout.' AND label CONTAINS 'From Apple Health'"
            )
        ).firstMatch
        XCTAssertTrue(confirmed.waitForExistence(timeout: 10))
        XCTAssertEqual(
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'personal.workout.'"))
                .count, 1)
        tap(app.tabBars.buttons["Week"])
        waitFor(item("personal.weekWorkouts"), toContain: "1")

        // Data health reports every metric with its status, records and next step.
        tap(app.tabBars.buttons["Today"])
        tap(item("personal.health.open"))
        for family in ["workout", "restingHeartRate", "hrvSDNN", "vo2Max"] {
            waitFor(item("personal.health.feed." + family), toContain: "up to date")
        }
        capture("health-data-health")
        // Daily metrics and sleep report each group with how many metrics have data.
        let sleepGroup = item("personal.health.group.sleep")
        for _ in 0..<6 where !(sleepGroup.exists && sleepGroup.isHittable) { app.swipeUp() }
        waitFor(sleepGroup, toContain: "Up to date")
        waitFor(sleepGroup, toContain: "metrics with data")
        capture("health-metric-groups")
        for _ in 0..<6
        where
            !(item("personal.health.syncNow").exists && item("personal.health.syncNow").isHittable)
        { app.swipeDown() }
        tap(item("personal.health.syncNow"))
        waitFor(item("personal.health.feed.restingHeartRate"), toContain: "up to date")
        tap(item("personal.health.feed.restingHeartRate"))
        XCTAssertTrue(
            app.staticTexts["Recent syncs"].waitForExistence(timeout: 10)
                || app.otherElements["Recent syncs"].waitForExistence(timeout: 2))
        capture("health-feed-detail")
    }
}
