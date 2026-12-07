import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import Observation

public enum ConnectionPhase: Sendable, Equatable {
    case idle
    case discovering
    case connecting(String)
    case live
    case failed(String)

    public var isConnected: Bool { self == .live }
}

/// Recording milestones for anything that runs alongside the camera (the field audio recorder):
/// the REC press on the Mac, and the body's own confirmed start and stop.
public enum RecordingEvent: Equatable, Sendable {
    case pressed(Date), started(Date), stopped(Date)

    public static func transition(wasRecording: Bool, isRecording: Bool, at date: Date) -> RecordingEvent? {
        switch (wasRecording, isRecording) {
        case (false, true): return .started(date)
        case (true, false): return .stopped(date)
        default: return nil
        }
    }
}

/// Main-actor façade over whichever backend is connected: runs the state and liveview loops,
/// exposes observable state for the UI, and offers async control actions.
@MainActor
@Observable
public final class CameraSession {
    public private(set) var phase: ConnectionPhase = .idle
    public private(set) var state = CameraState()
    /// Generic settings for the menu (drive, metering, DRO, …), refreshed with the state.
    public private(set) var settings: [CameraSetting] = []
    /// Latest picture as a raw-value Core Image (no colour management applied yet; the display tags it).
    public private(set) var frame: CIImage?
    public private(set) var frameSize: CGSize = .zero
    public private(set) var fps: Double = 0
    /// Frames per second actually arriving from the camera (before any interpolation).
    public private(set) var sourceFPS: Double = 0
    /// Number of recordings started this session.
    public private(set) var takes = 0
    /// Latest recording milestone (see `RecordingEvent`). Observers use `onChange` on this value.
    public private(set) var recordingEvent: RecordingEvent?
    /// Frame-rate multiplier for synthesized in-between frames: 1 = off, 2, 4 or 8. Adds one frame of delay.
    public var motionFactor = 1 { didSet { interpolator?.factor = motionFactor; if motionFactor == 1 && denoise == 0 { interpolator?.reset() } } }
    public var smoothMotion: Bool { get { motionFactor > 1 } set { motionFactor = newValue ? 2 : 1 } }
    /// Temporal noise reduction strength 0…1 (0 = off).
    public var denoise: Float = 0 { didSet { interpolator?.denoise = denoise; if motionFactor == 1 && denoise == 0 { interpolator?.reset() } } }
    public private(set) var lastError: String?
    public private(set) var cameraName: String = ""
    public private(set) var transport: CameraTransportKind?
    public private(set) var busy = false
    /// Shots taken this session, oldest first. Files stay on disk; the list resets on the next launch.
    public private(set) var shotLog = ShotLog()
    public var captures: [CapturedShot] { shotLog.shots }
    /// Show each photo full-screen right after it is taken with this device's own camera. Off by default:
    /// the picture stays live and the new shot appears as the thumbnail beside the shutter.
    public var phoneAutoReview: Bool = UserDefaults.standard.bool(forKey: "phoneAutoReview") {
        didSet { UserDefaults.standard.set(phoneAutoReview, forKey: "phoneAutoReview") }
    }
    /// The shot being reviewed full-screen (photo mode). nil = live view.
    public var reviewShot: CapturedShot?
    /// Where the user last clicked to check focus (fractions of the frame), used when the transport has no touch AF.
    public var focusCheckPoint: CGPoint?
    /// Blur, exposure and grain of each shot, keyed by shot id; filled in shortly after the file lands.
    public private(set) var quality: [Int: ShotQuality] = [:]
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var clipTask: Task<Void, Never>?
    /// Clips recorded with this device's camera since the app started, oldest first.
    public private(set) var clips: [MovieClip] = []
    /// Backends number their shots from 1 on every connection; this keeps ids unique across reconnects.
    @ObservationIgnored private var shotBase = 0
    @ObservationIgnored private let bridgeShots = BridgeShotShelf()

    private var backend: CameraBackend?
    private var eventTask: Task<Void, Never>?
    private var liveviewTask: Task<Void, Never>?
    /// Raw JPEG frames as received from the camera, for the bridge server and recorders.
    @ObservationIgnored public let jpegFrames = Broadcaster<Data>()
    @ObservationIgnored private let bridgeStates = Broadcaster<BridgeState>()
    @ObservationIgnored private var bridgeServer: BridgeServer?
    /// Share the connected camera with iPhones/iPads on the local network (Mac only).
    public private(set) var bridgeActive = false
    public private(set) var bridgePort: UInt16 = 0
    /// Manual focus drive works on USB, and through a Mac bridge whose camera is on USB.
    public var focusDriveAvailable: Bool {
        if transport == .usb { return true }
        if transport == .phone { return state.focusModeCandidates.contains("MF") }
        if transport == .bridge, let b = backend as? BridgeBackend { return b.bridgedTransport == CameraTransportKind.usb.rawValue }
        return false
    }
    /// Applied to each photo this device's own camera takes, before it is saved (the chosen look).
    /// Returning nil keeps the camera's own picture.
    @ObservationIgnored public var phonePhotoFilter: (@Sendable (Data) -> Data?)? {
        didSet { (backend as? PhonePhotoFiltering)?.setPhotoFilter(phonePhotoFilter) }
    }
    /// Develops the RAW this device's camera took into the finished picture (DNG data in, JPEG out).
    @ObservationIgnored public var phoneRawFinisher: (@Sendable (Data) -> Data?)? {
        didSet { (backend as? PhonePhotoFiltering)?.setRawFinisher(phoneRawFinisher) }
    }
    /// This device's camera can save a RAW beside each photo.
    public var phoneRAWAvailable: Bool { transport == .phone && state.supports(PhoneRAW.api) }
    /// The whole-photo sharpness and exposure check is for camera files; this device's own shots skip it.
    public var qualityCheckAvailable: Bool { transport != .phone }
    @ObservationIgnored private var interpolator: MotionInterpolator? = MotionInterpolator()
    @ObservationIgnored private var displayCount = 0
    @ObservationIgnored private var displayWindow = Date()
    @ObservationIgnored private var sourceCount = 0
    @ObservationIgnored private var sourceWindow = Date()

    public init() {}

    // MARK: Connection

    public func discoverAndConnect() async {
        phase = .discovering
        lastError = nil
        let found = await SSDPDiscovery.discover(timeout: 3)
        guard let cam = found.first else {
            phase = .failed("No camera found. Join the camera's DIRECT-xxxx Wi-Fi and put it in “Ctrl w/ Smartphone”.")
            return
        }
        await connect(WiFiBackend(camera: cam))
    }

    public func connect(toAddress text: String) async {
        var s = text.trimmingCharacters(in: .whitespaces)
        if !s.hasPrefix("http") { s = "http://" + s }
        if !s.contains(":8080") && !s.dropFirst(7).contains(":") { s += ":8080" }
        if !s.hasSuffix("/sony") { s = s.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/sony" }
        guard let url = URL(string: s) else { phase = .failed("Bad address"); return }
        await connect(WiFiBackend(camera: DiscoveredCamera(friendlyName: "Sony Camera", modelName: "", serviceURL: url)))
    }

    public func connectUSB() async {
        lastError = nil
        #if canImport(IOUSBHost)
        let devices = SonyUSBBackend.availableDevices()
        guard let dev = devices.first(where: \.isSony) ?? devices.first else {
            phase = .failed("No camera on USB. On the camera: MENU → Setup → USB Connection → PC Remote, then connect the cable.")
            return
        }
        if let reason = dev.unsupportedReason { phase = .failed(reason); return }
        await connect(SonyUSBBackend(device: dev))
        #else
        phase = .failed("USB control is not available on this device. Use the camera's Wi-Fi.")
        #endif
    }

    /// Connect to a Mac running CinemaHUD (bridge) instead of the camera directly.
    public func connectBridge(url: URL) async { await connect(BridgeBackend(baseURL: url)) }

    /// A stand-in for this device's camera (Simulator, tests).
    public func connectDemoPhone(name: String) async { await connect(DemoPhoneBackend(name: name)) }

    #if os(iOS)
    /// This device's own camera. The Simulator has none, so it gets the stand-in; so does CINEMAHUD_PHONE=demo.
    public func connectPhone(name: String) async {
        lastError = nil
        #if targetEnvironment(simulator)
        await connectDemoPhone(name: name)
        #else
        if ProcessInfo.processInfo.environment["CINEMAHUD_PHONE"] == "demo" { await connectDemoPhone(name: name) }
        else { await connect(PhoneCameraBackend(name: name)) }
        #endif
    }
    #endif

    public func connect(_ backend: CameraBackend) async {
        disconnect()
        self.backend = backend
        (backend as? PhonePhotoFiltering)?.setPhotoFilter(phonePhotoFilter)
        (backend as? PhonePhotoFiltering)?.setRawFinisher(phoneRawFinisher)
        transport = backend.kind
        phase = .connecting(await backend.displayName)
        do {
            state = try await backend.connect()
            settings = await backend.settings()
            cameraName = await backend.displayName
            phase = .live
            startStateLoop()
            startLiveview()
            startCaptureLoop()
        } catch {
            phase = .failed(describe(error))
            await backend.disconnect()
            self.backend = nil
        }
    }

    public func disconnect() {
        eventTask?.cancel(); eventTask = nil
        liveviewTask?.cancel(); liveviewTask = nil
        captureTask?.cancel(); captureTask = nil
        clipTask?.cancel(); clipTask = nil
        reviewShot = nil
        if let backend { Task { await backend.disconnect() } }
        backend = nil
        transport = nil
        cameraName = ""
        frame = nil
        fps = 0
        state = CameraState()
        phase = .idle
    }

    // MARK: Loops

    /// Files of photos taken with this device's camera before this launch. They are shown for review
    /// but are not new: nothing saves, sends or announces them again.
    public private(set) var earlierImageIDs: Set<CapturedImage.ID> = []
    @ObservationIgnored private var restoredFolders: Set<URL> = []
    /// Off for a session that must start with an empty list (tests).
    @ObservationIgnored public var restoresEarlierPhotos = true
    /// How many earlier photos the review strip goes back.
    static let earlierPhotoLimit = 200

    /// This device's camera keeps its photos in the app's own folder; the newest of them come back
    /// into the list on connecting, oldest first, so the thumbnail and the review strip carry on
    /// from the last session the way the system camera's do.
    private func restoreEarlierPhonePhotos() {
        guard restoresEarlierPhotos, transport == .phone, let backend else { return }
        let base = backend is DemoPhoneBackend ? PhoneBackendCore.demoFolder : CaptureStore.defaultBase
        guard restoredFolders.insert(base).inserted else { return }
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey]
        guard let walk = fm.enumerator(at: base, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        var found: [(url: URL, date: Date)] = []
        for case let url as URL in walk {
            let name = url.lastPathComponent
            guard name.hasPrefix("CHUD_"), ["jpg", "jpeg", "heic"].contains(url.pathExtension.lowercased()),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            found.append((url, v.creationDate ?? .distantPast))
        }
        found.sort { ($0.date, $0.url.lastPathComponent) < ($1.date, $1.url.lastPathComponent) }
        var next = (captures.map(\.id).max() ?? 0) + 1
        for item in found.suffix(Self.earlierPhotoLimit) {
            if let shot = shotLog.restore(url: item.url, takenAt: item.date, id: next) {
                if let id = shot.jpeg?.id { earlierImageIDs.insert(id) }
                next += 1
            }
        }
    }

    private func startCaptureLoop() {
        guard let backend else { return }
        captureTask?.cancel()
        restoreEarlierPhonePhotos()
        shotBase = captures.map(\.id).max() ?? 0
        let events = backend.captureEvents()   // subscribe now, so a shot taken during start-up is not missed
        captureTask = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                self.handle(event)
            }
        }
        clipTask?.cancel(); clipTask = nil
        if let recorder = backend as? PhoneMovieRecording {
            let finished = recorder.movieClips()
            clipTask = Task { [weak self] in
                for await clip in finished {
                    guard let self, !Task.isCancelled else { return }
                    self.clips.append(clip)
                }
            }
        }
    }

    func handle(_ raw: CaptureEvent) {
        let event = raw.offset(by: shotBase)
        let touch = state.touchAFSet ? state.touchAFPoint : nil   // unset points are the camera's default, not a choice
        var af = focusCheckPoint ?? touch.map { CGPoint(x: $0.x / 100, y: $0.y / 100) }
        var exposure = ExposureSnapshot(state: state)
        var late = false
        if case .image(let image) = event, image.catchUp { late = true; af = nil; exposure = ExposureSnapshot(state: CameraState()) }
        var changed: CapturedShot?
        switch shotLog.apply(event, exposure: exposure, afPoint: af) {
        case .newShot(let shot):
            changed = shot
            // Auto review, like the body's own display. This device's own camera stays live unless asked.
            if !late, transport != .phone || phoneAutoReview { reviewShot = shot }
        case .updated(let shot):
            changed = shot
            if reviewShot?.id == shot.id { reviewShot = shot }
            if let e = shot.error { lastError = e }
        case .none:
            if case .failed(_, let message) = event { lastError = message }
        }
        if case .image(let image) = event, !image.isPreview, let shot = changed {
            if image.kind == .jpeg { bridgeShots.add(image) }
            measure(image, in: shot)
        }
    }

    /// Measures the file off the main thread. The JPEG wins over the RAW when both arrive.
    private func measure(_ image: CapturedImage, in shot: CapturedShot) {
        guard qualityCheckAvailable else { return }
        if image.kind == .raw, quality[shot.id] != nil || shot.jpeg != nil { return }
        let url = image.url, id = shot.id, afPoint = shot.afPoint
        Task { [weak self] in
            let q = await Task.detached(priority: .userInitiated) { autoreleasepool { ShotQualityAnalyzer.analyze(url: url, afPoint: afPoint) } }.value
            if let q { self?.quality[id] = q }
        }
    }

    private func startStateLoop() {
        guard let backend else { return }
        let updates = backend.stateUpdates()   // subscribe now, so a change made right after connecting is not missed
        eventTask = Task { [weak self] in
            do {
                for try await s in updates {
                    guard let self, !Task.isCancelled else { return }
                    let wasRecording = self.state.isRecording
                    self.state = s
                    if !wasRecording && s.isRecording { self.takes += 1 }
                    if let e = RecordingEvent.transition(wasRecording: wasRecording, isRecording: s.isRecording, at: Date()) { self.recordingEvent = e }
                    let list = await backend.settings()
                    if list != self.settings { self.settings = list }
                    if self.bridgeServer != nil, let b = self.bridgeState() { self.bridgeStates.send(b) }
                }
                guard let self, !Task.isCancelled else { return }
                await self.reconnect(after: nil)
            } catch {
                guard let self, !Task.isCancelled else { return }
                await self.reconnect(after: error)
            }
        }
    }

    /// Connection dropped (Wi-Fi hiccup, cable bump): rebuild the session on the same backend,
    /// retrying with backoff for a while before giving up.
    private func reconnect(after error: Error?) async {
        guard let backend else { return }
        liveviewTask?.cancel(); liveviewTask = nil
        let reason = error.map { describe($0) } ?? "stream ended"
        lastError = "Reconnecting: \(reason)"
        for attempt in 1 ... 10 {
            phase = .connecting(cameraName.isEmpty ? "camera" : cameraName)
            try? await Task.sleep(for: .seconds(min(5, Double(attempt))))
            if Task.isCancelled { return }
            await backend.disconnect()
            if let s = try? await backend.connect() {
                state = s
                lastError = nil
                phase = .live
                startStateLoop()
                startLiveview()
                return
            }
        }
        phase = .failed("Lost connection: \(reason)")
    }

    private func startLiveview() {
        guard let backend else { return }
        liveviewTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                do {
                    if let images = backend.liveviewImages() { try await self?.consume(images: images) }
                    else { try await self?.consume(backend.liveviewFrames()) }
                    attempt = 0
                } catch {
                    if Task.isCancelled { return }
                    attempt += 1
                    self?.report(error)
                    try? await Task.sleep(for: .seconds(min(5, Double(attempt))))
                }
            }
        }
    }

    private func consume(_ frames: AsyncThrowingStream<Data, Error>) async throws {
        let tap = jpegFrames
        // Decode off the main actor; only the finished CGImage hops back.
        let decoded = AsyncThrowingStream<CGImage, Error>(bufferingPolicy: .bufferingNewest(1)) { cont in
            let t = Task.detached(priority: .userInitiated) {
                do {
                    for try await jpeg in frames {
                        if Task.isCancelled { break }
                        tap.send(jpeg)
                        if let img = Self.decodeJPEG(jpeg) { cont.yield(img) }
                    }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in t.cancel() }
        }
        interpolator?.reset()
        for try await img in decoded {
            if Task.isCancelled { break }
            sourceCount += 1
            let elapsed = Date().timeIntervalSince(sourceWindow)
            if elapsed >= 1 { sourceFPS = Double(sourceCount) / elapsed; sourceCount = 0; sourceWindow = Date() }
            if motionFactor > 1 || denoise > 0, let interpolator {
                interpolator.push(img, at: CFAbsoluteTimeGetCurrent()) { out in
                    Task { @MainActor [weak self] in self?.display(out) }
                }
            } else {
                display(CIImage(cgImage: img, options: [.colorSpace: NSNull()]))
            }
        }
        throw CancellationError()
    }

    /// Ready pictures (this device's camera): nothing to decode, shown as they arrive.
    private func consume(images: AsyncThrowingStream<LiveImage, Error>) async throws {
        for try await live in images {
            if Task.isCancelled { break }
            sourceCount += 1
            let elapsed = Date().timeIntervalSince(sourceWindow)
            if elapsed >= 1 { sourceFPS = Double(sourceCount) / elapsed; sourceCount = 0; sourceWindow = Date() }
            display(live.image)
        }
        throw CancellationError()
    }

    private func display(_ img: CIImage) {
        frame = img
        frameSize = img.extent.size
        displayCount += 1
        let elapsed = Date().timeIntervalSince(displayWindow)
        if elapsed >= 1 { fps = Double(displayCount) / elapsed; displayCount = 0; displayWindow = Date() }
    }

    nonisolated static func decodeJPEG(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    // MARK: Bridge (Mac shares the camera with iOS devices)

    private func bridgeState() -> BridgeState? {
        guard phase.isConnected, let transport else { return nil }
        return BridgeState(state: state, settings: settings, transport: transport, cameraName: cameraName)
    }

    public func startBridge(name: String? = nil, port: UInt16 = Bridge.defaultPort) {
        guard bridgeServer == nil else { return }
        let host = name ?? "CinemaHUD on \(ProcessInfo.processInfo.hostName.replacingOccurrences(of: ".local", with: ""))"
        let server = BridgeServer(name: host, frames: jpegFrames, states: bridgeStates, shots: bridgeShots,
                                  state: { [weak self] in await MainActor.run { self?.bridgeState() } },
                                  handler: { [weak self] cmd in await self?.handleBridge(cmd) ?? BridgeReply(ok: false, error: "gone") })
        do {
            try server.start(port: port)
            bridgeServer = server
            bridgeActive = true
            bridgePort = port
        } catch {
            lastError = "Bridge: \(describe(error))"
        }
    }

    public func stopBridge() {
        bridgeServer?.stop(); bridgeServer = nil; bridgeActive = false
    }

    private func handleBridge(_ cmd: BridgeCommand) async -> BridgeReply {
        guard backend != nil else { return BridgeReply(ok: false, error: "no camera") }
        lastError = nil
        switch cmd.op {
        case "setShutterSpeed": if let v = cmd.value { await setShutterSpeed(v) }
        case "setFNumber": if let v = cmd.value { await setFNumber(v) }
        case "setISO": if let v = cmd.value { await setISO(v) }
        case "setWhiteBalance": if let v = cmd.value { await setWhiteBalance(mode: v, colorTemp: cmd.index) }
        case "setExposureCompensation": if let i = cmd.index { await setExposureCompensation(index: i) }
        case "setFocusMode": if let v = cmd.value { await setFocusMode(v) }
        case "setExposureMode": if let v = cmd.value { await setExposureMode(v) }
        case "setShootMode": if let v = cmd.value { await setShootMode(v) }
        case "autofocus": await autofocus()
        case "takePicture": await takePicture()
        case "startMovie": if !state.isRecording { await toggleRecording() }
        case "stopMovie": if state.isRecording { await toggleRecording() }
        case "touchAF": if let x = cmd.x, let y = cmd.y { await touchAF(x: x / 100, y: y / 100) }
        case "cancelTouchAF": await cancelTouchAF()
        case "setSetting": if let id = cmd.value, let v = cmd.value2 { await setSetting(id, v) }
        case "focusDrive": if let n = cmd.index { await focusDrive(n) }
        case "press": if let v = cmd.value, let b = CameraButton(rawValue: v) { await press(b) }
        case "zoom": if let d = cmd.value.flatMap(ZoomDirection.init(rawValue:)), let m = cmd.value2.flatMap(ZoomMovement.init(rawValue:)) { await zoom(d, m) }
        case "setStillSize": if let a = cmd.value, let z = cmd.value2 { await setStillSize(StillSize(aspect: a, size: z)) }
        case "setMovieQuality": if let v = cmd.value { await setMovieQuality(v) }
        case "setMovieFileFormat": if let v = cmd.value { await setMovieFileFormat(v) }
        default: return BridgeReply(ok: false, error: "unknown op \(cmd.op)")
        }
        return BridgeReply(ok: lastError == nil, error: lastError)
    }

    // MARK: Controls

    private func perform(_ label: String, _ op: @escaping @Sendable (CameraBackend) async throws -> Void) async {
        guard let backend else { return }
        busy = true
        defer { busy = false }
        do { try await op(backend); lastError = nil } catch { report(error, label: label) }
    }

    public func setShutterSpeed(_ v: String) async { await perform("Shutter") { try await $0.setShutterSpeed(v) } }
    public func setFNumber(_ v: String) async { await perform("Iris") { try await $0.setFNumber(v) } }
    public func setISO(_ v: String) async { await perform("ISO") { try await $0.setISO(v) } }
    public func setFocusMode(_ v: String) async { await perform("Focus") { try await $0.setFocusMode(v) } }
    public func setExposureMode(_ v: String) async { await perform("Mode") { try await $0.setExposureMode(v) } }
    public func setShootMode(_ v: String) async { await perform("Shoot mode") { try await $0.setShootMode(v) } }
    public func setWhiteBalance(mode: String, colorTemp: Int?) async {
        await perform("WB") { try await $0.setWhiteBalance(mode: mode, colorTemp: colorTemp) }
    }
    public func setExposureCompensation(index: Int) async {
        await perform("EV") { try await $0.setExposureCompensation(index: index) }
    }
    public func stepExposureCompensation(_ delta: Int) async {
        guard let ev = state.exposureCompensation else { return }
        let next = max(ev.minIndex, min(ev.maxIndex, ev.index + delta))
        if next != ev.index { await setExposureCompensation(index: next) }
    }

    /// Step a candidate list relative to the current value (e.g. scroll wheel on a readout).
    public func step(_ candidates: [String], current: String?, by delta: Int, apply: (String) async -> Void) async {
        guard !candidates.isEmpty else { return }
        let idx = candidates.firstIndex(of: current ?? "") ?? 0
        let next = max(0, min(candidates.count - 1, idx + delta))
        if next != idx { await apply(candidates[next]) }
    }

    public func autofocus() async {
        reviewShot = nil
        await perform("AF") { try await $0.autofocus() }
    }
    public func takePicture() async {
        reviewShot = nil
        await perform("Shoot") { try await $0.takePicture() }
    }
    public func review(_ shot: CapturedShot?) {
        reviewShot = shot
        // Earlier sessions' photos are measured only when looked at.
        if let shot, quality[shot.id] == nil, let image = shot.jpeg, earlierImageIDs.contains(image.id) { measure(image, in: shot) }
    }
    /// Step to the previous (-1) or next (+1) shot while reviewing.
    public func reviewNeighbor(_ offset: Int) {
        guard let current = reviewShot, let n = shotLog.neighbor(of: current.id, offset: offset) else { return }
        review(n)
    }
    public func toggleRecording() async {
        if state.isRecording { await perform("Stop REC") { try await $0.stopMovie() } }
        else {
            recordingEvent = .pressed(Date())
            await perform("REC") { try await $0.startMovie() }
        }
    }
    /// x, y in 0...1 of the liveview image.
    public func touchAF(x: Double, y: Double) async {
        focusCheckPoint = CGPoint(x: x, y: y)
        await perform("Touch AF") { try await $0.touchAF(x: max(0, min(100, x * 100)), y: max(0, min(100, y * 100))) }
    }
    public func cancelTouchAF() async { await perform("Touch AF") { try await $0.cancelTouchAF() } }
    public func setSetting(_ id: String, _ value: String) async { await perform("Setting") { try await $0.setSetting(id: id, value: value) } }
    /// Nudge manual focus: negative = near, positive = far, |steps| = size (1 fine … 7 coarse).
    public func focusDrive(_ steps: Int) async { await perform("Focus") { try await $0.focusDrive(steps: steps) } }
    public func press(_ button: CameraButton) async { await perform(button.rawValue) { try await $0.press(button) } }
    public func zoom(_ direction: ZoomDirection, _ movement: ZoomMovement) async { await perform("Zoom") { try await $0.zoom(direction, movement) } }
    public func setZoom(factor: Double) async { await perform("Zoom") { try await $0.setZoom(factor: factor) } }
    public func setStillSize(_ s: StillSize) async { await perform("Still size") { try await $0.setStillSize(s) } }
    public func setMovieQuality(_ v: String) async { await perform("Movie quality") { try await $0.setMovieQuality(v) } }
    public func setMovieFileFormat(_ v: String) async { await perform("Movie format") { try await $0.setMovieFileFormat(v) } }

    public var zoomAvailable: Bool { state.supports("actZoom") }
    public var stillSizeAvailable: Bool { state.supports("setStillSize") && !state.stillSizeCandidates.isEmpty }
    public var movieQualityAvailable: Bool { state.supports("setMovieQuality") && !state.movieQualityCandidates.isEmpty }
    public var movieFileFormatAvailable: Bool { state.supports("setMovieFileFormat") && !state.movieFileFormatCandidates.isEmpty }

    // MARK: Errors

    private func report(_ error: Error, label: String? = nil) {
        let text = describe(error)
        lastError = label.map { "\($0): \(text)" } ?? text
    }

    private func describe(_ error: Error) -> String {
        if let e = error as? SonyAPIError { return "\(e.message) (\(e.code))" }
        if let e = error as? LocalizedError, let d = e.errorDescription { return d }
        if error is CancellationError { return "cancelled" }
        return (error as NSError).localizedDescription
    }
}
