import Foundation
import Observation

/// Single source of truth for the UI. The live app fills it from the SwiftData cache and the backend
/// (`SyncEngine`); previews fill it from the bundled preview JSON. Mutations that should reach the mail
/// provider are queued with `sync` as they happen.
@Observable
final class MailStore {
    let recipientDirectory = RecipientDirectory()

    /// A removed message plus its position and how it left, so Undo can put it back exactly where it was
    /// and send the inverse to the server.
    struct Removed {
        let mail: Mail
        /// Where it sat in the inbox list (nil: it wasn't there, or stayed).
        var index: Int?
        var kind: Removal = .archive
        /// Where it sat in the open folder's list (nil: it wasn't there, or stayed).
        var feedIndex: Int?
        /// Restore / Not junk / Move to Inbox added it to the inbox list; Undo takes it out again.
        var addedToInbox = false
    }

    // MARK: Data

    private(set) var mails: [Mail]
    /// "Sorted 38 new emails overnight". Nil until AI classification runs (M5): the hero card shows
    /// "Sorting paused" with unread counts instead (C13).
    let overnightSorted: Int?
    /// Connected mailboxes, in switcher order, named (`ConnectedAccount.named`). Previews get one per provider.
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

    /// What the Inbox shows (C2.2): a scope (All mail or one account) and a folder in it.
    var mailbox: MailboxSelection {
        didSet {
            guard mailbox != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(mailbox), forKey: Self.mailboxKey)
        }
    }
    var filter = FilterState()

    // MARK: Folders (C2.2)

    /// Each account's folders (`GET /v1/accounts/{id}/folders`), roles first then labels in tree order.
    var folders: [String: [FolderInfo]] = [:] {
        // Cached data first (C11): the last lists, counts included, show at once on the next launch
        // while fresh ones load.
        didSet {
            guard persistsFolders, folders != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(folders), forKey: Self.foldersKey)
        }
    }
    @ObservationIgnored private var persistsFolders = false
    /// Accounts whose folder list failed to load, with the reason.
    var folderErrors: [String: String] = [:]
    /// Folders pinned to the switcher's first page.
    var favorites: [FavoriteFolder] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(favorites), forKey: Self.favoritesKey) }
    }
    /// The open folder's mail when it's read from the server (Sent, Trash, a label…), newest first.
    var feedMails: [Mail] = []
    var feedPhase = FeedPhase.idle
    /// Next page of the open folder; nil when there's no more.
    var feedCursor: String?
    /// The selection `feedMails` belongs to.
    @ObservationIgnored var feedKey = ""
    /// When each account's folder list was last fetched (the switcher refreshes it at most once a minute).
    @ObservationIgnored var foldersFetchedAt: [String: Date] = [:]
    /// Folders opened this session, so going back to one shows it at once while it refreshes.
    @ObservationIgnored var feedCache: [String: (mails: [Mail], cursor: String?)] = [:]
    @ObservationIgnored var feedPrefetches: Set<String> = []
    var askTurns: [AskTurn] = []
    var drop: DropSession?
    var cleanup = CleanupState()
    var eventResponses: [String: Bool] = [:]
    var nudged: Set<String> = []

    private static let mailboxKey = "lastMailbox"
    private static let favoritesKey = "favoriteFolders"
    private static let foldersKey = "folderCache"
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
        mailbox = UserDefaults.standard.data(forKey: Self.mailboxKey)
            .flatMap { try? JSONDecoder().decode(MailboxSelection.self, from: $0) } ?? MailboxSelection()
        favorites = UserDefaults.standard.data(forKey: Self.favoritesKey)
            .flatMap { try? JSONDecoder().decode([FavoriteFolder].self, from: $0) } ?? []
        connectedAccounts = bundle.mails.isEmpty ? [] : ConnectedAccount.preview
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
        store.folders = UserDefaults.standard.data(forKey: foldersKey)
            .flatMap { try? JSONDecoder().decode([String: [FolderInfo]].self, from: $0) } ?? [:]
        store.persistsFolders = true
        return store
    }

    /// Accounts changed (sync, disconnect, rename): drop anything that points at one that's gone.
    func accountsChanged() {
        let ids = Set(connectedAccounts.map(\.id))
        if let id = mailbox.scope.accountID, !ids.contains(id) { mailbox = MailboxSelection() }
        filter.accounts.formIntersection(ids)
        favorites.removeAll { $0.scope.accountID.map { !ids.contains($0) } ?? false }
        // Before the accounts have loaded there's nothing to compare against; keep the cache.
        if !ids.isEmpty { folders = folders.filter { ids.contains($0.key) } }
    }

    // MARK: - Server updates (SyncEngine)

    func replaceAll(_ mails: [Mail]) {
        self.mails = mails
    }

    /// Applies a server delta. Keeps any body text already downloaded.
    func applyServer(upserts: [Mail], removed: Set<String>, liveAccountIDs: Set<String>) {
        // An unchanged poll should neither invalidate every visible row nor build an index.
        if !removed.isEmpty || mails.contains(where: { !liveAccountIDs.contains($0.accountID) }) {
            mails.removeAll { removed.contains($0.id) || !liveAccountIDs.contains($0.accountID) }
        }
        guard !upserts.isEmpty else { return }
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
        ids.lazy.compactMap { self.mail(id: $0).map { self.accountName(id: $0.accountID) } }.first ?? "your mail"
    }

    func account(id: String) -> ConnectedAccount? {
        connectedAccounts.first { $0.id == id }
    }

    /// "Gmail", "Work", "dan.work" (row tags, toasts).
    func accountName(id: String) -> String {
        account(id: id)?.name ?? "Paper Mail"
    }

    /// "All mail" or the account's name.
    func name(of scope: MailboxScope) -> String {
        switch scope {
        case .all: AccountKind.all.name
        case let .account(id): accountName(id: id)
        }
    }

    /// The address an account sends from.
    func address(for accountID: String) -> String {
        account(id: accountID)?.email ?? "Not connected"
    }

    private func queue(_ kind: MailOp.Kind, _ ids: [String], until: Date? = nil, labelID: String? = nil, fromLabelID: String? = nil) {
        guard !ids.isEmpty else { return }
        sync?.perform(MailOp(kind: kind, ids: ids, until: until, labelID: labelID, fromLabelID: fromLabelID))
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

    /// The open folder's list: the switcher's selection with the filter tray applied.
    var visibleMails: [Mail] {
        filter.apply(to: visibleSource, scope: mailbox.scope)
    }

    /// `visibleMails.count` without sorting: the filter tray's live count, recomputed on every chip tap.
    var visibleCount: Int {
        filter.count(in: visibleSource, scope: mailbox.scope)
    }

    private var visibleSource: [Mail] {
        switch mailbox.folder {
        case .inbox: inboxMails
        case .role(.snoozed): snoozedMails
        default: feedKey == mailbox.key ? feedMails : []
        }
    }

    func mail(id: String) -> Mail? {
        mails.first { $0.id == id } ?? feedMails.first { $0.id == id }
    }

    /// Resolve a whole result list in one pass, keeping the search ranking and inbox precedence.
    func messages(inOrder ids: [String]) -> [Mail] {
        let wanted = Set(ids)
        var matches: [String: Mail] = [:]
        for mail in mails where wanted.contains(mail.id) { matches[mail.id] = mail }
        if matches.count < wanted.count {
            for mail in feedMails where wanted.contains(mail.id) && matches[mail.id] == nil {
                matches[mail.id] = mail
            }
        }
        return ids.compactMap { matches[$0] }
    }

    /// Inbox unread for a scope (switcher rows, subline).
    func unreadCount(for scope: MailboxScope) -> Int {
        mails.count { $0.snoozedUntil == nil && $0.isUnread && (scope == .all || scope.accountID == $0.accountID) }
    }

    /// Unread count for whatever the Inbox is showing (switcher or filter-tray accounts).
    var visibleUnreadCount: Int {
        if mailbox.isInbox && !filter.isActive { return unreadCount(for: mailbox.scope) }
        return visibleSource.count { $0.isUnread && filter.matches($0, scope: mailbox.scope) }
    }

    /// The one scope the title names, or nil when the filter tray shows several ("2 accounts").
    var currentScope: MailboxScope? {
        switch filter.accounts.count {
        case 0: mailbox.scope
        case 1: filter.accounts.first.map(MailboxScope.account)
        default: nil
        }
    }

    /// Inbox title: the scope's name in the inbox ("All mail", "Gmail", "2 accounts" when the tray
    /// overrides the switcher), the folder's name anywhere else ("Sent").
    var viewTitle: String {
        if !mailbox.isInbox { return mailbox.folder.name }
        switch filter.accounts.count {
        case 0: return name(of: mailbox.scope)
        case 1: return filter.accounts.first.map { accountName(id: $0) } ?? name(of: mailbox.scope)
        default: return "\(filter.accounts.count) accounts"
        }
    }

    /// Switches the Inbox to a scope's inbox (title swipe, widgets, "Show all mail").
    func selectAccount(_ scope: MailboxScope) {
        select(MailboxSelection(scope: scope))
    }

    func select(_ selection: MailboxSelection) {
        mailbox = selection
        filter.accounts = []
    }

    /// Inbox mail for the accounts currently shown (switcher or filter-tray accounts), so the
    /// hero card never counts mail from an account the header isn't showing.
    private var accountScopedMails: [Mail] {
        inboxMails.filter { mail in
            filter.accounts.isEmpty
                ? (mailbox.scope == .all || mailbox.scope.accountID == mail.accountID)
                : filter.accounts.contains(mail.accountID)
        }
    }

    var scopedUnread: Int {
        if filter.accounts.isEmpty { return unreadCount(for: mailbox.scope) }
        return mails.count { $0.isUnread && $0.snoozedUntil == nil && filter.accounts.contains($0.accountID) }
    }

    func showUnreadInbox() {
        filter = FilterState(show: [.unread], accounts: filter.accounts)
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
    func remove(_ id: String, as kind: Removal = .archive, leavesFeed: Bool = true) -> Removed? {
        remove([id], as: kind, leavesFeed: leavesFeed).first
    }

    func restore(_ removed: Removed) {
        restore([removed])
    }

    /// Takes messages out of the lists the action takes them out of: the inbox when it leaves the
    /// inbox, the open folder when `leavesFeed`. Restore-type moves add them to the inbox. The result
    /// puts everything back in its original place.
    func remove(_ ids: some Collection<String>, as kind: Removal = .archive, leavesFeed: Bool = true) -> [Removed] {
        let set = Set(ids)
        var found: [String: Removed] = [:]
        if kind.leavesInbox {
            for (index, mail) in mails.enumerated() where set.contains(mail.id) {
                found[mail.id] = Removed(mail: mail, index: index, kind: kind)
            }
            mails.removeAll { set.contains($0.id) }
        }
        if leavesFeed {
            for (index, mail) in feedMails.enumerated() where set.contains(mail.id) {
                found[mail.id, default: Removed(mail: mail, kind: kind)].feedIndex = index
            }
            feedMails.removeAll { set.contains($0.id) }
        }
        if kind.entersInbox {
            for id in set where found[id] != nil || feedMails.contains(where: { $0.id == id }) {
                var item = found[id] ?? Removed(mail: feedMails.first { $0.id == id }!, kind: kind)
                guard !mails.contains(where: { $0.id == id }) else { continue }
                var mail = item.mail
                mail.isInInbox = true
                mails.append(mail)
                item.addedToInbox = true
                found[id] = item
            }
        }
        let removed = ids.compactMap { found[$0] }
        queue(kind.op, removed.map(\.mail.id), labelID: kind.labelID, fromLabelID: kind.fromLabelID)
        return removed
    }

    /// Puts removed messages back (ascending index, so every one lands where it was) and undoes them on
    /// the server.
    func restore(_ removed: [Removed]) {
        var undone: [Removal: [String]] = [:]
        for item in removed {
            if item.addedToInbox { mails.removeAll { $0.id == item.mail.id } }
        }
        for item in removed.sorted(by: { ($0.index ?? 0) < ($1.index ?? 0) }) {
            if let index = item.index, !mails.contains(where: { $0.id == item.mail.id }) {
                mails.insert(item.mail, at: min(index, mails.count))
            }
        }
        for item in removed.sorted(by: { ($0.feedIndex ?? 0) < ($1.feedIndex ?? 0) }) {
            if let index = item.feedIndex, !feedMails.contains(where: { $0.id == item.mail.id }) {
                feedMails.insert(item.mail, at: min(index, feedMails.count))
            }
            undone[item.kind, default: []].append(item.mail.id)
        }
        for (kind, ids) in undone {
            queue(kind.inverse, ids, labelID: kind.labelID, fromLabelID: kind.fromLabelID)
        }
    }

    /// Applies a change to a message wherever it's listed (inbox and the open folder).
    private func update(_ id: String, _ change: (inout Mail) -> Void) {
        if let index = mails.firstIndex(where: { $0.id == id }) { change(&mails[index]) }
        if let index = feedMails.firstIndex(where: { $0.id == id }) { change(&feedMails[index]) }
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
        guard let mail = mail(id: id), mail.isPinned != pinned else { return }
        update(id) { $0.isPinned = pinned }
        queue(pinned ? .pin : .unpin, [id])
    }

    func setUnread(_ id: String, _ unread: Bool) {
        guard let mail = mail(id: id), mail.isUnread != unread else { return }
        update(id) { $0.isUnread = unread }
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
        if !mails.contains(where: { $0.id == id }), date != nil, let mail = feedMails.first(where: { $0.id == id }) {
            // Snoozing from another folder: it comes back to the inbox when due, so it's tracked there.
            mails.append(mail)
        }
        guard let index = mails.firstIndex(where: { $0.id == id }), mails[index].snoozedUntil != date else { return }
        mails[index].snoozedUntil = date
        if let date {
            queue(.snooze, [id], until: date)
        } else {
            queue(.unsnooze, [id])
        }
    }

    // MARK: - Ask (preview library and offline search)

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

        var terms = Self.words(in: normalized)
        if terms.isEmpty, sync != nil { terms = [normalized] }
        let firstWord = normalized.split(separator: " ").first.map(String.init) ?? ""
        let isQuestion = normalized.hasSuffix("?") || Self.questionWords.contains(firstWord)
        // Build the searchable string once per message, independent of query length.
        let candidates = inboxMails.filter { filter.matches($0, scope: .all) }
        let scored = candidates.compactMap { mail -> (String, Int)? in
            let text = mail.searchText
            let score = terms.count { text.contains($0) }
            return score > 0 ? (mail.id, score) : nil
        }

        if isQuestion && sync == nil {
            // Rephrased library questions still answer, but only with real overlap. No source, no answer.
            let best = askLibrary
                .map { qa in (qa, Set(Self.words(in: qa.question)).intersection(terms).count) }
                .max { $0.1 < $1.1 }
            if let best, best.1 >= 2 {
                return .answer(best.0)
            }
            return .notFound(closestIDs: scored.sorted { $0.1 > $1.1 }.prefix(3).map(\.0))
        }

        let allTerms = terms.isEmpty ? candidates.map(\.id) : scored.compactMap { $0.1 == terms.count ? $0.0 : nil }
        let hits = allTerms.isEmpty ? scored.sorted { $0.1 > $1.1 }.map(\.0) : allTerms
        guard !hits.isEmpty else { return .notFound(closestIDs: []) }
        return .results(title: hits.count == 1 ? "1 email" : "\(hits.count) emails", mailIDs: hits)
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
