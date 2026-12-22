import XCTest

/// Trigger › Bluetooth: one box with several cameras (`-multiCam`), and one camera per box (`-triggerFleet`).
final class TriggerFleetUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch(_ flag: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-place.tab", "control", "-place.detail", "tr", "-demoMode", "AUTO SHOOT", flag]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 12))
        return app
    }

    @MainActor
    private func reach(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 where !element.waitForExistence(timeout: 3) || !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.exists, "\(element) on screen")
    }

    @MainActor
    func testPhoneNeedsAFreePlaceThenGroupShoots() {
        let app = launch("-multiCam")
        let enable = app.buttons["Enable HID"]
        reach(enable, in: app)
        XCTAssertFalse(enable.isEnabled, "three cameras fill the box")
        let shoot = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shoot selected'")).firstMatch
        reach(shoot, in: app)
        XCTAssertFalse(shoot.isEnabled, "nothing ticked yet")

        let pause = app.buttons["Pause"].firstMatch
        if !pause.isHittable { app.swipeDown() }
        pause.tap()
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: enable)
        waitForExpectations(timeout: 5)
        reach(enable, in: app)
        enable.tap()
        XCTAssertTrue(app.buttons["Stop HID"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Connect"].firstMatch.isEnabled, "full again: the paused camera waits")

        let phone = app.buttons["Select Phone"]
        if !phone.isHittable { app.swipeDown() }
        phone.tap()
        reach(shoot, in: app)
        XCTAssertTrue(shoot.isEnabled)
        shoot.tap()
        XCTAssertTrue(app.staticTexts["Shutter command sent"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testOneCameraOnEachBox() {
        let app = launch("-triggerFleet")
        let selectC = app.buttons["Select Box C"]
        reach(selectC, in: app)
        XCTAssertTrue(app.buttons["Select Box B"].exists)
        XCTAssertTrue(app.buttons["Forget phone"].exists, "another phone can still be forgotten")
        selectC.tap()
        XCTAssertTrue(app.buttons["Show all boxes"].waitForExistence(timeout: 5))
    }
}
