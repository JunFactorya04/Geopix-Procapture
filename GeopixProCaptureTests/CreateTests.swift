import XCTest
import AVFoundation
import ImageIO
@testable import GeopixProCapture

final class CreateTests: XCTestCase {
    func testStarTranslationWithOutlier() throws {
        let a: [SIMD2<Double>] = [.init(10,11),.init(20,31),.init(45,19),.init(50,70),.init(15,50)]
        let move = SIMD2<Double>(1.25,3)
        let b = a.map { $0 + move } + [SIMD2<Double>(60,80)]
        XCTAssertEqual(try CreatePixels.drift(a,b,limit:12),move)
        XCTAssertThrowsError(try CreatePixels.drift([],b,limit:12))
    }

    func testTrailOutputs() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        var files: [CreateSource] = []
        for i in 0..<6 {
            let url = folder.appendingPathComponent("\(i).jpg")
            var pixels = CreatePixels(320,180)
            for y in 20..<24 {
                for x in 50..<54 { pixels.data[320*y+x+5*i] = .init(0.8,0.5,0.3,1) }
            }
            try CreateEngine.write(pixels,url)
            files.append(.init(url:url,raw:false))
        }
        for format in ["JPEG","TIFF","MOV"] {
            var o = CreateSettings()
            o.output = format
            o.fps = 6
            let out = try await CreateEngine.make(files,mode:.trails,options:o,preview:false) { _ in }
            defer { try? FileManager.default.removeItem(at:out) }
            if format == "MOV" {
                let asset = AVURLAsset(url:out)
                let duration = try await asset.load(.duration)
                XCTAssertEqual(duration.seconds,1,accuracy:0.05)
                let tracks = try await asset.loadTracks(withMediaType:.video)
                XCTAssertEqual(tracks.count,1)
            } else {
                let src = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL,nil))
                let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src,0,nil))
                XCTAssertEqual(image.width,320)
                XCTAssertEqual(image.height,180)
                XCTAssertEqual(image.bitsPerComponent,format == "TIFF" ? 16 : 8)
            }
        }
    }
}
