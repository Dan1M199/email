import SwiftUI
import UIKit

/// Settings → Appearance (C2.3). Persisted and applied app-wide to the window's interface style.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, day, night

    static let storageKey = "appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .day: "Day"
        case .night: "Night"
        }
    }

    private var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .day: .light
        case .night: .dark
        }
    }

    /// Applies the appearance to every window. Setting the window style (instead of
    /// `.preferredColorScheme`) reliably returns to System after Night, and covers sheets too.
    func apply() {
        // The long-press alert preview (content extension) follows the same choice.
        Envelope.defaults?.set(rawValue, forKey: Self.storageKey)
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = interfaceStyle
            }
        }
    }
}
