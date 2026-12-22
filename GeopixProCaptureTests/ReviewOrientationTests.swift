import XCTest
import UIKit
@testable import GeopixProCapture

/// The photo review keeps the landscape monitor's orientation instead of snapping to portrait.
final class ReviewOrientationTests: XCTestCase {
    func testFromLandscapeMonitorStaysLandscape() {
        XCTAssertEqual(PhotoReviewSheet.reviewMask(host: .landscape), .landscape)
        XCTAssertFalse(PhotoReviewSheet.reviewMask(host: .landscape).contains(.portrait))
    }

    func testFromPortraitScreenMayTurn() {
        let mask = PhotoReviewSheet.reviewMask(host: .portrait)
        XCTAssertTrue(mask.contains(.portrait))
        XCTAssertTrue(mask.contains(.landscapeLeft))
    }

    func testDemoLandscape() {
        XCTAssertEqual(PhotoReviewSheet.reviewMask(host: .portrait, demoLandscape: true), .landscape)
    }
}
