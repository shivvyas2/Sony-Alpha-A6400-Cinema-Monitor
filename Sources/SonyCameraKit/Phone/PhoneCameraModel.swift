import Foundation

/// What one camera on this device can do, read from its active format.
public struct PhoneLimits: Sendable, Equatable {
    public var minISO: Float
    public var maxISO: Float
    /// Shortest and longest exposure, in seconds.
    public var minShutter: Double
    public var maxShutter: Double
    /// The lens's fixed aperture.
    public var aperture: Float
    public var minBias: Float
    public var maxBias: Float
    public var focalLengthMM: Double?
    public var supportsManualFocus: Bool
    public var supportsTouchFocus: Bool
    /// 1 = no zoom.
    public var maxZoom: Double

    public init(minISO: Float, maxISO: Float, minShutter: Double, maxShutter: Double, aperture: Float, minBias: Float, maxBias: Float,
                focalLengthMM: Double?, supportsManualFocus: Bool, supportsTouchFocus: Bool, maxZoom: Double) {
        self.minISO = minISO; self.maxISO = maxISO; self.minShutter = minShutter; self.maxShutter = maxShutter
        self.aperture = aperture; self.minBias = minBias; self.maxBias = maxBias; self.focalLengthMM = focalLengthMM
        self.supportsManualFocus = supportsManualFocus; self.supportsTouchFocus = supportsTouchFocus; self.maxZoom = maxZoom
    }

    public static let demo = PhoneLimits(minISO: 32, maxISO: 6400, minShutter: 1.0 / 8000, maxShutter: 1, aperture: 1.78, minBias: -8, maxBias: 8,
                                         focalLengthMM: 24, supportsManualFocus: true, supportsTouchFocus: true, maxZoom: 10)
}

/// The controls of a phone camera as the HUD sees them. Pure: the real backend applies each change to
/// the capture device and mirrors it here; the demo backend uses this alone.
public struct PhoneCameraModel: Sendable, Equatable {
    public static let auto = "Auto", manual = "Manual"
    public static let autoWB = "Auto WB", kelvinWB = "Color Temperature"
    public static let continuousAF = "AF-C", manualFocus = "MF"

    public private(set) var limits: PhoneLimits
    public private(set) var exposureMode = PhoneCameraModel.auto
    public private(set) var shutter: String
    public private(set) var iso: String
    public private(set) var whiteBalanceMode = PhoneCameraModel.autoWB
    public private(set) var kelvin = 5600
    public private(set) var biasIndex = 0
    public private(set) var focusMode = PhoneCameraModel.continuousAF
    /// 0 = nearest, 1 = farthest.
    public private(set) var lensPosition: Float = 0.5
    public private(set) var zoom: Double = 1
    private var touchX: Double?
    private var touchY: Double?
    public var capturing = false
    public var shots = 0
    /// "still" or "movie", as the camera protocol names them.
    public private(set) var shootMode = "still"
    public private(set) var movieQuality = PhoneMovieQuality.standard.label
    /// What the lens in use can record, best first.
    public private(set) var movieQualityCandidates = PhoneMovieQuality.all.map(\.label)
    public var recording = false
    /// The lens in use can save a RAW (Apple ProRAW) beside each photo.
    public var rawAvailable = false
    public var recordingSeconds = 0

    public var shutterCandidates: [String] { PhoneExposure.shutterCandidates(minSeconds: limits.minShutter, maxSeconds: limits.maxShutter) }
    public var isoCandidates: [String] { PhoneExposure.isoCandidates(min: limits.minISO, max: limits.maxISO) }
    /// x, y as percentages of the frame, as the camera protocol gives them.
    public var touchPoint: (x: Double, y: Double)? {
        get { if let touchX, let touchY { return (touchX, touchY) } else { return nil } }
        set { touchX = newValue?.x; touchY = newValue?.y }
    }

    public init(limits: PhoneLimits) {
        self.limits = limits
        shutter = ""; iso = ""
        shutter = PhoneExposure.nearestShutter(toSeconds: 1.0 / 60, in: shutterCandidates) ?? "1/60"
        iso = PhoneExposure.nearestISO(to: 100, in: isoCandidates) ?? "100"
    }

    /// A different lens (front/back): new limits, same choices where they still fit.
    public mutating func adopt(limits new: PhoneLimits) {
        limits = new
        if let s = PhoneExposure.seconds(shutter) { shutter = PhoneExposure.nearestShutter(toSeconds: s, in: shutterCandidates) ?? shutter }
        if let i = Float(iso) { iso = PhoneExposure.nearestISO(to: i, in: isoCandidates) ?? iso }
        setBias(index: biasIndex)
        if !new.supportsManualFocus { focusMode = Self.continuousAF }
        zoom = min(max(1, zoom), max(1, new.maxZoom))
    }

    /// What automatic exposure has reached. Ignored in Manual, where the values are the user's.
    public mutating func meter(seconds: Double, iso value: Float) {
        guard exposureMode == Self.auto else { return }
        if let s = PhoneExposure.nearestShutter(toSeconds: seconds, in: shutterCandidates) { shutter = s }
        if let i = PhoneExposure.nearestISO(to: value, in: isoCandidates) { iso = i }
    }

    public mutating func setShutter(_ v: String) {
        guard shutterCandidates.contains(v) else { return }
        shutter = v; exposureMode = Self.manual
    }

    public mutating func setISO(_ v: String) {
        guard isoCandidates.contains(v) else { return }
        iso = v; exposureMode = Self.manual
    }

    public mutating func setExposureMode(_ v: String) {
        if v == Self.auto || v == Self.manual { exposureMode = v }
    }

    public mutating func setWhiteBalance(mode: String, kelvin k: Int?) {
        if mode == Self.kelvinWB {
            whiteBalanceMode = Self.kelvinWB
            if let k { kelvin = max(2500, min(9900, k)) }
        } else {
            whiteBalanceMode = Self.autoWB
        }
    }

    public mutating func setBias(index: Int) {
        let range = PhoneExposure.compensation(bias: 0, minBias: limits.minBias, maxBias: limits.maxBias)
        biasIndex = max(range.minIndex, min(range.maxIndex, index))
    }

    public mutating func setFocusMode(_ v: String) {
        if v == Self.manualFocus, limits.supportsManualFocus { focusMode = v } else if v == Self.continuousAF { focusMode = v }
    }

    /// Negative = nearer, positive = farther; each step is a fiftieth of the lens's travel.
    public mutating func focusDrive(steps: Int) {
        guard limits.supportsManualFocus else { return }
        lensPosition = max(0, min(1, lensPosition + Float(steps) * 0.02))
        focusMode = Self.manualFocus
    }

    /// The lens's own position while autofocus is moving it.
    public mutating func observe(lensPosition p: Float) {
        if focusMode != Self.manualFocus { lensPosition = max(0, min(1, p)) }
    }

    /// Nothing about the recording changes while one is running.
    public mutating func setShootMode(_ v: String) {
        if (v == "still" || v == "movie"), !recording { shootMode = v }
    }

    public mutating func setMovieQuality(_ v: String) {
        if movieQualityCandidates.contains(v), !recording { movieQuality = v }
    }

    /// A different lens may not reach 4K; the choice falls to the best it does offer at the same frame rate.
    public mutating func offer(movieQualities list: [PhoneMovieQuality]) {
        guard !list.isEmpty, !recording else { return }
        movieQualityCandidates = list.map(\.label)
        guard !movieQualityCandidates.contains(movieQuality) else { return }
        let fps = PhoneMovieQuality(label: movieQuality)?.fps
        movieQuality = (list.first { $0.fps == fps } ?? list[0]).label
    }

    public mutating func setZoom(_ z: Double) { zoom = min(max(1, z), max(1, limits.maxZoom)) }

    public func cameraState(battery: BatteryInfo?) -> CameraState {
        var s = CameraState()
        var apis: Set<String> = ["setShutterSpeed", "setIsoSpeedRate", "setWhiteBalance", "setExposureCompensation", "setFocusMode",
                                 "setExposureMode", "actTakePicture"]
        if limits.supportsTouchFocus { apis.insert("setTouchAFPosition") }
        if limits.maxZoom > 1 { apis.insert("actZoom") }
        apis.insert("setShootMode")
        if shootMode == "movie" { apis.formUnion(["startMovieRec", "stopMovieRec"]) }
        if movieQualityCandidates.count > 1 { apis.insert("setMovieQuality") }
        if rawAvailable { apis.insert(PhoneRAW.api) }
        s.availableAPIs = apis
        s.cameraStatus = recording ? "MovieRecording" : (capturing ? "StillCapturing" : "IDLE")
        s.liveviewStatus = true
        s.shootMode = shootMode; s.shootModeCandidates = ["still", "movie"]
        s.movieQuality = movieQuality; s.movieQualityCandidates = movieQualityCandidates
        s.recordingTimeSeconds = recording ? recordingSeconds : 0
        s.exposureMode = exposureMode; s.exposureModeCandidates = [Self.auto, Self.manual]
        s.shutterSpeed = shutter; s.shutterSpeedCandidates = shutterCandidates
        s.fNumber = PhoneExposure.fNumberLabel(limits.aperture); s.fNumberCandidates = []
        s.iso = iso; s.isoCandidates = isoCandidates
        s.whiteBalanceMode = whiteBalanceMode; s.colorTemperature = kelvin
        s.whiteBalanceCandidates = [Self.autoWB, Self.kelvinWB]
        var ev = PhoneExposure.compensation(bias: 0, minBias: limits.minBias, maxBias: limits.maxBias)
        ev.index = biasIndex
        s.exposureCompensation = ev
        s.focusMode = focusMode
        s.focusModeCandidates = limits.supportsManualFocus ? [Self.continuousAF, Self.manualFocus] : [Self.continuousAF]
        s.touchAFSet = touchPoint != nil; s.touchAFPoint = touchPoint
        s.battery = battery
        s.numberOfShots = shots
        s.focalLengthMM = limits.focalLengthMM
        s.zoomFactor = zoom; s.maxZoomFactor = max(1, limits.maxZoom)
        if limits.maxZoom > 1 { s.zoomPosition = Int((log(zoom) / log(limits.maxZoom) * 100).rounded()) }
        return s
    }
}

/// Why a recording control was refused, in words for the screen.
public struct PhoneRecordingError: Error, LocalizedError, Sendable, Equatable {
    public let message: String
    public var errorDescription: String? { message }
    public static let stopFirst = PhoneRecordingError(message: "Stop recording first.")
    public static let notInVideo = PhoneRecordingError(message: "Switch to VIDEO to record.")
}

/// The plumbing both phone backends share: the model behind a lock, and the state and capture streams.
final class PhoneBackendCore: @unchecked Sendable {
    private let lock = NSLock()
    private var _model: PhoneCameraModel
    private var _battery: BatteryInfo?
    private var _shotIndex = 0
    private let states = Broadcaster<CameraState>()
    let captures = CaptureBroadcaster()
    /// Finished clips, one each.
    let clips = Broadcaster<MovieClip>()

    private var _filter: (@Sendable (Data) -> Data?)?
    /// Looks are rendered here, off the camera's own queue, one photo at a time.
    private let finishing = DispatchQueue(label: "cinemahud.phone.finishing", qos: .userInitiated)
    func setPhotoFilter(_ f: (@Sendable (Data) -> Data?)?) { lock.withLock { _filter = f } }
    private var _rawFinisher: (@Sendable (Data) -> Data?)?
    func setRawFinisher(_ f: (@Sendable (Data) -> Data?)?) { lock.withLock { _rawFinisher = f } }

    /// Where finished shots are kept, in dated folders like every other camera's.
    private let saveBase: URL

    init(limits: PhoneLimits, saveBase: URL) { _model = PhoneCameraModel(limits: limits); self.saveBase = saveBase }

    var model: PhoneCameraModel { lock.withLock { _model } }
    var state: CameraState { lock.withLock { _model.cameraState(battery: _battery) } }

    /// Changes the model and tells the session if anything the HUD shows moved.
    @discardableResult
    func update(battery: BatteryInfo?? = nil, _ change: (inout PhoneCameraModel) -> Void = { _ in }) -> PhoneCameraModel {
        let (before, after, m): (CameraState, CameraState, PhoneCameraModel) = lock.withLock {
            let b = _model.cameraState(battery: _battery)
            change(&_model)
            if let battery { _battery = battery }
            return (b, _model.cameraState(battery: _battery), _model)
        }
        if before != after { states.send(after) }
        return m
    }

    static let exposureSettingID = "phone.exposure"
    static let lensSettingID = "phone.camera"
    /// Auto / Manual as a menu item: choosing a shutter or ISO value goes to Manual, this is the way back.
    var exposureSetting: CameraSetting {
        CameraSetting(id: Self.exposureSettingID, name: "Exposure", group: "Camera", current: model.exposureMode,
                      candidates: [PhoneCameraModel.auto, PhoneCameraModel.manual], settable: true)
    }

    func reset() { lock.withLock { _shotIndex = 0 } }
    func nextShotIndex() -> Int { lock.withLock { _shotIndex += 1; return _shotIndex } }

    func stateStream() -> AsyncThrowingStream<CameraState, Error> {
        let source = states.stream(buffering: .bufferingNewest(8))   // subscribed before this returns
        return AsyncThrowingStream { cont in
            let t = Task { for await s in source { cont.yield(s) }; cont.finish() }
            cont.onTermination = { _ in t.cancel() }
        }
    }

    /// The stand-in camera's shots: out of the user's way, never cleared while the app runs.
    static var demoFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("CinemaHUD-phone", isDirectory: true) }

    static func shotName(index: Int, at date: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd_HHmmss"
        return "CHUD_\(f.string(from: date))_\(index).jpg"
    }

    static func clipName(at date: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd_HHmmss"
        return "CHUD_\(f.string(from: date)).mov"
    }

    /// A new file for a clip, in today's folder beside the photos.
    func newClipURL() throws -> URL {
        let dir = CaptureStore.directory(base: saveBase, date: Date())
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return CaptureStore.uniqueURL(in: dir, filename: Self.clipName())
    }

    /// Reports how a recording ended: the clip, or why there is none.
    func deliver(clip result: Result<MovieClip, Error>) {
        switch result {
        case .success(let clip): clips.send(clip)
        case .failure(let error): captures.send(.failed(shotIndex: -1, message: "The clip was not saved: \(error.localizedDescription)"))
        }
    }

    /// Hands a finished JPEG to the session as one complete shot.
    func deliver(jpeg data: Data, index: Int, then done: (@Sendable () -> Void)? = nil) {
        let filter = lock.withLock { _filter }
        finishing.async {
            self.write(filter?(data) ?? data, index: index)
            done?()
        }
    }

    /// A shot that came with a RAW: the RAW is kept as it is, and the picture is developed from it
    /// (falling back to the camera's own picture, with the look, if that fails).
    func deliver(jpeg data: Data, raw: Data, index: Int) {
        let (filter, finisher) = lock.withLock { (_filter, _rawFinisher) }
        finishing.async {
            let name = Self.shotName(index: index)
            let rawName = (name as NSString).deletingPathExtension + ".dng"
            let picture = autoreleasepool { finisher?(raw) } ?? filter?(data) ?? data
            if let url = try? CaptureStore.write(raw, base: self.saveBase, filename: rawName) {
                self.captures.send(.image(CapturedImage(url: url, kind: .raw, filename: url.lastPathComponent, takenAt: Date(), shotIndex: index)))
            }
            self.write(picture, index: index)
        }
    }

    private func write(_ data: Data, index: Int) {
        do {
            let url = try CaptureStore.write(data, base: saveBase, filename: Self.shotName(index: index))
            captures.send(.image(CapturedImage(url: url, kind: .jpeg, filename: url.lastPathComponent, takenAt: Date(), shotIndex: index)))
            captures.send(.finished(shotIndex: index))
        } catch {
            captures.send(.failed(shotIndex: -1, message: "Could not save the photo: \(error.localizedDescription)"))
        }
    }
}

/// The RAW switch for this device's camera: on unless turned off, remembered across launches.
public enum PhoneRAW {
    public static let api = "phoneRAW"
    public static let key = "phoneRAW"
    public static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}
