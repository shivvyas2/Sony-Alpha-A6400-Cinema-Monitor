import XCTest
@testable import CinemaUI

final class RecipeTests: XCTestCase {
    func testLibraryHoldsTheSixApprovedRecipes() {
        XCTAssertEqual(RecipeLibrary.all.map(\.name), ["Night Amber", "Blue Hour", "Golden", "Overcast", "Daylight", "Mono"])
        XCTAssertEqual(Set(RecipeLibrary.all.map(\.id)).count, 10)
        XCTAssertNil(RecipeLibrary.recipe(id: "nope"))
        XCTAssertEqual(RecipeLibrary.recipe(id: "mono")?.name, "Mono")
    }
    func testNeutralRecipeLeavesColoursAlone() {
        let neutral = Recipe(id: "n", name: "N")
        for c in [SIMD3<Float>(0.1, 0.5, 0.9), SIMD3(0, 0, 0), SIMD3(1, 1, 1), SIMD3(0.5, 0.5, 0.5)] {
            let o = RecipeCube.apply(neutral, to: c)
            XCTAssertEqual(o.x, c.x, accuracy: 0.004); XCTAssertEqual(o.y, c.y, accuracy: 0.004); XCTAssertEqual(o.z, c.z, accuracy: 0.004)
        }
    }
    func testExposureAndContrastMoveTonesTheRightWay() {
        var r = Recipe(id: "e", name: "E"); r.exposure = 1
        XCTAssertGreaterThan(RecipeCube.apply(r, to: SIMD3(0.4, 0.4, 0.4)).x, 0.5)
        var c = Recipe(id: "c", name: "C"); c.contrast = 60
        XCTAssertLessThan(RecipeCube.apply(c, to: SIMD3(0.2, 0.2, 0.2)).x, 0.2)
        XCTAssertGreaterThan(RecipeCube.apply(c, to: SIMD3(0.8, 0.8, 0.8)).x, 0.8)
        var b = Recipe(id: "b", name: "B"); b.blacks = -60
        XCTAssertLessThan(RecipeCube.apply(b, to: SIMD3(0.1, 0.1, 0.1)).x, 0.1)
        XCTAssertEqual(RecipeCube.apply(b, to: SIMD3(0.9, 0.9, 0.9)).x, 0.9, accuracy: 0.02)
    }
    func testMonoHasNoColour() {
        let mono = RecipeLibrary.recipe(id: "mono")!
        for c in [SIMD3<Float>(0.9, 0.2, 0.1), SIMD3(0.1, 0.4, 0.9), SIMD3(0.3, 0.8, 0.2)] {
            let o = RecipeCube.apply(mono, to: c)
            XCTAssertEqual(o.x, o.y, accuracy: 0.002); XCTAssertEqual(o.y, o.z, accuracy: 0.002)
        }
    }
    func testSaturationOfOneColourBandLeavesOthersAlone() {
        var r = Recipe(id: "s", name: "S"); r.hsl["blue"] = Recipe.Band(hue: 0, saturation: -100, luminance: 0)
        let blue = RecipeCube.apply(r, to: SIMD3(0.1, 0.2, 0.9)), red = RecipeCube.apply(r, to: SIMD3(0.9, 0.15, 0.1))
        XCTAssertLessThan(blue.z - blue.x, 0.35)                         // blue pulled toward grey
        XCTAssertEqual(red.x, 0.9, accuracy: 0.01); XCTAssertEqual(red.y, 0.15, accuracy: 0.01)
    }
    func testCubeIsWellFormedAndComposesOverABase() {
        let golden = RecipeLibrary.recipe(id: "golden")!
        let cube = RecipeCube.build(golden)
        let n = RecipeCube.dimension
        XCTAssertEqual(cube.count, n * n * n * 4 * MemoryLayout<Float>.size)
        let values = cube.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertTrue(values.allSatisfy { $0 >= 0 && $0 <= 1 })
        // red varies fastest, as CIColorCube expects: entry 1 is (1/(n-1), 0, 0)
        let neutral = RecipeCube.build(Recipe(id: "n", name: "N")).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(neutral[4], 1 / Float(n - 1), accuracy: 0.004); XCTAssertEqual(neutral[5], 0, accuracy: 0.004)
        // over an identity base the result is the same cube
        XCTAssertEqual(RecipeCube.build(golden, over: (RecipeCube.build(Recipe(id: "n", name: "N")), n)).count, cube.count)
        let inverted = Data(bytes: neutral.enumerated().map { $0.offset % 4 == 3 ? 1 : 1 - $0.element }, count: neutral.count * 4)
        XCTAssertNotEqual(RecipeCube.build(golden, over: (inverted, n)), cube)
    }
    func testEveryLibraryRecipeChangesThePicture() {
        for r in RecipeLibrary.all {
            let o = RecipeCube.apply(r, to: SIMD3(0.7, 0.45, 0.3))
            XCTAssertGreaterThan(abs(o.x - 0.7) + abs(o.y - 0.45) + abs(o.z - 0.3), 0.02, r.name)
        }
    }
}

final class RecipeWiringTests: XCTestCase {
    @MainActor func testChosenRecipeBecomesTheLiveCubeAndIsRemembered() {
        UserDefaults.standard.removeObject(forKey: "recipe")
        let ov = OverlaySettings()
        XCTAssertNil(ov.recipe); XCTAssertNil(ov.activeLUT)
        ov.recipeID = "golden"
        XCTAssertEqual(ov.recipe?.name, "Golden")
        XCTAssertEqual(ov.activeLUT?.dimension, RecipeCube.dimension)
        XCTAssertEqual(ov.activeLUT?.data, RecipeCube.build(RecipeLibrary.recipe(id: "golden")!))
        XCTAssertEqual(OverlaySettings().recipeID, "golden")              // remembered
        ov.lutOn = false
        XCTAssertNotNil(ov.activeLUT)                                     // a look is not the log conversion switch
        ov.profile = .pp8; ov.lutOn = true
        XCTAssertNotEqual(ov.activeLUT?.data, RecipeCube.build(RecipeLibrary.recipe(id: "golden")!))   // laid over the 709 conversion
        ov.recipeID = nil
        XCTAssertNil(OverlaySettings().recipeID)
        ov.recipeID = "gone-in-a-later-version"
        XCTAssertNil(ov.recipe)
        UserDefaults.standard.removeObject(forKey: "recipe")
    }
    func testLoadingScreenCountsLooks() {
        let s = InstrumentStatus(camera: .ready, looks: 6, lastBridge: "", lastAddress: "")
        XCTAssertEqual(s.rows.map(\.label), ["CAMERA", "LOOKS", "SONY LINK"])
        XCTAssertEqual(s.rows[1].value, "6 LOADED")
    }
}
