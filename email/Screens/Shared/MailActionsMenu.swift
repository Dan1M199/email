import SwiftUI

/// The long-press menu for a message (C4.3). Shared by list rows and the Message view's More button,
/// so both always offer the same actions with the same names. Hick's law: the frequent actions sit at
/// the top level (three paired rows, Snooze, Move, Select); the occasional ones fold into More.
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
            Button {
                router.openMessage(id, in: context, folder: folder)
            } label: { Label("Open", pm: .read) }
        }
        ControlGroup {
            Button {
                if let onReply { onReply() } else { actions.reply(to: mail, in: context) }
            } label: { Label("Reply", pm: .reply) }
            Button { actions.replyAll(to: mail) } label: { Label("Reply all", pm: .replyall) }
            Button { actions.forward(mail) } label: { Label("Forward", pm: .forward) }
        }
        ControlGroup {
            if let archive = folder.archiveAction(for: mail) {
                Button { actions.perform(archive, on: [id]) } label: { Label(archive.title, glyph: archive.icon) }
            }
            if let delete = folder.deleteAction(for: mail) {
                Button(role: .destructive) { actions.perform(delete, on: [id]) } label: { Label(delete.title, glyph: delete.icon) }
            }
        }
        ControlGroup {
            menuButton(.toggleRead)
            menuButton(.pin)
        }
        if mail.snoozedUntil != nil {
            Button { actions.unsnooze(mail) } label: { Label("Move to inbox", pm: .inbox) }
        }
        if folder.allowsSnooze {
            SnoozeMenu { date in
                actions.snooze([id], until: date)
            } pick: {
                router.snoozeRequest = [id]
            }
        }
        // The account's folders load from the server, so they're picked in the Move sheet.
        Button { actions.requestMove([id]) } label: { Label("Move to…", glyph: SwipeAction.move.icon) }
        if let onSelect {
            Button(action: onSelect) { Label("Select", pm: .check) }
        }
        Menu {
            if mail.priority.isPriority {
                Button("Not important", systemImage: "arrow.down.circle") { actions.setImportant(mail, false) }
            } else {
                Button("Important", systemImage: "exclamationmark.circle") { actions.setImportant(mail, true) }
            }
            if folder == .inbox {
                Button { actions.mute(mail) } label: { Label("Mute thread", pm: .mute) }
                if mail.hasListUnsubscribe {
                    menuButton(.unsubscribe)
                }
                Section {
                    Button(role: .destructive) { actions.block(mail) } label: { Label("Block sender", pm: .block) }
                }
            }
        } label: {
            Label("More", pm: .more)
        }
    }

    /// A menu item named and iconed exactly like the swipe action it runs.
    private func menuButton(_ action: SwipeAction, role: ButtonRole? = nil) -> some View {
        Button(role: role) { [actions, mail] in
            actions.perform(action, on: mail)
        } label: {
            Label(action.label(for: mail), glyph: action.icon(for: mail))
        }
    }
}
