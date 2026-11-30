import Foundation
import XCTest

final class DiaryReviewUITests: XCTestCase {
    private let timeout: TimeInterval = 8

    @MainActor
    func testFactualReviewUpdatesOneMorningAndSurvivesReopen() throws {
        continueAfterFailure = false
        let app = launch()
        openReview(app)
        assertLabel(element(app, "review-sample-context"), "Sample data only")
        assertLabel(element(app, "review-horizon"), "Mornings through Thursday, Feb 22")
        assertCoverage(app, recorded: 2, missing: 2, upcoming: 3)
        screenshot(app, "Review 01 - factual week so far with explicit morning horizon")
        assertLabel(element(app, "review-energy-1"), "1 · Very low, 0 mornings")
        assertLabel(element(app, "review-energy-2"), "2 · Low, 1 morning")
        assertLabel(element(app, "review-energy-3"), "3 · Moderate, 1 morning")
        assertLabel(element(app, "review-energy-4"), "4 · High, 0 mornings")
        assertLabel(element(app, "review-energy-5"), "5 · Very high, 0 mornings")
        reveal(element(app, "review-energy-2"), in: app)
        screenshot(app, "Review 02 - counts of reported energy without interpolated days")
        assertLabel(element(app, "review-estimates-paired"), "Both estimates, 1 morning")
        assertLabel(element(app, "review-estimates-bedtimeOnly"), "Bedtime only, 0 mornings")
        assertLabel(element(app, "review-estimates-wakeOnly"), "Wake only, 1 morning")
        assertLabel(element(app, "review-estimates-neither"), "Neither estimate, 0 mornings")
        let scroll = app.scrollViews["week-review-scroll"]
        let sectionTop = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82)).press(
            forDuration: 0.08, thenDragTo: sectionTop)
        reveal(element(app, "review-estimates-paired"), in: app)
        screenshot(app, "Review 03 - estimate completeness among recorded check-ins")
        XCTAssertTrue(app.buttons["review-morning-2035-02-20"].label.contains("Not recorded"))
        XCTAssertFalse(
            app.buttons["review-morning-2035-02-23"].exists,
            "Upcoming mornings must not be exposed as observations")
        tap(app.buttons["review-morning-2035-02-19"], in: app)
        assertLabel(element(app, "diary-entry-day"), "Monday, Feb 19")
        tap(app.buttons["diary-energy-5"], in: app)
        tap(app.buttons["diary-save"], in: app)
        waitFor(element(app, "review-save-feedback"))
        assertCoverage(app, recorded: 2, missing: 2, upcoming: 3)
        assertLabel(element(app, "review-energy-3"), "3 · Moderate, 0 mornings")
        assertLabel(element(app, "review-energy-5"), "5 · Very high, 1 morning")
        assertLabel(element(app, "review-estimates-paired"), "Both estimates, 1 morning")
        XCTAssertEqual(app.buttons.matching(identifier: "review-morning-2035-02-19").count, 1)
        XCTAssertTrue(element(app, "review-snapshot-time").label.contains("Thu, Feb 22"))
        app.terminate()
        app.launch()
        openReview(app)
        assertCoverage(app, recorded: 2, missing: 2, upcoming: 3)
        assertLabel(element(app, "review-energy-5"), "5 · Very high, 1 morning")
        XCTAssertTrue(app.buttons["review-morning-2035-02-19"].label.contains("Energy 5 / 5"))
        reveal(element(app, "review-energy-3"), in: app)
        screenshot(app, "Review 04 - corrected source morning changes the reopened distribution")
    }

    @MainActor
    func testEmptyReviewKeepsGapsAndEnergyOnlyRemainsUnestimated() throws {
        continueAfterFailure = false
        let app = launch(extra: ["--ui-test-empty-diary"])
        openReview(app)
        assertCoverage(app, recorded: 0, missing: 4, upcoming: 3)
        waitFor(element(app, "review-empty"))
        XCTAssertFalse(
            app.descendants(matching: .any).matching(identifier: "review-energy-1").firstMatch
                .exists)
        XCTAssertFalse(
            app.descendants(matching: .any).matching(identifier: "review-estimates-paired")
                .firstMatch.exists)
        screenshot(app, "Review 05 - empty diary has dated gaps and no invented energy")
        tap(app.buttons["review-record-morning"], in: app)
        assertLabel(element(app, "diary-entry-day"), "Thursday, Feb 22")
        tap(app.buttons["diary-energy-4"], in: app)
        tap(app.buttons["diary-save"], in: app)
        waitFor(element(app, "review-save-feedback"))
        assertCoverage(app, recorded: 1, missing: 3, upcoming: 3)
        assertLabel(element(app, "review-energy-4"), "4 · High, 1 morning")
        assertLabel(element(app, "review-estimates-paired"), "Both estimates, 0 mornings")
        assertLabel(element(app, "review-estimates-neither"), "Neither estimate, 1 morning")
        reveal(element(app, "review-estimates-paired"), in: app)
        screenshot(app, "Review 06 - a reported rating does not invent sleep estimates")
    }

    @MainActor
    func testLargestDarkReviewKeepsFactsAndDatedDrilldownReadable() throws {
        continueAfterFailure = false
        let app = launch(extra: ["--ui-test-dark", "--ui-test-accessibility-text"])
        openReview(app)
        let horizon = element(app, "review-horizon")
        XCTAssertGreaterThanOrEqual(
            horizon.frame.height, 44,
            "The review date label must honor accessibility text size")
        assertCoverage(app, recorded: 2, missing: 2, upcoming: 3)
        reveal(element(app, "review-coverage"), in: app)
        screenshot(app, "Review A11y 01 - dark weekly coverage at largest text")
        let rating = element(app, "review-energy-3")
        reveal(rating, in: app)
        XCTAssertLessThanOrEqual(rating.frame.maxX, app.frame.maxX + 1)
        XCTAssertGreaterThanOrEqual(rating.frame.minX, app.frame.minX - 1)
        screenshot(app, "Review A11y 02 - readable ordinal rating counts")
        tap(app.buttons["review-morning-2035-02-19"], in: app)
        assertLabel(element(app, "diary-entry-day"), "Monday, Feb 19")
        XCTAssertEqual(app.buttons["diary-energy-3"].value as? String, "Selected")
        tap(app.buttons["back"], in: app)
        waitFor(element(app, "review-coverage"))
        reveal(element(app, "review-estimates-wakeOnly"), in: app)
        screenshot(app, "Review A11y 03 - estimate completeness and source-morning navigation")
        tap(app.buttons["back"], in: app)
        waitFor(app.buttons["diary-today"])
    }

    @MainActor private func launch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-store", UUID().uuidString, "--ui-test-empty-log"] + extra
        app.launch()
        waitFor(app.buttons["sleep-energy"])
        return app
    }

    @MainActor private func openReview(_ app: XCUIApplication) {
        tap(app.buttons["sleep-energy"], in: app)
        tap(app.buttons["week-in-review"], in: app)
        waitFor(element(app, "review-coverage"))
    }

    @MainActor private func assertCoverage(
        _ app: XCUIApplication, recorded: Int, missing: Int, upcoming: Int
    ) {
        assertLabel(element(app, "review-coverage"), "\(recorded) of 4 mornings recorded")
        assertLabel(element(app, "review-missing-count"), "\(missing) not recorded")
        assertLabel(element(app, "review-upcoming-count"), "\(upcoming) upcoming")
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
            "diary-estimate-scroll", "diary-editor-scroll", "week-review-scroll",
            "diary-week-scroll", "workout-log-scroll",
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
