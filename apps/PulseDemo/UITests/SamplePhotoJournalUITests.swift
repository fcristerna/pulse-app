import XCTest

/// Authored host contract, not executed by this prototype. The host must route
/// `sample-photo-journal` to the view and isolate --ui-test-store across launches.
@MainActor final class SamplePhotoJournalUITests: XCTestCase {
    func testPreviewDoesNotSaveAndExplicitSaveSurvivesReopenAndRelaunch() throws {
        continueAfterFailure = false
        let app = launch()
        try open(app)
        try count(app, 0)
        try tap(app.buttons["photo-new-preview"], scroll: app.scrollViews["photo-journal-scroll"])
        XCTAssertTrue(app.staticTexts["photo-preview-unsaved"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["photo-generated-image"].exists)
        capture(app, "Photo01_GeneratedPreview")
        XCTAssertTrue(
            app.staticTexts["photo-generated-disclaimer"].label.contains("not an owner photograph"))
        try tap(app.buttons["photo-preview-close"])
        try count(app, 0)
        try savePreview(app)
        try count(app, 1)
        let identity = try only(savedIDs(app))
        try tap(app.buttons["photo-reopen"], scroll: app.scrollViews["photo-journal-scroll"])
        try count(app, 1)
        XCTAssertEqual(savedIDs(app), [identity])
        app.terminate()
        app.launch()
        try open(app)
        try count(app, 1)
        XCTAssertEqual(savedIDs(app), [identity])
        try tap(app.buttons[identity], scroll: app.scrollViews["photo-journal-scroll"])
        XCTAssertEqual(app.staticTexts["photo-preview-title"].label, "Meal · 2035-02-22")
        XCTAssertFalse(app.buttons["photo-save-preview"].exists)
        XCTAssertEqual(
            app.staticTexts["photo-preview-parent"].label, "Photo-only entry; no parent reference.")
    }

    func testTwoPurposesScopedRemovalCancellationAndTerminalReopen() throws {
        continueAfterFailure = false
        let app = launch(accessibility: true)
        try open(app)
        XCTAssertTrue(app.staticTexts["photo-sample-label"].exists)
        XCTAssertTrue(app.staticTexts["photo-demo-key-label"].label.contains("Demo keys embedded"))
        try savePreview(app)
        try count(app, 1)
        let meal = try only(savedIDs(app))
        try tap(app.buttons["photo-purpose"], scroll: app.scrollViews["photo-journal-scroll"])
        try tap(app.buttons["Progress"])
        try savePreview(app)
        try count(app, 2)
        let before = savedIDs(app)
        XCTAssertEqual(Set(before).count, 2)
        let removalID = meal.replacingOccurrences(of: "photo-preview-saved-", with: "photo-remove-")
        try tap(app.buttons[removalID], scroll: app.scrollViews["photo-journal-scroll"])
        XCTAssertTrue(app.staticTexts["photo-remove-consequence"].waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.staticTexts["photo-remove-consequence"].label.contains(
                "Other entries stay available"))
        XCTAssertTrue(app.buttons["photo-remove-confirm"].isHittable)
        XCTAssertTrue(app.buttons["photo-remove-cancel"].isHittable)
        capture(app, "Photo02_ScopedRemovalLargeText")
        try tap(app.buttons["photo-remove-cancel"], scroll: app.scrollViews["photo-remove-scroll"])
        try count(app, 2)
        XCTAssertEqual(savedIDs(app), before)
        try tap(app.buttons[removalID], scroll: app.scrollViews["photo-journal-scroll"])
        try tap(app.buttons["photo-remove-confirm"], scroll: app.scrollViews["photo-remove-scroll"])
        try count(app, 1)
        let survivor = try only(savedIDs(app))
        XCTAssertNotEqual(survivor, meal)
        XCTAssertTrue(app.staticTexts["photo-action-message"].label.contains("Logically removed"))
        XCTAssertTrue(app.staticTexts["photo-cleanup-state"].label.contains("0 pending cleanups"))
        app.terminate()
        app.launch()
        try open(app)
        try count(app, 1)
        XCTAssertEqual(savedIDs(app), [survivor])
        try tap(app.buttons[survivor], scroll: app.scrollViews["photo-journal-scroll"])
        XCTAssertEqual(app.staticTexts["photo-preview-title"].label, "Progress · 2035-02-22")
        try tap(app.buttons["photo-preview-close"])
        let finalRemoval = survivor.replacingOccurrences(
            of: "photo-preview-saved-", with: "photo-remove-")
        try tap(app.buttons[finalRemoval], scroll: app.scrollViews["photo-journal-scroll"])
        try tap(app.buttons["photo-remove-confirm"], scroll: app.scrollViews["photo-remove-scroll"])
        try count(app, 0)
        XCTAssertTrue(app.staticTexts["photo-empty"].exists)
        try tap(app.buttons["photo-reopen"], scroll: app.scrollViews["photo-journal-scroll"])
        try count(app, 0)
    }

    func testProgressPhotoKeepsExactParentReference() throws {
        continueAfterFailure = false
        let app = launch()
        try tap(app.buttons["body-progress"], scroll: app.scrollViews["workout-log-scroll"])
        try tap(
            app.buttons["body-weigh-in-sample-body-feb21"],
            scroll: app.scrollViews["body-progress-scroll"])
        try tap(
            app.buttons["body-progress-photos"], scroll: app.scrollViews["body-progress-scroll"])
        try count(app, 0)
        try tap(app.buttons["photo-new-preview"], scroll: app.scrollViews["photo-journal-scroll"])
        let context = app.staticTexts["photo-preview-parent"]
        XCTAssertTrue(context.waitForExistence(timeout: 5))
        XCTAssertTrue(
            context.label.contains("sample-body-feb21") && context.label.contains("revision 1"))
        capture(app, "Photo03_ExactProgressReference")
        try tap(app.buttons["photo-save-preview"], scroll: app.scrollViews["photo-preview-scroll"])
        try count(app, 1)
        try tap(app.buttons["photo-journal-close"])
        XCTAssertTrue(app.staticTexts["body-revision"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["body-revision"].label, "1")
        try tap(app.buttons["body-edit-weigh-in"], scroll: app.scrollViews["body-progress-scroll"])
        let input = app.textFields["body-weight-input"]
        try tap(input, scroll: app.scrollViews["body-editor-scroll"])
        let original = try XCTUnwrap(input.value as? String)
        input.typeText(
            String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count + 2))
        XCTAssertTrue(["", "Enter weight"].contains(input.value as? String ?? ""))
        input.typeText("82.7")
        XCTAssertEqual(input.value as? String, "82.7")
        try tap(app.buttons["body-keyboard-done"])
        try tap(app.buttons["body-save-weigh-in"])
        XCTAssertTrue(app.staticTexts["body-revision"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["body-revision"].label, "2")
        try tap(
            app.buttons["body-progress-photos"], scroll: app.scrollViews["body-progress-scroll"])
        try count(app, 1)
        let saved = try only(savedIDs(app))
        try tap(app.buttons[saved], scroll: app.scrollViews["photo-journal-scroll"])
        XCTAssertTrue(context.waitForExistence(timeout: 5))
        XCTAssertTrue(
            context.label.contains("sample-body-feb21") && context.label.contains("revision 1"))
        try tap(app.buttons["photo-preview-close"])
        try tap(app.buttons["photo-journal-close"])
        try tap(app.buttons["back"])
        XCTAssertEqual(app.staticTexts["body-active-count"].label, "3 active weigh-ins")
    }

    func testMealPhotoRemovesImageAndReturnsToTheSameMeal() throws {
        continueAfterFailure = false
        let app = launch()
        try tap(app.buttons["meal-journal"], scroll: app.scrollViews["workout-log-scroll"])
        let mealID = "2B973A97-E5F3-414E-B33B-2FD98240A14C"
        let mealRow = app.buttons.matching(
            NSPredicate(format: "identifier ==[c] %@", "meal-row-" + mealID)
        ).firstMatch
        try tap(mealRow, scroll: app.scrollViews["meal-list-scroll"])
        try tap(app.buttons["meal-photos"], scroll: app.scrollViews["meal-detail-scroll"])
        try count(app, 0)
        try tap(app.buttons["photo-new-preview"], scroll: app.scrollViews["photo-journal-scroll"])
        let context = app.staticTexts["photo-preview-parent"]
        XCTAssertTrue(context.waitForExistence(timeout: 5))
        XCTAssertTrue(
            context.label.lowercased().contains(mealID.lowercased())
                && context.label.contains("revision 1"))
        capture(app, "Photo04_ExactMealReference")
        try tap(app.buttons["photo-save-preview"], scroll: app.scrollViews["photo-preview-scroll"])
        try count(app, 1)
        let removal = try only(savedIDs(app)).replacingOccurrences(
            of: "photo-preview-saved-", with: "photo-remove-")
        try tap(app.buttons[removal], scroll: app.scrollViews["photo-journal-scroll"])
        try tap(app.buttons["photo-remove-confirm"], scroll: app.scrollViews["photo-remove-scroll"])
        try count(app, 0)
        try tap(app.buttons["photo-journal-close"])
        XCTAssertTrue(app.staticTexts["meal-detail-revision"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["meal-detail-revision"].label, "1")
        XCTAssertTrue(app.staticTexts["Oats with berries"].exists)
    }

    func testUnconfirmedSaveSurvivesClosingAndResumesSameImage() throws {
        continueAfterFailure = false
        let app = launch(extra: ["--ui-test-photo-ack-loss"])
        try open(app)
        try tap(app.buttons["photo-new-preview"], scroll: app.scrollViews["photo-journal-scroll"])
        try tap(app.buttons["photo-save-preview"], scroll: app.scrollViews["photo-preview-scroll"])
        XCTAssertTrue(app.staticTexts["photo-preview-unconfirmed"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["photo-save-preview"].label, "Retry save")
        try tap(app.buttons["photo-preview-close"])
        try count(app, 1)
        let durableID = try only(savedIDs(app))
        XCTAssertFalse(app.buttons["photo-new-preview"].exists)
        try tap(app.buttons["photo-journal-close"])
        try tap(app.buttons["sample-photo-journal"], scroll: app.scrollViews["workout-log-scroll"])
        try tap(
            app.buttons["photo-review-pending"], scroll: app.scrollViews["photo-journal-scroll"])
        XCTAssertTrue(app.staticTexts["photo-preview-unconfirmed"].waitForExistence(timeout: 5))
        try tap(app.buttons["photo-save-preview"], scroll: app.scrollViews["photo-preview-scroll"])
        try count(app, 1)
        XCTAssertEqual(savedIDs(app), [durableID])
        XCTAssertTrue(app.staticTexts["photo-action-message"].label.contains("already saved"))
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func launch(accessibility: Bool = false, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments =
            ["--ui-test-store", UUID().uuidString, "--ui-test-photo-journal"] + extra
        if accessibility {
            app.launchArguments += ["--ui-test-dark", "--ui-test-accessibility-text"]
        }
        app.launch()
        return app
    }
    private func open(_ app: XCUIApplication) throws {
        try tap(app.buttons["sample-photo-journal"], scroll: app.scrollViews["workout-log-scroll"])
        XCTAssertTrue(app.buttons["photo-reopen"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["photo-active-count"].waitForExistence(timeout: 5))
    }
    private func savePreview(_ app: XCUIApplication) throws {
        try tap(app.buttons["photo-new-preview"], scroll: app.scrollViews["photo-journal-scroll"])
        try tap(app.buttons["photo-save-preview"], scroll: app.scrollViews["photo-preview-scroll"])
        XCTAssertTrue(app.staticTexts["photo-action-message"].waitForExistence(timeout: 5))
    }
    private func savedIDs(_ app: XCUIApplication) -> [String] {
        app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "photo-preview-saved-")
        ).allElementsBoundByIndex.map(\.identifier)
    }
    private func count(_ app: XCUIApplication, _ number: Int) throws {
        let element = app.staticTexts["photo-active-count"]
        let text = "\(number) saved \(number == 1 ? "photo" : "photos")"
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label == %@", text), object: element)
        guard XCTWaiter.wait(for: [expectation], timeout: 6) == .completed else {
            throw CheckFailure.unavailable
        }
    }
    private func only(_ ids: [String]) throws -> String {
        XCTAssertEqual(ids.count, 1)
        guard let first = ids.first else { throw CheckFailure.unavailable }
        return first
    }
    private func tap(_ element: XCUIElement, scroll: XCUIElement? = nil) throws {
        _ = element.waitForExistence(timeout: 5)
        if let scroll {
            func visible() -> Bool {
                guard element.exists, element.isHittable else { return false }
                let frame = element.frame
                return scroll.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
            }
            for _ in 0..<10 {
                if visible() { break }
                if element.exists && !element.frame.isEmpty
                    && element.frame.midY < scroll.frame.minY
                {
                    scroll.swipeDown()
                } else {
                    scroll.swipeUp()
                }
            }
            for _ in 0..<10 {
                if visible() { break }
                scroll.swipeDown()
            }
        }
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(
                format: "exists == true AND hittable == true AND enabled == true"), object: element)
        guard XCTWaiter.wait(for: [ready], timeout: 5) == .completed else {
            throw CheckFailure.unavailable
        }
        element.tap()
    }
    private enum CheckFailure: Error { case unavailable }
}
