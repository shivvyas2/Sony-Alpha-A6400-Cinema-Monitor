import XCTest
@testable import CinemaUI

final class StartLayoutTests: XCTestCase {
    func testTallIsStackedWideIsSideBySide() {
        XCTAssertEqual(StartLayout(size: CGSize(width: 393, height: 852)).axis, .stacked)      // iPhone upright
        XCTAssertEqual(StartLayout(size: CGSize(width: 852, height: 393)).axis, .sideBySide)   // iPhone on its side
        XCTAssertEqual(StartLayout(size: CGSize(width: 744, height: 1133)).axis, .stacked)     // iPad mini upright
        XCTAssertEqual(StartLayout(size: CGSize(width: 1376, height: 1032)).axis, .sideBySide) // 13-inch iPad
        XCTAssertEqual(StartLayout(size: CGSize(width: 320, height: 1032)).axis, .stacked)     // Slide Over
        XCTAssertEqual(StartLayout(size: CGSize(width: 500, height: 500)).axis, .sideBySide)   // square
    }
    func testRegionsFollowTheAxisAndTheSeamSelectsNothing() {
        let tall = StartLayout(size: CGSize(width: 400, height: 800))
        XCTAssertEqual(tall.region(at: CGPoint(x: 200, y: 100)), .device)
        XCTAssertEqual(tall.region(at: CGPoint(x: 200, y: 700)), .sony)
        XCTAssertNil(tall.region(at: CGPoint(x: 200, y: 400)))
        let wide = StartLayout(size: CGSize(width: 800, height: 400))
        XCTAssertEqual(wide.region(at: CGPoint(x: 100, y: 200)), .device)
        XCTAssertEqual(wide.region(at: CGPoint(x: 700, y: 200)), .sony)
        XCTAssertNil(wide.region(at: CGPoint(x: 400, y: 200)))
        XCTAssertNil(wide.region(at: CGPoint(x: -5, y: 200)))
    }
    func testFramesTileTheScreenAroundTheSeam() {
        let l = StartLayout(size: CGSize(width: 400, height: 800))
        XCTAssertEqual(l.frame(of: .device), CGRect(x: 0, y: 0, width: 400, height: 395))
        XCTAssertEqual(l.frame(of: .sony), CGRect(x: 0, y: 405, width: 400, height: 395))
    }
    func testRipplesExpireAndDragIsThrottled() {
        var r = SpectrumRipples()
        r.touchDown(at: CGPoint(x: 0.5, y: 0.5), time: 1.0)
        r.touchMoved(to: CGPoint(x: 0.6, y: 0.5), time: 1.05)     // too soon: no new ring
        r.touchMoved(to: CGPoint(x: 0.7, y: 0.5), time: 1.20)
        let live = r.uniforms(now: 1.3).filter { $0.z > 0 }
        XCTAssertEqual(live.count, 2); XCTAssertEqual(r.uniforms(now: 1.3).count, 10)
        XCTAssertTrue(r.uniforms(now: 10).allSatisfy { $0.z == -100 })
    }
    func testOldestRippleIsReplacedWhenFull() {
        var r = SpectrumRipples()
        for i in 0 ..< 12 { r.touchDown(at: CGPoint(x: 0.1, y: 0.1), time: Double(i) * 0.2) }
        let times = r.uniforms(now: 2.3).map(\.z).filter { $0 > -1 }
        XCTAssertEqual(times.count, 10); XCTAssertEqual(times.min()!, 0.4, accuracy: 1e-5)
    }
}
