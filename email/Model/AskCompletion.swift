import Foundation

/// A small, transient menu over the inbox already in memory. Never reads message bodies.
enum AskCompletion: Hashable {
    case sender(name: String, address: String)
    case subject(String)
    case search(String)
    case fill(String)

    // Keep this in sync with QUESTION and FOLLOW in backend/app/ask/search.py.
    static func isQuestion(_ text: String, hasPrevious: Bool) -> Bool {
        if text.contains("?") { return true }
        let first = text.lowercased().prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        switch first {
        case "what", "when", "where", "why", "who", "how", "which", "did", "do", "does",
             "is", "are", "can", "could", "would", "will", "has", "have", "summarize",
             "summarise", "total", "list", "compare", "explain": return true
        case "tell", "give", "remind": return text.range(of: #"^\w+ me\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        case "and", "also": return hasPrevious
        case "show": return hasPrevious && text.range(of: #"^show me those\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        default: return false
        }
    }

    private static let templates = [
        ("What did ", " say most recently?"),
        ("How much did I spend on ", "?"),
        ("When is my bill from ", " due?"),
        ("When will my package from ", " arrive?"),
        ("Summarize emails from ", "")
    ]

    // Cache only offsets, never another array of Mail values or body strings.
    // Merge in batches so even the temporary buffer is bounded for large mailboxes.
    static func recent(in mails: [Mail], include: (Mail) -> Bool) -> [Int] {
        var offsets: [Int] = []
        offsets.reserveCapacity(1000)
        func newest(_ a: Int, _ b: Int) -> Bool { mails[a].receivedAt > mails[b].receivedAt }
        for i in mails.indices where include(mails[i]) {
            if offsets.count >= 500 && !newest(i, offsets[499]) { continue }
            offsets.append(i)
            if offsets.count == 500 || offsets.count == 1000 {
                offsets.sort(by: newest)
                offsets.removeLast(offsets.count - 500)
            }
        }
        offsets.sort(by: newest)
        return Array(offsets.prefix(500))
    }

    static func options(for query: String, question: Bool, mails: some Sequence<Mail>, include: (Mail) -> Bool) -> [Self] {
        guard (2...100).contains(query.count) else { return [] }
        let lower = query.lowercased()
        let template = templates.first { prefix, _ in
            let start = prefix.lowercased()
            return lower.hasPrefix(start) || lower == start.dropLast()
        }
        if question && template == nil {
            return templates.compactMap { prefix, _ in
                prefix.lowercased().hasPrefix(lower) ? .fill(prefix) : nil
            }
        }
        let needle = template.map { String(query.dropFirst($0.0.count)) } ?? query
        var best: (name: String, email: String, score: Int)?
        var subject = false
        var completions: [Self] = []
        for mail in mails.prefix(500) {
            let name = mail.fromName.isEmpty ? mail.fromEmail : mail.fromName
            let inName = name.localizedCaseInsensitiveContains(needle)
            let sender = !mail.fromEmail.isEmpty && (needle.isEmpty || inName || mail.fromEmail.localizedCaseInsensitiveContains(needle))
            let inSubject = !question && !subject && mail.subject.localizedCaseInsensitiveContains(query)
            guard (sender || inSubject), include(mail) else { continue }
            subject = subject || inSubject
            guard sender else { continue }
            if let (prefix, suffix) = template {
                let value = prefix + String(name.prefix(100)) + suffix
                if value.lowercased() != lower && !completions.contains(.fill(value)) { completions.append(.fill(value)) }
                if completions.count == 3 { break }
            } else {
                let score = name.caseInsensitiveCompare(needle) == .orderedSame ? 3 :
                    (name.lowercased().hasPrefix(lower) ? 2 : (inName ? 1 : 0))
                if score > (best?.score ?? -1) { best = (name, mail.fromEmail, score) }
                if score == 3 && subject { break }
            }
        }
        if question { return completions }
        if let best { completions.append(.sender(name: best.name, address: best.email)) }
        if subject { completions.append(.subject(query)) }
        completions.append(.search(query))
        if let best { completions.append(.fill("What did \(best.name.prefix(100)) say most recently?")) }
        return completions
    }

    func matches(_ mail: Mail) -> Bool {
        switch self {
        case .sender(_, let address): mail.fromEmail.caseInsensitiveCompare(address) == .orderedSame
        case .subject(let term): mail.subject.localizedCaseInsensitiveContains(term)
        default: false
        }
    }
}
