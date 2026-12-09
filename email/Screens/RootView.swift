import SwiftUI

/// App shell: one NavigationStack for all tabs, the floating BottomBar, sheets and toasts.
struct RootView: View {
    @State private var store: MailStore
    @State private var router = Router()
    @State private var toasts = UndoCenter()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system
    @State private var keyboardVisible = false
    @Namespace private var zoomNamespace

    /// The live app passes the store `SyncEngine` keeps current; previews use preview data.
    init(store: MailStore = MailStore()) {
        _store = State(initialValue: store)
    }

    var body: some View {
        @Bindable var router = router

        NavigationStack(path: $router.path) {
            TabsContainer()
                .toolbarVisibility(.hidden, for: .navigationBar)
                .navigationDestination(for: Route.self) { route in
                    destination(for: route)
                        .toolbarVisibility(.hidden, for: .navigationBar)
                }
        }
        .foregroundStyle(DS.Color.ink)
        .overlay(alignment: .bottom) {
            bottomChrome
                .animation(DS.Motion.standard, value: router.isAtRoot)
                .animation(DS.Motion.quick, value: keyboardVisible)
                .animation(DS.Motion.standard, value: router.isSelecting)
        }
        // Stage the focus behind the avatar menu (C11).
        .scaleEffect(router.showAvatarMenu && !reduceMotion ? DS.Focus.scale : 1)
        .blur(radius: router.showAvatarMenu && !reduceMotion ? DS.Focus.blur : 0)
        .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim, value: router.showAvatarMenu)
        .background { DS.Color.bg.ignoresSafeArea() }
        .overlay(alignment: .topTrailing) {
            avatarMenu
                .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.byUse("avatarMenu", full: DS.Motion.quick), value: router.showAvatarMenu)
                .onChange(of: router.showAvatarMenu) { _, shown in
                    if !shown { DS.Motion.recordUse("avatarMenu") }
                }
        }
        .overlay(alignment: .bottom) {
            ToastHost(bottomPadding: toastPadding)
        }
        .floatingSheet(isPresented: $router.showFilter, usageKey: "filterTray") { FilterTraySheet() }
        .floatingSheet(isPresented: requestBinding(\.moveRequest), usageKey: "move") { MoveSheet() }
        .floatingSheet(isPresented: requestBinding(\.snoozeRequest), usageKey: "snooze") { SnoozeSheet() }
        .sheet(isPresented: $router.showCompose) {
            ComposeView()
                .presentationDetents([.large])
                .presentationCornerRadius(DS.Radius.r36)
                .presentationBackground(DS.Color.bg)
        }
        .fullScreenCover(isPresented: $router.showDrop) {
            MorningDropView()
        }
        .onChange(of: scenePhase) { _, phase in
            // Undo after the app goes to the background: the window ends, the action stays done (C13).
            if phase == .background { toasts.dismiss() }
            if phase == .active { appearance.apply() }
        }
        .onChange(of: appearance, initial: true) { _, value in value.apply() }
        .onChange(of: store.errorNotice) { _, notice in
            guard let notice else { return }
            toasts.showError(notice.message)
        }
        .onChange(of: router.path) {
            router.showAvatarMenu = false
            router.closeSwitcher(reduceMotion: true)
            router.openSwipeID = nil
        }
        .onChange(of: router.tab) {
            router.showAvatarMenu = false
            if router.tab != .inbox { router.closeSwitcher(reduceMotion: true) }
            router.openSwipeID = nil
            if router.isSelecting { router.endSelection() }
        }
        .sensoryFeedback(.success, trigger: toasts.successCount)
        .sensoryFeedback(.error, trigger: toasts.errorCount)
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
        .environment(\.zoomNamespace, zoomNamespace)
        .environment(store)
        .environment(router)
        .environment(toasts)
    }

    // MARK: - Bottom bar

    /// Hidden while pushed and while the keyboard is up, so it never covers a focused field.
    @ViewBuilder
    private var bottomChrome: some View {
        if router.isAtRoot && !keyboardVisible {
            chromeContent
                .overlay { switcherDim }
                .ignoresSafeArea(.keyboard)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var chromeContent: some View {
        ZStack(alignment: .bottom) {
            // Ask draws its own taller fade behind its input field.
            if router.tab != .ask {
                BottomFade(height: 130)
                    .ignoresSafeArea()
            }
            if router.isSelecting {
                // C4.4: the selection bar replaces the tab bar.
                SelectionBar()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                BottomBar(
                    selection: tabBinding,
                    activeFilterCount: store.filter.activeCount,
                    onFilter: { router.showFilter = true },
                    onCompose: { router.showCompose = true },
                    onLongPressInbox: {
                        // C2.2 thumb shortcut: the Inbox scrolls to the top, then the dropdown opens.
                        router.tab = .inbox
                        router.switcherOpenRequest += 1
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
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

    // MARK: - Avatar menu (C2)

    @ViewBuilder
    private var avatarMenu: some View {
        if router.showAvatarMenu {
            ZStack(alignment: .topTrailing) {
                DS.Color.scrim
                    .ignoresSafeArea()
                    .onTapGesture { router.showAvatarMenu = false }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Close menu")
                MenuCard(items: [
                    .init(title: "Cleanup", systemImage: "archivebox", badge: store.cleanup.remaining > 0 ? store.cleanup.remaining.formatted() : nil) {
                        router.push(.cleanup)
                    },
                    .init(title: "Settings", systemImage: "gearshape") {
                        router.push(.settings)
                    },
                ])
                .padding(.top, DS.Space.topInset + 76)
                .padding(.trailing, DS.Space.screenH)
                .transition(.scale(scale: 0.9, anchor: .topTrailing).combined(with: .opacity))
            }
            .transition(.opacity)
        }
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
        if router.isAtRoot { return DS.Size.barItem + 12 }
        if case .message = router.path.last { return DS.Message.barHeight + DS.Space.inner }
        return 12
    }

    // MARK: - Destinations

    @ViewBuilder
    private func destination(for route: Route) -> some View {
        switch route {
        case let .message(id, context, prefill, zoomSource, folder):
            if let zoomSource {
                // C4.1: the row card expands into the page.
                MessageView(startID: id, context: context, prefill: prefill, folder: folder)
                    .navigationTransition(.zoom(sourceID: zoomSource, in: zoomNamespace))
            } else {
                MessageView(startID: id, context: context, prefill: prefill, folder: folder)
            }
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
        case .components:
            ComponentsGalleryView()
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
            tab(.later) { LaterView() }
            tab(.today) { TodayView() }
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
