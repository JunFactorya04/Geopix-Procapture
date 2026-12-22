import XCTest

/// Firmware update without the box WiFi: the app says what to do instead of waiting for a timeout.
final class UpdateUITests: XCTestCase {
    @MainActor
    func testUpdateShowsHowToJoinTheBoxWiFi() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-place.tab", "control", "-place.detail", "ota", "-demoUpdate"]
        app.launch()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Waiting for this iPhone to join GEOPIX-'"))
            .firstMatch.waitForExistence(timeout: 15))
        app.buttons["✕ Stop"].tap()
        XCTAssertTrue(app.staticTexts["Stopped"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Install v9.9"].exists, "the downloaded file is kept")
    }
}
