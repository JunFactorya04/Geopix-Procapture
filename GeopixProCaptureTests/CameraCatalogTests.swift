import XCTest
@testable import GeopixProCapture

final class CameraCatalogTests: XCTestCase {
    func testEightyEightProfilesWithUniqueIDs() {
        XCTAssertEqual(CameraCatalog.all.count, 88)
        XCTAssertEqual(Set(CameraCatalog.all.map(\.id)).count, 88)
        XCTAssertEqual(CameraCatalog.all.filter { $0.brand == .sony }.count, 37)
        XCTAssertEqual(CameraCatalog.all.filter { $0.brand == .canon }.count, 35)
        XCTAssertEqual(CameraCatalog.all.filter { $0.brand == .nikon }.count, 16)
    }

    func testSonyProductCodes() {
        XCTAssertEqual(CameraCatalog.match("ILCE-7M4")?.id, "S07")
        XCTAssertEqual(CameraCatalog.match("Sony ILCE-7M4")?.id, "S07")
        XCTAssertEqual(CameraCatalog.match("ILCE-7CR")?.id, "S18")
        XCTAssertEqual(CameraCatalog.match("ILCE-7C")?.id, "S16", "exact match: A7C is not A7CR")
        XCTAssertEqual(CameraCatalog.match("ZV-1M2")?.id, "S27")
        XCTAssertEqual(CameraCatalog.friendlyName("ILCE-7M4"), "Sony α7 IV")
        XCTAssertEqual(CameraCatalog.friendlyName("Sony ILCE-6700"), "Sony α6700")
    }

    func testCanonAndNikonNames() {
        XCTAssertEqual(CameraCatalog.match("Canon EOS R6 Mark II")?.id, "C10")
        XCTAssertEqual(CameraCatalog.match("Canon EOS R6m2")?.id, "C10", "CCAPI short name")
        XCTAssertEqual(CameraCatalog.match("Canon EOS R6m3")?.id, "C11")
        XCTAssertEqual(CameraCatalog.match("EOS 6D Mark II")?.id, "C20")
        XCTAssertEqual(CameraCatalog.match("Canon EOS R")?.id, "C01")
        XCTAssertEqual(CameraCatalog.match("EOS R5")?.id, "C06")
        XCTAssertEqual(CameraCatalog.match("Nikon Z6 III")?.id, "N03")
        XCTAssertEqual(CameraCatalog.friendlyName("Canon EOS R5"), "Canon EOS R5")
    }

    func testUnknownNamesStayAsTheyAre() {
        XCTAssertNil(CameraCatalog.match("Sony camera"))
        XCTAssertNil(CameraCatalog.match(""))
        XCTAssertEqual(CameraCatalog.friendlyName("Sony camera"), "Sony camera")
        XCTAssertEqual(CameraCatalog.fallbackAsset(brand: "Sony"), "camera_sony")
        XCTAssertEqual(CameraCatalog.fallbackAsset(brand: nil), "camera_unknown")
    }

    func testEveryProfileHasItsPicture() {
        for m in CameraCatalog.all {
            XCTAssertNotNil(UIImage(named: m.asset), m.asset)
        }
        for a in ["camera_sony", "camera_canon", "camera_nikon", "camera_unknown"] {
            XCTAssertNotNil(UIImage(named: a), a)
        }
    }
}

final class CameraCatalogMakerTests: XCTestCase {
    func testBoxMakerLetters() {
        XCTAssertEqual(CameraCatalog.maker("S"), .sony)
        XCTAssertEqual(CameraCatalog.maker("c"), .canon)
        XCTAssertEqual(CameraCatalog.maker("Nikon"), .nikon)
        XCTAssertNil(CameraCatalog.maker("Fujifilm"))
        XCTAssertEqual(CameraCatalog.fallbackAsset(brand: "N"), "camera_nikon")
    }
}
