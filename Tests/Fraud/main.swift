import Foundation

var checks = 0
func check(_ expected: String?, _ body: String = "", name: String = "Pat",
                      from: String = "pat@example.test", subject: String = "",
                      label: String = "Open", href: String? = nil, password: Bool = false, auth: [String: String] = [:]) {
    let links = href.map { [FraudCheck.Link(label: label, href: $0)] } ?? []
    let content = FraudCheck.Content(text: body, links: links, passwordField: password)
    let actual = FraudCheck.reason(name: name, address: from, subject: subject, content: content, authentication: auth)
    precondition(expected == nil ? actual == nil : actual?.contains(expected!) == true,
                 "Case \(checks + 1) expected \(expected ?? "no flag"), got \(actual ?? "no flag")")
    checks += 1
}

let tracker = "https://click.example.test/" + String(repeating: "a", count: 300)
check(nil, "Urgent sale ends today", href: tracker)
check(nil, "Verify your account immediately", name: "Amazon Support", from: "no-reply@updates.AMAZON.CO.UK",
      label: "amazon.co.uk", href: "https://www.amazon.co.uk/my-account")
check(nil, name: "Amazon", from: "orders@amazon.com")
check(nil, "Sign in", name: "Apple Support", from: "noreply@email.apple.com")
check(nil, "Order shipped", name: "Amazon", from: "orders@vendor.test")
check(nil, "Never share your password or send me the code.")
check(nil, "Dear valued customer, kindly click", href: tracker)
check(nil, "Please review the Amazon proposal", name: "Pat at Amazon", from: "pat@gmail.com")
check(nil, "Action required. Sign in", name: "Google", from: "security@google.com",
      label: "google.com", href: "https://click.example.test/?url=https%3A%2F%2Faccounts.google.com")
check("gmail.com", name: "Amazon Support", from: "help@gmail.com")
check("Amazon", name: "Аmaz0n Security", from: "support@amazon.com.example.test")
check("PayPal", name: "PayPal", from: "service@paypa1.test")
check("Apple", "Verify your account", name: "Apple", from: "support@аpple.test")
check("password field", password: true)
check("secret code", "Reply with your verification code")
check("gift card", "Send photos of the gift cards")
check("recovery phrase", "Enter your seed phrase")
check("secret payment", "Make a payment immediately and keep this private")
check("lookalike", "Sign in", href: "https://amazon.com.example.test/")
check("lookalike", "Verify your identity", href: "https://аpple.test/")
check("after an @", href: "https://apple.com@example.test/")
check("points elsewhere", "Sign in", name: "Apple", from: "a@apple.com", label: "apple.com", href: "https://elsewhere.test/")
check("redirects", "Verify your identity", subject: "Urgent", href: "https://short.test/?url=https%253A%252F%252Fother.test")
check("IP address", "Pay now immediately", href: "https://127.0.0.1/")
check("long link", "Dear user, verify your identity immediately", href: tracker)
check("lookalike", "Verify your account", href: "https://example.test/?target=https%3A%2F%2Fwrapper.test%2F%3Furl%3Dhttps%253A%252F%252Fpaypa1.test")
check("shortened", "Sign in urgently", href: "https://bit.ly/example")
check("Unusual", "Dear user, kindly verify your details immediately", href: "https://example.test")
check("Amazon", name: "Amazon Support", from: "help@vendor.test")
check(nil, "The design inspiration board is urgent", href: "https://bit.ly/example")
check(nil, "Sign in urgently", href: "https://updates.example.test/")
check(nil, "Dear user, you can verify your phone later", href: "https://example.test")
check(nil, "We will never ask you to share your password.")
check(nil, "Please send me the code for the new widget.")
check("secret code", "Reply with your password. Never share passwords with anyone else.")
check("send money", "Please transfer funds immediately")
check("send money", "Urgent! Wire the money now.")
check(nil, "We will never ask you to transfer funds immediately.")
check("gift cards", "Buy gift cards ASAP for the team")
check("payout", "Pay a processing fee to claim your prize.")
check("payment details", "Pay the invoice using these new bank details")
check("remote access", "Install AnyDesk for your refund")
check("outside Apple", "Reset your password", name: "Apple", from: "noreply@apple.com",
      label: "Reset password", href: "https://elsewhere.test/reset")
check("hidden destination", "Password reset", href: "https://bit.ly/abc")
check("differs", "Reset your password", label: "accounts.example.test", href: "https://different.test/")
check(nil, "Reset your password", name: "Apple", from: "noreply@apple.com",
      label: "Reset password", href: "https://account.apple.com/reset")
check("DMARC", "Verify your account", auth: ["dmarc":"fail"])
check("SPF and DKIM", "Sign in right now", auth: ["spf":"fail", "dkim":"fail"])
check(nil, "Sign in right now", auth: ["spf":"fail", "dkim":"pass"])
check(nil, "Family photos", auth: ["spf":"fail", "dkim":"fail", "dmarc":"fail"])
check("send money", "Urgent! Send me money", auth: ["spf":"pass", "dkim":"pass", "dmarc":"pass"])
let sample = FraudCheck.Content(text: "", links: [
    .init(label: "Open", href: "https://example.test/?url=https%3A%2F%2Fflagged.test%2F")
], passwordField: false)
precondition(FraudCheck.listed(address: "x@FLAGGED.test", content: sample, domains: ["flagged.test"])?.contains("Sender") == true)
precondition(FraudCheck.listed(address: "x@test", content: sample, domains: ["flagged.test"])?.contains("Link") == true)
precondition(FraudCheck.listed(address: "x@test", content: sample, domains: ["unflagged.test"]) == nil)
precondition(PhishingFeed.parse(Data("[]".utf8)) == nil)
if let file = CommandLine.arguments.dropFirst().first {
    let data = try Data(contentsOf: URL(fileURLWithPath: file))
    guard let domains = PhishingFeed.parse(data) else { fatalError("Unexpected domain feed") }
    print("Validated \(domains.count) distinct entries")
}
print("Passed \(checks) tactic checks and 4 reputation checks")
