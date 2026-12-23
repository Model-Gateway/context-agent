import SwiftUI
import AppKit

/// The lab's logo for a model id (models.dev), else the ✳ model glyph.
/// Used by the composer's model chip and the model picker's rows.
struct ModelLogo: View {
    @Environment(AppState.self) private var appState
    let modelId: String
    var size: CGFloat = 12
    var tint: Color = Theme.textSecondary

    var body: some View {
        let image = appState.modelInfo(modelId).flatMap { appState.modelsDev.logo(for: $0.labId) }
        LabLogo(image: image, size: size, tint: tint)
            .accessibilityHidden(true)
    }
}

/// A template logo drawn at `size`, or the ✳ glyph when there is none.
struct LabLogo: View {
    let image: NSImage?
    let size: CGFloat
    let tint: Color

    var body: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .renderingMode(.template)
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .foregroundStyle(tint)
        } else {
            Image(icon: Icons.model)
                .font(.system(size: size * 0.8, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
        }
    }
}
