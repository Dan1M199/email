import PaperMailShared
import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var fallback: UNNotificationContent?
    private var completion: ((UNNotificationContent) -> Void)?
    private var task: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler handler: @escaping (UNNotificationContent) -> Void) {
        lock.withLock {
            fallback = request.content
            completion = handler
        }
        task = Task {
            DS.Font.registerFonts()
            guard let envelope = Envelope(request.content) else { finish(nil); return }
            finish(await envelope.formatted(request.content))
        }
    }

    private func finish(_ content: UNNotificationContent?) {
        let callback = lock.withLock {
            defer { completion = nil }
            return completion
        }
        if let value = content ?? fallback { callback?(value) }
    }

    override func serviceExtensionTimeWillExpire() {
        task?.cancel()
        finish(nil)
    }
}
