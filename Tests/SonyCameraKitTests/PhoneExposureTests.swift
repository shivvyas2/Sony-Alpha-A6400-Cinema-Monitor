import XCTest
@testable import SonyCameraKit
@testable import CinemaUI

final class PhoneExposureTests: XCTestCase {
    func testParsesShutterStrings() {
        XCTAssertEqual(PhoneExposure.seconds("1/250")!, 1.0 / 250, accuracy: 1e-9)
        XCTAssertEqual(PhoneExposure.seconds("1")!, 1, accuracy: 1e-9)
        XCTAssertNil(PhoneExposure.seconds("fast"))
    }
    func testShutterCandidatesClipToDeviceRange() {
        let c = PhoneExposure.shutterCandidates(minSeconds: 1.0 / 5000, maxSeconds: 1.0 / 3)
        XCTAssertEqual(c.first, "1/4"); XCTAssertEqual(c.last, "1/4000")
    }
    func testIsoCandidatesClipToDeviceRange() {
        XCTAssertEqual(PhoneExposure.isoCandidates(min: 34, max: 3264), ["50", "64", "100", "125", "200", "400", "800", "1600", "3200"])
    }
    func testNarrowRangeNeverEmpty() {
        XCTAssertEqual(PhoneExposure.isoCandidates(min: 210, max: 380), ["200"])       // nearest table value
        XCTAssertEqual(PhoneExposure.shutterCandidates(minSeconds: 1.0 / 70, maxSeconds: 1.0 / 55).count, 1)
    }
    func testNearestPicksClosestInStops() {
        XCTAssertEqual(PhoneExposure.nearestShutter(toSeconds: 1.0 / 180, in: PhoneExposure.shutterTable), "1/250")
        XCTAssertEqual(PhoneExposure.nearestISO(to: 90, in: PhoneExposure.isoTable), "100")
    }
    func testApertureLabelAndCompensation() {
        XCTAssertEqual(PhoneExposure.fNumberLabel(1.78), "1.8")
        let c = PhoneExposure.compensation(bias: 0.67, minBias: -8, maxBias: 8)
        XCTAssertEqual(c.index, 2); XCTAssertEqual(c.minIndex, -24); XCTAssertEqual(c.maxIndex, 24); XCTAssertEqual(c.stepIndex, 1)
        XCTAssertEqual(PhoneExposure.bias(forIndex: -3), -1, accuracy: 1e-6)
    }
}

final class ZoomStopTests: XCTestCase {
    func testStopsRunWidestFirstWithADigitalTwoWhenNoLensSitsThere() {
        let stops = ZoomStop.stops(lenses: ["Main · 1×", "Ultra Wide · 0.5×", "Telephoto · 3×", "Front"])
        XCTAssertEqual(stops.map(\.reach), [0.5, 1, 2, 3])
        XCTAssertEqual(stops[2].lens, "Main · 1×")
    }
    func testNoDigitalTwoBesideATwoTimesLens() {
        XCTAssertEqual(ZoomStop.stops(lenses: ["Main · 1×", "Telephoto · 2×"]).map(\.reach), [1, 2])
    }
    func testActiveStopFollowsThePinch() {
        let stops = ZoomStop.stops(lenses: ["Main · 1×", "Ultra Wide · 0.5×"])
        XCTAssertEqual(ZoomStop.active(in: stops, lens: "Main · 1×", zoom: 1.6)?.reach, 1)
        XCTAssertEqual(ZoomStop.active(in: stops, lens: "Main · 1×", zoom: 2.3)?.reach, 2)
        XCTAssertEqual(ZoomStop.active(in: stops, lens: "Ultra Wide · 0.5×", zoom: 1)?.reach, 0.5)
        XCTAssertNil(ZoomStop.active(in: stops, lens: "Front", zoom: 1))
    }
    func testZoomLabels() {
        XCTAssertEqual(PhoneExposure.zoomLabel(0.5), "0.5×"); XCTAssertEqual(PhoneExposure.zoomLabel(1), "1×"); XCTAssertEqual(PhoneExposure.zoomLabel(2.44), "2.4×")
    }
}
