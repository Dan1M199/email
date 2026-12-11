import Foundation

// MARK: - Accounts

/// A connected mailbox. Several can share a provider (two Gmails), so everything keys on `id`;
/// `kind` only decides the badge color and letter (B1).
struct ConnectedAccount: Identifiable, Hashable {
    let id: String
    let kind: AccountKind
    let email: String
    /// The owner's own name for it ("Work"), set in Settings → the account → Name.
    var nickname: String?
    let needsReauth: Bool
    let lastSyncAt: Date?
    /// What the switcher, row tags and Settings call it. Resolved across all accounts (`named`).
    var name: String = ""

    /// Names every account: its nickname; else the provider name when it's the only one of its kind;
    /// else the address's local part ("dan.work"), so two Gmails never read the same.
    static func named(_ accounts: [ConnectedAccount]) -> [ConnectedAccount] {
        let perKind = Dictionary(grouping: accounts, by: \.kind).mapValues(\.count)
        return accounts.map { account in
            var account = account
            if let nickname = account.nickname, !nickname.isEmpty {
                account.name = nickname
            } else if perKind[account.kind, default: 0] > 1 {
                account.name = String(account.email.split(separator: "@").first ?? Substring(account.email))
            } else {
                account.name = account.kind.name
            }
            return account
        }
    }

    /// Preview data: one account per provider, IDs matching the mock mail's `account` field.
    static let preview: [ConnectedAccount] = named(AccountKind.mailAccounts.map {
        ConnectedAccount(id: $0.rawValue, kind: $0, email: $0.demoAddress, needsReauth: false, lastSyncAt: .now)
    })
}

/// What the Inbox shows mail from: every account together, or one account.
enum MailboxScope: Hashable, Codable {
    case all
    case account(String)

    var key: String {
        switch self {
        case .all: "all"
        case let .account(id): id
        }
    }

    var accountID: String? {
        if case let .account(id) = self { return id }
        return nil
    }
}

// MARK: - Folders

/// The folders every provider has, mapped to its own names by the backend (Gmail SPAM → Junk,
/// Outlook Deleted Items → Trash). In switcher order.
enum FolderRole: String, Codable, CaseIterable, Identifiable {
    case inbox, starred, snoozed, sent, drafts, archive, junk, trash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .starred: "Starred"
        case .snoozed: "Snoozed"
        case .sent: "Sent"
        case .drafts: "Drafts"
        case .archive: "Archive"
        case .junk: "Junk"
        case .trash: "Trash"
        }
    }

    var icon: Glyph {
        switch self {
        case .inbox: .pm(.inbox)
        case .starred: .pm(.pin)
        case .snoozed: .pm(.snooze)
        case .sent: .pm(.send)
        case .drafts: .pm(.file)
        case .archive: .pm(.archive)
        case .junk: .pm(.junk)
        case .trash: .pm(.delete)
        }
    }

    enum CountStyle { case unread, total, none }

    /// Which number a folder row shows: unread where new mail matters, a total for Drafts and
    /// Snoozed (all of it is waiting on you), nothing for Sent, Archive and Trash.
    var countStyle: CountStyle {
        switch self {
        case .inbox, .starred, .junk: .unread
        case .drafts, .snoozed: .total
        case .sent, .archive, .trash: .none
        }
    }

    /// The label mail leaves when it's moved out of this folder (wire value, A2). `ARCHIVE` means
    /// it leaves nothing: Sent, Starred and Archive views only add the new label.
    var sourceLabel: String {
        switch self {
        case .inbox: "INBOX"
        case .junk: "SPAM"
        case .trash: "TRASH"
        case .starred, .snoozed, .sent, .drafts, .archive: MailLabel.archive.id
        }
    }

    /// Empty state copy.
    var emptyTitle: String {
        switch self {
        case .inbox: "Inbox zero"
        case .starred: "Nothing starred"
        case .snoozed: "Nothing snoozed"
        case .sent: "Nothing sent yet"
        case .drafts: "No drafts"
        case .archive: "Archive is empty"
        case .junk: "No junk"
        case .trash: "Trash is empty"
        }
    }

    var emptyMessage: String {
        switch self {
        case .inbox: "Nothing left. Enjoy the quiet."
        case .starred: "Pin an email to find it here."
        case .snoozed: "Snoozed mail waits here until it's due."
        case .sent: "Mail you send shows up here."
        case .drafts: "Unsent mail shows up here."
        case .archive: "Archived mail shows up here."
        case .junk: "Mail your provider flags as junk lands here."
        case .trash: "Deleted mail waits here before your provider removes it."
        }
    }
}

/// One folder: a role (shared by every provider) or one account's own label.
enum FolderRef: Hashable, Codable {
    case role(FolderRole)
    case label(id: String, name: String)

    static let inbox = FolderRef.role(.inbox)

    var key: String {
        switch self {
        case let .role(role): role.rawValue
        case let .label(id, _): "label:\(id)"
        }
    }

    var name: String {
        switch self {
        case let .role(role): role.title
        case let .label(_, name): name
        }
    }

    var role: FolderRole? {
        if case let .role(role) = self { return role }
        return nil
    }

    var labelID: String? {
        if case let .label(id, _) = self { return id }
        return nil
    }

    var icon: Glyph { role?.icon ?? .sf("tag") }

    /// The wire value for the folder's own messages endpoint (`/v1/folders/{folder}/messages`).
    var wireID: String { role?.rawValue ?? labelID ?? "" }

    /// The label mail leaves when moved out of this folder.
    var sourceLabel: String { role?.sourceLabel ?? labelID ?? "INBOX" }

    var countStyle: FolderRole.CountStyle { role?.countStyle ?? .unread }
}

/// What the Inbox is showing: a scope and a folder in it. Persisted, so the app reopens on it (C2.2).
struct MailboxSelection: Hashable, Codable {
    var scope: MailboxScope = .all
    var folder: FolderRef = .inbox

    var isInbox: Bool { folder == .inbox }
    /// Folders whose mail is already on the phone (synced) rather than paged from the server.
    var isLocal: Bool { folder == .inbox || folder == .role(.snoozed) }
    var key: String { "\(scope.key)/\(folder.key)" }
}

/// A folder as the switcher lists it (`GET /v1/accounts/{id}/folders`, or combined for All mail).
struct FolderInfo: Identifiable, Hashable, Codable {
    let ref: FolderRef
    let path: String
    let parentID: String?
    var unread: Int?
    var total: Int?
    /// Nesting depth for labels ("Work/Clients" = 1).
    var depth = 0

    var id: String { ref.key }
    var name: String { ref.name }

    /// The number its row shows, or nil for none.
    var count: Int? {
        switch ref.countStyle {
        case .unread: unread.flatMap { $0 > 0 ? $0 : nil }
        case .total: total.flatMap { $0 > 0 ? $0 : nil }
        case .none: nil
        }
    }
}

/// A folder pinned to the switcher's first page, under its account (long-press → Add to favorites).
struct FavoriteFolder: Codable, Hashable, Identifiable {
    let scope: MailboxScope
    let folder: FolderRef

    var id: String { "\(scope.key)/\(folder.key)" }
    var selection: MailboxSelection { MailboxSelection(scope: scope, folder: folder) }
}

/// Paging state for a folder read from the server.
enum FeedPhase: Equatable {
    case idle, loading, loaded, failed(String)
}

// MARK: - Wire

struct FolderDTO: Decodable, Hashable {
    let id: String
    let role: FolderRole?
    let name: String
    let path: String
    let parentId: String?
    let unread: Int?
    let total: Int?

    var info: FolderInfo {
        FolderInfo(
            ref: role.map(FolderRef.role) ?? .label(id: id, name: name),
            path: path, parentID: parentId, unread: unread, total: total
        )
    }
}

struct FolderPageDTO: Decodable {
    let messages: [MessageDTO]
    let cursor: String?
}

extension Array where Element == FolderInfo {
    /// Labels in tree order with their depth set (parents before children), roles first.
    func nested() -> [FolderInfo] {
        let roles = filter { $0.ref.role != nil }
        let labels = filter { $0.ref.role == nil }
        let ids = Set(labels.compactMap(\.ref.labelID))
        let children = Dictionary(grouping: labels) { label in label.parentID.flatMap { ids.contains($0) ? $0 : nil } ?? "" }
        var ordered: [FolderInfo] = []
        func walk(_ parent: String, depth: Int) {
            for var folder in (children[parent] ?? []).sorted(by: { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }) {
                folder.depth = depth
                ordered.append(folder)
                if let id = folder.ref.labelID { walk(id, depth: depth + 1) }
            }
        }
        walk("", depth: 0)
        return roles + ordered
    }
}
