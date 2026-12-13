import SwiftUI

// MARK: - Compose (C7)

/// New message, reply, reply all and forward: one full-screen cover whose controls follow what you're doing.
struct ComposeView: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts
    @Environment(AppSession.self) private var session: AppSession?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var model: ComposeModel?
    @State private var sending = false

    var body: some View {
        Group {
            if let model {
                ComposeScreen(model: model, onClose: close, onSend: send)
            } else {
                DS.Color.bg.ignoresSafeArea()
            }
        }
        .onAppear {
            guard model == nil else { return }
            var draft = router.composeDraft
            if store.account(id: draft.from) == nil { draft.from = Self.defaultFrom(store: store) }
            draft.isOpen = true
            let api = (store.sync != nil ? session?.api : nil).map(ComposeAPI.init(api:))
            model = ComposeModel(draft: draft, store: store, api: api)
        }
    }

    /// New mail: the account the Inbox shows; from All mail, the one used last; else the first.
    static func defaultFrom(store: MailStore) -> String {
        if let shown = store.mailbox.scope.accountID, store.account(id: shown) != nil { return shown }
        if let last = UserDefaults.standard.string(forKey: ComposeModel.lastFromKey), store.account(id: last) != nil { return last }
        return store.connectedAccounts.first?.id ?? ""
    }

    // MARK: Close: never asks (C7)

    private func close() {
        guard let model else { dismiss(); return }
        model.stop()
        if model.ai != .idle { model.closeAI() }
        var draft = model.snapshot()
        draft.isOpen = false
        router.composeDraft = ComposeDraft()
        dismiss()
        guard draft.hasContent else {
            ComposeDraftStore.delete(draft.id)
            if let id = draft.providerDraftID, let api = model.api {
                Task { try? await api.deleteDraft(accountID: draft.from, draftID: id) }
            }
            return
        }
        ComposeDraftStore.save(draft)
        Task { await model.syncToProvider() }
        toasts.show("Saved to Drafts") { [router] in
            var reopened = ComposeDraftStore.load(draft.id) ?? draft
            reopened.isOpen = true
            router.composeDraft = reopened
            router.showCompose = true
        }
    }

    // MARK: Send after the independent five-second undo window (C7)

    private func send() {
        guard let model, !sending, toasts.sendDeadline == nil else { return }
        if model.ai == .pending { model.acceptAIDraft() }
        model.commitAllTyping()
        guard model.canSend else {
            withAnimation(DS.Compose.animation(reduceMotion: reduceMotion)) { model.showsRecipientHint = true }
            return
        }
        sending = true
        model.stop()
        var draft = model.snapshot()
        draft.isOpen = false
        ComposeDraftStore.save(draft)
        router.composeDraft = ComposeDraft()
        dismiss()
        let api = model.api
        // Keep the exact tapped content, even if an in-flight draft save
        // finishes during the countdown and supplies a newer provider ID.
        let outgoing = { [draft] in
            var copy = draft
            if let id = ComposeDraftStore.load(draft.id)?.providerDraftID { copy.providerDraftID = id }
            return copy
        }
        let reopen = { [router] in
            var again = outgoing()
            again.isOpen = true
            router.composeDraft = again
            router.showCompose = true
        }
        let background = UIApplication.shared.beginBackgroundTask(withName: "send")
        toasts.holdSend(commit: { [toasts] in
            Task { @MainActor in
                defer { UIApplication.shared.endBackgroundTask(background) }
                guard let api else {
                    toasts.show("Preview data · email not sent")
                    return
                }
                guard let message = await ComposeModel.message(for: outgoing(), includeDraftID: true) else {
                    toasts.show("Didn't send", actionTitle: "Open", kind: .error, action: reopen)
                    return
                }
                do {
                    try await api.send(message)
                    ComposeDraftStore.delete(draft.id)
                    toasts.show("Sent")
                } catch {
                    toasts.show("Didn't send", actionTitle: "Open", kind: .error, action: reopen)
                }
            }
        }, undo: {
            UIApplication.shared.endBackgroundTask(background)
            reopen()
        })
    }
}

/// The screen itself, laid out for whichever state it's in.
private struct ComposeScreen: View {
    @Bindable var model: ComposeModel
    let onClose: () -> Void
    let onSend: () -> Void

    @Environment(MailStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var morph
    @FocusState private var focus: ComposeModel.Field?

    private var animation: Animation { DS.Compose.animation(reduceMotion: reduceMotion) }

    var body: some View {
        let suggestions = model.fieldsExpanded ? suggestionField.map { model.suggestions(for: $0) } ?? [] : []
        let showsSuggestions = !suggestions.isEmpty
        VStack(spacing: DS.Compose.blockGap) {
            header
            if model.fieldsExpanded {
                ComposeFieldsCard(model: model, focus: $focus, namespace: morph)
            } else {
                ComposeSummaryPill(model: model, namespace: morph) {
                    withAnimation(animation) { model.expandFields() }
                    model.activeField = .to
                }
            }
            // The email stays mounted (its text view owns the toolbar); suggestions cover it while you type.
            ComposeBody(model: model)
                .layoutPriority(1)
                .opacity(showsSuggestions ? 0 : 1)
                .allowsHitTesting(!showsSuggestions && model.ai != .streaming)
                .accessibilityHidden(showsSuggestions)
                .overlay(alignment: .top) {
                    if showsSuggestions, let field = suggestionField {
                        ScrollView {
                            ComposeSuggestions(model: model, field: field, items: suggestions)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .transition(.opacity)
                    }
                }
                .animation(DS.Motion.reduced, value: showsSuggestions)
            if model.ai == .pending || model.ai == .streaming {
                AIDraftBar(model: model)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, DS.Compose.side)
        .padding(.top, DS.Compose.headerTop)
        // Leave room for the draft controls above the home indicator.
        .padding(.bottom, model.ai == .pending || model.ai == .streaming ? DS.Compose.aiBarBottom : DS.Compose.blockGap)
        .background(DS.Color.bg.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.ai == .prompt {
                AIPromptCard(model: model, focus: $focus)
                    .padding(.horizontal, DS.Compose.side)
                    .padding(.bottom, DS.Compose.blockGap)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .scale(scale: 0.4, anchor: .bottomTrailing).combined(with: .opacity),
                        removal: .opacity
                    ))
            }
        }
        .animation(animation, value: model.fieldsExpanded)
        .animation(animation, value: model.ai)
        .animation(animation, value: model.activeField)
        .sensoryFeedback(.selection, trigger: model.tokenHaptic)
        .onChange(of: focus) { _, field in
            // Subject or the AI prompt took the keyboard; recipient fields track their own focus (activeField).
            if field != nil { model.activeField = nil }
            if field == .subject { model.fieldsExpanded = true; model.commitAllTyping() }
        }
        .onChange(of: model.ai) { _, state in
            if state == .prompt { focus = .aiPrompt }
            if state == .pending || state == .streaming { focus = nil }
        }
        .sheet(item: $model.picker) { request in
            ComposePickerSheet(request: request, model: model)
                .ignoresSafeArea()
        }
        .task {
            model.loadSuggestions()
        }
        .task {
            await model.loadQuoted(store: store)
        }
        .task {
            model.editor.setToolbar(ComposeToolbar(model: model))
            model.editor.setFooter(ComposeBodyFooter(model: model))
            model.startProviderSync()
            // Focus as soon as the editor is mounted, independently of the quoted email download.
            await Task.yield()
            guard !Task.isCancelled, !model.editor.isFocused, model.activeField == nil, focus == nil else { return }
            if model.draft.mode == .new && model.draft.toList.isEmpty {
                model.activeField = .to
            } else {
                model.editor.focus(atUserEnd: model.draft.mode != .new || model.editor.userText.isEmpty)
            }
        }
    }

    private var suggestionField: ComposeModel.Field? {
        guard let field = model.activeField, !(model.typing[field] ?? "").isEmpty else { return nil }
        return field
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: DS.Space.s8) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: DS.Icon.label, weight: .bold))
                    .foregroundStyle(DS.Color.ink)
                    .frame(width: DS.Size.iconButton, height: DS.Size.iconButton)
                    .background(DS.Color.card, in: Circle())
                    .overlay(Circle().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Close")
            .accessibilityHint("Saves to Drafts")
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(model.title)
                .textStyle(DS.Compose.title)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .layoutPriority(1)
                .foregroundStyle(DS.Color.ink)
                .accessibilityAddTraits(.isHeader)
            sendButton
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(minHeight: DS.Compose.sendHeight)
    }

    private var sendButton: some View {
        let busy = model.ai == .streaming || model.recentPhotos.isLoading
        let enabled = !busy && model.canSend
        return Button(action: onSend) {
            HStack(spacing: DS.Space.s4) {
                PMIconView(.send, size: DS.Compose.sendIcon)
                Text("Send").textStyle(DS.Compose.sendLabel)
            }
            .foregroundStyle(enabled ? DS.Color.onPrimary : DS.Color.muted)
            .padding(.horizontal, DS.Compose.sendPadH)
            .frame(minHeight: DS.Compose.sendHeight)
            .background(enabled ? DS.Color.primary : DS.Color.sunken, in: Capsule())
        }
        .buttonStyle(PressableStyle())
        .disabled(busy)
        .accessibilityLabel("Send")
        .accessibilityValue(model.recentPhotos.isLoading ? "Attaching photo" : "")
        .accessibilityHint(enabled ? "" : "Add a recipient and a message first")
        .animation(animation, value: enabled)
    }
}

// MARK: - The email (white card)

private struct ComposeBody: View {
    let model: ComposeModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var pending: Bool { model.ai == .pending || model.ai == .streaming }

    var body: some View {
        ComposeEditorView(editor: model.editor)
            .clipShape(.ds(DS.Compose.bodyRadius))
            .background(DS.Compose.EmailColor.paper, in: .ds(DS.Compose.bodyRadius))
            .overlay {
                RoundedRectangle(cornerRadius: DS.Compose.bodyRadius, style: .continuous)
                    .strokeBorder(pending ? DS.Color.primary : DS.Color.line,
                                  lineWidth: pending ? DS.Border.emphasis : DS.Border.hairline)
            }
            .overlay(alignment: .topLeading) {
                if pending {
                    AIDraftTag()
                        // Centered on the top border (C7).
                        .offset(y: -DS.Compose.aiTagHeight / 2)
                        .padding(.leading, DS.Compose.aiTagLeading)
                        .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                }
            }
            .frame(maxHeight: .infinity)
    }
}

/// "Drafted by AI" on the email's top border (state 6).
private struct AIDraftTag: View {
    var body: some View {
        HStack(spacing: DS.Space.s4) {
            PMIconView(.sparkle, size: DS.Compose.aiTagIcon)
            Text("Drafted by AI").textStyle(DS.Compose.aiTagText)
        }
        .foregroundStyle(DS.Color.onPrimary)
        .padding(.horizontal, DS.Compose.aiTagPadH)
        .frame(height: DS.Compose.aiTagHeight)
        .background(DS.Color.primary, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

extension ComposeModel {
    /// Replies and forwards: the original's text for the collapsed quote.
    func loadQuoted(store: MailStore) async {
        guard draft.mode != .new, draft.quoted == nil, let id = draft.replyToID, let mail = store.mail(id: id) else { return }
        var text = mail.body.joined(separator: "\n\n")
        if text.isEmpty, let sync = store.sync, let body = try? await sync.body(for: id) {
            text = body.text ?? body.html.map(Self.stripHTML) ?? ""
        }
        guard !Task.isCancelled else { return }
        if text.isEmpty { text = mail.snippet }
        let date = mail.receivedAt.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
        let header = draft.mode == .forward
            ? "---------- Forwarded message ----------\nFrom: \(mail.fromName) <\(mail.fromEmail)>\nDate: \(date)\nSubject: \(mail.subject)"
            : "On \(date), \(mail.fromName) <\(mail.fromEmail)> wrote:"
        draft.quoted = QuotedOriginal(header: header, text: text.trimmingCharacters(in: .whitespacesAndNewlines), isForward: draft.mode == .forward)
        editor.refreshFooter()
    }

    static func stripHTML(_ html: String) -> String {
        guard let data = html.data(using: .utf8),
              let text = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)
        else { return "" }
        return text.string
    }
}
