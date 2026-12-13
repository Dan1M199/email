import Contacts
import Foundation
import Observation

/// Lives only as long as this signed-in MailStore. Device addresses stay in memory.
@MainActor @Observable
final class RecipientDirectory {
    private var recent: [Entry] = []
    private var device: [Character: [Entry]] = [:]
    @ObservationIgnored private var refreshed: Date?
    @ObservationIgnored private var fetchingRecent = false
    @ObservationIgnored private var deviceAccess: CNAuthorizationStatus?
    @ObservationIgnored private var deviceTask: Task<Void, Never>?

    func warm(api: ComposeAPI?) {
        guard let api else {
            recent = ComposeModel.previewContacts.map { Entry(name: $0.name, email: $0.email) }
            return
        }
        loadDeviceContacts()
        // Reuse the last successful ranking while refreshing it in the background.
        guard !fetchingRecent, refreshed.map({ Date.now.timeIntervalSince($0) < 300 }) != true else { return }
        fetchingRecent = true
        Task { [weak self] in
            defer { self?.fetchingRecent = false }
            guard let contacts = try? await api.recentContacts() else { return }
            self?.recent = contacts.map { Entry(name: $0.name, email: $0.email) }
            self?.refreshed = .now
        }
    }

    func invalidateDeviceContacts() {
        deviceTask?.cancel()
        deviceTask = nil
        deviceAccess = nil
        device = [:]
    }

    func loadDeviceContacts() {
        let access = CNContactStore.authorizationStatus(for: .contacts)
        guard access != deviceAccess else { return }
        invalidateDeviceContacts()
        guard access == .authorized || access == .limited else { return }
        deviceAccess = access
        deviceTask = Task { [weak self] in
            let fetch = Task.detached(priority: .utility) { try Self.readDeviceContacts() }
            let entries = await withTaskCancellationHandler {
                try? await fetch.value
            } onCancel: { fetch.cancel() }
            guard !Task.isCancelled, let self else { return }
            deviceTask = nil
            guard let entries, CNContactStore.authorizationStatus(for: .contacts) == access else {
                deviceAccess = nil
                return
            }
            device = entries
        }
    }

    private nonisolated static func readDeviceContacts() throws -> [Character: [Entry]] {
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var found: [Character: [Entry]] = [:]
        try CNContactStore().enumerateContacts(with: request) { contact, stop in
            if Task.isCancelled { stop.pointee = true; return }
            let name = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            for address in contact.emailAddresses {
                let entry = Entry(name: name, email: address.value as String)
                // Preserve Contacts order, but only scan candidates sharing the first character.
                for key in Set(([entry.emailKey] + entry.nameKeys).compactMap(\.first)) {
                    found[key, default: []].append(entry)
                }
            }
        }
        return found
    }

    /// Normalize once, including last names, instead of allocating strings for every keystroke.
    private nonisolated struct Entry: Sendable {
        let recipient: Recipient
        let emailKey: String
        let nameKeys: [String]

        init(name: String, email: String) {
            recipient = Recipient(name: name, email: email)
            emailKey = email.lowercased()
            let lower = name.lowercased()
            nameKeys = [lower] + lower.split(separator: " ").dropFirst().map(String.init)
        }
    }

    func matches(_ query: String, excluding taken: Set<String>) -> [Recipient] {
        guard let first = query.first else { return [] }
        var seen = taken
        var result: [Recipient] = []
        for source in [recent, device[first] ?? []] {
            for entry in source {
                guard entry.emailKey.hasPrefix(query) || entry.nameKeys.contains(where: { $0.hasPrefix(query) }),
                      seen.insert(entry.emailKey).inserted else { continue }
                result.append(entry.recipient)
                if result.count == DS.Compose.suggestionMax { return result }
            }
        }
        return result
    }
}
