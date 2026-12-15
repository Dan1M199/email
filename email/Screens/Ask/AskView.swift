import SwiftUI
import UIKit

struct AskView: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppSession.self) private var session: AppSession?
    @AppStorage(Prefs.cloudAsk) private var cloudAsk: Bool?
    @State private var consentQuestion: String?
    @State private var showConsent = false
    @State private var input = ""
    @State private var completions: [AskCompletion] = []
    @State private var sample: (filter: FilterState, count: Int, offsets: [Int])?
    private var query: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var previous: String? { store.askTurns.last { $0.question != "Show all matching emails" }?.question }
    private var isQuestion: Bool { AskCompletion.isQuestion(query, hasPrevious: previous != nil) }
    @State private var request: Task<Void, Never>?
    @State private var candidateIDs: [String] = []
    @State private var pendingQuestion: String?
    @FocusState private var inputFocused: Bool

    private let bottomAnchor = "ask-bottom"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.stack) {
                    TabTitle(title: "Ask", subline: "your inbox anything, or just search") {
                        if !store.askTurns.isEmpty || pendingQuestion != nil {
                            Button {
                                withAnimation(DS.Motion.quick) { clear() }
                            } label: {
                                Text("Clear")
                                    .textStyle(DS.TextStyle.label.weight(.extraBold))
                                    .foregroundStyle(DS.Color.link)
                                    .frame(minWidth: DS.Size.minHit, minHeight: DS.Size.minHit)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableStyle())
                        }
                    }

                    ForEach(store.askTurns) { turn in
                        QuestionBubble(text: turn.question)
                        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                            if let notice = turn.notice {
                                Text(notice).textStyle(.caption).foregroundStyle(DS.Color.muted)
                            }
                            AskResponseView(turn: turn, onAsk: submit)
                        }
                        .id(turn.id)
                    }

                    if let pendingQuestion {
                        QuestionBubble(text: pendingQuestion)
                        AnswerSkeleton()
                        if let id = candidateIDs.first, let source = store.mail(id: id) {
                            Text("Checking “\(source.subject)”")
                                .textStyle(.caption).foregroundStyle(DS.Color.muted).lineLimit(1)
                        }
                    }

                    if showsExamples {
                        AskExamplesCard(onPick: pick)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: DS.Space.s8)))
                    } else if query.isEmpty {
                        tryAsking
                    }
                    Color.clear.frame(height: 1).id(bottomAnchor)
                }
                .padding(.horizontal, DS.Space.screenH)
                .padding(.top, DS.Space.topInset)
                .padding(.bottom, DS.Fade.ask)
                .contentShape(Rectangle())
                .onTapGesture { inputFocused = false }
                .animation(DS.Motion.quick, value: showsExamples)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .onChange(of: store.askTurns.count) { old, new in
                guard new > old, let last = store.askTurns.last else { return }
                withAnimation(DS.Motion.standard) { proxy.scrollTo(last.id, anchor: .top) }
            }
            .onChange(of: pendingQuestion) { _, question in
                guard question != nil else { return }
                withAnimation(DS.Motion.standard) { proxy.scrollTo(bottomAnchor, anchor: .bottom) }
            }
            .onChange(of: router.scrollToTopRequest) {
                guard router.tab == .ask, let first = store.askTurns.first else { return }
                withAnimation(DS.Motion.standard) { proxy.scrollTo(first.id, anchor: .top) }
            }
        }
        .background(DS.Color.bg)
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                // Fade sits behind the input (and the bottom bar), never over it.
                // With the keyboard up there's no bar to clear, so the fade only covers the input's
                // own band; the full height would wash out the content just above it.
                BottomFade(height: inputFocused ? DS.Size.fieldAsk + DS.Space.s32 : DS.Fade.ask)
                VStack(spacing: DS.Space.rowGap) {
                    if inputFocused && !completions.isEmpty && pendingQuestion == nil {
                        AskCompletionMenu(options: completions, choose: choose)
                    }
                    HStack(spacing: DS.Space.rowGap) {
                        if inputFocused {
                            collapseButton
                                .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                        }
                        AskField(input: $input, focus: $inputFocused, question: isQuestion,
                                 busy: pendingQuestion != nil, mic: {
                            toasts.show("Voice input arrives in a later build. Try the keyboard mic.")
                        }, send: { submit(input) })
                    }
                }
                .padding(.horizontal, DS.Space.rowPadH)
                .padding(.bottom, inputFocused ? DS.Space.rowGap : DS.Size.barItem + DS.Space.inner)
            }
            .animation(DS.Motion.resolve(DS.Motion.standard, reduceMotion: reduceMotion), value: inputFocused)
        }
        .task(id: CompletionKey(text: inputFocused && pendingQuestion == nil ? query : "",
                                filter: store.filter, count: store.mails.count)) {
            completions = []
            guard inputFocused, pendingQuestion == nil, !query.isEmpty else {
                sample = nil
                return
            }
            guard (2...100).contains(query.count) else { return }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard !Task.isCancelled else { return }
            let inbox = store.mails
            if sample?.count != inbox.count || sample?.filter != store.filter {
                sample = (store.filter, inbox.count, AskCompletion.recent(in: inbox, include: eligible))
            }
            guard let sample else { return }
            completions = AskCompletion.options(for: query, question: isQuestion,
                                                mails: sample.offsets.lazy.map { inbox[$0] }, include: eligible)
        }
        .alert("Use Claude for Ask?", isPresented: $showConsent, presenting: consentQuestion) { question in
            Button("Allow Claude") { resolveConsent(true, question) }
            Button("Search without Claude", role: .cancel) { resolveConsent(false, question) }
        } message: { _ in
            Text("Paper Mail may send your questions, follow-up context and relevant email excerpts to Anthropic. You can change this in Settings → AI sorting.")
        }
        .onChange(of: inputFocused) { router.askInputFocused = inputFocused }
        .onChange(of: router.askFocusRequest, initial: true) { _, request in
            guard router.tab == .ask, request > 0 else { return }
            inputFocused = true
        }
        .onChange(of: store.filter) {
            if router.tab == .ask, pendingQuestion != nil { clear() }
        }
        .onChange(of: router.tab) { _, tab in
            guard tab != .ask else { return }
            clear()
            inputFocused = false
            // A focus set and cleared before the keyboard finishes rising can leave it up over the
            // Inbox; resigning outright guarantees it never outlives the tab.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    // MARK: - Examples (empty state)

    /// Nothing asked and nothing typed: show what Ask can do.
    private var showsExamples: Bool {
        store.askTurns.isEmpty && pendingQuestion == nil
            && input.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// An example goes into the box (not sent), so it can be edited first.
    private func pick(_ question: String) {
        input = question
        inputFocused = true
    }

    // MARK: - Try asking (follow-ups under an answer)

    @ViewBuilder
    private var tryAsking: some View {
        let asked = Set(store.askTurns.map { $0.question.lowercased() })
        let prompts = suggestions.filter { !asked.contains($0.lowercased()) }.prefix(3)
        if !prompts.isEmpty && pendingQuestion == nil {
            VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                GroupLabel(title: "Try asking")
                ForEach(prompts, id: \.self) { prompt in
                    Button { submit(prompt) } label: {
                        Text(prompt)
                            .textStyle(DS.TextStyle.label.weight(.bold))
                            .multilineTextAlignment(.leading)
                            .foregroundStyle(DS.Color.ink)
                            .padding(.vertical, DS.Space.s12)
                            .padding(.horizontal, DS.Space.rowPadH)
                            .frame(maxWidth: .infinity, minHeight: DS.Size.minHit, alignment: .leading)
                            .background(DS.Color.card, in: .ds(DS.Radius.r22))
                    }
                    .buttonStyle(PressableStyle(scale: 0.98))
                    .disabled(pendingQuestion != nil)
                }
            }
            .padding(.top, DS.Space.rowGap)
        }
    }

    // MARK: - Input

    /// Shown while typing: puts the keyboard away so the bottom bar comes back (to change tabs or
    /// just read). Tapping empty space or scrolling does the same, but neither is visible.
    private var collapseButton: some View {
        Button {
            inputFocused = false
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: DS.Icon.small, weight: .semibold))
                .foregroundStyle(DS.Color.ink)
                .frame(width: DS.Size.fieldAsk, height: DS.Size.fieldAsk)
                .background(DS.Color.card, in: Circle())
                .overlay { Circle().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Hide keyboard")
    }

    private struct CompletionKey: Equatable {
        let text: String
        let filter: FilterState
        let count: Int
    }

    private func eligible(_ mail: Mail) -> Bool {
        mail.isInInbox && mail.snoozedUntil == nil && store.filter.matches(mail, scope: .all)
    }

    private func choose(_ option: AskCompletion) {
        guard pendingQuestion == nil else { return }
        switch option {
        case .fill(let prompt): pick(prompt)
        case .search(let text): submit(text)
        case .sender, .subject:
            let hits = store.mails.filter { $0.isInInbox && $0.snoozedUntil == nil && option.matches($0) }
            let title: String
            if case .sender(let name, _) = option {
                title = "From " + name
            } else {
                title = "Subject contains “" + query + "”"
            }
            let matches = store.filter.apply(to: hits, scope: .all).map(\.id)
            input = ""
            inputFocused = false
            if matches.isEmpty {
                store.askTurns.append(AskTurn(question: title, response: .notFound(closestIDs: [])))
            } else {
                store.showResults(title: matches.count == 1 ? "1 email" : "\(matches.count) emails",
                                  ids: matches, question: title)
            }
        }
    }

    private var suggestions: [String] {
        guard store.sync != nil else { return store.askLibrary.map(\.question) }
        let recent = store.mails.lazy.filter { $0.snoozedUntil == nil && store.filter.matches($0, scope: .all) }.prefix(60)
        var prompts: [String] = []
        for mail in recent {
            if mail.category == .bills || mail.subject.localizedCaseInsensitiveContains("due") {
                prompts.append("When is my bill from \(mail.fromName) due?")
            } else if mail.category == .people || mail.category == .needsReply {
                prompts.append("What did \(mail.fromName) say most recently?")
            } else if mail.subject.localizedCaseInsensitiveContains("shipped") {
                prompts.append("When will my package from \(mail.fromName) arrive?")
            }
            if prompts.count >= 3 { break }
        }
        return prompts.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private func clear() {
        request?.cancel()
        request = nil
        pendingQuestion = nil
        candidateIDs = []
        store.askTurns.removeAll()
    }

    private func resolveConsent(_ allowed: Bool, _ question: String) {
        cloudAsk = allowed
        consentQuestion = nil
        submit(question)
    }

    private func submit(_ text: String) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, pendingQuestion == nil else { return }
        guard question.count <= 1000 else {
            toasts.show("Keep your question under 1,000 characters.")
            return
        }
        input = ""
        inputFocused = false
        guard let session, let sync = store.sync else {
            withAnimation(DS.Motion.standard) { store.ask(question) }
            return
        }
        let asking = AskCompletion.isQuestion(question, hasPrevious: previous != nil)
        if cloudAsk == nil && asking {
            consentQuestion = question
            showConsent = true
            return
        }
        let query = AskRequest(question: question, previous: previous, filter: store.filter,
                               cloudAI: asking && cloudAsk == true)
        pendingQuestion = question
        request = Task { @MainActor in
            let turn: AskTurn
            do {
                let result = try await session.api.ask(query) { ids in
                    if !Task.isCancelled { candidateIDs = ids }
                }
                if result.matches.contains(where: { store.mail(id: $0) == nil }) {
                    await sync.sync()
                }
                turn = result.turn(for: question, store: store)
            } catch {
                guard !Task.isCancelled else { return }
                turn = AskTurn(question: question, response: store.respond(to: question),
                               notice: "Ask couldn’t connect. Showing matches from downloaded mail.")
            }
            guard !Task.isCancelled else { return }
            withAnimation(DS.Motion.resolve(DS.Motion.standard, reduceMotion: reduceMotion)) {
                pendingQuestion = nil
                candidateIDs = []
                store.askTurns.append(turn)
            }
            request = nil
        }
    }
}

// MARK: - Pieces

/// The empty Ask screen's one card: four example questions, one per thing Ask does (dates in
/// notices, totals across receipts, orders in transit, plain keyword search). Tapping one fills the box.
private struct AskExamplesCard: View {
    let onPick: (String) -> Void

    private static let examples: [(icon: PMIcon, question: String, hint: String)] = [
        (.today, "When does my car registration expire?", "Finds the date inside a notice"),
        (.bills, "How much did I spend on Amazon in November?", "Adds up receipts, after refunds"),
        (.package, "Where's the package I ordered last week?", "Tracks orders across accounts"),
        (.ask, "uber receipts", "Or type a few words to search"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s8) {
            HStack(spacing: DS.Space.s8) {
                PMIconView(.sparkle, size: DS.Icon.label)
                    .foregroundStyle(DS.Color.link)
                Text("Things you can ask")
                    .textStyle(.cardTitle)
                    .foregroundStyle(DS.Color.ink)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(Self.examples.enumerated()), id: \.offset) { index, example in
                    if index > 0 {
                        Rectangle()
                            .fill(DS.Color.line)
                            .frame(height: DS.Border.hairline)
                            .padding(.leading, DS.Size.buttonXS + DS.Space.s12)
                    }
                    row(example.icon, example.question, example.hint)
                }
            }
        }
        .padding(DS.Space.s16)
        .background(DS.Color.card, in: .ds(DS.Radius.r30))
    }

    private func row(_ icon: PMIcon, _ question: String, _ hint: String) -> some View {
        Button { onPick(question) } label: {
            HStack(spacing: DS.Space.s12) {
                PMIconView(icon, size: DS.Icon.small)
                    .foregroundStyle(DS.Color.softInk)
                    .frame(width: DS.Size.buttonXS, height: DS.Size.buttonXS)
                    .background(DS.Color.soft, in: Circle())
                VStack(alignment: .leading, spacing: 0) {
                    Text(question)
                        .textStyle(DS.TextStyle.label.weight(.bold))
                        .foregroundStyle(DS.Color.ink)
                    Text(hint)
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                // Same cue as system search suggestions: this fills the field.
                Image(systemName: "arrow.up.left")
                    .font(.system(size: DS.Icon.label, weight: .semibold))
                    .foregroundStyle(DS.Color.muted)
            }
            .padding(.vertical, DS.Space.s12)
            .frame(minHeight: DS.Size.minHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .accessibilityLabel(question)
        .accessibilityHint("Puts this question in the box. \(hint).")
    }
}

private struct QuestionBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .textStyle(DS.TextStyle.bodyStrong.weight(.semibold))
            .foregroundStyle(DS.Color.bg)
            .padding(.vertical, DS.Space.s12)
            .padding(.horizontal, DS.Space.s16)
            .background(DS.Color.ink, in: .ds(DS.Radius.r24))
            .frame(maxWidth: DS.Size.questionWidth, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// Answer card, keyword results, or "couldn't find that" with closest matches.
private struct AskResponseView: View {
    let turn: AskTurn
    let onAsk: (String) -> Void
    @State private var showSources = false

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts

    var body: some View {
        switch turn.response {
        case let .answer(qa):
            answerCard(qa)
        case let .results(title, ids):
            resultsList(title: title, ids: ids)
        case let .notFound(closest):
            notFound(closest)
        }
    }

    private func answerCard(_ qa: AskQA) -> some View {
        let sources = qa.sourceIDs.compactMap { store.mail(id: $0) }
        return VStack(alignment: .leading, spacing: DS.Space.inner) {
            HStack(spacing: DS.Space.tight) {
                PMIconView(.sparkle, size: DS.Icon.label)
                Text(qa.sourceIDs.count == 1 ? "Answer from 1 email" : "Answer from \(qa.sourceIDs.count) emails")
                    .textStyle(DS.TextStyle.caption.weight(.extraBold))
            }
            .foregroundStyle(DS.Color.link)
            Text(qa.answer)
                .textStyle(.titleM)
            Text(qa.explanation)
                .textStyle(DS.TextStyle.body.weight(.regular).size(15, lineHeight: 22.5))
                .foregroundStyle(DS.Color.muted)
            if let source = sources.first {
                sourceChip(source, meta: qa.sourceMeta)
            }
            if sources.count > 1 {
                DisclosureGroup("Review all sources", isExpanded: $showSources) {
                    ForEach(sources) { mail in
                        sourceChip(mail, meta: qa.evidence?[mail.id] ?? mail.timeLabel)
                    }
                }
                .textStyle(.label)
                .tint(DS.Color.link)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.rowGap) { actions(qa, source: sources.first) }
                VStack(alignment: .leading, spacing: DS.Space.rowGap) { actions(qa, source: sources.first) }
            }
            Button {
                let ids = qa.matchingIDs ?? sources.map(\.id)
                store.showResults(title: ids.count == 1 ? "1 email" : "\(ids.count) emails",
                                  ids: ids, question: "Show all matching emails")
            } label: {
                Text("Show all matching emails")
                    .textStyle(DS.TextStyle.label.weight(.bold))
                    .foregroundStyle(DS.Color.link)
                    .frame(minHeight: DS.Size.minHit)
            }
            .buttonStyle(.plain)
        }
        .padding(DS.Space.cardPadHero)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Color.card, in: .ds(DS.Radius.r30))
    }

    private func sourceChip(_ mail: Mail, meta: String) -> some View {
        Button {
            router.openMessage(mail.id, in: [mail.id])
        } label: {
            HStack(spacing: DS.Space.inner) {
                Avatar(initials: mail.initials, email: mail.fromEmail, diameter: DS.Size.avatarChip)
                VStack(alignment: .leading, spacing: 0) {
                    Text(mail.subject)
                        .textStyle(DS.TextStyle.label.weight(.extraBold))
                        .lineLimit(1)
                    Text(meta)
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: DS.Icon.small, weight: .semibold))
                    .foregroundStyle(DS.Color.muted)
            }
            .foregroundStyle(DS.Color.ink)
            .padding(.vertical, DS.Space.s8)
            .padding(.horizontal, DS.Space.inner)
            .background(DS.Color.sunkenSoft, in: .ds(DS.Radius.r22))
        }
        .buttonStyle(PressableStyle(scale: 0.98) { store.sync?.prefetchBody(mail.id, urgent: true) })
        .onAppear { store.sync?.prefetchBody(mail.id) }
        .accessibilityLabel("Source: \(mail.subject), \(meta)")
    }

    @ViewBuilder
    private func actions(_ qa: AskQA, source: Mail?) -> some View {
        PrimaryButton(title: LocalizedStringKey(qa.action.label), size: .small) {
            perform(qa.action, source: source)
        }
        .fixedSize()
        if let source, qa.action.type != .open {
            OutlineButton(title: "Open email") {
                router.openMessage(source.id, in: [source.id])
            }
        }
    }

    private func perform(_ action: AskQA.Action, source: Mail?) {
        switch action.type {
        case .reminder:
            toasts.show("Reminders arrive in a later build")
        case .list:
            onAsk(action.payload ?? "")
        case .reply:
            guard let source else { return }
            router.openMessage(source.id, in: [source.id], prefill: action.payload)
        case .open:
            guard let source else { return }
            router.openMessage(source.id, in: [source.id])
        }
    }

    private func resultsList(title: String, ids: [String]) -> some View {
        let mails = store.messages(inOrder: ids)
        return VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            GroupLabel(title: LocalizedStringKey(title))
            mailRows(mails)
        }
    }

    private func notFound(_ closest: [String]) -> some View {
        let mails = closest.compactMap { store.mail(id: $0) }
        return VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                Text("I couldn’t find that in your mail")
                    .textStyle(.section)
                Text(mails.isEmpty ? "Try different words, or a sender’s name." : "Here are the closest matches.")
                    .textStyle(.caption)
                    .foregroundStyle(DS.Color.muted)
            }
            .padding(DS.Space.cardPadAnswer)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.Color.card, in: .ds(DS.Radius.r30))
            mailRows(mails)
        }
    }

    private func mailRows(_ mails: [Mail]) -> some View {
        let ids = mails.map(\.id)
        return LazyVStack(spacing: DS.Space.rowGap) {
            ForEach(mails) { mail in
                MailListRow(mail: mail, context: ids)
            }
        }
    }
}

/// Shimmering skeleton shown while the answer is "thinking".
private struct AnswerSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.inner) {
            block(width: 140, height: 14)
            block(width: 220, height: 28)
            block(width: nil, height: 14)
            block(width: 180, height: 14)
            block(width: nil, height: 60, radius: DS.Radius.r22)
        }
        .padding(DS.Space.cardPadHero)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Color.card, in: .ds(DS.Radius.r30))
        .shimmer()
        .accessibilityElement()
        .accessibilityLabel("Searching your mail")
    }

    private func block(width: CGFloat?, height: CGFloat, radius: CGFloat? = nil) -> some View {
        RoundedRectangle(cornerRadius: radius ?? height / 2, style: .continuous)
            .fill(DS.Color.sunken)
            .frame(maxWidth: width ?? .infinity)
            .frame(height: height)
    }
}
