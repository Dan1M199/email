import Foundation

/// Report-only hints for mail without a server category. A subject beats footer
/// copy, and transaction confirmations beat upsells within the same field.
enum MixRules {
    private static let rules: [(String, NSRegularExpression)] = [
        ("Receipts", #"receipt|order confirmation|order confirmed|thank you for (your )?(order|purchase|payment)|payment (received|successful|confirmed)|invoice paid|paid in full"#),
        ("Bills", #"invoice|amount due|payment (is )?due|bill (is )?(ready|due|available)|balance due|statement (is )?(ready|available)|past due"#),
        ("Promos", #"sale|promo code|coupon code|limited time|special offer|free shipping|[0-9]+\s*%\s*off|shop now|save [0-9]+\s*%(?=\s|$)"#),
        ("Newsletters", #"newsletter|weekly (digest|roundup|recap)|daily (digest|briefing)|this week in|morning briefing"#)
    ].map { name, pattern in
        (name, try! NSRegularExpression(pattern: #"(?<!\w)(?:"# + pattern + #")(?!\w)"#, options: .caseInsensitive))
    }

    static func match(subject: String, snippet: String) -> String? {
        for text in [subject, snippet] where !text.isEmpty {
            let range = NSRange(text.startIndex..., in: text)
            for (name, pattern) in rules where pattern.firstMatch(in: text, range: range) != nil {
                return name
            }
        }
        return nil
    }
}
