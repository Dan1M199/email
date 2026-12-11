import SwiftUI

// MARK: - Selection bar (C4.4)

/// Replaces the tab bar while selecting: Archive · Delete · Read · Move · More.
struct SelectionBar: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Selecting only happens in the Inbox tab, so the folder is the switcher's.
    private var actions: MailActions {
        MailActions(store: store, undo: undo, router: router, reduceMotion: reduceMotion, folder: store.mailbox.folder)
    }

    /// Selected IDs in list order, skipping anything removed meanwhile.
    private var ids: [String] {
        store.visibleMails.map(\.id).filter(router.selectedIDs.contains)
    }

    var body: some View {
        let ids = ids
        let selected = ids.compactMap(store.mail(id:))
        let anyUnread = selected.contains(where: \.isUnread)
        let allPinned = !selected.isEmpty && selected.allSatisfy(\.isPinned)

        let folder = store.mailbox.folder
        let archive = selected.first.flatMap(folder.archiveAction(for:))
        let delete = selected.first.flatMap(folder.deleteAction(for:))

        HStack(spacing: 0) {
            if let archive {
                item(archive.title, icon: archive.icon) { actions.archive(ids) }
            }
            if let delete {
                item(delete.title, icon: delete.icon) { actions.delete(ids) }
            }
            item(anyUnread ? "Read" : "Unread", icon: .pm(anyUnread ? .read : .unread)) {
                actions.setUnread(ids, !anyUnread)
            }
            item("Move", icon: .pm(.move)) { actions.requestMove(ids) }
            Menu {
                Button {
                    actions.setPinned(ids, !allPinned)
                } label: {
                    Label(allPinned ? "Unpin" : "Pin", pm: .pin)
                }
                if folder.allowsSnooze {
                    SnoozeMenu { date in
                        actions.snooze(ids, until: date)
                    } pick: {
                        router.snoozeRequest = ids
                    }
                }
            } label: {
                itemLabel("More", icon: .pm(.more))
            }
            .buttonStyle(PressableStyle())
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, DS.Space.s4)
        .frame(maxWidth: .infinity, minHeight: DS.Size.barItem)
        .background(DS.Color.card, in: Capsule())
        .overlay { Capsule().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
        .padding(.horizontal, DS.Space.rowPadH)
        .disabled(ids.isEmpty)
        .opacity(ids.isEmpty ? 0.5 : 1)
        .animation(DS.Motion.quick, value: ids.isEmpty)
    }

    private func item(_ title: String, icon: Glyph, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            itemLabel(title, icon: icon)
        }
        .buttonStyle(PressableStyle())
        .frame(maxWidth: .infinity)
    }

    private func itemLabel(_ title: String, icon: Glyph) -> some View {
        VStack(spacing: DS.Space.tight) {
            GlyphView(icon, size: DS.Icon.small, pmSize: DS.Icon.rowIcon)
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
    @State private var newLabel = ""
    @State private var showsNewLabel = false
    @State private var accountID: String?

    /// Gmail moves mail into labels; Outlook and iCloud into folders.
    private var noun: String {
        accountID.flatMap { store.account(id: $0)?.kind.folderNoun } ?? "label"
    }

    var body: some View {
        let ids = router.moveRequest
        VStack(alignment: .leading, spacing: DS.Space.stack) {
            SheetHeader(title: ids.count > 1 ? "Move \(ids.count) emails" : "Move to") { EmptyView() }
            content(ids)
        }
        .padding(DS.Space.sheet)
        .task(id: ids) { await load(ids) }
        .alert("New \(noun)", isPresented: $showsNewLabel) {
            TextField("Name", text: $newLabel)
            Button("Cancel", role: .cancel) { newLabel = "" }
            Button("Create and move") { Task { await createAndMove(ids) } }
        } message: {
            Text("Makes the \(noun) in this account, then moves the mail into it.")
        }
    }

    @ViewBuilder
    private func content(_ ids: [String]) -> some View {
        switch phase {
        case .loading:
            VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                ForEach(0..<4, id: \.self) { row in
                    Capsule()
                        .fill(DS.Color.sunken)
                        .frame(width: row.isMultiple(of: 2) ? 160 : 112, height: 14)
                        .frame(minHeight: DS.Size.minHit)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .shimmer()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading \(noun)s")
        case let .failed(message):
            Text(message)
                .textStyle(.label)
                .foregroundStyle(DS.Color.muted)
                .padding(.horizontal, DS.Space.s16)
        case let .loaded(labels):
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(labels) { label in
                        SettingsRow(title: LocalizedStringKey(label.name), showsChevron: false) {
                            move(ids, to: label)
                        } leading: {
                            GlyphView(label.icon, size: DS.Icon.button, pmSize: DS.Icon.buttonIcon)
                                .foregroundStyle(DS.Color.muted)
                                .frame(width: DS.Size.avatarSettings, height: DS.Size.avatarSettings)
                        }
                    }
                    SettingsRow(title: LocalizedStringKey("New \(noun)"), titleColor: DS.Color.link, showsChevron: false) {
                        showsNewLabel = true
                    } leading: {
                        Image(systemName: "plus")
                            .font(.system(size: DS.Icon.button, weight: .semibold))
                            .foregroundStyle(DS.Color.link)
                            .frame(width: DS.Size.avatarSettings, height: DS.Size.avatarSettings)
                    }
                }
                .padding(DS.Space.groupInset)
                .background(DS.Color.card, in: .ds(DS.Radius.r28))
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        }
    }

    private func move(_ ids: [String], to label: MailLabel) {
        let source = router.moveSource
        router.moveRequest = []
        MailActions(store: store, undo: undo, router: router, reduceMotion: reduceMotion, folder: source)
            .move(ids, to: label)
    }

    /// Destinations come from the account's folder list: Inbox, Archive, Junk, Trash, then its labels.
    private func load(_ ids: [String]) async {
        let accountIDs = Set(ids.compactMap { store.mail(id: $0)?.accountID })
        // TODO(spec): moving mail from several accounts at once needs a per-account picker.
        guard accountIDs.count == 1, let accountID = accountIDs.first else {
            phase = .failed("Pick emails from one account to move them together.")
            return
        }
        self.accountID = accountID
        if store.folders[accountID] == nil {
            phase = .loading
            await store.loadFolders(for: .account(accountID))
        }
        guard let folders = store.folders[accountID] else {
            phase = .failed(store.folderErrors[accountID] ?? "Couldn't load folders")
            return
        }
        phase = .loaded(router.moveSource.moveDestinations(labels: folders))
    }

    private func createAndMove(_ ids: [String]) async {
        let name = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        newLabel = ""
        guard !name.isEmpty, let accountID else { return }
        if let error = await store.createLabel(name, in: accountID) {
            undo.showError(error)
            return
        }
        guard let created = store.folders[accountID]?.first(where: { $0.path == name }), let id = created.ref.labelID else { return }
        move(ids, to: MailLabel(id: id, name: name))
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
                        GlyphView(item.option.icon, size: DS.Icon.button, pmSize: DS.Icon.buttonIcon)
                            .foregroundStyle(DS.Color.muted)
                            .frame(width: DS.Size.avatarSettings, height: DS.Size.avatarSettings)
                    }
                }
            }
            .padding(DS.Space.groupInset)
            .background(DS.Color.card, in: .ds(DS.Radius.r28))

            VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                GroupLabel(title: "Pick a date and time")
                    .padding(.leading, DS.Space.s16)
                DatePicker("Snooze until", selection: $picked, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.compact)
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, DS.Space.section - DS.Space.stack)
            PrimaryButton(title: "Snooze", size: .medium) {
                snooze(ids, until: picked)
            }
        }
        .padding(DS.Space.sheet)
    }

    private func snooze(_ ids: [String], until date: Date) {
        router.snoozeRequest = []
        MailActions(store: store, undo: undo, router: router, reduceMotion: reduceMotion)
            .snooze(ids, until: date)
    }
}
