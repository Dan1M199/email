import SwiftUI

// MARK: - Motion context

/// Unobserved motion context for the account switcher. Transitions read it at the moment they run,
/// so callers set it right before the state change that inserts or removes a name. That way the
/// leaving title name knows whether it is morphing into the panel, sliding sideways or fading.
final class SwitcherMotion {
    enum TitleKind {
        /// Title ⇄ panel row (matched geometry).
        case morph
        /// Swipe on the title or a filter-tray change: slide by `direction` (+1 = from trailing).
        case slide(direction: CGFloat)
        /// The name that returns isn't on the open page (or isn't the title's text): cross-fade.
        case fade
    }

    var title = TitleKind.slide(direction: 1)
    /// The name ID that travels between the title and its panel row.
    var flyingID: String?
    var reduceMotion = false
}

/// Matched-geometry IDs for every name that can sit in the title. A mailbox row and the title in that
/// mailbox's inbox share one; a folder row and the title in that folder share another.
enum SwitcherName {
    static func mailbox(_ scope: MailboxScope?) -> String { "box.\(scope?.key ?? "multi")" }

    static func folder(_ folder: FolderRef, in scope: MailboxScope) -> String {
        "folder.\(scope.key).\(folder.key)"
    }

    /// The name the title shows for a selection (`scope` nil: the filter tray shows several accounts).
    static func title(_ selection: MailboxSelection, scope: MailboxScope?) -> String {
        guard let scope, !selection.isInbox else { return mailbox(scope) }
        return folder(selection.folder, in: scope)
    }
}

extension Router {
    /// Opens the dropdown where you are: the mailbox list from an inbox, the mailbox's folders from
    /// any other folder. `scope` is the single mailbox the title names (nil for "2 accounts").
    func openSwitcher(selection: MailboxSelection, scope: MailboxScope?, reduceMotion: Bool) {
        guard !showSwitcher else { return }
        switcherMotion.title = .morph
        switcherMotion.flyingID = SwitcherName.title(selection, scope: scope)
        switcherMotion.reduceMotion = reduceMotion
        switcherAnchor = scope
        switcherPage = selection.isInbox || scope == nil ? .mailboxes : .folders(selection.scope)
        openSwipeID = nil
        withAnimation(reduceMotion ? DS.Motion.reduced : DS.Motion.accountMorph) {
            showSwitcher = true
        }
    }

    /// Closes without changing anything: the title's name flies back if it's on the open page,
    /// otherwise the title fades back in.
    func closeSwitcher(reduceMotion: Bool) {
        let titleID = switcherTitleID
        closeSwitcher(flying: switcherPageNames.contains(titleID) ? titleID : nil, reduceMotion: reduceMotion)
    }

    /// Folds the panel back into the title. `flying` is the row name that returns to the title (nil
    /// fades the title in); `change` runs inside the same animation (switching the mailbox).
    func closeSwitcher(flying: String?, reduceMotion: Bool, change: () -> Void = {}) {
        guard showSwitcher else { return }
        switcherMotion.title = flying == nil ? .fade : .morph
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
    /// Every scope in switcher order: All mail, then each account (data-driven, C2.2).
    var scopes: [MailboxScope] {
        [.all] + connectedAccounts.map { .account($0.id) }
    }

    /// Position in the switcher's order; decides which way content slides.
    func order(of scope: MailboxScope?) -> Int {
        scope.flatMap { scopes.firstIndex(of: $0) } ?? 0
    }
}

// MARK: - AccountSwitcher

/// The Inbox title *is* the switcher (C2.2). Tapping it unfolds a panel from the title. Page one lists
/// the mailboxes (All mail, then each account, each with its favorite folders); a mailbox's › button
/// (or a long press) pushes page two, its folders: Inbox, Starred, Snoozed, Sent, Drafts, Archive, Junk,
/// Trash, then its labels as a tree. Picking any row sends its name up into the title and the panel
/// folds away. The dim behind the panel is drawn by the Inbox (content) and RootView (bottom bar).
struct AccountSwitcher: View {
    /// The tallest the panel may grow before its folder list scrolls.
    var maxPanelHeight: CGFloat = .infinity
    /// Called with +1 / −1 just before the mailbox changes, so the inbox content slides that way.
    var onSwitch: (CGFloat) -> Void = { _ in }

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Namespace private var namespace
    @AccessibilityFocusState private var focusedRow: String?

    @State private var panelSize = CGSize.zero
    @State private var titleSize = CGSize.zero
    @State private var titleDrag: CGFloat = 0
    @State private var hapticTick = 0
    /// Parent labels folded shut on the folders page.
    @State private var collapsed: Set<String> = []
    /// The panel's rows at their natural height; past `maxPanelHeight` they scroll inside the card.
    @State private var contentHeight: CGFloat = 0
    /// Where the title sits on screen; the card may only grow as far as the bottom bar below it.
    @State private var titleTop: CGFloat = 0
    /// The spring that drove the last size change, so the card's edge moves with its rows.
    @State private var sizeAnimation = DS.Motion.accountMorph
    /// A long press opened folders; the touch-up that follows must not also pick the row.
    @State private var longPressed = false
    @State private var edit: FolderEdit?
    @State private var editText = ""
    @State private var deleting: (folder: FolderInfo, accountID: String)?

    private var isOpen: Bool { router.showSwitcher }
    /// The mailbox whose folders are unfolded under its row (one at a time).
    private var expanded: MailboxScope? {
        if case let .folders(scope) = router.switcherPage { scope } else { nil }
    }
    private var motion: SwitcherMotion { router.switcherMotion }
    private var titleID: String { SwitcherName.title(store.mailbox, scope: store.currentScope) }

    var body: some View {
        titleButton
            .onGeometryChange(for: CGSize.self) { $0.size } action: { titleSize = $0 }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { titleTop = $0 }
            .background(alignment: .topLeading) { panelBackground }
            // Keep the title arrow below the solid card, including interrupted folds.
            .background(alignment: .trailing) { chevron.allowsHitTesting(false) }
            .overlay(alignment: .topLeading) { panel }
            .sensoryFeedback(.selection, trigger: hapticTick)
            .onChange(of: titleID, initial: true) { _, id in router.switcherTitleID = id }
            .onChange(of: pageNames, initial: true) { _, names in router.switcherPageNames = names }
            // Unfolding a mailbox moves the card's edge on the expand spring; opening and closing on the morph.
            .onChange(of: expanded) { sizeAnimation = DS.Motion.folderExpand }
            .onChange(of: isOpen) { _, open in
                sizeAnimation = DS.Motion.accountMorph
                guard open else { return }
                AccessibilityNotification.Announcement("Mailboxes, menu").post()
                focusedRow = pageNames.contains(titleID) ? titleID : nil
                // Counts for every mailbox's folders (favorites, All mail), at most once a minute.
                Task { await store.loadFolders(for: .all, maxAge: 60) }
            }
            .alert(edit.map { $0.title(kind(of: $0.accountID)) } ?? "", isPresented: editBinding) {
                TextField("Name", text: $editText)
                    .textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) {}
                Button(edit?.confirm ?? "Save") { Task { await commitEdit() } }
            } message: {
                Text(edit.map { $0.message(kind(of: $0.accountID)) } ?? "")
            }
            .confirmationDialog(
                "Delete “\(deleting?.folder.name ?? "")”?",
                isPresented: deleteBinding,
                titleVisibility: .visible
            ) {
                Button("Delete \(noun(deleting?.accountID))", role: .destructive) { Task { await commitDelete() } }
            } message: {
                Text(deleteMessage(kind(of: deleting?.accountID)))
            }
    }

    // MARK: Title

    private var titleText: String {
        store.mailbox.isInbox ? store.viewTitle : store.folderName(store.mailbox.folder, in: store.mailbox.scope)
    }

    private var titleButton: some View {
        Button(action: toggle) {
            HStack(spacing: DS.Space.rowGap) {
                ZStack(alignment: .leading) {
                    // Keeps the header's layout while the name is up in the panel.
                    MorphName(text: titleText, scale: 1).hidden()
                    if !isOpen {
                        MorphName(text: titleText, scale: 1, matchID: titleID, namespace: reduceMotion ? nil : namespace)
                            .id(titleID + titleText)
                            .transition(TitleNameTransition(motion: motion))
                    }
                }
                Color.clear.frame(width: DS.Size.chevronCircle, height: DS.Size.chevronCircle)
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
        .accessibilityLabel(titleAccessibilityLabel)
        .accessibilityHint("Double-tap to switch mailbox or folder.")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityAction(named: "Next mailbox") { cycle(by: 1) }
        .accessibilityAction(named: "Previous mailbox") { cycle(by: -1) }
        .accessibilityHidden(isOpen)
    }

    private var titleAccessibilityLabel: String {
        let unread = "\(store.visibleUnreadCount) unread"
        if store.mailbox.isInbox { return "Showing \(titleText), \(unread)" }
        return "Showing \(titleText) in \(store.name(of: store.mailbox.scope)), \(unread)"
    }

    /// The folded title reserves this slot even while the panel covers it.
    private var chevron: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: DS.Icon.small, weight: .heavy))
            .foregroundStyle(DS.Color.ink)
            .accessibilityHidden(true)
            .frame(width: DS.Size.chevronCircle, height: DS.Size.chevronCircle)
            .background(DS.Color.card, in: Circle())
            .opacity(isOpen ? 0 : 1)
            .animation(nil, value: isOpen)
    }

    // MARK: Panel shell

    /// The card grows from the title's frame to the panel's and folds back into it. Its size animates
    /// with the morph spring from the title's top-leading corner, so it can never drift off the title;
    /// it also springs between the two pages' heights.
    private var panelFrame: CGSize {
        isOpen || reduceMotion ? panelSize : titleSize
    }

    private var panelShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DS.Radius.r30, style: .continuous)
    }

    private var frameAnimation: Animation {
        reduceMotion ? DS.Motion.reduced : DS.Motion.accountMorph
    }

    private var expandAnimation: Animation {
        reduceMotion ? DS.Motion.reduced : DS.Motion.folderExpand
    }

    /// Runs a fold or unfold on the expand spring, card edge included.
    private func expand(_ change: () -> Void) {
        sizeAnimation = DS.Motion.folderExpand
        withAnimation(expandAnimation, change)
    }

    private var panelBackground: some View {
        panelShape
            .fill(DS.Color.card)
            .overlay { panelShape.strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
            .frame(width: panelFrame.width, height: panelFrame.height)
            .animation(reduceMotion ? DS.Motion.reduced : sizeAnimation, value: panelSize)
            // Appears at once when opening; when closing it stays solid while it shrinks and only
            // fades over the last stretch, so nothing behind it shows through mid-fold.
            .animation(cardFade) { [isOpen] card in card.opacity(isOpen ? 1 : 0) }
            .allowsHitTesting(isOpen)
    }

    private var cardFade: Animation {
        if reduceMotion { return DS.Motion.reduced }
        return isOpen ? .easeOut(duration: 0.1) : .easeIn(duration: 0.16).delay(0.16)
    }

    /// The tallest the rows may stand before they scroll inside the card.
    private var contentCap: CGFloat {
        max(maxPanelHeight - titleTop - 2 * DS.Switcher.panelPadding, DS.Switcher.rowHeight * 4)
    }

    private var panel: some View {
        let scrolls = contentHeight > contentCap
        return ScrollViewReader { proxy in
            ScrollView {
                mailboxList
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(!scrolls)
            // The card's own mask clips; the scroll view's clip would cut rows still sliding into place.
            .scrollClipDisabled()
            .frame(height: min(contentHeight, contentCap))
            .simultaneousGesture(dismissDrag, isEnabled: !scrolls)
            .onChange(of: expanded) { _, scope in
                // An unfolded mailbox low in a long list scrolls up so its folders are in view.
                guard let scope, contentHeight > contentCap else { return }
                withAnimation(expandAnimation) { proxy.scrollTo(SwitcherName.mailbox(scope), anchor: .top) }
            }
        }
        .padding(DS.Switcher.panelPadding)
        .fixedSize(horizontal: false, vertical: true)
        .containerRelativeFrame(.horizontal) { width, _ in max(width - 2 * DS.Space.screenH, 0) }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { panelSize = $0 }
        // Rows live inside the card: as it folds, rows sliding up are swallowed by it instead of
        // spilling over the inbox.
        .mask(alignment: .topLeading) {
            panelShape
                .frame(width: panelFrame.width, height: panelFrame.height)
                .animation(reduceMotion ? DS.Motion.reduced : sizeAnimation, value: panelSize)
        }
        .allowsHitTesting(isOpen)
        .accessibilityHidden(!isOpen)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mailboxes")
        .accessibilityAddTraits(isOpen ? .isModal : [])
        .accessibilityAction(.escape) { escape() }
    }

    /// Swipe up (≥ 40 pt or a fling) closes the panel. Off while the rows scroll.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12).onEnded { value in
            if value.translation.height <= -DS.Switcher.dismissDrag || value.predictedEndTranslation.height < -3 * DS.Switcher.dismissDrag {
                dismiss()
            }
        }
    }

    /// Name IDs on screen, so a close from outside knows whether the title's name can fly back.
    private var pageNames: Set<String> {
        var names = Set(mailboxEntries.map(\.nameID))
        if let expanded {
            names.formUnion(store.folderList(for: expanded).map { SwitcherName.folder($0.ref, in: expanded) })
        }
        return names
    }

    // MARK: Page 1: mailboxes

    private enum Entry: Hashable {
        case mailbox(MailboxScope)
        case favorite(FavoriteFolder)

        var nameID: String {
            switch self {
            case let .mailbox(scope): SwitcherName.mailbox(scope)
            case let .favorite(favorite): SwitcherName.folder(favorite.folder, in: favorite.scope)
            }
        }
    }

    /// The current mailbox first, then the rest in order, each followed by its favorites. Frozen while
    /// the panel is open or closing (`switcherAnchor`), so nothing reshuffles mid-animation.
    private var mailboxEntries: [Entry] {
        let anchor = router.switcherAnchor
        let order = (anchor.map { [$0] } ?? []) + store.scopes.filter { $0 != anchor }
        let expanded = expanded
        return order.flatMap { scope in
            [Entry.mailbox(scope)] + (scope == expanded ? [] : store.favorites(for: scope).map(Entry.favorite))
        }
    }

    private var mailboxList: some View {
        let entries = mailboxEntries
        let total = entries.count + 1
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element) { index, entry in
                switch entry {
                case let .mailbox(scope):
                    mailboxRow(scope, index: index, total: total)
                    if scope == expanded {
                        folderBlock(scope, index: index, total: total)
                            .transition(RevealTransition(reduceMotion: reduceMotion))
                            .zIndex(Double(total - index) - 0.5)
                    }
                case let .favorite(favorite):
                    favoriteRow(favorite, index: index, total: total)
                }
            }
            manageRow(index: entries.count, total: total)
                .padding(.top, DS.Switcher.manageGap)
        }
    }

    private func mailboxRow(_ scope: MailboxScope, index: Int, total: Int) -> some View {
        let nameID = SwitcherName.mailbox(scope)
        let isCurrent = store.mailbox == MailboxSelection(scope: scope) && store.filter.accounts.isEmpty
        let account = scope.accountID.flatMap(store.account(id:))
        let count = store.unreadCount(for: scope)
        let name = store.name(of: scope)
        return HStack(spacing: 0) {
            Button {
                guard !longPressed else {
                    longPressed = false
                    return
                }
                pick(MailboxSelection(scope: scope), nameID: nameID)
            } label: {
                // Parts (fill, badge, check, count) fade with the row; the name is its own layer so it
                // can travel to and from the title without fading.
                mailboxLayout(scope, name: name, nameID: nameID, index: index, isCurrent: isCurrent, count: count, needsReauth: account?.needsReauth == true, showsParts: true)
                    .animation(partsFade(index, total: total)) { $0.opacity(isOpen ? 1 : 0) }
                    .overlay {
                        mailboxLayout(scope, name: name, nameID: nameID, index: index, isCurrent: isCurrent, count: count, needsReauth: false, showsParts: false)
                    }
                    .contentShape(.ds(DS.Radius.r22))
            }
            .buttonStyle(PressableStyle())
            .simultaneousGesture(
                LongPressGesture(minimumDuration: DS.Switcher.folderLongPress).onEnded { _ in
                    longPressed = true
                    toggleFolders(scope)
                }
            )
            .accessibilityLabel(account?.needsReauth == true ? "\(name), needs you to sign in again" : "\(name), \(count) unread")
            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(named: scope == expanded ? "Hide folders" : "Show folders") { toggleFolders(scope) }
            .accessibilityFocused($focusedRow, equals: nameID)

            foldersButton(scope, name: name)
                .animation(partsFade(index, total: total)) { $0.opacity(isOpen ? 1 : 0) }
        }
        .background { currentFill(isCurrent, index: index, total: total) }
        .animation(rowAnimation(index, total: total)) {
            $0.offset(y: rowOffset(nameID, index: index))
        }
        .zIndex(Double(total - index))
        .id(nameID)
    }

    @ViewBuilder
    private func mailboxLayout(
        _ scope: MailboxScope, name: String, nameID: String, index: Int,
        isCurrent: Bool, count: Int, needsReauth: Bool, showsParts: Bool
    ) -> some View {
        let account = scope.accountID.flatMap(store.account(id:))
        let badge = AccountBadge(
            account: account?.kind ?? .all,
            diameter: DS.Size.avatarSettings,
            letter: scope == .all ? "\(store.connectedAccounts.count)" : nil
        )
        .opacity(showsParts ? 1 : 0)
        let trailing = HStack(spacing: DS.Space.inner) {
            if needsReauth {
                Tag(title: "Sign in again", variant: .outline)
            } else {
                CountBadge(count, style: .large, isSelected: isCurrent)
            }
        }
        .opacity(showsParts ? 1 : 0)
        let nameView = rowName(name, nameID: nameID, scale: DS.Switcher.rowNameScale, index: index, visible: !showsParts)

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // Name on its own line; badge and count below it.
                VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                    nameView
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
                    nameView
                    Spacer(minLength: DS.Space.rowGap)
                    trailing
                }
            }
        }
        .padding(.leading, DS.Space.inner)
        .frame(maxWidth: .infinity, minHeight: DS.Switcher.rowHeight, alignment: .leading)
    }

    /// The expander: a 32 pt circle in a 44 pt target. Points down while the folders are folded away and
    /// turns to point up as they unfold, on the same spring that pushes the rows down.
    private func foldersButton(_ scope: MailboxScope, name: String) -> some View {
        let isExpanded = scope == expanded
        return Button {
            toggleFolders(scope)
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: DS.Icon.label, weight: .heavy))
                .foregroundStyle(DS.Color.ink)
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                .frame(width: DS.Size.chevronCircle, height: DS.Size.chevronCircle)
                .background(DS.Color.bg, in: Circle())
                .frame(width: DS.Size.minHit, height: DS.Switcher.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .padding(.trailing, DS.Space.s4)
        .accessibilityLabel("\(name) folders")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityHint(isExpanded ? "Double-tap to hide them." : "Double-tap to show them under \(name).")
    }

    /// A favorite folder under its mailbox: indented to the mailbox's name, 48 pt.
    private func favoriteRow(_ favorite: FavoriteFolder, index: Int, total: Int) -> some View {
        let nameID = SwitcherName.folder(favorite.folder, in: favorite.scope)
        let isCurrent = store.mailbox == favorite.selection && store.filter.accounts.isEmpty
        let info = store.folderList(for: favorite.scope).first { $0.ref == favorite.folder }
            ?? FolderInfo(ref: favorite.folder, path: favorite.folder.name, parentID: nil)
        let name = store.folderName(favorite.folder, in: favorite.scope)
        let count = store.count(of: info, in: favorite.scope)
        return Button {
            pick(favorite.selection, nameID: nameID)
        } label: {
            folderLayout(
                info, name: name, nameID: nameID, index: index, isCurrent: isCurrent, count: count,
                leading: DS.Space.inner + DS.Switcher.folderIndent, showsParts: true
            )
            .animation(partsFade(index, total: total)) { $0.opacity(isOpen ? 1 : 0) }
            .background { currentFill(isCurrent, index: index, total: total) }
            .overlay {
                folderLayout(
                    info, name: name, nameID: nameID, index: index, isCurrent: isCurrent, count: count,
                    leading: DS.Space.inner + DS.Switcher.folderIndent, showsParts: false
                )
            }
            .contentShape(.ds(DS.Radius.r22))
        }
        .buttonStyle(PressableStyle { store.prefetchFeed(favorite.selection) })
        .contextMenu {
            Button {
                withAnimation(frameAnimation) { store.toggleFavorite(favorite.folder, in: favorite.scope) }
            } label: {
                Label("Remove from favorites", pm: .pin)
            }
        }
        .animation(rowAnimation(index, total: total)) {
            $0.offset(y: rowOffset(nameID, index: index))
        }
        .zIndex(Double(total - index))
        .accessibilityLabel(folderAccessibilityLabel(name, count: count, folder: info, scope: favorite.scope))
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityFocused($focusedRow, equals: nameID)
    }

    /// The current row's `soft` fill with a hairline `primary` border (the highlight is the selection
    /// mark; rows carry no checkmark). It fades with the row's parts (C11 `accountFades`), so it's gone
    /// before the travelling name leaves the row.
    private func currentFill(_ isCurrent: Bool, index: Int, total: Int) -> some View {
        RoundedRectangle(cornerRadius: DS.Radius.r22, style: .continuous)
            .fill(isCurrent ? DS.Color.soft : .clear)
            .strokeBorder(isCurrent ? DS.Color.primary : .clear, lineWidth: DS.Border.hairline)
            .animation(partsFade(index, total: total)) { $0.opacity(isOpen ? 1 : 0) }
    }

    private func manageRow(index: Int, total: Int) -> some View {
        Button {
            dismiss()
            router.path = [.settings]
        } label: {
            HStack(spacing: DS.Space.inner) {
                PMIconView(.accounts, size: DS.Icon.label)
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

    // MARK: A mailbox's folders, unfolded under its row

    /// Roles, then (for an account) its labels as a tree and "New label". Rows step in one indent from
    /// the mailbox's badge so they read as its contents.
    private func folderBlock(_ scope: MailboxScope, index: Int, total: Int) -> some View {
        let all = store.folderList(for: scope)
        let roles = all.filter { $0.ref.role != nil }
        let labels = visibleLabels(all.filter { $0.ref.role == nil })
        let names = Set(all.map { SwitcherName.folder($0.ref, in: scope) })
        let carriesFlying = motion.flyingID.map(names.contains) ?? false
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(roles) { folder in
                folderRow(folder, scope: scope, index: index, total: total)
            }
            if let accountID = scope.accountID {
                labelsHeading(accountID: accountID, hasLabels: !labels.isEmpty, index: index, total: total)
                ForEach(labels) { folder in
                    folderRow(folder, scope: scope, index: index, total: total)
                }
                newLabelRow(accountID: accountID, index: index, total: total)
            }
        }
        // Clear of the mailbox row above, so two highlighted rows (All mail + Inbox) don't touch.
        .padding(.top, DS.Switcher.highlightGap)
        .padding(.bottom, DS.Space.rowGap)
        // Folds with its mailbox when the panel closes, unless the name landing in the title is in here.
        .animation(rowAnimation(index, total: total)) {
            $0.offset(y: isOpen || reduceMotion || carriesFlying ? 0 : collapsedOffset(index))
        }
        .task(id: scope) {
            guard isOpen else { return }
            await store.loadFolders(for: scope, maxAge: 60)
        }
    }

    /// Labels with their children hidden when the parent is folded shut.
    private func visibleLabels(_ labels: [FolderInfo]) -> [FolderInfo] {
        var hiddenParents: Set<String> = []
        return labels.filter { label in
            if let parent = label.parentID, hiddenParents.contains(parent) || collapsed.contains(parent) {
                if let id = label.ref.labelID { hiddenParents.insert(id) }
                return false
            }
            return true
        }
    }

    private func folderRow(_ folder: FolderInfo, scope: MailboxScope, index: Int, total: Int) -> some View {
        let nameID = SwitcherName.folder(folder.ref, in: scope)
        let selection = MailboxSelection(scope: scope, folder: folder.ref)
        let isCurrent = store.mailbox == selection && store.filter.accounts.isEmpty
        let count = store.count(of: folder, in: scope)
        let hasChildren = folder.ref.labelID.map { id in store.folderList(for: scope).contains { $0.parentID == id } } ?? false
        let leading = DS.Space.inner + CGFloat(folder.depth + 1) * DS.Switcher.folderIndent
        return HStack(spacing: 0) {
            Button {
                // Inbox shows the mailbox's own name in the title, so its row name doesn't travel.
                pick(selection, nameID: folder.ref == .inbox ? nil : nameID)
            } label: {
                folderLayout(folder, name: folder.name, nameID: nameID, index: index, isCurrent: isCurrent, count: count, leading: leading, showsParts: true)
                    .animation(partsFade(index, total: total)) { $0.opacity(isOpen ? 1 : 0) }
                    .overlay {
                        folderLayout(folder, name: folder.name, nameID: nameID, index: index, isCurrent: isCurrent, count: count, leading: leading, showsParts: false)
                    }
                    .contentShape(.ds(DS.Radius.r22))
            }
            // Touch-down starts loading the folder, so it's there when the panel has folded away.
            .buttonStyle(PressableStyle { store.prefetchFeed(selection) })
            .contextMenu { folderMenu(folder, scope: scope) }
            .accessibilityLabel(folderAccessibilityLabel(folder.name, count: count, folder: folder, scope: scope))
            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
            .accessibilityFocused($focusedRow, equals: nameID)

            if hasChildren, let id = folder.ref.labelID {
                collapseButton(id: id, name: folder.name)
                    .animation(partsFade(index, total: total)) { $0.opacity(isOpen ? 1 : 0) }
            }
        }
        .background { currentFill(isCurrent, index: index, total: total) }
        .transition(RevealTransition(reduceMotion: reduceMotion))
    }

    /// Icon, name, check and count; 48 pt. `leading` steps nested labels in.
    private func folderLayout(
        _ folder: FolderInfo, name: String, nameID: String, index: Int,
        isCurrent: Bool, count: Int?, leading: CGFloat, showsParts: Bool
    ) -> some View {
        HStack(spacing: DS.Space.inner) {
            // The current folder's icon is duotone (B3: the switcher's selected item).
            GlyphView(folder.ref.icon, size: DS.Icon.small, pmSize: DS.Icon.rowIcon, style: isCurrent ? .duotone : .line)
                .foregroundStyle(isCurrent ? DS.Color.softInk : DS.Color.muted)
                .frame(width: DS.Size.avatarSettings)
                .opacity(showsParts ? 1 : 0)
            rowName(name, nameID: nameID, scale: DS.Switcher.folderNameScale, index: index, visible: !showsParts)
            Spacer(minLength: DS.Space.rowGap)
            HStack(spacing: DS.Space.inner) {
                if let count {
                    CountBadge(count, isSelected: isCurrent)
                }
            }
            .opacity(showsParts ? 1 : 0)
        }
        .padding(.leading, leading)
        .padding(.trailing, DS.Space.inner)
        .frame(maxWidth: .infinity, minHeight: DS.Switcher.folderRowHeight, alignment: .leading)
    }

    private func collapseButton(id: String, name: String) -> some View {
        let isCollapsed = collapsed.contains(id)
        return Button {
            hapticTick += 1
            expand {
                if isCollapsed { collapsed.remove(id) } else { collapsed.insert(id) }
            }
        } label: {
            // Same expander as a mailbox's: down while folded, up while open.
            Image(systemName: "chevron.down")
                .font(.system(size: DS.Icon.label, weight: .heavy))
                .foregroundStyle(DS.Color.ink)
                .rotationEffect(.degrees(isCollapsed ? 0 : 180))
                .frame(width: DS.Size.chevronCircle, height: DS.Size.chevronCircle)
                .background(DS.Color.bg, in: Circle())
                .frame(width: DS.Size.minHit, height: DS.Switcher.folderRowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .padding(.trailing, DS.Space.s4)
        .accessibilityLabel("Labels in \(name)")
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
    }

    @ViewBuilder
    private func folderMenu(_ folder: FolderInfo, scope: MailboxScope) -> some View {
        if folder.ref != .inbox {
            let isFavorite = store.isFavorite(folder.ref, in: scope)
            Button {
                store.toggleFavorite(folder.ref, in: scope)
                toasts.show(isFavorite ? "Removed from favorites" : "Added to favorites")
            } label: {
                Label(isFavorite ? "Remove from favorites" : "Add to favorites", pm: .pin)
            }
        }
        if let accountID = scope.accountID, folder.ref.labelID != nil {
            Button("New \(noun(accountID)) inside", systemImage: "plus") { startEdit(.create(accountID: accountID, parent: folder)) }
            Button { startEdit(.rename(accountID: accountID, folder: folder)) } label: { Label("Rename", pm: .compose) }
            Button(role: .destructive) { deleting = (folder, accountID) } label: { Label("Delete \(noun(accountID))", pm: .delete) }
        }
    }

    @ViewBuilder
    private func labelsHeading(accountID: String, hasLabels: Bool, index: Int, total: Int) -> some View {
        Group {
            if let error = store.folderErrors[accountID], store.folders[accountID] == nil {
                Button {
                    Task { await store.loadFolders(for: .account(accountID)) }
                } label: {
                    HStack(spacing: DS.Space.rowGap) {
                        Text(error).foregroundStyle(DS.Color.muted)
                        Text("Try again").foregroundStyle(DS.Color.link)
                    }
                    .textStyle(DS.TextStyle.label.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: DS.Size.minHit, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if store.folders[accountID] == nil {
                // Label rows' shapes while they load (C12: skeletons, not spinners).
                VStack(alignment: .leading, spacing: 0) {
                    GroupLabel(title: LocalizedStringKey(noun(accountID).capitalized + "s"))
                        .frame(minHeight: DS.Size.minHit, alignment: .bottomLeading)
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: DS.Space.inner) {
                            Circle()
                                .fill(DS.Color.sunken)
                                .frame(width: DS.Icon.small, height: DS.Icon.small)
                                .frame(width: DS.Size.avatarSettings)
                            Capsule()
                                .fill(DS.Color.sunken)
                                .frame(width: row == 1 ? 72 : 112, height: 14)
                        }
                        .frame(minHeight: DS.Switcher.folderRowHeight)
                    }
                }
                .shimmer()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading \(noun(accountID))s")
            } else if hasLabels {
                GroupLabel(title: LocalizedStringKey(noun(accountID).capitalized + "s"))
                    .frame(minHeight: DS.Size.minHit, alignment: .bottomLeading)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .padding(.leading, DS.Switcher.folderIndent)
        .padding(.horizontal, DS.Space.inner)
        .padding(.top, DS.Switcher.manageGap)
        .animation(partsFade(index, total: total)) { $0.opacity(isOpen ? 1 : 0) }
    }

    private func newLabelRow(accountID: String, index: Int, total: Int) -> some View {
        Button {
            startEdit(.create(accountID: accountID, parent: nil))
        } label: {
            HStack(spacing: DS.Space.inner) {
                Image(systemName: "plus")
                    .font(.system(size: DS.Icon.label, weight: .semibold))
                    .frame(width: DS.Size.avatarSettings)
                Text("New \(noun(accountID))")
                    .textStyle(DS.TextStyle.body.weight(.extraBold))
            }
            .foregroundStyle(DS.Color.link)
            .padding(.leading, DS.Switcher.folderIndent)
            .padding(.horizontal, DS.Space.inner)
            .frame(maxWidth: .infinity, minHeight: DS.Switcher.manageRowHeight, alignment: .leading)
            .contentShape(.ds(DS.Radius.r22))
        }
        .buttonStyle(PressableStyle())
        .disabled(store.folders[accountID] == nil)
        .animation(partsFade(index, total: total)) { $0.opacity(isOpen ? 1 : 0) }
    }

    private func folderAccessibilityLabel(_ name: String, count: Int?, folder: FolderInfo, scope: MailboxScope) -> String {
        var label = scope == .all && folder.ref.role != nil ? "\(name), all accounts" : name
        if let count {
            label += folder.ref.countStyle == .total ? ", \(count)" : ", \(count) unread"
        }
        return label
    }

    // MARK: Names

    /// A row's name: the title's Text at `scale`. Present only while open, so it pairs with the title.
    private func rowName(_ text: String, nameID: String, scale: CGFloat, index: Int, visible: Bool) -> some View {
        ZStack(alignment: .leading) {
            MorphName(text: text, scale: scale).hidden()
            if visible && isOpen {
                MorphName(text: text, scale: scale, matchID: nameID, namespace: reduceMotion ? nil : namespace)
                    // Opening: names that don't travel fade in once their row has slid clear of row 1.
                    // Closing: every name stays alive for the whole morph, so the travelling one lands on
                    // the title in the top layer.
                    .transition(
                        AsymmetricTransition(
                            insertion: RowNameTransition(nameID: nameID, motion: motion).animation(nameFadeIn(index)),
                            removal: KeepTransition().animation(DS.Motion.accountMorph)
                        )
                    )
            }
        }
        // Closing: the names that stay behind fade with their row. This sits on the container, which
        // persists, because a leaving view is frozen and wouldn't pick up a new opacity itself.
        .animation(partsFade(index, total: 0)) {
            $0.opacity(isOpen || nameID == motion.flyingID ? 1 : 0)
        }
    }

    // MARK: Row motion

    /// Rows start at row 1's position, 12 pt higher, and slide down into their slots (top to bottom,
    /// 30 ms apart); closing reverses it bottom to top, 20 ms apart.
    private func rowAnimation(_ index: Int, total: Int) -> Animation {
        if reduceMotion { return DS.Motion.reduced }
        return isOpen
            ? DS.Motion.accountMorph.delay(Double(index) * DS.Motion.openStagger)
            : DS.Motion.accountMorph.delay(Double(max(total - 1 - index, 0)) * DS.Motion.closeStagger)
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

    private func rowOffset(_ nameID: String, index: Int) -> CGFloat {
        // The travelling row stays put, so its name lands exactly on the title.
        if isOpen || reduceMotion || nameID == motion.flyingID { return 0 }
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
            router.openSwitcher(selection: store.mailbox, scope: store.currentScope, reduceMotion: reduceMotion)
        }
    }

    private func dismiss() {
        router.closeSwitcher(reduceMotion: reduceMotion)
    }

    /// VoiceOver escape: fold the open mailbox first, then close.
    private func escape() {
        if let expanded {
            toggleFolders(expanded)
        } else {
            dismiss()
        }
    }

    /// Unfolds a mailbox's folders under its row (folding any other), or folds them away.
    private func toggleFolders(_ scope: MailboxScope) {
        hapticTick += 1
        let opening = scope != expanded
        expand {
            router.switcherPage = opening ? .folders(scope) : .mailboxes
        }
        guard opening else { return }
        AccessibilityNotification.Announcement("\(store.name(of: scope)) folders").post()
        Task { await store.loadFolders(for: scope, maxAge: 60) }
    }

    /// Picks a mailbox or folder. `nameID` is the row name that flies into the title (nil cross-fades,
    /// when the title will show different text than the row, e.g. Inbox → "Gmail").
    private func pick(_ selection: MailboxSelection, nameID: String?) {
        hapticTick += 1
        guard selection != store.mailbox || !store.filter.accounts.isEmpty else {
            dismiss()
            return
        }
        let from = store.order(of: store.currentScope)
        let to = store.order(of: selection.scope)
        let sameScope = selection.scope == store.mailbox.scope
        let folderOrder = { (ref: FolderRef) in ref.role.flatMap { FolderRole.allCases.firstIndex(of: $0) } ?? FolderRole.allCases.count }
        let forward = sameScope ? folderOrder(selection.folder) >= folderOrder(store.mailbox.folder) : to >= from
        onSwitch(forward ? 1 : -1)
        router.closeSwitcher(flying: nameID, reduceMotion: reduceMotion) {
            store.select(selection)
        }
    }

    /// Swipe on the title: next (+1) or previous (−1) mailbox, no dropdown. A system folder carries
    /// over (Sent → the next mailbox's Sent); a label falls back to the next mailbox's inbox.
    private func cycle(by step: Int) {
        let all = store.scopes
        guard all.count > 1 else { return }
        let current = store.order(of: store.currentScope ?? store.mailbox.scope)
        let next = all[(current + step + all.count) % all.count]
        let folder = store.mailbox.folder.role != nil ? store.mailbox.folder : .inbox
        let direction: CGFloat = step > 0 ? 1 : -1
        hapticTick += 1
        motion.title = .slide(direction: direction)
        motion.reduceMotion = reduceMotion
        onSwitch(direction)
        withAnimation(reduceMotion ? DS.Motion.reduced : DS.Motion.accountMorph) {
            store.select(MailboxSelection(scope: next, folder: folder))
        }
    }

    // MARK: Label editing

    private enum FolderEdit {
        case create(accountID: String, parent: FolderInfo?)
        case rename(accountID: String, folder: FolderInfo)

        var accountID: String {
            switch self {
            case let .create(accountID, _), let .rename(accountID, _): accountID
            }
        }

        func title(_ kind: AccountKind) -> String {
            switch self {
            case let .create(_, parent): parent.map { "New \(kind.folderNoun) in \($0.name)" } ?? "New \(kind.folderNoun)"
            case .rename: "Rename \(kind.folderNoun)"
            }
        }

        var confirm: String {
            switch self {
            case .create: "Create"
            case .rename: "Rename"
            }
        }

        func message(_ kind: AccountKind) -> String {
            switch self {
            case .create: kind == .gmail ? "Labels are folders in Gmail. Mail can have more than one." : ""
            case let .rename(_, folder): "\(kind.folderNoun.capitalized)s inside “\(folder.name)” move with it."
            }
        }
    }

    /// The account's kind, for its wording (Gmail labels, Outlook and iCloud folders).
    private func kind(of accountID: String?) -> AccountKind {
        accountID.flatMap { store.account(id: $0)?.kind } ?? .gmail
    }

    private func noun(_ accountID: String?) -> String {
        kind(of: accountID).folderNoun
    }

    private func deleteMessage(_ kind: AccountKind) -> String {
        switch kind {
        case .outlook: "Outlook moves it, the folders inside it and their mail to Deleted Items."
        case .icloud: "iCloud only deletes an empty folder. Move its mail out first."
        default: "Its mail stays in your other folders. Labels inside it stay too."
        }
    }

    private var editBinding: Binding<Bool> {
        Binding(get: { edit != nil }, set: { if !$0 { edit = nil } })
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private func startEdit(_ newEdit: FolderEdit) {
        if case let .rename(_, folder) = newEdit { editText = folder.name } else { editText = "" }
        edit = newEdit
    }

    private func commitEdit() async {
        guard let current = edit else { return }
        let name = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        edit = nil
        guard !name.isEmpty else { return }
        let error: String?
        let done: String
        switch current {
        case let .create(accountID, parent):
            error = await store.createLabel(name, in: accountID, parent: parent)
            done = "Created \(name)"
            if let parentID = parent?.ref.labelID { collapsed.remove(parentID) }
        case let .rename(accountID, folder):
            error = await store.renameLabel(folder, to: name, in: accountID)
            done = "Renamed to \(name)"
        }
        report(error, done: done)
    }

    private func commitDelete() async {
        guard let deleting else { return }
        let (folder, accountID) = (deleting.folder, deleting.accountID)
        self.deleting = nil
        let error = await store.deleteLabel(folder, in: accountID)
        report(error, done: "Deleted \(folder.name)")
    }

    private func report(_ error: String?, done: String) {
        if let error {
            toasts.showError(error)
        } else {
            toasts.show(done)
        }
    }
}

// MARK: - Morphing name

/// A mailbox or folder name, always the title's 40 pt Archivo Black Text. `scale` sets its layout size
/// (1 in the title, 0.6 in mailbox rows, 0.45 in folder rows). The visible text scales to fill whatever
/// frame it's given, so when matched geometry interpolates the frame between title and row, the text
/// scales smoothly instead of swapping fonts.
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
            .fixedSize()
            .modifier(PageTitleLine())
    }
}

/// Sizes itself to its single subview's natural size × `scale`, never wider than offered (long label
/// names clip at the row's edge instead of pushing the count off).
private struct ScaledSizeLayout: Layout {
    var scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let natural = subviews.first?.sizeThatFits(.unspecified) else { return .zero }
        let width = natural.width * scale
        return CGSize(width: min(width, proposal.width ?? width), height: natural.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .unspecified)
    }
}

/// Draws `label` at its natural size scaled (aspect kept, top-leading) to fill the frame's height,
/// clipped to its width.
private struct FillScaler<Label: View>: View {
    let label: Label

    var body: some View {
        GeometryReader { frame in
            label.hidden().overlay(alignment: .topLeading) {
                GeometryReader { natural in
                    label.scaleEffect(
                        natural.size.height > 0 ? frame.size.height / natural.size.height : 1,
                        anchor: .topLeading
                    )
                }
            }
        }
        .clipped()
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

/// The title name: invisible hand-off when morphing (the travelling copy is drawn on top), a 24 pt
/// horizontal slide when cycling, a cross-fade when nothing travels or under Reduce Motion.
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
    let nameID: String
    let motion: SwitcherMotion

    func body(content: Content, phase: TransitionPhase) -> some View {
        let travels = !motion.reduceMotion && motion.flyingID == nameID
        content.opacity(phase.isIdentity || travels ? 1 : 0)
    }
}

/// A mailbox's folders (and a label's children) unfolding: revealed from the top edge down, so the
/// reveal's leading edge travels with the rows being pushed below it; folding reverses it. Reduce
/// Motion cross-fades.
private struct RevealTransition: Transition {
    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity || !reduceMotion ? 1 : 0)
            .offset(y: phase.isIdentity || reduceMotion ? 0 : -DS.Switcher.rowSlide)
            .mask(alignment: .top) {
                Rectangle()
                    .scaleEffect(x: 1, y: phase.isIdentity || reduceMotion ? 1 : 0, anchor: .top)
                    // Room for the row fill's rounded corners and the slide.
                    .padding(.top, -DS.Switcher.rowSlide)
            }
    }
}

// MARK: - Previews

private struct SwitcherPreview: View {
    var startsOpen = false
    var page = SwitcherPage.mailboxes
    var animatesSlowly = false

    @State private var store = MailStore()
    @State private var router = Router()
    @State private var undo = UndoCenter()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                VStack(alignment: .leading, spacing: DS.Space.tight) {
                    Text("\(store.visibleUnreadCount) unread · Mon, Dec 7")
                        .textStyle(.label)
                        .foregroundStyle(DS.Color.muted)
                    AccountSwitcher(maxPanelHeight: 640)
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
            store.favorites = [FavoriteFolder(scope: .account("gmail"), folder: .role(.sent))]
            if startsOpen {
                router.switcherAnchor = store.currentScope
                router.switcherPage = page
                router.showSwitcher = true
            }
        }
        .task {
            await store.loadFolders(for: .all)
            guard animatesSlowly else { return }
            // Mid-transition: open with a deliberately slow spring so the canvas catches the morph.
            router.switcherMotion.title = .morph
            router.switcherMotion.flyingID = SwitcherName.title(store.mailbox, scope: store.currentScope)
            router.switcherAnchor = store.currentScope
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

#Preview("Folders") {
    let _ = DS.Font.registerFonts()
    SwitcherPreview(startsOpen: true, page: .folders(.account("gmail")))
}

#Preview("Mid-transition") {
    let _ = DS.Font.registerFonts()
    SwitcherPreview(animatesSlowly: true)
}

#Preview("Folders, night") {
    let _ = DS.Font.registerFonts()
    SwitcherPreview(startsOpen: true, page: .folders(.account("gmail")))
        .preferredColorScheme(.dark)
}
