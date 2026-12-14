import SwiftUI

extension EnvironmentValues {
    /// The folder a message list shows; decides what Archive, Delete and Move mean (C4.2).
    @Entry var mailFolder: FolderRef = .inbox
}

/// A message row with every C4 interaction: tap, avatar tap to select, swipe pills,
/// long-press preview menu and matching VoiceOver custom actions.
struct MailListRow: View {
    let mail: Mail
    /// The list the row sits in, so the Message view can page through it.
    let context: [String]
    /// Inbox supports multi-select; other lists (Ask results, Later) don't.
    var allowsSelection = false

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mailFolder) private var folder
    @AppStorage(Prefs.swipeLeft) private var swipeLeft = SwipeAction.defaultLeft
    @AppStorage(Prefs.swipeRight) private var swipeRight = SwipeAction.defaultRight
    @AppStorage(Prefs.swipeLeftShort) private var swipeLeftShort = SwipeAction.defaultLeftShort
    @AppStorage(Prefs.swipeLeftShort2) private var swipeLeftShort2 = SwipeAction.defaultLeftShort2
    @AppStorage(Prefs.swipeRightShort) private var swipeRightShort = SwipeAction.defaultRightShort

    private var actions: MailActions {
        MailActions(store: store, undo: undo, router: router, reduceMotion: reduceMotion, folder: folder)
    }

    /// Sent and Drafts name who it's to.
    private var showsRecipient: Bool {
        folder == .role(.sent) || folder == .role(.drafts)
    }

    /// This row's slice of the selection and the open swipe, so other rows' taps don't redraw it.
    private var rowState: Router.RowState { router.row(mail.id) }

    private var isSelected: Bool { rowState.isSelected }

    var body: some View {
        let state = rowState
        SwipeRow(
            id: mail.id,
            leading: leadingActions.compactMap(pill),
            trailing: trailingActions.compactMap(pill),
            isOpen: Binding(get: { state.isSwipeOpen }, set: { [router, id = mail.id] in router.setSwipeOpen($0, for: id) }),
            isEnabled: !router.isSelecting
        ) {
            rowButton
        }
    }

    // MARK: Row

    private var rowButton: some View {
        Button(action: tap) {
            MessageRow(message: mail.rowData(accountName: store.accountName(id: mail.accountID), showsRecipient: showsRecipient), isSelected: isSelected)
        }
        .buttonStyle(PressableStyle(scale: 0.98) { store.sync?.prefetchBody(mail.id, urgent: true) })
        // Prefetch before the tap: the body downloads while the row is on screen.
        .onAppear { store.sync?.prefetchBody(mail.id) }
        .overlay(alignment: .topLeading) {
            if allowsSelection { avatarHitArea }
        }
        .contentShape(.contextMenuPreview, .ds(DS.Radius.r24))
        .contextMenu {
            menu
        } preview: {
            MailPreviewCard(mail: mail)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(router.isSelecting ? "Double-tap to toggle selection" : "")
        .modifier(SwipeAccessibilityActions(
            actions: accessibilityOrder.compactMap(pill),
            select: allowsSelection && !router.isSelecting ? { select() } : nil
        ))
    }

    /// Tapping the avatar selects the row (C4.1); it sits over the avatar, above the row button.
    private var avatarHitArea: some View {
        Color.clear
            .frame(width: DS.Size.avatarRow, height: DS.Size.avatarRow)
            .contentShape(Circle())
            .onTapGesture { select() }
            .padding(.vertical, DS.Space.rowPadV)
            .padding(.horizontal, DS.Space.rowPadH)
            .accessibilityHidden(true)
    }

    private func tap() {
        if router.isSelecting {
            withAnimation(DS.Motion.quick) { router.toggleSelection(mail.id) }
        } else {
            // TODO(spec): drafts open read-only until editing drafts is specified (C7).
            router.openMessage(mail.id, in: context, folder: folder)
        }
    }

    private func select() {
        guard allowsSelection else { return }
        withAnimation(DS.Motion.quick) {
            if router.isSelecting {
                router.toggleSelection(mail.id)
            } else {
                router.beginSelection(with: mail.id)
            }
        }
    }

    // MARK: Swipe slots (C4.2)

    /// Right swipe reveals Read/Unread + Pin by default; the first (outermost) runs on a full swipe.
    private var leadingActions: [SwipeAction] {
        unique([swipeRight, swipeRightShort])
    }

    /// Left swipe reveals Archive + Snooze + Move by default, listed from the edge inward.
    /// On screen the outermost (full-swipe) action sits at the right edge.
    private var trailingActions: [SwipeAction] {
        unique([swipeLeft, swipeLeftShort, swipeLeftShort2]).reversed()
    }

    /// VoiceOver order follows the slots: right swipe first, then left swipe from the outside in (C14).
    private var accessibilityOrder: [SwipeAction] {
        unique(leadingActions + trailingActions.reversed())
    }

    private func unique(_ list: [SwipeAction]) -> [SwipeAction] {
        var seen = Set<SwipeAction>()
        return list.filter { seen.insert($0).inserted }
    }

    /// The slot as this folder means it (Archive → Restore in Trash), or nil when it doesn't apply here.
    private func pill(_ action: SwipeAction) -> SwipePill? {
        var title = action.label(for: mail)
        var icon = action.icon(for: mail)
        var removesRow = action.removesRow
        switch action {
        case .archive, .delete:
            guard let resolved = action == .archive ? folder.archiveAction(for: mail) : folder.deleteAction(for: mail) else { return nil }
            title = resolved.title
            icon = resolved.icon
            removesRow = resolved.leavesList
        case .unsubscribe:
            if !mail.hasListUnsubscribe || folder != .inbox { return nil }
        case .snooze:
            if !folder.allowsSnooze { return nil }
        case .toggleRead, .pin, .move:
            break
        }
        return SwipePill(
            id: action.rawValue, title: title, icon: icon,
            fill: action.fill, foreground: action.textColor, removesRow: removesRow
        ) { [actions, mail] in
            actions.perform(action, on: mail)
        }
    }

    // MARK: Long-press menu (C4.3)

    private var menu: some View {
        MailActionsMenu(mail: mail, context: context, onSelect: allowsSelection ? { select() } : nil)
    }
}

// MARK: - Snooze menu

/// Later today / Tomorrow / This weekend / Next week / Pick… (C4.3), with the time each one lands.
struct SnoozeMenu: View {
    let snooze: (Date) -> Void
    let pick: () -> Void

    var body: some View {
        Menu {
            ForEach(SnoozeOption.available(), id: \.option) { item in
                Button {
                    snooze(item.date)
                } label: {
                    Label(item.option.title, glyph: item.option.icon)
                    Text(SnoozeOption.label(for: item.date))
                }
            }
            Button("Pick…", systemImage: "calendar.badge.clock", action: pick)
        } label: {
            Label(SwipeAction.snooze.label, glyph: SwipeAction.snooze.icon)
        }
    }
}

/// Adds one VoiceOver custom action per swipe slot, in slot order (C14).
private struct SwipeAccessibilityActions: ViewModifier {
    let actions: [SwipePill]
    var select: (() -> Void)?

    func body(content: Content) -> some View {
        content.accessibilityActions {
            ForEach(actions) { pill in
                Button(pill.title, action: pill.action)
            }
            if let select {
                Button("Select", action: select)
            }
        }
    }
}

// MARK: - Preview card

/// Long-press preview: sender, subject, the AI summary and the first ~10 lines of the email (C4.3).
struct MailPreviewCard: View {
    let mail: Mail

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.inner) {
            HStack(spacing: DS.Space.inner) {
                Avatar(initials: mail.initials, email: mail.fromEmail)
                VStack(alignment: .leading, spacing: 0) {
                    MailRowHeading(sender: mail.fromName, time: mail.timeLabel, unread: mail.isUnread)
                    Text(mail.fromEmail)
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                        .lineLimit(1)
                        .frame(minHeight: DS.MailRow.lineHeight)
                }
            }
            Text(mail.subject)
                .textStyle(.cardTitle)
                .lineLimit(2)
            if let summary = mail.summary {
                HStack(alignment: .top, spacing: DS.Space.rowGap) {
                    PMIconView(.sparkle, size: DS.Icon.label)
                    Text(summary)
                        .textStyle(DS.TextStyle.caption.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(DS.Color.softInk)
                .padding(DS.Space.inner)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.Color.soft, in: .ds(DS.Radius.r22))
            }
            Text(mail.body.joined(separator: "\n\n"))
                .textStyle(.caption)
                .lineLimit(10)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(DS.Color.ink)
        .padding(DS.Space.cardPadAnswer)
        .frame(width: DS.Size.previewWidth, alignment: .leading)
        .background(DS.Color.card)
    }
}

// MARK: - Skeleton row

/// A loading message row (C12 "loading (skeleton rows)"): MessageRow's exact layout, with the same text
/// styles redacted to placeholder bars, so rows land in place with no jump at any text size.
struct SkeletonMailRow: View {
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.inner) {
            Circle()
                .fill(DS.Color.sunken)
                .frame(width: DS.Size.avatarRow, height: DS.Size.avatarRow)
            VStack(alignment: .leading, spacing: 0) {
                MailRowHeading(sender: "Sender name", time: "9:41 AM")
                Text("A subject line for the email").textStyle(.label)
                    .lineLimit(type.isAccessibilitySize ? 2 : 1)
                    .frame(minHeight: DS.MailRow.lineHeight)
                Text("The first line of what the email says, cut short").textStyle(.caption)
                    .frame(minHeight: DS.MailRow.lineHeight)
                let tags = type.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.tagGap))
                    : AnyLayout(HStackLayout(spacing: DS.Space.tagGap))
                tags {
                    Tag(title: "Category", variant: .card)
                    Tag(title: "Account", variant: .outline)
                }
                .padding(.top, DS.Space.s8)
            }
            .lineLimit(1)
            .foregroundStyle(DS.Color.muted)
            .redacted(reason: .placeholder)
        }
        .padding(.vertical, DS.Space.rowPadV)
        .padding(.horizontal, DS.Space.rowPadH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Color.card, in: .ds(DS.Radius.r24))
        .shimmer()
        .accessibilityHidden(true)
    }
}
