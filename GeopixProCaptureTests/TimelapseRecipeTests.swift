import XCTest
@testable import GeopixProCapture

final class TimelapseRecipeTests: XCTestCase {
    private let sony = ["Bulb", "30\"", "13\"", "10\"", "1\"", "0.8\"", "1/125"]
    private let ccapi = ["bulb", "30\"", "13\"", "1\"3", "1\"", "0\"8", "1/125"]

    func testReadsEveryMakersSpelling() {
        XCTAssertEqual(CameraRecipe.seconds("0\"8"), 0.8)
        XCTAssertEqual(CameraRecipe.seconds("2.5\""), 2.5)
        XCTAssertEqual(CameraRecipe.seconds("30\""), 30)
        XCTAssertEqual(CameraRecipe.seconds("1/125"), 1.0 / 125)
        XCTAssertNil(CameraRecipe.seconds("Bulb"))
        XCTAssertEqual(CameraRecipe.fNumber("f/2.8"), 2.8)
        XCTAssertEqual(CameraRecipe.fNumber("f2.8"), 2.8)
        XCTAssertEqual(CameraRecipe.stops("±0"), 0)
        XCTAssertEqual(CameraRecipe.stops("-0.7"), -0.7)
        XCTAssertEqual(CameraRecipe.stops("-0_2/3") ?? 0, -2.0 / 3, accuracy: 0.001)
        XCTAssertEqual(CameraRecipe.stops("+1_1/3") ?? 0, 4.0 / 3, accuracy: 0.001)
    }

    func testPicksTheNearestValueTheCameraOffers() {
        let milky = CameraRecipe(shutter: .bulb, aperture: 2.8, iso: 6400)
        XCTAssertEqual(milky.index(for: .shutter, in: sony), 0)
        XCTAssertEqual(milky.index(for: .shutter, in: ccapi), 0)
        XCTAssertNil(milky.index(for: .shutter, in: Array(sony.dropFirst())), "no Bulb on offer: say so, never pick a time")
        XCTAssertEqual(milky.index(for: .aperture, in: ["f/4", "f/5.6"]), 0, "a slower lens opens as far as it can")
        XCTAssertEqual(milky.index(for: .iso, in: ["auto", "3200", "6400"]), 2)
        XCTAssertEqual(milky.index(for: .wb, in: ["auto", "daylight"]), 1)
        XCTAssertEqual(milky.index(for: .mode, in: ["P", "A", "S", "M"]), 3)
        let city = CameraRecipe(shutter: .seconds(1), aperture: 8, iso: 100)
        XCTAssertEqual(city.index(for: .shutter, in: sony), 4)
        XCTAssertEqual(city.index(for: .shutter, in: ccapi), 4)
        let sunset = CameraRecipe(shutter: .auto, aperture: 8, iso: 100, ev: -0.7)
        XCTAssertNil(sunset.index(for: .shutter, in: sony))
        XCTAssertEqual(sunset.index(for: .mode, in: ["m", "av", "tv"]), 1)
        XCTAssertEqual(sunset.index(for: .ev, in: ["-1.0", "-0.7", "±0", "+0.7"]), 1)
    }

    func testSonyBulbCode() {
        XCTAssertEqual(SonyPTP.parse(.shutter, "Bulb"), 0)
        XCTAssertEqual(SonyPTP.format(.shutter, 0), "Bulb")
    }

    func testPresetsLeaveTimeForTheCamera() {
        for preset in TimelapsePreset.all {
            let values = Dictionary(uniqueKeysWithValues: preset.values)
            XCTAssertEqual(values["tp.bulb"] == 1, preset.recipe.shutter == .bulb, preset.name)
            guard case .seconds(let s) = preset.recipe.shutter else { continue }
            XCTAssertLessThanOrEqual(s, 30, "\(preset.name): the camera's own longest time")
            XCTAssertGreaterThanOrEqual((values["tp.int"] ?? 0) - s, s < 10 ? 1 : 3, preset.name)
            XCTAssertLessThanOrEqual(s, ExposureRamp.maxShutter(interval: values["tp.int"] ?? 0), "\(preset.name): Auto Ramp keeps the preset's time")
        }
        XCTAssertFalse(TimelapsePreset.all.contains { $0.recipe.shutter == .bulb }, "no preset is long enough for Bulb")
    }

    func testHiddenValuesAreSentOnlyWhenTheyDiffer() {
        let box = ["tl.det": 20.0, "tl.amp": 300, "tl.filt": 1]
        XCTAssertEqual(ModeDefaults.changes(ModeDefaults.trail, from: box).map(\.0), ["tl.amp", "tl.filt"])
        XCTAssertTrue(ModeDefaults.changes(ModeDefaults.trail, from: [:]).isEmpty, "never a key the box does not have")
        let bulb = ["tp.bulb": 1.0, "tp.g1": 0, "tp.g1d": 150, "tr.focus": 100]
        XCTAssertEqual(ModeDefaults.changes(ModeDefaults.timelapse(bulb), from: bulb).map(\.1), [1, 100])
        let off = ["tp.bulb": 0.0, "tp.g1": 1, "tp.g1d": 100, "tr.focus": 100]
        XCTAssertEqual(ModeDefaults.changes(ModeDefaults.timelapse(off), from: off).map(\.0), ["tp.g1"])
    }

    @MainActor
    func testRunnerSetsTheCameraAndNamesWhatIsLeft() async throws {
        let model = CameraModel()
        model.startSimulatedCamera(name: "Sony ILCE-7M4")
        defer { model.disconnect() }
        let runner = CameraRecipeRunner()
        runner.settle = .milliseconds(20)
        runner.apply(CameraRecipe(shutter: .bulb, aperture: 2.8, iso: 6400), to: [("Sony α7 IV", model)])
        for _ in 0..<100 {
            if case .done = runner.state { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(model.value(.iso), "6400")
        XCTAssertEqual(model.value(.aperture), "f/2.8")
        XCTAssertEqual(runner.state, .done("Sony α7 IV: M · f/2.8 · ISO 6400. Set by hand: Bulb", complete: false))
    }
}
