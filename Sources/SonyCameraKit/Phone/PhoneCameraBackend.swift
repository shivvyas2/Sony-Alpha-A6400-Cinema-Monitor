#if os(iOS)
import Foundation
import AVFoundation
import CoreImage
import UIKit

public struct PhoneCameraError: Error, LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
    static let noAccess = PhoneCameraError(message: "Camera access is off for CinemaHUD.")
    static let noCamera = PhoneCameraError(message: "This device has no camera.")
}

/// This device's own camera as a `CameraBackend`: shutter, ISO, white balance and focus are set by
/// hand through the same controls a Sony camera uses. The lens aperture is fixed, so iris is read-only.
public final class PhoneCameraBackend: NSObject, CameraBackend, PhonePhotoFiltering, PhoneMovieRecording, @unchecked Sendable {
    public let kind: CameraTransportKind = .phone
    private let name: String
    public var displayName: String { name }

    /// One physical lens. Single lenses, not the automatic multi-lens camera, so that manual
    /// exposure and focus always act on the lens the picture comes from.
    private struct Lens { let title: String; let device: AVCaptureDevice }
    static let settingID = PhoneBackendCore.lensSettingID

    private let queue = DispatchQueue(label: "cinemahud.phone.camera")
    private let frameQueue = DispatchQueue(label: "cinemahud.phone.frames", qos: .userInteractive)
    private let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var core = PhoneBackendCore(limits: .demo, saveBase: CaptureStore.defaultBase)
    private var lenses: [Lens] = []
    private var lens: Lens?
    private var input: AVCaptureDeviceInput?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    /// The live picture's rotation (follows the interface) and the photo's (follows gravity).
    private var angle: CGFloat = 90
    private var photoAngle: CGFloat = 90
    private var interface: UIInterfaceOrientation = .portrait
    private var observers: [NSObjectProtocol] = []
    private var timer: DispatchSourceTimer?
    private var photoDelegates: [Int64: PhotoDelegate] = [:]
    private let frames = Broadcaster<LiveImage>()
    private var battery: BatteryInfo?
    // Video. `movie`, `quality` and the audio pieces belong to the camera queue; the recorder to the frame queue.
    private var movie = false
    private var quality = PhoneMovieQuality(label: UserDefaults.standard.string(forKey: "phoneMovieQuality") ?? "") ?? .standard
    private let audioOutput = AVCaptureAudioDataOutput()
    private var audioInput: AVCaptureDeviceInput?
    private var writer: MovieWriter?
    private var recordStart: Date?

    public init(name: String) { self.name = name }

    private var photoFilter: (@Sendable (Data) -> Data?)?
    func setPhotoFilter(_ filter: (@Sendable (Data) -> Data?)?) { queue.async { self.photoFilter = filter; self.core.setPhotoFilter(filter) } }
    private var rawFinisher: (@Sendable (Data) -> Data?)?
    func setRawFinisher(_ finisher: (@Sendable (Data) -> Data?)?) { queue.async { self.rawFinisher = finisher; self.core.setRawFinisher(finisher) } }

    public static var hasCamera: Bool { AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) != nil }

    // MARK: Connection

    public func connect() async throws -> CameraState {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { throw PhoneCameraError.noAccess }
        await MainActor.run { UIDevice.current.isBatteryMonitoringEnabled = true }
        let level = await Self.batteryInfo()
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                do {
                    self.battery = level
                    try self.configure()
                    cont.resume(returning: self.core.state)
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    public func disconnect() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                self.timer?.cancel(); self.timer = nil
                self.observers.forEach(NotificationCenter.default.removeObserver); self.observers = []
                self.rotationObservation = nil; self.rotation = nil
                self.finishRecording()
                if self.session.isRunning { self.session.stopRunning() }
                cont.resume()
            }
        }
    }

    private func configure() throws {
        let back = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
                                                    mediaType: .video, position: .back).devices
        func title(_ d: AVCaptureDevice) -> String {
            switch d.deviceType {
            case .builtInUltraWideCamera: return "Ultra Wide"
            case .builtInTelephotoCamera: return "Telephoto"
            default: return "Main"
            }
        }
        let factors = Self.lensFactors()
        let all = back.map { d in Lens(title: title(d) + " · " + PhoneExposure.zoomLabel(factors[d.uniqueID] ?? (d.deviceType == .builtInUltraWideCamera ? 0.5 : d.deviceType == .builtInTelephotoCamera ? 2 : 1)), device: d) }
        var found = all.filter { $0.device.deviceType == .builtInWideAngleCamera } + all.filter { $0.device.deviceType != .builtInWideAngleCamera }
        if let front = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) { found.append(Lens(title: "Front", device: front)) }
        guard let first = found.first else { throw PhoneCameraError.noCamera }
        lenses = found

        session.beginConfiguration()
        session.sessionPreset = .photo
        session.automaticallyConfiguresCaptureDeviceForWideColor = false      // the monitor's looks and scopes work in sRGB
        if session.outputs.isEmpty {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: frameQueue)
            if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
            if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            photoOutput.maxPhotoQualityPrioritization = .quality
        }
        session.commitConfiguration()
        if session.isMultitaskingCameraAccessSupported { session.isMultitaskingCameraAccessEnabled = true }   // iPad Split View
        try use(first, keeping: nil)
        session.startRunning()
        guard session.isRunning else { throw PhoneCameraError(message: "The camera could not start. Another app may be using it.") }
        watchSession()
        startTimer()
    }

    /// Each back lens's reach against the main one (0.5, 1, 3 …), read from how the system's own
    /// multi-lens camera switches between them.
    private static func lensFactors() -> [String: Double] {
        let virtual = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera],
                                                       mediaType: .video, position: .back).devices.first
        guard let virtual else { return [:] }
        let parts = virtual.constituentDevices
        let steps = [1.0] + virtual.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)
        guard parts.count == steps.count, let main = parts.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera }) else { return [:] }
        var out: [String: Double] = [:]
        for (i, d) in parts.enumerated() { out[d.uniqueID] = steps[i] / steps[main] }
        return out
    }

    /// A camera that stops under us (media services reset, another app taking it) is started again,
    /// and the reason is said instead of leaving a frozen picture.
    private func watchSession() {
        let nc = NotificationCenter.default
        observers.forEach(nc.removeObserver)
        observers = [
            nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
                self?.queue.async { guard let self, self.timer != nil, !self.session.isRunning else { return }; self.session.startRunning() }
            },
            nc.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] _ in
                self?.queue.async { self?.finishRecording() }      // a call or another app took the camera: keep what was shot
                self?.core.captures.send(.failed(shotIndex: -1, message: "The camera is in use elsewhere. It resumes when it is free."))
            },
            nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
                self?.queue.async { guard let self, self.timer != nil, !self.session.isRunning else { return }; self.session.startRunning() }
            },
        ]
    }

    /// Puts a lens behind the session and rebuilds what the controls offer for it.
    private func use(_ new: Lens, keeping old: PhoneCameraModel?) throws {
        let newInput = try AVCaptureDeviceInput(device: new.device)
        session.beginConfiguration()
        if let input { session.removeInput(input) }
        if movie { session.sessionPreset = Self.preset(quality, on: new.device) }
        guard session.canAddInput(newInput) else {
            if let input { session.addInput(input) }
            session.commitConfiguration()
            throw PhoneCameraError(message: "The \(new.title) camera could not be opened.")
        }
        session.addInput(newInput)
        session.commitConfiguration()
        input = newInput; lens = new

        let d = new.device
        applyFrameRate()
        let limits = self.limits(of: d)
        if old == nil { core = PhoneBackendCore(limits: limits, saveBase: CaptureStore.defaultBase); core.reset(); core.setPhotoFilter(photoFilter); core.setRawFinisher(rawFinisher) }
        let offered = Self.qualities(on: d)
        let raw = configurePhoto(for: d)
        core.update(battery: .some(battery)) { m in
            m.adopt(limits: limits)
            m.rawAvailable = raw
            m.touchPoint = nil
            m.setZoom(1)
            m.offer(movieQualities: offered)
        }
        if old == nil { core.update { $0.setMovieQuality(self.quality.label) } }
        quality = PhoneMovieQuality(label: core.model.movieQuality) ?? quality
        // The device remembers what an earlier session or lens left on it; make it match the controls.
        let m = core.model
        withDevice { d in d.cancelVideoZoomRamp(); d.videoZoomFactor = 1 }
        applyExposure(m)
        applyBias(m); applyWhiteBalance(m); applyFocus(m)

        rotationObservation = nil
        let coordinator = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: nil)
        rotation = coordinator
        photoAngle = coordinator.videoRotationAngleForHorizonLevelCapture
        applyAngles()
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] c, _ in
            let a = c.videoRotationAngleForHorizonLevelCapture
            self?.queue.async { self?.photoAngle = a; self?.applyAngles() }
        }
        syncInterface()
    }

    /// What the lens can do in the format it is in now. While filming, an exposure cannot outlast a frame.
    private func limits(of d: AVCaptureDevice) -> PhoneLimits {
        let f = d.activeFormat
        var longest = f.maxExposureDuration.seconds
        if movie { longest = min(longest, 1.0 / Double(quality.fps)) }
        return PhoneLimits(minISO: f.minISO, maxISO: f.maxISO,
                           minShutter: f.minExposureDuration.seconds, maxShutter: longest,
                           aperture: d.lensAperture, minBias: d.minExposureTargetBias, maxBias: d.maxExposureTargetBias,
                           focalLengthMM: nil,
                           supportsManualFocus: d.isLockingFocusWithCustomLensPositionSupported,
                           supportsTouchFocus: d.isFocusPointOfInterestSupported,
                           maxZoom: Double(min(d.maxAvailableVideoZoomFactor, 5)))
    }

    // MARK: Video set-up

    private static func preset(_ q: PhoneMovieQuality, on d: AVCaptureDevice) -> AVCaptureSession.Preset {
        if q.lines >= 2160, d.supportsSessionPreset(.hd4K3840x2160) { return .hd4K3840x2160 }
        return d.supportsSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
    }

    /// 4K is offered only on a lens that has it.
    private static func qualities(on d: AVCaptureDevice) -> [PhoneMovieQuality] {
        PhoneMovieQuality.all.filter { $0.lines < 2160 || d.supportsSessionPreset(.hd4K3840x2160) }
    }

    /// Holds the frame rate while filming; a photo leaves it to the camera.
    private func applyFrameRate() {
        let movie = movie, fps = Double(quality.fps)
        withDevice { d in
            guard movie else { d.activeVideoMinFrameDuration = .invalid; d.activeVideoMaxFrameDuration = .invalid; return }
            guard d.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= fps && fps <= $0.maxFrameRate }) else { return }
            let frame = CMTime(value: 1, timescale: CMTimeScale(fps))
            d.activeVideoMinFrameDuration = frame; d.activeVideoMaxFrameDuration = frame
        }
    }

    /// Asks for the largest photo the lens gives (48 MP on the main lens of recent Pro phones) and turns
    /// ProRAW on where there is one. Both depend on the session's format, so this runs after every change to it.
    @discardableResult private func configurePhoto(for d: AVCaptureDevice) -> Bool {
        let sizes = d.activeFormat.supportedMaxPhotoDimensions
        if let largest = sizes.max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) { photoOutput.maxPhotoDimensions = largest }
        photoOutput.isAppleProRAWEnabled = photoOutput.isAppleProRAWSupported
        return photoOutput.isAppleProRAWEnabled && photoOutput.availableRawPhotoPixelFormatTypes.contains(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat)
    }

    /// Moves the session between the photo set-up and the filming one. On the camera queue.
    private func configure(movie on: Bool, microphone: Bool) {
        guard let d = lens?.device else { return }
        movie = on
        session.beginConfiguration()
        let preset: AVCaptureSession.Preset = on ? Self.preset(quality, on: d) : .photo
        if session.canSetSessionPreset(preset) { session.sessionPreset = preset }
        if on, microphone {
            if audioInput == nil, let mic = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
                session.addInput(input); audioInput = input
            }
            if !session.outputs.contains(audioOutput), session.canAddOutput(audioOutput) {
                audioOutput.setSampleBufferDelegate(self, queue: frameQueue)
                session.addOutput(audioOutput)
            }
        } else {
            // Out of video the microphone is let go, so its indicator goes out.
            if session.outputs.contains(audioOutput) { session.removeOutput(audioOutput) }
            if let audioInput { session.removeInput(audioInput); self.audioInput = nil }
        }
        session.commitConfiguration()
        applyFrameRate()
        applyAngles()
        // A different format has different limits, and forgets the zoom and the photo size.
        let raw = configurePhoto(for: d)
        let limits = self.limits(of: d)
        let zoom = Double(d.videoZoomFactor)
        let m = core.update { m in m.adopt(limits: limits); m.setZoom(zoom); m.rawAvailable = raw }
        applyExposure(m); applyBias(m); applyWhiteBalance(m); applyFocus(m)
    }

    private static func microphoneAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    /// The live picture must sit upright in the interface as it is now (which, with rotation lock on,
    /// is not how the device is held), so its angle comes from the interface, not from gravity.
    private func syncInterface() {
        Task { @MainActor [weak self] in
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
                ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            guard let o = scene?.interfaceOrientation, o != .unknown else { return }
            self?.queue.async {
                guard let self, self.interface != o else { return }
                self.interface = o; self.applyAngles()
            }
        }
    }

    private static func angle(for o: UIInterfaceOrientation, front: Bool) -> CGFloat {
        switch o {
        case .landscapeRight: return front ? 180 : 0
        case .landscapeLeft: return front ? 0 : 180
        case .portraitUpsideDown: return 270
        default: return 90
        }
    }

    /// Turns the pictures the right way up for how the device is held, and mirrors the front camera.
    private func applyAngles() {
        // A clip keeps the shape it started with; turning the device mid-take must not turn its frames.
        if core.model.recording { return }
        let front = lens?.device.position == .front
        angle = Self.angle(for: interface, front: front)
        for (output, a) in [(videoOutput as AVCaptureOutput, angle), (photoOutput as AVCaptureOutput, photoAngle)] {
            guard let c = output.connection(with: .video) else { continue }
            if c.isVideoRotationAngleSupported(a) { c.videoRotationAngle = a }
            if c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = front
            }
        }
    }

    private func startTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        var tick = 0
        t.setEventHandler { [weak self] in
            guard let self, let d = self.lens?.device else { return }
            tick += 1
            self.syncInterface()
            let seconds = d.exposureDuration.seconds, iso = d.iso, lensPosition = d.lensPosition
            let zoom = Double(d.videoZoomFactor), ramping = d.isRampingVideoZoom
            let filmed = self.recordStart.map { Int(Date().timeIntervalSince($0)) }
            self.core.update { m in
                if m.recording, let filmed { m.recordingSeconds = filmed }
                if seconds.isFinite, seconds > 0 { m.meter(seconds: seconds, iso: iso) }
                m.observe(lensPosition: lensPosition)
                if ramping { m.setZoom(zoom) }
            }
            if tick % 120 == 0 {      // battery, every half minute
                Task { let b = await Self.batteryInfo(); self.queue.async { self.battery = b; self.core.update(battery: .some(b)) } }
            }
        }
        t.resume()
        timer = t
    }

    @MainActor private static func batteryInfo() -> BatteryInfo? {
        let level = UIDevice.current.batteryLevel
        guard level >= 0 else { return nil }
        let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        return BatteryInfo(status: "Active", additionalStatus: charging ? "charging" : "", levelNumer: Int((level * 100).rounded()), levelDenom: 100)
    }

    // MARK: Streams

    public func stateUpdates() -> AsyncThrowingStream<CameraState, Error> { core.stateStream() }
    public func liveviewFrames() -> AsyncThrowingStream<Data, Error> { AsyncThrowingStream { $0.finish() } }
    public func captureEvents() -> AsyncStream<CaptureEvent> { core.captures.stream() }

    public func liveviewImages() -> AsyncThrowingStream<LiveImage, Error>? {
        let source = frames.stream(buffering: .bufferingNewest(1))
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { cont in
            let t = Task { for await f in source { cont.yield(f) }; cont.finish() }
            cont.onTermination = { _ in t.cancel() }
        }
    }

    // MARK: Device changes

    /// Runs on the camera queue with the device locked.
    private func withDevice(_ body: (AVCaptureDevice) -> Void) {
        guard let d = lens?.device, (try? d.lockForConfiguration()) != nil else { return }
        body(d)
        d.unlockForConfiguration()
    }

    private func run(_ work: @escaping () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { do { try work(); cont.resume() } catch { cont.resume(throwing: error) } }
        }
    }

    private func applyExposure(_ m: PhoneCameraModel) {
        withDevice { d in
            if m.exposureMode == PhoneCameraModel.manual, d.isExposureModeSupported(.custom) {
                let f = d.activeFormat
                let wanted = CMTime(seconds: PhoneExposure.seconds(m.shutter) ?? 1.0 / 60, preferredTimescale: 1_000_000)
                let duration = CMTimeMinimum(CMTimeMaximum(wanted, f.minExposureDuration), f.maxExposureDuration)   // outside the range raises
                let iso = min(max(Float(m.iso) ?? 100, f.minISO), f.maxISO)
                d.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
            } else if d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposureMode = .continuousAutoExposure
            }
        }
    }

    private func applyBias(_ m: PhoneCameraModel) {
        withDevice { d in
            let bias = min(max(PhoneExposure.bias(forIndex: m.biasIndex), d.minExposureTargetBias), d.maxExposureTargetBias)
            d.setExposureTargetBias(bias, completionHandler: nil)
        }
    }

    private func applyWhiteBalance(_ m: PhoneCameraModel) {
        withDevice { d in
            if m.whiteBalanceMode == PhoneCameraModel.kelvinWB, d.isWhiteBalanceModeSupported(.locked), d.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                var g = d.deviceWhiteBalanceGains(for: .init(temperature: Float(m.kelvin), tint: 0))
                let top = d.maxWhiteBalanceGain
                g.redGain = min(max(1, g.redGain), top); g.greenGain = min(max(1, g.greenGain), top); g.blueGain = min(max(1, g.blueGain), top)
                d.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
            } else if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                d.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        }
    }

    private func applyFocus(_ m: PhoneCameraModel) {
        withDevice { d in
            if m.focusMode == PhoneCameraModel.manualFocus, d.isLockingFocusWithCustomLensPositionSupported {
                d.setFocusModeLocked(lensPosition: m.lensPosition, completionHandler: nil)
            } else if d.isFocusModeSupported(.continuousAutoFocus) {
                d.focusMode = .continuousAutoFocus
            }
        }
    }

    // MARK: Controls

    public func setShutterSpeed(_ v: String) async throws { try await run { self.applyExposure(self.core.update { $0.setShutter(v) }) } }
    public func setISO(_ v: String) async throws { try await run { self.applyExposure(self.core.update { $0.setISO(v) }) } }
    public func setExposureMode(_ v: String) async throws { try await run { self.applyExposure(self.core.update { $0.setExposureMode(v) }) } }
    public func setFNumber(_ v: String) async throws { throw UnsupportedOperation("Iris (this lens has a fixed aperture)") }
    public func setExposureCompensation(index: Int) async throws { try await run { self.applyBias(self.core.update { $0.setBias(index: index) }) } }
    public func setWhiteBalance(mode: String, colorTemp: Int?) async throws {
        try await run { self.applyWhiteBalance(self.core.update { $0.setWhiteBalance(mode: mode, kelvin: colorTemp) }) }
    }
    public func setFocusMode(_ v: String) async throws { try await run { self.applyFocus(self.core.update { $0.setFocusMode(v) }) } }
    public func focusDrive(steps: Int) async throws { try await run { self.applyFocus(self.core.update { $0.focusDrive(steps: steps) }) } }
    // MARK: Video

    func movieClips() -> AsyncStream<MovieClip> { core.clips.stream(buffering: .unbounded) }

    public func setShootMode(_ v: String) async throws {
        guard v == "still" || v == "movie" else { throw UnsupportedOperation("Mode \(v)") }
        // Asked the first time video is chosen. Without it, clips are silent.
        let microphone = v == "movie" ? await Self.microphoneAllowed() : false
        try await run {
            guard !self.core.model.recording else { throw PhoneRecordingError.stopFirst }
            self.configure(movie: v == "movie", microphone: microphone)
            self.core.update { $0.setShootMode(v) }
        }
    }

    public func setMovieQuality(_ v: String) async throws {
        try await run {
            guard !self.core.model.recording else { throw PhoneRecordingError.stopFirst }
            guard let q = PhoneMovieQuality(label: v), self.core.model.movieQualityCandidates.contains(v) else { throw UnsupportedOperation(v) }
            self.quality = q
            UserDefaults.standard.set(v, forKey: "phoneMovieQuality")
            self.core.update { $0.setMovieQuality(v) }
            if self.movie { self.configure(movie: true, microphone: self.audioInput != nil) }
        }
    }

    public func startMovie() async throws {
        try await run {
            guard self.movie else { throw PhoneRecordingError.notInVideo }
            guard !self.core.model.recording else { return }
            guard self.videoOutput.connection(with: .video) != nil, self.session.isRunning else { throw PhoneCameraError(message: "The camera is not ready.") }
            let compression = self.videoOutput.recommendedVideoSettings(forVideoCodecType: .hevc, assetWriterOutputFileType: .mov)?[AVVideoCompressionPropertiesKey] as? [String: Any]
            let sound = self.audioInput == nil ? nil : self.audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov)
            let w = try MovieWriter(url: try self.core.newClipURL(), compression: compression, audioSettings: sound)
            self.frameQueue.sync { self.writer = w }
            self.recordStart = Date()
            self.core.update { $0.recording = true; $0.recordingSeconds = 0 }
        }
    }

    public func stopMovie() async throws { try await run { self.finishRecording() } }

    /// Closes the clip, if one is running, and hands it over. On the camera queue.
    private func finishRecording() {
        guard core.model.recording else { return }
        recordStart = nil
        core.update { $0.recording = false; $0.recordingSeconds = 0 }
        frameQueue.async {
            guard let w = self.writer else { return }
            self.writer = nil
            w.finish { [core = self.core] result in core.deliver(clip: result) }
        }
        applyAngles()
    }

    public func autofocus() async throws {
        try await run {
            guard self.core.model.focusMode != PhoneCameraModel.manualFocus else { return }
            self.withDevice { d in if d.isFocusModeSupported(.autoFocus) { d.focusMode = .autoFocus } }
        }
    }

    /// x, y: percentages of the picture as shown. The device wants its sensor's own coordinates.
    public func touchAF(x: Double, y: Double) async throws {
        try await run {
            let m = self.core.update { $0.touchPoint = (x, y) }
            var px = x / 100, py = y / 100
            if self.lens?.device.position == .front { px = 1 - px }
            let p: CGPoint
            switch Int(self.angle.rounded()) % 360 {
            case 90: p = CGPoint(x: py, y: 1 - px)
            case 180: p = CGPoint(x: 1 - px, y: 1 - py)
            case 270: p = CGPoint(x: 1 - py, y: px)
            default: p = CGPoint(x: px, y: py)
            }
            self.withDevice { d in
                if d.isFocusPointOfInterestSupported, m.focusMode != PhoneCameraModel.manualFocus {
                    d.focusPointOfInterest = p
                    if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                }
                if d.isExposurePointOfInterestSupported, m.exposureMode == PhoneCameraModel.auto {
                    d.exposurePointOfInterest = p
                    if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                }
            }
        }
    }

    public func cancelTouchAF() async throws {
        try await run {
            let m = self.core.update { $0.touchPoint = nil }
            let centre = CGPoint(x: 0.5, y: 0.5)
            self.withDevice { d in
                if d.isFocusPointOfInterestSupported, m.focusMode != PhoneCameraModel.manualFocus {
                    d.focusPointOfInterest = centre
                    if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                }
                if d.isExposurePointOfInterestSupported, m.exposureMode == PhoneCameraModel.auto {
                    d.exposurePointOfInterest = centre
                    if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                }
            }
        }
    }

    public func zoom(_ direction: ZoomDirection, _ movement: ZoomMovement) async throws {
        try await run {
            let top = CGFloat(self.core.model.limits.maxZoom)
            guard top > 1 else { throw UnsupportedOperation("Zoom") }
            self.withDevice { d in
                switch movement {
                case .start: d.ramp(toVideoZoomFactor: direction == .in ? top : 1, withRate: 2)
                case .stop: d.cancelVideoZoomRamp()
                case .oneShot:
                    let next = direction == .in ? d.videoZoomFactor * 1.25 : d.videoZoomFactor / 1.25
                    d.videoZoomFactor = min(max(1, next), top)
                }
            }
            let z = Double(self.lens?.device.videoZoomFactor ?? 1)
            self.core.update { $0.setZoom(z) }
        }
    }

    public func setZoom(factor: Double) async throws {
        try await run {
            let top = CGFloat(self.core.model.limits.maxZoom)
            let z = min(max(1, CGFloat(factor)), max(1, top))
            self.withDevice { d in d.cancelVideoZoomRamp(); d.videoZoomFactor = z }
            self.core.update { $0.setZoom(Double(z)) }
        }
    }

    // MARK: Lens choice

    public func settings() async -> [CameraSetting] {
        await withCheckedContinuation { cont in
            queue.async {
                cont.resume(returning: [CameraSetting(id: Self.settingID, name: "Lens", group: "Camera", current: self.lens?.title ?? "",
                                                      candidates: self.lenses.map(\.title), settable: self.lenses.count > 1),
                                        self.core.exposureSetting])
            }
        }
    }

    public func setSetting(id: String, value: String) async throws {
        if id == PhoneBackendCore.exposureSettingID { try await setExposureMode(value); return }
        guard id == Self.settingID else { throw UnsupportedOperation("Setting \(id)") }
        try await run {
            guard !self.core.model.recording else { throw PhoneRecordingError.stopFirst }
            guard let next = self.lenses.first(where: { $0.title == value }), next.title != self.lens?.title else { return }
            try self.use(next, keeping: self.core.model)
        }
    }

    // MARK: Photo

    public func takePicture() async throws {
        try await run {
            guard self.photoOutput.connection(with: .video) != nil else { throw PhoneCameraError(message: "The camera is not ready.") }
            self.photoAngle = self.rotation?.videoRotationAngleForHorizonLevelCapture ?? self.photoAngle
            self.applyAngles()
            let proRAW = PhoneRAW.isOn && self.photoOutput.isAppleProRAWEnabled
                ? self.photoOutput.availableRawPhotoPixelFormatTypes.first(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat) : nil
            let jpeg: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.jpeg]
            let settings = proRAW.map { AVCapturePhotoSettings(rawPixelFormatType: $0, processedFormat: jpeg) } ?? AVCapturePhotoSettings(format: jpeg)
            settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
            settings.photoQualityPrioritization = self.photoOutput.maxPhotoQualityPrioritization
            settings.flashMode = .off
            let id = settings.uniqueID
            self.core.update { $0.capturing = true }
            let delegate = PhotoDelegate { [weak self] result in
                guard let self else { return }
                self.queue.async {
                    self.photoDelegates[id] = nil
                    switch result {
                    case .success(let files):
                        self.core.update { $0.capturing = false; $0.shots += 1 }     // ready for the next shot while this one is finished
                        if let raw = files.raw { self.core.deliver(jpeg: files.picture, raw: raw, index: self.core.nextShotIndex()) }
                        else { self.core.deliver(jpeg: files.picture, index: self.core.nextShotIndex()) }
                    case .failure(let error):
                        self.core.captures.send(.failed(shotIndex: -1, message: error.localizedDescription))
                        self.core.update { $0.capturing = false }
                    }
                }
            }
            self.photoDelegates[id] = delegate
            self.photoOutput.capturePhoto(with: settings, delegate: delegate)
        }
    }

    private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate {
        typealias Files = (picture: Data, raw: Data?)
        private let done: (Result<Files, Error>) -> Void
        private var finished = false
        private var picture: Data?, raw: Data?
        init(done: @escaping (Result<Files, Error>) -> Void) { self.done = done }

        private func finish(_ r: Result<Files, Error>) {
            if finished { return }
            finished = true; done(r)
        }

        /// Called once for the picture and, with RAW on, once more for the RAW; the shot is whole when the capture ends.
        func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            if let error { finish(.failure(error)); return }
            if photo.isRawPhoto { raw = photo.fileDataRepresentation() } else { picture = photo.fileDataRepresentation() }
        }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
            if let error { finish(.failure(error)); return }
            if let picture { finish(.success((picture, raw))) }
            else { finish(.failure(PhoneCameraError(message: "The camera returned no picture."))) }
        }
    }
}

extension PhoneCameraBackend: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    /// Pictures and sound arrive on the same queue, which is also the recorder's.
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioOutput { writer?.append(audio: sampleBuffer); return }
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        writer?.append(video: buffer, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        // No colour management, like the camera feeds: the monitor's looks and scopes read the values as they are.
        frames.send(LiveImage(CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])))
    }
}
#endif
