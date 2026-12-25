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

    /// Device shows the time to the second, the place, and that the camera's clock agrees.
    @MainActor
    func testDeviceShowsTheClock() {
        let app = launch("-demoCamera", "sony")
        let time = app.staticTexts["clock.time"]
        XCTAssertTrue(time.waitForExistence(timeout: 15))
        let before = time.label
        XCTAssertNotNil(before.range(of: "^[0-9]{2}:[0-9]{2}:[0-9]{2}$", options: .regularExpression), before)
        let turns = expectation(for: NSPredicate(format: "label != %@", before), evaluatedWith: time)
        wait(for: [turns], timeout: 5)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Taipei, Taiwan'")).firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Clock synced'")).firstMatch.exists)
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

    @MainActor
    func testTeamOwnerRunsASession() {
        let app = launch("-demoTeam", "owner")
        let check = app.buttons["Check router"]
        XCTAssertTrue(check.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Create session"].exists)
        check.tap()
        let verified = app.switches["I verified isolation using two devices"]
        XCTAssertTrue(verified.waitForExistence(timeout: 10))
        // No session before the owner confirms the two-phone test.
        XCTAssertFalse(app.textFields["Shoot name"].exists)
        verified.switches.firstMatch.tap()
        XCTAssertTrue(app.textFields["Shoot name"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testTeamSessionRemovesOneGuest() {
        let app = launch("-demoTeam", "session")
        let refresh = app.buttons["Check router"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 15))
        refresh.tap()
        XCTAssertTrue(app.buttons["Refresh station"].waitForExistence(timeout: 10))
        app.staticTexts["Lan"].tap()
        let remove = app.buttons["Remove guest"]
        XCTAssertTrue(app.buttons["Copy web link"].waitForExistence(timeout: 5))
        // Rows below the screen do not exist until the list scrolls to them.
        for _ in 0..<4 where !(remove.exists && remove.isHittable) { app.swipeUp() }
        remove.tap()
        app.alerts.buttons["Remove"].tap()
        for _ in 0..<4 where !app.staticTexts["Minh"].exists { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["Minh"].exists)
        XCTAssertTrue(app.staticTexts["Lan"].waitForNonExistence(timeout: 10))
    }

    @MainActor
    func testTeamInvitationAsksForTheKey() {
        let app = launch("-demoTeam", "invite")
        XCTAssertTrue(app.buttons["Join Wi-Fi"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Join Wi-Fi"].isEnabled)
        XCTAssertFalse(app.buttons["Check router"].exists)
    }
}
