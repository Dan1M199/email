import SwiftUI

struct InboxView: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage(Prefs.showShelf) private var showShelf = true

    // Scroll + pull to refresh (C4.5)
    /// Pull distance lives in its own observable so only the indicator redraws while pulling;
    /// ordinary scrolling never re-renders the Inbox (keeps scrolling at 120 Hz).
    @State private var pull = PullMetrics()
    /// How far the large title has scrolled away (0…1); read only by the title's own modifier.
    @State private var titleCollapse = TitleCollapse()
    @State private var showsCompactHeader = false
    @State private var reserveRefreshSpace = false
    @State private var refresh = RefreshPhase.idle
    @State private var refreshTick = 0
    @State private var beforeRefresh: Set<String> = []
    @State private var refreshingMailbox: String?
    private var showingFirstLoad: Bool {
        store.mailbox.isLocal && store.mails.isEmpty && store.sync?.awaitingFirstSync == true
    }
    @State private var viewportHeight: CGFloat = 0

    /// +1 when the new mailbox is later in the switcher order (content enters from trailing), −1 if earlier.
    @State private var mailboxDirection: CGFloat = 1

    // Range select down the avatar column (C4.4)
    /// Row frames for range select. Only the gesture reads them, so they're kept out of SwiftUI's
    /// dependency graph: rows loading during a scroll never re-render the Inbox.
    @State private var rowFrames = RowFrames()
    @State private var rangeAnchor: String?
    @State private var rangeBaseline: Set<String> = []
    @State private var rangeSelects = true
    @State private var rangeTick = 0

    private static let contentSpace = "inboxContent"

    var body: some View {
        // One projection supplies the rows, navigation, range selection and selection cleanup.
        let list = InboxList(store: store)
        let switcherOpen = router.showSwitcher
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.stack) {
                    header(ids: list.ids)
                        .modifier(CollapsingTitle(metrics: titleCollapse, reduceMotion: reduceMotion))
                        .id(ScrollAnchor.top)
                        .zIndex(1)
                    belowHeader(list)
                }
                .padding(.horizontal, DS.Space.screenH)
                .padding(.top, DS.Space.topInset + (reserveRefreshSpace ? DS.Letter.refreshSpace : 0))
                .padding(.bottom, DS.Space.barClearance)
                .background {
                    // C4.4: tapping empty space leaves multi-select.
                    if router.isSelecting {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { endSelection() }
                    }
                }
                .overlay(alignment: .top) {
                    // Stay with the content if the user resumes scrolling before sync finishes.
                    RefreshIndicator(phase: refresh, metrics: pull, reserved: reserveRefreshSpace)
                        .animation(motion(DS.Motion.quick), value: refresh)
                }
                .coordinateSpace(.named(Self.contentSpace))
                .gesture(
                    AvatarColumnPanGesture(
                        isEnabled: router.isSelecting,
                        maxStartX: DS.Space.screenH + DS.Space.rowPadH + DS.Size.avatarRow + DS.Space.rowGap,
                        coordinateSpace: .named(Self.contentSpace),
                        onBegan: { rangeBegan($0, ids: list.ids) },
                        onChanged: { rangeChanged($0, ids: list.ids) },
                        onEnded: { rangeAnchor = nil }
                    )
                )
                .animation(motion(DS.Motion.standard), value: reserveRefreshSpace)
                .animation(DS.Motion.quick, value: router.isSelecting)
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(switcherOpen)
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in
                viewportHeight = height
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                let newPull = max(-offset, 0)
                if newPull != pull.distance { pull.distance = newPull }
                // Clamped, so scrolling further down the list writes nothing.
                let collapse = min(max(offset / DS.Size.compactHeaderOffset, 0), 1)
                if collapse != titleCollapse.progress { titleCollapse.progress = collapse }
                updateBarMinimized(offset: offset)
                let compact = offset > DS.Size.compactHeaderOffset
                if compact != showsCompactHeader { showsCompactHeader = compact }
                if newPull >= DS.Size.refreshTrigger && pull.canTrigger && refresh == .idle {
                    startRefresh()
                }
            }
            .onScrollPhaseChange { _, phase in
                pull.canTrigger = phase == .interacting
                if phase != .interacting && refresh != .idle { reserveRefreshSpace = true }
                // Scrolling closes any open swipe row.
                if phase == .interacting, router.openSwipeID != nil {
                    router.openSwipeID = nil
                }
            }
            .overlay(alignment: .top) {
                compactHeader
                    .opacity(switcherOpen ? 0 : 1)
                    .allowsHitTesting(!switcherOpen)
                    .animation(motion(DS.Motion.standard), value: showsCompactHeader)
            }
            .onChange(of: router.switcherOpenRequest) {
                // Long-press on the Inbox tab or a tap on the compact title: back to the top, then open.
                withAnimation(motion(DS.Motion.standard)) {
                    proxy.scrollTo(ScrollAnchor.top, anchor: .top)
                } completion: {
                    router.openSwitcher(selection: store.mailbox, scope: store.currentScope, reduceMotion: reduceMotion)
                }
            }
            .onChange(of: router.scrollToTopRequest) {
                guard router.tab == .inbox else { return }
                withAnimation(motion(DS.Motion.standard)) { proxy.scrollTo(ScrollAnchor.top, anchor: .top) }
            }
        }
        .background(DS.Color.bg)
        // Folders other than Inbox and Snoozed are read from the server when they're opened.
        .task(id: store.mailbox) { await store.openFeed() }
        .sensoryFeedback(.impact(weight: .light), trigger: refreshTick)
        .sensoryFeedback(.success, trigger: refresh) { _, phase in phase == .done }
        .sensoryFeedback(.selection, trigger: rangeTick)
        .onChange(of: list.ids) { _, ids in
            guard !router.selectedIDs.isEmpty else { return }
            // Drop selections that left the list (archived, filtered out).
            let visible = Set(ids)
            if !router.selectedIDs.isSubset(of: visible) {
                router.selectedIDs.formIntersection(visible)
            }
        }
    }

    private enum ScrollAnchor: Hashable { case top }

    // MARK: - Below the header

    /// Everything under the title. While the account dropdown is open it stays in place under the
    /// scrim, scaled to 0.96 from the top and softly blurred (C11 staging); tapping the scrim closes it.
    private func belowHeader(_ list: InboxList) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.stack) {
            Group {
                if store.filter.isActive {
                    activeFilterRow
                }
                // Widgets and the AI card describe the inbox, so other folders leave them out.
                if showShelf && store.mailbox.isInbox && !showingFirstLoad {
                    WidgetShelf()
                }
            }
            .opacity(router.isSelecting ? 0.4 : 1)
            .allowsHitTesting(!router.isSelecting)
            .accessibilityHidden(router.isSelecting)
            mailboxContent(list)
        }
        .scaleEffect(router.showSwitcher && !reduceMotion ? DS.Switcher.contentScale : 1, anchor: .top)
        .blur(radius: router.showSwitcher && !reduceMotion && !reduceTransparency ? DS.Switcher.contentBlur : 0)
        .opacity(router.showSwitcher ? DS.Switcher.contentOpacity : 1)
        .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim, value: router.showSwitcher)
        .allowsHitTesting(!router.showSwitcher)
        .overlay(alignment: .top) { switcherScrim }
        .accessibilityHidden(router.showSwitcher)
    }

    /// The message list, keyed by mailbox: a new mailbox slides in 24 pt from the side it sits on in the
    /// switcher order while the old one fades (C2.2). A ZStack so the two overlap instead of stacking.
    private func mailboxContent(_ list: InboxList) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                messageList(list)
            }
            .animation(DS.Motion.reduced, value: showingFirstLoad)
            .environment(\.mailFolder, store.mailbox.folder)
            .id(store.mailbox.key + store.viewTitle)
            .transition(
                reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .offset(x: DS.Switcher.contentSlide * mailboxDirection).combined(with: .opacity),
                        removal: .opacity
                    )
            )
        }
    }

    /// Extend behind the title too so the backdrop has no seam at the header's bottom edge.
    /// The higher header z-index keeps the account panel clear and tappable.
    private var switcherScrim: some View {
        DS.Color.scrim
            .padding(.horizontal, -DS.Space.screenH)
            .padding(.vertical, -viewportHeight)
            // The backdrop extends under the title visually. Keep the opening tap out
            // of the dismissal area, including while the panel is animating.
            .contentShape(Rectangle())
            .opacity(router.showSwitcher ? 1 : 0)
            .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim, value: router.showSwitcher)
            .allowsHitTesting(router.showSwitcher)
            .onTapGesture {
                router.closeSwitcher(reduceMotion: reduceMotion)
            }
            .accessibilityHidden(true)
    }

    private func motion(_ animation: Animation) -> Animation {
        DS.Motion.resolve(animation, reduceMotion: reduceMotion)
    }

    // MARK: - Header

    @ViewBuilder
    private func header(ids: [String]) -> some View {
        if router.isSelecting {
            selectionHeader(ids: ids)
        } else {
            standardHeader
        }
    }

    private var standardHeader: some View {
        // One shared centerline even when Dynamic Type grows the title past 44 pt.
        VStack(alignment: .leading, spacing: DS.Space.tight) {
            HStack(alignment: .center, spacing: DS.Space.inner) {
                AccountSwitcher(maxPanelHeight: viewportHeight - DS.Switcher.panelBottomClearance) { direction in
                    mailboxDirection = direction
                }
                .zIndex(1)
                .accessibilityAction(named: "Refresh") { startRefresh() }
                Spacer(minLength: 0)
                AvatarMenu(
                    cleanupCount: store.cleanup.remaining,
                    onCleanup: { router.push(.cleanup) },
                    onSettings: { router.push(.settings) }
                )
                .fixedSize()
                .opacity(router.showSwitcher ? 0 : 1)
                .animation(DS.Motion.quick, value: router.showSwitcher)
            }
            // The switcher grows over the date and the content below.
            .zIndex(1)
            subline
                .redacted(reason: showingFirstLoad ? .placeholder : [])
                .accessibilityHidden(showingFirstLoad)
                .opacity(router.showSwitcher ? 0 : 1)
                .animation(DS.Motion.quick, value: router.showSwitcher)
        }
    }

    /// "24 unread · Mon, Dec 7" in an inbox. In any other folder the title is the folder, so the line
    /// names the mailbox and the folder's own number: "Gmail · 3 drafts", "All mail · 5 unread".
    private var subline: some View {
        let folder = store.mailbox.folder
        let count = folderCount
        let prefix = store.mailbox.isInbox ? "" : "\(store.name(of: store.mailbox.scope)) · "
        let date = Date.now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let noun: String? = switch folder.countStyle {
        case .unread: " unread"
        case .total: folder == .role(.drafts) ? (count == 1 ? " draft" : " drafts") : " waiting"
        case .none: nil
        }
        // Only the number rolls; the words stay put.
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(prefix)
                .contentTransition(.identity)
            if let noun {
                Text(count.formatted())
                    .contentTransition(.numericText(value: Double(count)))
                Text(store.mailbox.isInbox ? "\(noun) · \(date)" : noun)
                    .contentTransition(.identity)
            } else {
                Text(date)
                    .contentTransition(.identity)
            }
        }
        .textStyle(.pageSubline)
        .foregroundStyle(DS.Color.muted)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(noun.map { "\(prefix)\(count)\($0)" } ?? "\(prefix)\(date)")
    }

    /// The subline's number: unread in the view, or the folder's total (Drafts, Snoozed).
    private var folderCount: Int {
        guard store.mailbox.folder.countStyle == .total else { return store.visibleUnreadCount }
        if store.mailbox.folder == .role(.snoozed) { return store.visibleCount }
        let info = store.folderList(for: store.mailbox.scope).first { $0.ref == store.mailbox.folder }
        return info?.total ?? store.visibleCount
    }

    /// C4.4: "4 selected", Select all in view, Done.
    /// The Inbox itself never reads `selectedIDs`: the count and Select all are their own views, so a
    /// tap redraws them and the rows it changed, not the whole list.
    private func selectionHeader(ids: [String]) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.tight) {
            HStack(alignment: .center, spacing: DS.Space.inner) {
                SelectionCount { PageTitleText(title: LocalizedStringKey($0)).contentTransition(.numericText()) }
                Spacer(minLength: 0)
                doneButton.fixedSize()
            }
            SelectAllButton(ids: ids)
        }
        // The title area isn't "empty space": taps here must not end selection.
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private var doneButton: some View {
        Button(action: endSelection) {
            Text("Done")
                .textStyle(DS.TextStyle.body.weight(.extraBold))
                .foregroundStyle(DS.Color.onPrimary)
                .padding(.horizontal, DS.Space.rowPadH)
                .frame(minHeight: DS.Size.buttonS)
                .background(DS.Color.primary, in: Capsule())
        }
        .buttonStyle(PressableStyle())
    }

    private func endSelection() {
        withAnimation(DS.Motion.quick) { router.endSelection() }
    }

    // MARK: - Compact header (C4.5)

    /// Pins under the status bar once the large title scrolls away: a small centered title (tap to
    /// switch mailbox) over the summary line. The title condenses in from the large title's corner
    /// while the bar's background fades in on its own, so only the words travel.
    @ViewBuilder
    private var compactHeader: some View {
        // The bar sizes the header; its background is laid out in the bar's frame (a flexible `bg`
        // laid out on its own would fill the whole overlay and blank the screen).
        ZStack(alignment: .top) {
            if showsCompactHeader {
                compactBar
                    .transition(reduceMotion ? .opacity : .modifier(
                        active: CompactTitleEntrance(progress: 0),
                        identity: CompactTitleEntrance(progress: 1)
                    ))
            }
        }
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            if showsCompactHeader {
                compactBackground
                    .transition(.opacity)
            }
        }
    }

    private var compactBar: some View {
        ZStack {
            if router.isSelecting {
                SelectionCount { Text($0).textStyle(.cardTitle).lineLimit(1).contentTransition(.numericText()) }
                    .padding(.horizontal, DS.Size.barItem + DS.Space.screenH)
                    .frame(minHeight: DS.Size.minHit)
                    .accessibilityAddTraits(.isHeader)
                HStack {
                    Spacer(minLength: 0)
                    doneButton
                }
            } else {
                // Date on the leading side, the last sync on the trailing side (gone after 5 s); the
                // title stays centered between them.
                HStack(alignment: .center, spacing: DS.Space.s8) {
                    CompactSideText(top: Date.now.formatted(.dateTime.weekday(.abbreviated)),
                                    bottom: Date.now.formatted(.dateTime.month(.abbreviated).day()),
                                    alignment: .leading)
                    Spacer(minLength: 0)
                    if let synced = store.sync?.lastSyncedAt {
                        UpdatedStamp(date: synced)
                    }
                }
                Button {
                    router.switcherOpenRequest += 1
                } label: {
                    VStack(spacing: 0) {
                        HStack(spacing: DS.Space.tight) {
                            Text(store.viewTitle)
                                .textStyle(.cardTitle)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: DS.Icon.inlineChevron, weight: .heavy))
                        }
                        .foregroundStyle(DS.Color.ink)
                        Text(summaryStrip)
                            .textStyle(.label)
                            .foregroundStyle(DS.Color.muted)
                            .lineLimit(1)
                            .contentTransition(.numericText())
                    }
                    .padding(.horizontal, DS.Space.inner)
                    .frame(minHeight: DS.Size.minHit)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.98))
                .accessibilityLabel("Switch mailbox, showing \(store.viewTitle), \(summaryStrip)")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DS.Space.screenH)
        .padding(.bottom, DS.Space.s4)
    }

    /// `bg` up through the status bar, ending in rounded bottom corners with a feathered edge, so the
    /// list slides under a soft shape instead of a hard line.
    private var compactBackground: some View {
        ZStack(alignment: .top) {
            UnevenRoundedRectangle(
                bottomLeadingRadius: DS.CompactHeader.bottomRadius,
                bottomTrailingRadius: DS.CompactHeader.bottomRadius,
                style: .continuous
            )
            .fill(DS.Color.bg)
            .padding(.bottom, -DS.CompactHeader.backgroundBleed)
            .blur(radius: DS.CompactHeader.feather)
            // Solid above the corners, so the feather only softens the bottom edge and corners.
            DS.Color.bg
                .padding(.bottom, DS.CompactHeader.bottomRadius)
        }
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
    }

    /// The bottom bar shrinks while scrolling down the list and comes back on any scroll up or near
    /// the top. Only the direction flips are written, so the Inbox never re-renders per frame.
    private func updateBarMinimized(offset: CGFloat) {
        let delta = offset - titleCollapse.lastOffset
        guard abs(delta) >= DS.Bar.scrollSlop || offset <= DS.Size.compactHeaderOffset else { return }
        titleCollapse.lastOffset = offset
        let minimized = offset > DS.Size.compactHeaderOffset && delta > 0
        if minimized != router.barMinimized {
            withAnimation(motion(DS.Motion.standard)) { router.barMinimized = minimized }
        }
    }

    /// "4 need you · 23 unread" (C3.4 strip).
    private var summaryStrip: String {
        let needs = store.needsYouMails.count
        let unread = store.visibleUnreadCount
        return needs > 0 ? "\(needs) need you · \(unread) unread" : "\(unread) unread"
    }

    // MARK: - Pull to refresh (C4.5)

    private func startRefresh() {
        guard refresh == .idle else { return }
        // Don't add padding under a finger that's still pulling, or trigger twice on one drag.
        reserveRefreshSpace = !pull.canTrigger
        pull.canTrigger = false
        beforeRefresh = Set(store.mails.map(\.id))
        refreshingMailbox = store.mailbox.key
        refresh = .refreshing
        refreshTick += 1
        Task {
            var outcome: SyncEngine.Outcome
            if let sync = store.sync {
                outcome = await sync.refresh()
                // A folder read from the server reloads too, with its counts.
                let mailbox = store.mailbox
                if !mailbox.isLocal && outcome != .offline && outcome != .unreachable {
                    await store.reloadFeed()
                    if store.mailbox == mailbox {
                        if case .failed = store.feedPhase { outcome = .failed }
                        await store.loadFolders(for: mailbox.scope)
                    }
                }
            } else {
                // Preview data: nothing to fetch.
                try? await Task.sleep(for: .seconds(1.2))
                outcome = .updated
            }
            refresh = switch outcome {
            case .updated: .done
            case .offline: .offline
            case .unreachable: .unreachable
            case .failed: .failed
            }
            if outcome == .failed { toasts.signalError() }
            AccessibilityNotification.Announcement(refresh.message).post()
            try? await Task.sleep(for: .seconds(2))
            refreshingMailbox = nil
            beforeRefresh.removeAll()
            reserveRefreshSpace = false
            refresh = .idle
        }
    }

    // MARK: - Active filters

    private var activeFilterRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: DS.Space.chipGap) {
                ForEach(store.filter.activeChips(accounts: store.connectedAccounts)) { chip in
                    RemovableChip(title: chip.title) {
                        withAnimation(DS.Motion.quick) { chip.remove(&store.filter) }
                    }
                }
            }
            .padding(.horizontal, DS.Space.screenH)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -DS.Space.screenH)
    }

    // MARK: - List

    /// Pinned (newest first, until unpinned), then Priority (up to 4), then everything else.
    /// A flat list in the chosen sort when filtered or outside the inbox.
    private struct InboxList {
        var pinned: [Mail] = []
        var priority: [Mail] = []
        var rest: [Mail] = []
        let ids: [String]

        init(store: MailStore) {
            let mails = store.visibleMails
            if !store.filter.isActive && store.mailbox.isInbox {
                for mail in mails {
                    if mail.isPinned { pinned.append(mail) }
                    else if mail.priority.isPriority && priority.count < 4 { priority.append(mail) }
                    else { rest.append(mail) }
                }
            } else {
                rest = mails
            }
            ids = pinned.map(\.id) + priority.map(\.id) + rest.map(\.id)
        }
    }

    @ViewBuilder
    private func messageList(_ list: InboxList) -> some View {
        let (pinned, priority, rest) = (list.pinned, list.priority, list.rest)
        let ordered = list.ids
        if !store.mailbox.isLocal {
            folderList(rest, context: ordered)
        } else if showingFirstLoad {
            loadingRows("mail")
        } else if ordered.isEmpty {
            emptyState
        } else if store.filter.isActive || !store.mailbox.isInbox {
            SectionHeader(title: rest.count == 1 ? "1 email" : "\(rest.count) emails")
            rows(rest, context: ordered, byDate: true)
        } else {
            if !pinned.isEmpty {
                SectionHeader(title: "Pinned")
                rows(pinned, context: ordered)
            }
            if !priority.isEmpty {
                SectionHeader(title: "Priority", actionTitle: "See all") {
                    withAnimation(DS.Motion.quick) { store.filter.sort = .priority }
                }
                rows(priority, context: ordered)
            }
            if !rest.isEmpty {
                SectionHeader(title: priority.isEmpty && pinned.isEmpty ? "Latest" : "Everything else")
                rows(rest, context: ordered, byDate: true)
            }
        }
    }

    private func loadingRows(_ name: String) -> some View {
        VStack(spacing: DS.Space.rowGap) {
            ForEach(0..<(showingFirstLoad ? 6 : 4), id: \.self) { _ in SkeletonMailRow() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading \(name)")
    }

    /// A folder read from the server: its rows, then a footer that loads the next page as it scrolls
    /// into view. First load shows skeleton rows; failures keep what's shown and offer Try again.
    @ViewBuilder
    private func folderList(_ mails: [Mail], context: [String]) -> some View {
        let folder = store.mailbox.folder
        let name = store.folderName(folder, in: store.mailbox.scope)
        if mails.isEmpty {
            switch store.feedPhase {
            case .idle, .loading:
                loadingRows(name)
            case let .failed(message):
                EmptyStateCard(icon: .sf("exclamationmark"), title: "Couldn't load \(name)", message: message, actionTitle: "Try again") {
                    Task { await store.reloadFeed() }
                }
            case .loaded:
                if store.filter.isActive {
                    emptyState
                } else {
                    EmptyStateCard(
                        icon: folder.icon,
                        title: folder.role?.emptyTitle ?? "Nothing in \(name)",
                        message: folder.role?.emptyMessage ?? "Mail you file under \(name) shows up here."
                    )
                }
            }
        } else {
            SectionHeader(title: mails.count == 1 ? "1 email" : "\(mails.count)\(store.feedCursor == nil ? "" : "+") emails")
            rows(mails, context: context, byDate: true) { mail in
                // Ask for the next page about a screen ahead of the end, not at it.
                if mails.count > Self.pageLookahead, mail.id == mails[mails.count - Self.pageLookahead].id {
                    Task { await store.loadMoreFeed() }
                }
            }
            feedFooter
        }
    }

    @ViewBuilder
    private var feedFooter: some View {
        switch store.feedPhase {
        case .loading:
            // The next rows' shapes, not a spinner (C12).
            VStack(spacing: DS.Space.rowGap) {
                SkeletonMailRow()
                SkeletonMailRow()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading more")
        case let .failed(message):
            Button {
                Task { await store.loadMoreFeed() }
            } label: {
                HStack(spacing: DS.Space.rowGap) {
                    Text(message).foregroundStyle(DS.Color.muted)
                    Text("Try again").foregroundStyle(DS.Color.link)
                }
                .textStyle(DS.TextStyle.label.weight(.bold))
                .frame(maxWidth: .infinity, minHeight: DS.Size.buttonL)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        case .idle, .loaded:
            if store.feedCursor != nil {
                // Scrolling this into view asks for the next page.
                Color.clear
                    .frame(height: 1)
                    .onAppear { Task { await store.loadMoreFeed() } }
            }
        }
    }

    /// Rows from the end at which a folder asks for its next page.
    private static let pageLookahead = 8

    /// Whether the main list breaks into date groups: only when it's in date order.
    private var groupsByDate: Bool {
        store.filter.sort == .newest || store.filter.sort == .oldest
    }

    private func rows(_ mails: [Mail], context: [String], byDate: Bool = false, onRowAppear: @escaping (Mail) -> Void = { _ in }) -> some View {
        let groups = byDate && groupsByDate ? MailDateGroup.group(mails) : [MailDateGroup(title: "", mails: mails)]
        return LazyVStack(spacing: DS.Space.rowGap) {
            ForEach(groups) { group in
                if !group.title.isEmpty {
                    DateGroupLabel(title: group.title, isFirst: group.id == groups.first?.id)
                        .transition(.opacity)
                }
                ForEach(group.mails) { mail in
                    MailListRow(mail: mail, context: context, allowsSelection: true)
                        .onAppear { onRowAppear(mail) }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.contentSpace)) } action: { frame in
                            rowFrames.frames[mail.id] = frame
                        }
                        .onDisappear { rowFrames.frames[mail.id] = nil }
                        .transition(rowTransition(mail))
                }
            }
        }
    }

    private func rowTransition(_ mail: Mail) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let arrived = refreshingMailbox == store.mailbox.key && !beforeRefresh.contains(mail.id)
        let entrance: AnyTransition = arrived ? .offset(y: -DS.Space.s24) : .scale(scale: 0.98)
        return .asymmetric(insertion: .opacity.combined(with: entrance), removal: .opacity)
    }

    // MARK: - Range select

    private func rowID(at point: CGPoint) -> String? {
        let slack = DS.Space.rowGap / 2
        return rowFrames.frames.first { ($0.value.minY - slack)...($0.value.maxY + slack) ~= point.y }?.key
    }

    private func rangeBegan(_ point: CGPoint, ids: [String]) {
        guard let id = rowID(at: point) else { return }
        rangeAnchor = id
        rangeBaseline = router.selectedIDs
        rangeSelects = !rangeBaseline.contains(id)
        applyRange(to: id, ids: ids)
    }

    private func rangeChanged(_ point: CGPoint, ids: [String]) {
        guard rangeAnchor != nil, let id = rowID(at: point) else { return }
        applyRange(to: id, ids: ids)
    }

    /// Every row between the anchor and the finger takes the anchor's new state;
    /// rows the finger has backed off return to how they were.
    private func applyRange(to id: String, ids: [String]) {
        guard let anchor = rangeAnchor,
              let start = ids.firstIndex(of: anchor),
              let end = ids.firstIndex(of: id)
        else { return }
        var selection = rangeBaseline
        for rowID in ids[min(start, end)...max(start, end)] {
            if rangeSelects { selection.insert(rowID) } else { selection.remove(rowID) }
        }
        if selection != router.selectedIDs {
            router.selectedIDs = selection
            rangeTick += 1
        }
    }

    // MARK: - Empty states

    @ViewBuilder
    private var emptyState: some View {
        if store.filter.isActive {
            EmptyStateCard(
                icon: .pm(.filter),
                title: "No emails match",
                message: "Try removing a filter.",
                actionTitle: "Clear filters"
            ) {
                let previous = store.filter
                withAnimation(DS.Motion.quick) { store.filter.reset() }
                toasts.show("Filters cleared") { store.filter = previous }
            }
        } else if let role = store.mailbox.folder.role, role != .inbox {
            EmptyStateCard(icon: role.icon, title: role.emptyTitle, message: role.emptyMessage)
        } else if store.mailbox.scope != .all {
            let name = store.name(of: store.mailbox.scope)
            EmptyStateCard(
                icon: .pm(.inbox),
                title: "No \(name) mail",
                message: "Everything from \(name) is handled.",
                actionTitle: "Show all mail"
            ) {
                withAnimation(DS.Motion.quick) { store.selectAccount(.all) }
            }
        } else {
            EmptyStateCard(icon: .sf("checkmark"), title: "Inbox zero", message: "Nothing left. Enjoy the quiet.")
        }
    }
}

// MARK: - Title collapse (C4.5)

/// How far the large title has scrolled away, 0…1. Written from the scroll observer; only
/// `CollapsingTitle` reads it, so scrolling re-renders that one modifier, never the Inbox.
@Observable
final class TitleCollapse {
    var progress: CGFloat = 0
    /// Last offset the bar's scroll direction was measured from.
    @ObservationIgnored var lastOffset: CGFloat = 0
}

/// The large title tracks the finger as it scrolls off: it fades and shrinks toward its leading edge.
/// Reduce Motion keeps the fade only.
private struct CollapsingTitle: ViewModifier {
    let metrics: TitleCollapse
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let progress = metrics.progress
        let scale = reduceMotion ? 1 : 1 - (1 - DS.CompactHeader.largeTitleScale) * progress
        content
            .scaleEffect(scale, anchor: .leading)
            .opacity(1 - progress)
    }
}

/// The compact title arriving from where the large one left: larger, toward the leading corner and
/// slightly lower, blurred and clear, settling into place on the `standard` spring.
private struct CompactTitleEntrance: ViewModifier, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let away = 1 - progress
        let offset = DS.CompactHeader.enterOffset
        content
            .scaleEffect(1 + (DS.CompactHeader.enterScale - 1) * away)
            .offset(x: offset.width * away, y: offset.height * away)
            .blur(radius: DS.CompactHeader.enterBlur * max(away, 0))
            .opacity(min(max(progress, 0), 1))
    }
}

/// Two short lines on a side of the compact bar, matching the title + summary rhythm in the middle.
private struct CompactSideText: View {
    let top: String
    let bottom: String
    let alignment: HorizontalAlignment

    var body: some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(top)
            Text(bottom)
        }
        .textStyle(.label)
        .foregroundStyle(DS.Color.muted)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// "Updated · 2:41 PM" on the bar's trailing side. Shows each time the compact bar appears, then
/// fades after `stampHold`. Polling syncs don't bring it back, so it never flickers while reading.
private struct UpdatedStamp: View {
    let date: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = true

    var body: some View {
        CompactSideText(top: "Updated",
                        bottom: date.formatted(date: .omitted, time: .shortened),
                        alignment: .trailing)
            .opacity(isVisible ? 1 : 0)
            .blur(radius: isVisible || reduceMotion ? 0 : DS.Focus.blur)
            .accessibilityHidden(!isVisible)
            .task {
                try? await Task.sleep(for: DS.CompactHeader.stampHold)
                withAnimation(DS.Motion.resolve(DS.Motion.standard, reduceMotion: reduceMotion)) {
                    isVisible = false
                }
            }
    }
}

// MARK: - Refresh indicator

enum RefreshPhase: Equatable {
    case idle, refreshing, done, offline, unreachable, failed

    var message: String {
        switch self {
        case .idle: "Pull to refresh"
        case .refreshing: "Checking all accounts"
        case .done: "Updated just now"
        case .offline: "You're offline"
        case .unreachable: "Can't reach the server"
        case .failed: "Couldn't update"
        }
    }
}

/// Plain (unobserved) storage for row frames.
final class RowFrames {
    var frames: [String: CGRect] = [:]
}

/// How far the list is pulled past the top. Written on every scroll frame; read only by the indicator.
@Observable
final class PullMetrics {
    var distance: CGFloat = 0
    @ObservationIgnored var canTrigger = false
}

/// Only this overlay tracks the drag. Once released it settles into the space above the title.
struct RefreshIndicator: View {
    let phase: RefreshPhase
    let metrics: PullMetrics
    let reserved: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pull = metrics.distance
        let progress = min(pull / DS.Size.refreshTrigger, 1)
        let idle = phase == .idle
        let space = reserved ? DS.Letter.refreshSpace : 0
        if !idle || pull > DS.Space.tight {
            HStack(spacing: DS.Space.rowGap) {
                symbol(progress: progress)
                    .frame(width: DS.Letter.size, height: DS.Letter.size)
                    .successPulse(phase == .done)
                if !idle {
                    Text(phase.message)
                        .textStyle(DS.TextStyle.label.weight(.bold))
                        .lineLimit(1)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .contentTransition(.opacity)
                        .padding(.trailing, DS.Space.s8)
                        .transition(.opacity)
                }
            }
            .foregroundStyle(DS.Color.ink)
            .padding(.horizontal, DS.Space.s8)
            .frame(height: DS.Letter.capsuleHeight)
            .background(DS.Color.card, in: Capsule())
            .overlay { Capsule().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
            .padding(.horizontal, DS.Space.screenH)
            .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.quick, value: phase)
            .opacity(idle ? progress : 1)
            .scaleEffect(idle && !reduceMotion ? progress : 1)
            .offset(y: (space + DS.Space.topInset - DS.Letter.capsuleHeight - pull) / 2)
            .animation(DS.Motion.resolve(DS.Motion.standard, reduceMotion: reduceMotion), value: reserved)
            .transition(reduceMotion ? .opacity : .asymmetric(
                insertion: .opacity,
                removal: .offset(y: -DS.Letter.refreshSpace).combined(with: .opacity)
            ))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func symbol(progress: CGFloat) -> some View {
        switch phase {
        case .idle:
            PaperLetter(lift: reduceMotion ? 1 : progress, delivered: false)
        case .refreshing where !reduceMotion:
            PhaseAnimator([false, true]) { raised in
                PaperLetter(lift: raised ? 1 : DS.Letter.peek, delivered: false)
                    .rotationEffect(.degrees(raised ? DS.Letter.tilt : -DS.Letter.tilt))
            } animation: { _ in DS.Letter.bounce }
        case .refreshing, .done:
            PaperLetter(lift: 1, delivered: phase == .done)
        case .offline, .unreachable, .failed:
            GlyphView(phase == .failed ? .sf("exclamationmark") : .pm(.offline),
                      size: DS.Icon.button, pmSize: DS.Icon.bar, weight: .bold)
                .foregroundStyle(DS.Color.muted)
        }
    }
}

// MARK: - Avatar column pan

/// Range select (C4.4): a vertical pan that only starts in the avatar column while selecting.
/// The scroll view waits for it to fail, so a drag anywhere else still scrolls.
struct AvatarColumnPanGesture: UIGestureRecognizerRepresentable {
    var isEnabled: Bool
    var maxStartX: CGFloat
    var coordinateSpace: NamedCoordinateSpace
    var onBegan: (CGPoint) -> Void
    var onChanged: (CGPoint) -> Void
    var onEnded: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(maxStartX: maxStartX)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
        context.coordinator.maxStartX = maxStartX
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let point = context.converter.location(in: coordinateSpace)
        switch recognizer.state {
        case .began: onBegan(point)
        case .changed: onChanged(point)
        case .ended, .cancelled, .failed: onEnded()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var maxStartX: CGFloat

        init(maxStartX: CGFloat) {
            self.maxStartX = maxStartX
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            let start = pan.location(in: nil).x - pan.translation(in: nil).x
            return start <= maxStartX && abs(velocity.y) > abs(velocity.x)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer.view is UIScrollView && otherGestureRecognizer is UIPanGestureRecognizer
        }
    }
}

// MARK: - Selection header pieces

/// "Select" / "4 selected", built by `content`. It reads the selection in its own body.
private struct SelectionCount<Content: View>: View {
    @Environment(Router.self) private var router
    @ViewBuilder let content: (String) -> Content

    var body: some View {
        let count = router.selectedIDs.count
        content(count == 0 ? "Select" : "\(count) selected")
    }
}

/// C4.4: "Select all in view" / "Deselect all" for the rows the Inbox shows.
private struct SelectAllButton: View {
    @Environment(Router.self) private var router
    let ids: [String]

    var body: some View {
        let allSelected = !ids.isEmpty && Set(ids).isSubset(of: router.selectedIDs)
        Button {
            withAnimation(DS.Motion.quick) {
                router.selectedIDs = allSelected ? [] : Set(ids)
            }
        } label: {
            Text(allSelected ? "Deselect all" : "Select all in view")
                .textStyle(DS.TextStyle.pageSubline)
                .foregroundStyle(DS.Color.link)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
