import XCTest

final class NetworkUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch(_ extra: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-place.tab", "device", "-demoNetwork", "home"] + extra
        app.launch()
        return app
    }

    @MainActor
    func testCardOpensNetworkAndLiveView() {
        let app = launch("-demoCamera", "two", "-demoNetworkCard", "YES")
        let open = app.buttons["Open Network"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        open.tap()
        XCTAssertTrue(app.navigationBars["Network"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches.firstMatch.exists)
        // Everything fits one screen with two cameras.
        XCTAssertTrue(app.staticTexts["Saved networks"].isHittable)
        // The sheet's own button, not the tab behind it.
        let live = app.collectionViews.buttons["Live View"].firstMatch
        XCTAssertTrue(live.waitForExistence(timeout: 5))
        live.tap()
        XCTAssertTrue(app.navigationBars["Network"].waitForNonExistence(timeout: 15))
        // The tab changes after the sheet has closed.
        XCTAssertTrue(app.tabBars.buttons["Live View"].wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    @MainActor
    func testAnotherCameraWaitsForTheUser() {
        let app = launch("-demoCamera", "stranger", "-demoNetworkOpen", "YES")
        XCTAssertTrue(app.staticTexts["Not the camera you linked here"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Use it"].exists)
    }

    @MainActor
    func testJoinNeedsANameAndAPassword() {
        let app = launch("-demoNetworkOpen", "YES")
        let join = app.staticTexts["Join another WiFi"]
        XCTAssertTrue(join.waitForExistence(timeout: 15))
        join.tap()
        XCTAssertTrue(app.buttons["Join"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Join"].isEnabled)
    }
}
