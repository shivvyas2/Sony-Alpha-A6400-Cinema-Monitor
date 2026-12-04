#if !os(macOS)
import SwiftUI

/// The looks, as a row of chips over the picture. "None" is always first.
struct RecipeChips: View {
    @Environment(OverlaySettings.self) private var overlays

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip("None", id: nil)
                    ForEach(RecipeLibrary.all) { chip($0.name, id: $0.id) }
                }
                .padding(.horizontal, 10)
            }
            .onAppear { proxy.scrollTo(overlays.recipe?.id ?? "none", anchor: .center) }
        }
        .frame(height: 30)
    }

    private func chip(_ title: String, id: String?) -> some View {
        let on = overlays.recipe?.id == id
        return Button { overlays.recipeID = id } label: {
            Text(title.uppercased())
                .font(Theme.label(10)).tracking(1.0)
                .foregroundStyle(on ? Color.black : Theme.text)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(on ? Theme.accent : Color.black.opacity(0.55), in: Capsule())
                .overlay(Capsule().stroke(on ? Color.clear : Theme.panelLine, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .id(id ?? "none")
        .accessibilityLabel("Look: \(title)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
#endif
