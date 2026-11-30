import Foundation
import XCTest

final class ExercisePickerUITests: XCTestCase {
    private let timeout: TimeInterval = 8
    private let seatedID = "seated-cable-row"
    private let pulldownID = "lat-pulldown"
    private let expectedNames: Set<String> = ["Seated Cable Row", "Lat Pulldown"]

    @MainActor
    func testRecentExercisesCanBeRecordedWithoutTypingAndSurviveRelaunch() throws {
        continueAfterFailure = false
        let app = launchIsolatedDemo()
        openPicker(app)

        assertValue(app.buttons["catalog-recents"], equals: "Selected")
        waitFor(app.buttons["catalog-pick-\(seatedID)"])
        waitFor(app.buttons["catalog-pick-\(pulldownID)"])
        XCTAssertFalse(
            app.keyboards.firstMatch.exists,
            "Opening Recents must not summon the keyboard")
        screenshot(app, named: "Picker 01 - Recents with exercise artwork")

        tap(app.buttons["catalog-pick-\(seatedID)"], in: app)
        tap(app.buttons["catalog-pick-\(pulldownID)"], in: app)
        assertValue(app.buttons["catalog-pick-\(seatedID)"], equals: "Selected")
        assertValue(app.buttons["catalog-pick-\(pulldownID)"], equals: "Selected")
        assertLabel(app.buttons["catalog-confirm"], equals: "Add 2 exercises")
        XCTAssertFalse(
            app.keyboards.firstMatch.exists,
            "Selecting existing exercises must remain a typing-free flow")
        screenshot(app, named: "Picker 02 - two recent exercises selected")
        tap(app.buttons["catalog-confirm"], in: app)

        waitFor(app.buttons["feeling-steady"])
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        screenshot(app, named: "Picker 03 - chosen exercises in the workout")
        tap(app.buttons["feeling-steady"], in: app)
        tap(app.buttons["save-workout"], in: app)
        waitFor(identified(app, "save-feedback"))
        assertSavedNames(app)

        navigate(app, to: "history")
        let combined = combinedSessionRows(app)
        waitFor(combined.firstMatch)
        XCTAssertEqual(
            combined.count, 1,
            "The two separately seeded exercises must create only one new combined session")
        let sessionIdentifier = combined.firstMatch.identifier
        XCTAssertTrue(sessionIdentifier.hasPrefix("session-"))

        app.terminate()
        app.launch()
        navigate(app, to: "history")
        let persisted = app.buttons.matching(identifier: sessionIdentifier)
        waitFor(persisted.firstMatch)
        XCTAssertEqual(
            persisted.count, 1, "Relaunch must preserve the same single session identity")
        XCTAssertEqual(
            combinedSessionRows(app).count, 1,
            "Relaunch must not duplicate the saved selection")
        screenshot(app, named: "Picker 04 - saved combined session after relaunch")
        tap(persisted.firstMatch, in: app)

        waitFor(identified(app, "session-detail"))
        assertLabel(identified(app, "session-source"), equals: "Manual")
        assertLabel(identified(app, "session-version"), equals: "Revision 1")
        assertLabel(identified(app, "session-feeling"), equals: "Steady")
        assertSavedNames(app)
        for index in 0..<2 {
            assertLabel(
                identified(app, "session-exercise-load-\(index)"), equals: "Load not recorded")
            assertLabel(
                identified(app, "session-exercise-reps-\(index)"), equals: "Reps not recorded")
        }
        screenshot(app, named: "Picker 05 - persisted exercises with unknown quantities")

        tap(app.buttons["correct-session"], in: app)
        let linkedNames = Set((0..<2).map { identified(app, "exercise-catalog-name-\($0)").label })
        XCTAssertEqual(linkedNames, expectedNames)
        XCTAssertFalse(
            app.keyboards.firstMatch.exists,
            "Correcting an effort must not require retyping linked exercises")
        tap(app.buttons["feeling-hard"], in: app)
        tap(app.buttons["save-workout"], in: app)
        waitFor(identified(app, "save-feedback"))
        assertLabel(identified(app, "session-version"), equals: "Revision 2")
        assertLabel(identified(app, "session-feeling"), equals: "Hard")
        assertSavedNames(app)
        navigate(app, to: "history")
        XCTAssertEqual(app.buttons.matching(identifier: sessionIdentifier).count, 1)
        XCTAssertEqual(combinedSessionRows(app).count, 1)
        screenshot(app, named: "Picker 05b - correction keeps the same linked session")
    }

    @MainActor
    func testSpanishSearchKeepsDistinctVariantsAndSelectionAcrossFilters() throws {
        continueAfterFailure = false
        let app = launchIsolatedDemo()
        openPicker(app)

        // Text input is deliberate in this separate search test. The recording
        // acceptance test above never types into either search or exercise fields.
        enterQuery("remo sentado en polea", in: app)
        let seated = app.buttons["catalog-pick-\(seatedID)"]
        waitFor(seated)
        XCTAssertTrue(
            seated.label.contains("Seated Cable Row"),
            "The Spanish alias must resolve to the canonical cable-row entry")
        tap(seated, in: app)
        assertValue(seated, equals: "Selected")

        let star = app.buttons["catalog-favorite-\(seatedID)"]
        assertValue(star, equals: "Not favorite")
        tap(star, in: app)
        assertValue(star, equals: "Favorite")

        clearQuery(in: app)
        tap(app.buttons["catalog-favorites"], in: app)
        assertValue(app.buttons["catalog-favorites"], equals: "Selected")
        assertValue(app.buttons["catalog-pick-\(seatedID)"], equals: "Selected")
        assertValue(app.buttons["catalog-favorite-\(seatedID)"], equals: "Favorite")

        tap(app.buttons["catalog-all"], in: app)
        enterQuery("remo", in: app)
        let variants = [
            ("seated-cable-row", "Seated Cable Row"),
            ("seated-lever-row", "Seated Lever Row"),
            ("rowing-ergometer", "Indoor Rowing"),
        ]
        for (identifier, name) in variants {
            let row = app.buttons["catalog-pick-\(identifier)"]
            waitFor(row)
            XCTAssertTrue(
                row.label.contains(name),
                "A generic row query must retain separate exercise identities")
        }
        assertValue(app.buttons["catalog-pick-\(seatedID)"], equals: "Selected")
        tap(app.buttons["catalog-pick-seated-lever-row"], in: app)
        assertValue(app.buttons["catalog-pick-seated-lever-row"], equals: "Selected")
        assertLabel(app.buttons["catalog-confirm"], equals: "Add 2 exercises")
        screenshot(app, named: "Picker 06 - Spanish query preserves distinct row variants")

        clearQuery(in: app)
        tap(app.buttons["catalog-recents"], in: app)
        assertValue(app.buttons["catalog-recents"], equals: "Selected")
        assertValue(app.buttons["catalog-pick-\(seatedID)"], equals: "Selected")
        assertLabel(app.buttons["catalog-confirm"], equals: "Add 2 exercises")

        tap(app.buttons["catalog-favorites"], in: app)
        assertValue(app.buttons["catalog-favorites"], equals: "Selected")
        assertValue(app.buttons["catalog-pick-\(seatedID)"], equals: "Selected")
        assertValue(app.buttons["catalog-favorite-\(seatedID)"], equals: "Favorite")
        assertLabel(app.buttons["catalog-confirm"], equals: "Add 2 exercises")
        screenshot(app, named: "Picker 07 - Favorites retains selections across query and tabs")
        tap(app.buttons["catalog-cancel"], in: app)
        waitFor(app.buttons["add-exercises"])
    }

    @MainActor
    func testFiltersEmptySearchRecoveryAndAlreadyAddedEntries() throws {
        continueAfterFailure = false
        let app = launchIsolatedDemo()
        openPicker(app)
        tap(app.buttons["catalog-all"], in: app)
        tap(app.buttons["catalog-filters"], in: app)
        tap(app.buttons["catalog-equipment-cable-machine"], in: app)
        tap(app.buttons["catalog-muscle-back"], in: app)
        tap(app.buttons["catalog-filters-done"], in: app)
        assertValue(app.buttons["catalog-filters"], equals: "2 active")
        waitFor(app.buttons["catalog-pick-\(seatedID)"])
        waitFor(app.buttons["catalog-pick-\(pulldownID)"])
        screenshot(app, named: "Picker 08 - cable and back filters")

        enterQuery("Seated Lever Row", in: app)
        waitFor(identified(app, "catalog-empty"))
        XCTAssertFalse(
            app.buttons["catalog-pick-seated-lever-row"].exists,
            "A lever-machine exercise must not pass the cable filter")
        tap(app.buttons["catalog-empty-clear-search"], in: app)
        assertValue(app.buttons["catalog-filters"], equals: "2 active")
        waitFor(app.buttons["catalog-pick-\(seatedID)"])

        enterQuery("zznoexercisematch", in: app)
        waitFor(identified(app, "catalog-empty"))
        screenshot(app, named: "Picker 09 - no-match search with a recovery action")
        tap(app.buttons["catalog-empty-clear-search"], in: app)
        tap(app.buttons["catalog-clear-filters"], in: app)
        assertValue(app.buttons["catalog-filters"], equals: "None")
        tap(app.buttons["catalog-recents"], in: app)
        tap(app.buttons["catalog-pick-\(seatedID)"], in: app)
        tap(app.buttons["catalog-confirm"], in: app)

        waitFor(identified(app, "exercise-catalog-name-0"))
        tap(app.buttons["add-exercises"], in: app)
        let existing = app.buttons["catalog-pick-\(seatedID)"]
        assertValue(existing, equals: "Already added")
        XCTAssertFalse(
            existing.isEnabled,
            "An existing exercise must not be selected for a duplicate draft row")
        let star = app.buttons["catalog-favorite-\(seatedID)"]
        XCTAssertTrue(star.isEnabled, "Already-added status must not disable favorites")
        tap(star, in: app)
        assertValue(star, equals: "Favorite")
        tap(app.buttons["catalog-pick-\(pulldownID)"], in: app)
        assertLabel(app.buttons["catalog-confirm"], equals: "Add 1 exercise")
        screenshot(app, named: "Picker 10 - already added and newly selected are distinct")

        tap(app.buttons["catalog-selection"], in: app)
        tap(app.buttons["catalog-remove-\(pulldownID)"], in: app)
        waitFor(identified(app, "catalog-selection-empty"))
        tap(app.buttons["catalog-selection-done"], in: app)
        XCTAssertFalse(app.buttons["catalog-confirm"].isEnabled)
        assertValue(app.buttons["catalog-pick-\(seatedID)"], equals: "Already added")
        tap(app.buttons["catalog-pick-\(pulldownID)"], in: app)
        tap(app.buttons["catalog-confirm"], in: app)
        let names = Set((0..<2).map { identified(app, "exercise-catalog-name-\($0)").label })
        XCTAssertEqual(names, expectedNames)
        XCTAssertFalse(
            app.staticTexts["exercise-catalog-name-2"].exists,
            "Returning to the picker must not append a duplicate existing exercise")
    }

    @MainActor
    func testCustomPathKeepsPendingCatalogSelections() throws {
        continueAfterFailure = false
        let app = launchIsolatedDemo()
        openPicker(app)
        tap(app.buttons["catalog-pick-\(seatedID)"], in: app)
        assertLabel(
            app.buttons["catalog-custom"], equals: "Keep selection and add a custom exercise")
        tap(app.buttons["catalog-custom"], in: app)
        assertLabel(identified(app, "exercise-catalog-name-0"), equals: "Seated Cable Row")
        let custom = app.textFields["exercise-name-1"]
        waitFor(custom)
        let value = custom.value as? String ?? ""
        XCTAssertTrue(value.isEmpty || value == custom.placeholderValue)
    }

    @MainActor
    func testLargestAccessibilityTextInDarkAppearance() throws {
        continueAfterFailure = false
        let app = launchIsolatedDemo(extraArguments: [
            "--ui-test-dark", "--ui-test-accessibility-text",
        ])
        openPicker(app)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let title = app.staticTexts["catalog-title"]
        waitFor(title)
        XCTAssertGreaterThanOrEqual(
            title.frame.height, 44, "The picker title must honor the accessibility text size")
        let tabs = [app.buttons["catalog-recents"], app.buttons["catalog-favorites"]]
        waitFor(tabs[1])
        XCTAssertLessThanOrEqual(
            tabs[0].frame.maxY, tabs[1].frame.minY,
            "The picker must switch to its stacked tab layout at this text size")
        screenshot(app, named: "Picker A11y 01 - dark Recent at largest accessibility size")
        tap(app.buttons["catalog-pick-\(seatedID)"], in: app)
        let confirm = app.buttons["catalog-confirm"]
        waitFor(confirm)
        XCTAssertTrue(confirm.isHittable)
        XCTAssertGreaterThanOrEqual(confirm.frame.height, 52)
        XCTAssertLessThanOrEqual(confirm.frame.maxX, app.frame.maxX + 1)
        XCTAssertGreaterThanOrEqual(confirm.frame.minX, app.frame.minX - 1)
        screenshot(app, named: "Picker A11y 02 - dark selected exercise and visible add action")
        tap(app.buttons["catalog-filters"], in: app)
        waitFor(app.buttons["catalog-filters-done"])
        screenshot(app, named: "Picker A11y 03 - native filters with large text")
        tap(app.buttons["catalog-filters-done"], in: app)
        tap(app.buttons["catalog-selection"], in: app)
        waitFor(app.buttons["catalog-remove-\(seatedID)"])
        waitFor(app.buttons["catalog-selection-done"])
        screenshot(app, named: "Picker A11y 04 - selected exercise review in dark appearance")
        tap(app.buttons["catalog-selection-done"], in: app)
        tap(app.buttons["catalog-cancel"], in: app)
    }

    @MainActor
    private func launchIsolatedDemo(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString] + extraArguments
        app.launch()
        return app
    }

    @MainActor
    private func openPicker(_ app: XCUIApplication) {
        navigate(app, to: "today")
        tap(app.buttons["log-workout"], in: app)
        tap(app.buttons["add-exercises"], in: app)
        waitFor(app.textFields["catalog-search"])
        waitFor(app.buttons["catalog-recents"])
    }

    @MainActor
    private func enterQuery(_ query: String, in app: XCUIApplication) {
        let search = app.textFields["catalog-search"]
        waitFor(search)
        let value = search.value as? String ?? ""
        XCTAssertTrue(
            value.isEmpty || value == search.placeholderValue,
            "Clear the existing query using the visible control before entering another")
        tap(search, in: app)
        search.typeText(query)
        let done = app.buttons["keyboard-done"]
        if done.exists { tap(done, in: app) }
    }

    @MainActor
    private func clearQuery(in app: XCUIApplication) {
        tap(app.buttons["catalog-clear-search"], in: app)
        let search = app.textFields["catalog-search"]
        let cleared = XCTNSPredicateExpectation(
            predicate: NSPredicate(
                format: "value == %@ OR value == %@", "", search.placeholderValue ?? ""),
            object: search)
        XCTAssertEqual(
            XCTWaiter.wait(for: [cleared], timeout: timeout), .completed,
            "The clear-search control must clear the visible query")
    }

    @MainActor
    private func combinedSessionRows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
                "session-", "Seated Cable Row", "Lat Pulldown"))
    }

    @MainActor
    private func assertSavedNames(_ app: XCUIApplication) {
        let names = Set((0..<2).map { identified(app, "saved-exercise-\($0)").label })
        XCTAssertEqual(names, expectedNames, "Both selected canonical exercises must be saved")
    }

    @MainActor
    private func navigate(_ app: XCUIApplication, to identifier: String) {
        let back = app.buttons["back"]
        if back.exists { tap(back, in: app) }
        let views = app.buttons["workout-destination-menu"]
        if views.exists { tap(views, in: app) }
        tap(app.buttons[identifier], in: app)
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
    private func identified(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        waitFor(element)
        return element
    }

    @MainActor
    private func tap(
        _ element: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if !(element.exists && element.isHittable) {
            let identifiers = [
                "catalog-filters-scroll", "catalog-selection-scroll", "catalog-scroll",
                "workout-editor-scroll", "session-detail-scroll", "workout-log-scroll",
            ]
            let scroll =
                identifiers.map { app.scrollViews[$0] }.first { $0.exists && $0.isHittable }
                ?? app.scrollViews.firstMatch
            if scroll.exists {
                for _ in 0..<7 {
                    if element.exists && element.isHittable { break }
                    if element.exists && element.frame.midY < scroll.frame.midY {
                        scroll.swipeDown()
                    } else {
                        scroll.swipeUp()
                    }
                }
            }
        }
        if element.exists && element.isHittable {
            element.tap()
            return
        }
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [ready], timeout: timeout), .completed,
            "Control did not become hittable: \(element)", file: file, line: line)
        element.tap()
    }

    @MainActor
    private func assertValue(_ element: XCUIElement, equals value: String) {
        waitFor(element)
        if element.value as? String == value { return }
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expected], timeout: timeout), .completed,
            "Expected \(element.identifier) to have value \(value), received \(String(describing: element.value))"
        )
    }

    @MainActor
    private func assertLabel(_ element: XCUIElement, equals value: String) {
        waitFor(element)
        if element.label == value { return }
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", value), object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [expected], timeout: timeout), .completed,
            "Expected label \(value), received \(element.label)")
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
