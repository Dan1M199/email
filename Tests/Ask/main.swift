import Foundation

// Keep the fixture header-only so autocomplete cannot grow a dependency on body text.
struct Mail {
    let fromName: String
    let fromEmail: String
    let subject: String
    var receivedAt = Date.distantPast
}

let apple = Mail(fromName: "Apple", fromEmail: "orders@apple.test", subject: "Your Apple receipt")
let other = Mail(fromName: "Apple Music", fromEmail: "news@music.test", subject: "New albums")
let messages = [other, apple, apple]
func options(_ text: String, _ messages: [Mail], skip: String = "") -> [AskCompletion] {
    AskCompletion.options(for: text, question: AskCompletion.isQuestion(text, hasPrevious: false),
                          mails: messages, include: { $0.fromEmail != skip })
}

let menu = options("apple", messages)
precondition(menu == [.sender(name: "Apple", address: apple.fromEmail), .subject("apple"),
                      .search("apple"), .fill("What did Apple say most recently?")])
precondition(menu[0].matches(apple) && !menu[0].matches(other))
precondition(menu[1].matches(apple) && !menu[1].matches(other))
precondition(options("appl", messages, skip: other.fromEmail).first == menu.first)
precondition(options("orders@", messages).first == menu.first)
precondition(options("receipt", messages) == [.subject("receipt"), .search("receipt")])
precondition(options("nothing", messages) == [.search("nothing")])
precondition(options("a", messages).isEmpty)
precondition(options("What did", messages).count == 2)
precondition(options("what did appl", [apple]) == [.fill("What did Apple say most recently?")])
precondition(options("How much did I spend on App", [apple]) == [.fill("How much did I spend on Apple?")])
precondition(options("What did Apple say most recently?", messages).isEmpty)
precondition(options("How m", messages) == [.fill("How much did I spend on ")])
precondition(options("orders@", Array(repeating: other, count: 500) + [apple]) == [.search("orders@")])
for text in ["Where’s my package", "When is my bill due", "HOW MUCH", "summarize apple", "tell me about it", "Apple?"] {
    precondition(AskCompletion.isQuestion(text, hasPrevious: false))
}
for text in ["apple", "doordash", "island", "whoever", "and October", "show me those"] {
    precondition(!AskCompletion.isQuestion(text, hasPrevious: false))
}
precondition(AskCompletion.isQuestion("and October", hasPrevious: true))
precondition(AskCompletion.isQuestion("show me those", hasPrevious: true))
let large = (0..<2500).map { Mail(fromName: "Mail", fromEmail: "a@test", subject: "Test",
                                  receivedAt: Date(timeIntervalSince1970: Double($0))) }
let newest = AskCompletion.recent(in: large, include: { _ in true })
precondition(newest == Array((2000..<2500).reversed()))
precondition(AskCompletion.recent(in: large, include: { _ in false }).isEmpty)
print("Ask autocomplete checks passed")
