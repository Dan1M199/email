import Contacts
import SwiftUI
import UIKit

/// Everything the compose screen shows and does (C7). One screen, six states; the controls follow what
/// you're doing: addressing, writing, Format, Attach, Write with AI, the AI draft in place.
@MainActor
@Observable
final class ComposeModel {
    enum Field: Hashable { case to, cc, bcc, subject, aiPrompt }

    enum AIState: Equatable {
        /// No card.
        case idle
        /// The prompt card is open (state 5).
        case prompt
        /// Writing: the draft streams into the body (state 6).
        case streaming
        /// The draft is in the body, waiting for Use this draft (state 6).
        case pending
    }

    enum Tone: String, CaseIterable, Identifiable {
        case friendly, formal, short, detailed
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    enum Refine: String, CaseIterable, Identifiable {
        case shorter, warmer, formal
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    enum PickerRequest: Identifiable, Equatable {
        case photos, camera, scan, files
        var id: Self { self }
    }

    var draft: ComposeDraft
    let editor = ComposeEditor()
    /// True while the fields card is open (state 1); false once the body has focus (the summary pill).
    var fieldsExpanded: Bool
    var bodyFocused = false
    var panel: ComposePanel?
    var format = FormatState()
    /// What's typed and not yet a token, per field.
    var typing: [Field: String] = [:]
    /// The field being typed in (suggestions follow it).
    var activeField: Field?
    var selectedToken: Recipient.ID?
    var showsRecipientHint = false
    /// Recent photos for the Attach panel, newest first, with which are picked (in order).
    var recentPhotos = RecentPhotos()
    var picker: PickerRequest?

    // AI
    var ai = AIState.idle
    var aiPrompt = ""
    var aiTone = Tone.friendly
    var aiError: String?
    private var aiSnapshot: NSAttributedString?
    private var aiTask: Task<Void, Never>?
    private var lastAIRequest: ComposeAPI.DraftRequest?

    // Suggestions
    private(set) var contacts: [ComposeAPI.Contact] = []
    private var deviceContacts: [Recipient] = []

    @ObservationIgnored let api: ComposeAPI?
    @ObservationIgnored private let store: MailStore
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var dirtySinceSync = false
    @ObservationIgnored private var tokenCreated = 0
    @ObservationIgnored private var askedForContacts = false

    /// Bumped when a token is made, for the `.selection` haptic.
    private(set) var tokenHaptic = 0

    init(draft: ComposeDraft, store: MailStore, api: ComposeAPI?) {
        self.draft = draft
        self.store = store
        self.api = api
        fieldsExpanded = draft.mode == .new
        if let archive = draft.bodyArchive, let text = ComposeText.unarchive(archive) {
            editor.load(text)
        } else {
            editor.load(NSAttributedString())
            let signature = Self.signature(for: draft.from)
            if !signature.isEmpty { editor.setSignature(signature) }
        }
        editor.onChange = { [weak self] in self?.bodyChanged() }
        editor.onFormatChange = { [weak self] in self?.format = $0 }
        editor.onFocusChange = { [weak self] focused in self?.bodyFocusChanged(focused) }
        editor.onPanelChange = { [weak self] in self?.panel = $0 }
    }

    // MARK: Derived

    var sender: ConnectedAccount? { store.account(id: draft.from) }

    var title: LocalizedStringKey {
        switch draft.mode {
        case .new: "New message"
        case .reply, .replyAll: "Reply"
        case .forward: "Forward"
        }
    }

    var canSend: Bool {
        var probe = draft
        probe.plainText = editor.userText
        return probe.canSend
    }

    var attachmentBytes: Int { draft.attachments.reduce(0) { $0 + $1.outgoingBytes } }

    var overLimit: Bool {
        guard let kind = sender?.kind else { return false }
        return attachmentBytes > DS.Compose.attachmentLimit(kind)
    }

    var invalidFields: Set<Field> {
        var result: Set<Field> = []
        if draft.toList.contains(where: { !$0.isValid }) { result.insert(.to) }
        if draft.ccList.contains(where: { !$0.isValid }) { result.insert(.cc) }
        if draft.bccList.contains(where: { !$0.isValid }) { result.insert(.bcc) }
        return result
    }

    /// "Uses Priya's email for context" for replies and forwards; "Uses your recipients and subject" otherwise.
    var aiContextNote: String {
        if draft.mode != .new, let mail = draft.replyToID.flatMap(store.mail(id:)) {
            return "Uses \(mail.replyName)'s email for context"
        }
        return "Uses your recipients and subject"
    }

    // MARK: Recipients

    func recipients(_ field: Field) -> [Recipient] {
        switch field {
        case .to: draft.toList
        case .cc: draft.ccList
        case .bcc: draft.bccList
        default: []
        }
    }

    private func setRecipients(_ field: Field, _ list: [Recipient]) {
        switch field {
        case .to: draft.toList = list
        case .cc: draft.ccList = list
        case .bcc: draft.bccList = list
        default: return
        }
        touched()
    }

    /// Typing in a recipient field: comma, semicolon, or a space after a valid address makes a token.
    func typed(_ text: String, in field: Field) {
        selectedToken = nil
        if let last = text.last, last == "," || last == ";" || (last == " " && Recipient.isValidAddress(text.trimmingCharacters(in: .whitespaces))) {
            commit(String(text.dropLast()), in: field)
            return
        }
        typing[field] = text
        // Contacts access is asked for when you first type a name, not when Compose opens.
        if !text.isEmpty, !askedForContacts, CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            askedForContacts = true
            Task { await loadDeviceContacts(request: true) }
        }
    }

    /// Return, or leaving the field.
    func commit(_ text: String, in field: Field) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        typing[field] = ""
        guard !trimmed.isEmpty else { return }
        add(Recipient.parse(trimmed), to: field)
    }

    func pick(_ suggestion: Recipient, for field: Field) {
        typing[field] = ""
        add(suggestion, to: field)
    }

    private func add(_ recipient: Recipient, to field: Field) {
        var list = recipients(field)
        guard !list.contains(where: { $0.email.caseInsensitiveCompare(recipient.email) == .orderedSame }) else { return }
        list.append(recipient)
        setRecipients(field, list)
        tokenHaptic += 1
        showsRecipientHint = false
    }

    func remove(_ recipient: Recipient) {
        for field in [Field.to, .cc, .bcc] {
            setRecipients(field, recipients(field).filter { $0.id != recipient.id })
        }
        if selectedToken == recipient.id { selectedToken = nil }
    }

    /// Backspace in an empty field: the first selects the last token, the second removes it.
    func backspaceInEmpty(_ field: Field) {
        let list = recipients(field)
        if let selected = selectedToken, let token = list.first(where: { $0.id == selected }) {
            remove(token)
        } else {
            selectedToken = list.last?.id
        }
    }

    /// Long press → Edit: the token goes back into the text field.
    func edit(_ recipient: Recipient, in field: Field) {
        remove(recipient)
        typing[field] = recipient.email
    }

    func suggestions(for field: Field) -> [Recipient] {
        let query = (typing[field] ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }
        let taken = Set(draft.allRecipients.map { $0.email.lowercased() })
        var seen = Set<String>()
        var result: [Recipient] = []
        func consider(_ name: String, _ email: String) {
            let key = email.lowercased()
            guard !taken.contains(key), !seen.contains(key) else { return }
            let lowered = name.lowercased()
            guard key.hasPrefix(query) || lowered.hasPrefix(query) || lowered.split(separator: " ").contains(where: { $0.hasPrefix(query) }) else { return }
            seen.insert(key)
            result.append(Recipient(name: name, email: email))
        }
        // Recent correspondents first (how often and how recently), then the phone's contacts.
        for contact in contacts {
            consider(contact.name, contact.email)
            if result.count == DS.Compose.suggestionMax { return result }
        }
        for contact in deviceContacts {
            consider(contact.name, contact.email)
            if result.count == DS.Compose.suggestionMax { break }
        }
        return result
    }

    func loadSuggestions() async {
        if let api, contacts.isEmpty {
            contacts = (try? await api.recentContacts()) ?? []
        } else if api == nil, contacts.isEmpty {
            contacts = Self.previewContacts
        }
        await loadDeviceContacts(request: false)
    }

    private func loadDeviceContacts(request: Bool) async {
        if request, CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
        }
        let now = CNContactStore.authorizationStatus(for: .contacts)
        guard now == .authorized || now == .limited else { return }
        deviceContacts = await Task.detached(priority: .utility) {
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
            let request = CNContactFetchRequest(keysToFetch: keys)
            var found: [Recipient] = []
            try? CNContactStore().enumerateContacts(with: request) { contact, _ in
                let name = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                for address in contact.emailAddresses {
                    found.append(Recipient(name: name, email: address.value as String))
                }
            }
            return found
        }.value
    }

    // MARK: Fields and focus

    func expandFields() {
        fieldsExpanded = true
        editor.resign()
    }

    func bodyFocusChanged(_ focused: Bool) {
        bodyFocused = focused
        if focused {
            activeField = nil
            commitAllTyping()
            fieldsExpanded = false
            if ai == .prompt { closeAI() }
        }
    }

    func commitAllTyping() {
        for field in [Field.to, .cc, .bcc] {
            if let text = typing[field], !text.trimmingCharacters(in: .whitespaces).isEmpty { commit(text, in: field) }
        }
    }

    func setFrom(_ account: ConnectedAccount) {
        guard account.id != draft.from else { return }
        draft.from = account.id
        editor.setSignature(Self.signature(for: account.id))
        UserDefaults.standard.set(account.id, forKey: Self.lastFromKey)
        touched()
    }

    // MARK: Body

    private func bodyChanged() {
        touched()
    }

    func subjectChanged() {
        touched()
    }

    func expandQuote() {
        guard var quoted = draft.quoted, !quoted.isExpanded else { return }
        editor.expandQuote(quoted)
        quoted.isExpanded = true
        draft.quoted = quoted
        editor.refreshFooter()
        touched()
    }

    func togglePanel(_ panel: ComposePanel) {
        if self.panel == panel {
            editor.showPanel(nil, content: EmptyView())
        } else {
            showPanel(panel)
        }
    }

    func showPanel(_ panel: ComposePanel?) {
        switch panel {
        case .format: editor.showPanel(.format, content: FormatPanel(model: self))
        case .attach:
            editor.showPanel(.attach, content: AttachPanel(model: self))
            Task { await recentPhotos.load() }
        case nil: editor.showPanel(nil, content: EmptyView())
        }
    }

    // MARK: Attachments

    func attach(_ data: Data, filename: String, contentType: String) {
        guard let attachment = ComposeDraftStore.add(data, filename: filename, contentType: contentType, to: draft.id) else { return }
        appendAttachment(attachment)
    }

    private func appendAttachment(_ file: ComposeAttachment) {
        var attachment = file
        attachment.sendBytes = attachment.isImage ? nil : attachment.byteCount
        draft.attachments.append(attachment)
        editor.refreshFooter()
        touched()
        if attachment.isImage { measure(attachment.id) }
    }

    func removeAttachment(_ id: ComposeAttachment.ID) {
        guard let attachment = draft.attachments.first(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: ComposeDraftStore.fileURL(draft.id, attachment))
        draft.attachments.removeAll { $0.id == id }
        recentPhotos.forget(attachmentID: id)
        editor.refreshFooter()
        touched()
    }

    func setImageSize(_ size: ComposeAttachment.ImageSize, for id: ComposeAttachment.ID) {
        guard let index = draft.attachments.firstIndex(where: { $0.id == id }) else { return }
        draft.attachments[index].imageSize = size
        draft.attachments[index].sendBytes = nil
        touched()
        measure(id)
    }

    /// Works out what an image weighs as sent ("2.1 MB · will send at 640 KB").
    private func measure(_ id: ComposeAttachment.ID) {
        guard let attachment = draft.attachments.first(where: { $0.id == id }) else { return }
        let draftID = draft.id
        Task {
            let bytes = await Task.detached(priority: .utility) { attachment.outgoingData(draftID: draftID)?.data.count }.value
            guard let bytes, let index = draft.attachments.firstIndex(where: { $0.id == id }),
                  draft.attachments[index].imageSize == attachment.imageSize else { return }
            draft.attachments[index].sendBytes = bytes
            editor.refreshFooter()
        }
    }

    func toggleRecentPhoto(_ photo: RecentPhotos.Photo) {
        if let attachmentID = recentPhotos.attachmentID(for: photo) {
            removeAttachment(attachmentID)
            return
        }
        recentPhotos.toggle(photo, draftID: draft.id) { [weak self] file in
            self?.appendAttachment(file)
        }
    }

    // MARK: Saving

    /// Something changed: save on the phone in 2 s, and to the provider on the next 15 s tick.
    private func touched() {
        draft.updatedAt = .now
        dirtySinceSync = true
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: DS.Compose.autosaveDelay)
            guard !Task.isCancelled else { return }
            self?.saveLocally()
        }
    }

    func snapshot() -> ComposeDraft {
        var copy = draft
        copy.bodyArchive = ComposeText.archive(editor.attributedText)
        copy.plainText = editor.userText
        for field in [Field.to, .cc, .bcc] {
            if let text = typing[field], !text.trimmingCharacters(in: .whitespaces).isEmpty {
                let recipient = Recipient.parse(text)
                switch field {
                case .to: copy.toList.append(recipient)
                case .cc: copy.ccList.append(recipient)
                default: copy.bccList.append(recipient)
                }
            }
        }
        return copy
    }

    func saveLocally() {
        let current = snapshot()
        draft.plainText = current.plainText
        draft.bodyArchive = current.bodyArchive
        if current.hasContent { ComposeDraftStore.save(current) }
    }

    /// Every 15 s while open: the provider's Drafts gets the latest version.
    func startProviderSync() {
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: DS.Compose.providerSyncInterval)
                guard let self, !Task.isCancelled else { return }
                await self.syncToProvider()
            }
        }
    }

    func stop() {
        recentPhotos.cancelPending()
        syncTask?.cancel()
        aiTask?.cancel()
        autosaveTask?.cancel()
    }

    func syncToProvider() async {
        guard dirtySinceSync, let api else { return }
        let current = snapshot()
        guard current.hasContent, let message = await Self.message(for: current, includeDraftID: true) else { return }
        dirtySinceSync = false
        if let id = try? await api.saveDraft(message) {
            draft.providerDraftID = id
            ComposeDraftStore.save(snapshot())
        } else {
            dirtySinceSync = true
        }
    }

    /// The backend's message for a draft: HTML + text from the body, attachments as base64 (encoded off the main thread).
    static func message(for draft: ComposeDraft, includeDraftID: Bool) async -> ComposeAPI.Message? {
        let body = draft.bodyArchive.flatMap(ComposeText.unarchive) ?? ComposeText.plain(draft.plainText)
        let output = ComposeExport.export(body, collapsedQuote: draft.quoted)
        let inline = output.inlineImages.map { (contentID: $0.contentID, data: $0.data) }
        let attachments = draft.attachments
        let draftID = draft.id
        let files = await Task.detached(priority: .userInitiated) { () -> [ComposeAPI.AttachmentBody] in
            var files: [ComposeAPI.AttachmentBody] = []
            for attachment in attachments {
                guard let outgoing = attachment.outgoingData(draftID: draftID) else { continue }
                files.append(.init(filename: outgoing.filename, contentType: outgoing.contentType, data: outgoing.data.base64EncodedString()))
            }
            for image in inline {
                files.append(.init(filename: image.contentID.components(separatedBy: "@")[0] + ".jpg", contentType: "image/jpeg",
                                   data: image.data.base64EncodedString(), contentId: image.contentID))
            }
            return files
        }.value
        return ComposeAPI.Message(
            accountId: draft.from,
            draftId: includeDraftID ? draft.providerDraftID : nil,
            to: draft.toList.map(\.headerValue),
            cc: draft.ccList.map(\.headerValue),
            bcc: draft.bccList.map(\.headerValue),
            subject: draft.subject,
            body: output.text,
            html: body.length > 0 ? output.html : nil,
            attachments: files,
            replyToId: draft.replyToID
        )
    }

    // MARK: Write with AI (states 5 and 6)

    func openAI() {
        aiError = nil
        if ai == .pending { acceptAIDraft() }
        panel = nil
        editor.showPanel(nil, content: EmptyView())
        ai = .prompt
    }

    /// Closing the card without using a draft puts the body back exactly as it was.
    func closeAI() {
        aiTask?.cancel()
        if let aiSnapshot, ai != .idle {
            editor.restore(aiSnapshot)
        }
        aiSnapshot = nil
        ai = .idle
        aiError = nil
    }

    func writeIt(refine: Refine? = nil) {
        let prompt = aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        aiError = nil
        if aiSnapshot == nil { aiSnapshot = NSAttributedString(attributedString: editor.attributedText) }
        let existing = aiSnapshot.map(ComposeText.userText) ?? ""
        let request = ComposeAPI.DraftRequest(
            prompt: prompt,
            tone: aiTone.rawValue,
            fromAccount: draft.from,
            recipients: draft.toList.map(\.headerValue) + draft.ccList.map(\.headerValue),
            subject: draft.subject,
            threadMessageIds: draft.replyToID.map { [$0] } ?? [],
            existingBody: existing,
            refine: refine?.rawValue,
            previousDraft: refine == nil ? nil : editor.userText
        )
        lastAIRequest = request
        ai = .streaming
        editor.resign()
        editor.scrollToTop()
        aiTask?.cancel()
        aiTask = Task { [weak self] in await self?.stream(request) }
    }

    func tryAgain() {
        guard lastAIRequest != nil else { return }
        writeIt()
    }

    func editPrompt() {
        aiTask?.cancel()
        ai = .prompt
    }

    private func stream(_ request: ComposeAPI.DraftRequest) async {
        var text = ""
        var lastFlush = ContinuousClock.now
        let pieces = api?.streamDraft(request) ?? Self.previewStream(request)
        do {
            for try await piece in pieces {
                try Task.checkCancellation()
                text += piece
                if ContinuousClock.now - lastFlush >= DS.Compose.streamFlush {
                    editor.replaceUserRegion(with: text)
                    editor.scrollToTop()
                    lastFlush = .now
                }
            }
            guard !Task.isCancelled else { return }
            editor.replaceUserRegion(with: text)
            editor.scrollToTop()
            ai = .pending
            AccessibilityNotification.Announcement("Draft written by AI, editable").post()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if let aiSnapshot { editor.restore(aiSnapshot) }
            aiError = (error as? ComposeAPI.AIError)?.errorDescription ?? ComposeAPI.AIError.failed.errorDescription
            ai = .prompt
        }
    }

    /// Use this draft (or Send while it's pending): the outline and tag go, the text stays.
    /// Use this draft: back to writing (state 2), keyboard up at the end of the text.
    func useAIDraft() {
        acceptAIDraft()
        editor.focus(atUserEnd: true)
    }

    func acceptAIDraft() {
        aiTask?.cancel()
        aiSnapshot = nil
        ai = .idle
    }

    // MARK: Helpers

    static let lastFromKey = "compose.lastFrom"

    /// TODO(spec): C7 inserts the From account's signature, but Settings has no signature editor yet.
    /// Until it does, a signature saved under `compose.signature.<account id>` is used, and none otherwise.
    static func signature(for accountID: String) -> String {
        UserDefaults.standard.string(forKey: "compose.signature.\(accountID)") ?? ""
    }

    static let previewContacts: [ComposeAPI.Contact] = [
        .init(name: "Priya Shah", email: "priya.shah@outlook.example", score: 3),
        .init(name: "Priya Patel", email: "priya.p@gmail.example", score: 2),
        .init(name: "Leila Haddad", email: "leila@studio.example", score: 1),
    ]

    /// Previews and preview data have no backend: a canned draft streams in so the states can be seen.
    static func previewStream(_ request: ComposeAPI.DraftRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let name = request.recipients.first.map { Recipient.parse($0).firstName } ?? ""
                let text = "Hi \(name),\n\nThursday at 2 PM works for me. Could you send the deck over beforehand? I'd like to check the pipeline numbers before we meet.\n\nThanks,\nDan"
                for word in text.split(separator: " ", omittingEmptySubsequences: false) {
                    try? await Task.sleep(for: .milliseconds(25))
                    continuation.yield(String(word) + " ")
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
