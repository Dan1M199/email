import Foundation

/// Local evidence only. A matching From domain is never proof of authentication.
nonisolated enum FraudCheck {
    struct Link: Decodable, Sendable {
        let label: String
        let href: String
    }

    struct Content: Decodable, Sendable {
        let text: String
        let links: [Link]
        let passwordField: Bool
    }

    struct Brand {
        let name: String
        let domains: [String]
        var token: String { name.lowercased() }

        func owns(_ host: String) -> Bool {
            domains.contains { host == $0 || host.hasSuffix("." + $0) }
        }

        func resembles(_ host: String) -> Bool {
            guard !owns(host) else { return false }
            let labels = skeleton(host).split(separator: ".")
            return labels.dropLast().contains { label in
                label == token || label.hasPrefix(token + "-") || label.hasSuffix("-" + token)
            }
        }
    }

    // Common domains, deliberately incomplete. Unknown senders need corroborating evidence.
    private static let brands = [
        Brand(name: "Amazon", domains: ["amazon.com", "amazon.co.uk", "amazon.ca", "amazon.in",
            "amazon.de", "amazon.fr", "amazon.it", "amazon.es", "amazon.co.jp", "amazon.com.au",
            "amazon.com.br", "amazon.com.mx", "amazon.ae", "amazon.nl", "amazon.sg", "amazon.pl",
            "amazon.se", "amazon.sa", "amazon.ie", "amazon.com.tr", "amazon.be", "amazon.co.za",
            "amazon.eg", "amazon.cn", "amazon.com.be"]),
        Brand(name: "Apple", domains: ["apple.com", "icloud.com", "itunes.com"]),
        Brand(name: "PayPal", domains: ["paypal.com", "paypal.co.uk", "paypal.de", "paypal.ca"]),
        Brand(name: "Microsoft", domains: ["microsoft.com", "microsoftonline.com"]),
        Brand(name: "Google", domains: ["google.com", "youtube.com"]),
        Brand(name: "Netflix", domains: ["netflix.com", "netflix.net"]),
        Brand(name: "Chase", domains: ["chase.com", "jpmorgan.com"]),
        Brand(name: "USPS", domains: ["usps.com", "usps.gov"]),
        Brand(name: "FedEx", domains: ["fedex.com"]),
        Brand(name: "DHL", domains: ["dhl.com", "dhl.de"])
    ]

    private static func skeleton(_ value: String) -> String {
        return String(value.lowercased().map { substitutions[$0] ?? $0 })
    }

    private static let substitutions: [Character: Character] = [
        "0":"o", "1":"l", "3":"e", "4":"a", "5":"s", "а":"a", "е":"e",
        "о":"o", "р":"p", "с":"c", "у":"y", "і":"i", "ӏ":"l", "х":"x"
    ]

    private static func normalize(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: #"[\p{Cf}\p{Mn}]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
    }

    private static func host(_ url: URL) -> String {
        (URLComponents(url: url, resolvingAgainstBaseURL: false)?.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    private static func webURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased()),
              !host(url).isEmpty else { return nil }
        return url
    }

    // Unwrap only explicit web destinations. Never make a request to discover a redirect.
    private static func destination(_ url: URL) -> URL? {
        let names = ["url", "u", "target", "dest", "destination", "redirect", "redirect_url",
                     "redirect_uri", "redirecturl", "next", "continue", "link", "to", "r", "q", "returnurl"]
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for item in items.prefix(32) where names.contains(item.name.lowercased()) {
            guard let value = item.value else { continue }
            if let next = webURL(value) ?? value.removingPercentEncoding.flatMap(webURL) { return next }
        }
        return nil
    }

    @concurrent static func reputation(address: String, json: String, domains: Set<String>) async -> String? {
        guard let content = try? JSONDecoder().decode(Content.self, from: Data(json.utf8)) else { return nil }
        return listed(address: address, content: content, domains: domains)
    }

    static func listed(address: String, content: Content, domains: Set<String>) -> String? {
        // Match exact DNS names in ASCII (including punycode). Never block a shared parent domain.
        func hit(_ url: URL) -> Bool {
            guard let name = url.host(percentEncoded: false)?.lowercased() else { return false }
            return domains.contains(name.hasSuffix(".") ? String(name.dropLast()) : name)
        }
        if let sender = address.split(separator: "@").last, let url = webURL("https://" + sender), hit(url) {
            return "Sender domain is on a phishing list."
        }
        for link in content.links.prefix(100) {
            guard var url = webURL(link.href) else { continue }
            for depth in 0...3 {
                if hit(url) { return "Link domain is on a phishing list." }
                guard depth < 3, let next = destination(url) else { break }
                url = next
            }
        }
        return nil
    }

    @concurrent static func scan(name: String, address: String, subject: String, json: String,
                                 authentication: [String: String] = [:]) async -> String? {
        guard let content = try? JSONDecoder().decode(Content.self, from: Data(json.utf8)) else { return nil }
        return reason(name: name, address: address, subject: subject, content: content, authentication: authentication)
    }

    static func reason(name: String, address: String, subject: String, content: Content, authentication: [String: String] = [:]) -> String? {
        let text = " " + normalize(String(subject.prefix(512)) + " " + content.text.prefix(32000)) + " "
        func has(_ phrases: String...) -> Bool { phrases.contains { text.contains(" " + $0 + " ") } }
        // A safety reminder in a footer must not cancel a request elsewhere.
        func requests(_ phrases: String...) -> Bool {
            for phrase in phrases {
                var rest = text[...]
                while let match = rest.range(of: " " + phrase + " ") {
                    let before = rest[..<match.lowerBound].suffix(50)
                    if !["never", "do not", "don t", "won t", "never ask you to", "will not ask you to",
                         "should not", "shouldn t", "never ever"].contains(where: { before.hasSuffix(" " + $0) }) {
                        return true
                    }
                    rest = rest[match.upperBound...]
                }
            }
            return false
        }
        let urgent = has("urgent", "urgently", "immediately", "within 24 hours", "within 1 hour", "act now",
                         "final notice", "action required", "right away", "asap", "right now", "expires today", "last warning")
        let threat = has("account suspended", "account has been suspended", "account will be suspended", "account will be closed",
                         "account is suspended", "account is locked", "account has been disabled",
                         "account locked", "account has been locked", "avoid suspension", "permanently disabled")
        let reset = has("password reset", "reset your password", "reset password", "change your password",
                        "recover your account", "restore access")
        let verify = reset || has("verify your", "verify account", "confirm your identity", "sign in", "log in",
                         "update your payment", "update billing", "reset your password", "confirm your account")
        let odd = has("dear valued customer", "dear user", "kindly click", "dear costumer",
                      "kindly verify", "your account have", "dear account holder")
        let transfer = requests("send money", "send me money", "wire money", "wire the money", "wire funds",
                           "transfer money", "transfer funds", "send funds", "send the money", "send me funds",
                           "make a wire transfer", "send a wire transfer", "transfer the funds", "send bitcoin")
        let money = transfer || has("wire transfer", "pay now", "make a payment", "pay the invoice")
        let pressure = urgent || threat
        let sensitive = verify || money || has("buy gift cards", "bank details", "your login", "your credentials")
        // Receive-side stamps are evidence, not a safety verdict. Forwarding can break SPF.
        if authentication["dmarc"] == "fail" && sensitive {
            return "Sensitive request failed DMARC."
        }
        if authentication["spf"] == "fail", authentication["dkim"] == "fail",
           authentication["dmarc"] != "pass", sensitive, pressure {
            return "Urgent request failed SPF and DKIM."
        }
        let sender = String(address.prefix(512)).lowercased().split(separator: "@").last.map(String.init) ?? ""
        let domain = URL(string: "https://" + sender).map(host) ?? ""
        let display = skeleton(normalize(String(name.prefix(256)))).split(separator: " ")
        let roles: Set<Substring> = ["support", "security", "help", "team", "customer", "service", "care",
            "billing", "payments", "account", "accounts", "prime", "alert", "alerts", "id", "delivery", "com", "inc"]
        let claimed = brands.first { brand in
            display.contains(Substring(brand.token)) && display.allSatisfy { $0 == brand.token || roles.contains($0) }
        }
        let personal = ["gmail.com", "outlook.com", "hotmail.com", "yahoo.com", "icloud.com", "proton.me"].contains(domain)
        let claimsSupport = display.contains("support") || display.contains("security") || display.contains("help")
        if let claimed, !claimed.owns(domain),
           personal || claimsSupport || claimed.resembles(domain) || pressure || verify || money || odd {
            if domain.count + claimed.name.count <= 20, domain.contains("."),
               domain.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) {
                return "Claims \(claimed.name), sent from \(domain)."
            }
            return "Sender domain doesn’t match \(claimed.name)."
        }
        if let brand = brands.first(where: { $0.resembles(domain) }), pressure || verify || odd || money {
            return "Sender domain mimics \(brand.name)."
        }
        if content.passwordField { return "The email contains a password field." }
        if requests("send the gift card codes", "send photos of the gift cards") {
            return "Requests gift card codes or photos."
        }
        if requests("enter your seed phrase", "confirm your recovery phrase") {
            return "Asks for your wallet recovery phrase."
        }
        if requests("send your password", "reply with your password", "share your password",
                    "reply with your verification code", "send me your verification code") {
            return "Requests a secret code or password."
        }

        if urgent && money && has("confidential", "keep this private", "don t tell", "discreet") {
            return "Demands an urgent, secret payment."
        }
        if urgent && transfer {
            return "Pressures you to send money now."
        }
        if urgent && requests("buy gift cards", "purchase gift cards", "pick up gift cards") {
            return "Pressures you to buy gift cards."
        }
        if has("claim your prize", "won the lottery", "your inheritance", "release your winnings"),
           has("processing fee", "pay a fee", "advance fee", "pay the tax", "pay shipping") {
            return "Asks for a fee to release a payout."
        }
        if has("new bank details", "new bank account", "updated bank details", "change my direct deposit"),
           money || (urgent && has("payroll", "invoice", "salary")) {
            return "Asks to change payment details."
        }
        if has("your refund", "unauthorized purchase", "cancel this charge"),
           has("install anydesk", "install teamviewer", "grant remote access") {
            return "Asks for remote access over a charge."
        }

        var indirect: String?
        var long = false
        var linked = false
        for link in content.links.prefix(100) {
            guard var url = webURL(String(link.href.prefix(4096))) else { continue }
            linked = true
            long = long || link.href.utf8.count > 250
            let label = link.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let shown = webURL(label.contains("://") ? label : "https://" + label).map(host) ?? ""
            let advertised = shown.contains(".") && !label.contains(where: \.isWhitespace)
            let action = normalize(label)
            let resetLink = reset && (content.links.count == 1 || action.contains("reset") ||
                                      action.contains("password") || action.contains("recover"))
            var redirected = false
            for depth in 0...3 {
                let target = host(url)
                if url.user != nil { return "Link hides its host after an @ sign." }
                if let brand = brands.first(where: { $0.resembles(target) }),
                   claimed?.name == brand.name || verify || pressure || advertised {
                    return "Link uses a \(brand.name) lookalike domain."
                }
                if depth < 3, let next = destination(url) {
                    if target != host(next) { redirected = true }
                    url = next
                    continue
                }
                if resetLink, let claimed, !claimed.owns(target), action.contains("reset") || action.contains("password") {
                    return "Reset link goes outside \(claimed.name)."
                }
                if advertised, target != shown, !target.hasSuffix("." + shown), !shown.hasSuffix("." + target) {
                    if let brand = brands.first(where: { $0.owns(shown) }), !brand.owns(target),
                       pressure || verify || claimed?.name == brand.name {
                        return "Link says \(brand.name) but points elsewhere."
                    }
                    if resetLink { return "Reset link differs from its label." }
                    if pressure && (verify || money || odd) { return "Link points outside the site it shows." }
                }
                if reset && !resetLink { break }
                if redirected && claimed?.owns(target) != true {
                    indirect = "Urgent request redirects to another site."
                }
                if ["bit.ly", "tinyurl.com", "t.co", "is.gd", "rb.gy"].contains(target) {
                    indirect = "Urgent request uses a shortened link."
                } else if target.hasPrefix("[") || target.allSatisfy({ $0.isNumber || $0 == "." }) {
                    indirect = "Urgent request links to an IP address."
                }
                break
            }
        }
        if pressure && (verify || money), let indirect { return indirect }
        if pressure && verify && long && odd { return "Pressures you to verify via a long link." }
        if threat && verify && linked && (odd || personal) { return "Uses an account threat to demand action." }
        if urgent && verify && linked && odd { return "Unusual wording and urgent verification." }
        if reset && indirect != nil { return "Password reset uses a hidden destination." }
        return nil
    }
}
