import SwiftUI

/// The actions a swipe slot can hold (C4.2). The single source for each action's color, icon and
/// label, read by swipe rows, Settings → Swipe actions and the long-press menu.
enum SwipeAction: String, CaseIterable, Identifiable {
    case delete, archive
    /// Raw value kept as "read" so slots saved before the rename still load.
    case toggleRead = "read"
    case pin, snooze, move, unsubscribe

    var id: String { rawValue }

    var fill: Color {
        switch self {
        case .delete: DS.Color.swipeDelete
        case .archive: DS.Color.swipeArchive
        case .toggleRead: DS.Color.swipeRead
        case .pin: DS.Color.swipePin
        case .snooze: DS.Color.swipeSnooze
        case .move: DS.Color.swipeMove
        case .unsubscribe: DS.Color.swipeUnsubscribe
        }
    }

    /// Label and icon color on `fill`.
    var textColor: Color {
        switch self {
        case .delete: DS.Color.onSwipeDelete
        case .archive: DS.Color.onSwipeArchive
        case .toggleRead: DS.Color.onSwipeRead
        case .pin: DS.Color.onSwipePin
        case .snooze: DS.Color.onSwipeSnooze
        case .move: DS.Color.onSwipeMove
        case .unsubscribe: DS.Color.onSwipeUnsubscribe
        }
    }

    /// Icon when no message is in context (Settings).
    var icon: String {
        switch self {
        case .delete: "trash"
        case .archive: "archivebox"
        case .toggleRead: "envelope.badge"
        case .pin: "star"
        case .snooze: "clock"
        case .move: "folder"
        case .unsubscribe: "nosign"
        }
    }

    /// Label when no message is in context (Settings).
    var label: String {
        switch self {
        case .delete: "Delete"
        case .archive: "Archive"
        case .toggleRead: "Read / Unread"
        case .pin: "Pin"
        case .snooze: "Snooze"
        case .move: "Move"
        case .unsubscribe: "Unsubscribe"
        }
    }

    /// Icon for a specific message: toggles name what the action will do.
    func icon(for mail: Mail) -> String {
        switch self {
        case .toggleRead: mail.isUnread ? "envelope.open" : "envelope.badge"
        default: icon
        }
    }

    /// Label for a specific message: "Read" on unread mail, "Unread" on read mail; "Pin" / "Unpin".
    func label(for mail: Mail) -> String {
        switch self {
        case .toggleRead: mail.isUnread ? "Read" : "Unread"
        case .pin: mail.isPinned ? "Unpin" : "Pin"
        default: label
        }
    }

    /// True when running the action takes the row out of the list (it slides out on commit).
    var removesRow: Bool {
        switch self {
        case .delete, .archive, .unsubscribe: true
        case .toggleRead, .pin, .snooze, .move: false
        }
    }

    // Default slots. Left (trailing): Archive (full swipe), Snooze, Move.
    // Right (leading): Read/Unread (full swipe), Pin. Delete and Unsubscribe are opt-in in Settings.
    static let defaultLeft = SwipeAction.archive
    static let defaultLeftShort = SwipeAction.snooze
    static let defaultLeftShort2 = SwipeAction.move
    static let defaultRight = SwipeAction.toggleRead
    static let defaultRightShort = SwipeAction.pin
}
