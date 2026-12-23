import XCTest

final class OfflineCameraUITests: XCTestCase {
    @MainActor
    func testRefusedSonySaysHowToPair() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-place.tab", "live", "-demoCamera", "refused"]
        app.launch()
        XCTAssertTrue(app.buttons["Reconnect"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Pairing'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["offline"].exists)
        XCTAssertFalse(app.staticTexts["DEMO"].exists)
        XCTAssertFalse(app.buttons["Take a photo"].isEnabled)
    }
}
