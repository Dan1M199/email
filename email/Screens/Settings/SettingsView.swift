import AuthenticationServices
import SwiftUI

struct SettingsView: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts
    @Environment(AppSession.self) private var session: AppSession?

    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system
    @AppStorage(Prefs.swipeLeft) private var swipeLeft = SwipeAction.defaultLeft
    @AppStorage(Prefs.swipeRight) private var swipeRight = SwipeAction.defaultRight
    @AppStorage(Prefs.showShelf) private var showShelf = true
    @AppStorage(Prefs.shelfSecondPage) private var secondPage = ShelfSecondPage.twoSquares
    @AppStorage(Prefs.notifications) private var notifications = NotificationLevel.priority
    @AppStorage(Prefs.aiSorting) private var aiSorting = true
    @AppStorage(Prefs.dropNudge) private var dropNudge = DropNudge.seven

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                ScreenHeader(title: "Settings")

                VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                    GroupLabel(title: "Appearance")
                        .padding(.leading, 6)
                    SegmentedControl(options: AppAppearance.allCases, selection: $appearance) { $0.title }
                }

                SettingsGroup(label: "Accounts") {
                    if store.sync == nil {
                        ForEach(AccountKind.mailAccounts) { account in
                            SettingsRow(title: LocalizedStringKey(account.name), subtitle: LocalizedStringKey(account.label), action: { router.push(.account(account)) }) {
                                AccountBadge(account: account, diameter: DS.Size.avatarSettings)
                            }
                        }
                    } else {
                        ForEach(store.connectedAccounts) { account in
                            SettingsRow(
                                title: LocalizedStringKey(account.kind.name),
                                subtitle: LocalizedStringKey(account.needsReauth ? "Needs you to sign in again" : account.email),
                                action: { router.push(.account(account.kind)) }
                            ) {
                                AccountBadge(account: account.kind, diameter: DS.Size.avatarSettings)
                            }
                        }
                    }
                    SettingsRow(title: "Add account", titleColor: DS.Color.link, showsChevron: false, action: { router.push(.addAccount) }) {
                        Image(systemName: "plus")
                            .font(.system(size: DS.Icon.small, weight: .semibold))
                            .foregroundStyle(DS.Color.softInk)
                            .frame(width: DS.Size.avatarSettings, height: DS.Size.avatarSettings)
                            .background(DS.Color.soft, in: Circle())
                    }
                }

                SettingsGroup(label: "Inbox") {
                    SettingsRow(title: "Swipe actions", value: LocalizedStringKey("\(swipeLeft.label), \(swipeRight.label)")) { router.push(.settingsPage(.swipeActions)) }
                    SettingsRow(title: "Widgets", value: LocalizedStringKey(showShelf ? secondPage.title : "Hidden")) { router.push(.settingsPage(.widgets)) }
                    SettingsRow(title: "Notifications", value: LocalizedStringKey(notifications.title)) { router.push(.settingsPage(.notifications)) }
                    SettingsRow(title: "AI sorting", value: aiSorting ? "On" : "Off") { router.push(.settingsPage(.aiSorting)) }
                    SettingsRow(title: "Morning Drop", value: LocalizedStringKey(dropNudge.title)) { router.push(.settingsPage(.morningDrop)) }
                }

                SettingsGroup(label: "Privacy") {
                    SettingsRow(title: "Clear Ask history", showsChevron: false, action: clearAskHistory) { EmptyView() }
                }

                SettingsGroup(label: "Developer") {
                    SettingsRow(title: "Components") { router.push(.components) }
                    if let session, let sync = store.sync {
                        SettingsRow(title: "Server", value: LocalizedStringKey(session.serverURL.host() ?? ""), showsChevron: false, action: {}) { EmptyView() }
                        SettingsRow(title: "Sync now", value: sync.isSyncing ? "Syncing…" : nil, showsChevron: false, action: syncNow) { EmptyView() }
                        SettingsRow(title: "Sign out", titleColor: DS.Color.link, showsChevron: false, action: session.signOut) { EmptyView() }
                    }
                }
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
            .padding(.bottom, DS.Space.cardPadHero)
        }
        .scrollIndicators(.hidden)
        .background(DS.Color.bg)
    }

    private func clearAskHistory() {
        let previous = store.askTurns
        guard !previous.isEmpty else {
            toasts.show("Ask history is already empty")
            return
        }
        store.askTurns.removeAll()
        toasts.show("Ask history cleared") { store.askTurns = previous }
    }

    private func syncNow() {
        guard let sync = store.sync else { return }
        Task {
            switch await sync.refresh() {
            case .updated: toasts.show("Updated just now")
            case .offline: toasts.show("You're offline")
            case .failed:
                toasts.signalError()
                toasts.show("Couldn't update")
            }
        }
    }
}

// MARK: - Detail pages

/// Each Inbox setting opens a page of SettingsGroup rows and Chips (B5 Settings).
struct SettingsDetailView: View {
    let page: SettingsPage

    @Environment(MailStore.self) private var store
    @Environment(UndoCenter.self) private var toasts

    @AppStorage(Prefs.swipeLeft) private var swipeLeft = SwipeAction.defaultLeft
    @AppStorage(Prefs.swipeRight) private var swipeRight = SwipeAction.defaultRight
    @AppStorage(Prefs.swipeLeftShort) private var swipeLeftShort = SwipeAction.defaultLeftShort
    @AppStorage(Prefs.swipeLeftShort2) private var swipeLeftShort2 = SwipeAction.defaultLeftShort2
    @AppStorage(Prefs.swipeRightShort) private var swipeRightShort = SwipeAction.defaultRightShort
    @AppStorage(Prefs.showShelf) private var showShelf = true
    @AppStorage(Prefs.shelfSecondPage) private var secondPage = ShelfSecondPage.twoSquares
    @AppStorage(Prefs.notifications) private var notifications = NotificationLevel.priority
    @AppStorage(Prefs.aiSorting) private var aiSorting = true
    @AppStorage(Prefs.dropNudge) private var dropNudge = DropNudge.seven

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                ScreenHeader(title: title)
                content
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
            .padding(.bottom, DS.Space.cardPadHero)
        }
        .scrollIndicators(.hidden)
        .background(DS.Color.bg)
    }

    private var title: LocalizedStringKey {
        switch page {
        case .swipeActions: "Swipe actions"
        case .widgets: "Widgets"
        case .notifications: "Notifications"
        case .aiSorting: "AI sorting"
        case .morningDrop: "Morning Drop"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .swipeActions:
            chipGroup("Full swipe left", SwipeAction.allCases, selection: $swipeLeft, title: \.label)
            chipGroup("Swipe left, second", SwipeAction.allCases, selection: $swipeLeftShort, title: \.label)
            chipGroup("Swipe left, third", SwipeAction.allCases, selection: $swipeLeftShort2, title: \.label)
            chipGroup("Full swipe right", SwipeAction.allCases, selection: $swipeRight, title: \.label)
            chipGroup("Swipe right, second", SwipeAction.allCases, selection: $swipeRightShort, title: \.label)
            note("A short swipe reveals the buttons; a full swipe runs the outermost one. Delete and Unsubscribe are always in the long-press menu, and every swipe action is also a VoiceOver action.")
        case .widgets:
            chipGroup("Widget shelf", [true, false], selection: $showShelf) { $0 ? "Show" : "Hide" }
            chipGroup("Second page", ShelfSecondPage.allCases, selection: $secondPage, title: \.title)
            note("Page 1 is always Needs you. Page 2 shows Unread by account with Bills due, or Unread by account on its own.")
        case .notifications:
            chipGroup("Notify me about", NotificationLevel.allCases, selection: $notifications, title: \.title)
            note("Priority only alerts you about urgent mail and VIPs who need a reply. Push arrives with M9.")
        case .aiSorting:
            chipGroup("AI sorting", [true, false], selection: $aiSorting) { $0 ? "On" : "Off" }
            note("When off, the Inbox card shows unread counts and Morning Drop is hidden. Nothing else changes.")
        case .morningDrop:
            chipGroup("Nudge me at", DropNudge.allCases, selection: $dropNudge, title: \.title)
            SettingsGroup(label: "This week") {
                SettingsRow(title: "Suggestion hit rate", value: "9 of 10", showsChevron: false, action: {}) { EmptyView() }
                SettingsRow(title: "Streak", value: LocalizedStringKey("\(store.dropStreak) days"), showsChevron: false, action: {}) { EmptyView() }
                SettingsRow(title: "Restart today’s Drop", showsChevron: false, action: restartDrop) { EmptyView() }
            }
        }
    }

    private func chipGroup<Option: Hashable>(
        _ label: LocalizedStringKey,
        _ options: [Option],
        selection: Binding<Option>,
        title: @escaping (Option) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            GroupLabel(title: label)
                .padding(.leading, 6)
            FlowChips(options: options, selection: selection, title: title)
        }
    }

    private func chipGroup<Option: Hashable>(
        _ label: LocalizedStringKey,
        _ options: [Option],
        selection: Binding<Option>,
        title: KeyPath<Option, String>
    ) -> some View {
        chipGroup(label, options, selection: selection) { $0[keyPath: title] }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .textStyle(.caption)
            .foregroundStyle(DS.Color.muted)
            .padding(.horizontal, 6)
    }

    private func restartDrop() {
        store.restartDrop()
        toasts.show("Today’s Drop is ready again")
    }
}

/// Single-select chips that wrap onto new lines.
private struct FlowChips<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    var body: some View {
        FlowLayout(spacing: DS.Space.chipGap) {
            ForEach(options, id: \.self) { option in
                Chip(title: LocalizedStringKey(title(option)), isOn: selection == option) {
                    selection = option
                }
            }
        }
    }
}

/// Minimal wrapping layout for chip groups.
struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}

// MARK: - Accounts

struct AccountDetailView: View {
    let account: AccountKind

    @Environment(MailStore.self) private var store
    @Environment(UndoCenter.self) private var toasts
    @Environment(Router.self) private var router

    @State private var isDisconnecting = false

    var body: some View {
        let connected = store.connectedAccount(account)
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                ScreenHeader(title: LocalizedStringKey(account.name))
                HStack(spacing: DS.Space.inner) {
                    AccountBadge(account: account)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(store.address(for: account)).textStyle(.bodyStrong)
                        Text(account.label).textStyle(.caption).foregroundStyle(DS.Color.muted)
                    }
                }
                .padding(DS.Space.rowPadH)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.Color.card, in: .ds(DS.Radius.r28))

                SettingsGroup(label: "Status") {
                    SettingsRow(title: "Connection", value: LocalizedStringKey(status(connected)), showsChevron: false, action: {}) { EmptyView() }
                    if let synced = connected?.lastSyncAt {
                        SettingsRow(title: "Last synced", value: LocalizedStringKey(synced.formatted(.relative(presentation: .named))), showsChevron: false, action: {}) { EmptyView() }
                    }
                    SettingsRow(title: "Unread", value: LocalizedStringKey(store.unreadCount(for: account).formatted()), showsChevron: false, action: {}) { EmptyView() }
                }

                if store.sync == nil {
                    Text("Preview data")
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                        .padding(.horizontal, 6)
                } else if let connected {
                    if connected.needsReauth {
                        ConnectAccountButton(account: account, title: "Sign in to \(account.name) again")
                    }
                    OutlineButton(title: isDisconnecting ? "Disconnecting…" : "Disconnect \(account.name)", fillsWidth: true) {
                        Task { await disconnect(connected) }
                    }
                    .disabled(isDisconnecting)
                    Text("Disconnecting removes this account's mail from the app. Nothing changes in \(account.name).")
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                        .padding(.horizontal, 6)
                } else {
                    ConnectAccountButton(account: account, title: "Connect \(account.name)")
                    Text(connectNote)
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                        .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
        }
        .scrollIndicators(.hidden)
        .background(DS.Color.bg)
    }

    private func status(_ connected: ConnectedAccount?) -> String {
        if store.sync == nil { return "Preview data" }
        guard let connected else { return "Not connected" }
        return connected.needsReauth ? "Needs sign-in" : "Connected"
    }

    private func disconnect(_ connected: ConnectedAccount) async {
        guard let sync = store.sync else { return }
        isDisconnecting = true
        defer { isDisconnecting = false }
        if await sync.disconnect(connected) {
            toasts.show("\(account.name) disconnected")
            router.path.removeLast()
        } else {
            toasts.signalError()
            toasts.show("Couldn't disconnect \(account.name)")
        }
    }

    private var connectNote: LocalizedStringKey {
        switch account {
        case .gmail: "Opens Google sign-in. The server keeps the Gmail access; it never leaves it."
        case .outlook: "Outlook connects with Microsoft sign-in in M4."
        case .icloud: "iCloud connects with an app-specific password in M4."
        case .all: ""
        }
    }
}

struct AddAccountView: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                ScreenHeader(title: "Add account")
                SettingsGroup(label: "Personal accounts") {
                    ForEach(AccountKind.mailAccounts) { account in
                        ConnectAccountRow(account: account)
                    }
                }
                Text("Work accounts (Microsoft 365, Google Workspace) aren’t supported.")
                    .textStyle(.caption)
                    .foregroundStyle(DS.Color.muted)
                    .padding(.horizontal, 6)
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
        }
        .scrollIndicators(.hidden)
        .background(DS.Color.bg)
    }
}

// MARK: - Connecting

/// Runs a provider sign-in. Gmail opens Google's page in a browser sheet; the backend does the OAuth
/// exchange and keeps the tokens (SPEC A2). Outlook and iCloud arrive in M4.
@MainActor
private struct AccountConnector {
    let store: MailStore
    let toasts: UndoCenter
    let auth: WebAuthenticationSession

    /// Returns true once the account is connected and its mail has synced.
    func connect(_ account: AccountKind) async -> Bool {
        guard let sync = store.sync else {
            toasts.show("Preview data · nothing to connect")
            return false
        }
        guard account == .gmail else {
            toasts.show("\(account.name) connects in M4")
            return false
        }
        switch await sync.connectGmail(using: auth, loginHint: store.connectedAccount(.gmail)?.email) {
        case .connected:
            toasts.signalSuccess()
            toasts.show("\(account.name) connected")
            return true
        case .cancelled:
            return false
        case let .failed(message):
            toasts.signalError()
            toasts.show(message)
            return false
        }
    }
}

private struct ConnectAccountButton: View {
    let account: AccountKind
    let title: String

    @Environment(MailStore.self) private var store
    @Environment(UndoCenter.self) private var toasts
    @Environment(\.webAuthenticationSession) private var auth
    @State private var isConnecting = false

    var body: some View {
        PrimaryButton(title: LocalizedStringKey(isConnecting ? "Connecting…" : title), isEnabled: !isConnecting) {
            Task {
                isConnecting = true
                _ = await AccountConnector(store: store, toasts: toasts, auth: auth).connect(account)
                isConnecting = false
            }
        }
    }
}

private struct ConnectAccountRow: View {
    let account: AccountKind

    @Environment(MailStore.self) private var store
    @Environment(UndoCenter.self) private var toasts
    @Environment(Router.self) private var router
    @Environment(\.webAuthenticationSession) private var auth
    @State private var isConnecting = false

    var body: some View {
        let connected = store.connectedAccount(account)
        SettingsRow(
            title: LocalizedStringKey(account.name),
            subtitle: LocalizedStringKey(subtitle(connected)),
            showsChevron: false,
            action: {
                guard !isConnecting else { return }
                Task {
                    isConnecting = true
                    if await AccountConnector(store: store, toasts: toasts, auth: auth).connect(account) {
                        router.path.removeLast()
                    }
                    isConnecting = false
                }
            }
        ) {
            AccountBadge(account: account, diameter: DS.Size.avatarSettings)
        }
    }

    private func subtitle(_ connected: ConnectedAccount?) -> String {
        if isConnecting { return "Connecting…" }
        if let connected { return "Connected as \(connected.email)" }
        return account == .icloud ? "App-specific password" : "Sign in with \(account == .gmail ? "Google" : "Microsoft")"
    }
}
