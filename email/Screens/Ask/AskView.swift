import SwiftUI
import UIKit

struct AskView: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var input = ""
    @State private var pendingQuestion: String?
    @FocusState private var inputFocused: Bool

    private let bottomAnchor = "ask-bottom"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.stack) {
                    TabTitle(title: "Ask", subline: "your inbox anything, or just search") {
                        if !store.askTurns.isEmpty {
                            Button {
                                withAnimation(DS.Motion.quick) { store.askTurns.removeAll() }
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
                        AskResponseView(turn: turn, onAsk: submit)
                            .id(turn.id)
                    }

                    if let pendingQuestion {
                        QuestionBubble(text: pendingQuestion)
                        AnswerSkeleton()
                    }

                    if showsExamples {
                        AskExamplesCard(onPick: pick)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: DS.Space.s8)))
                    } else {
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
                HStack(spacing: DS.Space.s8) {
                    if inputFocused {
                        collapseButton
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                    }
                    askInput
                }
                    .padding(.horizontal, DS.Space.rowPadH)
                    .padding(.bottom, inputFocused ? DS.Space.rowGap : DS.Size.barItem + DS.Space.inner)
            }
            .animation(DS.Motion.resolve(DS.Motion.standard, reduceMotion: reduceMotion), value: inputFocused)
        }
        .onChange(of: inputFocused) { router.askInputFocused = inputFocused }
        .onChange(of: router.askFocusRequest) {
            guard router.tab == .ask else { return }
            inputFocused = true
        }
        .onChange(of: router.tab) { _, tab in
            guard tab != .ask else { return }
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
        let prompts = store.askLibrary.map(\.question).filter { !asked.contains($0.lowercased()) }
        if !prompts.isEmpty {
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

    private var askInput: some View {
        HStack(spacing: DS.Space.rowGap) {
            TextField(text: $input) {
                Text("Ask or search…").foregroundStyle(DS.Color.muted)
            }
                .font(DS.TextStyle.bodyL.font)
                .foregroundStyle(DS.Color.ink)
                .focused($inputFocused)
                .submitLabel(.search)
                .onSubmit { submit(input) }
            Button {
                toasts.show("Voice input arrives in a later build. Try the keyboard mic.")
            } label: {
                Image(systemName: "mic")
                    .font(.system(size: DS.Icon.small, weight: .semibold))
                    .foregroundStyle(DS.Color.softInk)
                    .frame(width: DS.Size.buttonXS, height: DS.Size.buttonXS)
                    .background(DS.Color.soft, in: Circle())
                    .frame(width: DS.Size.minHit, height: DS.Size.minHit)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Voice input")
        }
        .padding(.leading, DS.Space.s16)
        .padding(.trailing, DS.Space.s4)
        .frame(height: DS.Size.fieldAsk)
        .background(DS.Color.card, in: Capsule())
        .overlay { Capsule().strokeBorder(DS.Color.primary, lineWidth: DS.Border.emphasis) }
    }

    /// Shows the thinking skeleton immediately, then the answer (C9: skeleton within 100 ms).
    private func submit(_ text: String) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, pendingQuestion == nil else { return }
        input = ""
        inputFocused = false
        // Answers come from mail already on the phone, so they show at once (C11: no artificial wait).
        // TODO(spec): the AI path (M6) sets `pendingQuestion` to show the skeleton while it streams.
        withAnimation(DS.Motion.standard) { store.ask(question) }
    }
}

// MARK: - Pieces

/// The empty Ask screen's one card: four example questions, one per thing Ask does (dates in
/// notices, totals across receipts, orders in transit, plain keyword search). Tapping one fills the box.
private struct AskExamplesCard: View {
    let onPick: (String) -> Void

    // TODO(spec): C9 "Try asking" — build these from recent mail once Ask is on the AI path (M7).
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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.rowGap) { actions(qa, source: sources.first) }
                VStack(alignment: .leading, spacing: DS.Space.rowGap) { actions(qa, source: sources.first) }
            }
            Button {
                store.showResults(title: sources.count == 1 ? "1 email" : "\(sources.count) emails", ids: sources.map(\.id), question: "Show all matching emails")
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
        if let source {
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
                MailListRow(mail: mail, context: ids, zoomPrefix: "ask-\(turn.id)")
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
