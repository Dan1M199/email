import SwiftUI

// MARK: - Later (basic version; flagged for review per B5)

struct LaterView: View {
    enum Segment: String, CaseIterable {
        case waiting, snoozed, pinned
        var title: String {
            switch self {
            case .waiting: "Waiting on"
            case .snoozed: "Snoozed"
            case .pinned: "Pinned"
            }
        }
    }

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts
    @State private var segment = Segment.waiting

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                TabTitle(title: "Later")
                SegmentedControl(options: Segment.allCases, selection: $segment, size: .compact) { $0.title }
                content
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
            .padding(.bottom, DS.Space.barClearance)
        }
        .scrollIndicators(.hidden)
        .background(DS.Color.bg)
    }

    @ViewBuilder
    private var content: some View {
        switch segment {
        case .waiting:
            if store.waiting.isEmpty {
                EmptyStateCard(icon: .pm(.send), title: "Nobody to chase", message: "Sent mail that’s waiting on a reply shows up here.")
            } else {
                ForEach(store.waiting) { item in waitingRow(item) }
            }
        case .snoozed:
            mailList(store.snoozedMails, empty: (.pm(.snooze), "Nothing snoozed", "Snoozed mail waits here until it’s due."))
        case .pinned:
            mailList(store.pinnedMails, empty: (.pm(.pin), "Nothing pinned", "Pin mail you want to keep close."))
        }
    }

    private func waitingRow(_ item: WaitingItem) -> some View {
        let nudged = store.nudged.contains(item.id)
        let row = MessageRowData(
            sender: item.toName, email: item.toEmail, initials: item.initials,
            time: "Sent \(item.daysWaiting)d ago", subject: item.subject, snippet: item.snippet,
            category: "No reply in \(item.daysWaiting) days", accountName: item.account.name
        )
        return MessageRow(message: row) {
            Button {
                store.nudged.insert(item.id)
                toasts.show("Follow-up drafts arrive with AI in M5") { store.nudged.remove(item.id) }
            } label: {
                Text(nudged ? "Nudged" : "Nudge")
                    .textStyle(DS.TextStyle.label.weight(.extraBold))
                    .foregroundStyle(nudged ? DS.Color.softInk : DS.Color.onPrimary)
                    .padding(.horizontal, DS.Space.rowPadH)
                    .frame(minHeight: DS.Size.buttonXS)
                    .background(nudged ? DS.Color.soft : DS.Color.primary, in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .disabled(nudged)
        }
    }

    @ViewBuilder
    private func mailList(_ mails: [Mail], empty: (Glyph, String, String)) -> some View {
        if mails.isEmpty {
            EmptyStateCard(icon: empty.0, title: empty.1, message: empty.2)
        } else {
            let ids = mails.map(\.id)
            LazyVStack(spacing: DS.Space.rowGap) {
                ForEach(mails) { mail in
                    MailListRow(mail: mail, context: ids)
                        .transition(.opacity)
                }
            }
        }
    }
}

// MARK: - Today (basic version; read-only agenda from mail)

struct TodayView: View {
    @Environment(MailStore.self) private var store
    @Environment(UndoCenter.self) private var toasts

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                TabTitle(title: "Today", subline: LocalizedStringKey(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day())))
                if store.events.isEmpty {
                    EmptyStateCard(icon: .pm(.today), title: "Nothing today", message: "Meetings and invites from your mail show up here.")
                } else {
                    ForEach(store.events) { event in eventCard(event) }
                }
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
            .padding(.bottom, DS.Space.barClearance)
        }
        .scrollIndicators(.hidden)
        .background(DS.Color.bg)
    }

    private func eventCard(_ event: MailEvent) -> some View {
        let response = store.eventResponses[event.id]
        return VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(event.startLabel) – \(event.endLabel)")
                    .font(DS.Font.archivo(16, relativeTo: .headline))
                Spacer()
                Tag(title: event.account.name, variant: .outline)
            }
            Text(event.title)
                .textStyle(.bodyStrong)
            if let organizer = event.organizer {
                Text("From \(organizer)")
                    .textStyle(.caption)
                    .foregroundStyle(DS.Color.muted)
            }
            if event.isInvite {
                if let response {
                    Tag(title: response ? "Accepted" : "Declined", variant: response ? .soft : .outline)
                        .padding(.top, DS.Space.s4)
                } else {
                    HStack(spacing: DS.Space.rowGap) {
                        PrimaryButton(title: "Accept", size: .small) { respond(event, accept: true) }
                            .fixedSize()
                        OutlineButton(title: "Decline") { respond(event, accept: false) }
                    }
                    .padding(.top, DS.Space.s4)
                }
            }
        }
        .padding(.vertical, DS.Space.rowPadV)
        .padding(.horizontal, DS.Space.rowPadH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Color.card, in: .ds(DS.Radius.r24))
        .animation(DS.Motion.quick, value: response)
    }

    private func respond(_ event: MailEvent, accept: Bool) {
        store.eventResponses[event.id] = accept
        toasts.show(accept ? "Accepted" : "Declined") { store.eventResponses[event.id] = nil }
    }
}

// MARK: - Compose (C7, basic)

struct ComposeView: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss

    @State private var sent = false
    @FocusState private var focusedField: Field?

    private enum Field { case to, subject, body }

    var body: some View {
        @Bindable var router = router
        let hasRecipient = !router.composeDraft.to.trimmingCharacters(in: .whitespaces).isEmpty
        // Live mail sends from a connected account; preview data has none and never sends.
        let sender = store.account(id: router.composeDraft.from) ?? store.connectedAccounts.first
        let canSend = hasRecipient && (store.sync == nil || sender != nil)

        VStack(alignment: .leading, spacing: DS.Space.stack) {
            HStack {
                IconButton(systemName: "xmark", accessibilityLabel: "Close") { dismiss() }
                Spacer()
                Text(router.composeDraft.replyToID == nil ? "New email" : "Reply").textStyle(.section)
                Spacer()
                IconButton(.send, accessibilityLabel: "Send", variant: .filled, action: send)
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.4)
            }

            Menu {
                ForEach(store.connectedAccounts) { account in
                    Button {
                        router.composeDraft.from = account.id
                    } label: {
                        Text(account.name)
                        Text(account.email)
                    }
                }
            } label: {
                HStack(spacing: DS.Space.rowGap) {
                    AccountBadge(account: sender?.kind ?? .gmail, diameter: 28)
                    Text("From \(sender?.email ?? "no account")")
                        .textStyle(DS.TextStyle.label.weight(.bold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: DS.Icon.inlineChevron, weight: .heavy))
                }
                .foregroundStyle(DS.Color.ink)
                .padding(.leading, DS.Space.s8)
                .padding(.trailing, DS.Space.s16)
                .frame(minHeight: DS.Size.minHit)
                .background(DS.Color.card, in: Capsule())
            }
            .accessibilityLabel("From \(sender?.name ?? "no account")")

            field("To", text: $router.composeDraft.to, field: .to)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            field("Subject", text: $router.composeDraft.subject, field: .subject)

            TextField("Write your message", text: $router.composeDraft.body, axis: .vertical)
                .font(DS.Font.bitter(16, .regular))
                .foregroundStyle(DS.Color.ink)
                .focused($focusedField, equals: .body)
                .padding(DS.Space.rowPadH)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(DS.Color.card, in: .ds(DS.Radius.r24))
                .onTapGesture { focusedField = .body }
        }
        .padding(DS.Space.screenH)
        .background(DS.Color.bg)
        .onAppear {
            if !router.composeDraft.hasContent { focusedField = .to }
            // Default sender: the account the Inbox shows, else the first one.
            if store.account(id: router.composeDraft.from) == nil {
                router.composeDraft.from = store.mailbox.scope.accountID ?? store.connectedAccounts.first?.id ?? ""
            }
        }
        .onDisappear {
            // Swipe down keeps the draft (C7).
            if !sent && router.composeDraft.hasContent { toasts.show("Draft saved") }
        }
    }

    /// C7: the sheet closes, "Sending…" shows with Undo for 5 s, and the email only goes out once that
    /// window closes. If it fails, the draft comes back.
    private func send() {
        let draft = router.composeDraft
        sent = true
        router.composeDraft = ComposeDraft()
        dismiss()
        guard let sync = store.sync else {
            toasts.show("Preview data · email not sent")
            router.composeDraft = draft
            return
        }
        toasts.show("Sending…", duration: UndoCenter.single, commit: { [toasts, router] in
            Task { @MainActor in
                do {
                    try await sync.send(draft)
                    toasts.show("Sent")
                } catch {
                    if !router.composeDraft.hasContent { router.composeDraft = draft }
                    toasts.showError("Couldn't send · draft saved")
                }
            }
        }, undo: { [router] in
            router.composeDraft = draft
            router.showCompose = true
        })
    }

    private func field(_ placeholder: LocalizedStringKey, text: Binding<String>, field: Field) -> some View {
        TextField(placeholder, text: text)
            .font(DS.Font.bitter(16, .regular))
            .foregroundStyle(DS.Color.ink)
            .focused($focusedField, equals: field)
            .padding(.horizontal, DS.Space.s16)
            .frame(height: DS.Size.fieldSearch)
            .background(DS.Color.card, in: Capsule())
    }
}
