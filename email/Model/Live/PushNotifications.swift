import CryptoKit
import SwiftUI
import UserNotifications

struct AlertPreferences: Codable, Equatable {
    var level = UserDefaults.standard.string(forKey: Prefs.notifications) ?? "priority"
    var disabledAccounts: [String] = []
    var vipEnabled = true
    var vips: [String] = []
    var timeSensitive = true
    var badge = "needs"
}

@MainActor @Observable
final class PushNotifications {
    static let shared = PushNotifications()
    private static let storage = "push.preferences"
    var preferences: AlertPreferences {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(preferences), forKey: Self.storage)
            UserDefaults.standard.set(preferences.level, forKey: Prefs.notifications)
            schedule()
        }
    }
    var status: UNAuthorizationStatus = .notDetermined
    var notice: String?
    var destination: Destination?
    struct Destination: Identifiable {
        let id = UUID()
        let message: String
        let account: String
        let prefill: String?
    }
    private var token: String?
    private var syncing = false
    private var pending = false
    private var register = false
    weak var engine: SyncEngine?
    private let center = UNUserNotificationCenter.current()

    init() {
        preferences = UserDefaults.standard.data(forKey: Self.storage)
            .flatMap { try? JSONDecoder().decode(AlertPreferences.self, from: $0) } ?? AlertPreferences()
    }

    func refreshPermission() async {
        status = await center.notificationSettings().authorizationStatus
    }

    func activate() async {
        await refreshPermission()
        if status == .authorized || status == .provisional || status == .ephemeral {
            UIApplication.shared.registerForRemoteNotifications()
        } else if status == .denied {
            schedule()
        }
    }

    func request() async {
        do { _ = try await center.requestAuthorization(options: [.badge, .sound, .alert]) }
        catch { notice = "Couldn’t request alerts. Try again in Settings." }
        await activate()
    }

    func received(_ data: Data) {
        token = data.map { String(format: "%02x", $0) }.joined()
        register = true
        schedule()
    }

    func signedOut(api: APIClient) {
        if let id = Keychain.read("deviceID"), api.baseURL.scheme == "https" {
            Task { try? await api.send("DELETE", "/devices/" + id) }
        }
        for key in ["deviceID", "pushKey", "pushHost", "unlocked", "registered"] { Keychain.delete(key) }
        center.removeAllDeliveredNotifications()
        token = nil
        destination = nil
        engine = nil
    }

    private func schedule() {
        pending = true
        guard !syncing else { return }
        syncing = true
        Task {
            defer { syncing = false }
            while pending {
                pending = false
                do { try await sync(); notice = nil }
                catch { notice = "Couldn’t sync alerts. We’ll retry when Paper Mail opens." }
            }
        }
    }

    private struct Registration: Encodable {
        let id, token, environment: String
        var key: String?
        let preferences: AlertPreferences
    }
    private struct Response: Decodable { let id: String; let badge: Int }

    private func sync() async throws {
        let session = AppSession()
        guard session.isSignedIn else { return }
        guard session.serverURL.scheme == "https" else { throw URLError(.secureConnectionFailed) }
        let api = session.api
        var prefs = preferences
        if status == .denied { prefs.level = "off" }
        let result: Response
        if register, let token {
            let id = Keychain.read("deviceID") ?? UUID().uuidString.lowercased()
            let key = Keychain.read("pushKey") ?? SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
            guard Keychain.write(id, for: "deviceID"), Keychain.write(key, for: "pushKey"),
                  Keychain.write(api.baseURL.absoluteString, for: "pushHost"),
                  Keychain.write("yes", for: "unlocked", unlockedOnly: true) else { throw URLError(.noPermissionsToReadFile) }
            var reg = Registration(id: id, token: token, environment: Bundle.main.infoDictionary?["PMEnvironment"] as? String ?? "development",
                                   key: Keychain.read("registered") == id ? nil : key, preferences: prefs)
            do { result = try await api.post("/devices", body: reg) }
            catch let error as APIError where error.kind == .server(404) {
                reg.key = key
                result = try await api.post("/devices", body: reg)
            }
            guard Keychain.read("deviceID") == id else {
                try? await api.send("DELETE", "/devices/" + id)
                return
            }
            Keychain.write(id, for: "registered")
            if self.token == token { register = false }
        } else if let id = Keychain.read("registered") {
            result = try await api.patch("/devices/" + id, body: prefs)
        } else { return }
        try? await center.setBadgeCount(result.badge)
    }

    func cleanup(_ ids: [String], badge: Int?) async {
        let delivered = await center.deliveredNotifications()
        let matching = delivered.filter {
            guard let pm = $0.request.content.userInfo["pm"] as? [String: Any], let id = pm["message_id"] as? String else { return false }
            return ids.contains(id)
        }
        center.removeDeliveredNotifications(withIdentifiers: ids + matching.map { $0.request.identifier })
        if let badge { try? await center.setBadgeCount(badge) }
    }

    func handle(_ response: UNNotificationResponse) async {
        let request = response.notification.request
        let op = response.actionIdentifier
        let envelope = Envelope(request.content)
        guard let pm = request.content.userInfo["pm"] as? [String: Any],
              let id = pm["message_id"] as? String, let account = pm["account_id"] as? String else { return }
        if op == UNNotificationDefaultActionIdentifier {
            let key = "prefill." + id
            let item = Envelope.defaults?.dictionary(forKey: key)
            Envelope.defaults?.removeObject(forKey: key)
            var prefill: String?
            if let index = item?["index"] as? Int, let time = item?["time"] as? Double,
               Date.now.timeIntervalSince1970 - time < 300, let replies = envelope?.mail.replies, replies.indices.contains(index) {
                prefill = replies[index]
            }
            destination = Destination(message: id, account: account, prefill: prefill)
            return
        }
        guard let envelope, !envelope.sample else { return }
        let task = UIApplication.shared.beginBackgroundTask(withName: "Mail action")
        defer { if task != .invalid { UIApplication.shared.endBackgroundTask(task) } }
        do {
            let session = AppSession()
            guard session.isSignedIn, session.serverURL.scheme == "https" else { throw URLError(.userAuthenticationRequired) }
            switch op {
            case "reply":
                guard let reply = response as? UNTextInputNotificationResponse else { return }
                try await envelope.reply(reply.userText)
            case "unsubscribe":
                try await session.api.post("/v1/messages/\(id)/unsubscribe", body: [String: String]())
            case "archive", "read", "snooze":
                struct Action: Encodable { let op: String; let ids: [String]; let until: Date? }
                let date = envelope.mail.remindAt
                let until = op == "snooze" ? ((date ?? .distantPast) > .now ? date : Calendar.current.date(byAdding: .day, value: 1, to: .now)) : nil
                try await session.api.post("/v1/messages/actions", body: Action(op: op, ids: [id], until: until))
            default: return
            }
            await cleanup([id], badge: nil)
            let live = engine ?? SyncEngine(session: session, container: MailCache.container())
            await live.sync()
            try? await sync()
        } catch {
            let failure = UNMutableNotificationContent()
            let verb = ["read": "mark that email as read", "snooze": "set that reminder", "unsubscribe": "unsubscribe",
                        "reply": "send that reply"][op] ?? "archive that email"
            failure.title = "Paper Mail"
            failure.body = "Couldn’t \(verb). Open Paper Mail to try again."
            failure.userInfo = ["pm": ["message_id": id, "account_id": account]]
            try? await center.add(.init(identifier: "failure." + id, content: failure, trigger: nil))
        }
    }
}

final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(Set(MailAlert.allCases.map(\.category)))
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken data: Data) {
        PushNotifications.shared.received(data)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushNotifications.shared.notice = "Couldn’t register for alerts. Check your connection and signing settings."
    }

    nonisolated func application(_ application: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let pm = info["pm"] as? [String: Any], let ids = pm["remove"] as? [String] else { return .noData }
        await PushNotifications.shared.cleanup(ids, badge: pm["badge"] as? Int)
        await PushNotifications.shared.engine?.sync()
        return .newData
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await PushNotifications.shared.handle(response)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound, .badge]
    }
}

#if DEBUG
extension PushNotifications {
    static func sample(_ kind: MailAlert) -> UNMutableNotificationContent? {
        guard let url = Bundle.main.url(forResource: kind.rawValue, withExtension: "apns"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let aps = json["aps"] as? [String: Any] else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "Paper Mail"
        content.body = "New email"
        content.threadIdentifier = aps["thread-id"] as? String ?? ""
        content.categoryIdentifier = kind.rawValue
        content.userInfo = json
        content.sound = .default
        content.interruptionLevel = kind == .needsReply ? .timeSensitive : (kind == .receipt ? .passive : .active)
        content.relevanceScore = aps["relevance-score"] as? Double ?? 0.4
        return content
    }

    func test(_ kind: MailAlert, delay: TimeInterval = 2) async {
        if await center.notificationSettings().authorizationStatus == .notDetermined { await self.request() }
        guard let content = Self.sample(kind), let envelope = Envelope(content) else {
            notice = "Couldn’t load the sample alert."
            return
        }
        let formatted = await envelope.formatted(content)
        do {
            try await center.add(.init(identifier: envelope.id, content: formatted,
                                       trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)))
            notice = "Test alert scheduled."
        } catch { notice = "Couldn’t schedule the test alert." }
    }
}
#endif
