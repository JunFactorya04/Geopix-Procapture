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
    }

    func testStartThenTwoTapStop() {
        app.terminate()
        app.launchArguments = ["-demo", "-place.tab", "control", "-place.detail", "as", "-demoMode", "AUTO SHOOT"]
        app.launch()
        let start = app.buttons["Start"]
        let enabled = NSPredicate(format: "isEnabled == true")
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        expectation(for: enabled, evaluatedWith: start)
        waitForExpectations(timeout: 8)
        start.tap()

        let stop = app.buttons["Stop"]
        expectation(for: enabled, evaluatedWith: stop)
        waitForExpectations(timeout: 8)
        stop.tap()
        let confirm = app.buttons["Tap to confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 2), "first tap only arms Stop")
        confirm.tap()
        expectation(for: enabled, evaluatedWith: app.buttons["Start"])
        waitForExpectations(timeout: 8)
    }
}
