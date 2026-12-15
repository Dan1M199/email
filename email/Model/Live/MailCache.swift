import Foundation
import SwiftData

/// One change to mail, as the backend's /v1/messages/actions understands it. Every store mutation that
/// should reach the provider becomes one of these, queued in the outbox until the server confirms (C13).
nonisolated struct MailOp: Codable, Equatable {
    enum Kind: String, Codable {
        case archive, unarchive, trash, untrash, read, unread, pin, unpin, snooze, unsnooze, move, unmove
    }

    let kind: Kind
    var ids: [String]
    var until: Date?
    var labelID: String?
    /// move / unmove: the label the mail leaves (nil = INBOX; TRASH, SPAM, a label, or ARCHIVE for none).
    var fromLabelID: String?

    /// Consecutive ops with the same kind and arguments go to the server as one request.
    func canMerge(with other: MailOp) -> Bool {
        kind == other.kind && until == other.until && labelID == other.labelID && fromLabelID == other.fromLabelID
    }
}

/// A move destination: one of the account's labels, or a system folder by its wire name.
struct MailLabel: Codable, Hashable, Identifiable {
    let id: String
    let name: String

    static let inbox = MailLabel(id: "INBOX", name: "Inbox")
    /// No destination label: moving here only takes the mail out of where it was.
    static let archive = MailLabel(id: "ARCHIVE", name: "Archive")
    static let junk = MailLabel(id: "SPAM", name: "Junk")
    static let trash = MailLabel(id: "TRASH", name: "Trash")

    var icon: Glyph {
        switch id {
        case Self.inbox.id: .pm(.inbox)
        case Self.archive.id: .pm(.archive)
        case Self.junk.id: .pm(.junk)
        case Self.trash.id: .pm(.delete)
        default: .sf("tag")
        }
    }
}

/// What taking a message out of a list did, so Undo can send the exact inverse.
enum Removal: Hashable {
    case archive
    case trash
    /// Into `MailLabel`, out of `from` (a source label; nil = INBOX).
    case move(MailLabel, from: String? = nil)

    var op: MailOp.Kind {
        switch self {
        case .archive: .archive
        case .trash: .trash
        case .move: .move
        }
    }

    var inverse: MailOp.Kind {
        switch self {
        case .archive: .unarchive
        case .trash: .untrash
        case .move: .unmove
        }
    }

    var labelID: String? {
        if case let .move(label, _) = self { return label.id }
        return nil
    }

    var fromLabelID: String? {
        if case let .move(_, from) = self { return from }
        return nil
    }

    /// The message leaves the inbox list.
    var leavesInbox: Bool {
        switch self {
        case .archive, .trash: true
        case let .move(label, from): label != .inbox && (from == nil || from == MailLabel.inbox.id)
        }
    }

    /// The message joins the inbox list (Restore, Not junk, Move to Inbox).
    var entersInbox: Bool {
        if case let .move(label, from) = self { return label == .inbox && from != nil && from != MailLabel.inbox.id }
        return false
    }
}

// MARK: - SwiftData cache (SPEC A4)

/// One coder pair for every cache payload: launch decodes every cached message, and each sync encodes
/// every changed one, so a fresh coder per row adds up.
nonisolated enum CachePayload {
    static let encoder = JSONEncoder()
    static let decoder = JSONDecoder()
}

/// A synced message as the server last described it, with local changes applied on top.
/// `hidden` rows were removed here (archive, delete, move) but the server hasn't confirmed yet,
/// so Undo can still bring them back.
@Model
final class CachedMessage {
    @Attribute(.unique) var id: String
    var accountID: String
    var receivedAt: Date
    var hidden: Bool
    /// MessageDTO as JSON.
    var payload: Data
    var bodyFetched: Bool
    var bodyAuthentication: Data?
    var bodyHTML: String?
    var bodyText: String?

    init(dto: MessageDTO) throws {
        id = dto.id
        accountID = dto.accountId
        receivedAt = dto.receivedAt
        hidden = false
        payload = try CachePayload.encoder.encode(dto)
        bodyFetched = false
    }

    var dto: MessageDTO? {
        try? CachePayload.decoder.decode(MessageDTO.self, from: payload)
    }

    func update(_ dto: MessageDTO) {
        guard let data = try? CachePayload.encoder.encode(dto), data != payload else { return }
        payload = data
        receivedAt = dto.receivedAt
    }
}

@Model
final class CachedAccount {
    @Attribute(.unique) var id: String
    var order: Int
    var payload: Data

    init(dto: AccountDTO, order: Int) throws {
        id = dto.id
        self.order = order
        payload = try CachePayload.encoder.encode(dto)
    }

    var dto: AccountDTO? {
        try? CachePayload.decoder.decode(AccountDTO.self, from: payload)
    }
}

/// The offline outbox: actions waiting for the server, replayed in order.
@Model
final class PendingOp {
    var createdAt: Date
    var payload: Data

    init(op: MailOp) throws {
        createdAt = .now
        payload = try CachePayload.encoder.encode(op)
    }

    var op: MailOp? {
        try? CachePayload.decoder.decode(MailOp.self, from: payload)
    }
}

enum MailCache {
    static func container() -> ModelContainer {
        let schema = Schema([CachedMessage.self, CachedAccount.self, PendingOp.self])
        do {
            return try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema))
        } catch {
            // The cache is disposable: if it can't open (e.g. after a schema change), start empty.
            assertionFailure("Mail cache failed to open: \(error)")
            return try! ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        }
    }
}
