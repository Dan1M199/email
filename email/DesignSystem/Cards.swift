import SwiftUI

// MARK: - HeroCard

/// `primary` card with `onPrimary` content. `.hero` = r30, padding 24, gap 16 (title-size text);
/// `.summary` = r28, padding 16, gap 8 (Message summary card, body-size text).
struct HeroCard<Content: View>: View {
    enum Variant { case hero, summary }

    var variant: Variant = .hero
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: variant == .hero ? DS.Space.stack : DS.Space.rowGap) {
            content()
        }
        .padding(variant == .hero ? DS.Space.cardPadHero : DS.Space.cardPadAnswer)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(DS.Color.onPrimary)
        .background(DS.Color.primary, in: .ds(variant == .hero ? DS.Radius.r30 : DS.Radius.r28))
    }
}

/// Small label chip on a hero card ("2 to reply"): `onPrimarySoft`, padding 8×12, 14 Bold.
struct HeroChip: View {
    let title: String

    var body: some View {
        Text(title)
            .textStyle(DS.TextStyle.label.weight(.bold))
            .lineLimit(1)
            .padding(.vertical, DS.Space.s8)
            .padding(.horizontal, DS.Space.s12)
            .background(DS.Color.onPrimarySoft, in: Capsule())
            .frame(minHeight: DS.Size.minHit)
            .contentShape(Rectangle())
    }
}

// MARK: - SearchField

/// 50 pt `card` capsule with a magnifying glass and "Search all mail" placeholder.
struct SearchField: View {
    @Binding var text: String
    var placeholder: LocalizedStringKey = "Search all mail"

    var body: some View {
        HStack(spacing: DS.Space.inner) {
            PMIconView(.ask, size: DS.Icon.button)
                .foregroundStyle(DS.Color.muted)
            TextField(text: $text) {
                Text(placeholder).foregroundStyle(DS.Color.muted)
            }
            .font(DS.Font.bitter(16, .regular))
            .foregroundStyle(DS.Color.ink)
        }
        .padding(.horizontal, DS.Space.s16)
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
    /// The account's provider, for the logo on its tag.
    var accountKind: AccountKind?
}

/// Shared by mail rows, the loading state and the long-press preview.
/// The time keeps its trailing edge when the sender truncates.
struct MailRowHeading: View {
    let sender: String
    let time: String
    var unread = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.tight))
            : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.rowGap))
        layout {
            Text(sender)
                .textStyle(unread ? .bodyStrong : DS.TextStyle.bodyStrong.weight(.bold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(unread ? "Unread, \(sender)" : sender)
            Text(time)
                .textStyle(DS.TextStyle.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(DS.Color.muted)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(minHeight: DS.MailRow.senderHeight)
    }
}

/// `card` row, r24, padding 12×16. Unread rows get an envelope badge and ExtraBold sender.
struct MessageRow<Accessory: View>: View {
    @Environment(\.dynamicTypeSize) private var type
    let message: MessageRowData
    var isSelected = false
    /// Trailing control on the tag line (e.g. Later's "Nudge").
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.inner) {
            Avatar(initials: message.initials, email: message.email, isSelected: isSelected)
                .overlay(alignment: .topTrailing) {
                    if message.isUnread {
                        UnreadBadge(selected: isSelected)
                            .transition(.opacity)
                    }
                }
                .animation(DS.Motion.reduced, value: message.isUnread)
            VStack(alignment: .leading, spacing: 0) {
                MailRowHeading(sender: message.sender, time: message.time, unread: message.isUnread)
                Text(message.subject)
                    .textStyle(message.isUnread ? DS.TextStyle.label.weight(.bold) : .label)
                    .lineLimit(type.isAccessibilitySize ? 2 : 1)
                    .frame(minHeight: DS.MailRow.lineHeight)
                Text(message.snippet)
                    .textStyle(.caption)
                    .foregroundStyle(DS.Color.muted)
                    .lineLimit(1)
                    .frame(minHeight: DS.MailRow.lineHeight)
                let tags = type.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.tagGap))
                    : AnyLayout(HStackLayout(spacing: DS.Space.tagGap))
                tags {
                    // Unclassified mail (before M5 sorts it) has no category tag.
                    if !message.category.isEmpty {
                        Tag(title: message.category, variant: isSelected ? .card : .soft)
                    }
                    Tag(title: message.accountName, variant: .outline, logo: message.accountKind)
                    if !type.isAccessibilitySize { Spacer(minLength: 0) }
                    accessory()
                }
                .padding(.top, DS.Space.s8)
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
        HStack(spacing: DS.Space.s4) {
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
                .buttonStyle(PressableStyle())
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
        }
        .padding(DS.Space.s4)
        .background(DS.Color.sunken, in: .ds(size == .regular ? DS.Radius.r28 : DS.Radius.r26))
    }
}

// MARK: - SettingsGroup

/// Group label (14 ExtraBold `muted`) above a `card` container, r28, padding 4. The label lines up
/// with the rows' text (4 + 12 = 16).
struct SettingsGroup<Content: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            Text(label)
                .textStyle(DS.TextStyle.label.weight(.extraBold))
                .foregroundStyle(DS.Color.muted)
                .padding(.leading, DS.Space.s16)
            VStack(spacing: 0) {
                content()
            }
            .padding(DS.Space.groupInset)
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
    /// A `pop` dot after the title: something new inside (B1: pop is rare; one per screen).
    var showsNewDot = false
    let action: () -> Void
    @ViewBuilder var leading: () -> Leading

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.inner) {
                leading()
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: DS.Space.s8) {
                        Text(title)
                            .textStyle(.bodyStrong)
                            .foregroundStyle(titleColor)
                        if showsNewDot {
                            NewDot()
                        }
                    }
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
            .padding(.horizontal, DS.Space.s12)
            .frame(minHeight: DS.Size.settingsRow)
            .contentShape(.ds(DS.Radius.r24))
        }
        .buttonStyle(PressableStyle())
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
                    Label { Text("Sorted 38 new emails overnight") } icon: { PMIconView(.sparkle, size: DS.Icon.label) }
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
