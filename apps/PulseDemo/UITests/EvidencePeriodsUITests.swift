import XCTest

final class EvidencePeriodsUITests: XCTestCase {
    @MainActor
    func testSelectedPeriodsReadStoredEvidenceAcrossCalendarYears() {
        continueAfterFailure = false
        let app = launch()
        openConditioning(app)
        tap(app.buttons["evidence-periods"], in: app)
        let cardio = app.buttons["evidence-period-family-vo2Max"]
        expectLabel(cardio, contains: "No observations saved")
        expectLabel(
            element("evidence-period-completeness", in: app), contains: "completeness is unknown")
        snap("Periods 01 - readable period with no saved observations", in: app)
        tap(app.buttons["back"], in: app)

        readInitialSamples(app)
        tap(app.buttons["evidence-periods"], in: app)
        expectLabel(cardio, contains: "3 saved observations")
        snap("Periods 02 - thirty days of stored observations", in: app)
        choosePeriod("7 days", in: app)
        expectLabel(cardio, contains: "No observations saved")
        choosePeriod("365 days", in: app)
        expectLabel(cardio, contains: "3 saved observations")
        expectLabel(element("evidence-period-dates", in: app), contains: "2034")
        expectLabel(element("evidence-period-dates", in: app), contains: "2035")
        snap("Periods 03 - year window with source coverage unknown", in: app)
        tap(cardio, in: app)
        expectLabel(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "41.5")).firstMatch,
            contains: "41.5")
        expectLabel(
            app.staticTexts.containing(
                NSPredicate(format: "label CONTAINS %@", "Synthetic Apple Watch evidence")
            ).firstMatch,
            contains: "Synthetic Apple Watch evidence")
        tap(app.buttons["evidence-period-detail-done"], in: app)
        expectLabel(cardio, contains: "3 saved observations")
    }

    @MainActor
    func testLargestDarkTextKeepsDailyTotalAndZeroEvidenceReachable() {
        continueAfterFailure = false
        let app = launch(["--ui-test-dark", "--ui-test-accessibility-text"])
        openConditioning(app)
        readInitialSamples(app)
        tap(app.buttons["evidence-periods"], in: app)
        let steps = app.buttons["evidence-period-family-dailySteps"]
        expectLabel(steps, contains: "3 saved observations")
        tap(steps, in: app)
        let zero = app.staticTexts["1 observed zero total"]
        XCTAssertTrue(zero.waitForExistence(timeout: 10))
        reveal(zero, in: app)
        XCTAssertTrue(app.staticTexts["2 known daily totals · 1 unavailable"].exists)
        XCTAssertTrue(app.buttons["evidence-period-detail-done"].isHittable)
        snap("Periods A11y 01 - zero and unavailable daily totals", in: app)
        tap(app.buttons["evidence-period-detail-done"], in: app)
        XCTAssertTrue(app.buttons["back"].isHittable)
    }

    @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString, "--ui-test-empty-log"] + extra
        app.launch()
        return app
    }

    @MainActor private func openConditioning(_ app: XCUIApplication) {
        let menu = app.buttons["workout-destination-menu"]
        if menu.exists { tap(menu, in: app) }
        tap(app.buttons["conditioning"], in: app)
    }

    @MainActor private func readInitialSamples(_ app: XCUIApplication) {
        tap(app.buttons["sources-coverage"], in: app)
        tap(app.buttons["read-sample-evidence"], in: app)
        expectLabel(
            element("evidence-refresh-result", in: app), contains: "Sample refresh complete")
        tap(app.buttons["back"], in: app)
    }

    @MainActor private func choosePeriod(_ title: String, in app: XCUIApplication) {
        tap(element("evidence-period-picker", in: app), in: app)
        tap(
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title))
                .firstMatch, in: app)
    }

    @MainActor private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func expectLabel(
        _ target: XCUIElement, contains text: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label CONTAINS %@", text),
            object: target)
        XCTAssertEqual(
            XCTWaiter.wait(for: [ready], timeout: 12), .completed, "Missing label \(text)",
            file: file, line: line)
    }

    @MainActor private func reveal(
        _ target: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let states = [
            "evidence-period-scroll", "evidence-period-detail-scroll", "evidence-sources-scroll",
            "workout-log-scroll",
        ]
        let scroll =
            states.map { app.scrollViews[$0] }.first { $0.exists && $0.isHittable }
            ?? app.scrollViews.firstMatch
        if scroll.exists {
            for _ in 0..<14 {
                if target.exists && target.isHittable { return }
                if target.exists && target.frame.midY < scroll.frame.midY {
                    scroll.swipeDown()
                } else {
                    scroll.swipeUp()
                }
            }
        }
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"),
            object: target)
        XCTAssertEqual(
            XCTWaiter.wait(for: [ready], timeout: 10), .completed, "Unreachable \(target)",
            file: file, line: line)
    }

    @MainActor private func tap(
        _ target: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if !target.exists || !target.isHittable { reveal(target, in: app, file: file, line: line) }
        target.tap()
    }

    @MainActor private func snap(_ name: String, in app: XCUIApplication) {
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }
}
