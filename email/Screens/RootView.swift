import Combine
import Contacts
import SwiftUI

/// App shell: one NavigationStack for all tabs, the floating BottomBar, sheets and toasts.
struct RootView: View {
    @Binding private var widgetDestination: WidgetDestination?
    @State private var store: MailStore
    @State private var router = Router()
    @State private var toasts = UndoCenter()
    @Environment(AppSession.self) private var session: AppSession?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system
    @State private var alerts = PushNotifications.shared
    @AppStorage("alertOnboardingSeen") private var alertOnboardingSeen = false
    @State private var showAlertStep = false
    @State private var keyboardVisible = false

    /// The live app passes the store `SyncEngine` keeps current; previews use preview data.
    init(store: MailStore = MailStore(), widgetDestination: Binding<WidgetDestination?> = .constant(nil)) {
        _widgetDestination = widgetDestination
        _store = State(initialValue: store)
    }

    var body: some View {
        @Bindable var router = router

        NavigationStack(path: $router.path) {
            TabsContainer()
                // A tap elsewhere on the screen shrinks the bar (it doesn't take the tap).
                .simultaneousGesture(TapGesture().onEnded {
                    guard router.isAtRoot, !router.barMinimized else { return }
                    withAnimation(DS.Motion.standard) { router.barMinimized = true }
                })
                .toolbarVisibility(.hidden, for: .navigationBar)
                .navigationDestination(for: Route.self) { route in
                    destination(for: route)
                        .modifier(PushedChrome(route: route))
                }
        }
        .onChange(of: widgetDestination, initial: true) { _, requested in
            guard let requested else { return }
            widgetDestination = nil
            router.path.removeAll()
            router.endSelection()
            router.showFilter = false
            router.showSwitcher = false
            router.barMinimized = false
            switch requested {
            case .ask:
                router.openAsk(focus: true)
            case .unread:
                router.tab = .inbox
                store.selectAccount(.all)
                store.showUnreadInbox()
                router.scrollToTopRequest += 1
            }
        }
        .foregroundStyle(DS.Color.ink)
        .overlay(alignment: .bottom) {
            bottomChrome
                .animation(DS.Motion.standard, value: router.isAtRoot)
                .animation(DS.Motion.resolve(DS.Motion.quick, reduceMotion: reduceMotion), value: hidesBarForInput)
                .animation(DS.Motion.standard, value: router.isSelecting)
        }
        // Stage the focus behind the native sheets (C11); the system dims and blocks taps.
        .stagedFocus(!router.moveRequest.isEmpty || !router.snoozeRequest.isEmpty)
        .background { DS.Color.bg.ignoresSafeArea() }
        .overlay(alignment: .bottom) {
            ToastHost(bottomPadding: toastPadding)
        }
        // The filter tray stays custom: it grows out of the filter button (C2.1, the bar's signature).
        .floatingSheet(
            isPresented: $router.showFilter,
            usageKey: "filterTray",
            origin: router.filterButtonFrame,
            onCover: { covered in
                router.filterCovered = covered
                if !covered { router.filterLanded += 1 }
            }
        ) {
            FilterTraySheet()
        }
        .sheet(isPresented: requestBinding(\.moveRequest)) {
            MoveSheet().dsSheetPresentation()
        }
        .sheet(isPresented: requestBinding(\.snoozeRequest)) {
            SnoozeSheet().dsSheetPresentation()
        }
        .overlay(alignment: .bottom) {
            if let deadline = toasts.sendDeadline {
                SendCountdown(deadline: deadline) { toasts.undoSend() }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(DS.Motion.resolve(DS.Motion.standard, reduceMotion: reduceMotion), value: toasts.sendDeadline)
        .fullScreenCover(isPresented: $router.showCompose) {
            ComposeView()
        }
        .fullScreenCover(isPresented: $router.showDrop) {
            MorningDropView()
        }
        .onChange(of: scenePhase) { _, phase in
            // Undo after the app goes to the background: the window ends, the action stays done (C13).
            if phase == .background {
                toasts.dismiss()
                UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: Prefs.lastLooked)
            }
            if phase == .active { appearance.apply() }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active, let engine = store.sync else { return }
            alerts.engine = engine
            await alerts.activate()
            if !alertOnboardingSeen, alerts.status == .notDetermined, alerts.destination == nil {
                showAlertStep = true
            }
        }
        .alert("Priority mail", isPresented: $showAlertStep) {
            Button("Turn on alerts for priority mail") {
                alertOnboardingSeen = true
                alerts.preferences.level = "priority"
                Task { await alerts.request() }
            }
            Button("Not now", role: .cancel) { alertOnboardingSeen = true }
        } message: {
            Text("Get an alert when an important email arrives.")
        }
        .onChange(of: store.connectedAccounts, initial: true) {
            for account in store.connectedAccounts {
                Envelope.defaults?.set(ComposeModel.signature(for: account.id), forKey: "signature." + account.id)
            }
        }
        .task(id: alerts.destination?.id) {
            guard let dest = alerts.destination else { return }
            if store.mail(id: dest.message) == nil { await store.sync?.sync() }
            guard !Task.isCancelled else { return }
            alerts.destination = nil
            guard let mail = store.mail(id: dest.message), mail.accountID == dest.account else {
                toasts.showError("That email isn’t available.")
                return
            }
            router.tab = .inbox
            router.path = []
            router.showFilter = false
            router.endSelection()
            store.selectAccount(.account(dest.account))
            router.openMessage(dest.message, in: store.mails.filter { $0.accountID == dest.account }.map(\.id), prefill: dest.prefill)
        }
        .onChange(of: appearance, initial: true) { _, value in value.apply() }
        .onChange(of: store.errorNotice) { _, notice in
            guard let notice else { return }
            toasts.showError(notice.message)
        }
        .onChange(of: router.path) {
            router.closeSwitcher(reduceMotion: true)
            router.openSwipeID = nil
        }
        .onChange(of: router.tab) {
            router.barMinimized = false
            if router.tab != .inbox { router.closeSwitcher(reduceMotion: true) }
            router.openSwipeID = nil
            if router.isSelecting { router.endSelection() }
        }
        .sensoryFeedback(.success, trigger: toasts.successCount)
        .sensoryFeedback(.error, trigger: toasts.errorCount)
        .task(id: scenePhase) {
            guard scenePhase == .active, store.sync != nil, let session else { return }
            store.recipientDirectory.warm(api: ComposeAPI(api: session.api))
        }
        .onReceive(NotificationCenter.default.publisher(for: .CNContactStoreDidChange).receive(on: RunLoop.main)) { _ in
            store.recipientDirectory.invalidateDeviceContacts()
            if scenePhase == .active, store.sync != nil { store.recipientDirectory.loadDeviceContacts() }
        }
        .task {
            // Start the email renderer's web process early so the first message opens quickly.
            try? await Task.sleep(for: .seconds(1))
            EmailWebViewPool.prewarm()
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: UIResponder.keyboardWillShowNotification) {
                keyboardVisible = true
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: UIResponder.keyboardWillHideNotification) {
                keyboardVisible = false
            }
        }
        .environment(store)
        .environment(router)
        .environment(toasts)
    }

    // MARK: - Bottom bar

    private var hidesBarForInput: Bool {
        keyboardVisible || (router.tab == .ask && router.askInputFocused)
    }

    /// Hidden while pushed and while editing, including with a hardware keyboard.
    @ViewBuilder
    private var bottomChrome: some View {
        if router.isAtRoot && !hidesBarForInput && toasts.sendDeadline == nil {
            chromeContent
                .opacity(router.showSwitcher ? DS.Switcher.contentOpacity : 1)
                .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim, value: router.showSwitcher)
                .overlay { switcherDim }
                .ignoresSafeArea(.keyboard)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var chromeContent: some View {
        ZStack(alignment: .bottom) {
            if router.isSelecting {
                // C4.4: the selection bar replaces the tab bar.
                SelectionBar()
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            } else {
                BottomBar(
                    selection: tabBinding,
                    activeFilterCount: store.filter.activeCount,
                    onFilter: { router.showFilter = true },
                    onCompose: {
                        // A draft left open (the app quit mid-message) comes back as it was (C7).
                        if !router.composeDraft.hasContent, let open = ComposeDraftStore.openDraft() { router.composeDraft = open }
                        router.showCompose = true
                    },
                    isMinimized: router.barMinimized,
                    filterConfirmed: router.filterConfirmed,
                    filterLanded: router.filterLanded,
                    isFilterCovered: router.showFilter || router.filterCovered,
                    onExpand: { withAnimation(DS.Motion.standard) { router.barMinimized = false } },
                    onFilterFrame: { frame in
                        // Only the resting frame: while the tray is up or folding back, the bar is
                        // scaled behind it.
                        if !router.showFilter && !router.filterCovered { router.filterButtonFrame = frame }
                    },
                    onLongPressInbox: {
                        // C2.2 thumb shortcut: the Inbox scrolls to the top, then the dropdown opens.
                        router.tab = .inbox
                        router.switcherOpenRequest += 1
                    }
                )
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// The bar and its fade dim with the Inbox while the account dropdown is open (the scrim is masked
    /// to the chrome so the fade doesn't double-dim the list behind it). Tapping it closes the dropdown.
    private var switcherDim: some View {
        DS.Color.scrim
            .ignoresSafeArea()
            .mask { chromeContent.allowsHitTesting(false) }
            .opacity(router.showSwitcher ? 1 : 0)
            .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim, value: router.showSwitcher)
            .allowsHitTesting(router.showSwitcher)
            .onTapGesture {
                router.closeSwitcher(reduceMotion: reduceMotion)
            }
            .accessibilityHidden(true)
    }

    private var tabBinding: Binding<AppTab> {
        Binding(
            get: { router.tab },
            set: { newTab in
                if router.select(newTab) {
                    let previous = store.filter
                    guard previous.isActive else { return }
                    store.filter.reset()
                    toasts.show("Filters cleared") { store.filter = previous }
                }
            }
        )
    }

    /// Presents a sheet while a request list is non-empty; dismissing clears it.
    private func requestBinding(_ keyPath: ReferenceWritableKeyPath<Router, [String]>) -> Binding<Bool> {
        Binding(
            get: { !router[keyPath: keyPath].isEmpty },
            set: { if !$0 { router[keyPath: keyPath] = [] } }
        )
    }

    /// Toasts sit 12 above the bottom bar, the reply bar, or the safe area.
    private var toastPadding: CGFloat {
        if router.isAtRoot { return DS.Size.barItem + DS.Space.s12 }
        if case .message = router.path.last { return DS.Message.barHeight + DS.Space.inner }
        return DS.Space.s12
    }

    // MARK: - Destinations

    @ViewBuilder
    private func destination(for route: Route) -> some View {
        switch route {
        case let .message(id, context, prefill, folder):
            // The interactive zoom transition would consume pinch-to-fit and pop the reader.
            MessageView(startID: id, context: context, prefill: prefill, folder: folder)
        case .inboxReport(let kind):
            InboxReportView(kind: kind)
        case .cleanup:
            CleanupView()
        case .settings:
            SettingsView()
        case let .settingsPage(page):
            SettingsDetailView(page: page)
        case let .account(accountID):
            AccountDetailView(accountID: accountID)
        case .addAccount:
            AddAccountView()
        case let .icloudSignIn(email):
            ICloudSignInView(email: email)
        case .components:
            ComponentsGalleryView()
        }
    }
}

/// Pushed screens use the system navigation bar for Back, so the back button and the edge swipe are
/// the ones every iPhone user knows. The bar carries no title or background: each screen draws its own
/// `displayXL` title below it. Message keeps its own chrome (the header pill holds Back, C5).
private struct PushedChrome: ViewModifier {
    let route: Route

    func body(content: Content) -> some View {
        if case .message = route {
            content.toolbarVisibility(.hidden, for: .navigationBar)
        } else {
            content
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        }
    }
}

/// Keeps every tab alive so switching tabs keeps scroll position and Ask state.
private struct TabsContainer: View {
    @Environment(Router.self) private var router

    var body: some View {
        ZStack {
            tab(.inbox) { InboxView() }
            tab(.ask) { AskView() }
        }
        .animation(DS.Motion.quick, value: router.tab)
    }

    private func tab<Content: View>(_ tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        let isActive = router.tab == tab
        return content()
            .opacity(isActive ? 1 : 0)
            .allowsHitTesting(isActive)
            .accessibilityHidden(!isActive)
    }
}

/// Only this small card ticks. The inbox and web reader stay out of the countdown.
private struct SendCountdown: View {
    let deadline: ContinuousClock.Instant
    let undo: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: DS.Space.inner) {
            TimelineView(.animation(minimumInterval: reduceMotion ? 1 : DS.Letter.frameInterval)) { _ in
                let remaining = ContinuousClock.now.duration(to: deadline)
                let fraction = min(1, max(0, remaining / UndoCenter.single))
                VStack(spacing: DS.Space.rowGap) {
                    HStack(spacing: DS.Space.inner) {
                        SendFlight(progress: reduceMotion ? DS.Letter.stillFrame : 1 - fraction)
                        Text("Sending in \(max(1, Int(ceil(remaining / .seconds(1)))))s")
                            .textStyle(.cardTitle)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                            .layoutPriority(1)
                    }
                    GeometryReader { proxy in
                        Capsule().fill(DS.Color.sunken)
                            .overlay(alignment: .leading) {
                                Capsule().fill(DS.Color.primary)
                                    .frame(width: proxy.size.width * fraction)
                            }
                    }
                    .frame(height: DS.Letter.progressHeight)
                    .accessibilityHidden(true)
                }
            }
            PrimaryButton(title: "Undo Send", size: .large, action: undo)
        }
        .foregroundStyle(DS.Color.ink)
        .padding(DS.Space.stack)
        .frame(maxWidth: DS.Letter.sendCardWidth)
        .background(DS.Color.card, in: .ds(DS.Radius.r30))
        .overlay { RoundedRectangle(cornerRadius: DS.Radius.r30, style: .continuous)
                .strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline).allowsHitTesting(false) }
        .contentShape(Rectangle())
        .padding(.horizontal, DS.Space.screenH)
        .padding(.bottom, DS.Space.rowGap)
        .accessibilityAction(.escape, undo)
    }
}
