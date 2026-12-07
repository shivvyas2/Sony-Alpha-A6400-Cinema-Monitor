#if !os(macOS)
import SwiftUI
import AVFoundation
import CoreImage
import SonyCameraKit
import DuoKit

/// iPhone / iPad monitor: the picture plus touch chrome, in either orientation, for video and photo.
public struct MobileCameraView: View {
    public init() {}
    @Environment(CameraSession.self) private var session
    @Environment(OverlaySettings.self) private var overlays
    @Environment(\.duoLayout) private var duo
    @Environment(PhotoSaver.self) private var saver
    @State private var processor = FrameProcessor()
    @State private var processed: CIImage?
    @State private var scope: CGImage?
    @State private var meter = LiveSharpnessMeter()
    @State private var liveSharpness: Double = 0
    @State private var afFlash = false
    @State private var sheet: MobileSheet?
    @State private var hint: String?
    @State private var isPortrait = true
    @State private var freshShot: Int?
    /// This device's camera: the tool row over the picture is open.
    @State private var drawer = false
    /// This device's camera: the value whose dial is up under the picture.
    @State private var dial: PhoneDial?
    @State private var pinchFrom: Double?
    @State private var pinchSent: Double = 1

    enum MobileSheet: String, Identifiable {
        case guides, focus, zoom, format, settings, shutter, iris, iso, ev, wb, fps
        var id: String { rawValue }
        /// Everything but Settings docks beside the picture in landscape so the feed stays in view.
        var docksInLandscape: Bool { self != .settings }
    }

    /// True while a tool is open as the landscape side panel rather than a sheet.
    private var panelOpen: Bool { !isPortrait && (sheet?.docksInLandscape ?? false) }

    /// Sheets are only presented in portrait, or for Settings in either orientation.
    private var sheetItem: Binding<MobileSheet?> {
        Binding(get: { sheet.flatMap { isPortrait || !$0.docksInLandscape ? $0 : nil } },
                set: { new in
                    // Rotating to landscape dismisses the sheet; keep the tool open as the side panel.
                    if new == nil, panelOpen { return }
                    sheet = new
                })
    }

    /// Rail buttons toggle their tool: tapping the one that is open closes it.
    private func toggle(_ which: MobileSheet) { sheet = sheet == which ? nil : which }

    public var body: some View {
        GeometryReader { geo in
            let portrait = geo.size.height > geo.size.width
            ZStack {
                Color.black.ignoresSafeArea()
                if let shot = session.reviewShot, overlays.shootingMode == .photo {
                    if ownCamera {
                        // This device's camera: the photos taken so far run along the bottom, to step through.
                        VStack(spacing: 0) { ReviewView(shot: shot); ReviewStrip() }
                    } else {
                        ReviewView(shot: shot)
                    }
                } else if portrait {
                    portraitLayout(geo.size)
                } else {
                    landscapeLayout(geo.size)
                }
            }
            .onChange(of: portrait, initial: true) { _, p in isPortrait = p }
        }
        .sheet(item: sheetItem) { which in sheetView(which) }
        .onChange(of: session.frame, initial: true) { _, f in reprocess(f) }
        .onChange(of: overlays.peaking) { _, _ in reprocess(session.frame) }
        .onChange(of: overlays.peakingColor) { _, _ in reprocess(session.frame) }
        .onChange(of: overlays.zebra) { _, _ in reprocess(session.frame) }
        .onChange(of: overlays.falseColor) { _, _ in reprocess(session.frame) }
        .onChange(of: overlays.scope) { _, _ in reprocess(session.frame) }
        .onChange(of: overlays.lutOn) { _, _ in processor.lutCube = overlays.activeLUT; reprocess(session.frame) }
        .onChange(of: overlays.profile) { _, _ in processor.lutCube = overlays.activeLUT; reprocess(session.frame) }
        .onChange(of: overlays.recipeID) { _, _ in processor.lutCube = overlays.activeLUT; reprocess(session.frame) }
        .onChange(of: overlays.feedColorSpace) { _, _ in reprocess(session.frame) }
        .onChange(of: overlays.rotation) { _, _ in reprocess(session.frame) }
        .onChange(of: overlays.shootingMode) { _, _ in reprocess(session.frame) }
        .onChange(of: session.reviewShot == nil) { _, live in if live { reprocess(session.frame) } }
        .onChange(of: session.captures.last?.id) { _, id in
            guard let id else { return }
            freshShot = id
            Task { try? await Task.sleep(for: .seconds(8)); if freshShot == id { freshShot = nil } }
        }
        .onChange(of: session.phase.isConnected) { _, live in if !live { sheet = nil; dial = nil } }
        .onChange(of: session.clips.count) { old, new in
            guard new > old, let clip = session.clips.last else { return }
            Task { say(await saver.save(clip: clip), for: 5) }
        }
        .onChange(of: overlays.shootingMode) { _, mode in
            guard ownCamera, mode == .video else { return }
            dial = nil
            // Said once on the way in, rather than found out from a silent or plain clip.
            if AVCaptureDevice.authorizationStatus(for: .audio) == .denied { say("Microphone access is off. Clips record without sound.", for: 5) }
            else if overlays.recipe != nil { say("Looks show while you film. Clips are saved without them for now.", for: 5) }
        }
        .onAppear {
            processor.lutCube = overlays.activeLUT
            // Dev hook for screenshots: CINEMAHUD_OVERLAYS=sheet:focus opens a sheet on launch.
            // Dev hook for screenshots: CINEMAHUD_OVERLAYS=...,tools opens this device's tool row.
            if ProcessInfo.processInfo.environment["CINEMAHUD_OVERLAYS"]?.split(separator: ",").contains("tools") == true { drawer = true }
            // ...,dial:iso opens that value's dial on this device's camera.
            if let d = ProcessInfo.processInfo.environment["CINEMAHUD_OVERLAYS"]?.split(separator: ",").first(where: { $0.hasPrefix("dial:") }) {
                dial = PhoneDial(rawValue: String(d.dropFirst(5)))
            }
            // ...,shoot takes three demo photos and opens the last, to see the review strip.
            if ProcessInfo.processInfo.environment["CINEMAHUD_OVERLAYS"]?.split(separator: ",").contains("shoot") == true {
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    for _ in 0 ..< 3 { await session.takePicture(); try? await Task.sleep(for: .seconds(1)) }
                    session.review(session.captures.last)
                }
            }
            // ...,film switches this device's camera to video and records for a few seconds; film:hold keeps recording.
            if let f = ProcessInfo.processInfo.environment["CINEMAHUD_OVERLAYS"]?.split(separator: ",").first(where: { $0.hasPrefix("film") }) {
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    await session.setShootMode("movie")
                    try? await Task.sleep(for: .seconds(2))
                    await session.toggleRecording()
                    if f == "film:hold" { return }
                    try? await Task.sleep(for: .seconds(4))
                    await session.toggleRecording()
                }
            }
            if let v = ProcessInfo.processInfo.environment["CINEMAHUD_OVERLAYS"], v.hasPrefix("sheet:"), let s = MobileSheet(rawValue: String(v.dropFirst(6))) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { sheet = s }
            }
        }
    }

    // MARK: Layouts

    @ViewBuilder private func landscapeLayout(_ size: CGSize) -> some View {
        if ownCamera { phoneLandscapeLayout }
        else if overlays.shootingMode == .photo { landscapePhotoLayout } else { viewfinderLayout }
    }

    /// Video, landscape: the cinema viewfinder. Exposure strip above, status strip below, the picture
    /// between with tool columns on its edges (the same chrome as the Mac, at touch size). Tapping a
    /// readout or GUIDE opens the side panel over the picture's right edge, beside the tool column.
    private var viewfinderLayout: some View {
        VStack(spacing: 0) {
            TopStrip()
            ZStack(alignment: .trailing) {
                picture
                HStack(spacing: 0) {
                    LeftTools().padding(.leading, 4)
                    Spacer()
                    RightTools().padding(.trailing, 4)
                }
                if let h = hint {
                    Text(h).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.warn)
                        .padding(.horizontal, 10).padding(.vertical, 5).background(Color.black.opacity(0.6), in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 8)
                        .allowsHitTesting(false)
                }
                if let which = sheet, which.docksInLandscape {
                    MobilePanel(onClose: { sheet = nil }) { sheetView(which) }
                        .padding(.trailing, 64)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: sheet)
            BottomStrip()
        }
        .environment(\.hudTouch, true)
        .environment(\.hudPick, { label in
            switch label {
            case "FPS": toggle(.fps)
            case "SHUTTER": toggle(.shutter)
            case "IRIS": toggle(.iris)
            case "EI": toggle(.iso)
            case "EV": toggle(.ev)
            case "WB": toggle(.wb)
            case "FOCUS": toggle(.focus)
            default: break
            }
        })
        .environment(\.hudAction, { action in
            switch action {
            case .guides: toggle(.guides)
            case .menu, .profile: sheet = .settings
            case .photo: switchMode(to: .photo)
            }
        })
    }

    /// Photo, landscape: touch rails around the picture with the shutter and filmstrip.
    private var landscapePhotoLayout: some View {
        HStack(spacing: 0) {
            leftRail
            VStack(spacing: 0) {
                topBand
                // The panel is a narrow column over the picture's right edge; tapping the picture closes it.
                ZStack(alignment: .trailing) {
                    picture
                    if let which = sheet, which.docksInLandscape {
                        MobilePanel(onClose: { sheet = nil }) { sheetView(which) }
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.2), value: sheet)
                bottomBand
            }
            rightRail
        }
    }

    @ViewBuilder private func portraitLayout(_ size: CGSize) -> some View {
        switch duo.posture {
        case .tent:
            // iPhone Duo propped like a tent: the picture above the crease, the controls below it.
            DuoTentLayout {
                VStack(spacing: 0) { topBand; picture }
            } bottom: {
                ScrollView { portraitControls() }
            }
        case .book:
            // Held like a book: the picture fills one page, the controls the other.
            DuoSplit {
                VStack(spacing: 0) { topBand; picture }
            } secondary: {
                ScrollView { portraitControls(narrow: true) }.frame(maxHeight: .infinity)
            }
        case .compact where ownCamera, .expanded where ownCamera:
            phonePortraitLayout(size)
        case .compact, .expanded:
            VStack(spacing: 0) {
                topBand
                picture.frame(height: min(size.width * pictureAspectInverse, size.height * 0.55))
                GeometryReader { geo in
                    ViewThatFits(in: .vertical) {
                        portraitControls(room: geo.size).frame(maxHeight: .infinity, alignment: .top)
                        ScrollView(showsIndicators: false) { portraitControls(room: geo.size) }
                    }
                }
            }
        }
    }

    // MARK: This device's own camera

    /// Shooting with this device's camera: the picture gets the screen, the way the system camera does
    /// it, and everything else either floats over it or sits in one row with the shutter.
    private var ownCamera: Bool { session.transport == .phone }

    /// Portrait: a slim bar, the picture at full width, the shutter row beneath.
    private func phonePortraitLayout(_ size: CGSize) -> some View {
        let bar: CGFloat = 44, shutterRow: CGFloat = 138
        // Full width at the picture's own shape; given up only when the shutter would not fit below.
        let height = min(size.width * pictureAspectInverse, max(120, size.height - bar - shutterRow))
        return VStack(spacing: 0) {
            phoneTopBar.frame(height: bar)
            picture
                .overlay(alignment: .bottom) { pictureOverlay }
                .frame(height: height)
            phoneModeRow.padding(.top, 8)
            HStack {
                lastShot.frame(maxWidth: .infinity)
                primaryButton.avoidsFold()
                CameraRoundButton(icon: "slider.horizontal.3", label: "Tools", active: drawer) { withAnimation(.easeOut(duration: 0.2)) { drawer.toggle() } }
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 20)
            .frame(maxHeight: .infinity)
        }
    }

    /// Landscape: the picture at full height between two narrow columns.
    private var phoneLandscapeLayout: some View {
        HStack(spacing: 0) {
            VStack(spacing: 10) {
                CameraRoundButton(icon: overlays.hideHUD ? "eye.slash" : "eye", label: overlays.hideHUD ? "Show overlays" : "Hide overlays", active: overlays.hideHUD) { toggleOverlays() }
                CameraRoundButton(icon: "gearshape", label: "Settings") { sheet = .settings }
                Spacer(minLength: 0)
                ExposureModeSwitch(compact: true)
                Spacer(minLength: 0)
                CameraRoundButton(icon: "slider.horizontal.3", label: "Tools", active: drawer) { withAnimation(.easeOut(duration: 0.2)) { drawer.toggle() } }
            }
            .padding(.vertical, 10).frame(width: 56)
            ZStack(alignment: .trailing) {
                picture.overlay(alignment: .bottom) { pictureOverlay }
                if let which = sheet, which.docksInLandscape {
                    MobilePanel(onClose: { sheet = nil }) { sheetView(which) }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: sheet)
            VStack(spacing: 12) {
                Spacer(minLength: 0)
                if session.state.isRecording { recordingBadge } else { ModeSwitch(mode: overlays.shootingMode, vertical: true) { switchMode(to: $0) } }
                primaryButton
                if overlays.shootingMode == .video { MovieQualityMenu() } else {
                    lastShot
                    if session.phoneRAWAvailable { RawSwitch() }
                }
                Spacer(minLength: 0)
            }
            .frame(width: 92)
        }
    }

    /// PHOTO | VIDEO under the picture, with what a clip is recorded at beside it while filming.
    private var phoneModeRow: some View {
        HStack(spacing: 10) {
            // While a clip runs the mode cannot change, so its place shows the take instead.
            if session.state.isRecording { recordingBadge } else { ModeSwitch(mode: overlays.shootingMode) { switchMode(to: $0) } }
            if overlays.shootingMode == .video { MovieQualityMenu() } else if session.phoneRAWAvailable { RawSwitch() }
        }
        .frame(height: 34)
    }

    /// The last photo's thumbnail. Clips go to Photos and are not reviewed here, so while filming its place stays empty.
    @ViewBuilder private var lastShot: some View {
        if overlays.shootingMode == .photo { LastShotButton() } else { Color.clear.frame(width: 48, height: 48) }
    }

    /// The running time of the take, where the mode switch sits when nothing is recording.
    private var recordingBadge: some View {
        let t = session.state.recordingTimeSeconds
        return HStack(spacing: 6) {
            Circle().fill(Theme.rec).frame(width: 9, height: 9)
            Text(t >= 3600 ? duration(t) : String(format: "%d:%02d", t / 60, t % 60)).font(Theme.strip(14)).foregroundStyle(.white).monospacedDigit()
        }
        .padding(.horizontal, 12).frame(height: 30).background(Theme.rec.opacity(0.25), in: Capsule())
        .overlay(Capsule().stroke(Theme.rec, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recording, \(t / 60) minutes \(t % 60) seconds")
        .accessibilityIdentifier("recordingBadge")
    }

    private var phoneTopBar: some View {
        HStack(spacing: 8) {
            CameraRoundButton(icon: overlays.hideHUD ? "eye.slash" : "eye", label: overlays.hideHUD ? "Show overlays" : "Hide overlays", active: overlays.hideHUD, side: 34) { toggleOverlays() }
            Spacer(minLength: 4)
            CameraRoundButton(icon: "gearshape", label: "Settings", side: 34) { sheet = .settings }
        }
        .padding(.horizontal, 10)
        // Centred on the screen whatever sits either side of it.
        .overlay { ExposureModeSwitch() }
    }

    private func toggleOverlays() {
        withAnimation(.easeOut(duration: 0.2)) {
            overlays.hideHUD.toggle()
            if overlays.hideHUD { drawer = false; dial = nil }
        }
    }

    /// What floats over the bottom of the picture, top to bottom: anything to say, the tool row when
    /// open, the dial for the value being set (the lens buttons otherwise), and the readouts.
    /// The readouts can be switched off in Settings; the eye hides everything.
    @ViewBuilder private var pictureOverlay: some View {
        let notice = session.lastError ?? hint
        VStack(spacing: 6) {
            if let notice {
                Text(notice).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.warn)
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
                    .padding(.horizontal, 12).padding(.vertical, 6).background(Color.black.opacity(0.7), in: Capsule())
                    .transition(.opacity)
            }
            if !overlays.hideHUD {
                if drawer {
                    HStack(spacing: 8) { phoneTools }
                        .environment(\.mobileToolSize, CGSize(width: 58, height: MobileMetrics.target))
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let dial, overlays.phoneReadouts {
                    dialView(dial).frame(maxWidth: 520).id(dial).transition(.opacity)
                } else {
                    ZoomPills()
                }
                if overlays.phoneReadouts { phoneExposureRow.frame(maxWidth: 520) }
            }
        }
        .padding(.horizontal, 8).padding(.top, 18).padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [.clear, .black.opacity(overlays.hideHUD ? 0 : 0.6)], startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
        .animation(.easeOut(duration: 0.18), value: dial)
        .animation(.easeOut(duration: 0.18), value: notice)
    }

    private func toggleDial(_ which: PhoneDial) { dial = dial == which ? nil : which }

    private func say(_ text: String, for seconds: Double = 3) {
        hint = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { if hint == text { hint = nil } }
    }

    /// Values the camera is choosing read white; values held by hand read in the accent colour.
    private var phoneExposureRow: some View {
        let s = session.state
        let manual = s.exposureMode == PhoneCameraModel.manual
        let kelvin = s.whiteBalanceMode == PhoneCameraModel.kelvinWB
        let mf = s.focusMode == PhoneCameraModel.manualFocus
        return HStack(spacing: 2) {
            PhoneReadout(label: "SHUTTER", value: s.shutterSpeed ?? "--", tint: manual ? Theme.accent : Theme.text, active: dial == .shutter) { toggleDial(.shutter) }
            PhoneReadout(label: "ISO", value: s.iso ?? "--", tint: manual ? Theme.accent : Theme.text, active: dial == .iso) { toggleDial(.iso) }
            PhoneReadout(label: "EV", value: s.exposureCompensation?.label ?? "--", tint: (s.exposureCompensation?.index ?? 0) == 0 ? Theme.text : Theme.accent,
                         active: dial == .ev, dimmed: manual) {
                if manual { dial = nil; say("EV belongs to Auto. In Manual, set shutter and ISO.") } else { toggleDial(.ev) }
            }
            PhoneReadout(label: "WB", value: wbValue(s), tint: kelvin ? Theme.accent : Theme.text, active: dial == .wb) { toggleDial(.wb) }
            PhoneReadout(label: "FOCUS", value: mf ? "MF" : "AF", tint: mf ? Theme.accent : Theme.text, active: dial == .focus) { toggleDial(.focus) }
            PhoneReadout(label: "IRIS", value: s.fNumber.map { "F" + $0 } ?? "--", dimmed: true) { say("This lens has a fixed aperture.") }
        }
    }

    @ViewBuilder private func dialView(_ which: PhoneDial) -> some View {
        let s = session.state
        let takeover = s.exposureMode == PhoneCameraModel.manual ? nil : "AUTO · SLIDE TO SET BY HAND"
        switch which {
        case .shutter:
            ValueDial(items: s.shutterSpeedCandidates, selected: s.shutterSpeed ?? "", caption: takeover) { v in Task { await session.setShutterSpeed(v) } }
        case .iso:
            ValueDial(items: s.isoCandidates, selected: s.iso ?? "", caption: takeover) { v in Task { await session.setISO(v) } }
        case .ev:
            let ev = s.exposureCompensation
            ValueDial(items: ev.map { e in (e.minIndex ... e.maxIndex).map { String($0) } } ?? [], selected: ev.map { String($0.index) } ?? "",
                      format: { i in
                          let v = Double(Int(i) ?? 0) * (ev?.stepEV ?? 1.0 / 3)
                          return abs(v) < 0.01 ? "0" : String(format: "%@%.1f", v > 0 ? "+" : "", v)
                      }) { v in if let i = Int(v) { Task { await session.setExposureCompensation(index: i) } } }
        case .wb:
            let current = s.whiteBalanceMode == PhoneCameraModel.kelvinWB ? s.colorTemperature.map(String.init) ?? "" : PhoneCameraModel.autoWB
            ValueDial(items: [PhoneCameraModel.autoWB] + stride(from: 2500, through: 9900, by: 100).map(String.init), selected: current,
                      format: { Int($0) != nil ? $0 + "K" : "AUTO" }) { v in
                if let k = Int(v) { Task { await session.setWhiteBalance(mode: PhoneCameraModel.kelvinWB, colorTemp: k) } }
                else { Task { await session.setWhiteBalance(mode: PhoneCameraModel.autoWB, colorTemp: nil) } }
            }
        case .focus:
            FocusWheel()
        }
    }

    @ViewBuilder private var phoneTools: some View {
        MobileToolButton(icon: "grid", label: "GUIDES", active: overlays.grid || overlays.frameGuides || overlays.safeAreas || overlays.diagonals) { toggle(.guides) }
        MobileToolButton(icon: "waveform.path.ecg", label: "PEAK", active: overlays.peaking) { overlays.peaking.toggle() }
        MobileToolButton(icon: "plus.magnifyingglass", label: "2×", active: overlays.magnify) { overlays.magnify.toggle() }
        MobileToolButton(icon: "camera.aperture", label: "ASSIST", active: sheet == .focus) { toggle(.focus) }
    }

    /// `narrow`: one page of an iPhone Duo held like a book, too narrow for rows of five.
    /// `room`: the space under the picture, which the tools grow or shrink to fill (compact and expanded layouts).
    private func portraitControls(narrow: Bool = false, room: CGSize? = nil) -> some View {
        VStack(spacing: room == nil ? 14 : 12) {
            if let room, !narrow {
                exposureRow(flexible: room.width < 600).padding(.horizontal, 8).frame(maxWidth: 600)
            } else {
                ScrollView(.horizontal, showsIndicators: false) { exposureRow().padding(.horizontal, 8).frame(maxWidth: .infinity) }
            }
            Group { if narrow { toolGrid } else { toolRows } }.environment(\.mobileToolSize, toolSize(in: room))
            if room != nil { Spacer(minLength: 0) }
            HStack(spacing: 28) {
                MobileToolButton(icon: "scope", label: "AF", enabled: session.state.supports("actHalfPressShutter")) { Task { await session.autofocus() } }
                primaryButton.avoidsFold()
                MobileToolButton(icon: "gearshape", label: "SETTINGS") { sheet = .settings }
            }
            .padding(.top, 4)
            if room != nil { Spacer(minLength: 0) }
            if overlays.shootingMode == .photo { MobileFilmstrip().padding(.horizontal, 12) }
        }
        .padding(.vertical, 12)
    }

    /// Five across, as wide as the screen allows; taller when there is room below.
    private func toolSize(in room: CGSize?) -> CGSize {
        guard let room else { return MobileToolSizeKey.defaultValue }
        let w = min(84, max(44, (room.width - 24 - 4 * 8) / 5))
        // Readouts, shutter row, filmstrip and paddings take about 250 pt; the two tool rows share the rest.
        let h = min(64, max(MobileMetrics.target, (room.height - 250) / 2))
        return CGSize(width: w, height: h)
    }

    /// Height / width of the displayed picture (crop and rotation applied).
    private var pictureAspectInverse: CGFloat {
        let l = imageLayout(in: CGSize(width: 1000, height: 1000))
        return l.rect.height / l.rect.width
    }

    // MARK: Bands and rails

    private var topBand: some View {
        let s = session.state
        return HStack(spacing: 12) {
            ModeSwitch(mode: overlays.shootingMode) { switchMode(to: $0) }
            if let h = hint { Text(h).font(.system(size: 11)).foregroundStyle(Theme.warn).lineLimit(1).minimumScaleFactor(0.7) }
            Spacer(minLength: 4)
            if s.isRecording {
                HStack(spacing: 5) { Circle().fill(Theme.rec).frame(width: 9, height: 9); Text("REC " + duration(s.recordingTimeSeconds)).font(Theme.strip(13)).foregroundStyle(Theme.rec) }
            } else if let t = session.transport {
                Text(t.rawValue.uppercased()).font(Theme.label(10)).foregroundStyle(Theme.dim)
            }
            if let m = s.recordableMinutes { Text(String(format: "%d:%02d h", m / 60, m % 60)).font(Theme.mono(11)).foregroundStyle(Theme.dim) }
            else if let n = s.shotsRemaining { Text("[ \(n) ]").font(Theme.mono(11)).foregroundStyle(Theme.dim) }
            if let b = s.battery { Text("\(Int(b.fraction * 100))%").font(Theme.mono(11)).foregroundStyle(b.fraction < 0.15 ? Theme.rec : Theme.dim) }
            if let e = session.lastError { Text(e).font(.system(size: 10)).foregroundStyle(Theme.warn).lineLimit(2).minimumScaleFactor(0.7).frame(maxWidth: 160) }
        }
        .padding(.horizontal, 12).frame(maxWidth: .infinity).frame(height: 40)
        .clipped()
        .background(Theme.field)
    }

    private var bottomBand: some View {
        ScrollView(.horizontal, showsIndicators: false) { exposureRow().padding(.horizontal, 8) }
            .frame(height: MobileMetrics.target + 8)
            .background(Theme.field)
    }

    private func exposureRow(flexible: Bool = false) -> some View {
        let s = session.state
        return HStack(spacing: 2) {
            MobileReadout(label: "SHUTTER", value: s.shutterSpeed ?? "--", enabled: s.supports("setShutterSpeed"),
                          flexible: flexible, onStep: { d in Task { await session.step(s.shutterSpeedCandidates, current: s.shutterSpeed, by: d) { await session.setShutterSpeed($0) } } },
                          onTap: { sheet = .shutter })
            MobileReadout(label: "IRIS", value: s.fNumber.map { "F" + $0 } ?? "--", enabled: s.supports("setFNumber"),
                          flexible: flexible, onStep: { d in Task { await session.step(s.fNumberCandidates, current: s.fNumber, by: d) { await session.setFNumber($0) } } },
                          onTap: { sheet = .iris })
            MobileReadout(label: "ISO", value: s.iso ?? "--", enabled: s.supports("setIsoSpeedRate"),
                          flexible: flexible, onStep: { d in Task { await session.step(s.isoCandidates, current: s.iso, by: d) { await session.setISO($0) } } },
                          onTap: { sheet = .iso })
            MobileReadout(label: "EV", value: s.exposureCompensation?.label ?? "--", enabled: s.supports("setExposureCompensation") && s.exposureCompensation != nil,
                          accent: (s.exposureCompensation?.index ?? 0) == 0 ? Theme.text : Theme.accent,
                          flexible: flexible, onStep: { d in Task { await session.stepExposureCompensation(d) } },
                          onTap: { sheet = .ev })
            MobileReadout(label: "WB", value: wbValue(s), enabled: s.supports("setWhiteBalance"),
                          flexible: flexible, onStep: { d in
                              guard s.whiteBalanceMode == "Color Temperature", let k = s.colorTemperature else { return }
                              Task { await session.setWhiteBalance(mode: "Color Temperature", colorTemp: max(2500, min(9900, k + d * 100))) }
                          },
                          onTap: { sheet = .wb })
            MobileReadout(label: "FOCUS", value: s.focusMode ?? "--", enabled: true,
                          accent: s.focusStatus == "Focused" ? Theme.ok : (s.focusStatus == "Failed" ? Theme.rec : Theme.text),
                          flexible: flexible, onTap: { sheet = .focus })
        }
    }

    private var leftRail: some View {
        rail(buttons: 8) {
            VStack(spacing: 6) {
                MobileToolButton(icon: "grid", label: "GUIDES", active: sheet == .guides || overlays.grid || overlays.frameGuides || overlays.safeAreas || overlays.diagonals) { toggle(.guides) }
                MobileToolButton(icon: "waveform.path.ecg", label: "PEAK", active: overlays.peaking) { overlays.peaking.toggle() }
                MobileToolButton(icon: "line.diagonal", label: "ZEBRA", active: overlays.zebra) { overlays.zebra.toggle() }
                MobileToolButton(icon: "plus.magnifyingglass", label: "2×", active: overlays.magnify) { overlays.magnify.toggle() }
                MobileToolButton(icon: "circle.lefthalf.filled", label: overlays.lutOn ? "709" : "LOG", active: overlays.lutOn && (overlays.profile.isLog || overlays.customLUT != nil),
                                 enabled: overlays.profile.isLog || overlays.customLUT != nil) { overlays.lutOn.toggle() }
                MobileToolButton(icon: "chart.bar.xaxis", label: overlays.scope == .none ? "SCOPE" : overlays.scope.rawValue, active: overlays.scope != .none) { overlays.scope = overlays.scope.next }
                MobileToolButton(icon: "square.and.arrow.down", label: "FORMAT", active: sheet == .format) { toggle(.format) }
                Spacer(minLength: 0)
                MobileToolButton(icon: "gearshape", label: "SETUP") { sheet = .settings }
            }
            .padding(.vertical, 8)
        }
    }

    /// Landscape rail whose buttons shrink, to 34 pt at most, so all of them fit the phone's height.
    private func rail<C: View>(buttons: Int, reserved: CGFloat = 0, @ViewBuilder content: @escaping () -> C) -> some View {
        GeometryReader { geo in
            let h = (geo.size.height - 16 - reserved) / CGFloat(buttons) - 6
            ScrollView(showsIndicators: false) { content().frame(width: MobileMetrics.railWidth) }
                .scrollBounceBehavior(.basedOnSize)
                .environment(\.mobileToolSize, CGSize(width: MobileMetrics.target + 4, height: min(MobileMetrics.target, max(34, h))))
        }
        .frame(width: MobileMetrics.railWidth)
        .background(Theme.field)
    }

    private var rightRail: some View {
        let s = session.state
        return rail(buttons: 5, reserved: 70) {
            VStack(spacing: 6) {
                MobileToolButton(icon: "scope", label: "AF", enabled: s.supports("actHalfPressShutter")) { Task { await session.autofocus() } }
                MobileToolButton(icon: "lock", label: "AEL") { Task { await session.press(.aeLock) } }
                MobileToolButton(icon: "camera.aperture", label: "FOCUS", active: sheet == .focus || overlays.peaking) { toggle(.focus) }
                MobileToolButton(icon: "arrow.up.left.and.arrow.down.right", label: "ZOOM", active: sheet == .zoom) { toggle(.zoom) }
                if overlays.shootingMode == .video {
                    MobileToolButton(icon: "camera", label: "STILL", enabled: s.supports("actTakePicture")) { Task { await session.takePicture() } }
                }
                Spacer(minLength: 0)
                primaryButton
            }
            .padding(.vertical, 8)
        }
    }

    private var toolRows: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) { overlayTools }
            HStack(spacing: 8) { cameraTools }
        }
    }

    /// The tools in three columns, for a page of the iPhone Duo held like a book.
    private var toolGrid: some View {
        let column = GridItem(.fixed(MobileMetrics.target + 4), spacing: 8)
        return LazyVGrid(columns: [column, column, column], spacing: 8) {
            overlayTools
            cameraTools
        }
    }

    @ViewBuilder private var overlayTools: some View {
        MobileToolButton(icon: "grid", label: "GUIDES", active: overlays.grid || overlays.frameGuides || overlays.safeAreas || overlays.diagonals) { sheet = .guides }
        MobileToolButton(icon: "waveform.path.ecg", label: "PEAK", active: overlays.peaking) { overlays.peaking.toggle() }
        MobileToolButton(icon: "line.diagonal", label: "ZEBRA", active: overlays.zebra) { overlays.zebra.toggle() }
        MobileToolButton(icon: "plus.magnifyingglass", label: "2×", active: overlays.magnify) { overlays.magnify.toggle() }
        MobileToolButton(icon: "chart.bar.xaxis", label: overlays.scope == .none ? "SCOPE" : overlays.scope.rawValue, active: overlays.scope != .none) { overlays.scope = overlays.scope.next }
    }

    @ViewBuilder private var cameraTools: some View {
        let s = session.state
        MobileToolButton(icon: "camera.aperture", label: "FOCUS") { sheet = .focus }
        MobileToolButton(icon: "arrow.up.left.and.arrow.down.right", label: "ZOOM") { sheet = .zoom }
        MobileToolButton(icon: "square.and.arrow.down", label: "FORMAT") { sheet = .format }
        MobileToolButton(icon: "lock", label: "AEL") { Task { await session.press(.aeLock) } }
        if overlays.shootingMode == .video {
            MobileToolButton(icon: "camera", label: "STILL", enabled: s.supports("actTakePicture")) { Task { await session.takePicture() } }
        } else {
            MobileToolButton(icon: "circle.lefthalf.filled", label: overlays.lutOn ? "709" : "LOG", enabled: overlays.profile.isLog || overlays.customLUT != nil) { overlays.lutOn.toggle() }
        }
    }

    @ViewBuilder private var primaryButton: some View {
        let s = session.state
        if overlays.shootingMode == .photo {
            ShutterButton(enabled: s.supports("actTakePicture"), busy: session.busy) { Task { await session.takePicture() } }
        } else {
            RecordButton(recording: s.isRecording, enabled: s.supports("startMovieRec") || s.supports("stopMovieRec")) { Task { await session.toggleRecording() } }
        }
    }

    // MARK: Picture

    struct ImageLayout {
        var rect: CGRect
        var fullSize: CGSize
        var cropX: CGFloat, cropY: CGFloat, cropWidth: CGFloat, cropHeight: CGFloat
    }

    private func imageLayout(in size: CGSize) -> ImageLayout {
        let w0 = session.frameSize.width, h0 = session.frameSize.height
        var native: CGFloat = (w0 > 0 && h0 > 0) ? w0 / h0 : 3.0 / 2.0
        if overlays.rotation != 0 { native = 1 / native }
        var aspect = native
        var cropH: CGFloat = 1, cropW: CGFloat = 1
        if overlays.shootingMode == .video, let t = overlays.crop.value {
            let target = CGFloat(t)
            if target > native { aspect = target; cropH = native / target } else if target < native { aspect = target; cropW = target / native }
        }
        let zoom: CGFloat = overlays.magnify ? 2 : 1
        var w = size.width, h = w / aspect
        if h > size.height { h = size.height; w = h * aspect }
        let rect = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
        let cw = cropW / zoom, ch = cropH / zoom
        return ImageLayout(rect: rect, fullSize: CGSize(width: w / cropW * zoom, height: h / cropH * zoom),
                           cropX: (1 - cw) / 2, cropY: (1 - ch) / 2, cropWidth: cw, cropHeight: ch)
    }

    private var picture: some View {
        GeometryReader { geo in
            let layout = imageLayout(in: geo.size)
            let rect = layout.rect
            let s = session.state
            ZStack {
                Color.black
                if let img = processed {
                    MetalFrameView(image: img, enhanced: overlays.enhanced || overlays.shootingMode == .photo, sharpen: overlays.detail ? 0.35 : 0, colorSpace: overlays.feedColorSpace.cgColorSpace)
                        .frame(width: layout.fullSize.width, height: layout.fullSize.height)
                        .position(x: rect.midX, y: rect.midY)
                        .clipShape(Rectangle().path(in: rect))
                } else {
                    VStack(spacing: 8) { ProgressView(); Text("WAITING FOR LIVE VIEW").font(Theme.label(11)).tracking(3).foregroundStyle(Theme.dim) }
                }
                FrameOverlays(rect: rect)
                if s.isRecording {
                    Rectangle().stroke(Theme.rec, lineWidth: 3).frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY).allowsHitTesting(false)
                }
                afFrame(in: rect, layout: layout)
                Color.clear.contentShape(Rectangle())
                    .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                    .onTapGesture { loc in
                        if panelOpen { sheet = nil; return }
                        var x = layout.cropX + loc.x / rect.width * layout.cropWidth
                        var y = layout.cropY + loc.y / rect.height * layout.cropHeight
                        if overlays.rotation == 90 { (x, y) = (y, 1 - x) } else if overlays.rotation == 270 { (x, y) = (1 - y, x) }
                        afFlash = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { afFlash = false }
                        Task { await session.touchAF(x: x, y: y) }
                    }
                    .simultaneousGesture(MagnifyGesture().onChanged { g in
                        guard ownCamera, let top = s.maxZoomFactor, top > 1 else { return }
                        if pinchFrom == nil { pinchFrom = s.zoomFactor ?? 1; pinchSent = s.zoomFactor ?? 1 }
                        let target = min(max(1, (pinchFrom ?? 1) * g.magnification), top)
                        guard abs(target - pinchSent) / pinchSent > 0.01 else { return }
                        pinchSent = target
                        Task { await session.setZoom(factor: target) }
                    }.onEnded { _ in pinchFrom = nil })
                if let scope, overlays.scope != .none, overlays.shootingMode == .video {
                    // Scaled to stay inside short pictures (portrait phone), above the sharpness meter.
                    let k = min(1, rect.height * 0.5 / (CGFloat(scope.height) + 30))
                    ScopeInset(kind: overlays.scope, image: scope)
                        .scaleEffect(k, anchor: .bottomLeading)
                        .padding(.leading, 10).padding(.bottom, 48)
                        .frame(width: rect.width, height: rect.height, alignment: .bottomLeading)
                        .position(x: rect.midX, y: rect.midY)
                }
                if ownCamera ? (overlays.showSharpnessMeter && !overlays.hideHUD) : (overlays.showSharpnessMeter || overlays.shootingMode == .photo) {
                    HStack(spacing: 8) { FocusDot(status: s.focusStatus); SharpnessBar(ratio: liveSharpness) }
                        .padding(8).background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                        // On this device's camera the readouts own the bottom edge: the meter sits under the looks.
                        .position(x: rect.minX + 70, y: ownCamera ? rect.minY + (overlays.phoneLooks ? 62 : 24) : rect.maxY - 22)
                        .allowsHitTesting(false)
                }
                // Video mode has no review: the newest still's check shows over the picture for a few seconds.
                if overlays.qualityCheck, session.qualityCheckAvailable, overlays.shootingMode == .video, let id = freshShot {
                    QualityOverlay(quality: session.quality[id], compact: !MobileMetrics.isPad)
                        .frame(maxWidth: rect.width - 24)
                        .position(x: rect.midX, y: rect.minY + 24)
                }
                // Looks for this device's own camera, along the top of the picture.
                if ownCamera, overlays.phoneLooks, !overlays.hideHUD {
                    RecipeChips().frame(width: rect.width).position(x: rect.midX, y: rect.minY + 24)
                }
                if overlays.shootingMode == .photo, !session.captures.isEmpty, !isPortrait, !ownCamera {
                    MobileFilmstrip().frame(width: min(rect.width - 160, 600)).position(x: rect.midX, y: rect.maxY - 30)
                }
            }
        }
    }

    @ViewBuilder private func afFrame(in rect: CGRect, layout: ImageLayout) -> some View {
        let s = session.state
        let p = session.focusCheckPoint ?? s.touchAFPoint.map { CGPoint(x: $0.x / 100, y: $0.y / 100) }
        if let p, overlays.shootingMode == .photo || s.touchAFSet {
            let fx = (p.x - layout.cropX) / layout.cropWidth, fy = (p.y - layout.cropY) / layout.cropHeight
            let color: Color = s.focusStatus == "Focused" ? Theme.ok : (s.focusStatus == "Failed" ? Theme.rec : .white)
            BracketFrame().stroke(color, lineWidth: 2)
                .frame(width: rect.width * 0.09, height: rect.width * 0.09)
                .position(x: rect.minX + rect.width * fx, y: rect.minY + rect.height * fy)
                .scaleEffect(afFlash ? 1.2 : 1).animation(.easeOut(duration: 0.25), value: afFlash)
                .clipShape(Rectangle().path(in: rect))
                .allowsHitTesting(false)
        }
    }

    // MARK: Behaviour

    private func switchMode(to mode: ShootingMode) {
        guard mode != overlays.shootingMode else { return }
        if session.state.supports("setShootMode") {
            Task { await session.setShootMode(mode == .photo ? "still" : "movie") }
        } else {
            overlays.modeResolver.toggle()
            let dial = ShootingModeResolver.mode(forDial: session.state.shootMode)
            if let dial, dial != mode {
                hint = mode == .photo ? "Turn the dial to a stills position" : "Turn the dial to the movie position"
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { hint = nil }
            }
        }
    }

    private func reprocess(_ frame: CIImage?) {
        guard let frame else { processed = nil; scope = nil; return }
        if session.reviewShot != nil, overlays.shootingMode == .photo { return }      // the review screen covers it
        let source = frame.matchedToWorkingSpace(from: overlays.feedColorSpace.cgColorSpace) ?? frame
        let video = overlays.shootingMode == .video
        processed = processor.pipeline(source, peaking: overlays.peaking, zebra: video && overlays.zebra, zebraLevel: overlays.zebraLevel,
                                       falseColor: video && overlays.falseColor, rotation: overlays.rotation, peakingColor: overlays.peakingColor.rgb)
        if ownCamera ? overlays.showSharpnessMeter : (overlays.showSharpnessMeter || overlays.shootingMode == .photo) {
            let point = session.focusCheckPoint ?? session.state.touchAFPoint.map { CGPoint(x: $0.x / 100, y: $0.y / 100) }
            meter.measure(frame, afPoint: point) { r in liveSharpness = r }
        }
        // Scopes read the picture after the LUT, before effects paint on it (as on the Mac).
        let kind = overlays.scope
        guard video, kind != .none else { scope = nil; return }
        let p = processor
        let base = p.pipeline(source, peaking: false, zebra: false, zebraLevel: 1, falseColor: false, rotation: 0, effects: false)
        Task.detached(priority: .utility) {
            let sc: CGImage?
            switch kind {
            case .none: sc = nil
            case .waveform: sc = p.waveform(base)
            case .parade: sc = p.parade(base)
            case .histogram: sc = p.histogram(base)
            case .vector: sc = p.vectorscope(base)
            }
            await MainActor.run { scope = sc }
        }
    }

    @ViewBuilder private func sheetView(_ which: MobileSheet) -> some View {
        let s = session.state
        switch which {
        case .guides: GuidesSheet()
        case .focus: FocusSheet(liveSharpness: liveSharpness)
        case .zoom: ZoomSheet()
        case .format: FormatSheet()
        case .settings: MobileSettingsView()
        case .shutter: MobileCandidateSheet(title: "Shutter", current: s.shutterSpeed ?? "", candidates: s.shutterSpeedCandidates) { v in Task { await session.setShutterSpeed(v) } }
        case .iris: MobileCandidateSheet(title: "Iris", current: s.fNumber ?? "", candidates: s.fNumberCandidates, format: { "F" + $0 }) { v in Task { await session.setFNumber(v) } }
        case .iso: MobileCandidateSheet(title: "EI", current: s.iso ?? "", candidates: s.isoCandidates) { v in Task { await session.setISO(v) } }
        case .fps:
            MobileCandidateSheet(title: "FPS", current: String(overlays.projectFPS), candidates: ["24", "25", "30", "48", "50", "60"], format: { $0 + ".000" }) { v in
                if let f = Int(v) { overlays.projectFPS = f }
            }
        case .ev:
            let ev = s.exposureCompensation
            let items = ev.map { e in (e.minIndex ... e.maxIndex).reversed().map { String($0) } } ?? []
            MobileCandidateSheet(title: "Exposure compensation", current: ev.map { String($0.index) } ?? "", candidates: items,
                                 format: { i in
                                     guard let e = ev else { return i }
                                     let v = Double(Int(i) ?? 0) * e.stepEV
                                     return abs(v) < 0.01 ? "0" : String(format: "%@%.1f", v > 0 ? "+" : "", v)
                                 }) { v in
                if let i = Int(v) { Task { await session.setExposureCompensation(index: i) } }
            }
        case .wb:
            // Presets first, then Kelvin in 100 K steps, as on the Mac strip.
            let modes = (s.whiteBalanceCandidates.isEmpty ? ["Auto WB", "Daylight", "Shade", "Cloudy", "Incandescent", "Flash"] : s.whiteBalanceCandidates)
                .filter { $0 != "Color Temperature" }
            let kelvin = stride(from: 2500, through: 9900, by: 100).map(String.init)
            let current = s.whiteBalanceMode == "Color Temperature" ? s.colorTemperature.map(String.init) ?? "" : (s.whiteBalanceMode ?? "")
            MobileCandidateSheet(title: "White balance", current: current, candidates: modes + kelvin, format: { Int($0) != nil ? $0 + " K" : $0 }) { v in
                if let k = Int(v) { Task { await session.setWhiteBalance(mode: "Color Temperature", colorTemp: k) } }
                else { Task { await session.setWhiteBalance(mode: v, colorTemp: nil) } }
            }
        }
    }

    private func wbValue(_ s: CameraState) -> String {
        if s.whiteBalanceMode == "Color Temperature", let k = s.colorTemperature { return "\(k)K" }
        guard let m = s.whiteBalanceMode else { return "--" }
        return m == "Auto WB" ? "AWB" : String(m.prefix(7)).uppercased()
    }

    private func duration(_ secs: Int) -> String { String(format: "%02d:%02d:%02d", secs / 3600, secs / 60 % 60, secs % 60) }
}
#endif
