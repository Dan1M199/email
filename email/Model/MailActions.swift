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

    var systemImage: String {
        switch self {
        case .laterToday: "clock"
        case .tomorrow: "sunrise"
        case .weekend: "sofa"
        case .nextWeek: "calendar"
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

// MARK: - Folders

/// Move destinations for preview data. Live mail moves to the account's own labels (SyncEngine.labels).
enum MailFolder {
    static let preview = ["Receipts", "Travel", "Work", "Family", "Finance"].map { MailLabel(id: $0, name: $0) }
}

// MARK: - Actions

/// Every row action (swipe, long-press, selection bar, VoiceOver) runs through here, so each one
/// has the same name, toast and Undo everywhere ("Same action, same name", C1).
struct MailActions {
    let store: MailStore
    let undo: UndoCenter
    let router: Router
    var reduceMotion = false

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
        case .move: router.moveRequest = [mail.id]
        case .unsubscribe: unsubscribe(mail)
        }
    }

    // MARK: Removing actions

    func archive(_ ids: [String]) {
        remove(ids, as: .archive, verb: "Archived")
    }

    /// Delete = move to Trash at every provider (C13).
    func delete(_ ids: [String]) {
        remove(ids, as: .trash, verb: "Deleted")
    }

    func move(_ ids: [String], to label: MailLabel) {
        remove(ids, as: .move(label), verb: "Moved to \(label.name)", countFirst: true)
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
        remove(ids.isEmpty ? [mail.id] : ids, as: .archive, verb: "Unsubscribed from \(mail.fromName)", isBulk: false)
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

    /// Opens the compose sheet as a reply to `mail`, optionally starting with `body` (a suggested reply).
    /// Never overwrites a draft in progress.
    func replyInCompose(to mail: Mail, body: String = "") {
        guard !router.composeDraft.hasContent else {
            router.showCompose = true
            undo.show("Finish or clear your draft first")
            return
        }
        let subject = mail.subject.lowercased().hasPrefix("re:") ? mail.subject : "Re: \(mail.subject)"
        router.composeDraft = ComposeDraft(
            from: mail.account == .all ? .gmail : mail.account,
            to: mail.fromEmail,
            subject: subject,
            body: body,
            replyToID: mail.id
        )
        router.showCompose = true
    }

    /// Opens Compose prefilled with the forwarded message. Never overwrites a draft in progress.
    func forward(_ mail: Mail) {
        guard !router.composeDraft.hasContent else {
            router.showCompose = true
            undo.show("Finish or clear your draft first")
            return
        }
        // Live mail has its text once the body has been opened; until then the snippet stands in.
        let text = mail.body.isEmpty ? [mail.snippet] : mail.body
        let quoted = ["", "", "---------- Forwarded message ----------", "From: \(mail.fromName) <\(mail.fromEmail)>", "Subject: \(mail.subject)", ""] + text
        router.composeDraft = ComposeDraft(
            from: mail.account == .all ? .gmail : mail.account,
            to: "",
            subject: "Fwd: \(mail.subject)",
            body: quoted.joined(separator: "\n")
        )
        router.showCompose = true
    }

    // MARK: Helpers

    private func remove(_ ids: [String], as kind: Removal, verb: String, countFirst: Bool = false, isBulk: Bool? = nil) {
        var removed: [MailStore.Removed] = []
        withAnimation(animation) { removed = store.remove(ids, as: kind) }
        guard !removed.isEmpty else { return }
        finish(ids)
        let bulk = isBulk ?? (removed.count > 1)
        let message = removed.count > 1 && isBulk == nil
            ? (countFirst ? "\(removed.count) \(verb.lowercased())" : "\(verb) \(removed.count)")
            : verb
        show(message, bulk: bulk) {
            withAnimation(animation) { store.restore(removed) }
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
