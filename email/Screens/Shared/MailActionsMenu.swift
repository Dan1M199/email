import SwiftUI

/// The long-press menu for a message (C4.3). Shared by list rows and the Message view's More button,
/// so both always offer the same actions with the same names.
struct MailActionsMenu: View {
    let mail: Mail
    /// The list the message belongs to (for opening and replying).
    let context: [String]
    /// "Open" is only offered from lists.
    var showsOpen = true
    /// Multi-select entry; nil hides "Select".
    var onSelect: (() -> Void)?
    /// Overrides Reply (the Message view replies in the compose sheet).
    var onReply: (() -> Void)?

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mailFolder) private var folder

    private var actions: MailActions {
        MailActions(store: store, undo: undo, router: router, reduceMotion: reduceMotion, folder: folder)
    }

    var body: some View {
        let id = mail.id
        if showsOpen {
            Button("Open", systemImage: "envelope.open") {
                router.openMessage(id, in: context, folder: folder)
            }
        }
        ControlGroup {
            Button("Reply", systemImage: "arrowshape.turn.up.left") {
                if let onReply { onReply() } else { actions.reply(to: mail, in: context) }
            }
            Button("Forward", systemImage: "arrowshape.turn.up.right") { actions.forward(mail) }
        }
        ControlGroup {
            if let archive = folder.archiveAction(for: mail) {
                Button(archive.title, systemImage: archive.systemImage) { actions.perform(archive, on: [id]) }
            }
            if let delete = folder.deleteAction(for: mail) {
                Button(delete.title, systemImage: delete.systemImage, role: .destructive) { actions.perform(delete, on: [id]) }
            }
        }
        ControlGroup {
            menuButton(.toggleRead)
            menuButton(.pin)
        }
        if mail.snoozedUntil != nil {
            Button("Move to inbox", systemImage: "tray") { actions.unsnooze(mail) }
        }
        if folder.allowsSnooze {
            SnoozeMenu { date in
                actions.snooze([id], until: date)
            } pick: {
                router.snoozeRequest = [id]
            }
        }
        // The account's folders load from the server, so they're picked in the Move sheet.
        Button("Move to…", systemImage: SwipeAction.move.icon) { actions.requestMove([id]) }
        if folder == .inbox {
            Button("Mute thread", systemImage: "bell.slash") { actions.mute(mail) }
            if mail.hasListUnsubscribe {
                menuButton(.unsubscribe)
            }
            Button("Block sender", systemImage: "hand.raised", role: .destructive) { actions.block(mail) }
        }
        if mail.priority.isPriority {
            Button("Not important", systemImage: "arrow.down.circle") { actions.setImportant(mail, false) }
        } else {
            Button("Important", systemImage: "exclamationmark.circle") { actions.setImportant(mail, true) }
        }
        if let onSelect {
            Button("Select", systemImage: "checkmark.circle", action: onSelect)
        }
    }

    /// A menu item named and iconed exactly like the swipe action it runs.
    private func menuButton(_ action: SwipeAction, role: ButtonRole? = nil) -> some View {
        Button(action.label(for: mail), systemImage: action.icon(for: mail), role: role) { [actions, mail] in
            actions.perform(action, on: mail)
        }
    }
}
