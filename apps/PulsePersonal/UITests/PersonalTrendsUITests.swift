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

    func testTrendsSummarizeRecoveryTrainingEnergyAndFitness() throws {
        launch("light")
        openTrends()
        waitFor(item("personal.trends.status"), toContain: "up to date")
        waitFor(item("personal.trends.restingHeartRate"), toContain: "usual range")
        waitFor(item("personal.trends.hrv"), toContain: "usual range")
        capture("trends-light-top")

        reveal(item("personal.trends.fitness"))
        waitFor(item("personal.trends.training"), toContain: "min")
        waitFor(item("personal.trends.energy"), toContain: "of 5")
        waitFor(item("personal.trends.fitness"), toContain: "mL/kg/min")
        capture("trends-light-bottom")

        item("personal.trends.training").tap()
        XCTAssertTrue(app.navigationBars["Training volume"].waitForExistence(timeout: 10))
        capture("trends-light-training-detail")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.swipeDown(); app.swipeDown()
        settle()
        item("personal.trends.restingHeartRate").tap()
        XCTAssertTrue(app.navigationBars["Resting heart rate"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["How it’s calculated"].waitForExistence(timeout: 5))
        capture("trends-light-recovery-detail")
    }

    func testTrendsInDarkAppearance() throws {
        launch("dark")
        openTrends()
        waitFor(item("personal.trends.status"), toContain: "up to date")
        capture("trends-dark-top")
        reveal(item("personal.trends.fitness"))
        capture("trends-dark-bottom")
        item("personal.trends.energy").tap()
        XCTAssertTrue(app.navigationBars["Morning energy"].waitForExistence(timeout: 10))
        capture("trends-dark-energy-detail")
    }
}
