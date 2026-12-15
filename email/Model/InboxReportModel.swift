import Foundation

/// A rolling view of messages still in the selected inbox. Computed locally. Each message contributes to exactly one group.
struct InboxReport {
    enum Kind: Hashable {
        case categories, senders, files

        var title: String {
            switch self {
            case .categories: ShelfWidget.inboxMix.title
            case .senders: ShelfWidget.topSenders.title
            case .files: ShelfWidget.recentFiles.title
            }
        }
    }

    struct Bucket: Identifiable {
        let id: String
        let name: String
        let latest: Mail
        let mails: [Mail]
        var count: Int { mails.count }
    }

    let buckets: [Bucket]
    let total: Int

    init(kind: Kind, store: MailStore, now: Date = .now, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        let accounts = store.filter.accounts
        let selected = store.mailbox.scope.accountID
        var groups: [String: [Mail]] = [:]
        let eligible = store.mails.filter { mail in
            mail.isInInbox && mail.snoozedUntil == nil && mail.receivedAt >= start && mail.receivedAt <= now &&
            (accounts.isEmpty ? (selected == nil || selected == mail.accountID) : accounts.contains(mail.accountID))
        }
        let busy = kind == .categories ? PersonalSender.busyDomains(eligible) : []
        var count = 0
        for mail in eligible {
            let key: String
            switch kind {
            case .categories: key = Self.category(mail, busy: busy)
            case .senders: key = mail.fromEmail.isEmpty ? mail.fromName : mail.fromEmail.lowercased()
            case .files:
                guard mail.hasAttachments else { continue }
                key = "Attachments"
            }
            groups[key, default: []].append(mail)
            count += 1
        }
        total = count
        buckets = groups.compactMap { key, mails -> Bucket? in
            guard let latest = mails.max(by: { $0.receivedAt < $1.receivedAt }) else { return nil }
            return Bucket(id: key, name: kind == .senders ? latest.fromName : key, latest: latest, mails: mails)
        }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            if kind == .senders, $0.latest.receivedAt != $1.latest.receivedAt {
                return $0.latest.receivedAt > $1.latest.receivedAt
            }
            return $0.id < $1.id
        }
    }

    private static func category(_ mail: Mail, busy: Set<String>) -> String {
        switch mail.category {
        case .needsReply: mail.needsAction == .reply ? "Needs reply" : "Replied"
        case .people: "People"
        case .bills: "Bills"
        case .receipts: "Receipts"
        case .newsletters: "Newsletters"
        case .promos: "Promos"
        case .other:
            if !mail.tag.isEmpty { "Other" }
            else if let match = MixRules.match(subject: mail.subject, snippet: mail.snippet) { match }
            else if mail.hasListUnsubscribe { "Mailing lists" }
            else if PersonalSender.isPersonal(mail, busyDomains: busy) { "People" }
            else if mail.hasAttachments { "With files" }
            else { "Unsorted" }
        }
    }
}
