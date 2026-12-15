import AuthenticationServices
import Foundation
import Observation
import SwiftData
import SwiftUI
import UIKit

/// Keeps the SwiftData cache and the MailStore in step with the backend (SPEC A2, C13):
/// - the app reads the cache first, so it opens instantly and works offline;
/// - every action is applied locally at once and queued in the outbox, then replayed in order;
/// - `/v1/sync` deltas (a change-number cursor) bring in what changed elsewhere.
@MainActor
@Observable
final class SyncEngine {
    enum Outcome: Equatable {
        case updated, offline, unreachable, failed

        /// The outcome for an error that means the backend didn't answer.
        init(noConnection kind: APIError.Kind) {
            self = kind == .unreachable ? .unreachable : .offline
        }
    }

    let store: MailStore
    private(set) var isSyncing = false
    private(set) var awaitingFirstSync = true
    /// When the last pull from the backend finished cleanly (the compact Inbox bar's "Updated" stamp).
    private(set) var lastSyncedAt: Date?

    @ObservationIgnored private let session: AppSession
    // SwiftData's main context does not retain its container. Keep the cache
    // alive through the initial sync and subsequent background refreshes.
    @ObservationIgnored private let container: ModelContainer
    private var context: ModelContext { container.mainContext }
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Outcome, Never>?
    /// When each message's last queued action reached the server. A delta fetched before that moment
    /// may describe the message as it was, so it's skipped for that message.
    @ObservationIgnored private var confirmedAt: [String: Date] = [:]
    /// Body downloads in flight, shared by prefetch and open so a message is never fetched twice.
    @ObservationIgnored private var bodyTasks: [String: Task<BodyDTO, Error>] = [:]
    /// Messages whose body is already in the SwiftData cache. Rows ask on every appearance, so this
    /// answers without a main-thread fetch (which would also load the row's whole HTML).
    @ObservationIgnored private var cachedBodyIDs: Set<String> = []
    /// Bodies of mail that has no cache row (folders read from the server), so scrolling back to one
    /// doesn't download it again. Small and cleared when full.
    @ObservationIgnored private var uncachedBodies: [String: BodyDTO] = [:]
    /// Rows that came into view, newest last; only the latest few are kept (scrolled-past ones drop).
    @ObservationIgnored private var prefetchQueue: [String] = []
    @ObservationIgnored private var prefetchesRunning = 0
    /// Why the last flush stopped early: no internet, or a backend that didn't answer.
    @ObservationIgnored private var flushStop: Outcome = .offline

    private var cursorKey: String { "syncCursor:\(session.serverURL.absoluteString)" }
    private var cursor: Int {
        get { UserDefaults.standard.integer(forKey: cursorKey) }
        set { UserDefaults.standard.set(newValue, forKey: cursorKey) }
    }

    private var api: APIClient { session.api }

    init(session: AppSession, container: ModelContainer) {
        self.session = session
        self.container = container
        container.mainContext.autosaveEnabled = false
        store = MailStore.live()
        store.sync = self
        loadCache()
    }

    // MARK: - Cache → store

    private func loadCache() {
        let accounts = (try? context.fetch(FetchDescriptor<CachedAccount>(sortBy: [SortDescriptor(\.order)]))) ?? []
        store.connectedAccounts = ConnectedAccount.named(accounts.compactMap(\.dto).map(Self.account))
        var descriptor = FetchDescriptor<CachedMessage>(predicate: #Predicate { !$0.hidden })
        // Leave every message's HTML on disk: only the open message needs it.
        descriptor.propertiesToFetch = [\.id, \.payload, \.bodyFetched, \.bodyText]
        let rows = (try? context.fetch(descriptor)) ?? []
        cachedBodyIDs = Set(rows.lazy.filter(\.bodyFetched).map(\.id))
        store.replaceAll(rows.compactMap { row in row.dto.map { Self.mail($0, body: row.bodyText) } })
    }

    /// Sign out: forget everything from this server.
    func reset() {
        flushTask?.cancel()
        syncTask?.cancel()
        try? context.delete(model: CachedMessage.self)
        try? context.delete(model: CachedAccount.self)
        try? context.delete(model: PendingOp.self)
        try? context.save()
        UserDefaults.standard.removeObject(forKey: cursorKey)
        UserDefaults.standard.removeObject(forKey: "folderCache")
        confirmedAt = [:]
        bodyTasks.values.forEach { $0.cancel() }
        bodyTasks = [:]
        cachedBodyIDs = []
        uncachedBodies = [:]
        prefetchQueue = []
    }

    // MARK: - Actions (called by MailStore)

    func perform(_ op: MailOp) {
        applyLocally(op)
        if let pending = try? PendingOp(op: op) {
            context.insert(pending)
        }
        try? context.save()
        scheduleFlush()
    }

    /// Mirrors the action in the cache so a relaunch shows the same thing as the screen.
    private func applyLocally(_ op: MailOp) {
        let ids = op.ids
        let rows = (try? context.fetch(FetchDescriptor<CachedMessage>(predicate: #Predicate { ids.contains($0.id) }))) ?? []
        for row in rows {
            // Moves only touch the inbox cache when they take mail out of (or back into) the inbox.
            let fromInbox = op.fromLabelID == nil || op.fromLabelID == MailLabel.inbox.id
            switch op.kind {
            case .archive, .trash:
                row.hidden = true
            case .move:
                if fromInbox && op.labelID != MailLabel.inbox.id { row.hidden = true }
            case .unarchive, .untrash:
                row.hidden = false
            case .unmove:
                if fromInbox { row.hidden = false }
            case .read, .unread, .pin, .unpin, .snooze, .unsnooze:
                guard var dto = row.dto else { continue }
                switch op.kind {
                case .read: dto.isRead = true
                case .unread: dto.isRead = false
                case .pin: dto.isPinned = true
                case .unpin: dto.isPinned = false
                case .snooze: dto.snoozedUntil = op.until
                default:
                    dto.snoozedUntil = nil
                    row.hidden = false
                }
                row.update(dto)
            }
        }
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task {
            // Gather a burst (multi-select, undo) into as few requests as possible.
            try? await Task.sleep(for: .milliseconds(150))
            flushTask = nil
            _ = await flush()
        }
    }

    private var pendingOps: [PendingOp] {
        (try? context.fetch(FetchDescriptor<PendingOp>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    private var pendingIDs: Set<String> {
        Set(pendingOps.compactMap(\.op).flatMap(\.ids))
    }

    /// Sends the outbox in order. Returns false when the server can't be reached (the rest waits).
    private func flush() async -> Bool {
        flushStop = .offline
        while true {
            let queue = pendingOps
            guard let first = queue.first, let firstOp = first.op else {
                if let first = queue.first {
                    context.delete(first)  // unreadable: drop it
                    try? context.save()
                    continue
                }
                return true
            }
            var batch = [first]
            var op = firstOp
            for next in queue.dropFirst() {
                guard let nextOp = next.op, nextOp.canMerge(with: op), op.ids.count + nextOp.ids.count <= 1000 else { break }
                op.ids += nextOp.ids
                batch.append(next)
            }
            do {
                struct Body: Encodable {
                    let op: String
                    let ids: [String]
                    let until: Date?
                    let labelId: String?
                }
                struct Response: Decodable { let messages: [MessageDTO] }
                let _: Response = try await api.post(
                    "/v1/messages/actions",
                    body: Body(op: op.kind.rawValue, ids: op.ids, until: op.until, labelId: op.labelID)
                )
                let now = Date.now
                for id in op.ids { confirmedAt[id] = now }
            } catch let error as APIError where error.kind.isNoConnection || error.kind == .unauthorized {
                if error.kind.isNoConnection { flushStop = Outcome(noConnection: error.kind) }
                return false
            } catch let error as APIError {
                if case .server(let status) = error.kind, status >= 500, status != 502 {
                    return false  // server trouble: try again later
                }
                // Refused (message gone at the provider, account needs sign-in, Gmail said no): the next sync
                // shows the real state. Dropping it keeps one bad action from blocking the queue.
                store.reportError("Couldn't \(op.kind.verb) in \(store.accountName(for: op.ids))")
            } catch {
                return false
            }
            for item in batch { context.delete(item) }
            try? context.save()
        }
    }

    // MARK: - Sync

    /// Sends the outbox, then pulls everything that changed. Concurrent calls share one run.
    @discardableResult
    func sync() async -> Outcome {
        if let syncTask { return await syncTask.value }
        let task = Task { await runSync() }
        syncTask = task
        let outcome = await task.value
        syncTask = nil
        return outcome
    }

    /// Pull to refresh: the server checks every provider now, then we pull.
    func refresh() async -> Outcome {
        guard await flush() else { return flushStop }
        do {
            try await api.send("POST", "/v1/sync/refresh", timeout: 30)
        } catch let error as APIError where error.kind.isNoConnection {
            return Outcome(noConnection: error.kind)
        } catch {
            // Still collect cached changes, but don't confirm a provider refresh that failed.
            let pull = await sync()
            return pull == .updated ? .failed : pull
        }
        return await sync()
    }

    private func runSync() async -> Outcome {
        isSyncing = true
        defer {
            isSyncing = false
            awaitingFirstSync = false
        }
        guard await flush() else { return flushStop }
        do {
            var more = true
            while more {
                let started = Date.now
                let delta: SyncDTO = try await api.get("/v1/sync", query: ["since": String(cursor), "limit": "500"])
                apply(delta, fetchedAt: started)
                cursor = delta.cursor
                more = delta.hasMore
            }
            lastSyncedAt = .now
            return .updated
        } catch let error as APIError where error.kind.isNoConnection {
            return Outcome(noConnection: error.kind)
        } catch {
            return .failed
        }
    }

    private func apply(_ delta: SyncDTO, fetchedAt: Date) {
        let pending = pendingIDs
        func isFresh(_ id: String) -> Bool {
            !pending.contains(id) && (confirmedAt[id].map { $0 < fetchedAt } ?? true)
        }

        // Accounts come whole.
        try? context.delete(model: CachedAccount.self)
        for (order, account) in delta.accounts.enumerated() {
            if let row = try? CachedAccount(dto: account, order: order) { context.insert(row) }
        }
        let liveAccounts = Set(delta.accounts.map(\.id))

        let ids = delta.messages.map(\.id) + delta.removed
        let existing = (try? context.fetch(FetchDescriptor<CachedMessage>(predicate: #Predicate { ids.contains($0.id) }))) ?? []
        var rows = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var upserts: [Mail] = []
        for dto in delta.messages where isFresh(dto.id) {
            if let row = rows[dto.id] {
                row.update(dto)
                row.hidden = false
            } else if let row = try? CachedMessage(dto: dto) {
                context.insert(row)
                rows[dto.id] = row
            }
            upserts.append(Self.mail(dto, body: rows[dto.id]?.bodyText))
        }
        var removed: Set<String> = []
        for id in delta.removed where isFresh(id) {
            if let row = rows[id] { context.delete(row) }
            removed.insert(id)
        }
        // Mail from accounts that were disconnected.
        try? context.delete(model: CachedMessage.self, where: #Predicate { !liveAccounts.contains($0.accountID) })
        try? context.save()

        let named = ConnectedAccount.named(delta.accounts.map(Self.account))
        if named != store.connectedAccounts {
            store.connectedAccounts = named
            store.accountsChanged()
        }
        withAnimation(DS.Motion.standard) {
            store.applyServer(upserts: upserts, removed: removed, liveAccountIDs: liveAccounts)
        }
    }

    // MARK: - Body, labels, send

    /// The email as sent: cached after the first download. A prefetch already under way is joined.
    func body(for mailID: String) async throws -> BodyDTO {
        if let cached = uncachedBodies[mailID] ?? cachedBody(mailID) { return cached }
        if let running = bodyTasks[mailID] { return try await running.value }
        let task = Task<BodyDTO, Error> { [api] in try await api.get("/v1/messages/\(mailID)/body") }
        bodyTasks[mailID] = task
        defer { bodyTasks[mailID] = nil }
        let body = try await task.value
        let id = mailID
        if let row = try? context.fetch(FetchDescriptor<CachedMessage>(predicate: #Predicate { $0.id == id })).first {
            row.bodyAuthentication = body.authentication.flatMap { try? JSONEncoder().encode($0) }
            row.bodyFetched = true
            row.bodyHTML = body.html
            row.bodyText = body.text
            try? context.save()
            cachedBodyIDs.insert(mailID)
        } else {
            if uncachedBodies.count >= Self.uncachedBodyLimit { uncachedBodies.removeAll() }
            uncachedBodies[mailID] = body
        }
        store.setBodyText(mailID, body.text)
        return body
    }

    private func cachedBody(_ mailID: String) -> BodyDTO? {
        guard cachedBodyIDs.contains(mailID) else { return nil }
        let id = mailID
        guard let row = try? context.fetch(FetchDescriptor<CachedMessage>(predicate: #Predicate { $0.id == id })).first,
              row.bodyFetched else { return nil }
        let checks = row.bodyAuthentication.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        return BodyDTO(authentication: checks, html: row.bodyHTML, text: row.bodyText)
    }

    /// Prefetch before the tap (C11): rows ask as they come into view and again on touch-down, so the
    /// message is usually ready before it opens. Two at a time, latest rows first; `urgent` (a finger
    /// is on the row) jumps the queue.
    func prefetchBody(_ mailID: String, urgent: Bool = false) {
        guard bodyTasks[mailID] == nil, !cachedBodyIDs.contains(mailID), uncachedBodies[mailID] == nil else { return }
        prefetchQueue.removeAll { $0 == mailID }
        prefetchQueue.append(mailID)
        if prefetchQueue.count > Self.prefetchDepth { prefetchQueue.removeFirst(prefetchQueue.count - Self.prefetchDepth) }
        if urgent {
            prefetchQueue.removeLast()
            Task { _ = try? await body(for: mailID) }
            return
        }
        pumpPrefetch()
    }

    private static let prefetchDepth = 10
    private static let uncachedBodyLimit = 40
    private static let prefetchConcurrency = 2

    private func pumpPrefetch() {
        while prefetchesRunning < Self.prefetchConcurrency, let id = prefetchQueue.popLast() {
            prefetchesRunning += 1
            Task {
                _ = try? await body(for: id)
                prefetchesRunning -= 1
                pumpPrefetch()
            }
        }
    }

    // MARK: - Folders (C2.2)

    /// The account's folders with counts, roles first then labels in tree order.
    func folders(accountID: String) async throws -> [FolderInfo] {
        let folders: [FolderDTO] = try await api.get("/v1/accounts/\(accountID)/folders")
        return folders.map(\.info).nested()
    }

    /// One page of a folder: for one account, or a role across every account (All mail).
    func folderPage(_ selection: MailboxSelection, cursor: String?) async throws -> (mails: [Mail], cursor: String?) {
        var query = ["limit": "30"]
        if let id = selection.scope.accountID { query["account_id"] = id }
        if let cursor { query["cursor"] = cursor }
        let page: FolderPageDTO = try await api.get("/v1/folders/\(selection.folder.wireID)/messages", query: query)
        return (page.messages.map { Self.mail($0, body: nil) }, page.cursor)
    }

    func createFolder(accountID: String, name: String, parentID: String?) async throws -> [FolderInfo] {
        struct Body: Encodable { let name: String; let parentId: String? }
        let folders: [FolderDTO] = try await api.post("/v1/accounts/\(accountID)/folders", body: Body(name: name, parentId: parentID))
        return folders.map(\.info).nested()
    }

    func renameFolder(accountID: String, labelID: String, name: String) async throws -> [FolderInfo] {
        struct Body: Encodable { let name: String }
        let folders: [FolderDTO] = try await api.patch("/v1/accounts/\(accountID)/folders/\(labelID)", body: Body(name: name))
        return folders.map(\.info).nested()
    }

    func deleteFolder(accountID: String, labelID: String) async throws -> [FolderInfo] {
        let folders: [FolderDTO] = try await api.delete("/v1/accounts/\(accountID)/folders/\(labelID)")
        return folders.map(\.info).nested()
    }

    /// Settings → the account → Name. Empty clears it.
    func setNickname(accountID: String, nickname: String) async throws {
        struct Body: Encodable { let nickname: String }
        let dto: AccountDTO = try await api.patch("/v1/accounts/\(accountID)", body: Body(nickname: nickname))
        var accounts = store.connectedAccounts
        if let index = accounts.firstIndex(where: { $0.id == accountID }) {
            accounts[index].nickname = dto.nickname
        }
        store.connectedAccounts = ConnectedAccount.named(accounts)
        // Keep the cache in step, so a relaunch shows the new name before the next sync.
        let id = accountID
        if let row = try? context.fetch(FetchDescriptor<CachedAccount>(predicate: #Predicate { $0.id == id })).first {
            row.payload = (try? CachePayload.encoder.encode(dto)) ?? row.payload
            try? context.save()
        }
    }

    /// Sends now (the caller already waited out the Undo window, C7). Keeps running briefly if the app
    /// goes to the background mid-send.
    func send(_ draft: ComposeDraft) async throws {
        guard let account = store.account(id: draft.from) else {
            throw APIError(kind: .server(0), message: "Connect an account to send from it")
        }
        struct Body: Encodable {
            let accountId: String
            let to: [String]
            let cc: [String]
            let subject: String
            let body: String
            let replyToId: String?
        }
        struct Response: Decodable { let id: String }
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "send")
        defer { UIApplication.shared.endBackgroundTask(backgroundTask) }
        let _: Response = try await api.post(
            "/v1/messages/send",
            body: Body(
                accountId: account.id,
                to: Self.addresses(draft.to),
                cc: [],
                subject: draft.subject,
                body: draft.body,
                replyToId: draft.replyToID
            )
        )
    }

    private static func addresses(_ field: String) -> [String] {
        field.split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Accounts

    enum ConnectResult: Equatable {
        case connected, cancelled
        case failed(String)
    }

    /// Google or Microsoft sign-in in a browser sheet (Gmail, Outlook). The backend does the OAuth
    /// exchange and keeps the tokens; the sheet closes when the backend redirects to `emaildan://oauth?status=…`.
    func connectWithSignIn(
        _ kind: AccountKind,
        using authSession: WebAuthenticationSession,
        loginHint: String? = nil
    ) async -> ConnectResult {
        struct Body: Encodable { let loginHint: String? }
        do {
            let connect: ConnectDTO = try await api.post("/v1/accounts/\(kind.rawValue)/connect", body: Body(loginHint: loginHint))
            guard let url = URL(string: connect.authUrl) else { return .failed("The server sent a bad sign-in link") }
            let callback = try await authSession.authenticate(
                using: url,
                callback: .customScheme(connect.callbackScheme),
                preferredBrowserSession: .shared,
                additionalHeaderFields: [:]
            )
            let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let status = items.first { $0.name == "status" }?.value
            switch status {
            case "ok":
                // Waits for the server's first sync of the mailbox, then pulls it.
                _ = await refresh()
                return .connected
            case "cancelled":
                return .cancelled
            default:
                return .failed(items.first { $0.name == "message" }?.value ?? "\(kind.providerName) sign-in failed")
            }
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return .cancelled
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// iCloud has no sign-in page for other apps: the address and an app-specific password go to the
    /// backend once, which checks them with iCloud and keeps the password (never stored on the phone).
    func connectICloud(email: String, password: String) async -> ConnectResult {
        struct Body: Encodable { let email: String; let password: String }
        do {
            let _: AccountDTO = try await api.post("/v1/accounts/icloud/connect", body: Body(email: email, password: password))
            // Waits for the server's first sync of the mailbox, then pulls it.
            _ = await refresh()
            return .connected
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Forgets the account on the server (Gmail itself is untouched) and drops its mail here.
    func disconnect(_ account: ConnectedAccount) async -> Bool {
        do {
            try await api.send("DELETE", "/v1/accounts/\(account.id)")
            store.folders[account.id] = nil
            await sync()
            return true
        } catch {
            return false
        }
    }

    // MARK: - Mapping

    static func account(_ dto: AccountDTO) -> ConnectedAccount {
        ConnectedAccount(
            id: dto.id,
            kind: AccountKind(provider: dto.provider),
            email: dto.email,
            nickname: dto.nickname,
            needsReauth: dto.status == "needs_reauth",
            lastSyncAt: dto.lastSyncAt
        )
    }

    static func mail(_ dto: MessageDTO, body: String?) -> Mail {
        let classification = dto.classification
        let category = MailCategory(wire: classification?.category)
        let needsAction = NeedsAction(wire: classification?.needsAction)
        return Mail(
            id: dto.id,
            account: AccountKind(provider: dto.provider),
            accountID: dto.accountId,
            threadID: dto.threadId,
            fromName: dto.fromName.isEmpty ? dto.fromEmail : dto.fromName,
            fromEmail: dto.fromEmail,
            initials: initials(dto.fromName.isEmpty ? dto.fromEmail : dto.fromName),
            recipients: "To " + recipientsLine(dto.to),
            receivedAt: dto.receivedAt,
            subject: dto.subject.isEmpty ? "(No subject)" : dto.subject,
            snippet: dto.snippet,
            body: paragraphs(body),
            tag: classification == nil ? "" : category.tag(needsAction: needsAction),
            category: category,
            needsAction: needsAction,
            priority: MailPriority(rawValue: classification?.priority ?? "") ?? .normal,
            isUnread: !dto.isRead,
            isPinned: dto.isPinned,
            hasAttachments: dto.hasAttachments,
            // TODO(spec): M5 reads VIPs from the Sender table.
            isVIP: false,
            hasListUnsubscribe: dto.hasListUnsubscribe,
            summary: classification?.summary,
            replies: classification?.suggestedReplies,
            drop: classification.flatMap { result in
                guard let raw = result.dropSuggestion, let suggestion = DropAction(rawValue: raw) else { return nil }
                return Mail.DropInfo(order: (MailPriority(rawValue: result.priority ?? "") ?? .normal).rank, suggestion: suggestion,
                    summary: result.summary ?? dto.snippet, reason: result.dropReason ?? "", draft: result.draftReply)
            },
            cc: dto.cc.isEmpty ? nil : recipientsLine(dto.cc),
            snoozedUntil: dto.snoozedUntil,
            isInInbox: dto.inInbox ?? true,
            toInitials: dto.to.first.map { initials($0.name.isEmpty ? $0.email : $0.name) } ?? "?",
            toList: dto.to,
            ccList: dto.cc
        )
    }

    static func paragraphs(_ text: String?) -> [String] {
        guard let text, !text.isEmpty else { return [] }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// "PS" from "Priya Shah", "N" from "news@shop.example".
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "@" || $0 == "_" })
            .filter { $0.first?.isLetter == true || $0.first?.isNumber == true }
        let letters = name.contains("@") && !name.contains(" ")
            ? words.prefix(1).compactMap(\.first)
            : words.prefix(2).compactMap(\.first)
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }

    /// "Priya Shah", "Priya Shah and 3 others".
    static func recipientsLine(_ list: [AddressDTO]) -> String {
        guard let first = list.first else { return "undisclosed recipients" }
        let name = first.name.isEmpty ? first.email : first.name
        switch list.count {
        case 1: return name
        case 2: return "\(name) and 1 other"
        default: return "\(name) and \(list.count - 1) others"
        }
    }
}

// MARK: - Wire values

extension AccountKind {
    init(provider: String) {
        switch provider {
        case "icloud": self = .icloud
        case "outlook": self = .outlook
        default: self = .gmail
        }
    }
}

extension MailCategory {
    /// Backend snake_case ("needs_reply").
    init(wire: String?) {
        switch wire {
        case "needs_reply": self = .needsReply
        case "people": self = .people
        case "bills": self = .bills
        case "receipts": self = .receipts
        case "newsletters": self = .newsletters
        case "promos": self = .promos
        default: self = .other
        }
    }

    func tag(needsAction: NeedsAction) -> String {
        switch self {
        case .needsReply: "Reply needed"
        case .people: "People"
        case .bills: needsAction == .pay ? "Bill due" : "Bills"
        case .receipts: "Receipt"
        case .newsletters: "Newsletter"
        case .promos: "Promo"
        case .other: needsAction == .sign ? "To sign" : "Other"
        }
    }
}

extension NeedsAction {
    init(wire: String?) {
        self = NeedsAction(rawValue: wire ?? "") ?? .none
    }
}

extension MailOp.Kind {
    /// "Couldn't archive in Gmail".
    var verb: String {
        switch self {
        case .archive: "archive"
        case .unarchive: "move back to the inbox"
        case .trash: "delete"
        case .untrash: "restore"
        case .read: "mark read"
        case .unread: "mark unread"
        case .pin: "pin"
        case .unpin: "unpin"
        case .snooze: "snooze"
        case .unsnooze: "unsnooze"
        case .move, .unmove: "move"
        }
    }
}
