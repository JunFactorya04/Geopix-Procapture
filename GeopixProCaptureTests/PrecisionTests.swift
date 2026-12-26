import XCTest
import ImageIO
@testable import GeopixProCapture

final class PrecisionTests: XCTestCase {
    func testBandsAndRegistration() async throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        var sources=[CreateSource]()
        let points=[(33,37),(100,80),(187,135),(250,80),(391,221),(54,276),(342,300),(254,199)]
        for i in 0..<5 {
            var f=CreatePixels(480,530)
            for y in 0..<530 {
                let v=Float(y)/5300
                for x in 0..<480 { f.data[y*480+x] = .init(v,v,v,1) }
            }
            for (x,y) in points {
                for dy in -5...5 {
                    for dx in -5...5 {
                        let v=Float(0.65*exp(-Double(dx*dx+dy*dy)/4))
                        f.data[(y+dy+i)*480+x+dx+i] += .init(v,v,v,0)
                    }
                }
            }
            let url=dir.appendingPathComponent("\(i).tiff")
            try CreateEngine.write(f,url)
            sources.append(CreateSource(url:url,raw:false))
        }
        var o=CreateSettings()
        o.precision=true
        let url=try await CreateEngine.make(sources,mode:.milky,options:o,preview:false) { _ in }
        defer { try? FileManager.default.removeItem(at:url) }
        let source=try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL,nil))
        let cg=try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        XCTAssertEqual(cg.bitsPerComponent,16)
        XCTAssertEqual(cg.width,480)
        XCTAssertEqual(cg.height,530)
        let out=try CreateEngine.read(.init(url:url,raw:false),limit:1024)
        for y in [0,50,254,255,256,257,450,511,512,529] {
            XCTAssertEqual(out.data[y*480+80].x,Float(y)/5300,accuracy:0.005)
        }
        for (x,y) in points { XCTAssertGreaterThan(out.data[y*480+x].x,0.53) }
    }
}
