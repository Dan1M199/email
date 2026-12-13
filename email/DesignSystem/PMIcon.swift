import SwiftUI
import UIKit

// MARK: - Glyph

/// An icon that is either a Paper Mail icon or one of the SF Symbols B3 keeps (chevrons, xmark, plus,
/// minus, the selection tick, the Morning Drop arrows, and symbols the set has no match for).
/// Models that hand an icon to a view (`SwipeAction`, `FolderAction`, mailbox roles) carry this.
enum Glyph: Hashable {
    case pm(PMIcon)
    case sf(String)
}

/// Draws a `Glyph` at a size. SF Symbols take `weight`; Paper Mail icons are drawn at a 2 pt stroke.
/// `pmSize` sizes a Paper Mail icon separately where it has to read like an SF Symbol at `size`.
struct GlyphView: View {
    let glyph: Glyph
    var size: CGFloat
    var pmSize: CGFloat?
    var weight: Font.Weight = .semibold
    var style: PMIcon.Style = .line

    init(_ glyph: Glyph, size: CGFloat, pmSize: CGFloat? = nil, weight: Font.Weight = .semibold, style: PMIcon.Style = .line) {
        self.glyph = glyph
        self.size = size
        self.pmSize = pmSize
        self.weight = weight
        self.style = style
    }

    var body: some View {
        switch glyph {
        case .pm(let icon):
            PMIconView(icon, size: pmSize ?? size, style: style)
        case .sf(let name):
            Image(systemName: name)
                .font(.system(size: size, weight: weight))
                .accessibilityHidden(true)
        }
    }
}

extension Glyph {
    /// The bare image, for menu items.
    var image: Image {
        switch self {
        case .pm(let icon): icon.image
        case .sf(let name): Image(systemName: name)
        }
    }
}

// MARK: - Labels

extension Label where Title == Text, Icon == Image {
    /// A menu / row label with a Paper Mail icon: text and icon still read as one item in VoiceOver.
    init(_ title: LocalizedStringKey, pm icon: PMIcon) {
        self.init { Text(title) } icon: { icon.image }
    }

    init<S: StringProtocol>(_ title: S, pm icon: PMIcon) {
        self.init { Text(title) } icon: { icon.image }
    }

    init(_ title: LocalizedStringKey, glyph: Glyph) {
        self.init { Text(title) } icon: { glyph.image }
    }

    init<S: StringProtocol>(_ title: S, glyph: Glyph) {
        self.init { Text(title) } icon: { glyph.image }
    }
}
