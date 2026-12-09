import SwiftUI

/// The email as it was sent, under floating chrome (B5 Message, C5): a header pill at the top that
/// expands into a details card, and an action bar at the bottom. At rest the email sits slightly inset
/// with barely rounded corners; scrolling grows it to the screen edges.
struct MessageView: View {
    let context: [String]
    private let prefill: String?

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var currentID: String
    /// Set when this screen pops itself, so the missing-message fallback doesn't dismiss twice.
    @State private var isLeaving = false
    @State private var isExpanded = false
    @State private var safariURL: IdentifiedURL?
    @State private var screenWidth: CGFloat = 0
    /// Written on every scroll frame; only the grow-to-edge modifier reads it.
    @State private var scroll = MessageScroll()
    @State private var position = ScrollPosition(edge: .top)
    @State private var didPrefill = false
    @State private var pageTick = 0
    @State private var endOfListTick = 0
    @Namespace private var namespace

    /// The folder the list it was opened from shows (Archive in Trash means Restore).
    let folder: FolderRef

    init(startID: String, context: [String], prefill: String?, folder: FolderRef = .inbox) {
        self.folder = folder
        self.context = context
        self.prefill = prefill
        _currentID = State(initialValue: startID)
    }

    private var actions: MailActions {
        MailActions(store: store, undo: toasts, router: router, reduceMotion: reduceMotion, folder: folder)
    }

    var body: some View {
        ZStack {
            DS.Color.bg.ignoresSafeArea()
            if let mail = store.mail(id: currentID) {
                content(mail)
            } else {
                // Removed (from More, the Summary card, or elsewhere): next message, or back (C13).
                Color.clear.onAppear(perform: advanceOrLeave)
            }
        }
        // Measured on the full-screen container, never on content sized from it.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
        .fullScreenCover(item: $safariURL) { link in
            SafariView(url: link.url).ignoresSafeArea()
        }
        .sensoryFeedback(.selection, trigger: pageTick)
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.5), trigger: endOfListTick)
    }

    private func content(_ mail: Mail) -> some View {
        ScrollView {
            EmailBodyView(mail: mail, width: screenWidth) { safariURL = IdentifiedURL(url: $0) }
                .modifier(GrowToEdge(scroll: scroll, width: screenWidth, isEnabled: !reduceMotion))
                .padding(.top, DS.Message.pillTop + DS.Message.pillHeight + DS.Message.chromeGap)
                .padding(.bottom, DS.Message.barHeight + DS.Message.scrollEndGap)
                .id(mail.id)
                .transition(.opacity)
        }
        .scrollPosition($position)
        .scrollIndicators(.hidden)
        .scrollDisabled(isExpanded)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, offset in
            scroll.offset = offset
        }
        .onScrollPhaseChange { old, new in
            // Pull down past 100 pt at the top and let go: back to the list.
            if new == .interacting { scroll.deepestPull = 0 }
            if old == .interacting, new != .interacting, scroll.deepestPull >= DS.Message.pullToDismiss {
                leave()
            }
        }
        .overlay(alignment: .bottom) { actionBar(mail) }
        .overlay(alignment: .top) { StatusBarShade(scroll: scroll) }
        .overlay { scrim }
        .overlay(alignment: .top) { pill(mail) }
        .animation(DS.Motion.quick, value: currentID)
        .onAppear { store.setUnread(mail.id, false) }
        .onChange(of: currentID) { _, id in
            store.setUnread(id, false)
            position.scrollTo(edge: .top)
        }
        .task {
            // Opened via Reply (long-press menu, Drop, Ask): open the compose sheet once the push settles.
            guard let prefill, !didPrefill else { return }
            didPrefill = true
            try? await Task.sleep(for: .milliseconds(450))
            actions.replyInCompose(to: mail, body: prefill)
        }
    }

    // MARK: - Header pill

    private func pill(_ mail: Mail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow(mail)
            if isExpanded {
                ViewThatFits(in: .vertical) {
                    details(mail)
                    ScrollView { details(mail) }
                        .scrollIndicators(.hidden)
                }
                .transition(.opacity)
            }
        }
        .padding(DS.Message.pillPadding)
        .background { pillBackground }
        // Only the pill itself pages; attach before the outer padding so the email never does.
        .gesture(
            HorizontalPanGesture(
                isEnabled: !isExpanded,
                onBegan: {},
                onChanged: { scroll.pillDrag = $0 },
                onEnded: { velocity, cancelled in
                    defer { scroll.pillDrag = 0 }
                    guard !cancelled else { return }
                    // Swipe left: next message; swipe right: previous (D1: header-only paging).
                    if scroll.pillDrag <= -DS.Switcher.cycleDrag || velocity < -500 {
                        page(by: 1)
                    } else if scroll.pillDrag >= DS.Switcher.cycleDrag || velocity > 500 {
                        page(by: -1)
                    }
                }
            )
        )
        .padding(.horizontal, DS.Message.chromeSide)
        .padding(.top, DS.Message.pillTop)
        .padding(.bottom, DS.Message.barHeight + DS.Message.chromeGap)
    }

    @ViewBuilder
    private var pillBackground: some View {
        if isExpanded {
            RoundedRectangle(cornerRadius: DS.Radius.r30, style: .continuous)
                .fill(DS.Color.card)
                .overlay {
                    RoundedRectangle(cornerRadius: DS.Radius.r30, style: .continuous)
                        .strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline)
                }
                .matchedGeometryEffect(id: "pill", in: namespace)
        } else {
            Capsule()
                .fill(DS.Color.card)
                .overlay { Capsule().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
                .matchedGeometryEffect(id: "pill", in: namespace)
        }
    }

    private func headerRow(_ mail: Mail) -> some View {
        HStack(spacing: DS.Message.pillSpacing) {
            Button(action: leave) {
                Image(systemName: "chevron.left")
                    .font(.system(size: DS.Icon.bar, weight: .semibold))
                    .foregroundStyle(DS.Color.ink)
                    .frame(width: DS.Size.iconButton, height: DS.Size.iconButton)
                    .background(DS.Color.bg, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Back")

            // Anywhere else on the pill expands it.
            Button(action: toggleDetails) {
                HStack(spacing: DS.Message.pillSpacing) {
                    Avatar(
                        initials: mail.initials, email: mail.fromEmail,
                        diameter: DS.Message.pillAvatar, initialsSize: DS.Message.pillInitials
                    )
                    VStack(alignment: .leading, spacing: 0) {
                        Text(mail.fromName)
                            .textStyle(DS.TextStyle.body.weight(.extraBold))
                            .foregroundStyle(DS.Color.ink)
                        Text(mail.subject)
                            .textStyle(DS.TextStyle.caption.weight(.medium))
                            .foregroundStyle(DS.Color.muted)
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.down")
                        .font(.system(size: DS.Icon.button, weight: .bold))
                        .foregroundStyle(DS.Color.ink)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .frame(width: DS.Size.iconButton, height: DS.Size.iconButton)
                        .background(DS.Color.bg, in: Circle())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .accessibilityLabel("\(mail.fromName), \(mail.subject)")
            .accessibilityHint(isExpanded ? "Double-tap to hide details." : "Double-tap for details.")
            .accessibilityAddTraits(isExpanded ? .isSelected : [])
            .accessibilityAction(named: "Next message") { page(by: 1) }
            .accessibilityAction(named: "Previous message") { page(by: -1) }
        }
        .frame(height: DS.Message.pillHeight - 2 * DS.Message.pillPadding)
    }

    private func details(_ mail: Mail) -> some View {
        VStack(alignment: .leading, spacing: DS.Message.detailSpacing) {
            Text(mail.subject)
                .textStyle(.messageSubject)
                .foregroundStyle(DS.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            detailRow("From", mail.fromEmail)
            detailRow("To", mail.toLine)
            if let cc = mail.cc {
                detailRow("Cc", cc)
            }
            detailRow("Date", mail.detailDateLabel)
            HStack(spacing: DS.Space.tagGap) {
                if !mail.displayTag.isEmpty {
                    Tag(title: mail.displayTag)
                }
                Tag(title: store.accountName(id: mail.accountID), variant: .outline)
            }
            if mail.summary != nil {
                MessageSummaryCard(mail: mail, collapse: collapseDetails) { reply in
                    collapseDetails()
                    actions.replyInCompose(to: mail, body: reply)
                }
                .padding(.top, DS.Message.summaryGap - DS.Message.detailSpacing)
            }
        }
        .padding(.vertical, DS.Message.detailInsetV)
        .padding(.horizontal, DS.Message.detailInsetH)
    }

    private func detailRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.rowGap) {
            Text(label)
                .foregroundStyle(DS.Color.muted)
                .frame(width: DS.Message.detailLabelWidth, alignment: .leading)
            Text(value)
                .foregroundStyle(DS.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textStyle(.label)
        .accessibilityElement(children: .combine)
    }

    private var scrim: some View {
        DS.Color.scrim
            .ignoresSafeArea()
            .opacity(isExpanded ? 1 : 0)
            .allowsHitTesting(isExpanded)
            .onTapGesture(perform: collapseDetails)
            .accessibilityHidden(true)
    }

    private func toggleDetails() {
        withAnimation(reduceMotion ? DS.Motion.reduced : DS.Message.pillMorph) {
            isExpanded.toggle()
        }
    }

    private func collapseDetails() {
        guard isExpanded else { return }
        toggleDetails()
    }

    // MARK: - Action bar

    private func actionBar(_ mail: Mail) -> some View {
        HStack(spacing: DS.Message.barSpacing) {
            if let archive = folder.archiveAction(for: mail) {
                barCircle(archive.systemImage, label: LocalizedStringKey(archive.title)) { remove(mail, archive) }
            }
            if let delete = folder.deleteAction(for: mail) {
                barCircle(delete.systemImage, label: LocalizedStringKey(delete.title)) { remove(mail, delete) }
            }
            Button {
                actions.replyInCompose(to: mail)
            } label: {
                HStack(spacing: DS.Space.rowGap) {
                    Image(systemName: "arrowshape.turn.up.left")
                        .font(.system(size: DS.Icon.bar, weight: .semibold))
                    Text("Reply")
                        .textStyle(.bodyStrong)
                }
                .foregroundStyle(DS.Color.onPrimary)
                .frame(maxWidth: .infinity, minHeight: DS.Message.barHeight)
                .background(DS.Color.primary, in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Reply")
            Menu {
                MailActionsMenu(mail: mail, context: context, showsOpen: false, onReply: {
                    actions.replyInCompose(to: mail)
                })
                .environment(\.mailFolder, folder)
            } label: {
                barCircleLabel("ellipsis")
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("More")
        }
        .frame(height: DS.Message.barHeight)
        .padding(.horizontal, DS.Message.chromeSide)
    }

    private func barCircle(_ systemImage: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            barCircleLabel(systemImage)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }

    private func barCircleLabel(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: DS.Icon.bar, weight: .semibold))
            .foregroundStyle(DS.Color.ink)
            // Archive ⇄ Restore / Not junk / Remove label as you page between folders: a blurred swap.
            .contentTransition(.symbolEffect(.replace))
            .animation(DS.Motion.iconSwap, value: systemImage)
            .frame(width: DS.Message.barHeight, height: DS.Message.barHeight)
            .background(DS.Color.card, in: Circle())
            .overlay { Circle().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
    }

    // MARK: - Actions

    private func leave() {
        guard !isLeaving else { return }
        isLeaving = true
        dismiss()
    }

    /// Archive/Delete go to the next message in the list (C5), or back when the list is done.
    private func remove(_ mail: Mail, _ action: FolderAction) {
        guard action.leavesList else {
            // Archiving starred or sent mail that's also in the inbox: it stays here.
            actions.perform(action, on: [mail.id])
            return
        }
        let next = nextID(after: mail.id, step: 1)
        guard let removed = store.remove(mail.id, as: action.removal) else { return }
        isExpanded = false
        toasts.show(action.verb) {
            store.restore(removed)
            // Bring the restored message back on screen if we're still here.
            if !isLeaving { currentID = removed.mail.id }
        }
        if let next {
            currentID = next
        } else {
            leave()
        }
    }

    private func advanceOrLeave() {
        isExpanded = false
        if let next = nextID(after: currentID, step: 1) {
            currentID = next
        } else {
            leave()
        }
    }

    /// Header swipe: previous/next message in the list it was opened from.
    private func page(by step: Int) {
        guard let index = context.firstIndex(of: currentID) else { return }
        let candidates = step > 0 ? Array(context[(index + 1)...]) : context[..<index].reversed()
        guard let target = candidates.first(where: { store.mail(id: $0) != nil }) else {
            endOfListTick += 1
            return
        }
        pageTick += 1
        currentID = target
    }

    /// The next surviving message after `id` (falling back to the one before it).
    private func nextID(after id: String, step: Int) -> String? {
        guard let index = context.firstIndex(of: id) else { return nil }
        let after = context[(index + 1)...].first { store.mail(id: $0) != nil && $0 != id }
        let before = context[..<index].last { store.mail(id: $0) != nil && $0 != id }
        return after ?? before
    }
}

// MARK: - Scroll-driven grow to edge

/// Per-frame scroll values. Observed only by `GrowToEdge`, so scrolling never re-renders the screen.
@Observable
final class MessageScroll {
    var offset: CGFloat = 0 {
        didSet { if offset < 0 { deepestPull = max(deepestPull, -offset) } }
    }
    @ObservationIgnored var deepestPull: CGFloat = 0
    @ObservationIgnored var pillDrag: CGFloat = 0

    /// 0 at rest → 1 after 80 pt of scroll.
    var progress: CGFloat {
        min(max(offset / DS.Message.growDistance, 0), 1)
    }
}

/// At rest the email is inset 14 pt with 10 pt continuous corners and a hairline edge; all three follow
/// the scroll to zero. Only the container is scaled and clipped (never re-laid out or re-zoomed), so the
/// web view keeps its size and the effect runs at the display's frame rate.
private struct GrowToEdge: ViewModifier {
    let scroll: MessageScroll
    let width: CGFloat
    let isEnabled: Bool

    func body(content: Content) -> some View {
        let rest = isEnabled ? 1 - scroll.progress : 0
        let inset = DS.Message.emailInset * rest
        let shape = RoundedRectangle(cornerRadius: DS.Message.emailRadius * rest, style: .continuous)
        content
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(DS.Color.line.opacity(rest), lineWidth: DS.Border.hairline)
            }
            .scaleEffect(width > 0 ? (width - 2 * inset) / width : 1, anchor: .top)
    }
}

/// In Night the status bar text is light, and an email scrolled under it is usually white. A `bg`
/// shade fades in behind the status bar as the email reaches the top, so the clock stays readable.
private struct StatusBarShade: View {
    let scroll: MessageScroll
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Color.clear
            .frame(height: DS.Message.pillTop)
            .background(alignment: .bottom) {
                // Solid behind the status bar itself, fading out only below it.
                LinearGradient(
                    stops: [.init(color: DS.Color.bg, location: 0), .init(color: DS.Color.bg, location: 0.75), .init(color: DS.Color.bg.opacity(0), location: 1)],
                    startPoint: .top, endPoint: .bottom
                )
                    .ignoresSafeArea(edges: .top)
            }
            .opacity(colorScheme == .dark ? scroll.progress : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Summary card

/// AI Summary inside the expanded pill: `primary` card, r24, padding 16. Promos and newsletters offer
/// Unsubscribe and Archive all; personal mail offers its suggested replies.
private struct MessageSummaryCard: View {
    let mail: Mail
    var collapse: () -> Void
    var onReply: (String) -> Void

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isLoaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Message.summarySpacing) {
            HStack(spacing: DS.Space.rowGap) {
                Image(systemName: "sparkles")
                    .font(.system(size: DS.Icon.label, weight: .semibold))
                Text("Summary")
                    .textStyle(.cardTitle)
            }
            if isLoaded, let summary = mail.summary {
                Text(summary)
                    .textStyle(DS.TextStyle.body.weight(.medium).size(15, lineHeight: 22.5))
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                buttons
            } else {
                skeleton
            }
        }
        .foregroundStyle(DS.Color.onPrimary)
        .padding(DS.Message.summaryPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Color.primary, in: .ds(DS.Radius.r24))
        .animation(DS.Motion.quick, value: isLoaded)
        .task(id: mail.id) {
            // TODO(spec): M5 fetches the summary from the backend; the mock already has it.
            try? await Task.sleep(for: .milliseconds(300))
            isLoaded = true
        }
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            ForEach([1.0, 0.92, 0.6], id: \.self) { fraction in
                Capsule()
                    .fill(DS.Color.onPrimarySoft)
                    .frame(height: 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .scaleEffect(x: fraction, anchor: .leading)
            }
        }
        .padding(.vertical, 4)
        .accessibilityLabel("Loading summary")
    }

    @ViewBuilder
    private var buttons: some View {
        if mail.hasListUnsubscribe {
            let senderIDs = store.ids(fromSender: mail.fromEmail)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.rowGap) { bulkButtons(senderIDs) }
                VStack(alignment: .leading, spacing: DS.Space.rowGap) { bulkButtons(senderIDs) }
            }
        } else if let replies = mail.replies, !replies.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.rowGap) { replyButtons(replies) }
                VStack(alignment: .leading, spacing: DS.Space.rowGap) { replyButtons(replies) }
            }
        }
    }

    @ViewBuilder
    private func bulkButtons(_ senderIDs: [String]) -> some View {
        let actions = MailActions(store: store, undo: undo, router: router, reduceMotion: reduceMotion)
        OnPrimaryButton("Unsubscribe", size: .compact, fillsWidth: false) {
            collapse()
            actions.unsubscribe(mail)
        }
        OnPrimaryButton("Archive all \(senderIDs.count)", variant: .secondary, size: .compact, fillsWidth: false) {
            collapse()
            actions.archive(senderIDs)
        }
    }

    /// Suggested replies open the compose sheet pre-filled; they never send on their own (C5).
    @ViewBuilder
    private func replyButtons(_ replies: [String]) -> some View {
        ForEach(Array(replies.enumerated()), id: \.offset) { index, text in
            OnPrimaryButton(LocalizedStringKey(text), variant: index == 0 ? .filled : .secondary, size: .compact, fillsWidth: false) {
                onReply(text)
            }
        }
    }
}
