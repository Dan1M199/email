import SwiftUI

struct CleanupView: View {
    enum Segment: String, CaseIterable {
        case subscriptions, oldPromos, large

        var title: String {
            switch self {
            case .subscriptions: "Subscriptions"
            case .oldPromos: "Old promos"
            case .large: "Large"
            }
        }
    }

    @Environment(MailStore.self) private var store
    @Environment(UndoCenter.self) private var toasts

    @State private var segment = Segment.subscriptions
    @State private var showReview = false
    @State private var runTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                ScreenHeader(title: "Cleanup")
                countCard
                SegmentedControl(options: Segment.allCases, selection: $segment, size: .compact) { $0.title }
                senderList
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
            .padding(.bottom, DS.Space.cardPadHero)
        }
        .scrollIndicators(.hidden)
        .background(DS.Color.bg)
        .stagedFocus(showReview)
        .sheet(isPresented: $showReview) {
            ReviewSheet(senders: activeSenders(in: Segment.allCases)) { count in
                showReview = false
                archiveAll(count: count)
            }
            .dsSheetPresentation()
        }
        .onDisappear { runTask?.cancel() }
    }

    // MARK: - Count card (C6)

    private var countCard: some View {
        HeroCard {
            switch store.cleanup.phase {
            case .suggestions:
                if store.cleanup.remaining > 0 {
                    Text(store.cleanup.remaining.formatted())
                        .textStyle(.displayNum)
                        .contentTransition(.numericText())
                    Text("emails you can clear, from \(store.cleanupData.senderCount) senders you never open")
                        .font(DS.Font.bitter(15, .semibold, relativeTo: .callout))
                    HStack(spacing: DS.Space.rowGap) {
                        OnPrimaryButton("Archive all") { archiveAll(count: store.cleanup.remaining) }
                        OnPrimaryButton("Review first", variant: .secondary) { showReview = true }
                    }
                } else {
                    nothingToClean
                }
            case let .running(progress, total):
                Text("Archiving \(total.formatted())…")
                    .textStyle(.titleS)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(DS.Color.onPrimarySoft)
                        Capsule()
                            .fill(DS.Color.onPrimary)
                            .frame(width: proxy.size.width * progress)
                    }
                }
                .frame(height: 8)
                .accessibilityLabel("Archiving, \(Int(progress * 100)) percent")
            case let .done(archived):
                Text(store.cleanup.remaining.formatted())
                    .textStyle(.displayNum)
                    .contentTransition(.numericText())
                Text("Inbox lighter by \(archived.formatted()) emails")
                    .font(DS.Font.bitter(15, .semibold, relativeTo: .callout))
                if store.cleanup.remaining > 0 {
                    // A partial "Review first" run leaves the rest one tap away.
                    HStack(spacing: DS.Space.rowGap) {
                        OnPrimaryButton("Archive the rest") { archiveAll(count: store.cleanup.remaining) }
                        OnPrimaryButton("Review", variant: .secondary) { showReview = true }
                    }
                }
            }
        }
        .animation(DS.Motion.emphasis, value: store.cleanup.phase)
        .animation(DS.Motion.emphasis, value: store.cleanup.remaining)
    }

    private var nothingToClean: some View {
        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            Image(systemName: "checkmark")
                .font(.system(size: DS.Icon.button, weight: .bold))
            Text("Nothing to clean").textStyle(.titleS)
            Text("We’ll let you know when a noisy sender shows up.")
                .font(DS.Font.bitter(15, .semibold, relativeTo: .callout))
        }
    }

    /// Runs on the backend in M8; here it animates progress, then counts down with Undo for 10 s.
    private func archiveAll(count: Int) {
        guard count > 0 else { return }
        let before = store.cleanup
        runTask?.cancel()
        runTask = Task {
            let steps = 20
            for step in 1...steps {
                store.cleanup.phase = .running(progress: Double(step) / Double(steps), total: count)
                try? await Task.sleep(for: .milliseconds(60))
                if Task.isCancelled { break }
            }
            store.cleanup.remaining = max(before.remaining - count, 0)
            store.cleanup.phase = .done(archived: count)
            if count >= before.remaining {
                store.cleanup.cleared.formUnion(activeSenders(in: Segment.allCases).map(\.id))
            }
            toasts.show("\(count.formatted()) archived", duration: .seconds(10)) {
                store.cleanup = before
            }
        }
    }

    // MARK: - Senders

    private func senders(for segment: Segment) -> [CleanupSender] {
        switch segment {
        case .subscriptions: store.cleanupData.subscriptions
        case .oldPromos: store.cleanupData.oldPromos
        case .large: store.cleanupData.large
        }
    }

    private func activeSenders(in segments: [Segment]) -> [CleanupSender] {
        segments.flatMap(senders(for:)).filter { !store.cleanup.cleared.contains($0.id) }
    }

    @ViewBuilder
    private var senderList: some View {
        let list = activeSenders(in: [segment])
        if list.isEmpty {
            EmptyStateCard(icon: .sf("checkmark"), title: "All tidy", message: "Nothing left in \(segment.title.lowercased()).")
        } else {
            LazyVStack(spacing: DS.Space.rowGap) {
                ForEach(list) { sender in
                    senderRow(sender)
                }
            }
            .animation(DS.Motion.standard, value: store.cleanup.cleared)
        }
    }

    private func senderRow(_ sender: CleanupSender) -> some View {
        let isSubscription = segment == .subscriptions
        let done = store.cleanup.unsubscribed.contains(sender.id)
        return HStack(spacing: DS.Space.inner) {
            Avatar(initials: sender.initials, email: sender.email)
            VStack(alignment: .leading, spacing: 0) {
                Text(sender.name)
                    .textStyle(.bodyStrong)
                    .lineLimit(1)
                    .frame(minHeight: DS.MailRow.senderHeight)
                Text(sender.meta)
                    .textStyle(.caption)
                    .foregroundStyle(DS.Color.muted)
                    .frame(minHeight: DS.MailRow.lineHeight)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isSubscription {
                StatusButton(title: "Unsubscribe", doneTitle: "Unsubscribed", isDone: done) {
                    store.cleanup.unsubscribed.insert(sender.id)
                    Quieted.record(sender.email, emails: sender.count)
                    toasts.show("Unsubscribed") {
                        store.cleanup.unsubscribed.remove(sender.id)
                        Quieted.forget(sender.email)
                    }
                }
            } else {
                StatusButton(title: "Archive", doneTitle: "Archived", isDone: false) {
                    let before = store.cleanup
                    store.cleanup.cleared.insert(sender.id)
                    store.cleanup.remaining = max(store.cleanup.remaining - sender.count, 0)
                    toasts.show("Archived \(sender.count) from \(sender.name)") { store.cleanup = before }
                }
            }
        }
        .padding(.vertical, DS.Space.rowPadV)
        .padding(.leading, DS.Space.rowPadH)
        .padding(.trailing, DS.Space.inner)
        .background(DS.Color.card, in: .ds(DS.Radius.r24))
        .transition(.opacity.combined(with: .move(edge: .leading)))
    }
}

// MARK: - Review sheet

/// "Review first": everything grouped by sender and pre-checked; uncheck to keep (C6).
private struct ReviewSheet: View {
    let senders: [CleanupSender]
    let onArchive: (Int) -> Void

    @State private var unchecked: Set<String> = []

    private var selectedCount: Int {
        senders.filter { !unchecked.contains($0.id) }.reduce(0) { $0 + $1.count }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.stack) {
            Text("Review first").textStyle(.heading)
            ScrollView {
                LazyVStack(spacing: DS.Space.rowGap) {
                    ForEach(senders) { sender in
                        let isOn = !unchecked.contains(sender.id)
                        Button {
                            unchecked.formSymmetricDifference([sender.id])
                        } label: {
                            HStack(spacing: DS.Space.inner) {
                                Avatar(initials: sender.initials, email: sender.email, diameter: DS.Size.avatarChip, isSelected: isOn)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(sender.name).textStyle(.bodyStrong).lineLimit(1)
                                    Text(sender.meta).textStyle(.caption).foregroundStyle(DS.Color.muted).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(DS.Color.ink)
                            .padding(.vertical, DS.Space.s8)
                            .padding(.horizontal, DS.Space.inner)
                            .background(DS.Color.card, in: .ds(DS.Radius.r22))
                        }
                        .buttonStyle(PressableStyle(scale: 0.98))
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            PrimaryButton(
                title: selectedCount == 0 ? "Nothing selected" : "Archive \(selectedCount.formatted()) emails",
                isEnabled: selectedCount > 0
            ) {
                onArchive(selectedCount)
            }
        }
        .padding(DS.Space.sheet)
    }
}
