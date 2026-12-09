import Foundation
import Observation

/// Single source of truth for the UI. The live app fills it from the SwiftData cache and the backend
/// (`SyncEngine`); previews fill it from the bundled preview JSON. Mutations that should reach the mail
/// provider are queued with `sync` as they happen.
@Observable
final class MailStore {

    /// A removed message plus its position and how it left, so Undo can put it back exactly where it was
    /// and send the inverse to the server.
    struct Removed {
        let mail: Mail
        let index: Int
        var kind: Removal = .archive
    }

    // MARK: Data

    private(set) var mails: [Mail]
    /// "Sorted 38 new emails overnight". Nil until AI classification runs (M5): the hero card shows
    /// "Sorting paused" with unread counts instead (C13).
    let overnightSorted: Int?
    /// Connected mailboxes (live). Empty in previews.
    var connectedAccounts: [ConnectedAccount] = []
    /// Set to show an error toast (with the `.error` haptic) from places that have no UndoCenter.
    private(set) var errorNotice: ErrorNotice?

    struct ErrorNotice: Equatable {
        let id = UUID()
        let message: String
    }

    /// The backend sync for live data; nil in previews.
    @ObservationIgnored weak var sync: SyncEngine?
    let askLibrary: [AskQA]
    let cleanupData: CleanupData
    let waiting: [WaitingItem]
    let events: [MailEvent]

    // MARK: UI state

    var selectedAccount: AccountKind {
        didSet { UserDefaults.standard.set(selectedAccount.rawValue, forKey: Self.accountKey) }
    }
    var filter = FilterState()
    var askTurns: [AskTurn] = []
    var drop: DropSession?
    var cleanup = CleanupState()
    var eventResponses: [String: Bool] = [:]
    var nudged: Set<String> = []

    private static let accountKey = "lastAccount"
    private static let streakKey = "dropStreak"
    private static let lastDropKey = "dropLastFinished"

    /// Preview data by default (SwiftUI previews, Components screen).
    init(bundle: MockBundle = .load(), overnightSorted: Int?? = nil) {
        mails = bundle.mails
        self.overnightSorted = overnightSorted ?? bundle.overnightSorted
        askLibrary = bundle.ask
        cleanupData = bundle.cleanup
        waiting = bundle.waiting
        events = bundle.events
        let saved = UserDefaults.standard.string(forKey: Self.accountKey).flatMap(AccountKind.init(rawValue:))
        selectedAccount = saved ?? .all
        cleanup = CleanupState(remaining: bundle.cleanup.total)
        // The mockup opens Ask with its first example already answered.
        if let first = bundle.ask.first {
            askTurns = [AskTurn(question: first.question, response: .answer(first))]
        }
    }

    /// Real mail: starts empty and is filled by `SyncEngine` from the cache and the backend.
    static func live() -> MailStore {
        let store = MailStore(bundle: .empty, overnightSorted: .some(nil))
        store.askTurns = []
        return store
    }

    // MARK: - Server updates (SyncEngine)

    func replaceAll(_ mails: [Mail]) {
        self.mails = mails
    }

    /// Applies a server delta. Keeps any body text already downloaded.
    func applyServer(upserts: [Mail], removed: Set<String>, liveAccountIDs: Set<String>) {
        mails.removeAll { mail in
            removed.contains(mail.id) || (mail.accountID.map { !liveAccountIDs.contains($0) } ?? false)
        }
        var index = Dictionary(mails.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        for var mail in upserts {
            if let position = index[mail.id] {
                if mail.body.isEmpty { mail.body = mails[position].body }
                mails[position] = mail
            } else {
                index[mail.id] = mails.count
                mails.append(mail)
            }
        }
    }

    func setBodyText(_ id: String, _ text: String?) {
        guard let index = mails.firstIndex(where: { $0.id == id }) else { return }
        let paragraphs = SyncEngine.paragraphs(text)
        if !paragraphs.isEmpty { mails[index].body = paragraphs }
    }

    func reportError(_ message: String) {
        errorNotice = ErrorNotice(message: message)
    }

    /// The mailbox name for a set of messages ("Gmail"), for error toasts.
    func accountName(for ids: [String]) -> String {
        ids.lazy.compactMap { self.mail(id: $0)?.account.name }.first ?? "your mail"
    }

    func connectedAccount(_ kind: AccountKind) -> ConnectedAccount? {
        connectedAccounts.first { $0.kind == kind }
    }

    /// The address a mailbox sends from: the connected account, else the preview placeholder.
    func address(for kind: AccountKind) -> String {
        connectedAccount(kind)?.email ?? (sync == nil ? kind.demoAddress : "Not connected")
    }

    private func queue(_ kind: MailOp.Kind, _ ids: [String], until: Date? = nil, labelID: String? = nil) {
        guard !ids.isEmpty else { return }
        sync?.perform(MailOp(kind: kind, ids: ids, until: until, labelID: labelID))
    }

    // MARK: - Queries

    /// Messages in the inbox (snoozed mail is hidden until it returns).
    var inboxMails: [Mail] {
        mails.filter { $0.snoozedUntil == nil }
    }

    var snoozedMails: [Mail] {
        mails.filter { $0.snoozedUntil != nil }.sorted { ($0.snoozedUntil ?? .now) < ($1.snoozedUntil ?? .now) }
    }

    var pinnedMails: [Mail] {
        inboxMails.filter(\.isPinned).sorted { $0.receivedAt > $1.receivedAt }
    }

    /// The current Inbox list: account switcher + filter tray applied.
    var visibleMails: [Mail] {
        filter.apply(to: inboxMails, account: selectedAccount)
    }

    func mail(id: String) -> Mail? {
        mails.first { $0.id == id }
    }

    func unreadCount(for account: AccountKind) -> Int {
        inboxMails.filter { $0.isUnread && (account == .all || $0.account == account) }.count
    }

    /// Unread count for whatever the Inbox is showing (switcher or filter-tray accounts).
    var visibleUnreadCount: Int {
        if filter.accounts.isEmpty {
            return unreadCount(for: selectedAccount)
        }
        return filter.accounts.reduce(0) { $0 + unreadCount(for: $1) }
    }

    /// Inbox title: "All mail", "Gmail", or "2 accounts" when the tray overrides the switcher.
    var viewTitle: String {
        switch filter.accounts.count {
        case 0: selectedAccount.name
        case 1: filter.accounts.first?.name ?? selectedAccount.name
        default: "\(filter.accounts.count) accounts"
        }
    }

    func selectAccount(_ account: AccountKind) {
        selectedAccount = account
        filter.accounts = []
    }

    /// Inbox mail for the accounts currently shown (switcher or filter-tray accounts), so the
    /// hero card never counts mail from an account the header isn't showing.
    private var accountScopedMails: [Mail] {
        inboxMails.filter { mail in
            filter.accounts.isEmpty
                ? (selectedAccount == .all || mail.account == selectedAccount)
                : filter.accounts.contains(mail.account)
        }
    }

    func needsCount(_ action: NeedsAction) -> Int {
        accountScopedMails.filter { $0.needsAction == action }.count
    }

    var needsYouMails: [Mail] {
        accountScopedMails.filter { $0.needsAction != .none }
    }

    /// Next unpaid bill (needs action = pay), for the Bills due widget.
    var nextBill: Mail? {
        inboxMails.first { $0.needsAction == .pay && $0.bill != nil }
            ?? inboxMails.first { $0.bill != nil }
    }

    // MARK: - Actions (each returns what Undo needs)

    @discardableResult
    func remove(_ id: String, as kind: Removal = .archive) -> Removed? {
        guard let index = mails.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = Removed(mail: mails.remove(at: index), index: index, kind: kind)
        queue(kind.op, [id], labelID: kind.labelID)
        return removed
    }

    func restore(_ removed: Removed) {
        restore([removed])
    }

    /// Removes several messages; the result restores them in their original order.
    func remove(_ ids: some Collection<String>, as kind: Removal = .archive) -> [Removed] {
        let set = Set(ids)
        let removed = mails.enumerated()
            .filter { set.contains($0.element.id) }
            .map { Removed(mail: $0.element, index: $0.offset, kind: kind) }
        mails.removeAll { set.contains($0.id) }
        queue(kind.op, removed.map(\.mail.id), labelID: kind.labelID)
        return removed
    }

    /// Puts removed messages back (ascending index, so every one lands where it was) and undoes them on
    /// the server.
    func restore(_ removed: [Removed]) {
        var undone: [Removal: [String]] = [:]
        for item in removed.sorted(by: { $0.index < $1.index }) where mail(id: item.mail.id) == nil {
            mails.insert(item.mail, at: min(item.index, mails.count))
            undone[item.kind, default: []].append(item.mail.id)
        }
        for (kind, ids) in undone {
            queue(kind.inverse, ids, labelID: kind.labelID)
        }
    }

    /// Every inbox message from the same sender (block, unsubscribe).
    func ids(fromSender email: String) -> [String] {
        mails.filter { $0.fromEmail.caseInsensitiveCompare(email) == .orderedSame }.map(\.id)
    }

    func setPriority(_ id: String, _ priority: MailPriority) {
        guard let index = mails.firstIndex(where: { $0.id == id }) else { return }
        mails[index].priority = priority
    }

    func setPinned(_ id: String, _ pinned: Bool) {
        guard let index = mails.firstIndex(where: { $0.id == id }), mails[index].isPinned != pinned else { return }
        mails[index].isPinned = pinned
        queue(pinned ? .pin : .unpin, [id])
    }

    func setUnread(_ id: String, _ unread: Bool) {
        guard let index = mails.firstIndex(where: { $0.id == id }), mails[index].isUnread != unread else { return }
        mails[index].isUnread = unread
        queue(unread ? .unread : .read, [id])
    }

    func setNeedsAction(_ id: String, _ action: NeedsAction) {
        guard let index = mails.firstIndex(where: { $0.id == id }) else { return }
        mails[index].needsAction = action
    }

    func togglePin(_ id: String) {
        guard let mail = mail(id: id) else { return }
        setPinned(id, !mail.isPinned)
    }

    func snooze(_ id: String, until date: Date?) {
        guard let index = mails.firstIndex(where: { $0.id == id }), mails[index].snoozedUntil != date else { return }
        mails[index].snoozedUntil = date
        if let date {
            queue(.snooze, [id], until: date)
        } else {
            queue(.unsnooze, [id])
        }
    }

    // MARK: - Ask (mock agent: library answers, keyword search, or not-found)

    func ask(_ question: String) {
        askTurns.append(AskTurn(question: question, response: respond(to: question)))
    }

    func showResults(title: String, ids: [String], question: String) {
        askTurns.append(AskTurn(question: question, response: .results(title: title, mailIDs: ids)))
    }

    private static let stopWords: Set<String> = [
        "the", "and", "for", "did", "does", "what", "when", "where", "who", "how", "why", "which",
        "my", "say", "about", "much", "was", "were", "are", "is", "from", "with", "you", "your", "can", "any",
    ]
    private static let questionWords: Set<String> = [
        "what", "when", "where", "who", "how", "why", "which", "did", "does", "do", "is", "are", "can", "will",
    ]

    private static func words(in text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count > 2 && !stopWords.contains($0) }
    }

    func respond(to question: String) -> AskTurn.Response {
        let normalized = question.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = askLibrary.first(where: { $0.question.lowercased() == normalized }) {
            return .answer(exact)
        }

        let terms = Self.words(in: normalized)
        let firstWord = normalized.split(separator: " ").first.map(String.init) ?? ""
        let isQuestion = normalized.hasSuffix("?") || Self.questionWords.contains(firstWord)
        let scored = inboxMails
            .map { mail in (mail, terms.filter { mail.searchText.contains($0) }.count) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }

        if isQuestion {
            // Rephrased library questions still answer, but only with real overlap. No source, no answer.
            let best = askLibrary
                .map { qa in (qa, Set(Self.words(in: qa.question)).intersection(terms).count) }
                .max { $0.1 < $1.1 }
            if let best, best.1 >= 2 {
                return .answer(best.0)
            }
            return .notFound(closestIDs: scored.prefix(3).map(\.0.id))
        }

        let allTerms = inboxMails.filter { mail in terms.allSatisfy { mail.searchText.contains($0) } }
        let hits = allTerms.isEmpty ? scored.map(\.0) : allTerms
        guard !hits.isEmpty else { return .notFound(closestIDs: []) }
        return .results(title: hits.count == 1 ? "1 email" : "\(hits.count) emails", mailIDs: hits.map(\.id))
    }

    // MARK: - Morning Drop (C10)

    var dropStreak: Int {
        UserDefaults.standard.object(forKey: Self.streakKey) as? Int ?? 0
    }

    var dropFinishedToday: Bool {
        guard let date = UserDefaults.standard.object(forKey: Self.lastDropKey) as? Date else { return false }
        return Calendar.current.isDateInToday(date)
    }

    private var dropCandidates: [Mail] {
        inboxMails.filter { $0.drop != nil }.sorted { ($0.drop?.order ?? 0) < ($1.drop?.order ?? 0) }
    }

    enum DropAvailability: Equatable {
        case start(cards: Int)
        case resume(left: Int)
        case unavailable
    }

    var dropAvailability: DropAvailability {
        if let drop, !drop.isFinished, drop.cursor > 0 {
            return .resume(left: drop.remaining)
        }
        if dropFinishedToday { return .unavailable }
        let count = dropCandidates.count
        return count >= 3 ? .start(cards: count) : .unavailable
    }

    /// Settings → Morning Drop → Restart today's Drop.
    func restartDrop() {
        drop = nil
        UserDefaults.standard.removeObject(forKey: Self.lastDropKey)
    }

    func startOrResumeDrop() {
        if let drop, !drop.isFinished, drop.cursor > 0 { return }
        drop = DropSession(cardIDs: dropCandidates.map(\.id), startedAt: .now)
    }

    /// Current top card, skipping anything removed elsewhere since the session started.
    var currentDropMail: Mail? {
        guard let drop else { return nil }
        return drop.cardIDs[drop.cursor...].lazy.compactMap { self.mail(id: $0) }.first
    }

    func performDrop(_ action: DropAction, on mail: Mail, snoozeUntil: Date? = nil) {
        guard var session = drop, let index = session.cardIDs.firstIndex(of: mail.id) else { return }
        var step = DropSession.Step(
            mailID: mail.id, action: action, previousCursor: session.cursor,
            wasUnread: mail.isUnread, previousNeedsAction: mail.needsAction
        )
        switch action {
        case .archive:
            step.removed = remove(mail.id)
        case .snooze:
            let days = mail.drop?.snoozeDays ?? 1
            snooze(mail.id, until: snoozeUntil ?? Calendar.current.date(byAdding: .day, value: days, to: .now))
        case .reply:
            setUnread(mail.id, false)
            setNeedsAction(mail.id, mail.needsAction == .reply ? .none : mail.needsAction)
        case .keep:
            setUnread(mail.id, false)
        }
        session.history.append(step)
        session.tallies[action, default: 0] += 1
        session.cursor = index + 1
        if session.cursor >= session.cardIDs.count {
            session.finishedAt = .now
            UserDefaults.standard.set(dropStreak + 1, forKey: Self.streakKey)
            UserDefaults.standard.set(Date.now, forKey: Self.lastDropKey)
        }
        drop = session
    }

    func undoLastDrop() {
        guard var session = drop, let step = session.history.popLast() else { return }
        if session.finishedAt != nil {
            session.finishedAt = nil
            UserDefaults.standard.set(max(dropStreak - 1, 0), forKey: Self.streakKey)
            UserDefaults.standard.removeObject(forKey: Self.lastDropKey)
        }
        switch step.action {
        case .archive:
            if let removed = step.removed { restore(removed) }
        case .snooze:
            snooze(step.mailID, until: nil)
        case .reply, .keep:
            setUnread(step.mailID, step.wasUnread)
            setNeedsAction(step.mailID, step.previousNeedsAction)
        }
        session.tallies[step.action, default: 1] -= 1
        session.cursor = step.previousCursor
        drop = session
    }
}

// MARK: - Session types

struct DropSession {
    struct Step {
        let mailID: String
        let action: DropAction
        let previousCursor: Int
        let wasUnread: Bool
        let previousNeedsAction: NeedsAction
        var removed: MailStore.Removed?
    }

    var cardIDs: [String]
    var cursor = 0
    var startedAt: Date
    var finishedAt: Date?
    var tallies: [DropAction: Int] = [:]
    var history: [Step] = []

    var remaining: Int { max(cardIDs.count - cursor, 0) }
    var isFinished: Bool { finishedAt != nil }
}

struct CleanupState {
    enum Phase: Equatable {
        case suggestions
        case running(progress: Double, total: Int)
        case done(archived: Int)
    }

    var remaining = 0
    var phase = Phase.suggestions
    var unsubscribed: Set<String> = []
    /// Senders cleared (archived or kept) from the lists.
    var cleared: Set<String> = []
}
