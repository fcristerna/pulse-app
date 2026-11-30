import XCTest

@MainActor
final class StrengthTemplateUITests: XCTestCase {
    func testSwapOpensCatalogNamesWithoutLoggingIntendedSets() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString, "--ui-test-empty-log"]
        app.launch()

        let today = app.scrollViews["workout-log-scroll"]
        let entry = app.buttons["strength-templates"]
        XCTAssertTrue(today.waitForExistence(timeout: 10))
        for _ in 0..<8 {
            if entry.exists && entry.isHittable
                && today.frame.insetBy(dx: 0, dy: 8).contains(entry.frame)
            {
                break
            }
            today.swipeUp()
        }
        XCTAssertTrue(entry.exists && entry.isHittable && today.frame.contains(entry.frame))
        entry.tap()

        let scroll = app.scrollViews["strength-templates-scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        XCTAssertEqual(
            app.staticTexts["strength-template-exercise-press"].label, "Barbell Bench Press")
        XCTAssertTrue(app.staticTexts["strength-template-target-press"].label.contains("2 sets"))
        app.buttons["strength-template-swaps-press"].tap()
        app.buttons["strength-template-option-dumbbell-bench-press"].tap()
        XCTAssertEqual(
            app.staticTexts["strength-template-exercise-press"].label, "Dumbbell Bench Press")
        capture(app, "StrengthTemplate01_ScopedSwap")

        app.buttons["strength-template-open-draft"].tap()
        let editor = app.scrollViews["workout-editor-scroll"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let choice = app.staticTexts["exercise-catalog-name-0"]
        for _ in 0..<5 {
            if choice.exists && choice.isHittable { break }
            editor.swipeUp()
        }
        XCTAssertEqual(choice.label, "Dumbbell Bench Press")
        XCTAssertTrue(app.buttons["add-set-0"].exists)
        XCTAssertFalse(
            app.descendants(matching: .any).matching(identifier: "actual-set-0-0").firstMatch.exists
        )
        XCTAssertFalse(app.staticTexts["save-feedback"].exists)
        capture(app, "StrengthTemplate02_ActualDetailsBlank")
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
