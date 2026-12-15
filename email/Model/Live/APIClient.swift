import Foundation

// MARK: - Wire types (backend/app/schemas.py)

// Plain data, nonisolated so the SwiftData cache models (which are nonisolated) can encode them.

nonisolated struct AccountDTO: Codable, Hashable {
    let id: String
    let provider: String
    let email: String
    let label: String
    var nickname: String?
    let status: String
    let lastSyncAt: Date?
}

nonisolated struct AddressDTO: Codable, Hashable {
    let name: String
    let email: String
}

/// SPEC A3 classification. Null until M5 runs the classifier.
nonisolated struct ClassificationDTO: Codable, Hashable {
    var category: String?
    var priority: String?
    var needsAction: String?
    var summary: String?
    var suggestedReplies: [String]?
    var dropSuggestion: String?
    var dropReason: String?
    var draftReply: String?
}

nonisolated struct MessageDTO: Codable, Hashable {
    let id: String
    let accountId: String
    let provider: String
    let threadId: String
    let fromName: String
    let fromEmail: String
    let to: [AddressDTO]
    let cc: [AddressDTO]
    let subject: String
    let snippet: String
    let receivedAt: Date
    var isRead: Bool
    var isPinned: Bool
    let hasAttachments: Bool
    var snoozedUntil: Date?
    let hasListUnsubscribe: Bool
    /// False for mail read from another folder (Sent, Archive, a label…). Missing in older cache rows.
    var inInbox: Bool?
    let classification: ClassificationDTO?
}

struct SyncDTO: Decodable {
    let cursor: Int
    let hasMore: Bool
    let accounts: [AccountDTO]
    let messages: [MessageDTO]
    let removed: [String]
}

struct TokenDTO: Decodable {
    let token: String
    let expiresAt: Date
}

struct ConnectDTO: Decodable {
    let authUrl: String
    let callbackScheme: String
}

struct BodyDTO: Codable {
    var authentication: [String: String]? = nil
    let html: String?
    let text: String?
}
