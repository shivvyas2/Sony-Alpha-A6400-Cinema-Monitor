import XCTest
import CoreImage
import ImageIO
@testable import CinemaUI

final class RecipeRendererTests: XCTestCase {
    private func sample(orientation: Int = 6) -> Data {
        let img = CIImage(color: CIColor(red: 0.8, green: 0.4, blue: 0.2)).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 200))
        let cg = CIContext().createCGImage(img, from: img.extent)!
        let out = NSMutableData()
        let d = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, cg, [kCGImagePropertyOrientation: orientation, kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Test lens"]] as CFDictionary)
        CGImageDestinationFinalize(d)
        return out as Data
    }
    private func centre(_ data: Data) -> (Int, Int, Int) {
        let cg = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil)!
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: -CGFloat(cg.width) / 2, y: -CGFloat(cg.height) / 2, width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (Int(px[0]), Int(px[1]), Int(px[2]))
    }
    func testKeepsSizeOrientationAndDetails() throws {
        let out = try XCTUnwrap(RecipeRenderer.render(jpeg: sample(), recipe: RecipeLibrary.recipe(id: "golden")!))
        let src = CGImageSourceCreateWithData(out as CFData, nil)!
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        XCTAssertEqual(p[kCGImagePropertyPixelWidth] as? Int, 320); XCTAssertEqual(p[kCGImagePropertyPixelHeight] as? Int, 200)
        XCTAssertEqual(p[kCGImagePropertyOrientation] as? Int, 6)
        XCTAssertEqual((p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] as? String, "Test lens")
    }
    func testMonoPhotoIsGreyAndColourRecipesAreNot() throws {
        let (r, g, b) = centre(try XCTUnwrap(RecipeRenderer.render(jpeg: sample(), recipe: RecipeLibrary.recipe(id: "mono")!)))
        XCTAssertLessThan(abs(r - g), 14); XCTAssertLessThan(abs(g - b), 14)      // grain allows a little spread
        let (r2, _, b2) = centre(try XCTUnwrap(RecipeRenderer.render(jpeg: sample(), recipe: RecipeLibrary.recipe(id: "golden")!)))
        XCTAssertGreaterThan(r2 - b2, 60)
    }
    func testNotAPictureGivesNil() { XCTAssertNil(RecipeRenderer.render(jpeg: Data([1, 2, 3]), recipe: RecipeLibrary.all[0])) }

    /// Not a check: with CINEMAHUD_RECIPE_SHEET=<folder of JPEGs> it writes every photo in every recipe to <folder>/out.
    func testWriteContactSheet() throws {
        guard let dir = ProcessInfo.processInfo.environment["CINEMAHUD_RECIPE_SHEET"] else { throw XCTSkip("no folder given") }
        let base = URL(fileURLWithPath: dir), out = base.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for f in try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) where f.pathExtension == "jpg" {
            let data = try Data(contentsOf: f)
            for r in RecipeLibrary.all {
                try RecipeRenderer.render(jpeg: data, recipe: r)?.write(to: out.appendingPathComponent("\(f.deletingPathExtension().lastPathComponent)-\(r.id).jpg"))
            }
        }
    }
}
