import SwiftUI
import CinemaUI

/// The loading screen: the app's name, three status lines that report what is true on this launch
/// (camera access, the looks that loaded, the last Sony link), and a thin red line that fills once.
/// About a second, tap to skip. With Reduce Motion on it appears whole and leaves.
struct LaunchIntroView: View {
    var onFinished: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var status = InstrumentStatus(camera: .notAsked, looks: 0, lastBridge: "", lastAddress: "")
    @State private var shown = 0                   // rows visible so far
    @State private var fill: CGFloat = 0
    @State private var opacity: Double = 1
    @State private var finished = false

    private static let hairline = Color(red: 0.133, green: 0.133, blue: 0.133)
    // The app's theme colours (CinemaUI keeps its Theme to itself).
    private static let text = Color(red: 0.95, green: 0.95, blue: 0.95)
    private static let dim = Color(red: 0.58, green: 0.60, blue: 0.62)
    private static let rec = Color(red: 0.90, green: 0.13, blue: 0.16)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                Text("CINEMA HUD")
                    .font(.system(size: 11, weight: .bold)).tracking(4.6)
                    .foregroundStyle(Self.text)
                    .padding(.top, 60)
                Spacer(minLength: 20)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(status.rows.enumerated()), id: \.element.id) { i, row in
                        VStack(spacing: 0) {
                            Rectangle().fill(Self.hairline).frame(height: 1)
                            HStack {
                                Text(row.label).foregroundStyle(Self.dim)
                                Spacer(minLength: 12)
                                Text(row.value).fontWeight(.semibold).foregroundStyle(Self.text).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .font(.system(size: 10)).monospacedDigit().tracking(1.4)
                            .padding(.vertical, 11)
                        }
                        .opacity(i < shown ? 1 : 0)
                    }
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Self.hairline)
                        GeometryReader { g in Rectangle().fill(Self.rec).frame(width: g.size.width * fill) }
                    }
                    .frame(height: 1)
                    .padding(.top, 20)
                }
                .frame(maxWidth: 420, alignment: .leading)
                .padding(.bottom, 60)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .opacity(opacity)
        .contentShape(Rectangle())
        .onTapGesture { finish(fade: 0.2) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CinemaHUD is starting")
        .task { await run() }
    }

    private func run() async {
        let d = UserDefaults.standard
        status = InstrumentStatus(camera: CameraAccess.current(), looks: RecipeLibrary.all.count,
                                  lastBridge: d.string(forKey: "lastBridge") ?? "", lastAddress: d.string(forKey: "lastAddress") ?? "")
        if reduceMotion {
            shown = status.rows.count; fill = 1
            try? await Task.sleep(for: .milliseconds(700))
            finish(fade: 0)
            return
        }
        withAnimation(.linear(duration: 0.55)) { fill = 1 }
        for (i, at) in [0.10, 0.24, 0.38].enumerated() {
            try? await Task.sleep(for: .milliseconds(i == 0 ? 100 : Int((at - [0.10, 0.24, 0.38][i - 1]) * 1000)))
            withAnimation(.easeOut(duration: 0.12)) { shown = i + 1 }
        }
        try? await Task.sleep(for: .milliseconds(370))     // to 0.75 s
        finish(fade: 0.3)
    }

    private func finish(fade: Double) {
        guard !finished else { return }
        finished = true
        guard fade > 0 else { onFinished(); return }
        withAnimation(.easeOut(duration: fade)) { opacity = 0 }
        Task { try? await Task.sleep(for: .seconds(fade)); onFinished() }
    }
}
