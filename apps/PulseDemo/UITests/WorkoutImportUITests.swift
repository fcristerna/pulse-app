import Foundation
import XCTest

final class WorkoutImportUITests: XCTestCase {
    private let timeout: TimeInterval = 8

    @MainActor
    func testImportTwiceReviewAndRelaunchKeepsOneSampleIdentity() throws {
        continueAfterFailure = false
        let app = launchEmptyLog()
        waitFor(app.buttons["log-workout"])
        XCTAssertEqual(app.buttons.matching(identifier: "review-workout").count, 0)
        openImport(app)
        assertLabel(identified(app, "sample-import-context"), "Sample data only")
        assertValue(app.buttons["sample-scenario-stairs-walking"], "Selected")
        screenshot(app, "Import 01 - explicit synthetic sample choices")

        runImport(app, added: 2, repeated: 0, rejected: 0)
        assertLabel(identified(app, "sample-import-result"), "Import complete")
        waitFor(identified(app, "sample-import-last-read"))
        reveal(identified(app, "sample-import-result"), in: app)
        screenshot(app, "Import 02 - two workouts added for review")

        runImport(app, added: 0, repeated: 2, rejected: 0)
        let latestRead = identified(app, "sample-import-last-read").label
        reveal(identified(app, "sample-import-result"), in: app)
        screenshot(app, "Import 03 - repeated read adds no duplicate sessions")
        tap(app.buttons["sample-import-today"], in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "review-workout").count, 2)
        let stairs = inbox(app, sample: 1)
        let walking = inbox(app, sample: 2)
        waitFor(stairs)
        waitFor(walking)
        XCTAssertEqual(
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "session-")).count,
            0)

        openReview(stairs, in: app)
        assertLabel(identified(app, "session-source"), "Apple Watch")
        let originalStart = identified(app, "session-start").label
        let originalDuration = identified(app, "session-duration").label
        XCTAssertNotEqual(originalDuration, "Not recorded")
        XCTAssertFalse(
            app.textFields["exercise-name-0"].exists,
            "A returned workout must not invent exercise-level details")
        tap(app.buttons["feeling-steady"], in: app)
        tap(app.buttons["save-workout"], in: app)
        waitFor(identified(app, "save-feedback"))
        assertLabel(identified(app, "session-version"), "Revision 2")
        assertLabel(identified(app, "session-start"), originalStart)
        assertLabel(identified(app, "session-duration"), originalDuration)

        navigate(app, to: "history")
        let rowID = "session-" + sampleSessionID(1)
        waitFor(app.buttons[rowID])
        XCTAssertEqual(app.buttons.matching(identifier: rowID).count, 1)
        XCTAssertTrue(app.buttons[rowID].label.contains("Apple Watch"))
        screenshot(app, "Import 04 - reviewed sample retains Watch provenance")
        app.terminate()
        app.launch()
        navigate(app, to: "history")
        waitFor(app.buttons[rowID])
        XCTAssertEqual(app.buttons.matching(identifier: rowID).count, 1)
        tap(app.buttons[rowID], in: app)
        assertLabel(identified(app, "session-source"), "Apple Watch")
        assertLabel(identified(app, "session-version"), "Revision 2")
        assertLabel(identified(app, "session-start"), originalStart)
        assertLabel(identified(app, "session-duration"), originalDuration)
        navigate(app, to: "today")
        XCTAssertFalse(inbox(app, sample: 1).exists)
        waitFor(inbox(app, sample: 2))
        XCTAssertEqual(app.buttons.matching(identifier: "review-workout").count, 1)

        // A confirmed sample remains repeated on the next source read.
        openImport(app)
        assertLabel(identified(app, "sample-import-last-read"), latestRead)
        runImport(app, added: 0, repeated: 2, rejected: 0)
        tap(app.buttons["sample-import-today"], in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "review-workout").count, 1)
        tap(app.buttons["log-workout"], in: app)
        waitFor(app.buttons["save-workout"])
        waitFor(app.buttons["add-exercises"])
    }

    @MainActor
    func testDelayedReadAddsItsOwnOverlappingWorkout() throws {
        continueAfterFailure = false
        let app = launchEmptyLog()
        openImport(app)
        runImport(app, added: 2, repeated: 0, rejected: 0)
        tap(app.buttons["sample-scenario-delayed"], in: app)
        runImport(app, added: 1, repeated: 2, rejected: 0)
        reveal(identified(app, "sample-import-result"), in: app)
        screenshot(app, "Import 05 - late arrival is distinct from two repeated samples")
        tap(app.buttons["sample-import-today"], in: app)
        for sample in [1, 2, 4] { waitFor(inbox(app, sample: sample)) }
        XCTAssertEqual(
            app.buttons.matching(identifier: "review-workout").count, 3,
            "Overlapping samples with separate source IDs must remain separate sessions")
        app.terminate()
        app.launch()
        for sample in [1, 2, 4] { waitFor(inbox(app, sample: sample)) }
        XCTAssertEqual(app.buttons.matching(identifier: "review-workout").count, 3)
    }

    @MainActor
    func testUnknownDurationAndRejectedSamplesStayDistinct() throws {
        continueAfterFailure = false
        let app = launchEmptyLog()
        openImport(app)
        tap(app.buttons["sample-scenario-partial"], in: app)
        runImport(app, added: 2, repeated: 0, rejected: 1, result: "Some samples need attention")
        assertLabel(identified(app, "sample-import-result"), "Some samples need attention")
        waitFor(identified(app, "sample-import-issue-duration-precision-omitted"))
        waitFor(identified(app, "sample-import-issue-unsupported-source"))
        waitFor(identified(app, "sample-import-last-read"))
        reveal(identified(app, "sample-import-result"), in: app)
        screenshot(app, "Import 06 - stored unknowns and rejected samples have separate outcomes")
        tap(app.buttons["sample-import-today"], in: app)
        let missingDuration = inbox(app, sample: 5)
        let unsupportedPrecision = inbox(app, sample: 6)
        waitFor(missingDuration)
        waitFor(unsupportedPrecision)
        XCTAssertFalse(
            inbox(app, sample: 7).exists, "The unsupported-source sample must not become a session")
        XCTAssertEqual(app.buttons.matching(identifier: "review-workout").count, 2)
        assertLabel(missingDuration.staticTexts["watch-duration"], "Not recorded")
        assertLabel(unsupportedPrecision.staticTexts["watch-duration"], "Not recorded")
        openReview(missingDuration, in: app)
        assertLabel(identified(app, "session-duration"), "Not recorded")
        tap(app.buttons["feeling-steady"], in: app)
        tap(app.buttons["save-workout"], in: app)
        waitFor(identified(app, "save-feedback"))
        assertLabel(identified(app, "session-duration"), "Not recorded")
        app.terminate()
        app.launch()
        navigate(app, to: "history")
        let savedID = "session-" + sampleSessionID(5)
        tap(app.buttons[savedID], in: app)
        assertLabel(identified(app, "session-source"), "Apple Watch")
        assertLabel(identified(app, "session-duration"), "Not recorded")
        XCTAssertFalse(app.staticTexts["saved-exercise-0"].exists)
    }

    @MainActor
    func testEmptyAndUnavailableReadsDoNotInventAccessOrWorkouts() throws {
        continueAfterFailure = false
        let app = launchEmptyLog()
        openImport(app)
        tap(app.buttons["sample-scenario-unavailable"], in: app)
        runImport(
            app, added: 0, repeated: 0, rejected: 0,
            result: "Sample source unavailable")
        XCTAssertFalse(
            app.staticTexts["sample-import-last-read"].exists,
            "An unavailable source must not claim a successful sample read")
        reveal(identified(app, "sample-import-result"), in: app)
        screenshot(app, "Import 07 - unavailable sample source keeps a manual path")
        tap(app.buttons["sample-scenario-empty"], in: app)
        runImport(
            app, added: 0, repeated: 0, rejected: 0,
            result: "No sample workouts returned")
        XCTAssertTrue(
            identified(app, "sample-import-explanation").label.contains("log a workout manually"))
        let successfulRead = identified(app, "sample-import-last-read").label
        XCTAssertFalse(successfulRead.isEmpty)
        reveal(identified(app, "sample-import-result"), in: app)
        screenshot(app, "Import 08 - empty read is distinct from a permission decision")
        tap(app.buttons["sample-scenario-unavailable"], in: app)
        runImport(
            app, added: 0, repeated: 0, rejected: 0,
            result: "Sample source unavailable")
        assertLabel(identified(app, "sample-import-last-read"), successfulRead)
        tap(app.buttons["sample-import-today"], in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "review-workout").count, 0)
        waitFor(app.buttons["log-workout"])

        openImport(app)
        tap(app.buttons["sample-scenario-strength"], in: app)
        runImport(app, added: 1, repeated: 0, rejected: 0)
        tap(app.buttons["sample-import-today"], in: app)
        openReview(inbox(app, sample: 3), in: app)
        assertLabel(identified(app, "session-source"), "Apple Watch")
        XCTAssertFalse(app.textFields["exercise-name-0"].exists)
        XCTAssertFalse(app.staticTexts["exercise-catalog-name-0"].exists)
        tap(app.buttons["add-exercises"], in: app)
        tap(app.buttons["catalog-pick-seated-cable-row"], in: app)
        tap(app.buttons["catalog-pick-lat-pulldown"], in: app)
        assertLabel(app.buttons["catalog-confirm"], "Add 2 exercises")
        tap(app.buttons["catalog-confirm"], in: app)
        assertLabel(app.staticTexts["exercise-catalog-name-0"], "Seated Cable Row")
        assertLabel(app.staticTexts["exercise-catalog-name-1"], "Lat Pulldown")
        tap(app.buttons["feeling-steady"], in: app)
        tap(app.buttons["save-workout"], in: app)
        waitFor(identified(app, "save-feedback"))
        assertLabel(identified(app, "saved-exercise-0"), "Seated Cable Row")
        assertLabel(identified(app, "saved-exercise-1"), "Lat Pulldown")
        assertLabel(identified(app, "session-exercise-load-0"), "Load not recorded")
        assertLabel(identified(app, "session-exercise-reps-1"), "Reps not recorded")
        screenshot(app, "Import 09 - strength confirmed with catalog exercises")
    }

    @MainActor
    private func launchEmptyLog() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString, "--ui-test-empty-log"]
        app.launch()
        waitFor(app.buttons["log-workout"])
        return app
    }

    @MainActor
    private func openImport(_ app: XCUIApplication) {
        tap(app.buttons["import-sample-workouts"], in: app)
        waitFor(app.buttons["run-sample-import"])
    }

    @MainActor
    private func runImport(
        _ app: XCUIApplication, added: Int, repeated: Int, rejected: Int,
        result: String = "Import complete"
    ) {
        tap(app.buttons["run-sample-import"], in: app)
        assertLabel(identified(app, "sample-import-result"), result)
        assertLabel(identified(app, "sample-import-added"), "\(added) added")
        assertLabel(identified(app, "sample-import-repeated"), "\(repeated) already imported")
        assertLabel(identified(app, "sample-import-rejected"), "\(rejected) could not be imported")
        assertLabel(identified(app, "sample-import-unprocessed"), "0 not processed")
    }

    private func sampleSessionID(_ number: Int) -> String {
        "pulse-demo.synthetic.workout.10000000-0000-4000-8000-" + String(format: "%012d", number)
    }

    @MainActor
    private func inbox(_ app: XCUIApplication, sample: Int) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "inbox-" + sampleSessionID(sample))
            .firstMatch
    }

    @MainActor
    private func navigate(_ app: XCUIApplication, to identifier: String) {
        if app.buttons["back"].exists { tap(app.buttons["back"], in: app) }
        tap(app.buttons[identifier], in: app)
    }

    @MainActor
    private func identified(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        waitFor(element)
        return element
    }

    @MainActor
    private func waitFor(
        _ element: XCUIElement,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if element.exists { return }
        XCTAssertTrue(
            element.waitForExistence(timeout: timeout),
            "Expected accessible element: \(element)", file: file, line: line)
    }

    @MainActor
    private func openReview(
        _ receipt: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let button = receipt.buttons["review-workout"]
        let scroll = app.scrollViews["workout-log-scroll"]
        waitFor(scroll, file: file, line: line)
        for _ in 0..<8 {
            let viewport = scroll.frame.insetBy(dx: 0, dy: 8)
            // An edge of the control can be hittable even when its tap point is clipped.
            if button.exists && button.isHittable && viewport.contains(button.frame) {
                button.tap()
                return
            }
            if button.exists && button.frame.midY < viewport.midY {
                scroll.swipeDown()
            } else {
                scroll.swipeUp()
            }
        }
        XCTFail("The workout review action did not scroll fully into view.", file: file, line: line)
    }

    @MainActor
    private func reveal(
        _ element: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if element.exists && element.isHittable { return }
        let scrollIDs = [
            "sample-import-scroll", "workout-editor-scroll", "session-detail-scroll",
            "workout-log-scroll",
        ]
        let scroll =
            scrollIDs.map { app.scrollViews[$0] }.first { $0.exists && $0.isHittable }
            ?? app.scrollViews.firstMatch
        if scroll.exists {
            for _ in 0..<8 {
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
            "Element did not become hittable: \(element)", file: file, line: line)
    }

    @MainActor
    private func tap(
        _ element: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        reveal(element, in: app, file: file, line: line)
        element.tap()
    }

    @MainActor
    private func assertLabel(
        _ element: XCUIElement, _ label: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        waitFor(element, file: file, line: line)
        if element.label == label { return }
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", label), object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expected], timeout: timeout), .completed,
            "Expected \(label), received \(element.label)", file: file, line: line)
    }

    @MainActor
    private func assertValue(_ element: XCUIElement, _ value: String) {
        waitFor(element)
        XCTAssertEqual(element.value as? String, value)
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
