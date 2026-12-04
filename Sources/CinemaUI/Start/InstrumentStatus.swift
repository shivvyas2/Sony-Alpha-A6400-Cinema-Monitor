import Foundation

/// The three lines of the loading screen. Each reports something true about this launch.
public struct InstrumentStatus: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public let label: String
        public let value: String
        public var id: String { label }
    }

    public let rows: [Row]

    /// `looks`: how many recipes loaded.
    public init(camera: CameraAccess, looks: Int, lastBridge: String, lastAddress: String) {
        let cameraText: String
        switch camera {
        case .ready: cameraText = "READY"
        case .notAsked: cameraText = "ASK ON FIRST USE"
        case .denied: cameraText = "OFF IN SETTINGS"
        }
        let link: String
        if let host = Self.host(ofBridge: lastBridge) { link = "LAST · \(host)" }
        else if !lastAddress.isEmpty { link = "LAST · \(lastAddress)" }
        else { link = "STANDBY" }
        rows = [Row(label: "CAMERA", value: cameraText), Row(label: "LOOKS", value: looks > 0 ? "\(looks) LOADED" : "NONE"), Row(label: "SONY LINK", value: link)]
    }

    /// "http://shivs-mac.local:8899" → "shivs-mac".
    static func host(ofBridge text: String) -> String? {
        guard !text.isEmpty else { return nil }
        var host = URL(string: text)?.host ?? text
        if host.hasSuffix(".local") { host.removeLast(6) }
        return host.isEmpty ? nil : host
    }
}
