import XCTest

/// Runs the real app on the iPhone Simulator against the built-in demo box.
final class DemoUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-demo", "-place.tab", "dashboard", "-place.detail", "", "-demoMode", "AUTO SHOOT"]
        app.launch()
    }

    func testEveryTabOpens() {
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 10))
        for name in ["Control", "Live View", "Device", "Dashboard"] {
            let button = tabs.buttons[name]
            XCTAssertTrue(button.waitForExistence(timeout: 5), "tab \(name) missing")
            button.tap()
            XCTAssertTrue(button.isSelected, "tab \(name) did not open")
        }
    }

    func testDeviceScreenOffersLeavingTheDemo() {
        app.tabBars.buttons["Device"].tap()
        let leave = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Leave demo'")).firstMatch
        XCTAssertTrue(leave.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["WiFi router"].exists, "connection card shows the router row")
        XCTAssertTrue(app.staticTexts["Bluetooth"].exists, "connection card shows the Bluetooth row")
    }

    /// The demo Auto Shoot box starts running, so: two-tap Stop, then Start again.
    func testTwoTapStopThenStart() {
        app.terminate()
        app.launchArguments = ["-demo", "-place.tab", "control", "-place.detail", "as", "-demoMode", "AUTO SHOOT"]
        app.launch()
        let start = app.buttons["Start"]
        let stop = app.buttons["Stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        waitEnabled(stop)

        stop.tap()
        let confirm = app.buttons["Tap to confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 2), "first tap only arms Stop")
        XCTAssertFalse(start.isEnabled, "one tap must not stop the box")
        confirm.tap()
        waitEnabled(start)

        start.tap()
        waitEnabled(stop)
        XCTAssertFalse(start.isEnabled)
    }

    private func waitEnabled(_ element: XCUIElement, timeout: TimeInterval = 8) {
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }
}
