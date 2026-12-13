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
        for name in ["Control", "Live View", "Connect", "Dashboard"] {
            let button = tabs.buttons[name]
            XCTAssertTrue(button.waitForExistence(timeout: 5), "tab \(name) missing")
            button.tap()
            XCTAssertTrue(button.isSelected, "tab \(name) did not open")
        }
    }

    func testConnectScreenShowsEveryLinkAndLeavingTheDemo() {
        app.tabBars.buttons["Connect"].tap()
        let leave = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Leave demo'")).firstMatch
        XCTAssertTrue(leave.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["WiFi router"].exists, "connection card shows the router row")
        XCTAssertTrue(app.staticTexts["Bluetooth"].exists, "connection card shows the Bluetooth row")
        XCTAssertTrue(app.staticTexts["Box WiFi"].exists, "connection card shows the box WiFi row")
        XCTAssertTrue(app.staticTexts["Box Bluetooth"].exists, "camera + phone remote card")
        XCTAssertTrue(app.staticTexts["Sony + Phone"].exists, "demo box links camera and phone remote at once")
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

        // The first tap only arms Stop for 3 s; slow CI snapshots can outlast that, so retry.
        var stopped = false
        for _ in 0..<3 where !stopped {
            app.buttons["Stop"].tap()
            let confirm = app.buttons["Tap to confirm"]
            guard confirm.waitForExistence(timeout: 2) else { Thread.sleep(forTimeInterval: 3.5); continue }
            confirm.tap()
            stopped = start.waitForEnabled(timeout: 5)
            if !stopped { Thread.sleep(forTimeInterval: 3.5) } // let Stop disarm before retrying
        }
        XCTAssertTrue(stopped, "two taps stop the box")

        start.tap()
        waitEnabled(stop)
        XCTAssertFalse(start.isEnabled)
    }

    private func waitEnabled(_ element: XCUIElement, timeout: TimeInterval = 8) {
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }
}

private extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if exists && isEnabled { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return exists && isEnabled
    }
}
