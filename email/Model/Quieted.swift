import Foundation

/// Senders you've unsubscribed from, with how many emails each had sent you, for the Quieted widget.
/// Stored on the phone as JSON (`Prefs.quieted`): sender address → email count.
/// TODO(spec): M8 sends the real List-Unsubscribe request; until then this records the intent.
enum Quieted {
    static func load(_ raw: String) -> [String: Int] {
        guard let data = raw.data(using: .utf8),
              let senders = try? JSONDecoder().decode([String: Int].self, from: data)
        else { return [:] }
        return senders
    }

    static func record(_ sender: String, emails: Int) {
        update { $0[sender.lowercased()] = max(emails, 1) }
    }

    static func forget(_ sender: String) {
        update { $0[sender.lowercased()] = nil }
    }

    private static func update(_ change: (inout [String: Int]) -> Void) {
        var senders = load(UserDefaults.standard.string(forKey: Prefs.quieted) ?? "")
        change(&senders)
        guard let data = try? JSONEncoder().encode(senders) else { return }
        UserDefaults.standard.set(String(decoding: data, as: UTF8.self), forKey: Prefs.quieted)
    }
}
