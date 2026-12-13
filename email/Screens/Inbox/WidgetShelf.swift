import SwiftUI

/// Inbox widget shelf (C3): 1 to 3 pages from Settings → Widgets, each one wide widget or two squares.
/// Every page matches the tallest so the shelf doesn't jump while paging.
struct WidgetShelf: View {
    @AppStorage(Prefs.shelfLayout) private var layout = ShelfLayout.standard
    @State private var page: Int? = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Each page's own height, measured at its natural size (never stretched, so it can shrink back).
    @State private var heights: [Int: CGFloat] = [:]

    private var current: Int { min(page ?? 0, max(layout.pages.count - 1, 0)) }

    var body: some View {
        VStack(spacing: DS.Space.rowGap) {
            ScrollView(.horizontal) {
                // Page gap equals the side margin so the next page never peeks in.
                HStack(alignment: .top, spacing: DS.Space.screenH) {
                    ForEach(Array(layout.pages.enumerated()), id: \.offset) { index, page in
                        ShelfPageView(page: page)
                            // Natural height, whatever the shelf's frame: the hero keeps its full size and
                            // widgets their row, so pages never stretch each other.
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[index] = $0 }
                            .containerRelativeFrame(.horizontal)
                            .id(index)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, DS.Space.screenH, for: .scrollContent)
            .padding(.horizontal, -DS.Space.screenH)
            // The shelf is as tall as the page on screen (the hero is taller than a row of widgets).
            .frame(height: heights[current] ?? WidgetCard<EmptyView>.height, alignment: .top)
            .animation(DS.Motion.resolve(DS.Motion.standard, reduceMotion: reduceMotion), value: heights[current])

            if layout.pages.count > 1 {
                PageDots(count: layout.pages.count, current: current)
            }
        }
        // Heights stay keyed by page: a page whose size changes reports again, and stale entries past the
        // last page are never read.
        .onChange(of: layout) {
            if (page ?? 0) >= layout.pages.count { page = 0 }
        }
    }
}

/// One page: a wide widget, or two squares (first `primary`, second `card`), each one row high.
struct ShelfPageView: View {
    let page: ShelfPage

    var body: some View {
        switch page {
        case let .wide(widget):
            ShelfWidgetView(widget: widget, slot: .wide)
        case let .squares(first, second):
            WidgetPair {
                ShelfWidgetView(widget: first, slot: .square, fill: .primary)
                ShelfWidgetView(widget: second, slot: .square, fill: .card)
            }
        }
    }
}

// MARK: - Needs you (wide) = the hero card

struct NeedsYouWidget: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @AppStorage(Prefs.aiSorting) private var aiSorting = true

    var body: some View {
        if !aiSorting || store.overnightSorted == nil {
            pausedCard
        } else {
            sortedCard
        }
    }

    @ViewBuilder
    private var sortedCard: some View {
        let needs = store.needsYouMails
        let reply = needs.count { $0.needsAction == .reply }
        let pay = needs.count { $0.needsAction == .pay }
        let sign = needs.count { $0.needsAction == .sign }
        let total = needs.count
        if total == 0 {
            allClearCard
        } else {
            HeroCard {
                HStack(spacing: DS.Space.rowGap) {
                    PMIconView(.sparkle, size: DS.Icon.small)
                    Text("Sorted \(store.overnightSorted ?? 0) new emails overnight")
                        .textStyle(.label)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Only the number rolls; the words stay put.
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(total.formatted())
                        .contentTransition(.numericText(value: Double(total)))
                    Text(total == 1 ? " needs you today" : " need you today")
                        // "need" ⇄ "needs" swaps instantly; a cross-fade would double the words.
                        .contentTransition(.identity)
                }
                .textStyle(.titleS)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(total == 1 ? "1 needs you today" : "\(total) need you today")
                chips(reply: reply, pay: pay, sign: sign)
                dropButton
            }
        }
    }

    private func chips(reply: Int, pay: Int, sign: Int) -> some View {
        // Wraps onto a second line at large Dynamic Type sizes instead of clipping.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Space.chipGap) { chipButtons(reply: reply, pay: pay, sign: sign) }
            VStack(alignment: .leading, spacing: DS.Space.chipGap) { chipButtons(reply: reply, pay: pay, sign: sign) }
        }
        // Chips snap to their new places (only a new chip fades in), so none slides across another.
        .transaction { $0.animation = nil }
    }

    /// A leaving chip goes at once and a new one fades in quickly, so chips never overlap while the
    /// row reflows after a mailbox switch.
    private static let chipTransition = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.12)),
        removal: .identity
    )

    @ViewBuilder
    private func chipButtons(reply: Int, pay: Int, sign: Int) -> some View {
        if reply > 0 {
            Button { open(.reply) } label: { HeroChip(title: "\(reply) to reply") }
                .buttonStyle(PressableStyle())
                .transition(Self.chipTransition)
        }
        if pay > 0 {
            Button { open(.pay) } label: { HeroChip(title: pay == 1 ? "1 bill due" : "\(pay) bills due") }
                .buttonStyle(PressableStyle())
                .transition(Self.chipTransition)
        }
        if sign > 0 {
            Button { open(.sign) } label: { HeroChip(title: "\(sign) to sign") }
                .buttonStyle(PressableStyle())
                .transition(Self.chipTransition)
        }
    }

    /// A single item opens directly ("1 bill due" opens that bill); several open the Needs you list.
    private func open(_ action: NeedsAction) {
        let matches = store.needsYouMails.filter { $0.needsAction == action }
        if matches.count == 1, let mail = matches.first {
            router.openMessage(mail.id, in: [mail.id])
        } else {
            withAnimation(DS.Motion.quick) { store.filter.categories = [.needsYou] }
        }
    }

    @ViewBuilder
    private var dropButton: some View {
        switch store.dropAvailability {
        case let .start(cards):
            OnPrimaryButton(title: "Start Morning Drop") { router.showDrop = true } accessory: {
                CountBadge("\(cards) cards", style: .inline)
            }
        case let .resume(left):
            OnPrimaryButton("Resume Morning Drop · \(left) left") { router.showDrop = true }
        case .unavailable:
            EmptyView()
        }
    }

    /// C13: AI unavailable → "Sorting paused", fall back to unread counts.
    private var pausedCard: some View {
        HeroCard {
            HStack(spacing: DS.Space.rowGap) {
                Image(systemName: "pause.circle")
                    .font(.system(size: DS.Icon.small, weight: .semibold))
                Text("Sorting paused").textStyle(.label)
            }
            Text("\(store.visibleUnreadCount) unread").textStyle(.titleS)
                .contentTransition(.numericText())
            // TODO(spec): M5 — until mail is classified, AI widgets fall back to unread counts (C13).
            Text(aiSorting ? "Unread counts until sorting is back." : "Turn AI sorting back on in Settings to see what needs you.")
                .textStyle(.label)
        }
    }

    /// C3.5 "All clear": deep fernwood with a check, calm rather than asking for anything (B1 accent).
    private var allClearCard: some View {
        VStack(alignment: .leading, spacing: DS.Space.inner) {
            Image(systemName: "checkmark")
                .font(.system(size: DS.Icon.button, weight: .bold))
                .foregroundStyle(DS.Color.fernwood)
                .frame(width: DS.Size.iconButton, height: DS.Size.iconButton)
                .background(DS.Color.onFernwood, in: Circle())
            Text("Nothing needs you").textStyle(.titleS)
            Text("Sorted \(store.overnightSorted ?? 0) new emails overnight.").textStyle(.label)
        }
        .foregroundStyle(DS.Color.onFernwood)
        .padding(DS.Space.cardPadHero)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Color.fernwood, in: .ds(DS.Radius.r30))
    }
}

// MARK: - Unread by account

struct UnreadByAccountWidget: View {
    @Environment(MailStore.self) private var store
    let isWide: Bool
    let height: CGFloat
    var fill: WidgetFill = .primary

    var body: some View {
        let total = store.unreadCount(for: .all)
        WidgetCard(fill: fill, shape: isWide ? .wide : .square, height: height, hasActions: isWide) {
            if isWide {
                // Total on the left, one tappable 44 pt row per account on the right: three rows fill the row.
                HStack(alignment: .top, spacing: DS.Space.s24) {
                    VStack(alignment: .leading, spacing: DS.Space.s8) {
                        WidgetLabel(title: "Unread")
                        totalText(total)
                    }
                    .fixedSize()
                    VStack(alignment: .leading, spacing: 0) {
                        // TODO(spec): with more than three accounts the wide widget lists the first three.
                        ForEach(store.connectedAccounts.prefix(3)) { account in
                            accountRow(account, total: total)
                        }
                    }
                }
            } else {
                WidgetLabel(title: "Unread")
                totalText(total)
                    .padding(.top, DS.Space.s8)
                Spacer(minLength: 0)
                // Three mini bars (B4); the wide widget has the tappable rows.
                VStack(alignment: .leading, spacing: DS.Space.tight) {
                    // TODO(spec): with more than three accounts the square widget lists the first three.
                    ForEach(store.connectedAccounts.prefix(3)) { account in
                        HStack(spacing: DS.Space.s4) {
                            Text(account.name)
                                .textStyle(DS.TextStyle.caption.weight(.semibold))
                                .lineLimit(1)
                            Spacer(minLength: DS.Space.s4)
                            Text(store.unreadCount(for: .account(account.id)).formatted())
                                .textStyle(DS.TextStyle.caption.weight(.extraBold))
                                .monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private func totalText(_ total: Int) -> some View {
        Text(total.formatted())
            .textStyle(.displayXL)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }

    private func accountRow(_ account: ConnectedAccount, total: Int) -> some View {
        let count = store.unreadCount(for: .account(account.id))
        return Button {
            withAnimation(DS.Motion.quick) { store.selectAccount(.account(account.id)) }
        } label: {
            HStack(spacing: DS.Space.s8) {
                Text(account.name)
                    .textStyle(DS.TextStyle.caption.weight(.semibold))
                    .lineLimit(1)
                    .frame(width: 64, alignment: .leading)
                bar(count: count, total: total)
                Text(count.formatted())
                    .textStyle(DS.TextStyle.caption.weight(.extraBold))
                    .monospacedDigit()
            }
            .frame(minHeight: DS.Size.minHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("\(account.name), \(count) unread")
    }

    private func bar(count: Int, total: Int) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(fill == .primary ? DS.Color.onPrimarySoft : DS.Color.line)
                Capsule()
                    .fill(fill == .primary ? DS.Color.onPrimary : DS.Color.primary)
                    .frame(width: total > 0 ? max(6, proxy.size.width * CGFloat(count) / CGFloat(total)) : 0)
            }
        }
        .frame(height: 6)
    }
}

// MARK: - Bills due

struct BillsDueWidget: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    let height: CGFloat
    var fill: WidgetFill = .card

    var body: some View {
        Button {
            withAnimation(DS.Motion.quick) { store.filter.categories = [.bills] }
        } label: {
            WidgetCard(fill: fill, height: height) {
                WidgetLabel(title: "Bills due")
                if let bill = store.nextBill, let info = bill.bill {
                    Text(info.amount)
                        .textStyle(.displayXL)
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .padding(.top, DS.Space.s8)
                    Spacer(minLength: DS.Space.rowGap)
                    Text(bill.fromName)
                        .textStyle(DS.TextStyle.caption.weight(.semibold))
                        .lineLimit(1)
                    Text("Due \(info.due)")
                        .textStyle(.caption)
                        .foregroundStyle(fill == .primary ? DS.Color.onPrimary : DS.Color.muted)
                } else {
                    Spacer()
                    Text("Nothing due")
                        .textStyle(.section)
                }
            }
        }
        .buttonStyle(PressableStyle())
    }
}
