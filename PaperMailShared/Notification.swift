import Contacts
import CryptoKit
import Intents
import SwiftUI
import UserNotifications

public enum NotificationSound: String { case regular, priority }

public enum MailAlert: String, CaseIterable, Codable {
    case needsReply = "NEEDS_REPLY", people = "PEOPLE", bill = "BILL"
    case receipt = "RECEIPT", newsletter = "NEWSLETTER", other = "DEFAULT"

    public var category: UNNotificationCategory {
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Reply",
            options: .authenticationRequired, icon: .init(systemImageName: "arrowshape.turn.up.left"),
            textInputButtonTitle: "Send", textInputPlaceholder: "Reply to sender")
        let read = UNNotificationAction(identifier: "read", title: "Mark as Read", options: [],
                                        icon: .init(systemImageName: "envelope.open"))
        let archive = UNNotificationAction(identifier: "archive", title: "Archive", options: [],
                                           icon: .init(systemImageName: "archivebox"))
        let actions: [UNNotificationAction]
        switch self {
        case .needsReply: actions = [reply, archive]
        case .people: actions = [reply, read]
        case .bill: actions = [.init(identifier: "snooze", title: "Remind me", options: [],
                                     icon: .init(systemImageName: "bell")), read]
        case .newsletter: actions = [archive, .init(identifier: "unsubscribe", title: "Unsubscribe",
            options: [.authenticationRequired, .destructive], icon: .init(systemImageName: "nosign"))]
        default: actions = [archive, read]
        }
        return UNNotificationCategory(identifier: rawValue, actions: actions, intentIdentifiers: ["INSendMessageIntent"],
            hiddenPreviewsBodyPlaceholder: "New email", categorySummaryFormat: "%u more from %@", options: [])
    }
}

public struct AlertMail: Codable {
    public let sender, email, recipient, account, subject, summary, preview, reason: String
    public let replies: [String]
    public let priority, unsubscribeAvailable: Bool
    public let others: Int
    public let avatarUrl: String?
    public let remindAt: Date?

    public var initials: String {
        let names = sender.split(separator: " ")
        return [names.first, names.count > 1 ? names.last : nil].compactMap { $0?.first.map(String.init) }.joined().uppercased()
    }
}

public struct Envelope {
    public let id, account: String
    public let kind: MailAlert
    public let mail: AlertMail
    public let sample: Bool

    public init?(_ content: UNNotificationContent) {
        guard let pm = content.userInfo["pm"] as? [String: Any],
              let mid = pm["message_id"] as? String, let aid = pm["account_id"] as? String,
              let category = MailAlert(rawValue: content.categoryIdentifier),
              let encoded = pm["enc"] as? String, let blob = Data(base64Encoded: encoded) else { return nil }
        var key = Keychain.read("pushKey").flatMap { Data(base64Encoded: $0) }
        sample = pm["sample"] as? Bool == true
        #if DEBUG
        if sample { key = Data(0..<32) }
        #endif
        guard let key, let box = try? AES.GCM.SealedBox(combined: blob),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key),
                                            authenticating: Data("\(mid):\(aid):\(category.rawValue)".utf8)),
              let decoded = try? APIClient.decoder.decode(AlertMail.self, from: plain) else { return nil }
        id = mid
        account = aid
        kind = category
        mail = decoded
    }

    /// Created once: each `UserDefaults(suiteName:)` sets up a new preferences source (and logs a CFPrefs warning).
    public static let defaults = UserDefaults(suiteName: "group.com.emaildan.dan")

    public func reply(_ text: String) async throws {
        struct Reply: Encodable { var text, signature: String }
        guard !sample, let host = Keychain.read("pushHost"), let url = URL(string: host), url.scheme == "https",
              let token = Keychain.read("appToken") else { throw URLError(.userAuthenticationRequired) }
        let signature = Self.defaults?.string(forKey: "signature." + account) ?? ""
        try await APIClient(baseURL: url, token: token).post("/v1/messages/\(id)/reply", body: Reply(text: text, signature: signature))
    }

    private func photo() async -> Data? {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .authorized || status == .limited {
            let results = try? CNContactStore().unifiedContacts(matching: CNContact.predicateForContacts(matchingEmailAddress: mail.email),
                keysToFetch: [CNContactThumbnailImageDataKey as CNKeyDescriptor])
            if let data = results?.first?.thumbnailImageData { return data }
        }
        guard let url = mail.avatarUrl.flatMap(URL.init(string:)), url.scheme == "https" else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 2
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let (data, _) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 2)),
              data.count <= 512_000, UIImage(data: data) != nil else { return nil }
        return data
    }

    @MainActor private func tile() -> Data? {
        let tile = Circle().fill(DS.Color.avatarTint(for: mail.email))
            .overlay { Text(mail.initials).font(DS.Font.initials(DS.Alert.tileType)).foregroundStyle(DS.Color.onTint) }
            .frame(width: DS.Alert.tile, height: DS.Alert.tile)
        return ImageRenderer(content: tile).uiImage?.pngData()
    }

    public func formatted(_ original: UNNotificationContent) async -> UNNotificationContent {
        guard let result = original.mutableCopy() as? UNMutableNotificationContent else { return original }
        result.title = mail.sender
        var body = (mail.priority || kind == .needsReply) && !mail.summary.isEmpty ? mail.summary : mail.preview
        if kind == .bill, let date = mail.remindAt {
            body = "Remind me \(date.formatted(.dateTime.month().day())) · " + body
        }
        // Communication notifications don't show a subtitle, so "Account · subject" leads the body,
        // trimmed to about one line as in the mockup.
        let heading = "\(mail.account) · \(mail.subject)"
        let limit = DS.Alert.headingCharacters
        result.body = (heading.count > limit ? String(heading.prefix(limit - 1)) + "…" : heading) + "\n" + body
        result.threadIdentifier = account
        result.summaryArgument = mail.account
        result.userInfo["suggested_replies"] = mail.replies
        result.userInfo["message_id"] = id
        result.userInfo["account_id"] = account
        result.userInfo["remind_at"] = mail.remindAt?.ISO8601Format()
        let image = await photo()
        let fallback = image == nil ? await tile() : nil
        guard let data = image ?? fallback else { return original }
        result.userInfo["avatar"] = data
        let sender = INPerson(personHandle: .init(value: mail.email, type: .emailAddress), nameComponents: nil,
                              displayName: mail.sender, image: INImage(imageData: data), contactIdentifier: nil, customIdentifier: nil)
        let me = INPerson(personHandle: .init(value: mail.recipient, type: .emailAddress), nameComponents: nil,
                          displayName: "Me", image: nil, contactIdentifier: nil, customIdentifier: nil,
                          isMe: true, suggestionType: .none)
        let intent = INSendMessageIntent(recipients: [me], outgoingMessageType: .outgoingMessageText,
            content: result.body, speakableGroupName: nil, conversationIdentifier: account,
            serviceName: "Paper Mail", sender: sender, attachments: nil)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .outgoing
        do {
            try await interaction.donate()
            return try result.updating(from: intent)
        } catch {
            return original
        }
    }
}

extension DS {
    public enum Alert {
        public static let tile: CGFloat = 300
        public static let tileType: CGFloat = 108
        public static let avatar: CGFloat = 40
        public static let summaryPadding: CGFloat = 14
        public static let replyHeight: CGFloat = 38
        /// "Account · subject" fits one lock-screen line at default text size.
        public static let headingCharacters = 40
        public static let subject = TextStyle.messageSubject.size(22, lineHeight: 24.64)
        public static let body = TextStyle.bodyL.size(15, lineHeight: 23.25)
    }
}
