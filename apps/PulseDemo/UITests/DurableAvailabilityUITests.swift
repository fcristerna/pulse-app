import XCTest

@MainActor
final class DurableAvailabilityUITests: XCTestCase {
    private var application: XCUIApplication?
    private let day = "2035-02-23"

    func testNextWeekPreviewContinuesAnAcceptedStrengthSequence() throws {
        continueAfterFailure = false
        let app = launch()
        try tap(app.buttons["training-plan"], in: app.scrollViews["workout-log-scroll"])
        let training = app.scrollViews["training-plan-scroll"]
        try tap(app.buttons["generate-plan"], in: training)
        let accepted = "pulse-demo.plan.2035-02-19.strength.1"
        try tap(app.buttons["accept-plan-" + accepted], in: training)
        let status = app.staticTexts["plan-status-" + accepted]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "Planned")
        try tap(app.buttons["durable-availability"], in: training)
        try tap(app.buttons["availability-next-week"], in: scroll(app))
        let newDay = "2035-02-26"
        try tap(app.buttons["availability-add-window-" + newDay], in: scroll(app))
        let editor = app.scrollViews["availability-editor-scroll"]
        try enter("09:00", in: app.textFields["availability-window-start"], app: app)
        try enter("11:00", in: app.textFields["availability-window-end"], app: app)
        try tap(app.switches["availability-window-kind-hybrid"], in: editor)
        try tap(app.switches["availability-window-kind-walk"], in: editor)
        try tap(app.switches["availability-window-confirmed"], in: editor)
        try tap(app.buttons["availability-window-save"])
        try assertText(app.staticTexts["availability-day-state-" + newDay], "Saved time windows")
        try tap(app.buttons["availability-preview-saved"], in: scroll(app))
        let option = app.descendants(matching: .any).matching(
            identifier: "availability-option-strength-1"
        ).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        XCTAssertTrue(option.label.contains("Pull strength"), option.label)
        let count = app.descendants(matching: .any).matching(
            identifier: "availability-options-count"
        ).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertEqual(count.label, "1 of 4 sessions fit")
        try tap(app.buttons["availability-options-close"])
        try tap(app.buttons["back"])
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "Planned")
    }

    func testWeekBrowseKeepsUnknownDatesAndPreservesCarryInTimes() throws {
        continueAfterFailure = false
        let app = launch(extra: ["--ui-test-availability-carry"])
        try openAvailability(app)
        try assertText(app.staticTexts["availability-week-range"], "Feb 19–25, 2035")
        try assertText(
            app.staticTexts["availability-empty-week"], "No confirmations recorded for these dates."
        )
        try assertText(
            app.staticTexts["availability-fixed-start-sample-carry-in"], "Feb 18, 2035 · 23:30")
        try assertText(
            app.staticTexts["availability-fixed-end-sample-carry-in"], "Until Feb 19, 2035 · 00:30")
        capture(app, "Durable01_UnknownWeek_OriginalCarryInTimes")
        try tap(app.buttons["availability-previous-week"], in: scroll(app))
        try assertText(app.staticTexts["availability-week-range"], "Feb 12–18, 2035")
        try assertText(
            app.staticTexts["availability-fixed-start-sample-carry-in"], "Feb 18, 2035 · 23:30")
        try tap(app.buttons["availability-this-week"], in: scroll(app))
        try tap(app.buttons["availability-next-week"], in: scroll(app))
        try assertText(app.staticTexts["availability-week-range"], "Feb 26 – Mar 4, 2035")
        try assertText(
            app.staticTexts["availability-day-state-2035-02-26"], "Availability unconfirmed")
        XCTAssertFalse(app.staticTexts["availability-fixed-start-sample-carry-in"].exists)
        try tap(app.buttons["availability-this-week"], in: scroll(app))
        try assertText(app.staticTexts["availability-day-state-" + day], "Availability unconfirmed")
        XCTAssertFalse(app.staticTexts["availability-save-feedback"].exists)
        app.terminate(); app.launch()
        try openAvailability(app)
        try assertText(
            app.staticTexts["availability-empty-week"], "No confirmations recorded for these dates."
        )
        try assertText(app.staticTexts["availability-day-state-" + day], "Availability unconfirmed")
    }

    func testConfirmedWindowCorrectionNoTimeRemovalAndTombstoneReconfirmSurviveRelaunch() throws {
        continueAfterFailure = false
        let app = launch()
        try openAvailability(app)
        try addWindow(app, start: "09:00", end: "11:00")
        try assertText(app.staticTexts["availability-day-state-" + day], "Saved time windows")
        try assertText(app.staticTexts["availability-day-revision-" + day], "Saved revision 1")
        let key = try singleWindowKey(app)
        try assertText(app.staticTexts["availability-window-time-" + key], "09:00–11:00")
        capture(app, "Durable02_GenuinelySavedWindow_Revision1")
        try tap(app.buttons["availability-preview-saved"], in: scroll(app))
        let provisional = app.descendants(matching: .any).matching(
            identifier: "availability-options-provisional"
        ).firstMatch
        XCTAssertTrue(provisional.waitForExistence(timeout: 5))
        let count = app.descendants(matching: .any).matching(
            identifier: "availability-options-count"
        ).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains(" of "))
        capture(app, "Durable05_SavedAvailabilityOptions")
        try tap(app.buttons["availability-options-close"])
        app.terminate(); app.launch()
        try openAvailability(app)
        try assertText(app.staticTexts["availability-day-revision-" + day], "Saved revision 1")
        XCTAssertEqual(try singleWindowKey(app), key)
        try tap(app.buttons["availability-edit-window-" + key], in: scroll(app))
        let start = app.textFields["availability-window-start"],
            end = app.textFields["availability-window-end"]
        XCTAssertEqual(start.value as? String, "09:00");
        XCTAssertEqual(end.value as? String, "11:00")
        try replace("11:00", with: "12:00", in: end, app: app)
        try tap(
            app.switches["availability-window-confirmed"],
            in: app.scrollViews["availability-editor-scroll"])
        try tap(app.buttons["availability-window-save"])
        try assertText(app.staticTexts["availability-day-revision-" + day], "Saved revision 2")
        XCTAssertEqual(try singleWindowKey(app), key)
        try assertText(app.staticTexts["availability-window-time-" + key], "09:00–12:00")
        try tap(app.buttons["availability-no-time-" + day], in: scroll(app))
        try reveal(
            app.staticTexts["availability-action-consequence"],
            in: app.scrollViews["availability-action-scroll"])
        capture(app, "Durable03_ExplicitNoTime_ReplacementScope")
        try tap(app.buttons["availability-action-confirm"])
        try assertText(app.staticTexts["availability-day-state-" + day], "Saved: no time confirmed")
        try assertText(app.staticTexts["availability-day-revision-" + day], "Saved revision 3")
        XCTAssertFalse(app.buttons["availability-edit-window-" + key].exists)
        try tap(app.buttons["availability-remove-report-" + day], in: scroll(app))
        try tap(app.buttons["availability-action-cancel"])
        try assertText(app.staticTexts["availability-day-revision-" + day], "Saved revision 3")
        try tap(app.buttons["availability-remove-report-" + day], in: scroll(app))
        try tap(app.buttons["availability-action-confirm"])
        try assertText(app.staticTexts["availability-day-state-" + day], "Availability unconfirmed")
        try assertText(
            app.staticTexts["availability-day-revision-" + day], "Removed report · revision 4")
        app.terminate(); app.launch()
        try openAvailability(app)
        try assertText(app.staticTexts["availability-day-state-" + day], "Availability unconfirmed")
        try assertText(
            app.staticTexts["availability-day-revision-" + day], "Removed report · revision 4")
        try tap(app.buttons["availability-no-time-" + day], in: scroll(app))
        try tap(app.buttons["availability-action-confirm"])
        try assertText(app.staticTexts["availability-day-state-" + day], "Saved: no time confirmed")
        try assertText(app.staticTexts["availability-day-revision-" + day], "Saved revision 5")
        capture(app, "Durable04_ReconfirmedAfterRemoval_Revision5")
    }

    func testLargestDarkTextPreservesExactNextMidnightAndCancelDoesNotCorrect() throws {
        continueAfterFailure = false
        let app = launch(extra: ["--ui-test-dark", "--ui-test-accessibility-text"])
        try openAvailability(app)
        try tap(app.buttons["availability-add-window-" + day], in: scroll(app))
        let start = app.textFields["availability-window-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture(app, "DurableAX01_BlankWindow_DarkLargestText")
        try enter("22:00", in: start, app: app)
        try tap(
            app.switches["availability-window-midnight"],
            in: app.scrollViews["availability-editor-scroll"])
        XCTAssertTrue(app.staticTexts["availability-window-midnight-value"].exists)
        XCTAssertFalse(app.buttons["availability-window-save"].isEnabled)
        try tap(
            app.switches["availability-window-confirmed"],
            in: app.scrollViews["availability-editor-scroll"])
        XCTAssertTrue(app.buttons["availability-window-save"].isHittable)
        capture(app, "DurableAX02_ExplicitMidnight_ConfirmAction")
        try tap(app.buttons["availability-window-save"])
        try assertText(app.staticTexts["availability-day-state-" + day], "Saved time windows")
        let key = try singleWindowKey(app)
        try assertText(app.staticTexts["availability-window-time-" + key], "22:00–00:00 (next day)")
        capture(app, "DurableAX03_SavedMidnight_OriginalBoundary")
        try tap(app.buttons["availability-edit-window-" + key], in: scroll(app))
        XCTAssertEqual(start.value as? String, "22:00")
        XCTAssertEqual(app.switches["availability-window-midnight"].value as? String, "1")
        XCTAssertFalse(app.buttons["availability-window-save"].isEnabled)
        try tap(app.buttons["availability-window-cancel"])
        try assertText(app.staticTexts["availability-day-revision-" + day], "Saved revision 1")
        app.terminate(); app.launch()
        try openAvailability(app)
        try assertText(app.staticTexts["availability-window-time-" + key], "22:00–00:00 (next day)")
        try assertText(app.staticTexts["availability-day-revision-" + day], "Saved revision 1")
    }

    func testLostAcknowledgementRetainsFrozenDraftAndRetryRecoversOneSavedRevision() throws {
        continueAfterFailure = false
        let app = launch(extra: ["--ui-test-availability-ack-loss"])
        try openAvailability(app)
        try tap(app.buttons["availability-add-window-" + day], in: scroll(app))
        let start = app.textFields["availability-window-start"],
            end = app.textFields["availability-window-end"]
        try enter("09:00", in: start, app: app); try enter("11:00", in: end, app: app)
        try tap(
            app.switches["availability-window-confirmed"],
            in: app.scrollViews["availability-editor-scroll"])
        try tap(app.buttons["availability-window-save"])
        try assertText(app.staticTexts["availability-editor-unconfirmed"], "Operation unconfirmed")
        XCTAssertEqual(start.value as? String, "09:00");
        XCTAssertEqual(end.value as? String, "11:00")
        XCTAssertFalse(start.isEnabled); XCTAssertFalse(end.isEnabled)
        XCTAssertEqual(app.buttons["availability-window-save"].label, "Retry unchanged")
        capture(app, "DurableAck01_RealCommit_LostAcknowledgement_RetainedDraft")
        try tap(app.buttons["availability-window-save"])
        try assertText(app.staticTexts["availability-day-state-" + day], "Saved time windows")
        try assertText(app.staticTexts["availability-day-revision-" + day], "Saved revision 1")
        let key = try singleWindowKey(app)
        capture(app, "DurableAck02_UnchangedRetry_OriginalRevisionRecovered")
        app.terminate(); app.launch()
        try openAvailability(app)
        try assertText(app.staticTexts["availability-day-revision-" + day], "Saved revision 1")
        XCTAssertEqual(try singleWindowKey(app), key)
    }

    private func launch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication();
        app.launchArguments = ["--ui-test-store", UUID().uuidString, "--ui-test-empty-log"] + extra
        app.launch(); application = app; return app
    }
    private func scroll(_ app: XCUIApplication) -> XCUIElement {
        app.scrollViews["availability-week-scroll"]
    }
    private func openAvailability(_ app: XCUIApplication) throws {
        if !app.buttons["durable-availability"].exists {
            try tap(app.buttons["training-plan"], in: app.scrollViews["workout-log-scroll"])
        }
        let parent =
            app.scrollViews["training-plan-scroll"].exists
            ? app.scrollViews["training-plan-scroll"] : app.scrollViews["workout-log-scroll"]
        try tap(app.buttons["durable-availability"], in: parent)
        XCTAssertTrue(app.staticTexts["availability-week-range"].waitForExistence(timeout: 5))
    }
    private func addWindow(_ app: XCUIApplication, start: String, end: String) throws {
        try tap(app.buttons["availability-add-window-" + day], in: scroll(app))
        let low = app.textFields["availability-window-start"],
            high = app.textFields["availability-window-end"]
        XCTAssertTrue(low.waitForExistence(timeout: 5));
        XCTAssertFalse(app.buttons["availability-window-save"].isEnabled)
        try enter(start, in: low, app: app); try enter(end, in: high, app: app)
        try tap(
            app.switches["availability-window-confirmed"],
            in: app.scrollViews["availability-editor-scroll"])
        try tap(app.buttons["availability-window-save"])
        try assertText(app.staticTexts["availability-day-state-" + day], "Saved time windows")
    }
    private func singleWindowKey(_ app: XCUIApplication) throws -> String {
        let prefix = "availability-edit-window-" + day + "-"
        let buttons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        try reveal(buttons.firstMatch, in: scroll(app))
        XCTAssertEqual(buttons.count, 1)
        return String(buttons.firstMatch.identifier.dropFirst("availability-edit-window-".count))
    }
    private func enter(_ text: String, in field: XCUIElement, app: XCUIApplication) throws {
        try tap(field, in: app.scrollViews["availability-editor-scroll"]); field.typeText(text)
        XCTAssertEqual(field.value as? String, text);
        try tap(app.buttons["availability-keyboard-done"])
    }
    private func replace(
        _ old: String, with new: String, in field: XCUIElement, app: XCUIApplication
    ) throws {
        try tap(field, in: app.scrollViews["availability-editor-scroll"])
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 2))
        let value = field.value as? String
        guard value == "" || value == "HH:mm" else {
            XCTFail("Time field did not clear."); throw UIContractFailure.unavailable
        }
        field.typeText(new); XCTAssertEqual(field.value as? String, new);
        try tap(app.buttons["availability-keyboard-done"])
    }
    private func tap(_ element: XCUIElement, in scroll: XCUIElement? = nil) throws {
        if let scroll { try reveal(element, in: scroll) }
        guard element.waitForExistence(timeout: 5),
            XCTWaiter.wait(
                for: [
                    XCTNSPredicateExpectation(
                        predicate: NSPredicate(format: "hittable == true AND enabled == true"),
                        object: element)
                ], timeout: 5) == .completed
        else {
            XCTFail("A durable availability action was unreachable: \(element)");
            throw UIContractFailure.unavailable
        }
        element.tap()
    }
    private func reveal(_ element: XCUIElement, in scroll: XCUIElement) throws {
        guard scroll.waitForExistence(timeout: 5) else { throw UIContractFailure.unavailable }
        for _ in 0..<12 {
            if element.exists && element.isHittable { return }
            if element.exists && !element.frame.isEmpty && element.frame.midY < scroll.frame.minY {
                scroll.swipeDown()
            } else {
                scroll.swipeUp()
            }
        }
        for _ in 0..<12 {
            if element.exists && element.isHittable { return }; scroll.swipeDown()
        }
        XCTFail("A durable source fact could not be revealed: \(element)");
        throw UIContractFailure.unavailable
    }
    private func assertText(_ element: XCUIElement, _ text: String) throws {
        if let app = application, !element.exists || !element.isHittable {
            let ids = [
                "availability-editor-scroll", "availability-action-scroll",
                "availability-week-scroll",
            ]
            if let scroll = ids.map({ app.scrollViews[$0] }).first(where: {
                $0.exists && $0.isHittable
            }) {
                try reveal(element, in: scroll)
            }
        }
        guard element.waitForExistence(timeout: 5) else { throw UIContractFailure.unavailable }
        if element.label == text { return }
        let match = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", text), object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [match], timeout: 5), .completed,
            "Expected \(text), got \(element.label)")
    }
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name;
        attachment.lifetime = .keepAlways; add(attachment)
    }
    private enum UIContractFailure: Error { case unavailable }
}
