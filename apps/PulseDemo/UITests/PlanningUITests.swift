import Foundation
import XCTest

final class PlanningUITests: XCTestCase {
    private let timeout: TimeInterval = 8
    private let strengthID = "pulse-demo.plan.2035-02-19.strength.1"
    private let hybridID = "pulse-demo.plan.2035-02-19.hybrid.1"

    @MainActor
    func testMorningAvailabilityAcceptMoveAndActualLogSurviveRelaunch() throws {
        continueAfterFailure = false
        let app = launch()
        openPlanning(app)
        addMorningWindow(day: "2035-02-19", in: app)
        screenshot(app, "Planning 01 - same-day morning availability in the sample week")
        tap(app.buttons["generate-plan"], in: app)
        waitFor(app.buttons["accept-plan-" + strengthID])
        reveal(element(app, "suggestion-" + strengthID), in: app)
        screenshot(app, "Planning 02 - grounded Push option before acceptance")
        tap(app.buttons["accept-plan-" + strengthID], in: app)
        assertLabel(element(app, "plan-status-" + strengthID), "Planned")
        XCTAssertTrue(element(app, "plan-time-" + strengthID).label.contains("09:00–10:30"))

        // A new free day changes availability without moving the accepted plan.
        addMorningWindow(day: "2035-02-21", in: app)
        XCTAssertTrue(element(app, "plan-time-" + strengthID).label.contains("Monday"))
        tap(app.buttons["move-plan-" + strengthID], in: app)
        chooseDay("2035-02-21", in: app)
        tap(app.buttons["availability-morning"], in: app)
        tap(app.buttons["availability-save"], in: app)
        waitUntilGone(app.buttons["availability-save"])
        XCTAssertTrue(element(app, "plan-time-" + strengthID).label.contains("Wednesday"))
        XCTAssertTrue(element(app, "plan-time-" + strengthID).label.contains("09:00–10:30"))
        reveal(element(app, "plan-time-" + strengthID), in: app)
        screenshot(app, "Planning 03 - moved accepted plan keeps its identity")
        tap(app.buttons["back"], in: app)
        waitFor(app.buttons["log-plan-" + strengthID])
        screenshot(app, "Planning 04 - Today offers the accepted plan and manual logging")

        tap(app.buttons["log-plan-" + strengthID], in: app)
        let duration = app.textFields["workout-duration"]
        if duration.exists { assertBlank(duration) }
        XCTAssertFalse(
            app.textFields["exercise-name-0"].exists,
            "A plan must not prefill unreported actual exercises")
        tap(app.buttons["add-exercises"], in: app)
        tap(app.buttons["catalog-favorites"], in: app)
        tap(app.buttons["catalog-pick-goblet-squat"], in: app)
        tap(app.buttons["catalog-confirm"], in: app)
        tap(app.buttons["feeling-steady"], in: app)
        tap(app.buttons["save-workout"], in: app)
        waitFor(element(app, "save-feedback"))
        assertLabel(element(app, "session-duration"), "Not recorded")
        assertLabel(element(app, "saved-exercise-0"), "Goblet Squat")
        assertLabel(element(app, "session-exercise-load-0"), "Load not recorded")
        assertLabel(element(app, "session-exercise-reps-0"), "Reps not recorded")
        navigate(app, to: "history")
        let rows = sessionRows(app)
        waitFor(rows.firstMatch)
        XCTAssertEqual(rows.count, 1, "The actual log is the single completed workout")
        let workoutID = rows.firstMatch.identifier

        app.terminate()
        app.launch()
        openPlanning(app)
        assertLabel(element(app, "plan-status-" + strengthID), "Completed")
        XCTAssertFalse(app.buttons["log-plan-" + strengthID].exists)
        XCTAssertFalse(app.buttons["move-plan-" + strengthID].exists)
        assertLabel(
            element(app, "plan-actual-duration-" + strengthID), "Actual duration: Not recorded")
        assertLabel(element(app, "next-strength-focus"), "Next strength session: Pull")
        reveal(element(app, "plan-actual-duration-" + strengthID), in: app)
        screenshot(app, "Planning 05 - planned timing beside the actual logged result")
        tap(app.buttons["back"], in: app)
        navigate(app, to: "history")
        waitFor(app.buttons[workoutID])
        XCTAssertEqual(sessionRows(app).count, 1)
        tap(app.buttons[workoutID], in: app)
        assertLabel(element(app, "session-duration"), "Not recorded")
    }

    @MainActor
    func testCancelPlanDoesNotRecordAWorkoutAndManualLogRemainsAvailable() throws {
        continueAfterFailure = false
        let app = launch()
        openPlanning(app)
        tap(app.buttons["generate-plan"], in: app)
        tap(app.buttons["accept-plan-" + hybridID], in: app)
        tap(app.buttons["cancel-plan-" + hybridID], in: app)
        let dialog = app.sheets["Cancel this plan?"]
        waitFor(dialog)
        let confirm = dialog.buttons.matching(identifier: "confirm-cancel-plan").firstMatch
        tap(confirm, in: app)
        assertLabel(element(app, "plan-status-" + hybridID), "Cancelled")
        XCTAssertFalse(app.buttons["log-plan-" + hybridID].exists)
        XCTAssertFalse(app.buttons["move-plan-" + hybridID].exists)
        app.terminate()
        app.launch()
        openPlanning(app)
        assertLabel(element(app, "plan-status-" + hybridID), "Cancelled")
        tap(app.buttons["back"], in: app)
        navigate(app, to: "history")
        XCTAssertEqual(sessionRows(app).count, 0, "A cancelled plan is not an actual workout")
        navigate(app, to: "today")
        tap(app.buttons["log-workout"], in: app)
        waitFor(app.buttons["save-workout"])
        waitFor(app.buttons["add-exercises"])
    }

    @MainActor
    func testIntentCountsCanChangeBeforeGeneratingOptions() throws {
        continueAfterFailure = false
        let app = launch()
        openPlanning(app)
        let walk = app.staticTexts["request-walk-count"]
        reveal(walk, in: app)
        XCTAssertEqual(walk.value as? String, "0")
        tap(app.buttons["request-walk-increase"], in: app)
        XCTAssertEqual(walk.value as? String, "1")
        tap(app.buttons["generate-plan"], in: app)
        let walkID = "pulse-demo.plan.2035-02-19.walk.1"
        waitFor(app.buttons["accept-plan-" + walkID])
        XCTAssertFalse(
            app.buttons["log-plan-" + walkID].exists,
            "A suggestion has not been accepted as a plan")
    }

    @MainActor
    func testDarkLargestTextKeepsManualAvailabilityAndActionsReachable() throws {
        continueAfterFailure = false
        let app = launch(extra: ["--ui-test-dark", "--ui-test-accessibility-text"])
        openPlanning(app)
        tap(app.buttons["add-availability"], in: app)
        waitFor(app.datePickers["availability-start"])
        waitFor(app.datePickers["availability-end"])
        screenshot(app, "Planning A11y 01 - dark availability with labelled native time controls")
        tap(app.buttons["availability-morning"], in: app)
        assertLabel(element(app, "availability-window-summary"), "09:00–10:30")
        XCTAssertTrue(app.buttons["availability-save"].isHittable)
        XCTAssertGreaterThanOrEqual(app.buttons["availability-save"].frame.height, 52)
        tap(app.buttons["availability-save"], in: app)
        waitUntilGone(app.buttons["availability-save"])
        tap(app.buttons["generate-plan"], in: app)
        reveal(element(app, "suggestion-" + strengthID), in: app)
        screenshot(app, "Planning A11y 02 - dark suggested plan at largest accessibility text")
        tap(app.buttons["accept-plan-" + strengthID], in: app)
        reveal(app.buttons["log-plan-" + strengthID], in: app)
        screenshot(app, "Planning A11y 03 - accepted plan has a reachable Log action")
    }

    @MainActor private func launch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString, "--ui-test-empty-log"] + extra
        app.launch()
        waitFor(app.buttons["training-plan"])
        return app
    }

    @MainActor private func openPlanning(_ app: XCUIApplication) {
        navigate(app, to: "today")
        tap(app.buttons["training-plan"], in: app)
        waitFor(app.buttons["add-availability"])
    }

    @MainActor private func addMorningWindow(day: String, in app: XCUIApplication) {
        tap(app.buttons["add-availability"], in: app)
        chooseDay(day, in: app)
        tap(app.buttons["availability-morning"], in: app)
        assertLabel(element(app, "availability-window-summary"), "09:00–10:30")
        tap(app.buttons["availability-save"], in: app)
        waitUntilGone(app.buttons["availability-save"])
    }

    @MainActor private func chooseDay(_ day: String, in app: XCUIApplication) {
        tap(app.buttons["availability-day"], in: app)
        tap(app.buttons["availability-day-" + day], in: app)
    }

    @MainActor private func navigate(_ app: XCUIApplication, to id: String) {
        if app.buttons["back"].exists { tap(app.buttons["back"], in: app) }
        if !app.buttons[id].isHittable, app.buttons["workout-destination-menu"].exists {
            tap(app.buttons["workout-destination-menu"], in: app)
        }
        tap(app.buttons[id], in: app)
    }

    @MainActor private func sessionRows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "session-"))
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

    @MainActor private func waitUntilGone(_ element: XCUIElement) {
        if !element.exists { return }
        let closed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: timeout), .completed)
    }

    @MainActor private func reveal(
        _ element: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if element.exists && element.isHittable { return }
        let ids = [
            "availability-editor-scroll", "catalog-scroll", "training-plan-scroll",
            "workout-editor-scroll",
            "session-detail-scroll", "workout-log-scroll",
        ]
        let scroll =
            ids.map { app.scrollViews[$0] }.first { $0.exists && $0.isHittable }
            ?? app.scrollViews.firstMatch
        if scroll.exists {
            for _ in 0..<16 {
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

    @MainActor private func assertBlank(_ field: XCUIElement) {
        let value = field.value as? String ?? ""
        XCTAssertTrue(value.isEmpty || value == field.placeholderValue)
    }

    @MainActor private func screenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
    }
}
