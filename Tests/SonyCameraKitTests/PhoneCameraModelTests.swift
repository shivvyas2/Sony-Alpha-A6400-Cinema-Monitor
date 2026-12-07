import XCTest
@testable import SonyCameraKit

final class PhoneCameraModelTests: XCTestCase {
    func testStateExposesManualControlsButNotAperture() {
        let s = PhoneCameraModel(limits: .demo).cameraState(battery: nil)
        XCTAssertTrue(s.supports("setShutterSpeed")); XCTAssertTrue(s.supports("setExposureMode"))
        XCTAssertFalse(s.supports("setFNumber"))
        XCTAssertEqual(s.fNumber, "1.8"); XCTAssertTrue(s.fNumberCandidates.isEmpty)
        XCTAssertEqual(s.shootMode, "still"); XCTAssertEqual(s.shootModeCandidates, ["still", "movie"])
        XCTAssertEqual(s.exposureModeCandidates, ["Auto", "Manual"])
        XCTAssertFalse(s.shutterSpeedCandidates.isEmpty); XCTAssertFalse(s.isoCandidates.isEmpty)
    }
    func testChoosingShutterInAutoSwitchesToManualAndKeepsMeteredISO() {
        var m = PhoneCameraModel(limits: .demo)
        m.meter(seconds: 1.0 / 120, iso: 410)
        XCTAssertEqual(m.exposureMode, "Auto"); XCTAssertEqual(m.shutter, "1/125"); XCTAssertEqual(m.iso, "400")
        m.setShutter("1/500")
        XCTAssertEqual(m.exposureMode, "Manual"); XCTAssertEqual(m.shutter, "1/500"); XCTAssertEqual(m.iso, "400")
        m.meter(seconds: 1.0 / 30, iso: 3200)                    // Auto readings no longer move Manual values
        XCTAssertEqual(m.shutter, "1/500"); XCTAssertEqual(m.iso, "400")
    }
    func testWhiteBalanceKelvinIsClamped() {
        var m = PhoneCameraModel(limits: .demo)
        m.setWhiteBalance(mode: "Color Temperature", kelvin: 12000)
        XCTAssertEqual(m.cameraState(battery: nil).colorTemperature, 9900)
        XCTAssertEqual(m.cameraState(battery: nil).whiteBalanceMode, "Color Temperature")
    }
    func testFocusDriveMovesLensAndSelectsManualFocus() {
        var m = PhoneCameraModel(limits: .demo)
        let before = m.lensPosition
        m.focusDrive(steps: 5)
        XCTAssertEqual(m.focusMode, "MF"); XCTAssertEqual(m.lensPosition, min(1, before + 0.10), accuracy: 1e-5)
    }
    func testNoManualFocusLensOffersOnlyAutofocus() {
        var l = PhoneLimits.demo; l.supportsManualFocus = false
        XCTAssertEqual(PhoneCameraModel(limits: l).cameraState(battery: nil).focusModeCandidates, ["AF-C"])
    }
    func testDemoBackendTakesAPicture() async throws {
        let b = DemoPhoneBackend()
        _ = try await b.connect()
        var events = b.captureEvents().makeAsyncIterator()
        try await b.takePicture()
        guard case .image(let img)? = await events.next() else { return XCTFail("no image") }
        XCTAssertEqual(img.kind, .jpeg); XCTAssertTrue(FileManager.default.fileExists(atPath: img.url.path))
        await b.disconnect()
    }
}

final class PhoneShotKeepingTests: XCTestCase {
    /// A shot from an earlier session must still be on disk after the camera is opened again.
    func testReconnectKeepsEarlierShots() async throws {
        let a = DemoPhoneBackend()
        _ = try await a.connect()
        var events = a.captureEvents().makeAsyncIterator()
        try await a.takePicture()
        guard case .image(let img)? = await events.next() else { return XCTFail("no image") }
        await a.disconnect()
        let b = DemoPhoneBackend()
        _ = try await b.connect()
        XCTAssertTrue(FileManager.default.fileExists(atPath: img.url.path))
        await b.disconnect()
    }
}
