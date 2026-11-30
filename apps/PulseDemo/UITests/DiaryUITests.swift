import Foundation
import XCTest

final class DiaryUITests: XCTestCase {
    private let timeout: TimeInterval = 8
    private let currentDay = "2035-02-22"

    @MainActor
    func testEnergyOnlyCorrectionReopensTheSameMorningAndKeepsWeekGaps() throws {
        continueAfterFailure = false
        let app = launch()
        openDiary(app)
        assertLabel(element(app, "diary-recorded-count"), "2 check-ins recorded")
        XCTAssertTrue(app.buttons["diary-day-2035-02-20"].label.contains("Not recorded"))
        XCTAssertTrue(element(app, "diary-day-2035-02-23").label.contains("Upcoming"))
        XCTAssertFalse(app.buttons["diary-day-2035-02-23"].exists)
        tap(app.buttons["diary-today"], in: app)
        XCTAssertFalse(
            app.buttons["diary-save"].isEnabled, "An energy rating must be chosen explicitly")
        assertLabel(element(app, "diary-bedtime-value"), "Not recorded")
        assertLabel(element(app, "diary-wake-value"), "Not recorded")
        tap(app.buttons["diary-energy-3"], in: app)
        assertSelected(app.buttons["diary-energy-3"])
        reveal(app.buttons["diary-energy-3"], in: app)
        screenshot(app, "Diary 01 - explicit energy rating with optional sleep estimates blank")

        // Looking at a draft estimate must not turn it into a recorded endpoint.
        tap(app.buttons["diary-bedtime-edit"], in: app)
        waitFor(app.datePickers["diary-estimate-time"])
        tap(app.buttons["diary-estimate-cancel"], in: app)
        waitUntilGone(app.buttons["diary-estimate-use"])
        assertLabel(element(app, "diary-bedtime-value"), "Not recorded")
        tap(app.buttons["diary-save"], in: app)
        waitFor(element(app, "diary-save-feedback"))
        assertLabel(element(app, "diary-recorded-count"), "3 check-ins recorded")
        XCTAssertTrue(app.buttons["diary-day-" + currentDay].label.contains("Energy 3 / 5"))
        XCTAssertTrue(app.buttons["diary-day-2035-02-20"].label.contains("Not recorded"))
        reveal(app.buttons["diary-day-2035-02-20"], in: app)
        screenshot(app, "Diary 02 - dated week with a genuine Tuesday gap and upcoming mornings")

        app.terminate()
        app.launch()
        openDiary(app)
        tap(app.buttons["diary-day-" + currentDay], in: app)
        assertSelected(app.buttons["diary-energy-3"])
        assertLabel(element(app, "diary-bedtime-value"), "Not recorded")
        assertLabel(element(app, "diary-wake-value"), "Not recorded")
        tap(app.buttons["diary-energy-4"], in: app)
        tap(app.buttons["diary-save"], in: app)
        waitFor(element(app, "diary-save-feedback"))
        assertLabel(element(app, "diary-recorded-count"), "3 check-ins recorded")
        XCTAssertEqual(app.buttons.matching(identifier: "diary-day-" + currentDay).count, 1)
        XCTAssertTrue(app.buttons["diary-day-" + currentDay].label.contains("Energy 4 / 5"))
        app.terminate()
        app.launch()
        openDiary(app)
        tap(app.buttons["diary-day-" + currentDay], in: app)
        assertSelected(app.buttons["diary-energy-4"])
        XCTAssertEqual(app.buttons["diary-energy-3"].value as? String, "Not selected")
        assertLabel(element(app, "diary-bedtime-value"), "Not recorded")
        assertLabel(element(app, "diary-wake-value"), "Not recorded")
        screenshot(app, "Diary 03 - corrected check-in reopened without invented sleep times")
    }

    @MainActor
    func testWakeAndBedtimeCanBeConfirmedAndClearedIndependently() throws {
        continueAfterFailure = false
        let app = launch()
        openDiary(app)
        tap(app.buttons["diary-today"], in: app)
        tap(app.buttons["diary-energy-2"], in: app)
        tap(app.buttons["diary-wake-edit"], in: app)
        assertLabel(element(app, "diary-estimate-preview"), "Thu, Feb 22 · 07:00")
        tap(app.buttons["diary-estimate-use"], in: app)
        waitUntilGone(app.buttons["diary-estimate-use"])
        assertLabel(element(app, "diary-wake-value"), "Thu, Feb 22 · 07:00")
        assertLabel(element(app, "diary-bedtime-value"), "Not recorded")
        tap(app.buttons["diary-save"], in: app)
        waitFor(element(app, "diary-save-feedback"))
        tap(app.buttons["diary-day-" + currentDay], in: app)
        assertLabel(element(app, "diary-wake-value"), "Thu, Feb 22 · 07:00")
        tap(app.buttons["diary-bedtime-edit"], in: app)
        assertLabel(element(app, "diary-estimate-preview"), "Wed, Feb 21 · 23:00")
        assertSelected(app.buttons["diary-estimate-date-2035-02-21"])
        tap(app.buttons["diary-estimate-use"], in: app)
        waitUntilGone(app.buttons["diary-estimate-use"])
        assertLabel(element(app, "diary-estimated-window"), "Estimated window · 8 hr")
        tap(app.buttons["diary-save"], in: app)
        waitFor(element(app, "diary-save-feedback"))
        tap(app.buttons["diary-day-" + currentDay], in: app)
        let pairedWindow = element(app, "diary-estimated-window")
        assertLabel(pairedWindow, "Estimated window · 8 hr")
        reveal(pairedWindow, in: app)
        screenshot(app, "Diary 05 - saved overnight interval from both estimates")
        tap(app.buttons["diary-wake-clear"], in: app)
        XCTAssertFalse(app.staticTexts["diary-estimated-window"].exists)
        assertLabel(element(app, "diary-bedtime-value"), "Wed, Feb 21 · 23:00")
        assertLabel(element(app, "diary-wake-value"), "Not recorded")
        screenshot(app, "Diary 04 - previous-day bedtime and independently cleared wake estimate")
        tap(app.buttons["diary-save"], in: app)
        waitFor(element(app, "diary-save-feedback"))
        app.terminate()
        app.launch()
        openDiary(app)
        assertLabel(element(app, "diary-recorded-count"), "3 check-ins recorded")
        tap(app.buttons["diary-day-" + currentDay], in: app)
        assertSelected(app.buttons["diary-energy-2"])
        assertLabel(element(app, "diary-bedtime-value"), "Wed, Feb 21 · 23:00")
        assertLabel(element(app, "diary-wake-value"), "Not recorded")
    }

    @MainActor
    func testLargestDarkFormAndEstimateControlsRemainReachable() throws {
        continueAfterFailure = false
        let app = launch(extra: ["--ui-test-dark", "--ui-test-accessibility-text"])
        openDiary(app)
        tap(app.buttons["diary-today"], in: app)
        tap(app.buttons["diary-energy-4"], in: app)
        assertSelected(app.buttons["diary-energy-4"])
        XCTAssertTrue(app.buttons["diary-save"].isHittable)
        XCTAssertGreaterThanOrEqual(app.buttons["diary-save"].frame.height, 52)
        screenshot(app, "Diary A11y 01 - dark anchored energy scale at largest text")
        tap(app.buttons["diary-wake-edit"], in: app)
        waitFor(app.datePickers["diary-estimate-time"])
        reveal(app.datePickers["diary-estimate-time"], in: app)
        XCTAssertTrue(app.buttons["diary-estimate-use"].isHittable)
        screenshot(app, "Diary A11y 02 - explicit native estimate picker with large labels")
        tap(app.buttons["diary-estimate-cancel"], in: app)
        waitUntilGone(app.buttons["diary-estimate-use"])
        assertLabel(element(app, "diary-wake-value"), "Not recorded")
        tap(app.buttons["diary-save"], in: app)
        waitFor(element(app, "diary-save-feedback"))
        reveal(app.buttons["diary-day-" + currentDay], in: app)
        screenshot(app, "Diary A11y 03 - dark weekly check-in with recorded and upcoming days")
    }

    @MainActor private func launch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString, "--ui-test-empty-log"] + extra
        app.launch()
        waitFor(app.buttons["sleep-energy"])
        return app
    }

    @MainActor private func openDiary(_ app: XCUIApplication) {
        tap(app.buttons["sleep-energy"], in: app)
        waitFor(app.buttons["diary-today"])
    }

    @MainActor private func assertSelected(_ element: XCUIElement) {
        waitFor(element)
        XCTAssertEqual(element.value as? String, "Selected")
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
            "diary-estimate-scroll", "diary-editor-scroll", "diary-week-scroll",
            "workout-log-scroll",
        ]
        let scroll =
            ids.map { app.scrollViews[$0] }.first { $0.exists && $0.isHittable }
            ?? app.scrollViews.firstMatch
        if scroll.exists {
            for _ in 0..<14 {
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
