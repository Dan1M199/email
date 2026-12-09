import SwiftUI

// MARK: - Motion context

/// Unobserved motion context for the account switcher. Transitions read it at the moment they run,
/// so callers set it right before the state change that inserts or removes a name. That way the
/// leaving title name knows whether it is morphing into the panel or sliding sideways.
final class SwitcherMotion {
    enum TitleKind {
        /// Title ⇄ panel row (matched geometry).
        case morph
        /// Swipe on the title or a filter-tray change: slide by `direction` (+1 = from trailing).
        case slide(direction: CGFloat)
    }

    var title = TitleKind.slide(direction: 1)
    /// The account whose name travels between the title and its panel row.
    var flyingID: AccountKind?
    var reduceMotion = false
}

extension Router {
    /// Opens the dropdown. `current` is the single mailbox the title shows (nil for "2 accounts").
    func openSwitcher(current: AccountKind?, reduceMotion: Bool) {
        guard !showSwitcher else { return }
        switcherMotion.title = .morph
        switcherMotion.flyingID = current
        switcherMotion.reduceMotion = reduceMotion
        switcherAnchor = current
        openSwipeID = nil
        withAnimation(reduceMotion ? DS.Motion.reduced : DS.Motion.accountMorph) {
            showSwitcher = true
        }
    }

    /// Folds the panel back into the title. `flying` is the row whose name returns to the title.
    func closeSwitcher(flying: AccountKind?, reduceMotion: Bool, change: () -> Void = {}) {
        guard showSwitcher else { return }
        switcherMotion.title = .morph
        switcherMotion.flyingID = flying
        switcherMotion.reduceMotion = reduceMotion
        withAnimation(reduceMotion ? DS.Motion.reduced : DS.Motion.accountMorph) {
            change()
            showSwitcher = false
        } completion: { [weak self] in
            // Back to the default so filter-tray changes slide the title.
            guard let self, !self.showSwitcher else { return }
            self.switcherMotion.title = .slide(direction: 1)
        }
    }
}

extension MailStore {
    /// The one mailbox the title names, or nil when the filter tray shows several ("2 accounts").
    var currentMailbox: AccountKind? {
        switch filter.accounts.count {
        case 0: selectedAccount
        case 1: filter.accounts.first
        default: nil
        }
    }
}

extension AccountKind {
    /// Position in the switcher's canonical order; decides which way content slides.
    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

// MARK: - AccountSwitcher

/// The Inbox title *is* the switcher (C2.2). Tapping it unfolds a panel from the title; the current
/// mailbox's name morphs into row 1 and the other mailboxes slide out from under it. Picking a row
/// sends its name back up into the title and the panel folds away. The dim behind the panel is drawn
/// by the Inbox (content) and RootView (bottom bar).
struct AccountSwitcher: View {
    /// Called with +1 / −1 just before the mailbox changes, so the inbox content slides that way.
    var onSwitch: (CGFloat) -> Void = { _ in }

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Namespace private var namespace
    @AccessibilityFocusState private var focusedRow: AccountKind?

    @State private var panelSize = CGSize.zero
    @State private var titleSize = CGSize.zero
    @State private var titleDrag: CGFloat = 0
    @State private var hapticTick = 0

    private var isOpen: Bool { router.showSwitcher }
    private var motion: SwitcherMotion { router.switcherMotion }

    var body: some View {
        titleButton
            .onGeometryChange(for: CGSize.self) { $0.size } action: { titleSize = $0 }
            .background(alignment: .topLeading) { panelBackground }
            .overlay(alignment: .topLeading) { panel }
            .sensoryFeedback(.selection, trigger: hapticTick)
            .onChange(of: isOpen) { _, open in
                guard open else { return }
                AccessibilityNotification.Announcement("Mailboxes, menu").post()
                focusedRow = router.switcherAnchor ?? .all
            }
    }

    // MARK: Title

    private var titleText: String { store.viewTitle }

    private var titleButton: some View {
        Button(action: toggle) {
            HStack(spacing: DS.Space.rowGap) {
                ZStack(alignment: .leading) {
                    // Keeps the header's layout while the name is up in the panel.
                    MorphName(text: titleText, scale: 1).hidden()
                    if !isOpen {
                        MorphName(
                            text: titleText, scale: 1,
                            matchID: nameID(store.currentMailbox), namespace: reduceMotion ? nil : namespace
                        )
                        .id(titleText)
                        .transition(TitleNameTransition(motion: motion))
                    }
                }
                chevron
            }
            .foregroundStyle(DS.Color.ink)
            .frame(minHeight: DS.Size.minHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .gesture(
            HorizontalPanGesture(
                isEnabled: !isOpen,
                onBegan: { titleDrag = 0 },
                onChanged: { titleDrag = $0 },
                onEnded: { velocity, cancelled in
                    defer { titleDrag = 0 }
                    guard !cancelled else { return }
                    if titleDrag <= -DS.Switcher.cycleDrag || velocity < -500 {
                        cycle(by: 1)
                    } else if titleDrag >= DS.Switcher.cycleDrag || velocity > 500 {
                        cycle(by: -1)
                    }
                }
            )
        )
        .accessibilityLabel("Showing \(titleText), \(store.visibleUnreadCount) unread")
        .accessibilityHint("Double-tap to switch mailbox.")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityAction(named: "Next mailbox") { cycle(by: 1) }
        .accessibilityAction(named: "Previous mailbox") { cycle(by: -1) }
        .accessibilityHidden(isOpen)
    }

    /// Sits under the panel: it turns as the panel unfolds over it and turns back as it folds away.
    private var chevron: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: DS.Icon.small, weight: .heavy))
            .rotationEffect(.degrees(isOpen && !reduceMotion ? 180 : 0))
            .accessibilityHidden(true)
            .frame(width: DS.Size.chevronCircle, height: DS.Size.chevronCircle)
            .background(DS.Color.card, in: Circle())
    }

    // MARK: Panel

    /// Rows in the panel: the current mailbox first, then the others in canonical order. Frozen while
    /// the panel is open or closing (`switcherAnchor`), so nothing reshuffles mid-animation.
    private var rowOrder: [AccountKind] {
        let anchor = router.switcherAnchor
        return (anchor.map { [$0] } ?? []) + AccountKind.allCases.filter { $0 != anchor }
    }

    /// The card grows from the title's frame to the panel's and folds back into it. Its size animates
    /// with the morph spring from the title's top-leading corner, so it can never drift off the title.
    private var panelFrame: CGSize {
        isOpen || reduceMotion ? panelSize : titleSize
    }

    private var panelShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DS.Radius.r30, style: .continuous)
    }

    private var panelBackground: some View {
        panelShape
            .fill(DS.Color.card)
            .overlay { panelShape.strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
            .frame(width: panelFrame.width, height: panelFrame.height)
            // Appears at once when opening; when closing it stays solid while it shrinks and only
            // fades over the last stretch, so nothing behind it shows through mid-fold.
            .animation(cardFade) { $0.opacity(isOpen ? 1 : 0) }
            .allowsHitTesting(isOpen)
    }

    private var cardFade: Animation {
        if reduceMotion { return DS.Motion.reduced }
        return isOpen ? .easeOut(duration: 0.1) : .easeIn(duration: 0.16).delay(0.16)
    }

    private var panel: some View {
        let order = rowOrder
        let total = order.count + 1
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(order.enumerated()), id: \.element) { index, account in
                row(account, index: index, total: total)
            }
            manageRow(index: order.count, total: total)
                .padding(.top, DS.Switcher.manageGap)
        }
        .padding(DS.Switcher.panelPadding)
        .containerRelativeFrame(.horizontal) { width, _ in max(width - 2 * DS.Space.screenH, 0) }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { panelSize = $0 }
        // Rows live inside the card: as it folds, rows sliding up are swallowed by it instead of
        // spilling over the inbox.
        .mask(alignment: .topLeading) {
            panelShape.frame(width: panelFrame.width, height: panelFrame.height)
        }
        .allowsHitTesting(isOpen)
        .accessibilityHidden(!isOpen)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mailboxes")
        .accessibilityAddTraits(isOpen ? .isModal : [])
        .accessibilityAction(.escape) { dismiss() }
        .simultaneousGesture(
            DragGesture(minimumDistance: 12).onEnded { value in
                if value.translation.height <= -DS.Switcher.dismissDrag || value.predictedEndTranslation.height < -3 * DS.Switcher.dismissDrag {
                    dismiss()
                }
            }
        )
    }

    private func row(_ account: AccountKind, index: Int, total: Int) -> some View {
        let isCurrent = account == store.currentMailbox
        let count = store.unreadCount(for: account)
        return Button {
            pick(account)
        } label: {
            // Parts (fill, badge, check, count) fade with the row; the name is its own layer so it
            // can travel to and from the title without fading.
            rowLayout(account, index: index, isCurrent: isCurrent, count: count, showsParts: true)
                .background(isCurrent ? DS.Color.soft : .clear, in: .ds(DS.Radius.r22))
                .animation(partsFade(index, total: total)) { $0.opacity(isOpen ? 1 : 0) }
                .overlay { rowLayout(account, index: index, isCurrent: isCurrent, count: count, showsParts: false) }
                .contentShape(.ds(DS.Radius.r22))
        }
        .buttonStyle(PressableStyle())
        .animation(rowAnimation(index, total: total)) {
            $0.offset(y: rowOffset(account, index: index))
        }
        .zIndex(Double(total - index))
        .accessibilityLabel("\(account.name), \(count) unread")
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityFocused($focusedRow, equals: account)
    }

    @ViewBuilder
    private func rowLayout(_ account: AccountKind, index: Int, isCurrent: Bool, count: Int, showsParts: Bool) -> some View {
        let badge = AccountBadge(account: account, diameter: DS.Size.avatarSettings)
            .opacity(showsParts ? 1 : 0)
        let trailing = HStack(spacing: DS.Space.inner) {
            if isCurrent {
                Image(systemName: "checkmark")
                    .font(.system(size: DS.Icon.label, weight: .bold))
                    .foregroundStyle(DS.Color.softInk)
            }
            CountBadge(count, style: .large, isSelected: isCurrent)
        }
        .opacity(showsParts ? 1 : 0)
        let name = rowName(account, index: index, visible: !showsParts)

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // Name on its own line; badge and count below it.
                VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                    name
                    HStack(spacing: DS.Space.inner) {
                        badge
                        Spacer(minLength: DS.Space.rowGap)
                        trailing
                    }
                }
                .padding(.vertical, DS.Space.inner)
            } else {
                HStack(spacing: DS.Space.inner) {
                    badge
                    name
                    Spacer(minLength: DS.Space.rowGap)
                    trailing
                }
            }
        }
        .padding(.horizontal, DS.Space.inner)
        .frame(maxWidth: .infinity, minHeight: DS.Switcher.rowHeight, alignment: .leading)
    }

    /// The row's name: the title's Text at 60%. Present only while open, so it pairs with the title.
    private func rowName(_ account: AccountKind, index: Int, visible: Bool) -> some View {
        ZStack(alignment: .leading) {
            MorphName(text: account.name, scale: DS.Switcher.rowNameScale).hidden()
            if visible && isOpen {
                MorphName(
                    text: account.name, scale: DS.Switcher.rowNameScale,
                    matchID: nameID(account), namespace: reduceMotion ? nil : namespace
                )
                // Opening: names that don't travel fade in once their row has slid clear of row 1.
                // Closing: every name stays alive for the whole morph, so the travelling one lands on
                // the title in the top layer.
                .transition(
                    AsymmetricTransition(
                        insertion: RowNameTransition(account: account, motion: motion).animation(nameFadeIn(index)),
                        removal: KeepTransition().animation(DS.Motion.accountMorph)
                    )
                )
            }
        }
        // Closing: the names that stay behind fade with their row. This sits on the container, which
        // persists, because a leaving view is frozen and wouldn't pick up a new opacity itself.
        .animation(partsFade(index, total: 0)) {
            $0.opacity(isOpen || account == motion.flyingID ? 1 : 0)
        }
    }

    private func manageRow(index: Int, total: Int) -> some View {
        Button {
            dismiss()
            router.path = [.settings]
        } label: {
            HStack(spacing: DS.Space.inner) {
                Image(systemName: "gearshape")
                    .font(.system(size: DS.Icon.label, weight: .semibold))
                Text("Manage accounts")
                    .textStyle(DS.TextStyle.body.weight(.extraBold))
            }
            .foregroundStyle(DS.Color.link)
            .padding(.horizontal, DS.Space.inner)
            .frame(maxWidth: .infinity, minHeight: DS.Switcher.manageRowHeight, alignment: .leading)
            .contentShape(.ds(DS.Radius.r22))
        }
        .buttonStyle(PressableStyle())
        .animation(partsFade(index, total: total)) { $0.opacity(isOpen ? 1 : 0) }
        .animation(rowAnimation(index, total: total)) {
            $0.offset(y: isOpen || reduceMotion ? 0 : collapsedOffset(index) - DS.Switcher.manageGap)
        }
    }

    // MARK: Row motion

    /// Rows start at row 1's position, 12 pt higher, and slide down into their slots (top to bottom,
    /// 30 ms apart); closing reverses it bottom to top, 20 ms apart.
    private func rowAnimation(_ index: Int, total: Int) -> Animation {
        if reduceMotion { return DS.Motion.reduced }
        return isOpen
            ? DS.Motion.accountMorph.delay(Double(index) * DS.Motion.openStagger)
            : DS.Motion.accountMorph.delay(Double(total - 1 - index) * DS.Motion.closeStagger)
    }

    /// Badges, fills, checks and counts fade on short curves rather than the spring, whose long tail
    /// would leave ghosts. Opening, each row fades in as it slides clear of row 1; closing, everything
    /// fades at once (the fold itself keeps the reverse stagger), so row 1's fill never sits over the
    /// name landing in the title.
    private func partsFade(_ index: Int, total: Int) -> Animation {
        if reduceMotion { return DS.Motion.reduced }
        return isOpen ? partsFadeIn(index) : .easeOut(duration: 0.06)
    }

    /// Row 1's fill and badge wait until the travelling name has moved past the badge; the other rows
    /// fade in with their names.
    private func partsFadeIn(_ index: Int) -> Animation {
        index == 0 ? .easeOut(duration: 0.18).delay(DS.Motion.badgeRevealDelay) : nameFadeIn(index)
    }

    /// Row 1 fades in at once (its name is already travelling in); the others wait until they've
    /// moved off row 1, so their names are never drawn on top of each other.
    private func nameFadeIn(_ index: Int) -> Animation {
        if reduceMotion { return DS.Motion.reduced }
        let delay = index == 0 ? 0 : DS.Motion.rowRevealDelay + Double(index) * DS.Motion.openStagger
        return .easeOut(duration: 0.18).delay(delay)
    }

    private func rowOffset(_ account: AccountKind, index: Int) -> CGFloat {
        // The travelling row stays put, so its name lands exactly on the title.
        if isOpen || reduceMotion || account == motion.flyingID { return 0 }
        return collapsedOffset(index)
    }

    private func collapsedOffset(_ index: Int) -> CGFloat {
        index == 0 ? 0 : -(CGFloat(index) * DS.Switcher.rowHeight) - DS.Switcher.rowSlide
    }

    // MARK: Actions

    private func toggle() {
        hapticTick += 1
        if isOpen {
            dismiss()
        } else {
            router.openSwitcher(current: store.currentMailbox, reduceMotion: reduceMotion)
        }
    }

    private func dismiss() {
        router.closeSwitcher(flying: store.currentMailbox, reduceMotion: reduceMotion)
    }

    private func pick(_ account: AccountKind) {
        hapticTick += 1
        guard account != store.currentMailbox || !store.filter.accounts.isEmpty else {
            dismiss()
            return
        }
        let from = store.currentMailbox?.order ?? 0
        onSwitch(account.order >= from ? 1 : -1)
        // TODO(spec): M3 reads this mailbox from the SwiftData cache; the mock store filters in memory.
        router.closeSwitcher(flying: account, reduceMotion: reduceMotion) {
            store.selectAccount(account)
        }
    }

    /// Swipe on the title: next (+1) or previous (−1) mailbox, no dropdown.
    private func cycle(by step: Int) {
        let all = AccountKind.allCases
        let current = store.currentMailbox ?? store.selectedAccount
        let next = all[(current.order + step + all.count) % all.count]
        let direction: CGFloat = step > 0 ? 1 : -1
        hapticTick += 1
        motion.title = .slide(direction: direction)
        motion.reduceMotion = reduceMotion
        onSwitch(direction)
        withAnimation(reduceMotion ? DS.Motion.reduced : DS.Motion.accountMorph) {
            store.selectAccount(next)
        }
    }

    private func nameID(_ account: AccountKind?) -> String {
        "accountName.\(account?.id ?? "multi")"
    }
}

// MARK: - Morphing name

/// A mailbox name, always the title's 40 pt Archivo Black Text. `scale` sets its layout size (1 in the
/// title, 0.6 in rows). The visible text scales to fill whatever frame it's given, so when matched
/// geometry interpolates the frame between title and row, the text scales smoothly instead of
/// swapping fonts.
private struct MorphName: View {
    let text: String
    let scale: CGFloat
    var matchID: String?
    var namespace: Namespace.ID?

    var body: some View {
        ScaledSizeLayout(scale: scale) {
            label.hidden()
        }
        .overlay(alignment: .topLeading) {
            FillScaler(label: label)
                .modifier(Matched(id: matchID, namespace: namespace))
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var label: some View {
        Text(text)
            .textStyle(.displayL)
            .lineLimit(1)
            .fixedSize()
    }
}

/// Sizes itself to its single subview's natural size × `scale`.
private struct ScaledSizeLayout: Layout {
    var scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let natural = subviews.first?.sizeThatFits(.unspecified) else { return .zero }
        return CGSize(width: natural.width * scale, height: natural.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .unspecified)
    }
}

/// Draws `label` at its natural size scaled (aspect kept, top-leading) to fill the frame it's given.
private struct FillScaler<Label: View>: View {
    let label: Label

    var body: some View {
        GeometryReader { frame in
            label.hidden().overlay(alignment: .topLeading) {
                GeometryReader { natural in
                    label.scaleEffect(
                        natural.size.width > 0 ? frame.size.width / natural.size.width : 1,
                        anchor: .topLeading
                    )
                }
            }
        }
    }
}

/// `matchedGeometryEffect` when there's an id and a namespace (Reduce Motion passes no namespace).
private struct Matched: ViewModifier {
    let id: String?
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let id, let namespace {
            content.matchedGeometryEffect(id: id, in: namespace)
        } else {
            content
        }
    }
}

// MARK: - Transitions

/// The title name: invisible hand-off when morphing (the travelling copy is drawn on top),
/// a 24 pt horizontal slide when cycling, a cross-fade under Reduce Motion.
private struct TitleNameTransition: Transition {
    let motion: SwitcherMotion

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .offset(x: offset(phase))
            .opacity(opacity(phase))
    }

    private func offset(_ phase: TransitionPhase) -> CGFloat {
        guard !motion.reduceMotion, case let .slide(direction) = motion.title else { return 0 }
        switch phase {
        case .willAppear: return DS.Switcher.contentSlide * direction
        case .didDisappear: return -DS.Switcher.contentSlide * direction
        case .identity: return 0
        }
    }

    private func opacity(_ phase: TransitionPhase) -> Double {
        switch phase {
        case .identity: 1
        case .willAppear:
            if case .morph = motion.title, !motion.reduceMotion { 1 } else { 0 }
        case .didDisappear: 0
        }
    }
}

/// Keeps a leaving view on screen for the length of its animation. A transition with no visible
/// effect is treated as identity and removed at once, so it carries an imperceptible opacity change.
private struct KeepTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.opacity(phase.isIdentity ? 1 : 0.999)
    }
}

/// A row name: the travelling one stays fully visible (matched geometry moves it); the others fade.
private struct RowNameTransition: Transition {
    let account: AccountKind
    let motion: SwitcherMotion

    func body(content: Content, phase: TransitionPhase) -> some View {
        let travels = !motion.reduceMotion && motion.flyingID == account
        content.opacity(phase.isIdentity || travels ? 1 : 0)
    }
}

// MARK: - Previews

private struct SwitcherPreview: View {
    var startsOpen = false
    var animatesSlowly = false

    @State private var store = MailStore()
    @State private var router = Router()
    @State private var undo = UndoCenter()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(store.visibleUnreadCount) unread · Mon, Dec 7")
                        .textStyle(.label)
                        .foregroundStyle(DS.Color.muted)
                    AccountSwitcher()
                }
                .zIndex(1)
                ForEach(0..<4, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: DS.Radius.r24, style: .continuous)
                        .fill(DS.Color.card)
                        .frame(height: 96)
                }
                .overlay {
                    DS.Color.scrim
                        .opacity(router.showSwitcher ? 1 : 0)
                        .animation(DS.Motion.dim, value: router.showSwitcher)
                }
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
        }
        .background(DS.Color.bg)
        .foregroundStyle(DS.Color.ink)
        .environment(store)
        .environment(router)
        .environment(undo)
        .onAppear {
            if startsOpen {
                router.switcherAnchor = store.currentMailbox
                router.showSwitcher = true
            }
        }
        .task {
            guard animatesSlowly else { return }
            // Mid-transition: open with a deliberately slow spring so the canvas catches the morph.
            router.switcherMotion.title = .morph
            router.switcherMotion.flyingID = store.currentMailbox
            router.switcherAnchor = store.currentMailbox
            withAnimation(.linear(duration: 6)) { router.showSwitcher = true }
        }
    }
}

#Preview("Closed") {
    let _ = DS.Font.registerFonts()
    SwitcherPreview()
}

#Preview("Open") {
    let _ = DS.Font.registerFonts()
    SwitcherPreview(startsOpen: true)
}

#Preview("Mid-transition") {
    let _ = DS.Font.registerFonts()
    SwitcherPreview(animatesSlowly: true)
}

#Preview("Open, night") {
    let _ = DS.Font.registerFonts()
    SwitcherPreview(startsOpen: true)
        .preferredColorScheme(.dark)
}
