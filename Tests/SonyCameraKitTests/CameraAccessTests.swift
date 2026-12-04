import XCTest
@testable import CinemaUI

final class CameraAccessTests: XCTestCase {
    func testTapOutcomes() {
        XCTAssertEqual(StartChoice.outcome(region: .device, access: .ready), .openCamera)
        XCTAssertEqual(StartChoice.outcome(region: .device, access: .notAsked), .askThenOpenCamera)
        XCTAssertEqual(StartChoice.outcome(region: .device, access: .denied), .showCameraDenied)
        XCTAssertEqual(StartChoice.outcome(region: .sony, access: .denied), .openSony)
    }
}
