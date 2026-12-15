// Standalone fixtures for the report and shelf models. Run Tests/Widgets/check.sh.
import Foundation

enum Category { case needsReply, people, bills, receipts, newsletters, promos, other }
enum Action { case reply, none }
struct Mail {
    var receivedAt = now
    var accountID = "A"
    var isInInbox = true
    var snoozedUntil: Date?
    var fromName = "Store"
    var fromEmail = "orders@store.example"
    var subject = ""
    var snippet = ""
    var category = Category.other
    var tag = ""
    var needsAction = Action.none
    var hasListUnsubscribe = false
    var hasAttachments = false
}
struct MailStore {
    struct Filter { var accounts: Set<String> = [] }
    struct Mailbox {
        struct Scope { var accountID: String? }
        var scope = Scope()
    }
    var mails: [Mail]
    var filter = Filter()
    var mailbox = Mailbox()
}

let now = Date(timeIntervalSince1970: 1_800_000_000)
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "America/Chicago")!
let first = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now))!
var store = MailStore(mails: [
    Mail(receivedAt: first, subject: "Your receipt — save 20% off", hasListUnsubscribe: true),
    Mail(subject: "PAYMENT DUE", snippet: "Here is your receipt"),
    Mail(subject: "Invoice paid"),
    Mail(subject: "⚡ 30% OFF!", hasListUnsubscribe: true),
    Mail(subject: "Weekly digest", snippet: "Shop now"),
    Mail(subject: "Wholesale", hasListUnsubscribe: true),
    Mail(subject: "Invoice", category: .people),
    Mail(subject: "Sale", tag: "Other"),
    Mail(fromName: "Priya Shah", fromEmail: "p@example.org", hasAttachments: true),
    Mail(hasAttachments: true), Mail(),
    Mail(accountID: "B", category: .needsReply, needsAction: .reply),
    Mail(receivedAt: first.addingTimeInterval(-1)),
    Mail(receivedAt: now.addingTimeInterval(1)),
    Mail(isInInbox: false), Mail(snoozedUntil: now)
])
func report() -> InboxReport {
    InboxReport(kind: .categories, store: store, now: now, calendar: calendar)
}
let all = report()
assert(all.total == 12)
assert(all.buckets.map(\.name) == ["People", "Receipts", "Bills", "Mailing lists", "Needs reply",
                                  "Newsletters", "Other", "Promos", "Unsorted", "With files"])
assert(all.buckets.map(\.count) == [2,2,1,1,1,1,1,1,1,1])
store.mailbox.scope.accountID = "A"
assert(report().total == 11)
store.filter.accounts = ["B"]
assert(report().total == 1 && report().buckets.first?.name == "Needs reply")
assert(ShelfWidget.mailbox.fits(.wide) && !ShelfWidget.mailbox.fits(.square))
var layout = ShelfLayout.standard
layout.put(.mailbox, as: .wide, page: 1, slot: 0)
assert(layout.pages[1] == .wide(.mailbox))
assert(ShelfLayout(rawValue: layout.rawValue) == layout)
print("Inbox mix and shelf checks passed")
