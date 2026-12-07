import XCTest
@testable import CinemaUI

final class RawDeveloperTests: XCTestCase {
    func testDataThatIsNotARawGivesNothing() {
        XCTAssertNil(RawDeveloper.render(raw: Data("not a raw".utf8), recipe: nil))
    }

    /// Point CINEMAHUD_RAW_SAMPLE at a RAW file to develop it with every look into the same folder, for the eye.
    func testDevelopsASampleWhenGiven() throws {
        guard let path = ProcessInfo.processInfo.environment["CINEMAHUD_RAW_SAMPLE"] else { throw XCTSkip("no sample") }
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url)
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CINEMAHUD_RAW_OUT"] ?? NSTemporaryDirectory())
        for recipe in [Recipe?.none] + RecipeLibrary.all.map(Optional.some) {
            let jpeg = try XCTUnwrap(RawDeveloper.render(raw: data, type: url.pathExtension.lowercased() == "arw" ? "com.sony.arw-raw-image" : RawDeveloper.dng, recipe: recipe))
            try jpeg.write(to: out.appendingPathComponent("\(recipe?.id ?? "none").jpg"))
        }
    }
}
