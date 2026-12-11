import SwiftUI
import UIKit

// MARK: - Paper Mail icons (B3)

/// The Paper Mail icon set: 24 pt grid, 2 pt stroke. Each key has a line asset (`pm.<key>`, template)
/// and a duotone asset (`pm.<key>.duo`, original, day and night). Generated from
/// `Design/Paper-Mail-Icons` by `Scripts/import_icons.py`.
///
/// Line is the default. Duotone is for selected / active states only (the active tab, the filter
/// button with filters on, the current switcher row, a selected compose-toolbar button) and for
/// illustrations. Never mix the two inside one control.
enum PMIcon: String, CaseIterable, Identifiable, Hashable {
    // Navigate
    case inbox, ask, later, today, compose, filter, accounts, person, settings
    // Mail actions
    case archive, delete, unread, read, pin, snooze, move, unsubscribe
    case reply, replyall, forward, send, undo, junk, mute, block, more
    // Compose
    case attach, camera, photos, scan, file, format, link, signature
    // AI
    case aiwrite, sparkle, summary, drop, cleanup
    // Categories
    case needsreply, people, bills, newsletter, promos, travel, package, vip
    // System
    case bell, remind, sync, offline, lock, check

    var id: String { rawValue }

    enum Style: Hashable { case line, duotone }

    /// Asset name for a style.
    func assetName(_ style: Style = .line) -> String {
        style == .line ? "pm.\(rawValue)" : "pm.\(rawValue).duo"
    }

    /// The bare asset image, for places that only accept an `Image` (menu items). Menus show an image
    /// at its own size, so this is the icon pre-drawn at `DS.Icon.menu` to read like the SF Symbols
    /// beside it.
    var image: Image {
        if let cached = Self.menuImages[self] { return Image(uiImage: cached) }
        guard let source = UIImage(named: assetName(.line)) else { return Image(assetName(.line)).renderingMode(.template) }
        let size = CGSize(width: DS.Icon.menu, height: DS.Icon.menu)
        let drawn = UIGraphicsImageRenderer(size: size)
            .image { _ in source.draw(in: CGRect(origin: .zero, size: size)) }
            .withRenderingMode(.alwaysTemplate)
        Self.menuImages[self] = drawn
        return Image(uiImage: drawn)
    }

    private static var menuImages: [PMIcon: UIImage] = [:]
}

/// One Paper Mail icon at a size. Line takes the foreground style from its environment; duotone
/// keeps its own day / night colors. Hidden from VoiceOver: the control around it carries the label.
struct PMIconView: View {
    let icon: PMIcon
    var size: CGFloat = DS.Icon.bar
    var style: PMIcon.Style = .line

    init(_ icon: PMIcon, size: CGFloat = DS.Icon.bar, style: PMIcon.Style = .line) {
        self.icon = icon
        self.size = size
        self.style = style
    }

    var body: some View {
        image
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var image: Image {
        switch style {
        case .line: Image(icon.assetName(.line)).renderingMode(.template)
        case .duotone: Image(icon.assetName(.duotone)).renderingMode(.original)
        }
    }
}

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
