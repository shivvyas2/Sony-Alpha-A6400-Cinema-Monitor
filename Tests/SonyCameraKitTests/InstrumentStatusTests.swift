import XCTest
@testable import CinemaUI

final class InstrumentStatusTests: XCTestCase {
    func testRowsReportRealState() {
        let s = InstrumentStatus(camera: .notAsked, looks: 6, lastBridge: "http://shivs-mac.local:8899", lastAddress: "")
        XCTAssertEqual(s.rows.map(\.label), ["CAMERA", "LOOKS", "SONY LINK"])
        XCTAssertEqual(s.rows.map(\.value), ["ASK ON FIRST USE", "6 LOADED", "LAST · shivs-mac"])
    }
    func testFallsBackToAddressThenStandby() {
        XCTAssertEqual(InstrumentStatus(camera: .denied, looks: 0, lastBridge: "", lastAddress: "192.168.122.1:8080").rows.map(\.value),
                       ["OFF IN SETTINGS", "NONE", "LAST · 192.168.122.1:8080"])
        XCTAssertEqual(InstrumentStatus(camera: .ready, looks: 6, lastBridge: "", lastAddress: "").rows[2].value, "STANDBY")
    }
}
