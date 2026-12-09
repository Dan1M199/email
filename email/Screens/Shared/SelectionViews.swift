import SwiftUI

// MARK: - Selection bar (C4.4)

/// Replaces the tab bar while selecting: Archive · Delete · Read · Move · More.
struct SelectionBar: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var actions: MailActions {
        MailActions(store: store, undo: undo, router: router, reduceMotion: reduceMotion)
    }

    /// Selected IDs in list order, skipping anything removed meanwhile.
    private var ids: [String] {
        store.mails.map(\.id).filter(router.selectedIDs.contains)
    }

    var body: some View {
        let ids = ids
        let selected = ids.compactMap(store.mail(id:))
        let anyUnread = selected.contains(where: \.isUnread)
        let allPinned = !selected.isEmpty && selected.allSatisfy(\.isPinned)

        HStack(spacing: 0) {
            item("Archive", systemImage: "archivebox") { actions.archive(ids) }
            item("Delete", systemImage: "trash") { actions.delete(ids) }
            item(anyUnread ? "Read" : "Unread", systemImage: anyUnread ? "envelope.open" : "envelope.badge") {
                actions.setUnread(ids, !anyUnread)
            }
            item("Move", systemImage: "folder") { router.moveRequest = ids }
            Menu {
                Button(allPinned ? "Unpin" : "Pin", systemImage: allPinned ? "pin.slash" : "pin") {
                    actions.setPinned(ids, !allPinned)
                }
                SnoozeMenu { date in
                    actions.snooze(ids, until: date)
                } pick: {
                    router.snoozeRequest = ids
                }
            } label: {
                itemLabel("More", systemImage: "ellipsis")
            }
            .buttonStyle(PressableStyle())
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: DS.Size.barItem)
        .background(DS.Color.card, in: Capsule())
        .overlay { Capsule().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
        .padding(.horizontal, DS.Space.rowPadH)
        .disabled(ids.isEmpty)
        .opacity(ids.isEmpty ? 0.5 : 1)
        .animation(DS.Motion.quick, value: ids.isEmpty)
    }

    private func item(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            itemLabel(title, systemImage: systemImage)
        }
        .buttonStyle(PressableStyle())
        .frame(maxWidth: .infinity)
    }

    private func itemLabel(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: systemImage)
                .font(.system(size: DS.Icon.small, weight: .semibold))
            Text(title)
                .textStyle(.micro)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(DS.Color.ink)
        .frame(maxWidth: .infinity, minHeight: DS.Size.tabItem)
        .contentShape(Rectangle())
    }
}

// MARK: - Move sheet

/// Destination picker for Move (swipe pill, selection bar). Long-press uses an inline submenu instead.
struct MoveSheet: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Phase: Equatable {
        case loading
        case loaded([MailLabel])
        case failed(String)
    }

    @State private var phase = Phase.loading

    var body: some View {
        let ids = router.moveRequest
        VStack(alignment: .leading, spacing: DS.Space.stack) {
            SheetHeader(title: ids.count > 1 ? "Move \(ids.count) emails" : "Move to") { EmptyView() }
            content(ids)
        }
        .padding(EdgeInsets(top: DS.Space.inner, leading: DS.Space.screenH, bottom: DS.Space.screenH, trailing: DS.Space.screenH))
        .task(id: ids) { await load(ids) }
    }

    @ViewBuilder
    private func content(_ ids: [String]) -> some View {
        switch phase {
        case .loading:
            ProgressView()
                .tint(DS.Color.muted)
                .frame(maxWidth: .infinity, minHeight: DS.Size.buttonL)
                .accessibilityLabel("Loading labels")
        case let .failed(message):
            Text(message)
                .textStyle(.label)
                .foregroundStyle(DS.Color.muted)
                .padding(.horizontal, 6)
        case let .loaded(labels) where labels.isEmpty:
            Text("This account has no labels yet. Make one in Gmail to move mail into it.")
                .textStyle(.label)
                .foregroundStyle(DS.Color.muted)
                .padding(.horizontal, 6)
        case let .loaded(labels):
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(labels) { label in
                        SettingsRow(title: LocalizedStringKey(label.name), showsChevron: false) {
                            router.moveRequest = []
                            MailActions(store: store, undo: undo, router: router, reduceMotion: reduceMotion)
                                .move(ids, to: label)
                        } leading: {
                            Image(systemName: "folder")
                                .font(.system(size: DS.Icon.button, weight: .semibold))
                                .foregroundStyle(DS.Color.muted)
                                .frame(width: DS.Size.avatarSettings, height: DS.Size.avatarSettings)
                        }
                    }
                }
                .padding(6)
                .background(DS.Color.card, in: .ds(DS.Radius.r28))
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 420)
        }
    }

    private func load(_ ids: [String]) async {
        guard let sync = store.sync else {
            phase = .loaded(MailFolder.preview)
            return
        }
        let accountIDs = Set(ids.compactMap { store.mail(id: $0)?.accountID })
        // TODO(spec): M4 — moving mail from several accounts at once needs a per-account picker.
        guard accountIDs.count == 1, let accountID = accountIDs.first else {
            phase = .failed("Pick emails from one account to move them together.")
            return
        }
        do {
            phase = .loaded(try await sync.labels(accountID: accountID))
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}

// MARK: - Snooze sheet

/// Snooze presets plus "Pick a date and time" (swipe pill, Pick… in the long-press menu).
struct SnoozeSheet: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var picked = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
                .scrollIndicators(.hidden)
        }
    }

    private var content: some View {
        let ids = router.snoozeRequest
        return VStack(alignment: .leading, spacing: DS.Space.stack) {
            SheetHeader(title: ids.count > 1 ? "Snooze \(ids.count) emails" : "Snooze until") { EmptyView() }
            VStack(spacing: 0) {
                ForEach(SnoozeOption.available(), id: \.option) { item in
                    SettingsRow(
                        title: LocalizedStringKey(item.option.title),
                        value: LocalizedStringKey(SnoozeOption.label(for: item.date)),
                        showsChevron: false
                    ) {
                        snooze(ids, until: item.date)
                    } leading: {
                        Image(systemName: item.option.systemImage)
                            .font(.system(size: DS.Icon.button, weight: .semibold))
                            .foregroundStyle(DS.Color.muted)
                            .frame(width: DS.Size.avatarSettings, height: DS.Size.avatarSettings)
                    }
                }
            }
            .padding(6)
            .background(DS.Color.card, in: .ds(DS.Radius.r28))

            GroupLabel(title: "Pick a date and time")
            DatePicker("Snooze until", selection: $picked, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.compact)
                .labelsHidden()
                .tint(DS.Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            PrimaryButton(title: "Snooze", size: .medium) {
                snooze(ids, until: picked)
            }
        }
        .padding(EdgeInsets(top: DS.Space.inner, leading: DS.Space.screenH, bottom: DS.Space.screenH, trailing: DS.Space.screenH))
    }

    private func snooze(_ ids: [String], until date: Date) {
        router.snoozeRequest = []
        MailActions(store: store, undo: undo, router: router, reduceMotion: reduceMotion)
            .snooze(ids, until: date)
    }
}
