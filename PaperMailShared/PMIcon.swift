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
public enum PMIcon: String, CaseIterable, Identifiable, Hashable {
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

    public var id: String { rawValue }

    public enum Style: Hashable { case line, duotone }

    /// Asset name for a style.
    public func assetName(_ style: Style = .line) -> String {
        style == .line ? "pm.\(rawValue)" : "pm.\(rawValue).duo"
    }

    /// The bare asset image, for places that only accept an `Image` (menu items). Menus show an image
    /// at its own size, so this is the icon pre-drawn at `DS.Icon.menu` to read like the SF Symbols
    /// beside it.
    public var image: Image {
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
public struct PMIconView: View {
    let icon: PMIcon
    public var size: CGFloat = DS.Icon.bar
    public var style: PMIcon.Style = .line

    public init(_ icon: PMIcon, size: CGFloat = DS.Icon.bar, style: PMIcon.Style = .line) {
        self.icon = icon
        self.size = size
        self.style = style
    }

    public var body: some View {
        image
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .offset(DS.Icon.artworkOffset(icon, size: size))
            .accessibilityHidden(true)
    }

    private var image: Image {
        switch style {
        case .line: Image(icon.assetName(.line), bundle: Bundle(for: SharedBundle.self)).renderingMode(.template)
        case .duotone: Image(icon.assetName(.duotone), bundle: Bundle(for: SharedBundle.self)).renderingMode(.original)
        }
    }
}
