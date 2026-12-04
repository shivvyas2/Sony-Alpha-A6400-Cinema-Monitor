import Foundation
import CoreImage
import CoreGraphics

/// A stand-in for the device's camera where there is none (Simulator, tests): a moving colour field
/// for a picture, and every control answering as the real camera would.
public final class DemoPhoneBackend: CameraBackend, PhonePhotoFiltering, @unchecked Sendable {
    public let kind: CameraTransportKind = .phone
    private let name: String
    private let core: PhoneBackendCore
    private let started = Date()
    private let context = CIContext(options: [.useSoftwareRenderer: false])
    public static let frameSize = CGSize(width: 1440, height: 1080)

    public var displayName: String { name }

    public init(name: String = "This iPhone", limits: PhoneLimits = .demo) {
        self.name = name
        core = PhoneBackendCore(limits: limits, saveBase: PhoneBackendCore.demoFolder)
    }

    public func connect() async throws -> CameraState {
        core.reset()
        return core.state
    }

    public func disconnect() async {}
    func setPhotoFilter(_ filter: (@Sendable (Data) -> Data?)?) { core.setPhotoFilter(filter) }

    public func stateUpdates() -> AsyncThrowingStream<CameraState, Error> { core.stateStream() }
    public func liveviewFrames() -> AsyncThrowingStream<Data, Error> { AsyncThrowingStream { $0.finish() } }
    public func captureEvents() -> AsyncStream<CaptureEvent> { core.captures.stream() }

    public func liveviewImages() -> AsyncThrowingStream<LiveImage, Error>? {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { cont in
            let t = Task { [weak self] in
                while !Task.isCancelled, let self {
                    cont.yield(LiveImage(self.picture(at: Date().timeIntervalSince(self.started))))
                    try? await Task.sleep(for: .milliseconds(33))
                }
                cont.finish()
            }
            cont.onTermination = { _ in t.cancel() }
        }
    }

    /// Two gradients sliding over each other, so there is something to frame and focus on.
    private func picture(at t: Double) -> CIImage {
        let w = Self.frameSize.width, h = Self.frameSize.height
        let rect = CGRect(origin: .zero, size: Self.frameSize)
        let a = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: w * (0.5 + 0.4 * cos(t * 0.3)), y: 0), "inputPoint1": CIVector(x: w * (0.5 - 0.4 * cos(t * 0.3)), y: h),
            "inputColor0": CIColor(red: 1.0, green: 0.48, blue: 0.16), "inputColor1": CIColor(red: 0.16, green: 0.40, blue: 0.86),
        ])?.outputImage ?? CIImage(color: .gray)
        let b = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: w * (0.5 + 0.25 * sin(t * 0.5)), y: h * (0.5 + 0.2 * cos(t * 0.4))),
            "inputRadius0": 40, "inputRadius1": h * 0.45,
            "inputColor0": CIColor(red: 1, green: 0.95, blue: 0.85, alpha: 0.9), "inputColor1": CIColor(red: 1, green: 0.95, blue: 0.85, alpha: 0),
        ])?.outputImage ?? CIImage.empty()
        return b.composited(over: a).cropped(to: rect)
    }

    private func refuse(_ what: String) -> UnsupportedOperation { UnsupportedOperation(what) }

    public func setShutterSpeed(_ v: String) async throws { core.update { $0.setShutter(v) } }
    public func setFNumber(_ v: String) async throws { throw refuse("Iris") }
    public func setISO(_ v: String) async throws { core.update { $0.setISO(v) } }
    public func setWhiteBalance(mode: String, colorTemp: Int?) async throws { core.update { $0.setWhiteBalance(mode: mode, kelvin: colorTemp) } }
    public func setExposureCompensation(index: Int) async throws { core.update { $0.setBias(index: index) } }
    public func setFocusMode(_ v: String) async throws { core.update { $0.setFocusMode(v) } }
    public func setExposureMode(_ v: String) async throws { core.update { $0.setExposureMode(v) } }
    public func setShootMode(_ v: String) async throws { if v != "still" { throw refuse("Video") } }
    public func autofocus() async throws {}
    public func startMovie() async throws { throw refuse("Video") }
    public func stopMovie() async throws { throw refuse("Video") }
    public func touchAF(x: Double, y: Double) async throws { core.update { $0.touchPoint = (x, y) } }
    public func cancelTouchAF() async throws { core.update { $0.touchPoint = nil } }
    public func focusDrive(steps: Int) async throws { core.update { $0.focusDrive(steps: steps) } }

    static let lenses = ["Main · 1×", "Ultra Wide · 0.5×", "Telephoto · 3×", "Front"]
    private let lensLock = NSLock()
    private var lens = DemoPhoneBackend.lenses[0]

    public func settings() async -> [CameraSetting] {
        [CameraSetting(id: PhoneBackendCore.lensSettingID, name: "Lens", group: "Camera", current: lensLock.withLock { lens },
                       candidates: Self.lenses, settable: true), core.exposureSetting]
    }
    public func setSetting(id: String, value: String) async throws {
        if id == PhoneBackendCore.lensSettingID, Self.lenses.contains(value) {
            lensLock.withLock { lens = value }
            core.update { $0.setZoom(1) }
            return
        }
        guard id == PhoneBackendCore.exposureSettingID else { throw UnsupportedOperation("Setting \(id)") }
        core.update { $0.setExposureMode(value) }
    }

    public func setZoom(factor: Double) async throws { core.update { $0.setZoom(factor) } }

    public func zoom(_ direction: ZoomDirection, _ movement: ZoomMovement) async throws {
        guard movement != .stop else { return }
        core.update { $0.setZoom(direction == .in ? $0.zoom * 1.25 : $0.zoom / 1.25) }
    }

    public func takePicture() async throws {
        core.update { $0.capturing = true }
        defer { core.update { $0.capturing = false; $0.shots += 1 } }
        let image = picture(at: Date().timeIntervalSince(started))
        guard let data = context.jpegRepresentation(of: image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else {
            core.captures.send(.failed(shotIndex: -1, message: "Could not make the photo."))
            return
        }
        core.deliver(jpeg: data, index: core.nextShotIndex())
    }
}
