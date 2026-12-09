import Foundation
import SwiftData

/// One change to mail, as the backend's /v1/messages/actions understands it. Every store mutation that
/// should reach the provider becomes one of these, queued in the outbox until the server confirms (C13).
struct MailOp: Codable, Equatable {
    enum Kind: String, Codable {
        case archive, unarchive, trash, untrash, read, unread, pin, unpin, snooze, unsnooze, move, unmove
    }

    let kind: Kind
    var ids: [String]
    var until: Date?
    var labelID: String?

    /// Consecutive ops with the same kind and arguments go to the server as one request.
    func canMerge(with other: MailOp) -> Bool {
        kind == other.kind && until == other.until && labelID == other.labelID
    }
}

/// A Gmail label (or, from M4, a folder) to move mail to.
struct MailLabel: Codable, Hashable, Identifiable {
    let id: String
    let name: String
}

/// What removing a message from the inbox did, so Undo can send the exact inverse.
enum Removal: Hashable {
    case archive
    case trash
    case move(MailLabel)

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
        if case let .move(label) = self { return label.id }
        return nil
    }
}

// MARK: - SwiftData cache (SPEC A4)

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
    var bodyHTML: String?
    var bodyText: String?

    init(dto: MessageDTO) throws {
        id = dto.id
        accountID = dto.accountId
        receivedAt = dto.receivedAt
        hidden = false
        payload = try JSONEncoder().encode(dto)
        bodyFetched = false
    }

    var dto: MessageDTO? {
        try? JSONDecoder().decode(MessageDTO.self, from: payload)
    }

    func update(_ dto: MessageDTO) {
        guard let data = try? JSONEncoder().encode(dto), data != payload else { return }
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
        payload = try JSONEncoder().encode(dto)
    }

    var dto: AccountDTO? {
        try? JSONDecoder().decode(AccountDTO.self, from: payload)
    }
}

/// The offline outbox: actions waiting for the server, replayed in order.
@Model
final class PendingOp {
    var createdAt: Date
    var payload: Data

    init(op: MailOp) throws {
        createdAt = .now
        payload = try JSONEncoder().encode(op)
    }

    var op: MailOp? {
        try? JSONDecoder().decode(MailOp.self, from: payload)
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
