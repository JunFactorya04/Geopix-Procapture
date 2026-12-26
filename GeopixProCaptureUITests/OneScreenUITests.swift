import XCTest

/// Trigger, Timelapse and Trail each fit one iPhone screen: the last control sits above the tab bar
/// without scrolling.
final class OneScreenUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch(_ page: String, _ mode: String, tab: String = "control", _ extra: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-place.tab", tab, "-place.detail", page, "-demoMode", mode] + extra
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

    /// The page slides in and rows move up as they load: a tap aimed at a moving row lands beside it.
    @MainActor
    private func settle(_ element: XCUIElement) {
        var last = CGRect.null, still = 0
        for _ in 0..<40 where still < 3 {
            let now = element.frame
            still = now == last ? still + 1 : 0
            last = now
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    @MainActor
    func testTriggerFits() {
        let app = launch("tr", "AUTO SHOOT", "-multiCam")
        XCTAssertTrue(app.staticTexts["Focus Delay"].waitForExistence(timeout: 20))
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
        let milky = app.buttons["Milky Way 13 s"]
        XCTAssertTrue(milky.waitForExistence(timeout: 5))
        for _ in 0..<3 where !milky.isHittable { app.buttons["Clouds 3 s"].swipeLeft() }
        milky.tap()
        assertAboveTabBar(app.staticTexts["Bulb Mode"], in: app, "Bulb Mode")
        XCTAssertTrue(app.staticTexts["Settle Delay"].waitForNonExistence(timeout: 5), "the camera times 13 s itself, no Bulb")
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'ISO 6400'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), "the camera took the preset")
    }

    /// Off it is one row; on it opens the exposure card, still without scrolling, and turns Bulb off.
    @MainActor
    func testAutoRampOpensAndFits() {
        let app = launch("tp", "TIMELAPSE", "-demoCamera", "sony")
        let toggle = app.buttons["Auto Ramp"]
        // A switch's own control sits at the trailing edge.
        let end = CGVector(dx: 0.9, dy: 0.5)
        let bulb = app.switches["Bulb Mode"]
        // The settings are disabled until the box answers; a tap before that is lost.
        let ready = expectation(for: NSPredicate(format: "exists == true AND enabled == true AND hittable == true"), evaluatedWith: bulb)
        wait(for: [ready], timeout: 15)
        settle(bulb)
        // As long as a finger's tap. The 50 ms of tap() is lost now and then on this busy page in the
        // simulator (26 of 288 measured; presses of 0.12 s: 0 of 48).
        bulb.coordinate(withNormalizedOffset: end).press(forDuration: 0.12)
        assertAboveTabBar(app.staticTexts["Settle Delay"], in: app, "Settle Delay")
        XCTAssertFalse(app.buttons["EV"].exists)
        toggle.tap()
        XCTAssertTrue(app.staticTexts["Settle Delay"].waitForNonExistence(timeout: 8), "Bulb goes off")
        assertAboveTabBar(app.buttons["EV"], in: app, "EV")
        assertAboveTabBar(app.staticTexts["Bulb Mode"], in: app, "Bulb Mode, ramp on")
        let counted = expectation(for: NSPredicate(format: "value CONTAINS 'photos'"), evaluatedWith: toggle)
        wait(for: [counted], timeout: 20)
        XCTAssertFalse(app.buttons["Star Focus"].isEnabled, "no test photos while the light is followed")
        // Lit = it stays, and only one is lit.
        let shutter = app.buttons["Keep shutter"], aperture = app.buttons["Keep aperture"]
        for (tapped, other) in [(shutter, aperture), (aperture, shutter)] {
            tapped.press(forDuration: 0.12)
            wait(for: [expectation(for: NSPredicate(format: "selected == YES"), evaluatedWith: tapped),
                       expectation(for: NSPredicate(format: "selected == NO"), evaluatedWith: other)], timeout: 5)
        }
    }

    /// Day to Milky Way turns Auto Ramp on by itself, pauses once it is dark, focuses and goes on.
    @MainActor
    func testDayToMilkyWayFocusesWhenDark() {
        let app = launch("tp", "TIMELAPSE", "-demoCamera", "sony")
        let preset = app.buttons["Day to Milky Way"]
        XCTAssertTrue(preset.waitForExistence(timeout: 15))
        for _ in 0..<3 where !preset.isHittable { app.buttons["Clouds 3 s"].swipeLeft() }
        preset.tap()
        assertAboveTabBar(app.buttons["EV"], in: app, "EV")
        assertAboveTabBar(app.staticTexts["Bulb Mode"], in: app, "Bulb Mode, ramp on")
        let stars = app.buttons["Star Focus"], ramp = app.buttons["Auto Ramp"]
        func wait(_ element: XCUIElement, _ value: String, _ time: TimeInterval) {
            self.wait(for: [expectation(for: NSPredicate(format: "value CONTAINS %@", value), evaluatedWith: element)], timeout: time)
        }
        wait(ramp, "Timelapse paused", 120)
        wait(stars, "Stars in focus", 120)
        // The sunset of the demo goes on too: about 20 s later the night is darker than Max ISO can follow.
        let follows = NSPredicate(format: "value CONTAINS 'photos' OR value == 'At max ISO'")
        self.wait(for: [expectation(for: follows, evaluatedWith: ramp)], timeout: 20)
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 20), "the box is shooting again")
    }

    /// Star Focus finds the star, focuses on it and checks a test photo, on one screen.
    @MainActor
    func testStarFocus() {
        let app = launch("tp", "TIMELAPSE", "-demoCamera", "sony", "-demoIdle")
        let open = app.buttons["Star Focus"]
        let ready = expectation(for: NSPredicate(format: "exists == true AND enabled == true AND hittable == true"), evaluatedWith: open)
        wait(for: [ready], timeout: 15)
        open.tap()
        let auto = app.buttons["Auto focus"]
        XCTAssertTrue(auto.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Check photo"].isHittable)
        auto.tap()
        XCTAssertTrue(app.staticTexts["In focus"].waitForExistence(timeout: 90))
        app.buttons["Check photo"].tap()
        XCTAssertTrue(app.staticTexts["Sharp, round stars"].waitForExistence(timeout: 60))
    }

    /// The live picture is shown whole, in the camera's 3:2, not cropped to the room on the page.
    @MainActor
    func testPhotoLivePictureIsNotCropped() {
        let app = launch("", "AUTO SHOOT", tab: "live", "-demoCamera", "sony")
        let picture = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Live view. Focus'")).firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 15))
        // The whole 3:2 picture on a large iPhone; a small one may cut a tenth, never leave borders.
        XCTAssertEqual(picture.frame.width / picture.frame.height, 1.5, accuracy: app.frame.width >= 420 ? 0.05 : 0.17)
        XCTAssertEqual(picture.frame.width, app.frame.width - 32, accuracy: 1)
        // Video keeps the picture where it was.
        let place = picture.frame
        let video = app.buttons["Video"]
        settle(video)
        video.press(forDuration: 0.12)
        XCTAssertTrue(app.buttons["Start recording"].waitForExistence(timeout: 15))
        XCTAssertEqual(picture.frame.minY, place.minY, accuracy: 1)
        XCTAssertEqual(picture.frame.width, place.width, accuracy: 1)
        XCTAssertEqual(picture.frame.height, place.height, accuracy: 2)
    }

    /// Video Live Control: LUT strip and camera format on one screen, no box row; the ring changes the format.
    @MainActor
    func testLiveVideoFits() {
        let app = launch("", "AUTO SHOOT", tab: "live", "-demoCamera", "sony", "-demoVideo", "STBY")
        XCTAssertTrue(app.buttons["Start recording"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["LUT Neutral"].exists)
        // Another test may have left one on.
        app.buttons["LUT None"].tap()
        XCTAssertFalse(app.buttons["Save the LUT in use"].isEnabled, "no LUT is on")
        assertAboveTabBar(app.buttons["Cine EI --"], in: app, "Cine EI")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Box A'")).firstMatch.exists)
        let quality = app.buttons["Quality 140M 4:2:2 10bit"]
        assertAboveTabBar(quality, in: app, "Quality")
        quality.tap()
        let higher = app.buttons["Higher by 1"]
        XCTAssertTrue(higher.waitForExistence(timeout: 15), "the ring turns Quality")
        settle(higher)
        higher.press(forDuration: 0.12)
        XCTAssertTrue(app.buttons["Quality 100M 4:2:0 8bit"].waitForExistence(timeout: 15))
    }

    @MainActor
    func testLiveVideoCineEI() {
        let app = launch("", "AUTO SHOOT", tab: "live", "-demoCamera", "fx30", "-demoVideo", "STBY")
        let ei = app.buttons["Cine EI 800"]
        XCTAssertTrue(ei.waitForExistence(timeout: 15))
        assertAboveTabBar(ei, in: app, "Cine EI")
        ei.tap()
        let higher = app.buttons["Higher by 1"]
        XCTAssertTrue(higher.waitForExistence(timeout: 15), "the ring turns Cine EI")
        settle(higher)
        higher.press(forDuration: 0.12)
        XCTAssertTrue(app.buttons["Cine EI 1000"].waitForExistence(timeout: 15))
        app.buttons["LUT Neutral"].tap()
        let save = app.buttons["Save the LUT in use"]
        wait(for: [expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: save)], timeout: 10)
    }

    @MainActor
    func testTrailFits() {
        let app = launch("tl", "TRAIL MODE")
        assertAboveTabBar(app.staticTexts["End Delay"], in: app, "End Delay")
        XCTAssertFalse(app.staticTexts["Min Signal"].exists)
        XCTAssertFalse(app.staticTexts["Half Press G1"].exists)
    }

    /// Off it is one row; on, the exposures make room for it. EV is chosen beside it.
    @MainActor
    func testTrailAutoRampFits() {
        let app = launch("tl", "TRAIL MODE", "-demoCamera", "sony")
        let toggle = app.buttons["Auto Ramp"]
        assertAboveTabBar(app.staticTexts["End Delay"], in: app, "End Delay, ramp off")
        settle(toggle)
        toggle.press(forDuration: 0.12)
        let ev = app.buttons["EV"]
        XCTAssertTrue(ev.waitForExistence(timeout: 8))
        settle(app.staticTexts["End Delay"])
        assertAboveTabBar(app.staticTexts["End Delay"], in: app, "End Delay, ramp on")
        let counted = expectation(for: NSPredicate(format: "value CONTAINS 'photos'"), evaluatedWith: toggle)
        wait(for: [counted], timeout: 20)
        ev.tap()
        let choice = app.buttons["+0.7 EV"]
        XCTAssertTrue(choice.waitForExistence(timeout: 8))
        settle(choice)
        for value in ["+2.0 EV", "0 EV", "-2.0 EV"] { XCTAssertTrue(app.buttons[value].isHittable, value) }
        choice.tap()
        wait(for: [expectation(for: NSPredicate(format: "value == '+0.7'"), evaluatedWith: ev)], timeout: 8)
    }

    /// Two cameras: each has its own ISO.
    @MainActor
    func testMultiBoxRampsBothCameras() {
        let app = launch("mb", "MULTI BOX", "-demoCamera", "two", "-demoRamp", "YES")
        for _ in 0..<3 where !app.buttons["EV"].exists { app.swipeUp() }
        XCTAssertTrue(app.buttons["EV"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'ISO '")).count, 2)
    }

    /// Every mode, Auto Ramp AI and the box's pages without scrolling.
    @MainActor
    func testControlFits() {
        let app = launch("", "AUTO SHOOT")
        for name in ["Auto Shoot", "Trigger", "Timelapse", "Trail Mode", "Multi Box", "Sleep & Wake", "Setting", "Update"] {
            assertAboveTabBar(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch, in: app, name)
        }
        let ai = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Auto Ramp AI'")).firstMatch
        assertAboveTabBar(ai, in: app, "Auto Ramp AI")
        ai.tap()
        XCTAssertTrue(app.sliders["Reaction"].waitForExistence(timeout: 8))
    }

    /// Learns from the demo's shoots, and the tuning is used with one tap.
    @MainActor
    func testAutoRampAIFitsAndLearns() {
        let app = launch("_ramp", "TIMELAPSE")
        let use = app.buttons["Use tuned"]
        XCTAssertTrue(use.waitForExistence(timeout: 60))
        assertAboveTabBar(use, in: app, "Use tuned")
        let reset = app.buttons["Reset"]
        XCTAssertFalse(reset.isEnabled)
        use.tap()
        wait(for: [expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: reset)], timeout: 8)
    }
}
