import SwiftUI

// MARK: - Snooze times (C4.3)

enum SnoozeOption: String, CaseIterable, Identifiable {
    case laterToday, tomorrow, weekend, nextWeek

    var id: String { rawValue }

    var title: String {
        switch self {
        case .laterToday: "Later today"
        case .tomorrow: "Tomorrow"
        case .weekend: "This weekend"
        case .nextWeek: "Next week"
        }
    }

    var icon: Glyph {
        switch self {
        case .laterToday: .pm(.later)
        case .tomorrow: .sf("sunrise")
        case .weekend: .sf("sofa")
        case .nextWeek: .pm(.today)
        }
    }

    /// When the option fires, or nil when it doesn't apply right now
    /// (no "Later today" late in the evening, no "This weekend" on a weekend).
    func date(from now: Date = .now, calendar: Calendar = .current) -> Date? {
        let startOfToday = calendar.startOfDay(for: now)
        switch self {
        case .laterToday:
            // Three hours out, rounded up to the hour; never before 8 AM, and only while it's still
            // this evening (after midnight it means "this morning", not 4 AM).
            guard let later = calendar.date(byAdding: .hour, value: 3, to: now),
                  let hour = calendar.dateInterval(of: .hour, for: later)?.end,
                  let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: now)
            else { return nil }
            let date = max(hour, morning)
            guard calendar.isDate(date, inSameDayAs: now), calendar.component(.hour, from: date) <= 21 else { return nil }
            return date
        case .tomorrow:
            return calendar.date(byAdding: .day, value: 1, to: startOfToday)
                .flatMap { calendar.date(bySettingHour: 8, minute: 0, second: 0, of: $0) }
        case .weekend:
            guard !calendar.isDateInWeekend(now) else { return nil }
            return calendar.nextDate(after: now, matching: DateComponents(hour: 9, minute: 0, weekday: 7), matchingPolicy: .nextTime)
        case .nextWeek:
            return calendar.nextDate(after: now, matching: DateComponents(hour: 8, minute: 0, weekday: 2), matchingPolicy: .nextTime)
        }
    }

    static func available(from now: Date = .now) -> [(option: SnoozeOption, date: Date)] {
        allCases.compactMap { option in option.date(from: now).map { (option, $0) } }
    }

    /// "today, 6 PM", "tomorrow, 8 AM", "Sat, 9 AM".
    static func label(for date: Date, calendar: Calendar = .current) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        if calendar.isDateInToday(date) { return "today, \(time)" }
        if calendar.isDateInTomorrow(date) { return "tomorrow, \(time)" }
        return "\(date.formatted(.dateTime.weekday(.abbreviated))), \(time)"
    }
}

// MARK: - Folder actions

/// What a removing action does in the folder the message is shown in (C4.2): Archive in the inbox,
/// Restore in Trash, Not junk in Junk, Remove label in a label. One description drives the swipe pill,
/// the long-press item, the Message view's bar and the toast, so they always agree.
struct FolderAction {
    let title: String
    let icon: Glyph
    let removal: Removal
    /// The row leaves the list on screen.
    let leavesList: Bool
    /// Toast ("Restored", "Removed from Receipts").
    let verb: String
}

extension FolderRef {
    /// The archive slot here, or nil when it means nothing (Snoozed, or mail that isn't in the inbox).
    func archiveAction(for mail: Mail) -> FolderAction? {
        switch self {
        case .inbox:
            return FolderAction(title: "Archive", icon: .pm(.archive), removal: .archive, leavesList: true, verb: "Archived")
        case .role(.trash):
            return FolderAction(
                title: "Restore", icon: .sf("arrow.uturn.backward"),
                removal: .move(.inbox, from: MailLabel.trash.id), leavesList: true, verb: "Restored to Inbox"
            )
        case .role(.junk):
            return FolderAction(
                title: "Not junk", icon: .sf("tray.and.arrow.down"),
                removal: .move(.inbox, from: MailLabel.junk.id), leavesList: true, verb: "Moved to Inbox"
            )
        case let .label(id, name):
            return FolderAction(
                title: "Remove label", icon: .sf("tag.slash"),
                removal: .move(.archive, from: id), leavesList: true, verb: "Removed from \(name)"
            )
        case .role(.snoozed):
            return nil
        case .role:
            // Starred, Sent, Drafts, Archive: Archive only means something for mail still in the inbox,
            // and the row stays (it's still starred, still sent).
            return mail.isInInbox
                ? FolderAction(title: "Archive", icon: .pm(.archive), removal: .archive, leavesList: false, verb: "Archived")
                : nil
        }
    }

    /// Delete moves to Trash everywhere (C13). In Trash there's nothing further to do from the app:
    /// the provider empties it. TODO(spec): "Delete forever" needs Gmail's full-access scope.
    func deleteAction(for mail: Mail) -> FolderAction? {
        guard self != .role(.trash) else { return nil }
        return FolderAction(title: "Delete", icon: .pm(.delete), removal: .trash, leavesList: true, verb: "Deleted")
    }

    /// Snooze only for mail that can come back to the inbox later.
    var allowsSnooze: Bool {
        switch self {
        case .role(.trash), .role(.junk), .role(.drafts), .role(.sent): false
        default: true
        }
    }

    /// Moving out of this folder takes the mail out of the list, unless the folder only gains a label
    /// (Sent, Starred, Archive) and the destination doesn't hide it.
    func moveLeavesList(to label: MailLabel) -> Bool {
        if self == .inbox { return true }
        if sourceLabel != MailLabel.archive.id { return true }
        return label == .trash || label == .junk || (self == .role(.archive) && label == .inbox)
    }

    /// Where Move can send mail from here: system folders first (not the one it's in), then labels.
    func moveDestinations(labels: [FolderInfo]) -> [MailLabel] {
        var system: [MailLabel] = [.inbox, .archive, .junk, .trash]
        switch self {
        case .inbox: system.removeAll { $0 == .inbox }
        case .role(.junk): system.removeAll { $0 == .junk }
        case .role(.trash): system.removeAll { $0 == .trash }
        case .role(.archive): system.removeAll { $0 == .archive }
        default: break
        }
        let own = labels.compactMap { folder -> MailLabel? in
            guard let id = folder.ref.labelID, id != labelID else { return nil }
            return MailLabel(id: id, name: folder.path)
        }
        return system + own
    }
}

// MARK: - Actions

/// Every row action (swipe, long-press, selection bar, VoiceOver) runs through here, so each one
/// has the same name, toast and Undo everywhere ("Same action, same name", C1).
struct MailActions {
    let store: MailStore
    let undo: UndoCenter
    let router: Router
    var reduceMotion = false
    /// The folder the message is shown in; decides what Archive, Delete and Move mean (C4.2).
    var folder: FolderRef = .inbox

    private var animation: Animation {
        DS.Motion.resolve(DS.Motion.standard, reduceMotion: reduceMotion)
    }

    // MARK: Swipe slots

    /// Runs a swipe slot. Snooze and Move need a choice, so they open their sheet instead.
    func perform(_ action: SwipeAction, on mail: Mail) {
        switch action {
        case .archive: archive([mail.id])
        case .delete: delete([mail.id])
        case .toggleRead: setUnread([mail.id], !mail.isUnread)
        case .pin: setPinned([mail.id], !mail.isPinned)
        case .snooze: router.snoozeRequest = [mail.id]
        case .move: requestMove([mail.id])
        case .unsubscribe: unsubscribe(mail)
        }
    }

    /// Opens the Move sheet for mail shown in this folder.
    func requestMove(_ ids: [String]) {
        router.moveSource = folder
        router.moveRequest = ids
    }

    // MARK: Removing actions

    /// The archive slot as this folder means it: Archive, Restore, Not junk or Remove label.
    func archive(_ ids: [String]) {
        guard let first = ids.lazy.compactMap(store.mail(id:)).first,
              let action = folder.archiveAction(for: first) else { return }
        perform(action, on: ids)
    }

    /// Delete = move to Trash at every provider (C13).
    func delete(_ ids: [String]) {
        guard let first = ids.lazy.compactMap(store.mail(id:)).first,
              let action = folder.deleteAction(for: first) else { return }
        perform(action, on: ids)
    }

    func perform(_ action: FolderAction, on ids: [String]) {
        remove(ids, as: action.removal, verb: action.verb, leavesFeed: action.leavesList)
    }

    /// Moves out of this folder into `label` (a label or Inbox / Archive / Junk / Trash).
    func move(_ ids: [String], to label: MailLabel) {
        let from = folder == .inbox ? nil : folder.sourceLabel
        let verb = label == .trash ? "Deleted" : label == .archive ? "Archived" : "Moved to \(label.name)"
        remove(ids, as: .move(label, from: from), verb: verb, countFirst: true, leavesFeed: folder.moveLeavesList(to: label))
    }

    /// TODO(spec): Gmail's API has no mute; until a later milestone this archives the message.
    func mute(_ mail: Mail) {
        remove([mail.id], as: .archive, verb: "Muted")
    }

    /// TODO(spec): blocking at the provider (a Gmail filter) comes later; for now the sender's mail is archived.
    func block(_ mail: Mail) {
        let ids = store.ids(fromSender: mail.fromEmail)
        remove(ids.isEmpty ? [mail.id] : ids, as: .archive, verb: "Blocked \(mail.fromName)", isBulk: false)
    }

    /// Unsubscribing also clears that sender's mail from the inbox (archived; Undo puts it back).
    /// TODO(spec): M8 sends the real List-Unsubscribe request once the undo window closes.
    func unsubscribe(_ mail: Mail) {
        let ids = store.ids(fromSender: mail.fromEmail)
        let sender = mail.fromEmail
        Quieted.record(sender, emails: ids.count)
        remove(ids.isEmpty ? [mail.id] : ids, as: .archive, verb: "Unsubscribed from \(mail.fromName)", isBulk: false) {
            Quieted.forget(sender)
        }
        undo.signalSuccess()
    }

    func snooze(_ ids: [String], until date: Date) {
        let previous = ids.compactMap { id in store.mail(id: id).map { (id, $0.snoozedUntil) } }
        guard !previous.isEmpty else { return }
        withAnimation(animation) {
            for id in ids { store.snooze(id, until: date) }
        }
        finish(ids)
        let label = SnoozeOption.label(for: date)
        let message = ids.count > 1 ? "Snoozed \(ids.count) until \(label)" : "Snoozed until \(label)"
        show(message, bulk: ids.count > 1) {
            withAnimation(animation) {
                for (id, date) in previous { store.snooze(id, until: date) }
            }
        }
    }

    /// Later → Snoozed: bring a message back to the inbox now.
    func unsnooze(_ mail: Mail) {
        let previous = mail.snoozedUntil
        withAnimation(animation) { store.snooze(mail.id, until: nil) }
        show("Moved to inbox", bulk: false) {
            withAnimation(animation) { store.snooze(mail.id, until: previous) }
        }
    }

    // MARK: In-place actions

    func setUnread(_ ids: [String], _ unread: Bool) {
        let previous = ids.compactMap { id in store.mail(id: id).map { (id, $0.isUnread) } }
        guard !previous.isEmpty else { return }
        withAnimation(DS.Motion.quick) {
            for id in ids { store.setUnread(id, unread) }
        }
        finish(ids)
        let verb = unread ? "Marked unread" : "Marked read"
        show(ids.count > 1 ? "\(verb) · \(ids.count)" : verb, bulk: ids.count > 1) {
            withAnimation(DS.Motion.quick) {
                for (id, value) in previous { store.setUnread(id, value) }
            }
        }
    }

    func setPinned(_ ids: [String], _ pinned: Bool) {
        let previous = ids.compactMap { id in store.mail(id: id).map { (id, $0.isPinned) } }
        guard !previous.isEmpty else { return }
        for id in ids { store.setPinned(id, pinned) }
        finish(ids)
        let verb = pinned ? "Pinned" : "Unpinned"
        show(ids.count > 1 ? "\(verb) \(ids.count)" : verb, bulk: ids.count > 1) {
            for (id, value) in previous { store.setPinned(id, value) }
        }
    }

    /// "Important / Not important". TODO(spec): M5 sends this to the classifier as feedback.
    func setImportant(_ mail: Mail, _ important: Bool) {
        let previous = mail.priority
        withAnimation(animation) {
            store.setPriority(mail.id, important ? .high : .low)
        }
        show(important ? "Marked important" : "Marked not important", bulk: false) {
            withAnimation(animation) { store.setPriority(mail.id, previous) }
        }
    }

    // MARK: Opening

    func reply(to mail: Mail, in context: [String]) {
        router.openMessage(mail.id, in: context, prefill: "")
    }

    /// Opens Compose as a reply to `mail` (C7), optionally starting with `body` (a suggested reply).
    /// A draft in progress is saved to Drafts first, so nothing is lost.
    func replyInCompose(to mail: Mail, body: String = "") {
        openCompose(Self.replyDraft(to: mail, all: false, body: body, store: store))
    }

    /// Reply all: everyone on the original except you; Cc'd people open the Cc row (C7).
    func replyAll(to mail: Mail) {
        openCompose(Self.replyDraft(to: mail, all: true, body: "", store: store))
    }

    /// Opens Compose with the original as a collapsed forwarded message.
    func forward(_ mail: Mail) {
        var draft = ComposeDraft()
        draft.mode = .forward
        draft.from = mail.accountID
        draft.subject = mail.subject.lowercased().hasPrefix("fwd:") ? mail.subject : "Fwd: \(mail.subject)"
        draft.replyToID = mail.id
        openCompose(draft)
    }

    static func replyDraft(to mail: Mail, all: Bool, body: String, store: MailStore) -> ComposeDraft {
        var draft = ComposeDraft()
        draft.mode = all ? .replyAll : .reply
        draft.from = mail.accountID
        draft.subject = mail.subject.lowercased().hasPrefix("re:") ? mail.subject : "Re: \(mail.subject)"
        draft.replyToID = mail.id
        draft.toList = [Recipient(name: mail.fromName == mail.fromEmail ? "" : mail.fromName, email: mail.fromEmail)]
        if all {
            let own = Set(store.connectedAccounts.map { $0.email.lowercased() } + [mail.fromEmail.lowercased()])
            var seen = own
            func keep(_ list: [AddressDTO]) -> [Recipient] {
                list.compactMap { address in
                    let key = address.email.lowercased()
                    guard !seen.contains(key) else { return nil }
                    seen.insert(key)
                    return Recipient(name: address.name, email: address.email)
                }
            }
            draft.toList += keep(mail.toList)
            draft.ccList = keep(mail.ccList)
            draft.showsCcBcc = !draft.ccList.isEmpty
        }
        if !body.isEmpty {
            draft.bodyArchive = ComposeText.archive(ComposeText.plain(body))
            draft.plainText = body
        }
        return draft
    }

    private func openCompose(_ draft: ComposeDraft) {
        if router.composeDraft.hasContent { ComposeDraftStore.save(router.composeDraft) }
        router.composeDraft = draft
        router.showCompose = true
    }

    // MARK: Helpers

    private func remove(_ ids: [String], as kind: Removal, verb: String, countFirst: Bool = false, isBulk: Bool? = nil, leavesFeed: Bool = true, onUndo: (() -> Void)? = nil) {
        var removed: [MailStore.Removed] = []
        withAnimation(animation) { removed = store.remove(ids, as: kind, leavesFeed: leavesFeed) }
        guard !removed.isEmpty else { return }
        finish(ids)
        let bulk = isBulk ?? (removed.count > 1)
        let message = removed.count > 1 && isBulk == nil
            ? (countFirst ? "\(removed.count) \(verb.lowercased())" : "\(verb) \(removed.count)")
            : verb
        show(message, bulk: bulk) {
            withAnimation(animation) { store.restore(removed) }
            onUndo?()
        }
    }

    /// Leaves multi-select after a bulk action and closes any open swipe row.
    private func finish(_ ids: [String]) {
        router.openSwipeID = nil
        if router.isSelecting {
            router.endSelection()
        }
    }

    private func show(_ message: String, bulk: Bool, undo inverse: @escaping () -> Void) {
        if bulk {
            undo.showBulk(message, undo: inverse)
        } else {
            undo.show(message, undo: inverse)
        }
    }
}
