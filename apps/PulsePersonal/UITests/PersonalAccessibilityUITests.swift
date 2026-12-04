import XCTest

/// Apple's automated accessibility audit on the Health and Trends screens, at the default and the largest
/// text size. It does not replace listening to the screens with VoiceOver.
@MainActor
final class PersonalAccessibilityUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(largeText: Bool, appearance: String) {
        app.launchEnvironment["PULSE_PERSONAL_NOW"] = "2026-12-09T03:00:00Z"
        app.launchEnvironment["PULSE_PERSONAL_TIME_ZONE"] = "America/Mazatlan"
        app.launchEnvironment["PULSE_PERSONAL_HEALTH"] = "synthetic"
        app.launchEnvironment["PULSE_PERSONAL_SEED"] = "trends"
        app.launchEnvironment["PULSE_PERSONAL_TWO_APPS"] = "1"
        app.launchEnvironment["PULSE_PERSONAL_APPEARANCE"] = appearance
        if largeText {
            app.launchArguments = [
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            ]
        }
        app.launch()
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func open(_ element: XCUIElement, until arrived: XCUIElement? = nil) {
        // At the largest text a favorite card is taller than half the screen: find the row, then let
        // the tap scroll it into view.
        // Down the list first, then back up past where the search started.
        for _ in 0..<14 where !element.exists { app.swipeUp(velocity: .slow) }
        for _ in 0..<30 where !element.exists { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        element.tap()
        guard let arrived else { return }
        // A tap that only stops a scroll is repeated once.
        if !arrived.waitForExistence(timeout: 5) { element.tap() }
        XCTAssertTrue(arrived.waitForExistence(timeout: 10))
    }

    private func back() {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    }

    private func audit(_ screen: String, _ found: inout [String]) throws {
        // Sheets and pushes finish animating before colors are measured.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = screen; shot.lifetime = .keepAlways
        add(shot)
        var issues: [String] = []
        // iOS also softens content for about 40 points below the top bar, so a section title there is
        // measured through the fade.
        let top =
            (app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY : 0)
            + 40
        let tabs = app.tabBars.firstMatch
        // iOS fades content for about 60 points above its floating bar.
        let bottom = (tabs.exists && tabs.isHittable ? tabs.frame.minY : app.frame.maxY - 90) - 60
        let enforced: XCUIAccessibilityAuditType = [
            .hitRegion, .sufficientElementDescription, .trait, .contrast,
        ]
        try app.performAccessibilityAudit { issue in
            let frame = issue.element?.frame ?? .null
            let uncovered = !frame.isNull && frame.minY >= top && frame.maxY <= bottom
            // Enforced: descriptions, traits, touch areas, and contrast that fails on uncovered text. Everything
            // else stays in the attached list: text under the translucent bars, system headers and buttons,
            // and text that iOS itself draws in its secondary gray ("nearly passed").
            let contrastFails =
                issue.auditType != .contrast
                || (uncovered && issue.compactDescription == "Contrast failed")
            let mark = enforced.contains(issue.auditType) && contrastFails ? "FAIL" : "note"
            let element =
                issue.element.map {
                    "\($0.elementType.rawValue) id='\($0.identifier)' label='\($0.label)'"
                } ?? "no element"
            issues.append(
                "\(mark) \(screen): \(issue.compactDescription) [\(issue.auditType.rawValue)] \(element)"
            )
            return true
        }
        found += issues
    }

    private func walk(largeText: Bool, appearance: String) throws -> [String] {
        let tag = (largeText ? "large" : "default") + "-" + appearance
        var found: [String] = []
        launch(largeText: largeText, appearance: appearance)
        XCTAssertTrue(app.tabBars.buttons["Trends"].waitForExistence(timeout: 15))
        try audit("\(tag)-today", &found)
        open(item("personal.health.open"), until: app.navigationBars["Data health"])
        try audit("\(tag)-data-health", &found)
        back()
        open(item("personal.health.review"), until: app.navigationBars["Review workouts"])
        try audit("\(tag)-review-list", &found)
        open(
            app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH 'personal.health.pending.'")
            ).firstMatch, until: item("personal.save"))
        XCTAssertTrue(item("personal.save").waitForExistence(timeout: 10))
        try audit("\(tag)-review-form", &found)
        app.buttons["Cancel"].tap()
        app.tabBars.buttons["Trends"].tap()
        XCTAssertTrue(item("personal.trends.status").waitForExistence(timeout: 10))
        try audit("\(tag)-trends", &found)
        // Favorites in screen order, so each one is found by scrolling down the list.
        open(item("personal.favorite.sleep.asleep"), until: app.navigationBars["Time asleep"])
        try audit("\(tag)-sleep-detail", &found)
        back()
        open(
            item("personal.favorite.heart.resting"), until: app.navigationBars["Resting heart rate"]
        )
        try audit("\(tag)-recovery-detail", &found)
        back()
        open(item("personal.trends.training"), until: app.navigationBars["Training volume"])
        try audit("\(tag)-training-detail", &found)
        app.terminate()
        return found
    }

    private func report(_ found: [String], _ name: String) {
        let text = XCTAttachment(
            string: found.isEmpty ? "no issues" : found.joined(separator: "\n"))
        text.name = name; text.lifetime = .keepAlways
        add(text)
        XCTAssertEqual(found.filter { $0.hasPrefix("FAIL") }, [], name)
    }

    func testDefaultTextLight() throws {
        report(try walk(largeText: false, appearance: "light"), "audit-default-light")
    }
    func testDefaultTextDark() throws {
        report(try walk(largeText: false, appearance: "dark"), "audit-default-dark")
    }
    func testLargestText() throws {
        report(try walk(largeText: true, appearance: "light"), "audit-large-light")
    }
}
