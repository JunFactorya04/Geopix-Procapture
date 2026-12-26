import XCTest
import CoreGraphics
@testable import GeopixProCapture

final class FocusAnalyzerTests: XCTestCase {
    /// Black/white checkerboard, optionally softened by drawing it tiny and scaling it back up.
    private func checkerboard(size: Int = 240, cell: Int = 6, blurred: Bool = false) -> CGImage {
        var px = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let v: UInt8 = ((x / cell + y / cell) % 2 == 0) ? 230 : 25
                let i = (y * size + x) * 4
                px[i] = v; px[i + 1] = v; px[i + 2] = v; px[i + 3] = 255
            }
        }
        let sharp = FocusAnalyzer.makeImage(px, width: size, height: size)!
        guard blurred else { return sharp }
        let small = size / 8
        let down = CGContext(data: nil, width: small, height: small, bitsPerComponent: 8, bytesPerRow: small * 4,
                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        down.interpolationQuality = .high
        down.draw(sharp, in: CGRect(x: 0, y: 0, width: small, height: small))
        let up = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        up.interpolationQuality = .high
        up.draw(down.makeImage()!, in: CGRect(x: 0, y: 0, width: size, height: size))
        return up.makeImage()!
    }

    private func flat(_ value: UInt8, size: Int = 120) -> CGImage {
        let px = [UInt8](repeating: value, count: size * size * 4)
        return FocusAnalyzer.makeImage(px, width: size, height: size)!
    }

    func testVectorscopeKeepsGreyInTheMiddle() throws {
        let side = FocusAnalyzer.Vectorscope.side
        let grey = try XCTUnwrap(FocusAnalyzer.analyze(flat(128))).vector
        let lit = grey.cells.indices.filter { grey.cells[$0] > 0 }
        XCTAssertEqual(lit.count, 1)
        XCTAssertEqual(Double(lit[0] % side), Double(side) / 2, accuracy: 1)
        XCTAssertEqual(Double(lit[0] / side), Double(side) / 2, accuracy: 1)
    }

    func testSharpScoresHigherThanBlurred() throws {
        let sharp = try XCTUnwrap(FocusAnalyzer.analyze(checkerboard()))
        let soft = try XCTUnwrap(FocusAnalyzer.analyze(checkerboard(blurred: true)))
        XCTAssertGreaterThan(sharp.score, soft.score * 3, "sharp \(sharp.score) vs soft \(soft.score)")
    }

    func testPeakingPaintsEdgesButNotFlatOrBlurredAreas() throws {
        let sharp = try XCTUnwrap(FocusAnalyzer.analyze(checkerboard()))
        XCTAssertGreaterThan(sharp.peakingPixels, 0)
        XCTAssertNotNil(sharp.overlay)
        let gray = try XCTUnwrap(FocusAnalyzer.analyze(flat(128)))
        XCTAssertEqual(gray.peakingPixels, 0)
        XCTAssertEqual(gray.score, 0, accuracy: 1e-6)
    }

    func testHistogramSumsToOneAndFindsClipping() throws {
        let white = try XCTUnwrap(FocusAnalyzer.analyze(flat(255)))
        XCTAssertEqual(white.histogram.luma.reduce(0, +), 1, accuracy: 0.001)
        XCTAssertEqual(white.histogram.red.reduce(0, +), 1, accuracy: 0.001)
        XCTAssertEqual(white.histogram.highlightsClipped, 1, accuracy: 0.001)
        XCTAssertEqual(white.histogram.luma.last ?? 0, 1, accuracy: 0.001)
        let black = try XCTUnwrap(FocusAnalyzer.analyze(flat(0)))
        XCTAssertEqual(black.histogram.shadowsClipped, 1, accuracy: 0.001)
    }

    func testZebraOnlyOnHighlights() throws {
        var o = FocusAnalyzer.Options()
        o.peaking = false
        o.zebra = true
        o.zebraLevel = 0.95
        XCTAssertGreaterThan(try XCTUnwrap(FocusAnalyzer.analyze(flat(255), options: o)).zebraPixels, 0)
        XCTAssertEqual(try XCTUnwrap(FocusAnalyzer.analyze(flat(128), options: o)).zebraPixels, 0)
        o.zebra = false
        XCTAssertNil(try XCTUnwrap(FocusAnalyzer.analyze(flat(255), options: o)).overlay)
    }

    func testDownscalesToMaxWidth() throws {
        var o = FocusAnalyzer.Options()
        o.maxWidth = 100
        let r = try XCTUnwrap(FocusAnalyzer.analyze(checkerboard(size: 240), options: o))
        XCTAssertEqual(r.width, 100)
        XCTAssertEqual(r.height, 100)
    }

    func testPercentileKeepsTopFraction() {
        let values = (0..<1000).map { Float($0) / 1000 * 2 }
        let t = FocusAnalyzer.percentile(values, keepTop: 0.1)
        XCTAssertEqual(t, 1.8, accuracy: 0.02)
    }

    @MainActor
    func testDemoSceneRendersAndPeaksOnSubjectInFocus() throws {
        let image = try XCTUnwrap(CameraModel.renderDemoScene(focus: DemoScene.foreground.depth, scale: 1))
        XCTAssertEqual(image.width, 360)
        var o = FocusAnalyzer.Options()
        o.region = CGRect(x: 0.43, y: 0.5, width: 0.14, height: 0.3) // the runner
        let focused = try XCTUnwrap(FocusAnalyzer.analyze(image, options: o))
        let away = try XCTUnwrap(FocusAnalyzer.analyze(try XCTUnwrap(CameraModel.renderDemoScene(focus: 0.95, scale: 1)), options: o))
        XCTAssertGreaterThan(focused.score, away.score)
    }
}
