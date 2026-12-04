import Foundation
#if os(iOS)
import AVFoundation
#endif

/// Whether the app may use this device's camera.
public enum CameraAccess: Sendable, Equatable {
    case ready, notAsked, denied

    public static func current() -> CameraAccess {
        #if os(iOS)
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .ready
        case .notDetermined: return .notAsked
        default: return .denied          // denied, or restricted by a parent or a profile
        }
        #else
        return .denied
        #endif
    }

    /// Shows the system's question if it has not been asked yet.
    public static func request() async -> CameraAccess {
        #if os(iOS)
        if current() == .notAsked { _ = await AVCaptureDevice.requestAccess(for: .video) }
        #endif
        return current()
    }
}

/// What a tap on the start screen leads to.
public enum StartChoice {
    public enum Outcome: Sendable, Equatable { case openCamera, askThenOpenCamera, showCameraDenied, openSony }

    public static func outcome(region: StartRegion, access: CameraAccess) -> Outcome {
        switch (region, access) {
        case (.sony, _): return .openSony
        case (.device, .ready): return .openCamera
        case (.device, .notAsked): return .askThenOpenCamera
        case (.device, .denied): return .showCameraDenied
        }
    }
}
