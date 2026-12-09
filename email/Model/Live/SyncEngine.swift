import AuthenticationServices
import Foundation
import Observation
import SwiftData
import SwiftUI
import UIKit

/// A connected mailbox as Settings, Compose and the switcher show it.
struct ConnectedAccount: Identifiable, Hashable {
    let id: String
    let kind: AccountKind
    let email: String
    let needsReauth: Bool
    let lastSyncAt: Date?
}

/// Keeps the SwiftData cache and the MailStore in step with the backend (SPEC A2, C13):
/// - the app reads the cache first, so it opens instantly and works offline;
/// - every action is applied locally at once and queued in the outbox, then replayed in order;
/// - `/v1/sync` deltas (a change-number cursor) bring in what changed elsewhere.
@MainActor
@Observable
final class SyncEngine {
    enum Outcome: Equatable {
        case updated, offline, failed
    }

    let store: MailStore
    private(set) var isSyncing = false

    @ObservationIgnored private let session: AppSession
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Outcome, Never>?
    @ObservationIgnored private var labelCache: [String: [MailLabel]] = [:]
    /// When each message's last queued action reached the server. A delta fetched before that moment
    /// may describe the message as it was, so it's skipped for that message.
    @ObservationIgnored private var confirmedAt: [String: Date] = [:]

    private var cursorKey: String { "syncCursor:\(session.serverURL.absoluteString)" }
    private var cursor: Int {
        get { UserDefaults.standard.integer(forKey: cursorKey) }
        set { UserDefaults.standard.set(newValue, forKey: cursorKey) }
    }

    private var api: APIClient { session.api }

    init(session: AppSession, container: ModelContainer) {
        self.session = session
        context = container.mainContext
        context.autosaveEnabled = false
        store = MailStore.live()
        store.sync = self
        loadCache()
    }

    // MARK: - Cache → store

    private func loadCache() {
        let accounts = (try? context.fetch(FetchDescriptor<CachedAccount>(sortBy: [SortDescriptor(\.order)]))) ?? []
        store.connectedAccounts = accounts.compactMap(\.dto).map(Self.account)
        let rows = (try? context.fetch(FetchDescriptor<CachedMessage>(predicate: #Predicate { !$0.hidden }))) ?? []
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
        labelCache = [:]
        confirmedAt = [:]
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
            switch op.kind {
            case .archive, .trash, .move:
                row.hidden = true
            case .unarchive, .untrash, .unmove:
                row.hidden = false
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
            } catch let error as APIError where error.kind == .offline || error.kind == .unauthorized {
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
        guard await flush() else { return .offline }
        do {
            try await api.send("POST", "/v1/sync/refresh", timeout: 30)
        } catch let error as APIError where error.kind == .offline {
            return .offline
        } catch {
            // The pull below still shows whatever the server has.
        }
        return await sync()
    }

    private func runSync() async -> Outcome {
        isSyncing = true
        defer { isSyncing = false }
        guard await flush() else { return .offline }
        do {
            var more = true
            while more {
                let started = Date.now
                let delta: SyncDTO = try await api.get("/v1/sync", query: ["since": String(cursor), "limit": "500"])
                apply(delta, fetchedAt: started)
                cursor = delta.cursor
                more = delta.hasMore
            }
            return .updated
        } catch let error as APIError where error.kind == .offline {
            return .offline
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

        store.connectedAccounts = delta.accounts.map(Self.account)
        withAnimation(DS.Motion.standard) {
            store.applyServer(upserts: upserts, removed: removed, liveAccountIDs: liveAccounts)
        }
    }

    // MARK: - Body, labels, send

    /// The email as sent: cached after the first download.
    func body(for mailID: String) async throws -> BodyDTO {
        let id = mailID
        let row = try? context.fetch(FetchDescriptor<CachedMessage>(predicate: #Predicate { $0.id == id })).first
        if let row, row.bodyFetched {
            return BodyDTO(html: row.bodyHTML, text: row.bodyText)
        }
        let body: BodyDTO = try await api.get("/v1/messages/\(mailID)/body")
        if let row {
            row.bodyFetched = true
            row.bodyHTML = body.html
            row.bodyText = body.text
            try? context.save()
        }
        store.setBodyText(mailID, body.text)
        return body
    }

    func labels(accountID: String) async throws -> [MailLabel] {
        if let cached = labelCache[accountID] { return cached }
        let labels: [MailLabel] = try await api.get("/v1/accounts/\(accountID)/labels")
        labelCache[accountID] = labels
        return labels
    }

    /// Sends now (the caller already waited out the Undo window, C7). Keeps running briefly if the app
    /// goes to the background mid-send.
    func send(_ draft: ComposeDraft) async throws {
        guard let account = store.connectedAccounts.first(where: { $0.kind == draft.from }) else {
            throw APIError(kind: .server(0), message: "Connect \(draft.from.name) to send from it")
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

    /// Google sign-in in a browser sheet. The backend does the OAuth exchange and keeps the tokens; the
    /// sheet closes when the backend redirects to `emaildan://oauth?status=…`.
    func connectGmail(using authSession: WebAuthenticationSession, loginHint: String? = nil) async -> ConnectResult {
        struct Body: Encodable { let loginHint: String? }
        do {
            let connect: ConnectDTO = try await api.post("/v1/accounts/gmail/connect", body: Body(loginHint: loginHint))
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
                return .failed(items.first { $0.name == "message" }?.value ?? "Google sign-in failed")
            }
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return .cancelled
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Forgets the account on the server (Gmail itself is untouched) and drops its mail here.
    func disconnect(_ account: ConnectedAccount) async -> Bool {
        do {
            try await api.send("DELETE", "/v1/accounts/\(account.id)")
            labelCache[account.id] = nil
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
            cc: dto.cc.isEmpty ? nil : recipientsLine(dto.cc),
            snoozedUntil: dto.snoozedUntil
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
