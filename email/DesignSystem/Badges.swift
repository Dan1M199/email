import SwiftUI

// MARK: - Avatar

/// Circle with initials on a tint picked by a stable hash of the sender's email.
/// Selected (multi-select): 2 pt `primary` ring and a checkmark instead of initials.
struct Avatar: View {
    let initials: String
    var email: String = ""
    var diameter: CGFloat = DS.Size.avatarRow
    var isSelected = false
    /// Overrides the hashed tint (account badges, the "DM" profile button).
    var fill: Color?
    var textColor: Color = DS.Color.onTint
    /// Overrides the default initials size for this diameter (switcher badges use 17).
    var initialsSize: CGFloat?

    private var defaultInitialsSize: CGFloat {
        switch diameter {
        case DS.Size.avatarRow...: 15
        case DS.Size.avatarChip..<DS.Size.avatarRow: 14
        default: 13
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(isSelected ? DS.Color.soft : (fill ?? DS.Color.avatarTint(for: email)))
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: DS.Icon.small, weight: .bold))
                    .foregroundStyle(DS.Color.primary)
            } else {
                Text(initials)
                    .font(DS.Font.initials(initialsSize ?? defaultInitialsSize))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(width: diameter, height: diameter)
        .overlay {
            if isSelected {
                Circle().strokeBorder(DS.Color.primary, lineWidth: DS.Border.emphasis)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Tag

/// Small capsule label. `.soft` = category; `.outline` = account.
struct Tag: View {
    /// `.card` keeps a category tag legible on a `soft` (selected) row.
    enum Variant { case soft, outline, card }
    enum Size { case row, message }

    let title: String
    var variant: Variant = .soft
    var size: Size = .row

    var body: some View {
        Text(title)
            .textStyle(size == .row ? .micro : DS.TextStyle.micro.size(13, lineHeight: 18))
            .lineLimit(1)
            .foregroundStyle(variant == .outline ? DS.Color.muted : DS.Color.softInk)
            .padding(.vertical, size == .row ? 3 : 4)
            .padding(.horizontal, size == .row ? 10 : 12)
            .background {
                switch variant {
                case .soft: Capsule().fill(DS.Color.soft)
                case .outline: Capsule().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline)
                case .card: Capsule().fill(DS.Color.card)
                }
            }
    }
}

// MARK: - CountBadge

/// Count capsule. `.regular` min 28, `.large` min 32 (switcher), `.inline` sits inside a button.
struct CountBadge: View {
    enum Style { case regular, large, inline }

    let text: String
    var style: Style = .regular
    var isSelected = false

    init(_ text: String, style: Style = .regular, isSelected: Bool = false) {
        self.text = text
        self.style = style
        self.isSelected = isSelected
    }

    init(_ count: Int, style: Style = .regular, isSelected: Bool = false) {
        self.init(count.formatted(), style: style, isSelected: isSelected)
    }

    private var minSide: CGFloat {
        switch style {
        case .regular: 28
        case .large: 32
        case .inline: 0
        }
    }

    var body: some View {
        Text(text)
            .textStyle(DS.TextStyle.caption.weight(.extraBold))
            .lineLimit(1)
            .monospacedDigit()
            .foregroundStyle(isSelected ? DS.Color.onPrimary : DS.Color.softInk)
            .padding(.horizontal, style == .inline ? 10 : 6)
            .padding(.vertical, style == .inline ? 2 : 0)
            .frame(minWidth: minSide, minHeight: minSide)
            .background(isSelected ? DS.Color.primary : DS.Color.soft, in: Capsule())
    }
}

// MARK: - Chip

/// Selectable 44 pt capsule. Off: `card` + `line` border; on: `ink` fill + `bg` text.
struct Chip: View {
    let title: LocalizedStringKey
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .textStyle(DS.TextStyle.body.weight(.extraBold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isOn ? DS.Color.bg : DS.Color.ink)
                .padding(.horizontal, DS.Space.rowPadH)
                .frame(minHeight: DS.Size.chip)
                .background(isOn ? DS.Color.ink : DS.Color.card, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(isOn ? DS.Color.ink : DS.Color.line, lineWidth: DS.Border.hairline)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .animation(DS.Motion.quick, value: isOn)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Account styling

/// Fixed account colors and badges, used everywhere an account appears (B1).
enum AccountKind: String, CaseIterable, Identifiable, Codable {
    case all, gmail, icloud, outlook

    var id: String { rawValue }

    /// The three real mailboxes (everything except the combined view).
    static let mailAccounts: [AccountKind] = [.gmail, .icloud, .outlook]

    /// Personal / Work label shown in the switcher and Settings.
    var label: String {
        switch self {
        case .all: "Gmail, iCloud and Outlook together"
        case .outlook: "Work"
        default: "Personal"
        }
    }

    /// Placeholder address until M3/M4 connect real accounts.
    var demoAddress: String {
        switch self {
        case .all: ""
        case .gmail: "dan@gmail.com"
        case .icloud: "dan@icloud.com"
        case .outlook: "dan@outlook.com"
        }
    }

    var name: String {
        switch self {
        case .all: "All mail"
        case .gmail: "Gmail"
        case .icloud: "iCloud"
        case .outlook: "Outlook"
        }
    }

    var badgeLetter: String {
        switch self {
        case .all: "3"
        case .gmail: "G"
        case .icloud: "i"
        case .outlook: "O"
        }
    }

    var fill: Color {
        switch self {
        case .all: DS.Color.primary
        case .gmail: DS.Color.tintAmber
        case .icloud: DS.Color.tintBlue
        case .outlook: DS.Color.tintPurple
        }
    }

    var textColor: Color { self == .all ? DS.Color.onPrimary : DS.Color.onTint }
}

/// Account badge circle (switcher 44 / 17 pt letter, settings 36).
struct AccountBadge: View {
    let account: AccountKind
    var diameter: CGFloat = DS.Size.avatarRow
    /// Overrides the letter (All mail shows how many accounts it combines).
    var letter: String?

    var body: some View {
        Avatar(
            initials: letter ?? account.badgeLetter,
            diameter: diameter,
            fill: account.fill,
            textColor: account.textColor,
            initialsSize: diameter >= DS.Size.avatarRow ? 17 : nil
        )
    }
}

// MARK: - Previews

private struct BadgesPreview: View {
    @State private var selected: Set<String> = ["Newest"]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.stack) {
            HStack(spacing: DS.Space.inner) {
                Avatar(initials: "PS", email: "priya@example.com")
                Avatar(initials: "CS", email: "cards@bank.example")
                Avatar(initials: "ML", email: "marcus@example.com", diameter: DS.Size.avatarChip)
                Avatar(initials: "PS", isSelected: true)
                Avatar(initials: "DM", fill: DS.Color.primary, textColor: DS.Color.onPrimary)
            }
            HStack(spacing: DS.Space.inner) {
                ForEach(AccountKind.allCases) { AccountBadge(account: $0) }
                AccountBadge(account: .gmail, diameter: DS.Size.avatarSettings)
            }
            HStack(spacing: DS.Space.tagGap) {
                Tag(title: "Reply needed")
                Tag(title: "Outlook", variant: .outline)
                Tag(title: "Reply needed", size: .message)
            }
            HStack(spacing: DS.Space.rowGap) {
                CountBadge(24)
                CountBadge(24, style: .large, isSelected: true)
                CountBadge("5 cards", style: .inline)
            }
            HStack(spacing: DS.Space.chipGap) {
                ForEach(["Newest", "Priority", "Oldest"], id: \.self) { title in
                    Chip(title: LocalizedStringKey(title), isOn: selected.contains(title)) {
                        selected = [title]
                    }
                }
            }
        }
        .dsPreviewSurface()
    }
}

#Preview("Day") { BadgesPreview().preferredColorScheme(.light) }
#Preview("Night") { BadgesPreview().preferredColorScheme(.dark) }
