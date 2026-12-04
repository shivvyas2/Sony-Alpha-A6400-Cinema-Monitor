# iPhone Camera Stage 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship CinemaHUD 2.6.0 to TestFlight with the Instrument loading screen, the split live-Spectrum start screen, and the device's own camera as a manually controlled photo camera behind the existing screens.

**Architecture:** The device camera is a fourth `CameraBackend`. It fills `CameraState` candidates and `availableAPIs`, so the existing readouts, sheets and review screen drive it with no special cases. Everything that can be decided without a camera (exposure tables, start-screen layout, ripple bookkeeping, loading-row text) is a pure type in the package and is unit-tested on macOS; the AVFoundation and Metal parts are thin and iOS-only. A demo backend stands in for the camera in the Simulator and in tests.

**Tech Stack:** Swift 5.9, SwiftUI, AVFoundation, MetalKit (shader source compiled at run time, as `MetalFrameView` does), XCTest, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-03-iphone-camera-recipes-design.md` (sections 1, 2, 3 and 7; build-order stage 1).

## Global Constraints

- iOS 17.0 minimum; iPhone and iPad (`TARGETED_DEVICE_FAMILY "1,2"`). macOS 14 must still build with `swift build`.
- The Mac app's behaviour and screens do not change. iOS-only code is behind `#if os(iOS)` (or `#if !os(macOS)`, matching the file it sits in).
- No `.metal` files: `scripts/build-dmg.sh` uses `swift build`, which does not compile them. Shaders are Swift string literals compiled with `device.makeLibrary(source:options:)`.
- `Theme` colours and fonts only, except the Spectrum field.
- No film grain or noise on the start screen. The word "IMAX" appears nowhere.
- Camera permission is requested only when THIS IPHONE / THIS IPAD is tapped. The Local Network prompt must not appear before SONY CAMERA is tapped.
- Stage 1 has no video on the phone source, no recipes, no ProRAW, and saves JPEG.
- Reduce Motion: the Spectrum field is still and does not ripple; the loading screen shows its final state briefly.
- Work happens on branch `iphone-camera-stage1`. Do not commit or push: the owner has asked for a TestFlight upload, not a git commit. Each task ends at a green test run instead of a commit.
- Version 2.6.0, build 16, in `iOS/project.yml`, `iOS/CinemaHUDMobile/Info.plist` and `Resources/Info.plist`; run `xcodegen generate` in `iOS/` after editing `project.yml`.
- Test command for package tests: `swift test --filter <TestClass>` from the repo root. Known unrelated failures on some machines: the timing/GPU tests in `MotionInterpolatorTests` and `LogicTransportTests`.

## Review Focus

- Camera access denied or restricted: tapping THIS IPHONE must show a one-line reason and a Settings button, never a black camera screen. (Task 6 test.)
- A device whose camera reports an ISO or shutter range narrower than the tables (iPad, front camera): candidates must be clipped to the device range and never empty. (Task 1 tests.)
- Choosing a shutter or ISO value while exposure is Auto must switch to Manual and keep the other value where Auto had it, not jump to a default. (Task 2 test.)
- Rotating or resizing (Split View) while the start screen is up must re-evaluate stacked vs side by side, and a tap must select the region under the finger in the new layout. (Task 4 tests.)
- Leaving the camera (Disconnect) and re-entering must not leave the capture session running or show a stale frame. (Task 3 test.)

---

### Task 1: Exposure tables for a phone camera

**Files:**
- Create: `Sources/SonyCameraKit/Phone/PhoneExposure.swift`
- Test: `Tests/SonyCameraKitTests/PhoneExposureTests.swift`

**Interfaces:**
- Produces:
  - `public enum PhoneExposure`
  - `static let shutterTable: [String]` — in order, slowest first: `"1"`, `"1/2"`, `"1/4"`, `"1/8"`, `"1/15"`, `"1/30"`, `"1/50"`, `"1/60"`, `"1/100"`, `"1/125"`, `"1/250"`, `"1/500"`, `"1/1000"`, `"1/2000"`, `"1/4000"`, `"1/8000"`
  - `static let isoTable: [String]` — `"25"`, `"32"`, `"50"`, `"64"`, `"100"`, `"125"`, `"200"`, `"400"`, `"800"`, `"1600"`, `"3200"`, `"6400"`, `"12800"`
  - `static func seconds(_ shutter: String) -> Double?`
  - `static func shutterCandidates(minSeconds: Double, maxSeconds: Double) -> [String]`
  - `static func isoCandidates(min: Float, max: Float) -> [String]`
  - `static func nearestShutter(toSeconds: Double, in: [String]) -> String?`
  - `static func nearestISO(to: Float, in: [String]) -> String?`
  - `static func fNumberLabel(_ aperture: Float) -> String` — one decimal, `1.78 → "1.8"`
  - `static func compensation(bias: Float, minBias: Float, maxBias: Float) -> ExposureCompensation` — thirds of a stop (`stepIndex 1`)
  - `static func bias(forIndex: Int) -> Float`

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import SonyCameraKit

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
```

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter PhoneExposureTests` — Expected: build error, `PhoneExposure` not found.

- [ ] **Step 3: Implement `PhoneExposure`**

"Nearest" compares in stops (log2 of the ratio), not linear distance. An empty clip falls back to the single nearest table value.

- [ ] **Step 4: Run to verify they pass**

Run: `swift test --filter PhoneExposureTests` — Expected: 6 tests pass.

---

### Task 2: Phone camera state model and the demo backend

The state logic (what the controls show, what a setter changes) lives in one pure type shared by the real and the demo backend, so it is tested once without a camera.

**Files:**
- Modify: `Sources/SonyCameraKit/CameraBackend.swift` (add transport kind and the image live-view hook)
- Create: `Sources/SonyCameraKit/Phone/PhoneCameraModel.swift`
- Create: `Sources/SonyCameraKit/Phone/DemoPhoneBackend.swift`
- Test: `Tests/SonyCameraKitTests/PhoneCameraModelTests.swift`

**Interfaces:**
- Consumes: `PhoneExposure` (Task 1).
- Produces:
  - `CameraTransportKind.phone` with raw value `"Device"`.
  - `public struct LiveImage: @unchecked Sendable { public let image: CIImage; public init(_:) }`
  - Protocol extension default: `func liveviewImages() -> AsyncThrowingStream<LiveImage, Error>? { nil }`. A backend that returns non-nil is never asked for `liveviewFrames()`.
  - `public struct PhoneLimits: Sendable, Equatable { minISO, maxISO: Float; minShutter, maxShutter: Double; aperture: Float; minBias, maxBias: Float; focalLengthMM: Double?; supportsManualFocus: Bool; supportsTouchFocus: Bool; maxZoom: Double }` (`maxZoom` 1 = no zoom)
  - `public struct PhoneCameraModel: Sendable, Equatable`
    - `init(limits: PhoneLimits)`
    - `var exposureMode: String` — `"Auto"` or `"Manual"`; `var shutter: String`, `var iso: String`, `var whiteBalanceMode: String` (`"Auto WB"` or `"Color Temperature"`), `var kelvin: Int`, `var biasIndex: Int`, `var focusMode: String` (`"AF-C"` or `"MF"`), `var lensPosition: Float` (0…1), `var touchPoint: (x: Double, y: Double)?`, `var capturing: Bool`, `var shots: Int`
    - `mutating func meter(seconds: Double, iso: Float)` — what Auto has reached; ignored in Manual
    - `mutating func setShutter(_:)`, `setISO(_:)` — both switch `exposureMode` to `"Manual"`
    - `mutating func setExposureMode(_:)`, `setWhiteBalance(mode:kelvin:)` (Kelvin clamped 2500…9900), `setBias(index:)`, `setFocusMode(_:)`, `focusDrive(steps:)` (each step moves `lensPosition` by 0.02, clamped, and sets `"MF"`)
    - `func cameraState(battery: BatteryInfo?) -> CameraState`
  - `public final class DemoPhoneBackend: CameraBackend` — `init(name: String = "This iPhone", limits: PhoneLimits = .demo)`; `PhoneLimits.demo` = ISO 32…6400, shutter 1/8000…1 s, aperture 1.78, bias ±8, focal length 24, manual and touch focus on, `maxZoom` 10. Live view yields a 1440×1080 `LiveImage` of a slowly moving colour gradient about 30 times a second; `takePicture()` writes a JPEG of the current frame into `FileManager.default.temporaryDirectory/CinemaHUD-phone/` and emits `.image` then `.finished`.

`cameraState` rules (these are what the tests pin):
- `availableAPIs` always contains `setShutterSpeed`, `setIsoSpeedRate`, `setWhiteBalance`, `setExposureCompensation`, `setFocusMode`, `setExposureMode`, `actTakePicture`, `setTouchAFPosition`; `actZoom` only when `limits.maxZoom > 1`; never `setFNumber` or `startMovieRec`. `zoomPosition` is 0…100 across `1…maxZoom` on a log scale (model property `var zoom: Double`, `mutating func setZoom(_:)` clamped). Before adding names, check the exact strings the views pass to `supports(_:)` with `grep -rn 'supports("' Sources/CinemaUI` and use those.
- `shootMode "still"`, `shootModeCandidates ["still"]`, `exposureModeCandidates ["Auto", "Manual"]`, `focusModeCandidates ["AF-C", "MF"]` (only `["AF-C"]` when `supportsManualFocus` is false), `whiteBalanceCandidates ["Auto WB", "Color Temperature"]`.
- `fNumber` is `PhoneExposure.fNumberLabel(limits.aperture)`, `fNumberCandidates` empty.
- `cameraStatus` is `"StillCapturing"` while `capturing`, else `"IDLE"`; `liveviewStatus true`; `numberOfShots` = `shots`.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import SonyCameraKit

final class PhoneCameraModelTests: XCTestCase {
    func testStateExposesManualControlsButNotAperture() {
        let s = PhoneCameraModel(limits: .demo).cameraState(battery: nil)
        XCTAssertTrue(s.supports("setShutterSpeed")); XCTAssertTrue(s.supports("setExposureMode"))
        XCTAssertFalse(s.supports("setFNumber"))
        XCTAssertEqual(s.fNumber, "1.8"); XCTAssertTrue(s.fNumberCandidates.isEmpty)
        XCTAssertEqual(s.shootMode, "still"); XCTAssertEqual(s.shootModeCandidates, ["still"])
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
```

- [ ] **Step 2: Run to verify they fail** — `swift test --filter PhoneCameraModelTests`; Expected: build error.
- [ ] **Step 3: Implement** the transport kind, `LiveImage`, the protocol default, `PhoneLimits`, `PhoneCameraModel`, `DemoPhoneBackend`. The demo backend keeps a `PhoneCameraModel`, republishes `cameraState` on `stateUpdates()` after every setter, and throws `UnsupportedOperation` for `setFNumber`, `startMovie`, `stopMovie`, `setShootMode("movie")`.
- [ ] **Step 4: Run to verify they pass** — Expected: 6 tests pass. Also run `swift build` — Expected: `Build complete`.

---

### Task 3: Session support for the phone source

**Files:**
- Modify: `Sources/SonyCameraKit/CameraSession.swift` (`startLiveview`/`consume` around lines 268–318, `measure` around line 207, `focusDriveAvailable` around line 86, new connect methods after `connectBridge`)
- Test: `Tests/SonyCameraKitTests/PhoneSessionTests.swift`

**Interfaces:**
- Consumes: `LiveImage`, `liveviewImages()`, `DemoPhoneBackend`, `CameraTransportKind.phone` (Task 2).
- Produces:
  - `public func connectDemoPhone(name: String) async`
  - `public var qualityCheckAvailable: Bool { transport != .phone }`
  - `focusDriveAvailable` is also true when `transport == .phone` and `state.focusModeCandidates.contains("MF")`.
  - Live view: when `backend.liveviewImages()` is non-nil the session displays each `LiveImage.image` directly (no JPEG decode, no `jpegFrames` broadcast, no interpolator) and still updates `sourceFPS`.
  - `measure(_:in:)` returns immediately when `transport == .phone`.

- [ ] **Step 1: Write the failing tests**

```swift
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
```

Check the name of the session's take-picture method first (`grep -n "func takePicture\|func shoot" Sources/SonyCameraKit/CameraSession.swift`) and use it in the test.

- [ ] **Step 2: Run to verify they fail** — `swift test --filter PhoneSessionTests`; Expected: build error.
- [ ] **Step 3: Implement** the changes listed under Interfaces.
- [ ] **Step 4: Run to verify they pass** — Expected: 3 tests pass. Then `swift test --filter "CaptureTests|ShotLogTests|BridgeTests"` — Expected: still passing.

---

### Task 4: Start-screen layout and ripple bookkeeping

**Files:**
- Create: `Sources/CinemaUI/Start/StartLayout.swift`
- Create: `Sources/CinemaUI/Start/SpectrumRipples.swift`
- Test: `Tests/SonyCameraKitTests/StartLayoutTests.swift` (this test target already depends on `CinemaUI`)

**Interfaces:**
- Produces:
  - `public enum StartRegion: Sendable { case device, sony }`
  - `public struct StartLayout: Sendable, Equatable`
    - `public enum Axis { case stacked, sideBySide }`
    - `init(size: CGSize)`; `let axis: Axis` — `.stacked` when `size.height > size.width`, else `.sideBySide`
    - `static let seam: CGFloat = 10`, `static let inset: CGFloat = 22`, `static let cornerRadius: CGFloat = 36`
    - `func frame(of: StartRegion) -> CGRect` — device is top (stacked) or leading (side by side); the two frames exclude the seam
    - `func region(at: CGPoint) -> StartRegion?` — nil on the seam or outside
  - `public struct SpectrumRipples: Sendable`
    - `static let capacity = 10`, `static let lifetime: Double = 4.5`, `static let dragInterval: Double = 0.11`
    - `mutating func touchDown(at unit: CGPoint, time: Double)`
    - `mutating func touchMoved(to unit: CGPoint, time: Double)` — adds a ring only if `dragInterval` has passed since the last one
    - `func uniforms(now: Double) -> [SIMD3<Float>]` — always `capacity` entries `(x, y, startTime)`; expired or unused slots have `startTime = -100`

- [ ] **Step 1: Write the failing tests**

```swift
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
```

- [ ] **Step 2: Run to verify they fail** — `swift test --filter StartLayoutTests`; Expected: build error.
- [ ] **Step 3: Implement** both types.
- [ ] **Step 4: Run to verify they pass** — Expected: 5 tests pass.

---

### Task 5: The Spectrum field view

**Files:**
- Create: `Sources/CinemaUI/Start/SpectrumFieldView.swift`

**Interfaces:**
- Consumes: `SpectrumRipples`, `StartLayout.inset`, `StartLayout.cornerRadius` (Task 4).
- Produces: `struct SpectrumFieldView: View { init(ripples: SpectrumRipples, still: Bool) }` — fills its container with the colour field on black. `still == true` draws one frame at shader time 3.0 and ignores ripples.

- [ ] **Step 1: Port the shader**

The reference is the WebGL fragment shader in `.superpowers/brainstorm/54675-1796329597/content/spectrum-live.html` (the `FRAG` array). Port it to Metal Shading Language as a Swift string, one full-screen triangle strip, uniforms `resolution: float2`, `time: float`, `scale: float` (the view's `contentScaleFactor`, replacing `u_dpr`), `touches: float3[10]`. Keep every constant from the reference: ring speed 0.42, ring frequency 34, decay 0.95, bend 0.022, glint 0.16, flow rate 0.16, the five base colours and four corner pools with their positions and radius 0.30, inset 22, corner radius 36, glow falloff 9. Metal's origin is top-left, so drop the reference's `uv.y = 1. - uv.y` flip.

- [ ] **Step 2: Implement the view**

An `MTKView` wrapped for SwiftUI (`UIViewRepresentable` on iOS, `NSViewRepresentable` on macOS so the package still builds), following `MetalFrameView.swift` for device, pipeline and run-time shader compilation. `preferredFramesPerSecond = 60`; `isPaused = true` and `enableSetNeedsDisplay = true` when `still`; pause in `dismantle` and when the window is nil. Time is seconds since the view was created.

- [ ] **Step 3: Verify it builds on both platforms**

Run: `swift build` — Expected: `Build complete`. (iOS is verified on screen in Task 8.)

---

### Task 6: Start screen and the Sony second screen

**Files:**
- Create: `Sources/CinemaUI/Start/CameraAccess.swift`
- Create: `Sources/CinemaUI/Start/StartView.swift`
- Create: `Sources/CinemaUI/Start/SonyConnectScreen.swift`
- Test: `Tests/SonyCameraKitTests/CameraAccessTests.swift`

**Interfaces:**
- Consumes: `StartLayout`, `StartRegion`, `SpectrumRipples`, `SpectrumFieldView`; `ConnectView` (unchanged).
- Produces:
  - `public enum CameraAccess: Sendable, Equatable { case ready, notAsked, denied }` with `static func current() -> CameraAccess` (iOS: from `AVCaptureDevice.authorizationStatus(for: .video)`, restricted counts as denied; macOS: `.denied`) and `static func request() async -> CameraAccess`.
  - `public struct StartChoice: Sendable, Equatable` — pure decision for a tap: `static func outcome(region: StartRegion, access: CameraAccess) -> Outcome` where `Outcome` is `.openCamera`, `.askThenOpenCamera`, `.showCameraDenied`, `.openSony`.
  - `public struct StartView: View { public init(deviceName: String, onDevice: @escaping () -> Void, onSony: @escaping () -> Void) }`
  - `public struct SonyConnectScreen: View { public init(onBack: @escaping () -> Void) }` — a back control in the top-leading corner (`Theme.label`, "‹ BACK") over the existing `ConnectView()`.

Copy on the start screen, exact:
- Device region title: `THIS IPHONE` or `THIS IPAD` (from `deviceName`, uppercased); subtitle `Shoot with the built-in camera`.
- Sony region title: `SONY CAMERA`; subtitle `Mac Bridge or Wi-Fi`.
- Seam plate: `CINEMA HUD`.
- Camera denied, replacing the device subtitle: `Camera access is off for CinemaHUD.` with a button `Open Settings` (opens `UIApplication.openSettingsURLString`).

Layout: titles 20 pt bold, tracking 0.8; subtitles 11.5 pt; text colour `Color(red: 0.04, green: 0.04, blue: 0.045)`. In each region the label block sits 24 pt inside the field's inner edge: top-leading for the device region and bottom-leading for the Sony region when stacked; bottom-leading and bottom-trailing when side by side. Each label block has a white plate at 22 % opacity, 6 pt corner radius, 8 pt padding, so it stays readable wherever the colour drifts. On screens wider than 700 pt, titles are 26 pt and subtitles 14 pt.

Behaviour: one `DragGesture(minimumDistance: 0)` over the whole view feeds `SpectrumRipples` (`touchDown` on first value, `touchMoved` after) with unit coordinates; on end, if the touch ended in the same region it began in and moved less than 20 pt, apply `StartChoice.outcome` 0.35 s later. Both regions are accessibility buttons labelled with title and subtitle; `still` follows `accessibilityReduceMotion`.

- [ ] **Step 1: Write the failing test**

```swift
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
```

- [ ] **Step 2: Run to verify it fails** — `swift test --filter CameraAccessTests`; Expected: build error.
- [ ] **Step 3: Implement** the three files.
- [ ] **Step 4: Run to verify** — `swift test --filter CameraAccessTests` passes; `swift build` completes.

---

### Task 7: The real phone camera backend

**Files:**
- Create: `Sources/SonyCameraKit/Phone/PhoneCameraBackend.swift` (whole file inside `#if os(iOS)`)
- Modify: `Sources/SonyCameraKit/CameraSession.swift` (add `connectPhone`)

**Interfaces:**
- Consumes: `PhoneCameraModel`, `PhoneLimits`, `PhoneExposure`, `LiveImage` (Tasks 1–2).
- Produces:
  - `public final class PhoneCameraBackend: CameraBackend` — `init(name: String)`; `kind == .phone`.
  - `CameraSession.connectPhone(name: String) async` (iOS only): uses `DemoPhoneBackend` when no camera device exists (Simulator) or when the environment has `CINEMAHUD_PHONE=demo`; otherwise `PhoneCameraBackend`.

Behaviour the implementer must match:
- Session preset `.photo`. Device: the widest-capability back camera available, tried in this order: `.builtInTripleCamera`, `.builtInDualWideCamera`, `.builtInDualCamera`, `.builtInWideAngleCamera`. Front camera: `.builtInWideAngleCamera`, position `.front`.
- `connect()` throws an error whose description is `Camera access is off for CinemaHUD.` when not authorised (it never requests access itself), and `This device has no camera.` when no device is found.
- Live view: `AVCaptureVideoDataOutput`, BGRA, `alwaysDiscardsLateVideoFrames = true`; each sample buffer becomes `LiveImage(CIImage(cvPixelBuffer:))`, rotated to match the interface orientation and mirrored for the front camera. The stream buffers only the newest frame.
- `PhoneLimits` comes from the active format (`minISO`, `maxISO`, `minExposureDuration`, `maxExposureDuration`), `lensAperture`, `minExposureTargetBias`, `maxExposureTargetBias`, `isLockingFocusWithCustomLensPositionSupported`, `isFocusPointOfInterestSupported`.
- A 4 Hz timer feeds `model.meter(seconds:iso:)` from `exposureDuration` and `iso`, reads `lensPosition`, and republishes `cameraState` when it changed. Battery from `UIDevice` (monitoring enabled) as `BatteryInfo(status: "Active", additionalStatus: "", levelNumer: percent, levelDenom: 100)`.
- Setters apply to the device under `lockForConfiguration` and then update the model:
  - Manual: `setExposureModeCustom(duration:iso:)` with the model's shutter and ISO, each clamped to the format's range. Auto: `.continuousAutoExposure`.
  - Compensation: `setExposureTargetBias(PhoneExposure.bias(forIndex:))`.
  - White balance: `"Auto WB"` → `.continuousAutoWhiteBalance`; Kelvin → `deviceWhiteBalanceGains(for:)` with tint 0, each gain clamped to `1…maxWhiteBalanceGain`, `setWhiteBalanceModeLocked(with:)`.
  - Focus: `"AF-C"` → `.continuousAutoFocus`; `"MF"` → `setFocusModeLocked(lensPosition:)`. `autofocus()` runs one `.autoFocus` pass. `touchAF(x:y:)` sets focus and exposure points of interest to `(x/100, y/100)` converted for the device's sensor orientation; `cancelTouchAF()` re-centres both.
- `takePicture()`: `AVCapturePhotoSettings` with JPEG codec, `photoQualityPrioritization = .quality` (lowered to the output's maximum if that is less), flash off. The file is written to `FileManager.default.temporaryDirectory/CinemaHUD-phone/CHUD_<yyyyMMdd_HHmmss>_<n>.jpg`; emit `.image(kind: .jpeg)` then `.finished`; on error emit `.failed(shotIndex:message:)` with the error's description. The folder is emptied in `connect()`.
- `settings()` returns one setting: id `phone.camera`, name `Camera`, group `Camera`, candidates `["Back", "Front"]`, settable. Changing it swaps the input, rebuilds limits and the model (keeping exposure mode), and republishes state.
- Zoom (`zoom(_:_:)`): `maxZoom` is `min(device.maxAvailableVideoZoomFactor, 10)` in the units the user sees (the virtual device's factor divided by its wide-lens switch-over factor, so the main lens is 1×). `.start` ramps `videoZoomFactor` toward the end of the range with `ramp(toVideoZoomFactor:withRate: 2)`, `.stop` calls `cancelVideoZoomRamp()`, `.oneShot` multiplies or divides by 1.25. The 4 Hz timer copies the device's factor into `model.setZoom`.
- `setFNumber`, `startMovie`, `stopMovie`, `setShootMode("movie")` throw `UnsupportedOperation`.
- `disconnect()` stops the session and the timer and finishes the streams.

- [ ] **Step 1: Implement the backend and `connectPhone`.**
- [ ] **Step 2: Verify the package still builds and tests pass on macOS** — `swift build` then `swift test --filter "Phone"`; Expected: build complete; all Phone tests pass.
- [ ] **Step 3: Verify it compiles for iOS** — `cd iOS && xcodegen generate && xcodebuild -scheme CinemaHUDMobile -destination 'generic/platform=iOS Simulator' -configuration Debug build -quiet`; Expected: exit status 0.

---

### Task 8: Loading screen, root routing, and hiding what the phone source lacks

**Files:**
- Create: `Sources/CinemaUI/Start/InstrumentStatus.swift`
- Rewrite: `iOS/CinemaHUDMobile/LaunchIntroView.swift` (keep the type name `LaunchIntroView` and its `onFinished` initialiser so the call site is unchanged)
- Modify: `iOS/CinemaHUDMobile/CinemaHUDMobileApp.swift` (`MobileRootView`)
- Modify: `Sources/CinemaUI/Mobile/MobileCameraView.swift` (mode switch near line 240; quality overlay near line 461)
- Modify: `Sources/CinemaUI/ReviewView.swift` (quality overlay near line 89 and the verdict near lines 205–207), `Sources/CinemaUI/Mobile/MobileChrome.swift` (quality dot near line 363)
- Modify: `iOS/project.yml`, `iOS/CinemaHUDMobile/Info.plist`, `Resources/Info.plist`, `Sources/CinemaUI/Mobile/LegalPages.swift`
- Test: `Tests/SonyCameraKitTests/InstrumentStatusTests.swift`

**Interfaces:**
- Consumes: `CameraAccess`, `StartView`, `SonyConnectScreen`, `CameraSession.connectPhone`, `qualityCheckAvailable`.
- Produces:
  - `public enum PhotosAccess: Sendable { case ready, notAsked, denied }`
  - `public struct InstrumentStatus: Sendable, Equatable { public struct Row: Equatable { let label: String; let value: String } ; init(camera: CameraAccess, photos: PhotosAccess, lastBridge: String, lastAddress: String); var rows: [Row] }`

Row text, exact:
- `CAMERA`: `READY` / `ASK ON FIRST USE` / `OFF IN SETTINGS`
- `PHOTOS`: `READY` / `ASK ON FIRST SAVE` / `OFF IN SETTINGS`
- `SONY LINK`: `LAST · <host>` when `lastBridge` is non-empty (host part of the URL, without `.local` and the port), else `LAST · <lastAddress>` when that is non-empty, else `STANDBY`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import CinemaUI

final class InstrumentStatusTests: XCTestCase {
    func testRowsReportRealState() {
        let s = InstrumentStatus(camera: .notAsked, photos: .ready, lastBridge: "http://shivs-mac.local:8899", lastAddress: "")
        XCTAssertEqual(s.rows.map(\.label), ["CAMERA", "PHOTOS", "SONY LINK"])
        XCTAssertEqual(s.rows.map(\.value), ["ASK ON FIRST USE", "READY", "LAST · shivs-mac"])
    }
    func testFallsBackToAddressThenStandby() {
        XCTAssertEqual(InstrumentStatus(camera: .denied, photos: .denied, lastBridge: "", lastAddress: "192.168.122.1:8080").rows.map(\.value),
                       ["OFF IN SETTINGS", "OFF IN SETTINGS", "LAST · 192.168.122.1:8080"])
        XCTAssertEqual(InstrumentStatus(camera: .ready, photos: .notAsked, lastBridge: "", lastAddress: "").rows[2].value, "STANDBY")
    }
}
```

- [ ] **Step 2: Run to verify it fails**, then implement `InstrumentStatus`, then run to verify it passes — `swift test --filter InstrumentStatusTests`.

- [ ] **Step 3: Rewrite `LaunchIntroView`**

Black field. `CINEMA HUD` 11 pt bold, tracking 4.6, at top-leading, 24 pt from the leading edge and 60 pt below the top safe area. The three rows sit at the bottom, 24 pt side margins, capped at 420 pt wide and leading-aligned on larger screens, 60 pt above the bottom safe area: each row 10 pt, tracking 1.4, tabular figures, label in `Theme.dim`, value in `Theme.text` weight semibold, a 1-pt `#222` hairline above. Below them, 20 pt lower, a 1-pt track in `#222` with a `Theme.rec` fill growing from the leading edge. Timing: rows appear at 0.10 s, 0.24 s, 0.38 s; the fill runs 0 → 1 linearly from 0 s to 0.55 s; the view fades out from 0.75 s to 1.05 s, then calls `onFinished`. Tap skips with a 0.2 s fade. Reduce Motion: everything shown at once, held 0.7 s, then `onFinished`. Statuses are read once on appear: `CameraAccess.current()`, `PHPhotoLibrary.authorizationStatus(for: .addOnly)`, and `UserDefaults` keys `lastBridge` and `lastAddress`. Accessibility label: `CinemaHUD is starting`.

- [ ] **Step 4: Route the root view**

`MobileRootView` shows, when not connected: `StartView`, or `SonyConnectScreen` after SONY CAMERA is chosen (back returns to `StartView`). `deviceName` is `"This iPad"` when `UIDevice.current.userInterfaceIdiom == .pad`, else `"This iPhone"`. `onDevice` calls `session.connectPhone(name:)`. When a phone connection fails, stay on `StartView` and show `session.phase`'s failure message in a `hudPanel` at the bottom. When the session returns to idle after a phone connection, show `StartView`; after a Sony connection, show `SonyConnectScreen`. `BridgeDiscovery` must not start before `SonyConnectScreen` appears (it starts in `ConnectView.task`, so do not create `ConnectView` earlier). The existing debug auto-connect variables keep working; add `CINEMAHUD_PHONE=demo` to go straight into the demo phone camera, and `CINEMAHUD_START=sony` to open on the Sony screen.

- [ ] **Step 5: Hide what the phone source lacks**

In `MobileCameraView`, do not show `ModeSwitch` when `session.transport == .phone`, and force `overlays.shootingMode` to `.photo` on connect. At the four quality call sites, show the quality UI only when `session.qualityCheckAvailable`.

- [ ] **Step 6: Permissions, version, legal text**

- `iOS/project.yml` info properties and `iOS/CinemaHUDMobile/Info.plist`: add `NSCameraUsageDescription` = `CinemaHUD uses the camera when you choose to shoot with this device.`; change `NSPhotoLibraryAddUsageDescription` to `CinemaHUD adds the photos you take to your library.`
- Version `2.6.0`, build `16` in `iOS/project.yml`, `iOS/CinemaHUDMobile/Info.plist`, `Resources/Info.plist`.
- `LegalPages.swift`: set `privacyDate` to `3 December 2026` and add to the "Photos and recordings" section: `When you choose to shoot with this device's own camera, the picture is processed on the device and saved to your Photos library. CinemaHUD does not upload it.`
- Run `cd iOS && xcodegen generate`.

- [ ] **Step 7: See it run**

Build and launch in an iPhone simulator and a 13-inch iPad simulator (open with `devices://device/open?id=<UDID>`; Xcode 27 has no Simulator app). Check and screenshot, in both orientations on each: loading rows and fade; start screen stacked vs side by side; ripple on tap; THIS IPHONE opens the demo camera with shutter, ISO, white balance and focus controls live and the iris readout disabled; taking a picture opens review with no quality badge; Disconnect returns to the start screen; SONY CAMERA opens the old panels with a working back control. Also launch with `CINEMAHUD_DUO=tent` and `CINEMAHUD_DUO=book`.

Expected: every item above behaves as written; no Local Network prompt until the Sony screen is opened.

- [ ] **Step 8: Full test run**

Run: `swift test` — Expected: all new tests pass; no test that passed before now fails.

---

### Task 9: TestFlight

**Files:** none changed.

- [ ] **Step 1: Archive**

From `iOS/`: `xcodebuild archive -scheme CinemaHUDMobile -configuration Release -destination generic/platform=iOS -archivePath build/CinemaHUDMobile.xcarchive DEVELOPMENT_TEAM=Z42YU5W6WY CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates -authenticationKeyPath ~/.appstoreconnect/private_keys/AuthKey_68LNQ66884.p8 -authenticationKeyID 68LNQ66884 -authenticationKeyIssuerID f466a631-0450-40b4-81ed-4bb5ec6cdafb` (in zsh, pass the three authentication flags as an array).

Expected: `** ARCHIVE SUCCEEDED **`.

- [ ] **Step 2: Upload**

`xcodebuild -exportArchive -archivePath build/CinemaHUDMobile.xcarchive -exportPath build/export -exportOptionsPlist <plist>` with the same authentication flags, where the plist has `method = app-store-connect`, `destination = upload`, `teamID = Z42YU5W6WY`.

Expected: `** EXPORT SUCCEEDED **` and an upload confirmation for App Store Connect app 6812431059.

- [ ] **Step 3: Confirm the build is processing**

Query App Store Connect for builds of app 6812431059 with version 16 (python3 needs `SSL_CERT_FILE=/etc/ssl/cert.pem`). Expected: build 16 listed as `PROCESSING` or `VALID`. It reaches the Internal group automatically once valid. Do not submit for App Review: the App Store name, description, screenshots and website privacy page still describe a Sony-only monitor.
