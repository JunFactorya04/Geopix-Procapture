import XCTest
import CoreGraphics
@testable import GeopixProCapture

/// Tap on the live picture → the camera's AF frame position.
final class TouchAFTests: XCTestCase {
    func testFitViewMapsDirectly() {
        let p = TouchAF.imagePoint(tap: CGPoint(x: 75, y: 50), viewSize: CGSize(width: 300, height: 200),
                                   imageSize: CGSize(width: 1024, height: 680), fill: false)
        XCTAssertEqual(p.x, 0.25, accuracy: 1e-9)
        XCTAssertEqual(p.y, 0.25, accuracy: 1e-9)
    }

    func testFillCropsTopAndBottom() {
        // 3:2 picture filling a 600 × 300 view is shown 600 × 400: 50 px cut at top and bottom.
        let size = CGSize(width: 600, height: 300)
        let image = CGSize(width: 3, height: 2)
        let centre = TouchAF.imagePoint(tap: CGPoint(x: 300, y: 150), viewSize: size, imageSize: image, fill: true)
        XCTAssertEqual(centre.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(centre.y, 0.5, accuracy: 1e-9)
        let top = TouchAF.imagePoint(tap: CGPoint(x: 0, y: 0), viewSize: size, imageSize: image, fill: true)
        XCTAssertEqual(top.x, 0, accuracy: 1e-9)
        XCTAssertEqual(top.y, 50.0 / 400.0, accuracy: 1e-9)
    }

    func testSonyGrid() {
        XCTAssertEqual(TouchAF.sonyValue(CGPoint(x: 0, y: 0)), 0)
        XCTAssertEqual(TouchAF.sonyValue(CGPoint(x: 0.5, y: 0.5)), 320 << 16 | 240)
        XCTAssertEqual(TouchAF.sonyValue(CGPoint(x: 1, y: 1)), 639 << 16 | 479)
    }

    func testCanonMapsIntoReportedImageRect() {
        let t = TouchAF.canonPosition(CGPoint(x: 0.5, y: 0.25), image: CGRect(x: 0, y: 0, width: 6000, height: 4000))
        XCTAssertEqual(t.x, 3000)
        XCTAssertEqual(t.y, 1000)
        let zoomed = TouchAF.canonPosition(CGPoint(x: 0, y: 1), image: CGRect(x: 2000, y: 1000, width: 1200, height: 800))
        XCTAssertEqual(zoomed.x, 2000)
        XCTAssertEqual(zoomed.y, 1800)
    }

    func testFixedSonyAreasAreKnown() {
        XCTAssertTrue(TouchAF.sonyFixedAreas.contains(0x0001)) // Wide
        XCTAssertFalse(TouchAF.sonyFixedAreas.contains(0x0102)) // Flexible Spot M
    }

    /// Video cuts a 3:2 picture to 16:9: the frame stays where the finger was.
    func testTheFocusFrameStaysUnderTheFingerOnACutPicture() {
        let view = CGSize(width: 398, height: 224), picture = CGSize(width: 1024, height: 680)
        for tap in [CGPoint(x: 40, y: 20), CGPoint(x: 199, y: 112), CGPoint(x: 350, y: 200)] {
            let p = TouchAF.imagePoint(tap: tap, viewSize: view, imageSize: picture, fill: true)
            let back = TouchAF.viewPoint(image: p, viewSize: view, imageSize: picture, fill: true)
            XCTAssertEqual(back.x * view.width, tap.x, accuracy: 0.5)
            XCTAssertEqual(back.y * view.height, tap.y, accuracy: 0.5)
        }
    }
}
