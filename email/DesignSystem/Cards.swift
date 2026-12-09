import SwiftUI

// MARK: - HeroCard

/// `primary` card with `onPrimary` content. `.hero` = r30, padding 20/20/18, gap 14;
/// `.summary` = r28, padding 18×20, gap 10 (Message summary card).
struct HeroCard<Content: View>: View {
    enum Variant { case hero, summary }

    var variant: Variant = .hero
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: variant == .hero ? 14 : 10) {
            content()
        }
        .padding(.top, variant == .hero ? DS.Space.cardPadHero : DS.Space.cardPadAnswer)
        .padding(.horizontal, DS.Space.cardPadHero)
        .padding(.bottom, DS.Space.cardPadAnswer)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(DS.Color.onPrimary)
        .background(DS.Color.primary, in: .ds(variant == .hero ? DS.Radius.r30 : DS.Radius.r28))
    }
}

/// Small label chip on a hero card ("2 to reply"): `onPrimarySoft`, padding 7×14, 14 Bold.
struct HeroChip: View {
    let title: String

    var body: some View {
        Text(title)
            .textStyle(DS.TextStyle.label.weight(.bold))
            .lineLimit(1)
            .padding(.vertical, 7)
            .padding(.horizontal, 14)
            .background(DS.Color.onPrimarySoft, in: Capsule())
    }
}

// MARK: - SearchField

/// 50 pt `card` capsule with a magnifying glass and "Search all mail" placeholder.
struct SearchField: View {
    @Binding var text: String
    var placeholder: LocalizedStringKey = "Search all mail"

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: DS.Icon.button, weight: .semibold))
                .foregroundStyle(DS.Color.muted)
            TextField(text: $text) {
                Text(placeholder).foregroundStyle(DS.Color.muted)
            }
            .font(DS.Font.bitter(16, .regular))
            .foregroundStyle(DS.Color.ink)
        }
        .padding(.horizontal, 18)
        .frame(height: DS.Size.fieldSearch)
        .background(DS.Color.card, in: Capsule())
    }
}

// MARK: - MessageRow

/// Display data for one message row.
struct MessageRowData: Identifiable {
    let id = UUID()
    var sender: String
    var email: String
    var initials: String
    var time: String
    var subject: String
    var snippet: String
    var category: String
    /// The account tag ("Gmail", "Work").
    var accountName: String
    var isUnread = false
}

/// `card` row, r24, padding 14×16. Unread rows get an 8 pt `primary` dot and ExtraBold sender.
struct MessageRow<Accessory: View>: View {
    let message: MessageRowData
    var isSelected = false
    /// Trailing control on the tag line (e.g. Later's "Nudge").
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.inner) {
            Avatar(initials: message.initials, email: message.email, isSelected: isSelected)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.rowGap) {
                    HStack(spacing: DS.Space.tagGap) {
                        if message.isUnread {
                            Circle()
                                .fill(DS.Color.primary)
                                .frame(width: 8, height: 8)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                        }
                        Text(message.sender)
                            .textStyle(message.isUnread ? .bodyStrong : DS.TextStyle.bodyStrong.weight(.bold))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(message.time)
                        .textStyle(DS.TextStyle.caption.weight(.semibold))
                        .foregroundStyle(DS.Color.muted)
                        .lineLimit(1)
                        .fixedSize()
                }
                Text(message.subject)
                    .textStyle(.label)
                    .lineLimit(1)
                Text(message.snippet)
                    .textStyle(.caption)
                    .foregroundStyle(DS.Color.muted)
                    .lineLimit(1)
                HStack(spacing: DS.Space.tagGap) {
                    // Unclassified mail (before M5 sorts it) has no category tag.
                    if !message.category.isEmpty {
                        Tag(title: message.category, variant: isSelected ? .card : .soft)
                    }
                    Tag(title: message.accountName, variant: .outline)
                    Spacer(minLength: 0)
                    accessory()
                }
                .padding(.top, 4)
            }
        }
        .padding(.vertical, DS.Space.rowPadV)
        .padding(.horizontal, DS.Space.rowPadH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(DS.Color.ink)
        .background(isSelected ? DS.Color.soft : DS.Color.card, in: .ds(DS.Radius.r24))
        .accessibilityElement(children: .combine)
    }
}

extension MessageRow where Accessory == EmptyView {
    init(message: MessageRowData, isSelected: Bool = false) {
        self.init(message: message, isSelected: isSelected) { EmptyView() }
    }
}

// MARK: - SegmentedControl

/// `sunken` track with equal-width capsules; active = `ink` fill + `bg` text.
/// `.compact` = 44 high, 13 pt, r26 (Cleanup); `.regular` = 48 high, 15 pt, r28 (Settings).
struct SegmentedControl<Option: Hashable>: View {
    enum Size { case compact, regular }

    let options: [Option]
    @Binding var selection: Option
    var size: Size = .regular
    let title: (Option) -> String

    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let isActive = option == selection
                Button {
                    withAnimation(DS.Motion.quick) { selection = option }
                } label: {
                    Text(title(option))
                        .textStyle(DS.TextStyle.body.weight(.extraBold).size(size == .regular ? 15 : 13))
                        .lineLimit(1)
                        .foregroundStyle(isActive ? DS.Color.bg : DS.Color.muted)
                        .frame(maxWidth: .infinity, minHeight: size == .regular ? DS.Size.buttonM : DS.Size.buttonS)
                        .background {
                            if isActive {
                                Capsule()
                                    .fill(DS.Color.ink)
                                    .matchedGeometryEffect(id: "active", in: namespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
        }
        .padding(4)
        .background(DS.Color.sunken, in: .ds(size == .regular ? DS.Radius.r28 : DS.Radius.r26))
    }
}

// MARK: - SettingsGroup

/// Group label (14 ExtraBold `muted`) above a `card` container, r28, padding 6.
struct SettingsGroup<Content: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            Text(label)
                .textStyle(DS.TextStyle.label.weight(.extraBold))
                .foregroundStyle(DS.Color.muted)
                .padding(.leading, 6)
            VStack(spacing: 0) {
                content()
            }
            .padding(6)
            .background(DS.Color.card, in: .ds(DS.Radius.r28))
        }
    }
}

/// A row inside a SettingsGroup: optional leading view, title + subtitle, trailing value + chevron.
struct SettingsRow<Leading: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey?
    var value: LocalizedStringKey?
    var titleColor: Color = DS.Color.ink
    var showsChevron = true
    let action: () -> Void
    @ViewBuilder var leading: () -> Leading

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.inner) {
                leading()
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .textStyle(.bodyStrong)
                        .foregroundStyle(titleColor)
                    if let subtitle {
                        Text(subtitle)
                            .textStyle(.caption)
                            .foregroundStyle(DS.Color.muted)
                    }
                }
                Spacer(minLength: DS.Space.rowGap)
                if let value {
                    Text(value)
                        .textStyle(.label)
                        .foregroundStyle(DS.Color.muted)
                        .lineLimit(1)
                }
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: DS.Icon.small, weight: .semibold))
                        .foregroundStyle(DS.Color.muted)
                }
            }
            .padding(.horizontal, Leading.self == EmptyView.self ? DS.Space.rowPadH : DS.Space.inner)
            .frame(minHeight: 52)
            .contentShape(.ds(DS.Radius.r22))
        }
        .buttonStyle(.plain)
    }
}

extension SettingsRow where Leading == EmptyView {
    init(title: LocalizedStringKey, value: LocalizedStringKey? = nil, action: @escaping () -> Void) {
        self.init(title: title, value: value, action: action) { EmptyView() }
    }
}

// MARK: - Previews

private struct CardsPreview: View {
    @State private var query = ""
    @State private var appearance = "System"
    @State private var cleanupTab = "Subscriptions"

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Space.stack) {
                SearchField(text: $query)
                HeroCard {
                    Label("Sorted 38 new emails overnight", systemImage: "sparkles")
                        .textStyle(.label)
                    Text("4 need you today").textStyle(.titleS)
                    HStack(spacing: DS.Space.chipGap) {
                        HeroChip(title: "2 to reply")
                        HeroChip(title: "1 bill due")
                    }
                }
                MessageRow(message: .init(sender: "Priya Shah", email: "priya@example.com", initials: "PS", time: "9:41 AM", subject: "Pipeline review moved to Thursday", snippet: "Can we push the Databricks walkthrough to Thursday?", category: "Reply needed", accountName: "Outlook", isUnread: true))
                MessageRow(message: .init(sender: "Card Services", email: "cards@bank.example", initials: "CS", time: "8:15 AM", subject: "Your statement is ready", snippet: "Payment due Dec 18. Tap to view your December statement.", category: "Bill due", accountName: "Gmail"), isSelected: true)
                SegmentedControl(options: ["System", "Day", "Night"], selection: $appearance) { $0 }
                SegmentedControl(options: ["Subscriptions", "Old promos", "Large"], selection: $cleanupTab, size: .compact) { $0 }
                SettingsGroup(label: "Inbox") {
                    SettingsRow(title: "Swipe actions", value: "Archive, Read") {}
                    SettingsRow(title: "AI sorting", value: "On") {}
                }
            }
        }
        .dsPreviewSurface()
    }
}

#Preview("Day") { CardsPreview().preferredColorScheme(.light) }
#Preview("Night") { CardsPreview().preferredColorScheme(.dark) }
