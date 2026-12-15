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
    @AppStorage(Prefs.seenWidgets) private var seenWidgets = ""
    @AppStorage(Prefs.shelfLayout) private var shelfLayout = ShelfLayout.standard
    @AppStorage(Prefs.notifications) private var notifications = NotificationLevel.priority
    @AppStorage(Prefs.aiSorting) private var aiSorting = true
    @AppStorage(Prefs.dropNudge) private var dropNudge = DropNudge.seven

    @State private var showsServer = false
    @State private var serverText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.section) {
                ScreenHeader(title: "Settings")

                VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                    GroupLabel(title: "Appearance")
                        .padding(.leading, DS.Space.s16)
                    SegmentedControl(options: AppAppearance.allCases, selection: $appearance) { $0.title }
                }

                SettingsGroup(label: "Accounts") {
                    ForEach(store.connectedAccounts) { account in
                        SettingsRow(
                            title: LocalizedStringKey(account.name),
                            subtitle: LocalizedStringKey(account.needsReauth ? "Needs you to sign in again" : account.email),
                            action: { router.push(.account(account.id)) }
                        ) {
                            AccountBadge(account: account.kind, diameter: DS.Size.avatarSettings)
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
                    SettingsRow(title: "Widgets", value: LocalizedStringKey(showShelf ? (shelfLayout.pages.count == 1 ? "1 page" : "\(shelfLayout.pages.count) pages") : "Hidden"), showsNewDot: SeenWidgets.hasNew(raw: seenWidgets, layout: shelfLayout), action: { router.push(.settingsPage(.widgets)) }) { EmptyView() }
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
                        #if DEBUG
                        SettingsRow(title: "Server", value: LocalizedStringKey(session.serverURL.host() ?? ""), showsChevron: false, action: { editServer(session) }) { EmptyView() }
                        #else
                        SettingsRow(title: "Server", value: LocalizedStringKey(session.serverURL.host() ?? ""), showsChevron: false, action: {}) { EmptyView() }
                        #endif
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
        #if DEBUG
        // TODO(spec): no mockup; a system alert with a field (HIG), like New label in the Move sheet.
        .alert("Server", isPresented: $showsServer) {
            TextField("https://…", text: $serverText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Change") { changeServer() }
        } message: {
            Text("The backend's address, like a new tunnel URL. Changing it signs you out, so you can sign in on the new server.")
        }
        #endif
    }

    #if DEBUG
    private func editServer(_ session: AppSession) {
        serverText = session.serverURL.absoluteString
        showsServer = true
    }

    /// A new address signs out (AppSession.setServer); the sign-in screen opens with it filled in.
    private func changeServer() {
        guard let session else { return }
        guard let url = AppSession.serverURL(from: serverText) else {
            toasts.showError("Enter an address like https://example.trycloudflare.com")
            return
        }
        session.setServer(url)
    }
    #endif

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
            case .unreachable: toasts.showError("Can't reach the server")
            case .failed:
                toasts.showError("Couldn't update")
            }
        }
    }
}

// MARK: - Detail pages

/// Each Inbox setting opens a page of SettingsGroup rows and Chips (B5 Settings).
struct SettingsDetailView: View {
    let page: SettingsPage

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts

    @AppStorage(Prefs.swipeLeft) private var swipeLeft = SwipeAction.defaultLeft
    @AppStorage(Prefs.swipeRight) private var swipeRight = SwipeAction.defaultRight
    @AppStorage(Prefs.cloudAsk) private var cloudAsk: Bool?
    @AppStorage(Prefs.swipeLeftShort) private var swipeLeftShort = SwipeAction.defaultLeftShort
    @AppStorage(Prefs.swipeLeftShort2) private var swipeLeftShort2 = SwipeAction.defaultLeftShort2
    @AppStorage(Prefs.swipeRightShort) private var swipeRightShort = SwipeAction.defaultRightShort
    @AppStorage(Prefs.showShelf) private var showShelf = true
    @AppStorage(Prefs.notifications) private var notifications = NotificationLevel.priority
    @AppStorage(Prefs.aiSorting) private var aiSorting = true
    @AppStorage(Prefs.dropNudge) private var dropNudge = DropNudge.seven

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.section) {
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

    /// The left-swipe set the three slots match, or nil when they were set one by one.
    private var currentLeftPreset: SwipeLeftPreset? {
        SwipeLeftPreset.allCases.first { $0.slots == [swipeLeft, swipeLeftShort, swipeLeftShort2] }
    }

    private var title: LocalizedStringKey {
        switch page {
        case .swipeActions: "Swipe actions"
        case .swipeCustomize: "More customization"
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
            // A visual example (Dec 10, Dan): two left-swipe sets, each shown as a sample message
            // swiped open on its three buttons, picked with the circle on the right. The individual
            // slots (and the right swipe) are only on the More customization page.
            VStack(alignment: .leading, spacing: DS.Space.s16) {
                ForEach(SwipeLeftPreset.allCases) { preset in
                    SwipePresetOption(preset: preset, isSelected: currentLeftPreset == preset) {
                        withAnimation(DS.Motion.quick) {
                            swipeLeft = preset.slots[0]
                            swipeLeftShort = preset.slots[1]
                            swipeLeftShort2 = preset.slots[2]
                        }
                    }
                }
            }
            SettingsGroup(label: "Pick each button") {
                SettingsRow(
                    title: "More customization",
                    subtitle: LocalizedStringKey(currentLeftPreset == nil
                        ? "Custom: \(swipeLeft.label), \(swipeLeftShort.label), \(swipeLeftShort2.label)"
                        : "Swipe right: \(swipeRight.label), \(swipeRightShort.label)"),
                    action: { router.push(.settingsPage(.swipeCustomize)) }
                ) { EmptyView() }
            }
        case .swipeCustomize:
            chipGroup("Full swipe left", SwipeAction.allCases, selection: $swipeLeft, title: \.label)
            chipGroup("Swipe left, second", SwipeAction.allCases, selection: $swipeLeftShort, title: \.label)
            chipGroup("Swipe left, third", SwipeAction.allCases, selection: $swipeLeftShort2, title: \.label)
            chipGroup("Full swipe right", SwipeAction.allCases, selection: $swipeRight, title: \.label)
            chipGroup("Swipe right, second", SwipeAction.allCases, selection: $swipeRightShort, title: \.label)
            note("A short swipe reveals the buttons; a full swipe runs the outermost one. Delete and Unsubscribe are always in the long-press menu, and every swipe action is also a VoiceOver action.")
        case .widgets:
            WidgetsPane()
        case .notifications:
            NotificationSettings().task { await PushNotifications.shared.refreshPermission() }
        case .aiSorting:
            chipGroup("AI sorting", [true, false], selection: $aiSorting) { $0 ? "On" : "Off" }
            note("When off, the Inbox card shows unread counts and Morning Drop is hidden. Nothing else changes.")
            chipGroup("Claude for Ask", [true, false],
                      selection: Binding(get: { cloudAsk ?? false }, set: { cloudAsk = $0 })) { $0 ? "On" : "Off" }
            note("When on, Paper Mail may send your questions and relevant email excerpts to Anthropic. Keyword searches stay out of Claude.")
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
                .padding(.leading, DS.Space.s16)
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
            .padding(.horizontal, DS.Space.s16)
            // A note belongs to the block above it.
            .padding(.top, DS.Space.rowGap - DS.Space.section)
    }

    private func restartDrop() {
        store.restartDrop()
        toasts.show("Today’s Drop is ready again")
    }
}

/// Single-select chips that wrap onto new lines.
struct FlowChips<Option: Hashable>: View {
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
    let accountID: String

    @Environment(MailStore.self) private var store
    @Environment(UndoCenter.self) private var toasts
    @Environment(Router.self) private var router

    @State private var isDisconnecting = false
    @State private var nickname = ""
    @FocusState private var isEditingNickname: Bool

    var body: some View {
        let connected = store.account(id: accountID)
        let account = connected?.kind ?? .gmail
        let name = connected?.name ?? account.name
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.section) {
                ScreenHeader(title: LocalizedStringKey(name))
                HStack(spacing: DS.Space.inner) {
                    AccountBadge(account: account)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(store.address(for: accountID)).textStyle(.bodyStrong)
                        Text(account.name).textStyle(.caption).foregroundStyle(DS.Color.muted)
                    }
                }
                .padding(DS.Space.rowPadH)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.Color.card, in: .ds(DS.Radius.r28))

                SettingsGroup(label: "Nickname") {
                    HStack(spacing: DS.Space.inner) {
                        TextField(account.name, text: $nickname)
                            .textStyle(.bodyStrong)
                            .foregroundStyle(DS.Color.ink)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .focused($isEditingNickname)
                            .onSubmit { Task { await rename() } }
                            .accessibilityLabel("Nickname")
                            // The whole row is the field, so a tap anywhere on it starts typing.
                            .frame(maxWidth: .infinity, minHeight: DS.Size.settingsRow, alignment: .leading)
                        if isEditingNickname && !nickname.isEmpty {
                            Button {
                                nickname = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: DS.Icon.small))
                                    .foregroundStyle(DS.Color.muted)
                                    .frame(width: DS.Size.minHit, height: DS.Size.minHit)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, -DS.Space.s12)
                            .accessibilityLabel("Clear nickname")
                        }
                    }
                    .padding(.horizontal, DS.Space.s12)
                }
                Text("Shown in the switcher, on every email and in widgets. Leave it empty to use “\(account.name)”.")
                    .textStyle(.caption)
                    .foregroundStyle(DS.Color.muted)
                    .padding(.horizontal, DS.Space.s16)
                    // A note belongs to the block above it.
                    .padding(.top, DS.Space.rowGap - DS.Space.section)

                SettingsGroup(label: "Status") {
                    SettingsRow(title: "Connection", value: LocalizedStringKey(status(connected)), showsChevron: false, action: {}) { EmptyView() }
                    if let synced = connected?.lastSyncAt {
                        SettingsRow(title: "Last synced", value: LocalizedStringKey(synced.formatted(.relative(presentation: .named))), showsChevron: false, action: {}) { EmptyView() }
                    }
                    SettingsRow(title: "Unread", value: LocalizedStringKey(store.unreadCount(for: .account(accountID)).formatted()), showsChevron: false, action: {}) { EmptyView() }
                }

                if store.sync == nil {
                    Text("Preview data")
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                        .padding(.horizontal, DS.Space.s16)
                        // A note belongs to the block above it.
                        .padding(.top, DS.Space.rowGap - DS.Space.section)
                } else if let connected {
                    if connected.needsReauth {
                        ConnectAccountButton(account: account, title: "Sign in to \(name) again", loginHint: connected.email)
                    }
                    OutlineButton(title: isDisconnecting ? "Disconnecting…" : "Disconnect \(name)", fillsWidth: true) {
                        Task { await disconnect(connected) }
                    }
                    .disabled(isDisconnecting)
                    Text("Disconnecting removes this account's mail from the app. Nothing changes in \(account.name).")
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                        .padding(.horizontal, DS.Space.s16)
                        // A note belongs to the block above it.
                        .padding(.top, DS.Space.rowGap - DS.Space.section)
                }
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
        }
        .scrollIndicators(.hidden)
        .background(DS.Color.bg)
        .onAppear { nickname = store.account(id: accountID)?.nickname ?? "" }
        // Leaving the field saves it, like Return does.
        .onChange(of: isEditingNickname) { _, editing in
            if !editing { Task { await rename() } }
        }
    }

    private func rename() async {
        // The backend keeps up to 64 characters.
        let value = String(nickname.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        nickname = value
        guard value != (store.account(id: accountID)?.nickname ?? "") else { return }
        // Optimistic (C11): the new name shows everywhere at once; a failure puts the old one back.
        let before = store.connectedAccounts
        var accounts = before
        if let index = accounts.firstIndex(where: { $0.id == accountID }) { accounts[index].nickname = value.isEmpty ? nil : value }
        store.connectedAccounts = ConnectedAccount.named(accounts)
        guard let sync = store.sync else { return }
        do {
            try await sync.setNickname(accountID: accountID, nickname: value)
            toasts.show(value.isEmpty ? "Name cleared" : "Renamed to \(value)")
        } catch {
            store.connectedAccounts = before
            // The field goes back too, so it never shows a name the app isn't using.
            nickname = before.first { $0.id == accountID }?.nickname ?? ""
            toasts.showError("Couldn't rename the account")
        }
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
            toasts.show("\(connected.name) disconnected")
            router.path.removeLast()
        } else {
            toasts.showError("Couldn't disconnect \(connected.name)")
        }
    }
}

struct AddAccountView: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.section) {
                ScreenHeader(title: "Add account")
                SettingsGroup(label: "Personal accounts") {
                    ForEach(AccountKind.mailAccounts) { account in
                        ConnectAccountRow(account: account)
                    }
                }
                Text("Work accounts (Microsoft 365, Google Workspace) aren’t supported.")
                    .textStyle(.caption)
                    .foregroundStyle(DS.Color.muted)
                    .padding(.horizontal, DS.Space.s16)
                    // A note belongs to the block above it.
                    .padding(.top, DS.Space.rowGap - DS.Space.section)
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
        }
        .scrollIndicators(.hidden)
        .background(DS.Color.bg)
    }
}

// MARK: - Connecting

/// Runs a provider sign-in. Gmail and Outlook open Google's or Microsoft's page in a browser sheet; the
/// backend does the OAuth exchange and keeps the tokens (SPEC A2). iCloud has its own page instead
/// (address + app-specific password, `ICloudSignInView`).
@MainActor
private struct AccountConnector {
    let store: MailStore
    let toasts: UndoCenter
    let auth: WebAuthenticationSession

    /// Returns true once the account is connected and its mail has synced. `loginHint` picks the
    /// address to sign in again with; leave it out to add another account.
    func connect(_ account: AccountKind, loginHint: String? = nil) async -> Bool {
        guard let sync = store.sync else {
            toasts.show("Preview data · nothing to connect")
            return false
        }
        switch await sync.connectWithSignIn(account, using: auth, loginHint: loginHint) {
        case .connected:
            toasts.signalSuccess()
            toasts.show("\(account.name) connected")
            return true
        case .cancelled:
            return false
        case let .failed(message):
            toasts.showError(message)
            return false
        }
    }
}

private struct ConnectAccountButton: View {
    let account: AccountKind
    let title: String
    var loginHint: String?

    @Environment(MailStore.self) private var store
    @Environment(UndoCenter.self) private var toasts
    @Environment(\.webAuthenticationSession) private var auth
    @State private var isConnecting = false

    @Environment(Router.self) private var router

    var body: some View {
        PrimaryButton(title: LocalizedStringKey(isConnecting ? "Connecting…" : title), isEnabled: !isConnecting) {
            if account == .icloud {
                router.push(.icloudSignIn(email: loginHint))
                return
            }
            Task {
                isConnecting = true
                _ = await AccountConnector(store: store, toasts: toasts, auth: auth).connect(account, loginHint: loginHint)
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
        let connected = store.connectedAccounts.filter { $0.kind == account }
        SettingsRow(
            title: LocalizedStringKey(account.name),
            subtitle: LocalizedStringKey(subtitle(connected)),
            showsChevron: false,
            action: {
                guard !isConnecting else { return }
                if account == .icloud {
                    router.push(.icloudSignIn(email: nil))
                    return
                }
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

    /// Adding works for a second account of a kind too (two Gmails), so a connected kind still offers it.
    private func subtitle(_ connected: [ConnectedAccount]) -> String {
        if isConnecting { return "Connecting…" }
        let method = account == .icloud ? "App-specific password" : "Sign in with \(account == .gmail ? "Google" : "Microsoft")"
        if connected.isEmpty { return method }
        return connected.count == 1 ? "Add another · \(connected[0].email) is connected" : "Add another · \(connected.count) connected"
    }
}

// MARK: - Swipe presets

/// The two left-swipe sets offered on the Swipe actions page, listed full swipe first.
/// TODO(spec): the second set is a proposal (a delete-first layout); swap it if Dan prefers another.
enum SwipeLeftPreset: String, CaseIterable, Identifiable {
    case archiveFirst, deleteFirst
    var id: String { rawValue }

    /// The faint line above the option: what it's like, then what a full swipe does.
    var caption: LocalizedStringKey {
        switch self {
        case .archiveFirst: "The tidy one: a long swipe tucks it into Archive"
        case .deleteFirst: "The no-nonsense one: a long swipe sends it to Trash"
        }
    }

    var slots: [SwipeAction] {
        switch self {
        case .archiveFirst: [SwipeAction.defaultLeft, SwipeAction.defaultLeftShort, SwipeAction.defaultLeftShort2]
        case .deleteFirst: [.delete, .archive, .snooze]
        }
    }
}

/// One choice: a read sample message resting swiped left on the set's three buttons (outermost,
/// the full-swipe one, at the right edge, as in the Inbox), and a selection circle beside it.
/// The whole option is one button; the sample itself doesn't move.
private struct SwipePresetOption: View {
    let preset: SwipeLeftPreset
    let isSelected: Bool
    let action: () -> Void

    /// Just under the 55% full-swipe threshold, so all three buttons show side by side.
    private static let reveal: CGFloat = -0.54

    private static let sample = MessageRowData(
        sender: "Northwind Air",
        email: "trips@northwind.example",
        initials: "NA",
        time: "9:41",
        subject: "Your boarding pass is ready",
        snippet: "Gate B12, boarding at 8:05. Add it to Wallet before you leave.",
        category: "Travel",
        accountName: "Gmail"
    )

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s8) {
            Text(preset.caption)
                .textStyle(.caption)
                .foregroundStyle(DS.Color.muted)
                .padding(.leading, DS.Space.s16)
                .accessibilityHidden(true)
            tile
        }
    }

    private var tile: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.inner) {
                SwipeRow(
                    id: "settings-swipe-\(preset.rawValue)",
                    trailing: preset.slots.reversed().map { Self.pill($0) },
                    isOpen: .constant(false),
                    isEnabled: false,
                    previewReveal: Self.reveal
                ) {
                    MessageRow(message: Self.sample)
                }
                .clipShape(.ds(DS.Radius.r24))
                .allowsHitTesting(false)
                selectionCircle
            }
            .padding(DS.Space.s12)
            .background(DS.Color.sunkenSoft, in: .ds(DS.Radius.r30))
            .overlay {
                if isSelected {
                    RoundedRectangle.ds(DS.Radius.r30).strokeBorder(DS.Color.primary, lineWidth: DS.Border.emphasis)
                }
            }
            .contentShape(.ds(DS.Radius.r30))
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Swipe left shows \(preset.slots.map(\.label).joined(separator: ", ")). A full swipe runs \(preset.slots[0].label).")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var selectionCircle: some View {
        ZStack {
            Circle()
                .strokeBorder(isSelected ? DS.Color.primary : DS.Color.line, lineWidth: DS.Border.emphasis)
            if isSelected {
                Circle().fill(DS.Color.primary)
                Image(systemName: "checkmark")
                    .font(.system(size: DS.Icon.label, weight: .bold))
                    .foregroundStyle(DS.Color.onPrimary)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: DS.Size.chevronCircle, height: DS.Size.chevronCircle)
    }

    private static func pill(_ action: SwipeAction) -> SwipePill {
        SwipePill(
            id: action.rawValue, title: action.label, icon: action.icon,
            fill: action.fill, foreground: action.textColor, removesRow: false, action: {}
        )
    }
}
