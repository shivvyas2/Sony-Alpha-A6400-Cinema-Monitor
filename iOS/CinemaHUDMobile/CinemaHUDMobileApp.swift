import SwiftUI
import SonyCameraKit
import CinemaUI
import DuoKit

@main
struct CinemaHUDMobileApp: App {
    @State private var session = CameraSession()
    @State private var overlays = OverlaySettings()
    @State private var saver = PhotoSaver()

    var body: some Scene {
        WindowGroup {
            MobileRootView()
                .environment(session)
                .environment(overlays)
                .environment(saver)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
                .duoReady(sidebar: false)
                .duoSimulate(Self.simulatedDuoPosture)
        }
    }
}

extension CinemaHUDMobileApp {
    /// Screenshots and previews: CINEMAHUD_DUO=closed|open|book|tent fakes an iPhone Duo posture (Debug only).
    static var simulatedDuoPosture: DuoSimulation? {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["CINEMAHUD_DUO"] {
        case "closed": return .closed
        case "open": return .open
        case "book": return .book
        case "tent": return .tent
        default: return nil
        }
        #else
        return nil
        #endif
    }
}

/// Routes between the connect screen and the monitor / photo views; follows the camera's dial like the Mac app.
struct MobileRootView: View {
    @Environment(CameraSession.self) private var session
    @Environment(OverlaySettings.self) private var overlays
    @Environment(PhotoSaver.self) private var saver
    @State private var showIntro = ProcessInfo.processInfo.environment["CINEMAHUD_NO_INTRO"] == nil
    /// The Sony panels are a second screen behind the start screen. CINEMAHUD_START=sony opens on them.
    @State private var showSony = ProcessInfo.processInfo.environment["CINEMAHUD_START"] == "sony"
    /// Set while the last thing tried was this device's camera, so a failure is reported on the start screen.
    @State private var triedPhone = false

    private var deviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "This iPad" : "This iPhone" }
    private var phoneFailure: String? {
        if triedPhone, case .failed(let why) = session.phase { return why }
        return nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Group {
                if session.phase.isConnected {
                    MobileCameraView()
                } else if showSony {
                    // Looking for a Mac on the network starts only here, so the Local Network question waits for this choice.
                    SonyConnectScreen { showSony = false }
                } else {
                    StartView(deviceName: deviceName, message: phoneFailure,
                              onDevice: { triedPhone = true; await session.connectPhone(name: deviceName) },
                              onSony: { triedPhone = false; withAnimation(.easeInOut(duration: 0.3)) { showSony = true } })
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.985)))
            .animation(.easeInOut(duration: 0.5), value: session.phase.isConnected)
            if showIntro {
                LaunchIntroView { withAnimation(.easeOut(duration: 0.3)) { showIntro = false } }
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .ignoresSafeArea(edges: .bottom)
        // A locked phone drops the camera and stops receiving photos.
        .onChange(of: session.phase.isConnected, initial: true) { _, live in UIApplication.shared.isIdleTimerDisabled = live }
        .onChange(of: session.captures) { _, shots in saver.sync(shots, skipping: session.earlierImageIDs) }
        // The chosen look is saved into the photos this device's own camera takes.
        .onChange(of: overlays.recipeID, initial: true) { _, _ in
            if let recipe = overlays.recipe { session.phonePhotoFilter = { RecipeRenderer.render(jpeg: $0, recipe: recipe) } }
            else { session.phonePhotoFilter = nil }
            // With RAW on, the picture is developed from the RAW and the look goes over that.
            let recipe = overlays.recipe
            session.phoneRawFinisher = { RawDeveloper.render(raw: $0, recipe: recipe) }
        }
        .onChange(of: session.transport) { _, t in
            // After a session ends, come back to where it was started from.
            if let t { showSony = t != .phone }
        }
        .onChange(of: session.state.shootMode, initial: true) { _, dial in overlays.modeResolver.dial(dial) }
        .task {
            #if DEBUG
            if let ov = ProcessInfo.processInfo.environment["CINEMAHUD_OVERLAYS"] { overlays.applyDevFlags(ov) }
            #endif
            // Simulator convenience: CINEMAHUD_ADDRESS=127.0.0.1:8080 auto-connects to tools/camerasim.py on the Mac.
            if ProcessInfo.processInfo.environment["CINEMAHUD_PHONE"] != nil, session.phase == .idle {
                triedPhone = true
                await session.connectPhone(name: deviceName)
            } else if let addr = ProcessInfo.processInfo.environment["CINEMAHUD_ADDRESS"], session.phase == .idle {
                showSony = true
                await session.connect(toAddress: addr)
            } else if let b = ProcessInfo.processInfo.environment["CINEMAHUD_BRIDGE"], let url = URL(string: b), session.phase == .idle {
                showSony = true
                await session.connectBridge(url: url)
            }
        }
    }
}
