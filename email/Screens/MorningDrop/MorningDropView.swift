import SwiftUI

/// Full-screen triage ritual (C10). × keeps progress; the Inbox card then offers "Resume".
struct MorningDropView: View {
    @Environment(MailStore.self) private var store
    @Environment(UndoCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dragOffset: CGSize = .zero
    @State private var armed: DropAction?
    @State private var replyingTo: Mail?
    @State private var finishPulse = false

    var body: some View {
        VStack(spacing: DS.Space.stack) {
            header
            progressBar
            if let session = store.drop, session.isFinished {
                DropDoneView(session: session) { dismiss() }
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
            } else if let mail = store.currentDropMail {
                cardStack(mail)
                actionRow(mail)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, DS.Space.screenH)
        .padding(.top, DS.Space.topInset)
        .foregroundStyle(DS.Color.ink)
        .background(DS.Color.bg)
        .overlay(alignment: .bottom) { ToastHost(bottomPadding: 104) }
        .animation(DS.Motion.standard, value: store.drop?.isFinished)
        .sensoryFeedback(.selection, trigger: armed) { _, new in new != nil }
        .sensoryFeedback(.success, trigger: store.drop?.isFinished ?? false) { _, new in new }
        .sheet(item: $replyingTo) { mail in
            DropReplySheet(mail: mail) {
                replyingTo = nil
                commit(.reply, on: mail)
            }
            .presentationDetents([.medium, .large])
            .presentationCornerRadius(DS.Radius.r36)
            .presentationBackground(DS.Color.bg)
        }
        .onAppear { store.startOrResumeDrop() }
        .onDisappear { toasts.dismiss() }
    }

    // MARK: - Header

    private var header: some View {
        ZStack {
            Text("Morning Drop")
                .textStyle(.section)
                .accessibilityAddTraits(.isHeader)
            HStack {
                IconButton(systemName: "xmark", accessibilityLabel: "Close Morning Drop") { dismiss() }
                Spacer()
                if let session = store.drop, !session.isFinished {
                    Text("\(min(session.cursor + 1, session.cardIDs.count)) of \(session.cardIDs.count)")
                        .textStyle(DS.TextStyle.label.weight(.extraBold))
                        .monospacedDigit()
                        .padding(.horizontal, DS.Space.s16)
                        .frame(minHeight: DS.Size.buttonS)
                        .background(DS.Color.card, in: Capsule())
                        .contentTransition(.numericText())
                }
            }
        }
    }

    private var progressBar: some View {
        let session = store.drop
        let total = max(session?.cardIDs.count ?? 1, 1)
        let done = session?.isFinished == true ? total : (session?.cursor ?? 0)
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(DS.Color.sunken)
                Capsule()
                    .fill(DS.Color.primary)
                    .frame(width: proxy.size.width * CGFloat(done) / CGFloat(total))
            }
        }
        .frame(height: 8)
        .animation(DS.Motion.standard, value: done)
        .accessibilityElement()
        .accessibilityLabel("\(done) of \(total) done")
    }

    // MARK: - Card stack

    private func cardStack(_ mail: Mail) -> some View {
        let remaining = store.drop?.remaining ?? 0
        return ZStack {
            if remaining > 2 {
                RoundedRectangle(cornerRadius: DS.Radius.r36, style: .continuous)
                    .fill(DS.Color.stack2)
                    .padding(.horizontal, DS.Space.s24)
                    .padding(.top, DS.Space.s32)
            }
            if remaining > 1 {
                RoundedRectangle(cornerRadius: DS.Radius.r36, style: .continuous)
                    .fill(DS.Color.stack1)
                    .padding(.horizontal, DS.Space.s12)
                    .padding(.top, DS.Space.s16)
                    .padding(.bottom, DS.Space.s16)
            }
            DropCard(mail: mail, armed: armed)
                .padding(.bottom, DS.Space.s32)
                .offset(dragOffset)
                .rotationEffect(.degrees(reduceMotion ? 0 : Double(dragOffset.width / 24)))
                .gesture(dragGesture(for: mail))
                .id(mail.id)
                .transition(.opacity)
        }
        .frame(maxHeight: .infinity)
    }

    /// Commit thresholds: 35% of width horizontally, 25% of height vertically (C10).
    private func dragGesture(for mail: Mail) -> some Gesture {
        DragGesture()
            .onChanged { value in
                dragOffset = value.translation
                armed = action(for: value.translation)
            }
            .onEnded { value in
                if let action = action(for: value.translation) {
                    fly(action, mail: mail)
                } else {
                    withAnimation(DS.Motion.standard) { dragOffset = .zero }
                    armed = nil
                }
            }
    }

    private func action(for translation: CGSize) -> DropAction? {
        let width: CGFloat = 360 * 0.35
        let height: CGFloat = 520 * 0.25
        if abs(translation.width) > abs(translation.height) {
            if translation.width < -width { return .archive }
            if translation.width > width { return .keep }
        } else {
            if translation.height < -height { return .snooze }
            if translation.height > height { return .reply }
        }
        return nil
    }

    // MARK: - Actions

    private func actionRow(_ mail: Mail) -> some View {
        HStack(alignment: .top, spacing: DS.Space.rowGap) {
            ForEach(DropAction.allCases) { action in
                let suggested = mail.drop?.suggestion == action
                Button {
                    fly(action, mail: mail)
                } label: {
                    VStack(spacing: DS.Space.s8) {
                        Image(systemName: action.systemImage)
                            .font(.system(size: DS.Icon.barLarge, weight: .semibold))
                            .foregroundStyle(suggested ? DS.Color.onPrimary : DS.Color.ink)
                            .frame(width: DS.Size.actionCircle, height: DS.Size.actionCircle)
                            .background(suggested ? DS.Color.primary : DS.Color.card, in: Circle())
                            .overlay {
                                if !suggested {
                                    Circle().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline)
                                }
                            }
                        Text(action.title)
                            .font(DS.Font.bitter(13, .extraBold, relativeTo: .footnote))
                            .foregroundStyle(DS.Color.ink)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(suggested ? "\(action.title), suggested" : action.title)
                .contextMenu {
                    if action == .snooze {
                        snoozeMenu(mail)
                    }
                }
            }
        }
        .padding(.top, DS.Space.rowGap)
    }

    @ViewBuilder
    private func snoozeMenu(_ mail: Mail) -> some View {
        ForEach([("Later today", 3), ("Tomorrow", 24), ("This weekend", 24 * 5), ("Next week", 24 * 7)], id: \.0) { title, hours in
            Button(title) {
                fly(.snooze, mail: mail, snoozeUntil: Calendar.current.date(byAdding: .hour, value: hours, to: .now))
            }
        }
    }

    /// Animates the card off in the action's direction, then records it.
    private func fly(_ action: DropAction, mail: Mail, snoozeUntil: Date? = nil) {
        if action == .reply {
            // Reply opens the draft; Send records it, Cancel puts the card back on top.
            withAnimation(DS.Motion.standard) { dragOffset = .zero }
            armed = nil
            replyingTo = mail
            return
        }
        guard !reduceMotion else {
            commit(action, on: mail, snoozeUntil: snoozeUntil)
            return
        }
        let target: CGSize = switch action {
        case .archive: CGSize(width: -600, height: dragOffset.height)
        case .keep: CGSize(width: 600, height: dragOffset.height)
        case .snooze: CGSize(width: dragOffset.width, height: -900)
        case .reply: .zero
        }
        withAnimation(.easeIn(duration: 0.22)) {
            dragOffset = target
        } completion: {
            commit(action, on: mail, snoozeUntil: snoozeUntil)
        }
    }

    private func commit(_ action: DropAction, on mail: Mail, snoozeUntil: Date? = nil) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            dragOffset = .zero
            armed = nil
        }
        withAnimation(DS.Motion.standard) {
            store.performDrop(action, on: mail, snoozeUntil: snoozeUntil)
        }
        toasts.show(action.pastTense, duration: .seconds(3)) {
            withAnimation(DS.Motion.standard) { store.undoLastDrop() }
        }
    }
}

// MARK: - Card

private struct DropCard: View {
    let mail: Mail
    let armed: DropAction?

    @Environment(MailStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.stack) {
            HStack(spacing: DS.Space.inner) {
                Avatar(initials: mail.initials, email: mail.fromEmail)
                VStack(alignment: .leading, spacing: 0) {
                    Text(mail.fromName)
                        .textStyle(.bodyStrong)
                        .lineLimit(1)
                        .frame(minHeight: DS.MailRow.senderHeight)
                    Text("\(store.accountName(id: mail.accountID)) · \(mail.timeLabel)")
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                        .frame(minHeight: DS.MailRow.lineHeight)
                }
            }
            Text(mail.subject)
                .textStyle(.titleS)
                .fixedSize(horizontal: false, vertical: true)
            Text(mail.drop?.summary ?? mail.summary ?? mail.snippet)
                .textStyle(DS.TextStyle.bodyL.size(16, lineHeight: 24.8))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let drop = mail.drop {
                VStack(alignment: .leading, spacing: DS.Space.tight) {
                    HStack(spacing: DS.Space.rowGap) {
                        PMIconView(.sparkle, size: DS.Icon.label)
                        Text("Suggested: \(drop.suggestion.title)")
                            .font(DS.Font.bitter(15, .extraBold, relativeTo: .callout))
                    }
                    Text(drop.reason)
                        .font(DS.Font.bitter(14, .regular, relativeTo: .subheadline))
                        .lineHeight(.multiple(factor: 1.4))
                }
                .foregroundStyle(DS.Color.softInk)
                .padding(.vertical, DS.Space.rowPadV)
                .padding(.horizontal, DS.Space.rowPadH)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.Color.soft, in: .ds(DS.Radius.r24))
            }
        }
        .padding(DS.Space.cardPadDrop)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DS.Color.card, in: .ds(DS.Radius.r36))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.r36, style: .continuous)
                .strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline)
        }
        .overlay(alignment: .top) {
            // The action's label fades in once the drag passes the commit threshold.
            if let armed {
                Text(armed.title)
                    .font(DS.Font.bitter(15, .extraBold, relativeTo: .callout))
                    .foregroundStyle(DS.Color.onPrimary)
                    .padding(.vertical, DS.Space.s8)
                    .padding(.horizontal, DS.Space.rowPadH)
                    .background(DS.Color.primary, in: Capsule())
                    .padding(.top, -DS.Space.s16)
                    .transition(.opacity)
            }
        }
        .animation(DS.Motion.quick, value: armed)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Done state

private struct DropDoneView: View {
    let session: DropSession
    let onBack: () -> Void

    @Environment(MailStore.self) private var store

    var body: some View {
        VStack(spacing: DS.Space.stack) {
            Spacer(minLength: 0)
            Image(systemName: "checkmark")
                .font(.system(size: 52, weight: .bold))
                .foregroundStyle(DS.Color.onPrimary)
                .frame(width: DS.Size.doneCheck, height: DS.Size.doneCheck)
                .background(DS.Color.primary, in: Circle())
                .accessibilityHidden(true)
            Text("All clear")
                .textStyle(.displayXL)
            Text("\(session.cardIDs.count) emails in \(elapsed)")
                .font(DS.Font.bitter(17, .semibold, relativeTo: .headline))
                .foregroundStyle(DS.Color.muted)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: DS.Space.rowGap), count: 4), spacing: DS.Space.rowGap) {
                ForEach([DropAction.archive, .keep, .snooze, .reply]) { action in
                    VStack(spacing: DS.Space.tight) {
                        Text("\(session.tallies[action] ?? 0)")
                            .textStyle(.titleS)
                        Text(action.pastTense)
                            .font(DS.Font.bitter(13, .bold, relativeTo: .footnote))
                            .foregroundStyle(DS.Color.muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .padding(.vertical, DS.Space.s12)
                    .padding(.horizontal, DS.Space.s4)
                    .frame(maxWidth: .infinity)
                    .background(DS.Color.card, in: .ds(DS.Radius.r24))
                    .accessibilityElement(children: .combine)
                }
            }
            Text("\(store.dropStreak)-day streak")
                .font(DS.Font.bitter(15, .extraBold, relativeTo: .callout))
                .foregroundStyle(DS.Color.softInk)
                .padding(.vertical, DS.Space.s8)
                .padding(.horizontal, DS.Space.rowPadH)
                .background(DS.Color.soft, in: Capsule())
            Spacer(minLength: 0)
            PrimaryButton(title: "Back to inbox", action: onBack)
        }
    }

    private var elapsed: String {
        let seconds = Int((session.finishedAt ?? .now).timeIntervalSince(session.startedAt))
        return Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}

// MARK: - Reply sheet

/// Half-height sheet with the AI draft filled in. Nothing sends on its own.
private struct DropReplySheet: View {
    let mail: Mail
    let onSend: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: String

    init(mail: Mail, onSend: @escaping () -> Void) {
        self.mail = mail
        self.onSend = onSend
        _draft = State(initialValue: mail.drop?.draft ?? mail.replies?.first ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.stack) {
            HStack {
                Button("Cancel") { dismiss() }
                    .font(DS.Font.bitter(15, .bold))
                    .foregroundStyle(DS.Color.link)
                    .frame(minHeight: DS.Size.minHit)
                Spacer()
                Text("Reply").textStyle(.section)
                Spacer()
                IconButton(.send, accessibilityLabel: "Send", variant: .filled, action: onSend)
            }
            Text("To \(mail.fromName) · \(mail.subject)")
                .textStyle(.caption)
                .foregroundStyle(DS.Color.muted)
                .lineLimit(1)
            TextEditor(text: $draft)
                .font(DS.Font.bitter(16, .regular))
                .foregroundStyle(DS.Color.ink)
                .scrollContentBackground(.hidden)
                .padding(DS.Space.inner)
                .background(DS.Color.card, in: .ds(DS.Radius.r24))
            Text("Demo mode: sending turns on once accounts are connected.")
                .textStyle(.caption)
                .foregroundStyle(DS.Color.muted)
        }
        .padding(DS.Space.screenH)
    }
}
