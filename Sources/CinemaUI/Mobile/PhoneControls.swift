#if !os(macOS)
import SwiftUI
import SonyCameraKit

/// The controls of this device's own camera, made to be handled like a camera's: a mode switch that
/// is always in view, lens buttons on the picture, and a dial that slides under the thumb.

/// Which value the dial under the picture is setting.
enum PhoneDial: String, Identifiable {
    case shutter, iso, ev, wb, focus
    var id: String { rawValue }
}

enum PhoneSettingID {
    static let lens = "phone.camera"
    static let exposure = "phone.exposure"
}

/// AUTO | MANUAL. Auto hands exposure, white balance and focus back to the camera; Manual holds
/// shutter and ISO where they are until they are moved by hand.
struct ExposureModeSwitch: View {
    @Environment(CameraSession.self) private var session
    /// Stacked A / M, for the narrow column beside a landscape picture.
    var compact = false

    private var manual: Bool { session.state.exposureMode == PhoneCameraModel.manual }

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 2) { segment("A", on: !manual, auto: true); segment("M", on: manual, auto: false) }
            } else {
                HStack(spacing: 2) { segment("AUTO", on: !manual, auto: true); segment("MANUAL", on: manual, auto: false) }
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: compact ? 12 : 18))
        .sensoryFeedback(.selection, trigger: manual)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Exposure mode")
    }

    private func segment(_ title: String, on: Bool, auto: Bool) -> some View {
        Button { choose(auto: auto) } label: {
            Text(title).font(Theme.label(compact ? 13 : 11)).tracking(compact ? 0 : 1.2)
                .foregroundStyle(on ? Color.black : Theme.text)
                .frame(width: compact ? 34 : nil, height: compact ? 30 : 28)
                .padding(.horizontal, compact ? 0 : 12)
                .background(on ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: compact ? 9 : 15))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(auto ? "Auto" : "Manual")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func choose(auto: Bool) {
        Task {
            if auto {
                await session.setSetting(PhoneSettingID.exposure, PhoneCameraModel.auto)
                if session.state.whiteBalanceMode != PhoneCameraModel.autoWB { await session.setWhiteBalance(mode: PhoneCameraModel.autoWB, colorTemp: nil) }
                if session.state.focusMode != PhoneCameraModel.continuousAF { await session.setFocusMode(PhoneCameraModel.continuousAF) }
            } else {
                await session.setSetting(PhoneSettingID.exposure, PhoneCameraModel.manual)
            }
        }
    }
}

/// 0.5 · 1× · 2 · 3 on the picture, as on the system camera, with the front camera beside them.
/// The lit one shows the real reach while pinching.
struct ZoomPills: View {
    @Environment(CameraSession.self) private var session

    private var setting: CameraSetting? { session.settings.first { $0.id == PhoneSettingID.lens } }

    var body: some View {
        let lens = setting?.current ?? ""
        let candidates = setting?.candidates ?? []
        let stops = ZoomStop.stops(lenses: candidates)
        let zoom = session.state.zoomFactor ?? 1
        let active = ZoomStop.active(in: stops, lens: lens, zoom: zoom)
        let front = candidates.first { ZoomStop.base(ofLens: $0) == nil }
        HStack(spacing: 10) {
            if !stops.isEmpty {
                HStack(spacing: 4) {
                    ForEach(stops) { stop in
                        let on = stop == active
                        Button { go(to: stop, from: lens) } label: {
                            Text(on ? PhoneExposure.zoomLabel(stop.base * zoom) : PhoneExposure.zoomLabel(stop.reach).replacingOccurrences(of: "×", with: ""))
                                .font(.system(size: on ? 13 : 12, weight: .bold, design: .rounded)).monospacedDigit()
                                .foregroundStyle(on ? Theme.accent : Theme.text)
                                .frame(width: on ? 44 : 34, height: on ? 44 : 34)
                                .background(Color.black.opacity(on ? 0.7 : 0.5), in: Circle())
                                .frame(height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Zoom \(PhoneExposure.zoomLabel(stop.reach))")
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 5)
                .background(Color.black.opacity(0.28), in: Capsule())
                .animation(.easeOut(duration: 0.15), value: active)
            }
            if let front, let back = stops.first(where: { abs($0.reach - 1) < 0.01 }) ?? stops.first {
                let isFront = lens == front
                Button {
                    Task { await session.setSetting(PhoneSettingID.lens, isFront ? back.lens : front) }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isFront ? Color.black : Theme.text)
                        .frame(width: 38, height: 38)
                        .background(isFront ? Theme.accent : Color.black.opacity(0.5), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFront ? "Switch to back camera" : "Switch to front camera")
            }
        }
        .sensoryFeedback(.selection, trigger: active)
    }

    private func go(to stop: ZoomStop, from lens: String) {
        Task {
            if stop.lens != lens { await session.setSetting(PhoneSettingID.lens, stop.lens) }
            await session.setZoom(factor: stop.zoom)
        }
    }
}

/// A ruler of values that slides under a fixed needle: whatever sits under the needle is set.
struct ValueDial: View {
    let items: [String]
    let selected: String
    var format: (String) -> String = { $0 }
    /// Said above the ruler, e.g. that sliding takes over from Auto.
    var caption: String?
    let onPick: (String) -> Void

    @State private var position: String?
    /// While the thumb is moving the ruler, the camera's own reports do not pull it back.
    @State private var pickedAt = Date.distantPast
    private let cell: CGFloat = 58

    var body: some View {
        VStack(spacing: 2) {
            if let caption {
                Text(caption).font(Theme.label(9)).tracking(1.2).foregroundStyle(Theme.accent)
            }
            GeometryReader { geo in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(items, id: \.self) { item in
                            let on = item == position
                            VStack(spacing: 4) {
                                HStack(spacing: 0) {
                                    ForEach(0 ..< 5, id: \.self) { i in
                                        Rectangle().fill(Color.white.opacity(i == 2 ? 0.85 : 0.3)).frame(width: 1, height: i == 2 ? 14 : 7)
                                            .frame(maxWidth: .infinity)
                                    }
                                }
                                .frame(height: 14, alignment: .top)
                                Text(format(item)).font(Theme.strip(on ? 15 : 12)).monospacedDigit()
                                    .foregroundStyle(on ? Theme.accent : Theme.text.opacity(0.75))
                                    .lineLimit(1).minimumScaleFactor(0.6)
                            }
                            .frame(width: cell, height: 44)
                            .contentShape(Rectangle())
                            .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { position = item } }
                            .id(item)
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, max(0, (geo.size.width - cell) / 2), for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $position, anchor: .center)
            }
            .frame(height: 44)
            .overlay(alignment: .top) {
                // The needle.
                VStack(spacing: 0) {
                    Image(systemName: "arrowtriangle.down.fill").font(.system(size: 7)).foregroundStyle(Theme.accent)
                    Rectangle().fill(Theme.accent).frame(width: 2, height: 16)
                }
                .offset(y: -7).allowsHitTesting(false)
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                         .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
        }
        .padding(.top, 8).padding(.bottom, 2)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .sensoryFeedback(.selection, trigger: position)
        .onAppear { position = items.contains(selected) ? selected : items.first }
        .onChange(of: selected) { _, new in
            guard Date().timeIntervalSince(pickedAt) > 0.7, position != new, items.contains(new) else { return }
            position = new
        }
        .onChange(of: position) { _, new in
            guard let new, new != selected else { return }
            pickedAt = Date()
            onPick(new)
        }
        .accessibilityElement()
        .accessibilityValue(format(selected))
        .accessibilityAdjustableAction { direction in
            guard let i = items.firstIndex(of: position ?? selected) else { return }
            let j = direction == .increment ? i + 1 : i - 1
            if items.indices.contains(j) { position = items[j] }
        }
    }
}

/// Focus as a lens ring: AF hands it to the camera, turning the ring takes it by hand.
struct FocusWheel: View {
    @Environment(CameraSession.self) private var session
    @State private var last: CGFloat = 0
    @State private var turn: CGFloat = 0
    @State private var base: CGFloat = 0
    @State private var clicks = 0

    var body: some View {
        let manual = session.state.focusMode == PhoneCameraModel.manualFocus
        let canManual = session.state.focusModeCandidates.contains(PhoneCameraModel.manualFocus)
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                mode("AF", on: !manual) { Task { await session.setFocusMode(PhoneCameraModel.continuousAF) } }
                mode("MF", on: manual) { Task { await session.setFocusMode(PhoneCameraModel.manualFocus) } }.disabled(!canManual).opacity(canManual ? 1 : 0.35)
            }
            .padding(3).background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            ZStack {
                GeometryReader { geo in
                    let gap: CGFloat = 12
                    let count = Int(geo.size.width / gap) + 3
                    let shift = turn.truncatingRemainder(dividingBy: gap * 5)
                    HStack(spacing: 0) {
                        ForEach(0 ..< count + 5, id: \.self) { i in
                            Rectangle().fill(Color.white.opacity(i % 5 == 0 ? 0.8 : 0.3)).frame(width: 1, height: i % 5 == 0 ? 20 : 10).frame(width: gap)
                        }
                    }
                    .offset(x: shift - gap * 5)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                    .clipped()
                }
                HStack {
                    Image(systemName: "camera.macro").font(.system(size: 11))
                    Spacer()
                    Image(systemName: "mountain.2").font(.system(size: 11))
                }
                .foregroundStyle(Theme.dim).padding(.horizontal, 6).offset(y: 15)
            }
            .frame(height: 44)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.15),
                                         .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2).onChanged { g in
                guard canManual else { return }
                let x = g.translation.width
                turn = base + x
                // A fiftieth of the lens's travel for every 8 points: slow enough to land on an eyelash.
                let steps = Int(((x - last) / 8).rounded(.towardZero))
                if steps != 0 {
                    last += CGFloat(steps) * 8
                    clicks += 1
                    Task { await session.focusDrive(steps) }
                }
            }.onEnded { _ in base = turn; last = 0 })
            .sensoryFeedback(.selection, trigger: clicks)
            .accessibilityLabel("Focus ring")
            .accessibilityAdjustableAction { d in Task { await session.focusDrive(d == .increment ? 2 : -2) } }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
    }

    private func mode(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.label(12)).foregroundStyle(on ? Color.black : Theme.text)
                .frame(width: 38, height: 32)
                .background(on ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One value in the row under the picture. Tapping it brings its dial up; the lit one is being set.
struct PhoneReadout: View {
    let label: String
    let value: String
    var tint: Color = Theme.text
    var active = false
    var dimmed = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(label).font(Theme.label(9)).tracking(0.8).foregroundStyle(active ? Theme.accent : Theme.dim).lineLimit(1).minimumScaleFactor(0.7)
                Text(value).font(Theme.strip(MobileMetrics.isPad ? 20 : 17)).foregroundStyle(dimmed ? Theme.faint : tint).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, minHeight: MobileMetrics.target)
            .background(active ? Color.white.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) \(value)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
#endif
