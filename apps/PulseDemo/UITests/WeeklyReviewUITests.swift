import Foundation
import XCTest

final class WeeklyReviewUITests: XCTestCase {
    private let timeout: TimeInterval = 8

    @MainActor
    func testJoinedWeekOpensExactWorkoutPlanAndMorningEvidence() throws {
        continueAfterFailure = false
        let app = launch(extra: ["--ui-test-weekly-fixture"])
        openReview(app)
        assertLabel(element(app, "weekly-horizon"), "Through Thursday, Feb 22")
        waitFor(app.buttons["weekly-highlight-pendingWorkouts"])
        waitFor(app.buttons["weekly-highlight-elapsedUnlinkedPlans"])
        screenshot(app, "Weekly 01 - workflow follow-ups separate from recorded evidence")
        assertJoinedCounts(app)
        reveal(element(app, "weekly-workout-count"), in: app)
        screenshot(app, "Weekly 02 - actual training and ordinary diary coverage")
        tap(app.buttons["weekly-day-2035-02-19"], in: app)
        assertLabel(element(app, "weekly-day-title"), "Monday, Feb 19")
        tap(app.buttons["weekly-workout-demo-workout-strength"], in: app)
        assertLabel(element(app, "weekly-source-id"), "demo-workout-strength")
        assertLabel(element(app, "weekly-source-status"), "Recorded workout")
        assertLabel(element(app, "weekly-source-duration"), "45 min")
        assertLabel(element(app, "weekly-source-origin"), "Manual entry")
        XCTAssertTrue(element(app, "weekly-source-start").label.contains("10:05"))
        assertLabel(element(app, "weekly-source-exercise-0"), "Dumbbell Bench Press")
        screenshot(app, "Weekly 03 - exact recorded workout with manual provenance")
        tap(app.buttons["weekly-plan-demo-plan-strength"], in: app)
        assertLabel(element(app, "weekly-source-id"), "demo-plan-strength")
        assertLabel(element(app, "weekly-source-status"), "Linked to recorded workout")
        XCTAssertTrue(element(app, "weekly-source-start").label.contains("10:00"))
        XCTAssertTrue(element(app, "weekly-source-end").label.contains("11:00"))
        screenshot(app, "Weekly 04 - planned timing stays distinct from actual start")
        tap(app.buttons["back"], in: app)
        assertLabel(element(app, "weekly-source-id"), "demo-workout-strength")
        tap(app.buttons["back"], in: app)
        tap(app.buttons["weekly-diary-2035-02-19"], in: app)
        assertLabel(element(app, "weekly-source-day"), "Monday, Feb 19")
        assertLabel(element(app, "weekly-source-energy"), "Energy 3 / 5 · Moderate")
        XCTAssertTrue(element(app, "weekly-source-bedtime").label.contains("Feb 18"))
        XCTAssertTrue(element(app, "weekly-source-wake").label.contains("Feb 19"))
        screenshot(app, "Weekly 05 - ordinary morning self-report with optional estimates")
        tap(app.buttons["back"], in: app)
        tap(app.buttons["back"], in: app)

        tap(app.buttons["weekly-highlight-pendingWorkouts"], in: app)
        tap(app.buttons["weekly-workout-demo-workout-pending"], in: app)
        assertLabel(element(app, "weekly-source-status"), "Awaiting workout confirmation")
        assertLabel(element(app, "weekly-source-source-id"), "demo-watch-sample")
        assertLabel(element(app, "weekly-source-origin"), "Apple Watch sample")
        tap(app.buttons["back"], in: app)
        tap(app.buttons["back"], in: app)
        tap(app.buttons["weekly-day-2035-02-23"], in: app)
        XCTAssertFalse(app.buttons["weekly-diary-2035-02-23"].exists)
        tap(app.buttons["weekly-plan-demo-plan-future"], in: app)
        assertLabel(element(app, "weekly-source-status"), "Scheduled")
        app.terminate()
        app.launch()
        openReview(app)
        assertJoinedCounts(app)
    }

    @MainActor
    func testUnavailableDiaryRemainsDistinctFromEmptyTraining() throws {
        continueAfterFailure = false
        let app = launch(extra: ["--ui-test-empty-log", "--ui-test-weekly-diary-unavailable"])
        openReview(app)
        assertLabel(element(app, "weekly-workout-count"), "0 recorded workouts")
        waitFor(element(app, "weekly-diary-unavailable"))
        XCTAssertFalse(
            app.descendants(matching: .any).matching(identifier: "weekly-diary-count").firstMatch
                .exists)
        assertLabel(
            element(app, "weekly-highlights-empty"), "No follow-ups from available records.")
        reveal(element(app, "weekly-diary-unavailable"), in: app)
        screenshot(app, "Weekly 06 - unavailable diary is not a zero or a rest inference")
        tap(app.buttons["weekly-day-2035-02-20"], in: app)
        waitFor(app.staticTexts["No workout recorded for this date."])
        waitFor(app.staticTexts["Morning check-ins unavailable"])
        XCTAssertFalse(app.buttons["weekly-diary-2035-02-20"].exists)
    }

    @MainActor
    func testDarkLargestTextKeepsWeekAndInlineEvidenceReachable() throws {
        continueAfterFailure = false
        let app = launch(extra: [
            "--ui-test-weekly-fixture", "--ui-test-dark", "--ui-test-accessibility-text",
        ])
        openReview(app)
        let item = app.buttons["weekly-highlight-pendingWorkouts"]
        reveal(item, in: app)
        XCTAssertLessThanOrEqual(item.frame.maxX, app.frame.maxX + 1)
        XCTAssertGreaterThanOrEqual(item.frame.minX, app.frame.minX - 1)
        screenshot(app, "Weekly A11y 01 - dark workflow priorities at largest text")
        tap(app.buttons["weekly-day-2035-02-21"], in: app)
        assertLabel(element(app, "weekly-day-title"), "Wednesday, Feb 21")
        screenshot(app, "Weekly A11y 02 - dated training and morning sources")
        tap(app.buttons["weekly-workout-demo-workout-walk"], in: app)
        assertLabel(element(app, "weekly-source-title"), "Walk")
        assertLabel(element(app, "weekly-source-duration"), "25 min")
        XCTAssertTrue(element(app, "weekly-source-start").label.contains("07:30"))
        XCTAssertTrue(app.buttons["back"].isHittable)
        screenshot(app, "Weekly A11y 03 - exact source fact with reachable Back")
        tap(app.buttons["back"], in: app)
        assertLabel(element(app, "weekly-day-title"), "Wednesday, Feb 21")
        tap(app.buttons["back"], in: app)
        waitFor(app.buttons["weekly-day-2035-02-19"])
    }

    @MainActor private func launch(extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString] + extra
        app.launch()
        waitFor(app.buttons["weekly-review"])
        return app
    }

    @MainActor private func openReview(_ app: XCUIApplication) {
        tap(app.buttons["weekly-review"], in: app)
        waitFor(element(app, "weekly-horizon"))
    }

    @MainActor private func assertJoinedCounts(_ app: XCUIApplication) {
        assertLabel(element(app, "weekly-workout-count"), "2 recorded workouts")
        assertLabel(element(app, "weekly-pending-count"), "1 workout waiting for confirmation")
        assertLabel(element(app, "weekly-known-duration"), "70 min with recorded duration")
        assertLabel(element(app, "weekly-linked-plan-count"), "1 plan linked to a recorded workout")
        assertLabel(element(app, "weekly-unlinked-plan-count"), "1 plan without a linked workout")
        assertLabel(
            element(app, "weekly-scheduled-plan-count"), "1 plan scheduled after this horizon")
        assertLabel(element(app, "weekly-diary-count"), "2 of 4 morning check-ins recorded")
        assertLabel(element(app, "weekly-diary-missing"), "2 mornings not reported")
    }

    @MainActor private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let result = app.descendants(matching: .any).matching(identifier: id).firstMatch
        waitFor(result)
        return result
    }

    @MainActor private func waitFor(
        _ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line
    ) {
        if element.exists { return }
        XCTAssertTrue(
            element.waitForExistence(timeout: timeout), "Missing \(element)", file: file, line: line
        )
    }

    @MainActor private func reveal(
        _ element: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if element.exists && element.isHittable { return }
        let ids = ["weekly-review-scroll", "workout-log-scroll"]
        let scroll =
            ids.map { app.scrollViews[$0] }.first { $0.exists && $0.isHittable }
            ?? app.scrollViews.firstMatch
        if scroll.exists {
            for _ in 0..<18 {
                if element.exists && element.isHittable { return }
                if element.exists && element.frame.midY < scroll.frame.midY {
                    scroll.swipeDown()
                } else {
                    scroll.swipeUp()
                }
            }
        }
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [ready], timeout: timeout), .completed,
            "Unreachable \(element)", file: file, line: line)
    }

    @MainActor private func tap(
        _ element: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        reveal(element, in: app, file: file, line: line)
        element.tap()
    }

    @MainActor private func assertLabel(
        _ element: XCUIElement, _ text: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        waitFor(element, file: file, line: line)
        if element.label == text { return }
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", text), object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expected], timeout: timeout), .completed,
            "Expected \(text), got \(element.label)", file: file, line: line)
    }

    @MainActor private func screenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
    }
}
