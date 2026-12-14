import SwiftUI

/// M0 debug screen: every B4 component, for side-by-side comparison with `Design/screens`.
struct ComponentsGalleryView: View {
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system

    @State private var query = ""
    @State private var sortBy = "Newest"
    @State private var showOnly: Set<String> = ["Unread"]
    @State private var cleanupTab = "Subscriptions"
    @State private var tab = AppTab.inbox
    @State private var showFilterSheet = false
    @State private var selectedRow = false
    @State private var unsubscribed = false

    private let rows: [MessageRowData] = [
        .init(sender: "Priya Shah", email: "priya.shah@example.com", initials: "PS", time: "9:41 AM", subject: "Pipeline review moved to Thursday", snippet: "Can we push the Databricks walkthrough to Thursday? Marcus is out.", category: "Reply needed", accountName: "Outlook", isUnread: true),
        .init(sender: "Card Services", email: "statements@cardservices.example", initials: "CS", time: "8:15 AM", subject: "Your statement is ready", snippet: "Payment due Dec 18. Tap to view your December statement.", category: "Bill due", accountName: "Gmail", isUnread: true),
        .init(sender: "Marcus Lee", email: "marcus.lee@example.com", initials: "ML", time: "Yesterday", subject: "Saturday plans?", snippet: "Thinking about the farmers market then lunch. Bring the kids?", category: "People", accountName: "iCloud"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                ScreenHeader(title: "Components")

                NavigationLink {
                    IconsGalleryView()
                } label: {
                    HStack(spacing: DS.Space.inner) {
                        PMIconView(.sparkle, size: DS.Icon.button)
                        Text("Icons").textStyle(.bodyStrong)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: DS.Icon.inlineChevron, weight: .heavy))
                    }
                    .foregroundStyle(DS.Color.ink)
                    .padding(.horizontal, DS.Space.s16)
                    .frame(minHeight: DS.Size.minHit)
                    .background(DS.Color.card, in: .ds(DS.Radius.r22))
                }
                .buttonStyle(PressableStyle())

                section("Appearance") {
                    SegmentedControl(options: AppAppearance.allCases, selection: $appearance) { $0.title }
                }

                section("Palette") {
                    HStack(spacing: DS.Space.rowGap) {
                        swatch("Primary", "Main", DS.Color.primary, DS.Color.onPrimary)
                        swatch("Fernwood", "Accent", DS.Color.fernwood, DS.Color.onFernwood)
                    }
                    HStack(spacing: DS.Space.rowGap) {
                        swatch("Oat chai", "Accent", DS.Color.oatChai, DS.Color.onOatChai)
                        swatch("Pop", "Rarely", DS.Color.pop, DS.Color.onPop)
                    }
                }

                section("Type") {
                    VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                        Text("All mail").textStyle(.displayL)
                        Text("1,206").textStyle(.displayNum)
                        Text("Pipeline review moved to Thursday").textStyle(.titleL)
                        Text("Jan 31, 2027").textStyle(.titleM)
                        Text("4 need you today").textStyle(.titleS)
                        Text("Filter and sort").textStyle(.heading)
                        Text("Priority").textStyle(.section)
                        Text("Summary").textStyle(.cardTitle)
                        Text("Hi Dan, can we push the Databricks walkthrough to Thursday? Marcus is out until Wednesday.").textStyle(.bodyL)
                        Text("Priya Shah").textStyle(.bodyStrong)
                        Text("Summary text in Bitter Medium").textStyle(DS.TextStyle.body.weight(.medium))
                        Text("Pipeline review moved to Thursday").textStyle(.label)
                        Text("Can we push the Databricks walkthrough…").textStyle(.caption).foregroundStyle(DS.Color.muted)
                        Text("Reply needed").textStyle(.micro)
                    }
                }

                section("IconButton") {
                    HStack(spacing: DS.Space.rowGap) {
                        IconButton(systemName: "chevron.left", accessibilityLabel: "Back") {}
                        Spacer()
                        IconButton(.archive, accessibilityLabel: "Archive") {}
                        IconButton(.delete, accessibilityLabel: "Delete") {}
                        IconButton(systemName: "xmark", accessibilityLabel: "Close", variant: .filled) {}
                    }
                }

                section("Avatar") {
                    HStack(spacing: DS.Space.inner) {
                        ForEach(rows) { Avatar(initials: $0.initials, email: $0.email) }
                        Avatar(initials: "PS", email: "priya.shah@example.com", diameter: DS.Size.avatarChip)
                        Avatar(initials: "PS", isSelected: true)
                        Avatar(initials: "DM", fill: DS.Color.primary, textColor: DS.Color.onPrimary)
                    }
                    HStack(spacing: DS.Space.inner) {
                        ForEach(AccountKind.allCases) { AccountBadge(account: $0) }
                        ForEach(AccountKind.allCases.dropFirst()) { AccountBadge(account: $0, diameter: DS.Size.avatarSettings) }
                    }
                }

                section("Tag and CountBadge") {
                    HStack(spacing: DS.Space.tagGap) {
                        Tag(title: "Reply needed")
                        Tag(title: "Outlook", variant: .outline)
                        Tag(title: "Reply needed", size: .message)
                        Tag(title: "Outlook", variant: .outline, size: .message)
                    }
                    HStack(spacing: DS.Space.rowGap) {
                        CountBadge(24)
                        CountBadge(3)
                        CountBadge(24, style: .large)
                        CountBadge(24, style: .large, isSelected: true)
                        CountBadge("5 cards", style: .inline)
                    }
                }

                section("Chip") {
                    chipRow(["Newest", "Priority", "Oldest", "Sender"], isOn: { $0 == sortBy }) { sortBy = $0 }
                    chipRow(["Unread", "Attachments", "Pinned", "VIPs"], isOn: { showOnly.contains($0) }) { title in
                        if showOnly.contains(title) { showOnly.remove(title) } else { showOnly.insert(title) }
                    }
                }

                section("Buttons") {
                    PrimaryButton(title: "Show 24 emails") {}
                    PrimaryButton(title: "Back to inbox", size: .medium) {}
                    HStack(spacing: DS.Space.rowGap) {
                        PrimaryButton(title: "Remind me Jan 15", size: .small) {}
                            .fixedSize()
                        OutlineButton(title: "Open email") {}
                    }
                    HStack(spacing: DS.Space.rowGap) {
                        StatusButton(title: "Unsubscribe", doneTitle: "Unsubscribed", isDone: unsubscribed) {
                            unsubscribed = true
                        }
                        if unsubscribed {
                            Button("Reset") { unsubscribed = false }
                                .font(DS.Font.bitter(14, .bold))
                                .foregroundStyle(DS.Color.link)
                        }
                    }
                }

                section("SearchField") {
                    SearchField(text: $query)
                }

                section("HeroCard") {
                    HeroCard {
                        HStack(spacing: DS.Space.rowGap) {
                            PMIconView(.sparkle, size: DS.Icon.small)
                            Text("Sorted 38 new emails overnight").textStyle(.label)
                        }
                        Text("4 need you today").textStyle(.titleS)
                        HStack(spacing: DS.Space.chipGap) {
                            HeroChip(title: "2 to reply")
                            HeroChip(title: "1 bill due")
                            HeroChip(title: "1 to sign")
                        }
                        OnPrimaryButton(title: "Start Morning Drop") {} accessory: {
                            CountBadge("5 cards", style: .inline)
                        }
                    }
                    HeroCard(variant: .summary) {
                        HStack(spacing: DS.Space.rowGap) {
                            PMIconView(.summary, size: DS.Icon.label)
                            Text("Summary").textStyle(.cardTitle)
                        }
                        Text("Priya wants to move Wednesday's pipeline review to Thursday at 2 PM because Marcus is out.")
                            .textStyle(DS.TextStyle.body.weight(.medium).size(15, lineHeight: 22.5))
                        HStack(spacing: DS.Space.rowGap) {
                            OnPrimaryButton("Thursday works", size: .compact, fillsWidth: false) {}
                            OnPrimaryButton("Suggest a time", variant: .secondary, size: .compact, fillsWidth: false) {}
                        }
                    }
                }

                section("MessageRow") {
                    VStack(spacing: DS.Space.rowGap) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            MessageRow(message: row, isSelected: index == 0 && selectedRow)
                                .onTapGesture { if index == 0 { selectedRow.toggle() } }
                        }
                    }
                }

                section("Swipe actions") {
                    VStack(spacing: DS.Space.rowGap) {
                        ForEach(SwipeAction.allCases) { action in
                            swipePreview(action, offset: Self.revealedOffset)
                        }
                        Text("Armed (past 55%): fill runs the full row, icon at 1.15×")
                            .textStyle(.caption)
                            .foregroundStyle(DS.Color.muted)
                        swipePreview(.archive, offset: Self.armedOffset)
                    }
                }

                section("SegmentedControl") {
                    SegmentedControl(options: ["Subscriptions", "Old promos", "Large"], selection: $cleanupTab, size: .compact) { $0 }
                }

                section("SettingsGroup") {
                    SettingsGroup(label: "Accounts") {
                        ForEach(AccountKind.allCases.dropFirst()) { account in
                            SettingsRow(title: LocalizedStringKey(account.name), subtitle: account == .outlook ? "Work" : "Personal", action: {}) {
                                AccountBadge(account: account, diameter: DS.Size.avatarSettings)
                            }
                        }
                        SettingsRow(title: "Add account", titleColor: DS.Color.link, showsChevron: false, action: {}) {
                            Image(systemName: "plus")
                                .font(.system(size: DS.Icon.small, weight: .semibold))
                                .foregroundStyle(DS.Color.softInk)
                                .frame(width: DS.Size.avatarSettings, height: DS.Size.avatarSettings)
                                .background(DS.Color.soft, in: Circle())
                        }
                    }
                    SettingsGroup(label: "Inbox") {
                        SettingsRow(title: "Swipe actions", value: "Archive, Read") {}
                        SettingsRow(title: "Widgets", value: "2 squares") {}
                        SettingsRow(title: "Notifications", value: "Priority only") {}
                    }
                }

                section("Widget") {
                    HStack(spacing: DS.Space.inner) {
                        WidgetCard(fill: .primary) {
                            WidgetLabel(title: "Unread")
                            Spacer(minLength: 0)
                            Text("24").textStyle(.displayXL)
                            Text("Gmail 12 · iCloud 7 · Outlook 5").textStyle(.caption).lineLimit(1)
                        }
                        WidgetCard(fill: .card) {
                            WidgetLabel(title: "Bills due")
                            Spacer(minLength: 0)
                            Text("$84").textStyle(.displayXL)
                            Text("Card Services · Dec 18").textStyle(.caption).foregroundStyle(DS.Color.muted).lineLimit(1)
                        }
                    }
                    PageDots(count: 2, current: 1)
                        .frame(maxWidth: .infinity)
                }

                section("Toast and Menu") {
                    Toast(message: "Archived")
                        .frame(maxWidth: .infinity)
                    AvatarMenu(cleanupCount: 1206, onCleanup: {}, onSettings: {})
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }

                section("FloatingSheet") {
                    HStack(spacing: DS.Space.rowGap) {
                        PrimaryButton(title: "Filter tray", size: .medium) { showFilterSheet = true }
                    }
                }
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
            .padding(.bottom, DS.Size.barItem + DS.Space.section + DS.Space.s32)
        }
        .scrollIndicators(.hidden)
        .foregroundStyle(DS.Color.ink)
        .background(DS.Color.bg)
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                BottomBar(selection: $tab, activeFilterCount: showOnly.count, onFilter: { showFilterSheet = true })
            }
        }
        .floatingSheet(isPresented: $showFilterSheet) { filterSheet }
    }

    // MARK: - Swipe previews

    /// Gallery-only reveals, as fractions of the row width: a short swipe just under the 55%
    /// commit threshold (room for the label), and one past it (armed).
    private static let revealedOffset: CGFloat = 0.52
    private static let armedOffset: CGFloat = 0.8

    /// One row per action, revealed from the side it lives on by default
    /// (Read/Unread and Pin swipe right; the rest swipe left).
    private func swipePreview(_ action: SwipeAction, offset: CGFloat) -> some View {
        let fromLeading = action == .toggleRead || action == .pin
        // The gallery row is read, so Read/Unread shows "Unread" like the default layout.
        let pill = SwipePill(
            id: action.rawValue,
            title: action == .toggleRead ? "Unread" : action.label,
            icon: action.icon,
            fill: action.fill,
            foreground: action.textColor,
            removesRow: false,
            action: {}
        )
        return SwipeRow(
            id: "gallery-\(action.rawValue)-\(offset)",
            leading: fromLeading ? [pill] : [],
            trailing: fromLeading ? [] : [pill],
            isOpen: .constant(false),
            previewReveal: fromLeading ? offset : -offset
        ) {
            MessageRow(message: rows[2])
        }
    }

    // MARK: - Sections

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            Text(title)
                .textStyle(DS.TextStyle.label.weight(.extraBold))
                .foregroundStyle(DS.Color.muted)
            content()
        }
    }

    /// A named color with its text color on it, as the B1 palette lists them.
    private func swatch(_ name: String, _ role: String, _ fill: Color, _ text: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).textStyle(.bodyStrong)
            Text(role).textStyle(.caption)
        }
        .foregroundStyle(text)
        .padding(DS.Space.s12)
        .frame(maxWidth: .infinity, minHeight: DS.Size.buttonL * 1.5, alignment: .bottomLeading)
        .background(fill, in: .ds(DS.Radius.r24))
    }

    private func chipRow(_ titles: [String], isOn: @escaping (String) -> Bool, toggle: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: DS.Space.chipGap) {
                ForEach(titles, id: \.self) { title in
                    Chip(title: LocalizedStringKey(title), isOn: isOn(title)) { toggle(title) }
                }
            }
            .padding(.horizontal, DS.Space.screenH)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -DS.Space.screenH)
    }

    // MARK: - Sample sheets

    private var filterSheet: some View {
        VStack(alignment: .leading, spacing: DS.Space.stack) {
            SheetHeader(title: "Filter and sort") {
                Button {
                    sortBy = "Newest"
                    showOnly = []
                } label: {
                    Text("Reset")
                        .textStyle(DS.TextStyle.label.weight(.extraBold))
                        .foregroundStyle(DS.Color.link)
                        .padding(.horizontal, DS.Space.rowPadH)
                        .frame(minHeight: DS.Size.buttonS)
                        .background(DS.Color.card, in: Capsule())
                }
                .buttonStyle(PressableStyle())
            }
            VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                Text("Sort by").textStyle(DS.TextStyle.label.weight(.extraBold)).foregroundStyle(DS.Color.muted)
                chipRow(["Newest", "Priority", "Oldest", "Sender"], isOn: { $0 == sortBy }) { sortBy = $0 }
            }
            VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                Text("Show only").textStyle(DS.TextStyle.label.weight(.extraBold)).foregroundStyle(DS.Color.muted)
                chipRow(["Unread", "Attachments", "Pinned", "VIPs"], isOn: { showOnly.contains($0) }) { title in
                    if showOnly.contains(title) { showOnly.remove(title) } else { showOnly.insert(title) }
                }
            }
            PrimaryButton(title: "Show 24 emails") { showFilterSheet = false }
        }
        .padding(EdgeInsets(top: DS.Space.inner, leading: DS.Space.screenH, bottom: DS.Space.screenH, trailing: DS.Space.screenH))
    }

}

#Preview("Day") {
    let _ = DS.Font.registerFonts()
    ComponentsGalleryView()
        .preferredColorScheme(.light)
}

#Preview("Night") {
    let _ = DS.Font.registerFonts()
    ComponentsGalleryView()
        .preferredColorScheme(.dark)
}
