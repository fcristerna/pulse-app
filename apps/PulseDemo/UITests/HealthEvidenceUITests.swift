import Foundation
import XCTest

final class HealthEvidenceUITests: XCTestCase {
    private let timeout: TimeInterval = 8

    @MainActor
    func testConditioningReconcilesReplayLateReplacementAndDeletion() throws {
        continueAfterFailure = false
        let app = launchSample()
        conditioning(app)
        waitFor(element(app, "conditioning-empty"))
        tap(app.buttons["sources-coverage"], in: app)
        read("initial", in: app)
        tap(app.buttons["back"], in: app)
        assertConditioning(app, latest: "41.5", count: 3)
        waitFor(element(app, "conditioning-chart"))
        screenshot(app, "Evidence 01 - three dated Cardio Fitness estimates")

        tap(app.buttons["evidence-sample-vo2-b"], in: app)
        assertLabel(element(app, "evidence-detail-value"), "40 mL/kg/min")
        XCTAssertFalse(element(app, "evidence-detail-source").label.isEmpty)
        XCTAssertTrue(element(app, "evidence-detail-recorded").label.contains("2035-02-10"))
        XCTAssertTrue(element(app, "evidence-detail-received").label.contains("2035-02-22"))
        screenshot(app, "Evidence 02 - estimate source and separate received date")
        tap(app.buttons["evidence-detail-done"], in: app)

        tap(app.buttons["sources-coverage"], in: app)
        read("replay", in: app)
        reveal(element(app, "evidence-refresh-result"), in: app)
        screenshot(app, "Evidence 03 - replay receipt without duplicate observations")
        tap(app.buttons["back"], in: app)
        assertConditioning(app, latest: "41.5", count: 3)
        tap(app.buttons["sources-coverage"], in: app)
        read("late-replacement", in: app)
        tap(app.buttons["back"], in: app)
        assertConditioning(app, latest: "41.5", count: 4)
        XCTAssertFalse(app.buttons["evidence-sample-vo2-b"].exists)
        waitFor(app.buttons["evidence-sample-vo2-d"])
        screenshot(app, "Evidence 04 - late arrival and replacement on the same date window")
        tap(app.buttons["evidence-sample-vo2-b2"], in: app)
        assertLabel(element(app, "evidence-detail-value"), "40.6 mL/kg/min")
        assertLabel(element(app, "evidence-detail-replacement"), "Updated by source")
        screenshot(app, "Evidence 05 - explicit source replacement")
        tap(app.buttons["evidence-detail-done"], in: app)
        tap(app.buttons["sources-coverage"], in: app)
        read("delete-latest", in: app)
        tap(app.buttons["back"], in: app)
        assertConditioning(app, latest: "40.6", count: 3)
        XCTAssertFalse(app.buttons["evidence-sample-vo2-c"].exists)
        screenshot(app, "Evidence 06 - newest deletion updates latest and keeps the time axis")

        app.terminate()
        app.launch()
        conditioning(app)
        assertConditioning(app, latest: "40.6", count: 3)
        tap(app.buttons["sources-coverage"], in: app)
        read("replay", in: app)
        tap(app.buttons["back"], in: app)
        assertConditioning(app, latest: "40.6", count: 3)
        XCTAssertFalse(
            app.buttons["evidence-sample-vo2-c"].exists,
            "Replaying an accepted old page must not revive a deleted estimate")
    }

    @MainActor
    func testCoveragePreservesDataAcrossPartialEmptyUnavailableAndStaleReads() throws {
        continueAfterFailure = false
        let app = launchSample()
        conditioning(app)
        tap(app.buttons["sources-coverage"], in: app)
        read("initial", in: app)
        let counts = [
            "workout": "1 workout", "vo2Max": "3 estimates", "heartRate": "3 samples",
            "restingHeartRate": "1 estimate", "hrvSDNN": "2 samples",
            "dailySteps": "2 daily totals · 1 unknown",
        ]
        for (family, count) in counts {
            assertLabel(element(app, "evidence-count-" + family), count)
        }
        tap(app.buttons["evidence-family-dailySteps"], in: app)
        tap(app.buttons["evidence-sample-steps-2035-02-19-zero"], in: app)
        assertLabel(element(app, "evidence-detail-value"), "0 steps")
        tap(app.buttons["evidence-detail-done"], in: app)
        tap(app.buttons["evidence-sample-steps-2035-02-20-unknown"], in: app)
        assertLabel(element(app, "evidence-detail-value"), "Daily total unavailable")
        tap(app.buttons["evidence-detail-done"], in: app)
        tap(app.buttons["evidence-family-done"], in: app)
        reveal(app.buttons["evidence-family-workout"], in: app)
        screenshot(app, "Evidence 07 - six evidence families with coverage and dates")
        read("partial", in: app)
        assertLabel(element(app, "evidence-count-heartRate"), "4 samples")
        assertLabel(element(app, "evidence-count-vo2Max"), "3 estimates")
        waitFor(element(app, "evidence-outcome-vo2-1"))
        reveal(element(app, "evidence-refresh-result"), in: app)
        screenshot(app, "Evidence 08 - failed Cardio Fitness read retains prior observations")
        read("unavailable", in: app)
        assertLabel(element(app, "evidence-count-vo2Max"), "3 estimates")
        read("stale-clock", in: app)
        tap(app.buttons["back"], in: app)
        assertConditioning(app, latest: "41.5", count: 3)
        XCTAssertTrue(
            element(app, "conditioning-read-status").label.contains(
                "Showing samples from the last successful refresh"))

        // The empty page follows the declared VO₂ lifecycle checkpoint.
        tap(app.buttons["sources-coverage"], in: app)
        read("late-replacement", in: app)
        read("delete-latest", in: app)
        read("empty", in: app)
        XCTAssertTrue(
            element(app, "evidence-refresh-summary").label.contains(
                "does not confirm Health access"))
        tap(app.buttons["back"], in: app)
        assertConditioning(app, latest: "40.6", count: 3)
        tap(app.buttons["today"], in: app)
        waitFor(app.buttons["log-workout"])
        waitFor(app.buttons["review-workout"])
    }

    @MainActor
    func testExactWorkoutTimingSurvivesReviewCorrectionAndRelaunch() throws {
        continueAfterFailure = false
        let app = launchSample()
        conditioning(app)
        tap(app.buttons["sources-coverage"], in: app)
        read("initial", in: app)
        tap(app.buttons["back"], in: app)
        tap(app.buttons["today"], in: app)
        let review = app.buttons["review-workout"]
        let today = app.scrollViews["workout-log-scroll"]
        waitFor(review)
        for _ in 0..<6 {
            if today.frame.insetBy(dx: 0, dy: 8).contains(review.frame) { break }
            if review.frame.midY < today.frame.midY { today.swipeDown() } else { today.swipeUp() }
        }
        XCTAssertTrue(today.frame.insetBy(dx: 0, dy: 8).contains(review.frame))
        tap(review, in: app)
        waitFor(app.scrollViews["workout-editor-scroll"])
        assertExactTiming(app)
        screenshot(app, "Evidence 09 - exact active duration differs from elapsed interval")
        tap(app.buttons["feeling-steady"], in: app)
        tap(app.buttons["save-workout"], in: app)
        waitFor(element(app, "save-feedback"))
        assertExactTiming(app)
        tap(app.buttons["correct-session"], in: app)
        tap(app.buttons["feeling-hard"], in: app)
        tap(app.buttons["save-workout"], in: app)
        waitFor(element(app, "save-feedback"))
        assertExactTiming(app)
        tap(app.buttons["back"], in: app)
        tap(app.buttons["history"], in: app)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "session-"))
        waitFor(rows.firstMatch)
        XCTAssertEqual(rows.count, 1)
        let id = rows.firstMatch.identifier
        app.terminate()
        app.launch()
        tap(app.buttons["history"], in: app)
        tap(app.buttons[id], in: app)
        assertExactTiming(app)
        assertLabel(element(app, "session-version"), "Revision 3")
        assertLabel(element(app, "session-feeling"), "Hard")
    }

    @MainActor
    func testDarkLargestTextKeepsEvidenceAndActionsReachable() throws {
        continueAfterFailure = false
        let app = launchSample(extra: ["--ui-test-dark", "--ui-test-accessibility-text"])
        conditioning(app)
        tap(app.buttons["sources-coverage"], in: app)
        read("initial", in: app)
        let action = app.buttons["read-sample-evidence"]
        XCTAssertTrue(action.isHittable)
        XCTAssertGreaterThanOrEqual(action.frame.height, 52)
        screenshot(app, "Evidence A11y 01 - dark Sources with largest accessibility text")
        tap(app.buttons["back"], in: app)
        assertConditioning(app, latest: "41.5", count: 3)
        let scroll = app.scrollViews["workout-log-scroll"]
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.80)).press(
            forDuration: 0.12,
            thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.42)),
            withVelocity: .slow, thenHoldForDuration: 0.2)
        waitFor(element(app, "conditioning-chart"))
        screenshot(app, "Evidence A11y 02 - dark dated plot at largest text")
        tap(app.buttons["evidence-sample-vo2-a"], in: app)
        reveal(element(app, "evidence-detail-source"), in: app)
        screenshot(app, "Evidence A11y 03 - readable source evidence and Done action")
        XCTAssertTrue(app.buttons["evidence-detail-done"].isHittable)
    }

    @MainActor private func launchSample(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString, "--ui-test-empty-log"] + extra
        app.launch()
        if extra.contains("--ui-test-accessibility-text") {
            waitFor(app.buttons["workout-destination-menu"])
        } else {
            waitFor(app.buttons["conditioning"])
        }
        return app
    }

    @MainActor private func conditioning(_ app: XCUIApplication) {
        let menu = app.buttons["workout-destination-menu"]
        if menu.exists { tap(menu, in: app) }
        tap(app.buttons["conditioning"], in: app)
    }

    @MainActor private func read(_ scenario: String, in app: XCUIApplication) {
        let titles = [
            "initial": "Initial read", "replay": "Replay initial pages",
            "late-replacement": "Late sample and source updates",
            "delete-latest": "Remove latest estimate",
            "empty": "Completed empty read", "unavailable": "Sources unavailable",
            "partial": "Partial refresh", "stale-clock": "Advance sample clock 25 hours",
        ]
        tap(app.buttons["evidence-scenario-menu"], in: app)
        tap(app.buttons["evidence-scenario-" + scenario], in: app)
        tap(app.buttons["read-sample-evidence"], in: app)
        assertLabel(element(app, "evidence-result-scenario"), titles[scenario]!)
        let results = [
            "replay": "Page already processed", "empty": "No new samples",
            "unavailable": "Sample source unavailable", "partial": "Some sources need attention",
            "stale-clock": "Sample clock advanced",
        ]
        assertLabel(
            element(app, "evidence-refresh-result"), results[scenario] ?? "Sample refresh complete")
    }

    @MainActor private func assertConditioning(_ app: XCUIApplication, latest: String, count: Int) {
        assertLabel(element(app, "conditioning-latest-value"), latest)
        assertLabel(element(app, "conditioning-sample-count"), "\(count) estimates in this period")
    }

    @MainActor private func assertExactTiming(_ app: XCUIApplication) {
        func visibleFact(_ id: String) -> XCUIElement {
            let fact = app.descendants(matching: .any).matching(identifier: id).firstMatch
            reveal(fact, in: app)
            return fact
        }
        assertLabel(visibleFact("session-exact-active-duration"), "3,901.25 s")
        assertLabel(visibleFact("session-elapsed-duration"), "3,960 s")
        XCTAssertTrue(visibleFact("session-exact-start").label.contains("10:00:00.125"))
        XCTAssertTrue(visibleFact("session-exact-end").label.contains("11:06:00.125"))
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
        let ids = [
            "evidence-detail-scroll", "evidence-family-scroll", "evidence-sources-scroll",
            "workout-editor-scroll", "session-detail-scroll", "workout-log-scroll",
        ]
        let scroll =
            ids.map { app.scrollViews[$0] }.first { $0.exists && $0.isHittable }
            ?? app.scrollViews.firstMatch
        if scroll.exists {
            for _ in 0..<12 {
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
