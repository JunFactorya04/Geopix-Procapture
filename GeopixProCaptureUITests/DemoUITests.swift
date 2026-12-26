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

    /// Waits for the note after an export; the first export on a device asks for access to Photos.
    /// `seconds` is the longest time without progress: a long export on a slow machine counts as going on
    /// for as long as its number changes, up to `most`.
    private func expectSavedToPhotos(within seconds: TimeInterval, most: TimeInterval? = nil, line: UInt = #line) {
        let saved = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved to Photos'")).firstMatch
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        let progress = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '%' OR label BEGINSWITH 'Originals '")).firstMatch
        let last = Date().addingTimeInterval(most ?? seconds)
        var end = Date().addingTimeInterval(seconds), shown = ""
        // The message goes after 2.5 s. Where the finished file can be shared, that button stays.
        let share = app.buttons["Share the export"], had = share.exists
        while Date() < min(end, last) {
            if saved.waitForExistence(timeout: 1) || !had && share.exists { return }
            // A snapshot: the text may be gone by the time it is read.
            if most != nil, progress.exists, let now = try? progress.snapshot().label, now != shown {
                (shown, end) = (now, Date().addingTimeInterval(seconds))
            }
            guard alert.exists else { continue }
            for name in ["Allow", "OK", "Allow Full Access"] where alert.buttons[name].exists {
                alert.buttons[name].tap()
                break
            }
        }
        XCTFail("the export did not reach Photos" + (shown.isEmpty ? "" : ", last at \(shown)"), line: line)
    }

    /// Scrolls the row that holds `neighbour` until `element` can be tapped.
    private func reveal(_ element: XCUIElement, alongside neighbour: XCUIElement) {
        XCTAssertTrue(neighbour.waitForExistence(timeout: 5))
        let y = neighbour.frame.midY
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<10 {
            // Asking an element outside the screen whether it can be tapped is an error.
            if element.exists, element.frame.minX >= 0, element.frame.maxX <= app.frame.width { return }
            origin.withOffset(CGVector(dx: 330, dy: y))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: 130, dy: y)))
        }
    }

    /// Chooses a page in the title bar. The bar slides in with the tab, and the 50 ms of tap() are lost now and
    /// then on a busy page in the simulator: waits until it stands still, then presses as long as a finger does.
    private func choose(_ page: XCUIElement, line: UInt = #line) {
        var last = CGRect.null, still = 0
        for _ in 0..<40 where still < 3 {
            let now = page.frame
            still = now == last ? still + 1 : 0
            last = now
            Thread.sleep(forTimeInterval: 0.2)
        }
        page.press(forDuration: 0.12)
        let open = expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: page)
        XCTAssertEqual(XCTWaiter().wait(for: [open], timeout: 15), .completed, "the page did not open", line: line)
    }

    func testEveryTabOpens() {
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 10))
        for name in ["Control", "Live View", "Media", "Device", "Dashboard"] {
            let button = tabs.buttons[name]
            XCTAssertTrue(button.waitForExistence(timeout: 5), "tab \(name) missing")
            button.tap()
            XCTAssertTrue(button.isSelected, "tab \(name) did not open")
        }
    }

    /// Media opens on the demo library; Import lists the demo card, where picking shots enables Import.
    func testMediaLibraryAndCardPick() {
        app.tabBars.buttons["Media"].tap()
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'DSC01284'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10), "demo library shows its shots")
        app.buttons["Import photos"].tap()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Demo camera'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "import sheet lists the demo card")
        card.tap()
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'DSC01296'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "card shows its shots")
        let importButton = app.buttons["Import selected"]
        XCTAssertTrue(importButton.exists)
        XCTAssertFalse(importButton.isEnabled, "nothing is imported before a pick")
        first.tap()
        XCTAssertTrue(importButton.isEnabled, "a picked shot can be imported")
        // Leave the card and open it again: the shots are still there and can be picked.
        app.navigationBars.buttons["Import from"].firstMatch.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5), "the card opens with its list again")
        first.tap()
        XCTAssertTrue(importButton.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    }

    /// Media with a followed timelapse of 48 photos, which is made at the start, and opens it.
    private func openDemoTimelapse(line: UInt = #line) {
        app.terminate()
        app.launchArguments += ["-demoTimelapse", "YES"]
        app.launch()
        let media = app.tabBars.buttons["Media"]
        XCTAssertTrue(media.waitForExistence(timeout: 20), line: line)
        choose(media, line: line)
        let tile = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Timelapse, 48 photos'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 60), "no timelapse in Media", line: line)
        tile.press(forDuration: 0.12)
        XCTAssertTrue(app.segmentedControls.buttons["Star Trail"].waitForExistence(timeout: 20), "the timelapse did not open", line: line)
    }

    /// A followed timelapse: one tap opens it, the colours open the editor, Save makes the video.
    func testTimelapseVideoFromTheLog() {
        openDemoTimelapse()
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Save 1.9 s video'")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 20), "48 photos at 25 a second")
        XCTAssertTrue(save.isHittable, "on one screen")
        app.buttons["Color"].tap()
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 20), "the editor opens on the photo")
        done.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        // 48 pictures copied and written in 4K, without a video chip on the test machines.
        expectSavedToPhotos(within: 60, most: 300)
    }

    /// The same photos as one picture of star trails.
    func testStarTrailFromTheLog() {
        openDemoTimelapse()
        choose(app.segmentedControls.buttons["Star Trail"])
        XCTAssertTrue(app.navigationBars["Star Trail"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Style Line"].exists)
        let save = app.buttons["Save photo"]
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 180), "the preview is drawn")
        XCTAssertTrue(save.isHittable, "on one screen")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "star-trail"
        shot.lifetime = .keepAlways
        add(shot)
        // The demo's sky has no stars: the page says so.
        choose(app.segmentedControls.buttons["Milky Way"])
        XCTAssertTrue(app.staticTexts["Too few stars to line the photos up."].waitForExistence(timeout: 120))
        XCTAssertTrue(app.buttons["Denoise 40"].isHittable, "on one screen")
        XCTAssertFalse(app.buttons["Save photo"].isEnabled)
        // The Media page behind has a "Video" of its own.
        choose(app.segmentedControls.containing(.button, identifier: "Star Trail").buttons["Video"].firstMatch)
        XCTAssertTrue(app.navigationBars["Timelapse video"].waitForExistence(timeout: 5))
    }

    /// Media › Create: the Milky Way and the star trails open on the page of the timelapse, not on a second one.
    func testCreateOpensTheMilkyWayPage() {
        app.tabBars.buttons["Media"].tap()
        let page = app.segmentedControls.buttons["Create"]
        XCTAssertTrue(page.waitForExistence(timeout: 10), "Media has a Create page")
        choose(page)
        let stack = app.buttons["Milky Way Stack"]
        XCTAssertTrue(stack.waitForExistence(timeout: 5))
        stack.tap()
        let all = app.buttons["Select all"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Next ('")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Milky Way"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Save as JPEG"].waitForExistence(timeout: 30))
        choose(app.segmentedControls.buttons["Star Trail"])
        XCTAssertTrue(app.buttons["Style Line"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Save photo"].isHittable, "on one screen")
    }

    /// Two picked photos: everything between them can be added, and the run becomes a video.
    func testPickARunForAVideo() {
        app.tabBars.buttons["Media"].tap()
        XCTAssertTrue(app.buttons["Select"].waitForExistence(timeout: 10))
        app.buttons["Select"].tap()
        for name in ["DSC01284", "DSC01281"] {
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch.tap()
        }
        let fill = app.buttons["Select all 4"]
        XCTAssertTrue(fill.waitForExistence(timeout: 5))
        fill.tap()
        let make = app.buttons["Create · 4"]
        XCTAssertTrue(make.waitForExistence(timeout: 5))
        make.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Save 0.2 s video'")).firstMatch.waitForExistence(timeout: 30))
        app.buttons["Close"].tap()
    }

    /// Media › photo › Edit: a built-in look, the Adjust ring cells, then Export saves to Photos.
    func testPhotoEditorLookAdjustExport() {
        app.tabBars.buttons["Media"].tap()
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'DSC01284'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.tap()
        let edit = app.buttons["Edit photo"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "detail offers Edit")
        edit.tap()
        // The editor opens on the group of the photo's look, and another test may have left one on it.
        let own = app.buttons["Geopix looks"]
        XCTAssertTrue(own.waitForExistence(timeout: 10))
        own.tap()
        let look = app.buttons["Japan Daylight"]
        XCTAssertTrue(look.waitForExistence(timeout: 10), "editor lists the built-in looks")
        look.tap()
        XCTAssertTrue(look.isSelected, "the tapped look is applied")
        app.buttons["Adjust"].tap()
        let exp = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Exp'")).firstMatch
        XCTAssertTrue(exp.waitForExistence(timeout: 5), "Adjust shows the setting cells")
        XCTAssertTrue(app.descendants(matching: .any)["Dial"].exists, "and the ring")
        app.buttons["Export"].tap()
        let export = app.buttons["Export now"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        export.tap()
        expectSavedToPhotos(within: 20)
    }

    /// Media › Photo opens straight in the editor: pick a camera look, switch photo, and the edit is kept.
    func testMediaEditPageKeepsEdits() {
        app.tabBars.buttons["Media"].tap()
        let edit = app.segmentedControls.buttons["Photo"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10), "Media has a Photo page")
        choose(edit)
        let group = app.buttons["Street looks"]
        XCTAssertTrue(group.waitForExistence(timeout: 10), "the editor is open without picking a photo")
        reveal(group, alongside: app.buttons["Geopix looks"])
        group.tap()
        // An earlier run on this simulator may have left the look on the photo.
        let original = app.buttons["Original"]
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        original.tap()
        let look = app.buttons["Classic Chrome · X-E5"]
        reveal(look, alongside: app.buttons["Original"])
        XCTAssertTrue(look.waitForExistence(timeout: 5))
        look.tap()
        XCTAssertTrue(look.isSelected)
        XCTAssertTrue(app.buttons["Undo"].isEnabled)
        app.buttons["Export to Photos"].tap()
        expectSavedToPhotos(within: 30)
        app.buttons["Effect"].tap()
        let mist = app.buttons["Black Mist"]
        XCTAssertTrue(mist.waitForExistence(timeout: 5))
        if !mist.isSelected { mist.tap() }
        XCTAssertTrue(mist.isSelected)
        XCTAssertTrue(app.sliders["Amount"].isEnabled)
        app.buttons["Rays"].tap()
        XCTAssertTrue(app.buttons["Rays"].isSelected)
        XCTAssertTrue(mist.isSelected, "effects work together")
        XCTAssertFalse(app.buttons["Follow"].exists, "nothing moves in a photo")
        app.buttons["Rays"].tap()
        XCTAssertFalse(app.buttons["Rays"].isSelected)
        app.buttons["Depth"].tap()
        XCTAssertTrue(app.sliders["Fog"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.sliders["Reach"].isHittable, "all on one screen")
        app.buttons["Lens blur"].tap()
        app.buttons["Oval"].tap()
        XCTAssertTrue(app.buttons["Oval"].isSelected)
        app.buttons["Oval"].tap()
        XCTAssertFalse(app.buttons["Oval"].isSelected)
        app.buttons["Retro"].tap()
        XCTAssertTrue(app.buttons["Film"].waitForExistence(timeout: 5))
        app.buttons["Particles"].tap()
        XCTAssertTrue(app.buttons["Snow"].waitForExistence(timeout: 5))
        app.buttons["Skin"].tap()
        XCTAssertTrue(app.buttons["Strong"].waitForExistence(timeout: 5))
        for preset in ["Light", "Natural", "Strong"] { XCTAssertTrue(app.buttons[preset].isHittable, preset) }
        // Tapped again it takes everything off: an earlier run may have left it on.
        if !app.buttons["Strong"].isSelected { choose(app.buttons["Strong"]) }
        app.buttons["Teeth"].tap()
        XCTAssertTrue(app.buttons["Teeth"].isSelected)
        XCTAssertTrue(app.buttons["All faces"].isHittable && app.buttons["Reset"].isHittable, "all on one screen")
        app.buttons["Color"].tap()
        app.buttons["Curve"].tap()
        XCTAssertTrue(app.buttons["RGB"].waitForExistence(timeout: 5), "the fine tools sit in the same row")
        app.buttons["Mask"].tap()
        XCTAssertTrue(app.switches["Overlay"].waitForExistence(timeout: 5))
        app.buttons["Adjust"].tap()
        XCTAssertTrue(app.buttons["Sharpen"].waitForExistence(timeout: 5))
        app.buttons["Sharpen"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Masking 0"].waitForExistence(timeout: 5), "sharpening has its own page")
        XCTAssertTrue(app.buttons["Auto sharpening"].exists)
        app.buttons["Full screen"].tap()
        let close = app.buttons["Close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        app.buttons["Looks"].tap()
        XCTAssertTrue(look.waitForExistence(timeout: 5))
        let photos = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Edit DSC'"))
        XCTAssertGreaterThan(photos.count, 1, "the strip lists the photos")
        let first = photos.matching(NSPredicate(format: "selected == YES")).firstMatch.label
        photos.matching(NSPredicate(format: "selected == NO")).firstMatch.tap()
        let kept = app.buttons.matching(NSPredicate(format: "label == %@", first.hasSuffix(", edited") ? first : first + ", edited")).firstMatch
        XCTAssertTrue(kept.waitForExistence(timeout: 5), "the first photo kept its look")
        kept.tap()
        XCTAssertTrue(look.waitForExistence(timeout: 10), "and opens on that look again")
        XCTAssertTrue(look.isSelected)
        app.segmentedControls.buttons["Library"].tap()
        XCTAssertTrue(app.buttons["Import photos"].waitForExistence(timeout: 5))
    }

    /// Frame: a 3D card with the camera signature, then the framed photo is exported.
    func testPhotoFrameAndSignatureExport() {
        app.tabBars.buttons["Media"].tap()
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'DSC01283'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.tap()
        let edit = app.buttons["Edit photo"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        let frameTab = app.buttons["Frame"]
        XCTAssertTrue(frameTab.waitForExistence(timeout: 10))
        frameTab.tap()
        let threeD = app.buttons["3D"]
        XCTAssertTrue(threeD.waitForExistence(timeout: 5))
        threeD.tap()
        XCTAssertTrue(app.sliders["Turn"].waitForExistence(timeout: 5), "3D offers the turn")
        app.buttons["Signature"].tap()
        app.buttons["Camera"].tap()
        XCTAssertTrue(app.buttons["Frame, right"].waitForExistence(timeout: 5), "positions to pick")
        let framed = app.images["Photo with frame"]
        XCTAssertTrue(framed.waitForExistence(timeout: 10), "preview shows the frame")
        app.buttons["Export"].tap()
        let export = app.buttons["Export now"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        export.tap()
        expectSavedToPhotos(within: 30)
    }

    /// The demo clip opens in the same editor with Trim, and Export writes a new clip.
    func testVideoEditorTrimExport() {
        app.tabBars.buttons["Media"].tap()
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'C0042'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 45), "demo library has a clip")
        tile.tap()
        let edit = app.buttons["Edit photo"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        let trim = app.buttons["Trim"]
        XCTAssertTrue(trim.waitForExistence(timeout: 10), "clips get a Trim tab")
        app.buttons["Adjust"].tap()
        XCTAssertTrue(app.buttons["Color"].waitForExistence(timeout: 5), "and the colours inside Adjust")
        app.buttons["Export"].tap()
        let export = app.buttons["Export now"]
        XCTAssertTrue(export.waitForExistence(timeout: 10))
        export.tap()
        expectSavedToPhotos(within: 60)
    }

    /// Media › Video: faster, upright and faded, then exported; the edit stays on the clip.
    func testVideoPageSpeedCropSound() {
        app.tabBars.buttons["Media"].tap()
        let page = app.segmentedControls.buttons["Video"]
        XCTAssertTrue(page.waitForExistence(timeout: 10), "Media has a Video page")
        choose(page)
        let speed = app.buttons["Speed"]
        XCTAssertTrue(speed.waitForExistence(timeout: 45), "the editor opens on the demo clip")
        XCTAssertFalse(app.buttons["Curve"].exists, "tools of photos stay on Photo")
        XCTAssertFalse(app.tabBars.buttons["Control"].exists && app.tabBars.buttons["Control"].isHittable, "the tab bar makes room for the editor")
        speed.tap()
        let double = app.buttons["Speed 2×"]
        XCTAssertTrue(double.waitForExistence(timeout: 5))
        double.tap()
        XCTAssertTrue(double.isSelected)
        app.buttons["Ramp"].tap()
        XCTAssertTrue(app.buttons["Speed 4×"].isSelected, "the ramp rises in the middle")
        app.buttons["Undo"].tap()
        XCTAssertTrue(double.isSelected)
        app.buttons["Crop"].firstMatch.tap()
        let tall = app.buttons["Shape 9:16"]
        XCTAssertTrue(tall.waitForExistence(timeout: 5))
        tall.tap()
        XCTAssertTrue(tall.isSelected)
        XCTAssertTrue(app.sliders["Straighten"].exists)
        app.buttons["Effect"].tap()
        let streak = app.buttons["Anamorphic"]
        XCTAssertTrue(streak.waitForExistence(timeout: 5))
        streak.tap()
        XCTAssertTrue(streak.isSelected)
        XCTAssertFalse(app.buttons["Follow"].isEnabled, "there is no light to follow with yet")
        app.buttons["Add a light"].tap()
        XCTAssertTrue(app.buttons["Follow"].isEnabled)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["Sound"].waitForExistence(timeout: 10))
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "the page turns with the phone")
        XCTAssertTrue(streak.isHittable, "and keeps its tool open")
        XCUIDevice.shared.orientation = .portrait
        app.buttons["Sound"].tap()
        XCTAssertTrue(app.buttons["Add music"].waitForExistence(timeout: 5))
        app.buttons["Fade out"].tap()
        app.buttons["Export to Photos"].tap()
        expectSavedToPhotos(within: 60)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Edit C0042' AND label ENDSWITH 'edited'")).firstMatch
            .waitForExistence(timeout: 5), "the edit stays on the clip")
        app.buttons["Back to Library"].tap()
        XCTAssertTrue(app.tabBars.buttons["Control"].waitForExistence(timeout: 5), "Back brings the tab bar back")
    }

    /// Media › Video › Timeline: a transition, a template, sounds on the cuts, one piece in the clip editor, then the export.
    func testTimelineOfSeveralClips() {
        app.terminate()
        app.launchArguments += ["-demoTimelineEdit", "Timeline"]
        app.launch()
        app.tabBars.buttons["Media"].tap()
        let page = app.segmentedControls.buttons["Video"]
        XCTAssertTrue(page.waitForExistence(timeout: 10))
        choose(page)
        let cut = app.buttons["Transition 1, Dissolve"]
        XCTAssertTrue(cut.waitForExistence(timeout: 60), "the demo clip lies there in three pieces")
        cut.tap()
        app.buttons["Whip"].tap()
        XCTAssertTrue(app.buttons["Transition 1, Whip"].waitForExistence(timeout: 5))
        app.buttons["Undo"].tap()
        XCTAssertTrue(cut.waitForExistence(timeout: 5))
        app.buttons["Volume"].tap()
        XCTAssertTrue(app.buttons["Auto duck"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Detach"].isEnabled, "the demo clip has no sound")
        app.buttons["Template"].tap()
        let night = app.buttons["Template Night Drive"]
        XCTAssertTrue(night.waitForExistence(timeout: 5))
        // The small pictures of the templates are being drawn: a short tap gets lost.
        choose(night)
        app.buttons["Sound"].tap()
        app.buttons["Riser"].tap()
        app.buttons["Riser 2"].tap()
        app.buttons["Add at every cut"].tap()
        XCTAssertTrue(app.staticTexts["2 × Riser 2"].waitForExistence(timeout: 5), "three pieces, two cuts")
        app.buttons["Looks"].tap()
        XCTAssertTrue(app.buttons["Original"].waitForExistence(timeout: 20), "one piece opens in the clip editor")
        app.buttons["Timeline"].tap()
        XCTAssertTrue(app.buttons["Split"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Split"].isHittable && app.buttons["Export"].isHittable, "all on one screen")
        app.buttons["Export"].tap()
        app.buttons["Export now"].tap()
        expectSavedToPhotos(within: 120, most: 300)
    }

    /// Import › Wi-Fi Inbox: switching it on starts the FTP server and shows the camera values.
    func testWiFiInboxStarts() {
        app.tabBars.buttons["Media"].tap()
        let importButton = app.buttons["Import photos"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 10))
        importButton.tap()
        let open = app.buttons["Open Wi-Fi inbox"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        let toggle = app.switches["Inbox switch"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        // LabeledContent rows read as one element ("Port, 2121"), so match by content.
        let port = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '2121' OR value CONTAINS '2121'")).firstMatch
        XCTAssertTrue(port.waitForExistence(timeout: 5), "port to type on the camera")
        let user = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'geopix' OR value CONTAINS 'geopix'")).firstMatch
        XCTAssertTrue(user.exists, "user to type on the camera")
        // The switch's own control sits at the trailing edge.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let waiting = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Waiting for the camera'")).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 10), "server listening")
    }

    func testDeviceScreenOffersLeavingTheDemo() {
        app.tabBars.buttons["Device"].tap()
        let leave = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Leave demo'")).firstMatch
        XCTAssertTrue(leave.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["WiFi router"].exists, "connection card shows the router row")
        XCTAssertTrue(app.staticTexts["Bluetooth"].exists, "connection card shows the Bluetooth row")
        XCTAssertTrue(app.staticTexts["Box WiFi"].exists, "connection card shows the box WiFi row")
    }

    /// Live View opens on camera discovery; the demo camera opens its console, and a setting cell
    /// hands the central ring to that setting.
    func testLiveViewDemoCameraConsole() {
        app.tabBars.buttons["Live View"].tap()
        let demo = app.buttons["Try the demo camera"]
        XCTAssertTrue(demo.waitForExistence(timeout: 10), "discovery screen offers the demo camera")
        XCTAssertTrue(app.staticTexts["My cameras"].exists)
        XCTAssertTrue(app.staticTexts["New on this network"].exists)
        XCTAssertTrue(app.staticTexts["Online"].firstMatch.waitForExistence(timeout: 5), "a camera that answers shows it before it is connected")
        demo.tap()
        XCTAssertTrue(app.buttons["Take a photo"].waitForExistence(timeout: 10), "console shows the shutter")
        XCTAssertTrue(app.descendants(matching: .any)["Focus ring"].exists, "focus ring is the default dial")
        let iso = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'ISO'")).firstMatch
        XCTAssertTrue(iso.waitForExistence(timeout: 5))
        iso.tap()
        XCTAssertTrue(app.descendants(matching: .any)["Dial"].waitForExistence(timeout: 5), "ISO turns the same ring")
    }

    /// The Photo/Video switch turns the shutter into REC, and Zoom +/- sit under the ring.
    func testLiveViewVideoSwitch() {
        app.tabBars.buttons["Live View"].tap()
        let demo = app.buttons["Try the demo camera"]
        XCTAssertTrue(demo.waitForExistence(timeout: 10))
        demo.tap()
        XCTAssertTrue(app.buttons["Take a photo"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Zoom out"].exists, "zoom buttons under the ring")
        // The small segmented control can miss a tap while the console is still laying out
        // (demo feed starting): wait until it is hittable, and tap once more if REC is not up yet.
        let video = app.buttons["Video"]
        XCTAssertTrue(video.waitForExistence(timeout: 5))
        let hittable = expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: video)
        wait(for: [hittable], timeout: 5)
        video.tap()
        let rec = app.buttons["Start recording"]
        if !rec.waitForExistence(timeout: 3) { video.tap() }
        XCTAssertTrue(rec.waitForExistence(timeout: 5), "video mode shows REC")
        rec.tap()
        XCTAssertTrue(app.buttons["Stop recording"].waitForExistence(timeout: 5))
    }

    /// The demo Auto Shoot box starts running, so: two-tap Stop, then Start again.
    func testTwoTapStopThenStart() {
        app.terminate()
        app.launchArguments = ["-demo", "-place.tab", "control", "-place.detail", "as", "-demoMode", "AUTO SHOOT",
                               "-stopArmSeconds", "20"]
        app.launch()
        let start = app.buttons["Start"]
        let stop = app.buttons["Stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        waitEnabled(stop)

        // The first tap arms Stop (20 s under test, so a slow CI simulator can't outlast it), the second stops.
        app.buttons["Stop"].tap()
        let confirm = app.buttons["Tap to confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "first tap arms Stop")
        confirm.tap()
        XCTAssertTrue(start.waitForEnabled(timeout: 15), "two taps stop the box")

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
