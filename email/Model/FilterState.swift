import Foundation

/// Category chips in the Filter tray (C8). "Needs you" means any pending action.
enum FilterCategory: String, CaseIterable, Identifiable {
    case needsYou, people, bills, receipts, newsletters, promos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .needsYou: "Needs you"
        case .people: "People"
        case .bills: "Bills"
        case .receipts: "Receipts"
        case .newsletters: "Newsletters"
        case .promos: "Promos"
        }
    }

    func matches(_ mail: Mail) -> Bool {
        switch self {
        case .needsYou: mail.needsAction != .none
        case .people: mail.category == .people
        case .bills: mail.category == .bills
        case .receipts: mail.category == .receipts
        case .newsletters: mail.category == .newsletters
        case .promos: mail.category == .promos
        }
    }
}

/// Filter tray state (C2.1). Defaults are Newest / Any time with nothing else picked.
struct FilterState: Equatable {
    enum Sort: String, CaseIterable, Identifiable {
        case newest, priority, oldest, sender
        var id: String { rawValue }
        var title: String {
            switch self {
            case .newest: "Newest"
            case .priority: "Priority"
            case .oldest: "Oldest"
            case .sender: "Sender"
            }
        }
    }

    enum Show: String, CaseIterable, Identifiable {
        case unread, attachments, pinned, vips
        var id: String { rawValue }
        var title: String {
            switch self {
            case .unread: "Unread"
            case .attachments: "Attachments"
            case .pinned: "Pinned"
            case .vips: "VIPs"
            }
        }

        func matches(_ mail: Mail) -> Bool {
            switch self {
            case .unread: mail.isUnread
            case .attachments: mail.hasAttachments
            case .pinned: mail.isPinned
            case .vips: mail.isVIP
            }
        }
    }

    enum DateRange: String, CaseIterable, Identifiable {
        case any, today, week, month
        var id: String { rawValue }
        var title: String {
            switch self {
            case .any: "Any time"
            case .today: "Today"
            case .week: "This week"
            case .month: "This month"
            }
        }

        func contains(_ date: Date) -> Bool {
            let calendar = Calendar.current
            switch self {
            case .any: return true
            case .today: return calendar.isDateInToday(date)
            case .week: return calendar.isDate(date, equalTo: .now, toGranularity: .weekOfYear)
            case .month: return calendar.isDate(date, equalTo: .now, toGranularity: .month)
            }
        }
    }

    /// A removable chip shown under the Inbox title while filters are on.
    struct ActiveChip: Identifiable {
        let id: String
        let title: String
        let remove: (inout FilterState) -> Void
    }

    var sort = Sort.newest
    var show: Set<Show> = []
    /// Account IDs (`ConnectedAccount.id`); empty = the switcher's scope.
    var accounts: Set<String> = []
    var categories: Set<FilterCategory> = []
    var date = DateRange.any

    var activeCount: Int {
        (sort == .newest ? 0 : 1) + (date == .any ? 0 : 1) + show.count + accounts.count + categories.count
    }

    var isActive: Bool { activeCount > 0 }

    mutating func reset() {
        self = FilterState()
    }

    func apply(to mails: [Mail], scope: MailboxScope) -> [Mail] {
        let filtered = mails.filter { mail in
            let accountMatch = accounts.isEmpty
                ? (scope == .all || scope.accountID == mail.accountID)
                : accounts.contains(mail.accountID)
            return accountMatch
                && show.allSatisfy { $0.matches(mail) }
                && (categories.isEmpty || categories.contains { $0.matches(mail) })
                && date.contains(mail.receivedAt)
        }
        switch sort {
        case .newest:
            return filtered.sorted { $0.receivedAt > $1.receivedAt }
        case .oldest:
            return filtered.sorted { $0.receivedAt < $1.receivedAt }
        case .priority:
            return filtered.sorted {
                ($0.priority.rank, $1.receivedAt) < ($1.priority.rank, $0.receivedAt)
            }
        case .sender:
            return filtered.sorted {
                $0.fromName.localizedCaseInsensitiveCompare($1.fromName) == .orderedAscending
            }
        }
    }

    /// `accounts` lists every account in switcher order, for the account chips' names.
    func activeChips(accounts allAccounts: [ConnectedAccount]) -> [ActiveChip] {
        var chips: [ActiveChip] = []
        if sort != .newest {
            chips.append(.init(id: "sort", title: "Sort: \(sort.title)") { $0.sort = .newest })
        }
        for item in Show.allCases where show.contains(item) {
            chips.append(.init(id: "show-\(item.rawValue)", title: item.title) { $0.show.remove(item) })
        }
        for account in allAccounts where accounts.contains(account.id) {
            let id = account.id
            chips.append(.init(id: "acct-\(id)", title: account.name) { $0.accounts.remove(id) })
        }
        for category in FilterCategory.allCases where categories.contains(category) {
            chips.append(.init(id: "cat-\(category.rawValue)", title: category.title) { $0.categories.remove(category) })
        }
        if date != .any {
            chips.append(.init(id: "date", title: date.title) { $0.date = .any })
        }
        return chips
    }
}
