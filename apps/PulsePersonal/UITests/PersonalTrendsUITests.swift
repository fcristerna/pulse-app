import XCTest

/// Trends with the generated Health reader and seeded journal entries, in light and dark appearance.
/// The simulator runner gives this suite a fresh Personal app container.
@MainActor
final class PersonalTrendsUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(_ appearance: String) {
        app.launchEnvironment["PULSE_PERSONAL_NOW"] = "2026-12-09T03:00:00Z"  // Tuesday, December 8, 20:00 in Mazatlán
        app.launchEnvironment["PULSE_PERSONAL_TIME_ZONE"] = "America/Mazatlan"
        app.launchEnvironment["PULSE_PERSONAL_HEALTH"] = "synthetic"
        app.launchEnvironment["PULSE_PERSONAL_SEED"] = "trends"
        app.launchEnvironment["PULSE_PERSONAL_APPEARANCE"] = appearance
        app.launch()
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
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
        XCTAssertTrue(element.waitForExistence(timeout: timeout), file: file, line: line)
        let deadline = Date().addingTimeInterval(timeout)
        while !text(element).localizedCaseInsensitiveContains(fragment) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(
            text(element).localizedCaseInsensitiveContains(fragment),
            "Expected “\(fragment)” in “\(text(element))”", file: file, line: line)
    }

    private func reveal(_ element: XCUIElement) {
        for _ in 0..<6 where !(element.exists && element.isHittable) { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        settle()
    }

    /// Lets list momentum stop; a tap during deceleration only stops the scroll.
    private func settle() { RunLoop.current.run(until: Date().addingTimeInterval(1.2)) }

    /// Simulator setup notifications can cover the top of the screen; wait for them to leave.
    private func waitForBanners() {
        let banner = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .descendants(matching: .any).matching(identifier: "NotificationShortLookView")
            .firstMatch
        let deadline = Date().addingTimeInterval(12)
        while banner.exists && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
    }

    private func capture(_ name: String) {
        waitForBanners()
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openTrends() {
        let tab = app.tabBars.buttons["Trends"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    private func open(_ element: XCUIElement, title: String) {
        reveal(element)
        element.tap()
        XCTAssertTrue(
            app.navigationBars[title].waitForExistence(timeout: 10), "Expected the \(title) screen")
    }

    private func back() {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        settle()
    }

    /// Segments read W, M, 6M and Y on screen; VoiceOver and tests use their full names.
    private func range(_ name: String) {
        let button = item("personal.metric.range").buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        settle()
    }

    func testTodaySummaryOpensMetrics() throws {
        launch("light")
        waitFor(item("personal.today.sleep"), toContain: "min")
        waitFor(item("personal.today.recovery"), toContain: "usual range")
        waitFor(item("personal.today.movement"), toContain: "steps")
        waitFor(item("personal.today.plan"), toContain: "Plan")
        capture("today-light")
        item("personal.today.sleep").tap()
        XCTAssertTrue(app.navigationBars["Time asleep"].waitForExistence(timeout: 10))
        capture("today-sleep-detail")
        reveal(app.staticTexts["Last night"])
        XCTAssertTrue(app.staticTexts["Deep"].exists)
        capture("today-sleep-night")
    }

    func testTrendsShowFavoritesAndEveryGroup() throws {
        launch("light")
        openTrends()
        waitFor(item("personal.trends.status"), toContain: "up to date")
        waitFor(item("personal.favorite.sleep.asleep"), toContain: "Last night")
        waitFor(item("personal.favorite.heart.resting"), toContain: "usual range")
        capture("trends-light-favorites")
        reveal(item("personal.favorite.day.steps"))
        waitFor(item("personal.favorite.day.steps"), toContain: "Daily average")

        // Every group with data, Pulse's own cards inside their groups, empty metrics hidden.
        for id in [
            "personal.metric.sleep.bedtime", "personal.metric.heart.range",
            "personal.trends.energy",
            "personal.trends.training", "personal.metric.workout.effort",
            "personal.metric.day.activeEnergy",
            "personal.metric.walk.speed", "personal.metric.body.weight",
            "personal.metric.light.daylight",
        ] {
            reveal(item(id))
        }
        capture("trends-light-groups")
        XCTAssertFalse(
            item("personal.metric.workout.contact").exists, "A metric without data stays hidden")
        XCTAssertFalse(
            item("personal.metric.sound.headphones").exists, "A metric without data stays hidden")
    }

    func testMetricDetailPeriodsValuesAndFavorites() throws {
        launch("light")
        openTrends()
        open(item("personal.favorite.day.steps"), title: "Steps")
        waitFor(item("personal.metric.change"), toContain: "7 days before")
        capture("detail-steps-week")
        range("Month"); capture("detail-steps-month")
        range("6 months"); capture("detail-steps-6-months")
        range("Year"); capture("detail-steps-year")

        reveal(item("personal.metric.info"))
        item("personal.metric.info").tap()
        XCTAssertTrue(
            app.staticTexts["Each value"].waitForExistence(timeout: 5)
                || app.otherElements["Each value"].waitForExistence(timeout: 2))
        capture("detail-steps-info")
        app.buttons["Done"].tap()
        settle()

        reveal(item("personal.metric.values"))
        item("personal.metric.values").tap()
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'steps'")).firstMatch
                .waitForExistence(timeout: 10))
        capture("detail-steps-values")
        back()

        // Removing a favorite takes its card off Trends; the metric stays in its group.
        let star = item("personal.metric.favorite")
        XCTAssertEqual(star.label, "Remove from favorites")
        star.tap()
        XCTAssertEqual(star.label, "Add to favorites")
        back()
        XCTAssertFalse(item("personal.favorite.day.steps").waitForExistence(timeout: 3))
        open(item("personal.metric.day.steps"), title: "Steps")
        item("personal.metric.favorite").tap()
        back()
    }

    func testSleepHeartAndSparseDetails() throws {
        launch("light")
        openTrends()
        open(item("personal.favorite.sleep.asleep"), title: "Time asleep")
        XCTAssertTrue(app.staticTexts["Deep"].waitForExistence(timeout: 10))
        capture("detail-sleep-stages")
        back()
        open(item("personal.metric.sleep.bedtime"), title: "Fell asleep")
        capture("detail-sleep-schedule")
        range("6 months"); capture("detail-sleep-schedule-6-months")
        back()
        open(item("personal.metric.heart.range"), title: "Heart rate")
        XCTAssertTrue(app.staticTexts["Highest reading"].waitForExistence(timeout: 5))
        capture("detail-heart-range")
        back()
        open(item("personal.metric.body.weight"), title: "Weight from Health")
        XCTAssertTrue(item("personal.metric.chart").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Latest"].exists)
        capture("detail-weight-sparse")
    }

    func testTrendsInDarkAppearance() throws {
        launch("dark")
        waitFor(item("personal.today.sleep"), toContain: "min")
        capture("today-dark")
        openTrends()
        waitFor(item("personal.trends.status"), toContain: "up to date")
        capture("trends-dark-favorites")
        open(item("personal.favorite.sleep.asleep"), title: "Time asleep")
        capture("detail-dark-sleep-stages")
        back()
        open(item("personal.metric.sleep.bedtime"), title: "Fell asleep")
        capture("detail-dark-sleep-schedule")
        back()
        open(item("personal.trends.energy"), title: "Morning energy")
        capture("trends-dark-energy-detail")
    }
}
