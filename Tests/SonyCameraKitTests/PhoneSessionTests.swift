import XCTest
@testable import SonyCameraKit

@MainActor
final class PhoneSessionTests: XCTestCase {
    private func waitUntil(_ what: String, _ cond: @escaping () -> Bool) async {
        for _ in 0 ..< 200 { if cond() { return }; try? await Task.sleep(for: .milliseconds(20)) }
        XCTFail("timed out waiting for \(what)")
    }
    func testConnectsShowsFramesAndTakesPictureWithoutQualityCheck() async {
        let s = CameraSession()
        s.restoresEarlierPhotos = false
        await s.connectDemoPhone(name: "This iPhone")
        XCTAssertEqual(s.phase, .live); XCTAssertEqual(s.transport, .phone); XCTAssertEqual(s.cameraName, "This iPhone")
        XCTAssertFalse(s.qualityCheckAvailable); XCTAssertTrue(s.focusDriveAvailable)
        await waitUntil("a frame") { s.frame != nil }
        XCTAssertEqual(s.frameSize, CGSize(width: 1440, height: 1080))
        await s.takePicture()
        await waitUntil("a shot") { s.captures.count == 1 && s.captures[0].transferring == false }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(s.quality.isEmpty)
        s.disconnect()
    }
    func testEarlierPhotosComeBackOnTheNextSessionWithoutCountingAsNew() async {
        let first = CameraSession()
        first.restoresEarlierPhotos = false
        await first.connectDemoPhone(name: "This iPhone")
        await first.takePicture()
        await waitUntil("a shot") { first.captures.count == 1 && first.captures[0].transferring == false }
        let taken = first.captures[0].jpeg?.url
        first.disconnect()

        let next = CameraSession()
        await next.connectDemoPhone(name: "This iPhone")
        XCTAssertEqual(next.captures.last?.jpeg?.url.resolvingSymlinksInPath(), taken?.resolvingSymlinksInPath())
        XCTAssertNil(next.reviewShot)
        XCTAssertEqual(Set(next.captures.compactMap { $0.jpeg?.id }), next.earlierImageIDs)
        XCTAssertLessThanOrEqual(next.captures.count, CameraSession.earlierPhotoLimit)
        let before = next.captures.count
        await next.takePicture()
        await waitUntil("a new shot") { next.captures.count == before + 1 && next.captures.last?.transferring == false }
        XCTAssertFalse(next.earlierImageIDs.contains(next.captures.last!.jpeg!.id))
        XCTAssertNil(next.reviewShot)                   // this device's camera stays live after a shot
        next.disconnect()
    }
    func testManualShutterReachesState() async {
        let s = CameraSession()
        await s.connectDemoPhone(name: "This iPhone")
        await s.setShutterSpeed("1/500")
        await waitUntil("manual shutter") { s.state.shutterSpeed == "1/500" && s.state.exposureMode == "Manual" }
        s.disconnect()
    }
    func testDisconnectClearsFrameAndReconnectWorks() async {
        let s = CameraSession()
        await s.connectDemoPhone(name: "This iPhone")
        await waitUntil("a frame") { s.frame != nil }
        s.disconnect()
        XCTAssertNil(s.frame); XCTAssertEqual(s.phase, .idle); XCTAssertNil(s.transport)
        await s.connectDemoPhone(name: "This iPhone")
        await waitUntil("a frame again") { s.frame != nil }
        s.disconnect()
    }
}

@MainActor
final class PhonePhotoFilterTests: XCTestCase {
    func testFilterIsAppliedToTheSavedPhotoAndCanChangeWhileConnected() async throws {
        let s = CameraSession()
        s.restoresEarlierPhotos = false
        s.phonePhotoFilter = { _ in Data("first".utf8) }
        await s.connectDemoPhone(name: "This iPhone")
        await s.takePicture()
        for _ in 0 ..< 200 where s.captures.first?.jpeg == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(s.captures.first?.jpeg?.url)), Data("first".utf8))
        s.phonePhotoFilter = { _ in nil }                                  // a filter that fails keeps the camera's own picture
        await s.takePicture()
        for _ in 0 ..< 200 where s.captures.count < 2 || s.captures.last?.jpeg == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertGreaterThan(try Data(contentsOf: XCTUnwrap(s.captures.last?.jpeg?.url)).count, 1000)
        s.disconnect()
    }
}
