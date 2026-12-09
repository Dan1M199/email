import SwiftUI

extension View {
    /// Wraps a component for previews and the Components screen: registers fonts
    /// and places it on the `bg` surface with the standard screen inset.
    func dsPreviewSurface() -> some View {
        DS.Font.registerFonts()
        return self
            .padding(DS.Space.screenH)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DS.Color.bg)
            .foregroundStyle(DS.Color.ink)
    }
}
