import XCTest
import Metal
@testable import CinemaUI

final class SpectrumShaderTests: XCTestCase {
    /// The shader is compiled on the device at launch, so a typo would only show as a black start screen.
    func testShaderCompiles() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let lib = try device.makeLibrary(source: SpectrumRenderer.source, options: nil)
        XCTAssertNotNil(lib.makeFunction(name: "spectrum_vertex"))
        XCTAssertNotNil(lib.makeFunction(name: "spectrum_fragment"))
    }
}
