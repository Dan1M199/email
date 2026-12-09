import SwiftUI

struct AskView: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts

    @State private var input = ""
    @State private var pendingQuestion: String?
    @FocusState private var inputFocused: Bool

    private let bottomAnchor = "ask-bottom"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.stackAsk) {
                    TabTitle(title: "Ask", subline: "Searches Gmail, iCloud and Outlook") {
                        if !store.askTurns.isEmpty {
                            Button("Clear") {
                                withAnimation(DS.Motion.quick) { store.askTurns.removeAll() }
                            }
                            .font(DS.Font.bitter(14, .extraBold, relativeTo: .subheadline))
                            .foregroundStyle(DS.Color.link)
                            .frame(minHeight: DS.Size.minHit)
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

                    tryAsking
                    Color.clear.frame(height: 1).id(bottomAnchor)
                }
                .padding(.horizontal, DS.Space.screenH)
                .padding(.top, DS.Space.topInset)
                .padding(.bottom, 200)
                .contentShape(Rectangle())
                .onTapGesture { inputFocused = false }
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
                BottomFade(height: 190)
                    .ignoresSafeArea(.container, edges: .bottom)
                askInput
                    .padding(.horizontal, DS.Space.rowPadH)
                    .padding(.bottom, inputFocused ? DS.Space.rowGap : DS.Size.barItem + DS.Space.inner)
            }
            .animation(DS.Motion.standard, value: inputFocused)
        }
        .onChange(of: router.askFocusRequest) {
            inputFocused = true
        }
        .onChange(of: router.tab) { _, tab in
            if tab != .ask { inputFocused = false }
        }
    }

    // MARK: - Try asking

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
                            .padding(.vertical, 10)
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

    private var askInput: some View {
        HStack(spacing: DS.Space.rowGap) {
            TextField(text: $input) {
                Text("Ask your inbox anything").foregroundStyle(DS.Color.muted)
            }
                .font(DS.Font.bitter(16, .regular))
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
        .padding(.leading, 18)
        .padding(.trailing, 6)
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
        withAnimation(DS.Motion.quick) { pendingQuestion = question }
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            withAnimation(DS.Motion.standard) {
                pendingQuestion = nil
                store.ask(question)
            }
        }
    }
}

// MARK: - Pieces

private struct QuestionBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .font(DS.Font.bitter(16, .semibold))
            .lineHeight(.multiple(factor: 1.4))
            .foregroundStyle(DS.Color.bg)
            .padding(.vertical, 14)
            .padding(.horizontal, 18)
            .background(DS.Color.ink, in: .ds(DS.Radius.r24))
            .frame(maxWidth: 324, alignment: .trailing)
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
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: DS.Icon.label, weight: .semibold))
                Text(qa.sourceIDs.count == 1 ? "Answer from 1 email" : "Answer from \(qa.sourceIDs.count) emails")
                    .font(DS.Font.bitter(13, .extraBold, relativeTo: .footnote))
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
        .padding(DS.Space.cardPadAnswer)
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
                        .font(DS.Font.bitter(14, .extraBold, relativeTo: .subheadline))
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
            .padding(.vertical, 10)
            .padding(.horizontal, DS.Space.inner)
            .background(DS.Color.sunkenSoft, in: .ds(DS.Radius.r22))
        }
        .buttonStyle(PressableStyle(scale: 0.98))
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
        let mails = ids.compactMap { store.mail(id: $0) }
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
        return ForEach(mails) { mail in
            MailListRow(mail: mail, context: ids)
        }
    }
}

/// Shimmering skeleton shown while the answer is "thinking".
private struct AnswerSkeleton: View {
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.inner) {
            block(width: 140, height: 14)
            block(width: 220, height: 28)
            block(width: nil, height: 14)
            block(width: 180, height: 14)
            block(width: nil, height: 60, radius: DS.Radius.r22)
        }
        .padding(DS.Space.cardPadAnswer)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Color.card, in: .ds(DS.Radius.r30))
        .opacity(dim ? 0.55 : 1)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { dim = true }
        }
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
