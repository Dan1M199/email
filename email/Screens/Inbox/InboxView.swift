import SwiftUI

struct InboxView: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Prefs.showShelf) private var showShelf = true

    // Scroll + pull to refresh (C4.5)
    /// Pull distance lives in its own observable so only the indicator redraws while pulling;
    /// ordinary scrolling never re-renders the Inbox (keeps scrolling at 120 Hz).
    @State private var pull = PullMetrics()
    @State private var showsCompactHeader = false
    @State private var isInteracting = false
    @State private var refresh = RefreshPhase.idle
    @State private var refreshTick = 0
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
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.stack) {
                    header
                        .id(ScrollAnchor.top)
                        .zIndex(1)
                    belowHeader
                }
                .padding(.horizontal, DS.Space.screenH)
                .padding(.top, DS.Space.topInset + (refresh == .idle ? 0 : RefreshIndicator.reservedHeight))
                .padding(.bottom, DS.Size.barItem + 48)
                .background {
                    // C4.4: tapping empty space leaves multi-select.
                    if router.isSelecting {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { endSelection() }
                    }
                }
                .coordinateSpace(.named(Self.contentSpace))
                .gesture(
                    AvatarColumnPanGesture(
                        isEnabled: router.isSelecting,
                        maxStartX: DS.Space.screenH + DS.Space.rowPadH + DS.Size.avatarRow + DS.Space.rowGap,
                        coordinateSpace: .named(Self.contentSpace),
                        onBegan: rangeBegan,
                        onChanged: rangeChanged,
                        onEnded: { rangeAnchor = nil }
                    )
                )
                .animation(motion(DS.Motion.standard), value: refresh)
                .animation(DS.Motion.quick, value: router.isSelecting)
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(router.showSwitcher)
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in
                viewportHeight = height
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                let newPull = max(-offset, 0)
                if newPull != pull.distance { pull.distance = newPull }
                let compact = offset > DS.Size.compactHeaderOffset
                if compact != showsCompactHeader { showsCompactHeader = compact }
                if -offset >= DS.Size.refreshTrigger && isInteracting && refresh == .idle {
                    startRefresh()
                }
            }
            .onScrollPhaseChange { _, phase in
                isInteracting = phase == .interacting
                // Scrolling closes any open swipe row.
                if phase == .interacting, router.openSwipeID != nil {
                    router.openSwipeID = nil
                }
            }
            .overlay(alignment: .top) {
                RefreshIndicator(phase: refresh, metrics: pull)
            }
            .overlay(alignment: .top) {
                compactHeader(proxy: proxy)
                    .animation(motion(DS.Motion.quick), value: showsCompactHeader)
            }
            .onChange(of: router.switcherOpenRequest) {
                // Long-press on the Inbox tab or a tap on the compact title: back to the top, then open.
                withAnimation(motion(DS.Motion.standard)) {
                    proxy.scrollTo(ScrollAnchor.top, anchor: .top)
                } completion: {
                    router.openSwitcher(current: store.currentMailbox, reduceMotion: reduceMotion)
                }
            }
            .onChange(of: router.scrollToTopRequest) {
                guard router.tab == .inbox else { return }
                withAnimation(motion(DS.Motion.standard)) { proxy.scrollTo(ScrollAnchor.top, anchor: .top) }
            }
        }
        .background(DS.Color.bg)
        .sensoryFeedback(.impact(weight: .light), trigger: refreshTick)
        .sensoryFeedback(.selection, trigger: rangeTick)
        .onChange(of: displayedIDs) { _, ids in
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
    /// scrim, scaled to 0.98 from the top; tapping the scrim closes the dropdown.
    private var belowHeader: some View {
        VStack(alignment: .leading, spacing: DS.Space.stack) {
            Group {
                SearchFieldButton { router.openAsk(focus: true) }
                if store.filter.isActive {
                    activeFilterRow
                }
                if showShelf {
                    WidgetShelf()
                }
            }
            .opacity(router.isSelecting ? 0.4 : 1)
            .allowsHitTesting(!router.isSelecting)
            .accessibilityHidden(router.isSelecting)
            mailboxContent
        }
        .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim) {
            $0.scaleEffect(router.showSwitcher && !reduceMotion ? DS.Switcher.contentScale : 1, anchor: .top)
        }
        .overlay(alignment: .top) { switcherScrim }
        .accessibilityHidden(router.showSwitcher)
    }

    /// The message list, keyed by mailbox: a new mailbox slides in 24 pt from the side it sits on in the
    /// switcher order while the old one fades (C2.2). A ZStack so the two overlap instead of stacking.
    private var mailboxContent: some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                messageList
            }
            .id(store.viewTitle)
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

    /// Dims the content (edge to edge, down past the fold) while the dropdown is open.
    private var switcherScrim: some View {
        DS.Color.scrim
            .padding(.horizontal, -DS.Space.screenH)
            .padding(.top, -DS.Space.stack)
            .padding(.bottom, -viewportHeight)
            .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim) {
                $0.opacity(router.showSwitcher ? 1 : 0)
            }
            .allowsHitTesting(router.showSwitcher)
            .onTapGesture {
                router.closeSwitcher(flying: store.currentMailbox, reduceMotion: reduceMotion)
            }
            .accessibilityHidden(true)
    }

    private func motion(_ animation: Animation) -> Animation {
        DS.Motion.resolve(animation, reduceMotion: reduceMotion)
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        if router.isSelecting {
            selectionHeader
        } else {
            standardHeader
        }
    }

    private var standardHeader: some View {
        HStack(alignment: .bottom, spacing: DS.Space.inner) {
            VStack(alignment: .leading, spacing: 4) {
                // Only the number rolls; the words stay put.
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(store.visibleUnreadCount.formatted())
                        .contentTransition(.numericText(value: Double(store.visibleUnreadCount)))
                    Text(" unread · \(Date.now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))")
                        .contentTransition(.identity)
                }
                .textStyle(.label)
                .foregroundStyle(DS.Color.muted)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(store.visibleUnreadCount) unread, \(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))")
                AccountSwitcher { direction in mailboxDirection = direction }
            }
            // The open panel hangs off the title and must draw over the avatar and the content below.
            .zIndex(1)
            .accessibilityAction(named: "Refresh") { startRefresh() }
            Spacer(minLength: 0)
            Button {
                router.showAvatarMenu.toggle()
            } label: {
                Avatar(initials: "DM", fill: DS.Color.primary, textColor: DS.Color.onPrimary)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Account menu")
            // Tucked away while the account panel covers it, so no sliver peeks past its corner.
            .animation(DS.Motion.quick) { $0.opacity(router.showSwitcher ? 0 : 1) }
        }
    }

    /// C4.4: "4 selected", Select all in view, Done.
    private var selectionHeader: some View {
        let ids = displayedIDs
        let allSelected = !ids.isEmpty && Set(ids).isSubset(of: router.selectedIDs)
        return HStack(alignment: .bottom, spacing: DS.Space.inner) {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation(DS.Motion.quick) {
                        router.selectedIDs = allSelected ? [] : Set(ids)
                    }
                } label: {
                    Text(allSelected ? "Deselect all" : "Select all in view")
                        .textStyle(DS.TextStyle.label.weight(.extraBold))
                        .foregroundStyle(DS.Color.link)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text(selectionTitle)
                    .textStyle(.displayL)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                    .frame(minHeight: DS.Size.minHit, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            doneButton
        }
        // The title area isn't "empty space": taps here must not end selection.
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private var selectionTitle: String {
        router.selectedIDs.isEmpty ? "Select" : "\(router.selectedIDs.count) selected"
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

    /// Pins under the status bar once the large title scrolls away: inline title + summary strip.
    @ViewBuilder
    private func compactHeader(proxy: ScrollViewProxy) -> some View {
        if showsCompactHeader {
            HStack(spacing: DS.Space.rowGap) {
                if router.isSelecting {
                    Text(selectionTitle)
                        .textStyle(.titleS)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                    Spacer(minLength: DS.Space.rowGap)
                    doneButton
                } else {
                    Button {
                        router.switcherOpenRequest += 1
                    } label: {
                        HStack(spacing: 6) {
                            Text(store.viewTitle)
                                .textStyle(.titleS)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: DS.Icon.label, weight: .heavy))
                        }
                        .foregroundStyle(DS.Color.ink)
                        .frame(minHeight: DS.Size.minHit)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.98))
                    .accessibilityLabel("Switch account, showing \(store.viewTitle)")
                    Spacer(minLength: DS.Space.rowGap)
                    Button {
                        withAnimation(motion(DS.Motion.standard)) { proxy.scrollTo(ScrollAnchor.top, anchor: .top) }
                    } label: {
                        Text(summaryStrip)
                            .textStyle(DS.TextStyle.label.weight(.extraBold))
                            .foregroundStyle(DS.Color.softInk)
                            .lineLimit(1)
                            .padding(.horizontal, DS.Space.inner)
                            .frame(minHeight: DS.Size.buttonXS)
                            .background(DS.Color.soft, in: Capsule())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityHint("Scrolls to the top")
                }
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.vertical, 4)
            .background(DS.Color.bg.ignoresSafeArea(edges: .top))
            .transition(.opacity)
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
        refresh = .refreshing
        refreshTick += 1
        Task {
            let outcome: SyncEngine.Outcome
            if let sync = store.sync {
                outcome = await sync.refresh()
            } else {
                // Preview data: nothing to fetch.
                try? await Task.sleep(for: .seconds(1.2))
                outcome = .updated
            }
            refresh = switch outcome {
            case .updated: .done
            case .offline: .offline
            case .failed: .failed
            }
            if outcome == .failed { toasts.signalError() }
            AccessibilityNotification.Announcement(refresh.message).post()
            try? await Task.sleep(for: .seconds(2))
            refresh = .idle
        }
    }

    // MARK: - Active filters

    private var activeFilterRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: DS.Space.chipGap) {
                ForEach(store.filter.activeChips) { chip in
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

    /// Priority (up to 4) then everything else; a flat list when filtered.
    private var sections: (priority: [Mail], rest: [Mail]) {
        let mails = store.visibleMails
        guard !store.filter.isActive else { return ([], mails) }
        let priority = Array(mails.filter { $0.priority.isPriority }.prefix(4))
        let priorityIDs = Set(priority.map(\.id))
        return (priority, mails.filter { !priorityIDs.contains($0.id) })
    }

    /// Row IDs in on-screen order (paging context, Select all, range select).
    private var displayedIDs: [String] {
        let sections = sections
        return (sections.priority + sections.rest).map(\.id)
    }

    @ViewBuilder
    private var messageList: some View {
        let (priority, rest) = sections
        let ordered = (priority + rest).map(\.id)
        if ordered.isEmpty {
            emptyState
        } else if store.filter.isActive {
            SectionHeader(title: rest.count == 1 ? "1 email" : "\(rest.count) emails")
            rows(rest, context: ordered)
        } else {
            if !priority.isEmpty {
                SectionHeader(title: "Priority", actionTitle: "See all") {
                    withAnimation(DS.Motion.quick) { store.filter.sort = .priority }
                }
                rows(priority, context: ordered)
            }
            if !rest.isEmpty {
                SectionHeader(title: priority.isEmpty ? "Latest" : "Everything else")
                    .padding(.top, priority.isEmpty ? 0 : DS.Space.rowGap)
                rows(rest, context: ordered)
            }
        }
    }

    private func rows(_ mails: [Mail], context: [String]) -> some View {
        LazyVStack(spacing: DS.Space.rowGap) {
            ForEach(mails) { mail in
                MailListRow(mail: mail, context: context, allowsSelection: true, zoomPrefix: "inbox")
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.contentSpace)) } action: { frame in
                        rowFrames.frames[mail.id] = frame
                    }
                    .onDisappear { rowFrames.frames[mail.id] = nil }
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.98)), removal: .opacity))
            }
        }
    }

    // MARK: - Range select

    private func rowID(at point: CGPoint) -> String? {
        let slack = DS.Space.rowGap / 2
        return rowFrames.frames.first { ($0.value.minY - slack)...($0.value.maxY + slack) ~= point.y }?.key
    }

    private func rangeBegan(_ point: CGPoint) {
        guard let id = rowID(at: point) else { return }
        rangeAnchor = id
        rangeBaseline = router.selectedIDs
        rangeSelects = !rangeBaseline.contains(id)
        applyRange(to: id)
    }

    private func rangeChanged(_ point: CGPoint) {
        guard rangeAnchor != nil, let id = rowID(at: point) else { return }
        applyRange(to: id)
    }

    /// Every row between the anchor and the finger takes the anchor's new state;
    /// rows the finger has backed off return to how they were.
    private func applyRange(to id: String) {
        let ids = displayedIDs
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
                systemImage: "line.3.horizontal.decrease",
                title: "No emails match",
                message: "Try removing a filter.",
                actionTitle: "Clear filters"
            ) {
                let previous = store.filter
                withAnimation(DS.Motion.quick) { store.filter.reset() }
                toasts.show("Filters cleared") { store.filter = previous }
            }
        } else if store.selectedAccount != .all {
            EmptyStateCard(
                systemImage: "tray",
                title: "No \(store.selectedAccount.name) mail",
                message: "Everything from \(store.selectedAccount.name) is handled.",
                actionTitle: "Show all mail"
            ) {
                withAnimation(DS.Motion.quick) { store.selectAccount(.all) }
            }
        } else {
            EmptyStateCard(systemImage: "checkmark", title: "Inbox zero", message: "Nothing left. Enjoy the quiet.")
        }
    }
}

// MARK: - Refresh indicator

enum RefreshPhase: Equatable {
    case idle, refreshing, done, offline, failed

    var message: String {
        switch self {
        case .idle, .refreshing, .done: "Updated just now"
        case .offline: "You're offline"
        case .failed: "Couldn't update"
        }
    }
}

/// Custom rounded pull-to-refresh indicator (C4.5): grows with the pull, spins while checking,
/// then shows "Updated just now" for 2 s.
/// Plain (unobserved) storage for row frames.
final class RowFrames {
    var frames: [String: CGRect] = [:]
}

/// How far the list is pulled past the top. Written on every scroll frame; read only by the indicator.
@Observable
final class PullMetrics {
    var distance: CGFloat = 0
}

struct RefreshIndicator: View {
    let phase: RefreshPhase
    let metrics: PullMetrics

    private var pull: CGFloat { metrics.distance }

    /// Space the list keeps open above the header while refreshing.
    static let reservedHeight: CGFloat = 52
    private static let height: CGFloat = 40

    private var progress: CGFloat { min(pull / DS.Size.refreshTrigger, 1) }

    var body: some View {
        Group {
            switch phase {
            case .idle:
                if pull > 4 {
                    Image(systemName: "arrow.down")
                        .font(.system(size: DS.Icon.label, weight: .bold))
                        .frame(width: Self.height, height: Self.height)
                        .background(DS.Color.card, in: Circle())
                        .overlay { Circle().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
                        .opacity(progress)
                        .scaleEffect(0.6 + 0.4 * progress)
                        .offset(y: max(pull / 2 - Self.height / 2, 0))
                }
            case .refreshing:
                capsule {
                    ProgressView()
                        .tint(DS.Color.ink)
                    Text("Checking all accounts")
                }
            case .done, .offline, .failed:
                capsule {
                    Image(systemName: phase == .done ? "checkmark" : phase == .offline ? "wifi.slash" : "exclamationmark")
                        .font(.system(size: DS.Icon.label, weight: .bold))
                        .foregroundStyle(phase == .done ? DS.Color.primary : DS.Color.muted)
                    Text(phase.message)
                }
            }
        }
        .foregroundStyle(DS.Color.ink)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func capsule<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: DS.Space.rowGap) {
            content()
        }
        .textStyle(DS.TextStyle.label.weight(.bold))
        .padding(.horizontal, DS.Space.rowPadH)
        .frame(height: Self.height)
        .background(DS.Color.card, in: Capsule())
        .overlay { Capsule().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
        .padding(.top, DS.Space.topInset)
        .offset(y: pull)
        .transition(.opacity)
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
