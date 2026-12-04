import XCTest

/// Copy to my Mac with generated data: the switch, the ready time and turning it off.
/// The runner then takes the copy from this simulator with the Mac job and opens it in Pulse for Mac.
@MainActor
final class PersonalReplicaUITests: XCTestCase {
    private let app = XCUIApplication()

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func reveal(_ element: XCUIElement) {
        if !element.waitForExistence(timeout: 5) {
            for _ in 0..<8 where !element.exists { app.swipeUp() }
        }
        for _ in 0..<3 where element.exists && !element.isHittable { app.swipeUp() }
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openSwitch() -> XCUIElement {
        app.launchEnvironment["PULSE_PERSONAL_NOW"] = "2026-12-09T03:00:00Z"
        app.launchEnvironment["PULSE_PERSONAL_TIME_ZONE"] = "America/Mazatlan"
        app.launchEnvironment["PULSE_PERSONAL_HEALTH"] = "synthetic"
        app.launchEnvironment["PULSE_PERSONAL_SEED"] = "trends"
        app.launch()
        let open = item("personal.health.open")
        reveal(open)
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()
        let toggle = app.switches["personal.replica.toggle"]
        reveal(toggle)
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        return toggle
    }

    private func flip(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }

    func testCopyToMyMacTurnsOnShowsReadyAndTurnsOff() {
        let toggle = openSwitch()
        XCTAssertEqual(toggle.value as? String, "0", "Copy to my Mac starts off.")
        XCTAssertTrue(
            app.staticTexts.containing(
                NSPredicate(format: "label CONTAINS %@", "Nothing goes to the internet")
            ).firstMatch.exists)
        flip(toggle)
        XCTAssertEqual(toggle.value as? String, "1")
        let ready = item("personal.replica.ready")
        reveal(ready)
        XCTAssertTrue(ready.waitForExistence(timeout: 15), "The copy for the Mac is prepared.")
        capture("replica-on")

        flip(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(ready.waitForExistence(timeout: 2), "Turning it off hides the ready time.")
        flip(toggle)
        XCTAssertTrue(
            ready.waitForExistence(timeout: 15), "Turning it on again prepares a new copy.")
    }

    /// Runs after the Mac job took the copy. Off, on and off again without waiting: a snapshot may still be
    /// in progress when it goes off. The runner then checks that the Mac job removes its copy.
    func testTurningItOffAtOnceStaysOff() {
        let toggle = openSwitch()
        XCTAssertEqual(toggle.value as? String, "1", "The copy is still on from the first test.")
        flip(toggle)
        flip(toggle)
        flip(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(
            item("personal.replica.ready").waitForExistence(timeout: 5), "Off stays off.")
        capture("replica-off")
    }
}
