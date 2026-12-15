import Foundation

enum PersonalSender {
    /// A person, best guess: no List-Unsubscribe header, not an automated address, and a name that
    /// reads like a person's (two or three capitalised words, none of them company words).
    /// TODO(spec): M5's `people` category replaces this guess once mail is classified.
    static func isPersonal(_ mail: Mail, busyDomains: Set<String>) -> Bool {
        guard !mail.hasListUnsubscribe, !busyDomains.contains(domain(of: mail)) else { return false }
        let local = mail.fromEmail.split(separator: "@").first.map { $0.lowercased() } ?? ""
        let automated = ["reply", "notification", "news", "info", "hello", "team", "support", "marketing", "alert",
                         "account", "order", "billing", "service", "security", "update", "mail", "contact", "store"]
        guard !automated.contains(where: { local.contains($0) }) else { return false }
        let words = mail.fromName.split(separator: " ")
        // A brand is usually named for its domain ("Monarch Dallas" at monarchdallas.com).
        let joined = words.joined().lowercased()
        guard !domain(of: mail).replacingOccurrences(of: "-", with: "").contains(joined) else { return false }
        let companyWords: Set<String> = ["orders", "team", "inc", "llc", "usa", "card", "bank", "store", "shop", "app",
                                         "news", "support", "service", "services", "credit", "union", "offers", "club",
                                         "account", "accounts", "security", "rewards", "delivery", "updates"]
        return (2...3).contains(words.count) && words.allSatisfy { word in
            word.first?.isUppercase == true && word.allSatisfy(\.isLetter) && !companyWords.contains(word.lowercased())
        }
    }

    /// Personal mail providers: a shared domain there says nothing about the sender.
    private static let personalDomains: Set<String> = ["gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com",
                                                       "outlook.com", "hotmail.com", "live.com", "yahoo.com", "proton.me", "protonmail.com"]

    private static func domain(of mail: Mail) -> String {
        mail.fromEmail.split(separator: "@").last.map { $0.lowercased() } ?? ""
    }

    /// Company domains: any non-personal domain that's written from 2 or more addresses (orders@,
    /// account@, news@…). A person at a firm writes from one.
    static func busyDomains(_ mails: [Mail]) -> Set<String> {
        let addresses = Dictionary(grouping: mails) { domain(of: $0) }.mapValues { Set($0.map { $0.fromEmail.lowercased() }).count }
        return Set(addresses.filter { $0.value >= 2 && !personalDomains.contains($0.key) }.keys)
    }
}
