import XCTest

/// Trigger, Timelapse and Trail each fit one iPhone screen: the last control sits above the tab bar
/// without scrolling.
final class OneScreenUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch(_ page: String, _ mode: String, _ extra: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-place.tab", "control", "-place.detail", page, "-demoMode", mode] + extra
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15))
        return app
    }

    @MainActor
    private func assertAboveTabBar(_ element: XCUIElement, in app: XCUIApplication, _ name: String) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "\(name) on screen")
        let over = element.frame.maxY - app.tabBars.firstMatch.frame.minY
        XCTAssertLessThanOrEqual(over, 0, "\(name) is \(over) pt under the tab bar")
    }

    @MainActor
    func testTriggerFits() {
        let app = launch("tr", "AUTO SHOOT", "-multiCam")
        XCTAssertTrue(app.staticTexts["Focus Delay"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Test shutter"].exists)
        app.buttons["Test half press"].tap()
        let shoot = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shoot selected'")).firstMatch
        assertAboveTabBar(shoot, in: app, "Shoot selected")
    }

    @MainActor
    func testTimelapsePresetSetsTheCameraAndFits() {
        let app = launch("tp", "TIMELAPSE", "-demoCamera", "sony")
        XCTAssertTrue(app.staticTexts["Video FPS"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Half Press G1"].exists)
        let milky = app.buttons["Milky Way 12 s"]
        XCTAssertTrue(milky.waitForExistence(timeout: 5))
        for _ in 0..<3 where !milky.isHittable { app.buttons["Clouds 3 s"].swipeLeft() }
        milky.tap()
        assertAboveTabBar(app.staticTexts["Settle Delay"], in: app, "Settle Delay")
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'ISO 6400'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), "the camera took the preset")
    }

    @MainActor
    func testTrailFits() {
        let app = launch("tl", "TRAIL MODE")
        assertAboveTabBar(app.staticTexts["End Delay"], in: app, "End Delay")
        XCTAssertFalse(app.staticTexts["Min Signal"].exists)
        XCTAssertFalse(app.staticTexts["Half Press G1"].exists)
    }
}
