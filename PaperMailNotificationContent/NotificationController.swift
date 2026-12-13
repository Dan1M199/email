import PaperMailShared
import SwiftUI
import UserNotificationsUI

final class NotificationController: UIViewController, UNNotificationContentExtension {
    private let host = UIHostingController(rootView: AnyView(EmptyView()))

    override func viewDidLoad() {
        super.viewDidLoad()
        DS.Font.registerFonts()
        // Match Paper Mail's own Settings → Appearance, which the app shares through the App Group.
        switch Envelope.defaults?.string(forKey: "appearance") {
        case "day": overrideUserInterfaceStyle = .light
        case "night": overrideUserInterfaceStyle = .dark
        default: break
        }
        // The card is the whole platter: no white margin, and no safe-area insets squeezing the text.
        view.backgroundColor = UIColor(DS.Color.bg)
        host.safeAreaRegions = []
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        host.sizingOptions = .preferredContentSize
    }

    func didReceive(_ notification: UNNotification) {
        let content = notification.request.content
        guard let envelope = Envelope(content) else {
            host.rootView = AnyView(Text("New email").textStyle(.body).padding(DS.Space.s16))
            return
        }
        host.rootView = AnyView(AlertPreview(envelope: envelope, avatar: content.userInfo["avatar"] as? Data,
            date: notification.date, open: { [weak self] index in
                Envelope.defaults?.set(["index": index, "time": Date.now.timeIntervalSince1970],
                                       forKey: "prefill." + envelope.id)
                self?.extensionContext?.performNotificationDefaultAction()
            }, dismiss: { [weak self] in self?.extensionContext?.dismissNotificationContentExtension() })
            .id(envelope.id))
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        guard width > 0 else { return }
        let height = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
        if height > 0, preferredContentSize.height != height {
            preferredContentSize = CGSize(width: width, height: height)
        }
    }
}
