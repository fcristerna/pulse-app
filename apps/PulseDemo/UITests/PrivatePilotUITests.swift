import Foundation
import XCTest

final class PrivatePilotUITests: XCTestCase {
    private let timeout: TimeInterval = 8

    @MainActor
    func testEmptyRehearsalCreateCorrectAndReopenStaySeparateFromDiary() throws {
        continueAfterFailure = false
        let app = launch()
        openPilot(app)
        assertProgress(app, 0)
        screenshot(app, "Pilot 01 - empty generated rehearsal with seven dated mornings")
        openControls(app)
        XCTAssertFalse(app.buttons["pilot-create-recovery"].isEnabled)
        XCTAssertFalse(app.buttons["pilot-restore-recovery"].isEnabled)
        tap(app.buttons["back"], in: app)
        recordNext(3, in: app)
        recordNext(2, in: app)
        assertProgress(app, 2)
        tap(app.buttons["pilot-day-2035-02-19"], in: app)
        XCTAssertEqual(app.buttons["diary-energy-3"].value as? String, "Selected")
        tap(app.buttons["diary-energy-4"], in: app)
        tap(app.buttons["diary-save"], in: app)
        waitFor(element(app, "pilot-action-feedback"))
        assertProgress(app, 2)
        app.terminate()
        app.launch()
        openPilot(app)
        assertProgress(app, 2)
        XCTAssertTrue(app.buttons["pilot-day-2035-02-19"].label.contains("Energy 4 / 5"))
        XCTAssertTrue(app.buttons["pilot-day-2035-02-20"].label.contains("Energy 2 / 5"))
        XCTAssertEqual(app.buttons.matching(identifier: "pilot-day-2035-02-19").count, 1)
        reveal(app.buttons["pilot-day-2035-02-19"], in: app)
        screenshot(app, "Pilot 02 - corrected sample morning reopened without duplication")
        openControls(app)
        tap(app.buttons["pilot-create-recovery"], in: app)
        assertLabel(element(app, "pilot-action-feedback"), "Encrypted recovery copy saved locally.")
        assertLabel(element(app, "pilot-recovery-status"), "Recovery copy available")
        assertLabel(element(app, "pilot-recovery-count"), "2 check-ins in recovery copy")
        attachWorkspace(app, name: "Pilot retained ciphertext workspace")
        tap(app.buttons["back"], in: app)
        tap(app.buttons["back"], in: app)
        assertLabel(element(app, "diary-recorded-count"), "2 check-ins recorded")
    }

    @MainActor
    func testRecoveryDeclineEraseRestoreAndFinalErasureSurviveRelaunch() throws {
        continueAfterFailure = false
        let app = launch()
        openPilot(app)
        recordNext(3, in: app)
        recordNext(2, in: app)
        correctMonday(4, in: app)
        openControls(app)
        assertLabel(element(app, "pilot-active-summary"), "2 check-ins · 3 saved revisions")
        XCTAssertFalse(app.buttons["pilot-restore-recovery"].isEnabled)
        tap(app.buttons["pilot-create-recovery"], in: app)
        assertLabel(element(app, "pilot-action-feedback"), "Encrypted recovery copy saved locally.")
        assertLabel(element(app, "pilot-recovery-status"), "Recovery copy available")
        assertLabel(element(app, "pilot-recovery-count"), "2 check-ins in recovery copy")
        XCTAssertFalse(
            app.buttons["pilot-restore-recovery"].isEnabled,
            "Restoring must not overwrite populated active data")
        screenshot(app, "Pilot 03 - encrypted same-install recovery copy with explicit scope")
        tap(app.buttons["back"], in: app)
        correctMonday(5, in: app)
        openControls(app)

        // The copy contains rating 4. Declining replacement must preserve it.
        tap(app.buttons["pilot-create-recovery"], in: app)
        waitFor(app.buttons["pilot-confirm-replace-recovery"])
        screenshot(app, "Pilot 04 - replacing a recovery copy requires a scoped confirmation")
        tap(app.buttons["pilot-confirm-cancel"], in: app)
        waitUntilGone(app.buttons["pilot-confirm-replace-recovery"])
        assertLabel(element(app, "pilot-active-summary"), "2 check-ins · 4 saved revisions")
        tap(app.buttons["pilot-erase-checkins"], in: app)
        waitFor(app.buttons["pilot-confirm-erase-checkins"])
        XCTAssertTrue(
            element(app, "pilot-confirm-consequence").label.contains("recovery copy is kept"))
        screenshot(app, "Pilot 05 - erasure names active check-ins and the retained copy")
        tap(app.buttons["pilot-confirm-cancel"], in: app)
        waitUntilGone(app.buttons["pilot-confirm-erase-checkins"])
        assertLabel(element(app, "pilot-active-summary"), "2 check-ins · 4 saved revisions")
        confirmAction("pilot-erase-checkins", confirmation: "erase-checkins", in: app)
        assertLabel(element(app, "pilot-active-summary"), "0 check-ins · 0 saved revisions")
        assertLabel(element(app, "pilot-recovery-status"), "Recovery copy available")
        XCTAssertTrue(app.buttons["pilot-restore-recovery"].isEnabled)

        // A same-install recovery copy must remain usable after app restart.
        app.terminate()
        app.launch()
        openPilot(app)
        assertProgress(app, 0)
        openControls(app)
        assertLabel(element(app, "pilot-recovery-status"), "Recovery copy available")
        confirmAction("pilot-restore-recovery", confirmation: "restore", in: app)
        assertLabel(element(app, "pilot-active-summary"), "2 check-ins · 3 saved revisions")
        tap(app.buttons["back"], in: app)
        XCTAssertTrue(
            app.buttons["pilot-day-2035-02-19"].label.contains("Energy 4 / 5"),
            "Declining replacement must restore the older recovery copy, not the newer active rating"
        )
        XCTAssertFalse(app.buttons["pilot-day-2035-02-19"].label.contains("Energy 5 / 5"))
        screenshot(
            app, "Pilot 06 - restored source rating proves the declined replacement was preserved")
        openControls(app)
        confirmAction("pilot-erase-recovery", confirmation: "erase-recovery", in: app)
        assertLabel(element(app, "pilot-recovery-status"), "No recovery copy")
        assertLabel(element(app, "pilot-active-summary"), "2 check-ins · 3 saved revisions")
        XCTAssertFalse(app.buttons["pilot-restore-recovery"].isEnabled)
        confirmAction("pilot-erase-checkins", confirmation: "erase-checkins", in: app)
        app.terminate()
        app.launch()
        openPilot(app)
        assertProgress(app, 0)
        openControls(app)
        assertLabel(element(app, "pilot-recovery-status"), "No recovery copy")
        assertLabel(element(app, "pilot-active-summary"), "0 check-ins · 0 saved revisions")
        XCTAssertFalse(app.buttons["pilot-restore-recovery"].isEnabled)
        screenshot(app, "Pilot 07 - active and recovery erasure persist without reseeding")
        attachWorkspace(app, name: "Pilot cleared ciphertext workspace")
        tap(app.buttons["back"], in: app)
        tap(app.buttons["back"], in: app)
        assertLabel(element(app, "diary-recorded-count"), "2 check-ins recorded")
    }

    @MainActor
    func testDarkLargestTextKeepsRehearsalAndConfirmationReachable() throws {
        continueAfterFailure = false
        let app = launch(extra: ["--ui-test-dark", "--ui-test-accessibility-text"])
        openPilot(app)
        assertProgress(app, 0)
        reveal(app.buttons["pilot-next-morning"], in: app)
        screenshot(app, "Pilot A11y 01 - dark seven-morning rehearsal at largest text")
        recordNext(3, in: app)
        openControls(app)
        tap(app.buttons["pilot-erase-checkins"], in: app)
        let confirm = app.buttons["pilot-confirm-erase-checkins"]
        waitFor(confirm)
        XCTAssertTrue(confirm.isHittable)
        XCTAssertGreaterThanOrEqual(confirm.frame.height, 52)
        reveal(element(app, "pilot-confirm-consequence"), in: app)
        screenshot(app, "Pilot A11y 02 - readable destructive consequence and separate Cancel")
        tap(app.buttons["pilot-confirm-cancel"], in: app)
        waitUntilGone(confirm)
        XCTAssertTrue(element(app, "pilot-active-summary").label.contains("1 check-in"))
    }

    @MainActor private func attachWorkspace(_ app: XCUIApplication, name: String) {
        let inspection = XCTAttachment(string: "Generated UI workspace: " + app.launchArguments[1])
        inspection.name = name
        inspection.lifetime = .keepAlways
        add(inspection)
    }

    @MainActor private func launch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString, "--ui-test-empty-log"] + extra
        app.launch()
        waitFor(app.buttons["sleep-energy"])
        return app
    }

    @MainActor private func openPilot(_ app: XCUIApplication) {
        tap(app.buttons["sleep-energy"], in: app)
        tap(app.buttons["private-pilot-rehearsal"], in: app)
        waitFor(element(app, "pilot-progress"))
    }

    @MainActor private func openControls(_ app: XCUIApplication) {
        tap(app.buttons["pilot-data-controls"], in: app)
        waitFor(element(app, "pilot-active-summary"))
    }

    @MainActor private func recordNext(_ rating: Int, in app: XCUIApplication) {
        tap(app.buttons["pilot-next-morning"], in: app)
        tap(app.buttons["diary-energy-\(rating)"], in: app)
        tap(app.buttons["diary-save"], in: app)
        waitFor(element(app, "pilot-action-feedback"))
    }

    @MainActor private func correctMonday(_ rating: Int, in app: XCUIApplication) {
        tap(app.buttons["pilot-day-2035-02-19"], in: app)
        tap(app.buttons["diary-energy-\(rating)"], in: app)
        tap(app.buttons["diary-save"], in: app)
        waitFor(element(app, "pilot-action-feedback"))
    }

    @MainActor private func confirmAction(
        _ entry: String, confirmation: String, in app: XCUIApplication
    ) {
        tap(app.buttons[entry], in: app)
        let button = app.buttons["pilot-confirm-" + confirmation]
        tap(button, in: app)
        waitUntilGone(button)
        waitFor(element(app, "pilot-action-feedback"))
    }

    @MainActor private func assertProgress(_ app: XCUIApplication, _ count: Int) {
        assertLabel(element(app, "pilot-progress"), "\(count) of 7 sample mornings recorded")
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
            "pilot-confirm-scroll", "diary-estimate-scroll", "diary-editor-scroll",
            "pilot-controls-scroll",
            "pilot-overview-scroll", "diary-week-scroll", "workout-log-scroll",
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

    @MainActor private func screenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
    }
}
