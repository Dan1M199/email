import Foundation

// MARK: - Classification enums (SPEC A3)

enum MailCategory: String, Codable {
    case needsReply, people, bills, receipts, newsletters, promos, other
}

enum NeedsAction: String, Codable {
    case reply, pay, sign, none
}

enum MailPriority: String, Codable {
    case urgent, high, normal, low

    var rank: Int {
        switch self {
        case .urgent: 0
        case .high: 1
        case .normal: 2
        case .low: 3
        }
    }

    var isPriority: Bool { self == .urgent || self == .high }
}

enum DropAction: String, Codable, CaseIterable, Identifiable {
    case archive, snooze, reply, keep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .archive: "Archive"
        case .snooze: "Snooze"
        case .reply: "Reply"
        case .keep: "Keep"
        }
    }

    /// Past tense, used for toasts and the finish tally ("Same action, same name", C1).
    var pastTense: String {
        switch self {
        case .archive: "Archived"
        case .snooze: "Snoozed"
        case .reply: "Replied"
        case .keep: "Kept"
        }
    }

    var systemImage: String {
        switch self {
        case .archive: "arrow.left"
        case .snooze: "arrow.up"
        case .reply: "arrow.down"
        case .keep: "arrow.right"
        }
    }
}

// MARK: - Mail

struct Mail: Identifiable, Hashable {
    struct Bill: Decodable, Hashable {
        let amount: String
        let due: String
    }

    /// Morning Drop classification for this message (A3 `drop_suggestion` + reason).
    struct DropInfo: Decodable, Hashable {
        let order: Int
        let suggestion: DropAction
        let summary: String
        let reason: String
        var draft: String?
        var snoozeDays: Int?
    }

    let id: String
    /// The provider, for the badge color (B1).
    let account: AccountKind
    /// The account it belongs to (`ConnectedAccount.id`); preview data uses the provider name.
    var accountID: String
    var threadID: String?
    let fromName: String
    let fromEmail: String
    let initials: String
    let recipients: String
    let receivedAt: Date
    let subject: String
    let snippet: String
    /// Plain-text paragraphs. Live mail fills this once the body has been downloaded (forward, search).
    var body: [String]
    /// Category tag ("Reply needed"); empty until the message is classified (M5).
    let tag: String
    let category: MailCategory
    var needsAction: NeedsAction
    var priority: MailPriority
    var isUnread: Bool
    var isPinned: Bool
    let hasAttachments: Bool
    let isVIP: Bool
    /// The message carries a List-Unsubscribe header.
    var hasListUnsubscribe: Bool
    var summary: String?
    var replies: [String]?
    var bill: Bill?
    var drop: DropInfo?
    /// Cc line, when the message had one.
    var cc: String?
    /// Name of a bundled HTML body (preview data only). Live mail downloads its body (EmailBodyLoader).
    var htmlFile: String?

    /// Set when snoozed; snoozed mail leaves the inbox and shows in Later → Snoozed.
    var snoozedUntil: Date?
    /// False for mail read from another folder (Sent, Archive, a label…) that isn't also in the inbox.
    var isInInbox = true
    /// First recipient's initials, for rows in Sent and Drafts, which show who it went to.
    var toInitials = "?"
    /// Everyone it went to, for Reply all (live mail only).
    var toList: [AddressDTO] = []
    var ccList: [AddressDTO] = []

    /// "Priya" for people; the full name for companies ("Card Services").
    var replyName: String {
        let isPerson = category == .people || category == .needsReply || isVIP
        guard isPerson else { return fromName }
        return fromName.split(separator: " ").first.map(String.init) ?? fromName
    }

    /// "9:41 AM" today, "Yesterday", weekday within a week, otherwise "Dec 2".
    var timeLabel: String {
        Self.relativeLabel(for: receivedAt)
    }

    /// Recipients without the list row's "To " prefix ("you and 3 others"), for the To detail row.
    var toLine: String {
        recipients.hasPrefix("To ") ? String(recipients.dropFirst(3)) : recipients
    }

    /// "Today, 6:02 AM", "Yesterday, 4:30 PM", "Mon, Dec 1, 9:00 AM" (message details).
    var detailDateLabel: String {
        let calendar = Calendar.current
        let time = receivedAt.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(receivedAt) { return "Today, \(time)" }
        if calendar.isDateInYesterday(receivedAt) { return "Yesterday, \(time)" }
        return "\(receivedAt.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())), \(time)"
    }

    /// "Gmail · Dec 2" style metadata.
    var shortDateLabel: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(receivedAt) {
            return receivedAt.formatted(date: .omitted, time: .shortened)
        }
        return receivedAt.formatted(.dateTime.month(.abbreviated).day())
    }

    static func relativeLabel(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: .now)).day ?? 0
        if days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// Category tag, updated once the pending action is handled ("Reply needed" → "Replied").
    var displayTag: String {
        category == .needsReply && needsAction == .none ? "Replied" : tag
    }

    /// Display data for `MessageRow`. Sent and Drafts rows name the recipient ("To Priya Shah").
    func rowData(accountName: String, showsRecipient: Bool = false) -> MessageRowData {
        MessageRowData(
            sender: showsRecipient ? recipients : fromName,
            email: showsRecipient ? recipients : fromEmail,
            initials: showsRecipient ? toInitials : initials,
            // Snoozed rows show when they come back ("Tue 8 AM").
            time: snoozedUntil.map { $0.formatted(.dateTime.weekday(.abbreviated).hour()) } ?? timeLabel,
            subject: subject, snippet: snippet, category: displayTag, accountName: accountName, isUnread: isUnread,
            accountKind: account
        )
    }

    /// Plain text used for keyword search.
    var searchText: String {
        ([fromName, fromEmail, subject, snippet, tag, account.name] + body).joined(separator: " ").lowercased()
    }
}

/// Preview data (`MockData.json`): dates are a day offset plus a 24 h time, so they stay relative to
/// launch; List-Unsubscribe is inferred from the category.
extension Mail: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id, account, fromName, fromEmail, initials, recipients, day, time, subject, snippet, body, tag
        case category, needsAction, priority, isUnread, isPinned, hasAttachments, isVIP, summary, replies, bill, drop
        case cc, htmlFile
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        account = try c.decode(AccountKind.self, forKey: .account)
        accountID = account.rawValue
        fromName = try c.decode(String.self, forKey: .fromName)
        fromEmail = try c.decode(String.self, forKey: .fromEmail)
        initials = try c.decode(String.self, forKey: .initials)
        recipients = try c.decode(String.self, forKey: .recipients)
        let day = try c.decode(Int.self, forKey: .day)
        let time = try c.decode(String.self, forKey: .time)
        receivedAt = Self.mockDate(day: day, time: time)
        subject = try c.decode(String.self, forKey: .subject)
        snippet = try c.decode(String.self, forKey: .snippet)
        body = try c.decode([String].self, forKey: .body)
        tag = try c.decode(String.self, forKey: .tag)
        category = try c.decode(MailCategory.self, forKey: .category)
        needsAction = try c.decode(NeedsAction.self, forKey: .needsAction)
        priority = try c.decode(MailPriority.self, forKey: .priority)
        isUnread = try c.decode(Bool.self, forKey: .isUnread)
        isPinned = try c.decode(Bool.self, forKey: .isPinned)
        hasAttachments = try c.decode(Bool.self, forKey: .hasAttachments)
        isVIP = try c.decode(Bool.self, forKey: .isVIP)
        hasListUnsubscribe = category == .newsletters || category == .promos
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        replies = try c.decodeIfPresent([String].self, forKey: .replies)
        bill = try c.decodeIfPresent(Bill.self, forKey: .bill)
        drop = try c.decodeIfPresent(DropInfo.self, forKey: .drop)
        cc = try c.decodeIfPresent(String.self, forKey: .cc)
        htmlFile = try c.decodeIfPresent(String.self, forKey: .htmlFile)
    }

    private static func mockDate(day: Int, time: String) -> Date {
        let calendar = Calendar.current
        let parts = time.split(separator: ":").compactMap { Int($0) }
        let startOfDay = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: .now)) ?? .now
        return calendar.date(
            bySettingHour: parts.first ?? 0, minute: parts.count > 1 ? parts[1] : 0, second: 0, of: startOfDay
        ) ?? startOfDay
    }
}

// MARK: - Ask

struct AskQA: Decodable, Hashable {
    struct Action: Decodable, Hashable {
        enum Kind: String, Decodable { case reminder, open, reply, list }
        let label: String
        let type: Kind
        var payload: String?
    }

    let question: String
    let answer: String
    let explanation: String
    let sourceIDs: [String]
    let sourceMeta: String
    let action: Action
    var matchingIDs: [String]?
    var evidence: [String: String]?
}

/// One question and its response; kept on-device only (A4 `AskTurn`).
struct AskTurn: Identifiable {
    enum Response {
        case answer(AskQA)
        case results(title: String, mailIDs: [String])
        case notFound(closestIDs: [String])
    }

    let id = UUID()
    let question: String
    let response: Response
    var notice: String?
}

// MARK: - Cleanup

struct CleanupSender: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let email: String
    let initials: String
    let meta: String
    let count: Int
}

struct CleanupData: Decodable {
    let total: Int
    let senderCount: Int
    let subscriptions: [CleanupSender]
    let oldPromos: [CleanupSender]
    let large: [CleanupSender]

    static let empty = CleanupData(total: 0, senderCount: 0, subscriptions: [], oldPromos: [], large: [])
}

// MARK: - Later / Today

struct WaitingItem: Decodable, Identifiable, Hashable {
    let id: String
    let account: AccountKind
    let toName: String
    let toEmail: String
    let initials: String
    let subject: String
    let snippet: String
    let daysWaiting: Int
}

struct MailEvent: Decodable, Identifiable, Hashable {
    let id: String
    let start: String
    let end: String
    let title: String
    let account: AccountKind
    let isInvite: Bool
    var organizer: String?

    private func date(_ time: String) -> Date {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        return Calendar.current.date(
            bySettingHour: parts.first ?? 0, minute: parts.count > 1 ? parts[1] : 0, second: 0, of: .now
        ) ?? .now
    }

    var startLabel: String { date(start).formatted(date: .omitted, time: .shortened) }
    var endLabel: String { date(end).formatted(date: .omitted, time: .shortened) }
}

// MARK: - Mock bundle

struct MockBundle: Decodable {
    let overnightSorted: Int
    let mails: [Mail]
    let ask: [AskQA]
    let cleanup: CleanupData
    let waiting: [WaitingItem]
    let events: [MailEvent]

    static let empty = MockBundle(overnightSorted: 0, mails: [], ask: [], cleanup: .empty, waiting: [], events: [])

    /// Loads `MockData.json` from the app bundle. Falls back to an empty bundle (never crashes in release).
    static func load() -> MockBundle {
        guard let url = Bundle.main.url(forResource: "MockData", withExtension: "json") else {
            assertionFailure("MockData.json missing from bundle")
            return .empty
        }
        do {
            return try JSONDecoder().decode(MockBundle.self, from: Data(contentsOf: url))
        } catch {
            assertionFailure("MockData.json failed to decode: \(error)")
            return .empty
        }
    }
}

// MARK: - Date groups

/// A run of mail that arrived in the same stretch of time: Today, Yesterday, Last few days, Last week,
/// Earlier in December, November, November 2025. Lists sorted by date break into these (C4).
struct MailDateGroup: Identifiable {
    let title: String
    var mails: [Mail]
    var id: String { title }

    static func title(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2...6: return "Last few days"
        case 7...13: return "Last week"
        default:
            if calendar.isDate(date, equalTo: now, toGranularity: .month) {
                return "Earlier in \(now.formatted(.dateTime.month(.wide)))"
            }
            if calendar.isDate(date, equalTo: now, toGranularity: .year) {
                return date.formatted(.dateTime.month(.wide))
            }
            return date.formatted(.dateTime.month(.wide).year())
        }
    }

    /// Consecutive runs, so the list's own order (newest or oldest first) is kept.
    static func group(_ mails: [Mail], now: Date = .now) -> [MailDateGroup] {
        var groups: [MailDateGroup] = []
        let calendar = Calendar.current
        var day: DateInterval?
        for mail in mails {
            // Date-ordered neighbors usually share a day. Only classify a new day once.
            if let day, day.start <= mail.receivedAt, mail.receivedAt < day.end {
                groups[groups.count - 1].mails.append(mail)
                continue
            }
            day = calendar.dateInterval(of: .day, for: mail.receivedAt)
            let title = title(for: mail.receivedAt, now: now, calendar: calendar)
            if groups.last?.title == title {
                groups[groups.count - 1].mails.append(mail)
            } else {
                groups.append(MailDateGroup(title: title, mails: [mail]))
            }
        }
        return groups
    }
}
