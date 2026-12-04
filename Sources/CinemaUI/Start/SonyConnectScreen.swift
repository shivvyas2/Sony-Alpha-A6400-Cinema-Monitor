import SwiftUI

/// The Sony half of the start screen: the Mac Bridge and Wi-Fi panels, with a way back.
public struct SonyConnectScreen: View {
    private let onBack: () -> Void
    public init(onBack: @escaping () -> Void) { self.onBack = onBack }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            ConnectView()
            Button(action: onBack) {
                Text("‹ BACK")
                    .font(Theme.label(11)).tracking(1.4)
                    .foregroundStyle(Theme.dim)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 8).padding(.top, 6)
            .accessibilityLabel("Back to the start screen")
        }
    }
}
