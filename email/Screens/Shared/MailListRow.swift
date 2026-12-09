import SwiftUI

extension EnvironmentValues {
    /// Namespace for the row → Message zoom transition (C4.1). Set by RootView.
    @Entry var zoomNamespace: Namespace.ID?
}

/// A message row with every C4 interaction: tap, avatar tap to select, swipe pills,
/// long-press preview menu and matching VoiceOver custom actions.
struct MailListRow: View {
    let mail: Mail
    /// The list the row sits in, so the Message view can page through it.
    let context: [String]
    /// Inbox supports multi-select; other lists (Ask results, Later) don't.
    var allowsSelection = false
    /// Prefix for the zoom transition ID, unique per list. Nil uses the standard push.
    var zoomPrefix: String?

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.zoomNamespace) private var zoomNamespace
    @AppStorage(Prefs.swipeLeft) private var swipeLeft = SwipeAction.defaultLeft
    @AppStorage(Prefs.swipeRight) private var swipeRight = SwipeAction.defaultRight
    @AppStorage(Prefs.swipeLeftShort) private var swipeLeftShort = SwipeAction.defaultLeftShort
    @AppStorage(Prefs.swipeLeftShort2) private var swipeLeftShort2 = SwipeAction.defaultLeftShort2
    @AppStorage(Prefs.swipeRightShort) private var swipeRightShort = SwipeAction.defaultRightShort

    private var actions: MailActions {
        MailActions(store: store, undo: undo, router: router, reduceMotion: reduceMotion)
    }

    private var isSelected: Bool { router.selectedIDs.contains(mail.id) }
    private var zoomID: String? { zoomPrefix.map { "\($0)-\(mail.id)" } }

    var body: some View {
        @Bindable var router = router

        SwipeRow(
            id: mail.id,
            leading: leadingActions.compactMap(pill),
            trailing: trailingActions.compactMap(pill),
            openID: $router.openSwipeID,
            isEnabled: !router.isSelecting
        ) {
            rowButton
        }
    }

    // MARK: Row

    private var rowButton: some View {
        Button(action: tap) {
            MessageRow(message: mail.rowData, isSelected: isSelected)
                .modifier(ZoomSource(id: zoomID, namespace: zoomNamespace))
        }
        .buttonStyle(PressableStyle(scale: 0.98))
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
            router.openMessage(mail.id, in: context, zoomSource: zoomID)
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

    private func pill(_ action: SwipeAction) -> SwipePill? {
        if action == .unsubscribe && !mail.hasListUnsubscribe { return nil }
        return SwipePill(
            id: action.rawValue, title: action.label(for: mail), systemImage: action.icon(for: mail),
            fill: action.fill, foreground: action.textColor, removesRow: action.removesRow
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
        Menu(SwipeAction.snooze.label, systemImage: SwipeAction.snooze.icon) {
            ForEach(SnoozeOption.available(), id: \.option) { item in
                Button {
                    snooze(item.date)
                } label: {
                    Label(item.option.title, systemImage: item.option.systemImage)
                    Text(SnoozeOption.label(for: item.date))
                }
            }
            Button("Pick…", systemImage: "calendar.badge.clock", action: pick)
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

/// Marks the row card as the source of the zoom transition when a namespace is available.
private struct ZoomSource: ViewModifier {
    let id: String?
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let id, let namespace {
            content.matchedTransitionSource(id: id, in: namespace) { source in
                source.clipShape(.ds(DS.Radius.r24))
            }
        } else {
            content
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
                    Text(mail.fromName)
                        .textStyle(.bodyStrong)
                        .lineLimit(1)
                    Text(mail.fromEmail)
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: DS.Space.rowGap)
                Text(mail.timeLabel)
                    .textStyle(DS.TextStyle.caption.weight(.semibold))
                    .foregroundStyle(DS.Color.muted)
            }
            Text(mail.subject)
                .textStyle(.cardTitle)
                .lineLimit(2)
            if let summary = mail.summary {
                HStack(alignment: .top, spacing: DS.Space.rowGap) {
                    Image(systemName: "sparkles")
                        .font(.system(size: DS.Icon.label, weight: .semibold))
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
