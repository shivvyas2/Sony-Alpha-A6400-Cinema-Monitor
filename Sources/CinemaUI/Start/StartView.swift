import SwiftUI
import SonyCameraKit
#if os(iOS)
import UIKit
#endif

/// The first screen: one live colour field split in two. One half shoots with this device's own
/// camera, the other connects to a Sony camera. Touching the field ripples it; a tap chooses.
public struct StartView: View {
    private let deviceName: String
    private let message: String?
    private let onDevice: () async -> Void
    private let onSony: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ripples = SpectrumRipples()
    @State private var clock = SpectrumClock()
    @State private var touching = false
    @State private var opening = false
    @State private var cameraDenied = false
    @State private var choosing = false

    /// `message`: why the last attempt to open the camera failed, if it did.
    public init(deviceName: String, message: String? = nil, onDevice: @escaping () async -> Void, onSony: @escaping () -> Void) {
        self.deviceName = deviceName; self.message = message; self.onDevice = onDevice; self.onSony = onSony
    }

    private static let ink = Color(red: 0.04, green: 0.04, blue: 0.045)

    public var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let layout = StartLayout(size: size)
            ZStack(alignment: .topLeading) {
                Color.black
                SpectrumFieldView(ripples: ripples, still: reduceMotion, clock: clock)
                    .allowsHitTesting(false)      // touches belong to the screen, not the drawing surface
                seam(layout)
                label(.device, layout: layout, safe: geo.safeAreaInsets)
                label(.sony, layout: layout, safe: geo.safeAreaInsets)
                if let message { failure(message, safe: geo.safeAreaInsets) }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(touch(layout))
            .overlay { accessibilityButtons(layout) }
        }
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        .onAppear { cameraDenied = false; choosing = false; opening = false; touching = false }
    }

    // MARK: Pieces

    private func seam(_ layout: StartLayout) -> some View {
        ZStack {
            Group {
                if layout.axis == .stacked { Rectangle().frame(width: layout.size.width, height: StartLayout.seam) }
                else { Rectangle().frame(width: StartLayout.seam, height: layout.size.height) }
            }
            .foregroundStyle(.black)
            Text("CINEMA HUD")
                .font(.system(size: 11, weight: .bold)).tracking(4.6)
                .foregroundStyle(Theme.text)
                .padding(.leading, 10.6).padding(.trailing, 6).padding(.vertical, 3)
                .background(Color.black)
                .fixedSize()
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func label(_ region: StartRegion, layout: StartLayout, safe: EdgeInsets) -> some View {
        let large = layout.size.width > 700
        let frame = layout.frame(of: region)
        let trailing = layout.axis == .sideBySide && region == .sony
        let top = layout.axis == .stacked && region == .device
        // 24 pt inside the field's edge, and clear of the sensor housing and the home indicator.
        let side = StartLayout.inset + 24
        let insets = EdgeInsets(top: max(safe.top, StartLayout.inset) + 24, leading: max(safe.leading + 12, side),
                                bottom: max(safe.bottom, StartLayout.inset) + 24, trailing: max(safe.trailing + 12, side))
        return VStack(alignment: trailing ? .trailing : .leading, spacing: 3) {
            Text(region == .device ? deviceName.uppercased() : "SONY CAMERA")
                .font(.system(size: large ? 26 : 20, weight: .bold)).tracking(0.8)
            if region == .device, cameraDenied {
                Text("Camera access is off for CinemaHUD.").font(.system(size: large ? 14 : 11.5))
                #if os(iOS)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .font(.system(size: large ? 14 : 12, weight: .semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Self.ink, in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(Theme.text)
                .padding(.top, 4)
                #endif
            } else {
                Text(region == .device ? (opening ? "Opening camera…" : "Shoot with the built-in camera") : "Mac Bridge or Wi-Fi")
                    .font(.system(size: large ? 14 : 11.5)).opacity(0.82)
            }
        }
        .foregroundStyle(Self.ink)
        .padding(8)
        .background(Color.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 6))
        .padding(insets)
        .frame(width: frame.width, height: frame.height,
               alignment: Alignment(horizontal: trailing ? .trailing : .leading, vertical: top ? .top : .bottom))
        .offset(x: frame.minX, y: frame.minY)
        .accessibilityHidden(!(region == .device && cameraDenied))
    }

    private func failure(_ text: String, safe: EdgeInsets) -> some View {
        Text(text)
            .font(Theme.mono(11)).foregroundStyle(Theme.warn)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, max(safe.top, StartLayout.inset) + 8).padding(.horizontal, 40)
            .allowsHitTesting(false)
    }

    private func accessibilityButtons(_ layout: StartLayout) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach([StartRegion.device, .sony], id: \.self) { region in
                let f = layout.frame(of: region)
                Color.clear
                    .frame(width: f.width, height: f.height)
                    .offset(x: f.minX, y: f.minY)
                    .accessibilityElement()
                    .accessibilityLabel(region == .device ? "\(deviceName). Shoot with the built-in camera" : "Sony camera. Mac Bridge or Wi-Fi")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { choose(region) }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    // MARK: Touch

    private func touch(_ layout: StartLayout) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                let unit = CGPoint(x: g.location.x / max(1, layout.size.width), y: g.location.y / max(1, layout.size.height))
                if !touching {
                    touching = true
                    if !reduceMotion { ripples.touchDown(at: unit, time: clock.now) }
                } else if !reduceMotion {
                    ripples.touchMoved(to: unit, time: clock.now)
                }
            }
            .onEnded { g in
                touching = false
                let start = g.startLocation
                guard hypot(g.location.x - start.x, g.location.y - start.y) < 20,
                      let region = layout.region(at: g.location), region == layout.region(at: start) else { return }
                choose(region, after: reduceMotion ? 0 : 0.35)     // a beat, so the ripple is seen leaving
            }
    }

    private func choose(_ region: StartRegion, after delay: Double = 0) {
        guard !choosing else { return }
        choosing = true
        Task { @MainActor in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            switch StartChoice.outcome(region: region, access: CameraAccess.current()) {
            case .openSony: onSony()
            case .openCamera: opening = true; await onDevice(); opening = false
            case .askThenOpenCamera:
                if await CameraAccess.request() == .ready { opening = true; await onDevice(); opening = false } else { cameraDenied = true }
            case .showCameraDenied: cameraDenied = true
            }
            choosing = false
        }
    }
}
