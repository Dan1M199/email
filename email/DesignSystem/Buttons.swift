import SwiftUI

/// Pressed state shared by every tappable DS element: scale to 0.97 with the `tap` motion.
/// With Reduce Motion on, nothing scales (C11).
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = DS.Motion.tapScale
    /// Runs on touch-down, before the tap is known (e.g. prefetching what the tap will open).
    var onPress: (() -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        PressableBody(configuration: configuration, scale: scale, onPress: onPress)
    }

    private struct PressableBody: View {
        let configuration: ButtonStyleConfiguration
        let scale: CGFloat
        let onPress: (() -> Void)?
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
                .opacity(configuration.isPressed && reduceMotion ? DS.Motion.pressedOpacity : 1)
                .animation(DS.Motion.resolve(DS.Motion.tap, reduceMotion: reduceMotion), value: configuration.isPressed)
                .onChange(of: configuration.isPressed) { _, pressed in
                    if pressed { onPress?() }
                }
        }
    }
}

// MARK: - PressDownButton

/// Acts the moment a finger lands instead of on lift (C11: saves ~100 ms per tap). Only for controls
/// that never sit in a scroll view, where a touch can't be the start of a scroll: the tab bar. The
/// press scale and the action start together; VoiceOver activates it as a normal button.
struct PressDownButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @GestureState private var isPressed = false
    /// Whether this press already acted. A quick tap can end before the gesture reports its first
    /// change (and a simultaneous long-press, as on the Inbox tab, makes that likelier), so the
    /// release acts if the touch-down didn't. Never acts twice for one press.
    @State private var didFire = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        label()
            .scaleEffect(isPressed && !reduceMotion ? DS.Motion.tapScale : 1)
            .animation(DS.Motion.tap, value: isPressed)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isPressed) { _, pressed, transaction in
                        if !pressed { transaction.animation = DS.Motion.tap }
                        pressed = true
                    }
                    .onChanged { _ in
                        // First touch of this press: act now, on the same frame as the feedback.
                        guard !didFire else { return }
                        didFire = true
                        action()
                    }
                    .onEnded { _ in
                        if !didFire { action() }
                        didFire = false
                    }
            )
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

// MARK: - IconButton

/// 44 pt circle with a 20 pt Paper Mail icon (or a kept SF Symbol: chevrons, xmark).
struct IconButton: View {
    enum Variant { case card, filled }

    let glyph: Glyph
    let accessibilityLabel: LocalizedStringKey
    var variant: Variant = .card
    let action: () -> Void

    init(_ icon: PMIcon, accessibilityLabel: LocalizedStringKey, variant: Variant = .card, action: @escaping () -> Void) {
        self.glyph = .pm(icon)
        self.accessibilityLabel = accessibilityLabel
        self.variant = variant
        self.action = action
    }

    /// For the SF Symbols B3 keeps (chevrons, xmark).
    init(systemName: String, accessibilityLabel: LocalizedStringKey, variant: Variant = .card, action: @escaping () -> Void) {
        self.glyph = .sf(systemName)
        self.accessibilityLabel = accessibilityLabel
        self.variant = variant
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            GlyphView(glyph, size: DS.Icon.button, pmSize: DS.Icon.buttonIcon)
                .contentTransition(.symbolEffect(.replace))
                .animation(DS.Motion.iconSwap, value: glyph)
                .foregroundStyle(variant == .filled ? DS.Color.onPrimary : DS.Color.ink)
                .frame(width: DS.Size.iconButton, height: DS.Size.iconButton)
                .background(variant == .filled ? DS.Color.primary : DS.Color.card, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(accessibilityLabel)
    }
}

// MARK: - PrimaryButton

/// Full-width `primary` capsule. L = 56 pt / 16 pt label, M = 48 pt / 15 pt, S = 44 pt / 14 pt.
struct PrimaryButton: View {
    enum Size {
        case large, medium, small

        var height: CGFloat {
            switch self {
            case .large: DS.Size.buttonL
            case .medium: DS.Size.buttonM
            case .small: DS.Size.buttonS
            }
        }

        var style: DS.TextStyle {
            switch self {
            case .large: .bodyStrong
            case .medium: DS.TextStyle.body.weight(.extraBold)
            case .small: DS.TextStyle.label.weight(.extraBold)
            }
        }
    }

    let title: LocalizedStringKey
    var size: Size = .large
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .textStyle(size.style)
                .lineLimit(1)
                .foregroundStyle(isEnabled ? DS.Color.onPrimary : DS.Color.muted)
                .padding(.horizontal, DS.Space.rowPadH)
                .frame(maxWidth: .infinity, minHeight: size.height)
                .background(isEnabled ? DS.Color.primary : DS.Color.sunken, in: Capsule())
        }
        .buttonStyle(PressableStyle())
        .disabled(!isEnabled)
    }
}

// MARK: - OnPrimaryButton

/// Button that sits on a `primary` hero card. Filled = `onPrimary` fill + `primaryDeep` text;
/// secondary = `onPrimarySoft` fill + `onPrimary` text. Heights 48 (regular) or 40 (compact).
struct OnPrimaryButton<Accessory: View>: View {
    enum Variant { case filled, secondary }
    enum Size {
        case regular, compact

        var height: CGFloat { self == .regular ? DS.Size.buttonM : DS.Size.buttonXS }
        var style: DS.TextStyle {
            self == .regular ? DS.TextStyle.body.weight(.extraBold) : DS.TextStyle.label.weight(.extraBold)
        }
    }

    let title: LocalizedStringKey
    var variant: Variant = .filled
    var size: Size = .regular
    var fillsWidth = true
    let action: () -> Void
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.rowGap) {
                    Text(title).textStyle(size.style).lineLimit(1)
                    accessory()
                }
                VStack(spacing: DS.Space.s4) {
                    Text(title).textStyle(size.style).multilineTextAlignment(.center)
                    accessory()
                }
                .padding(.vertical, DS.Space.s8)
            }
            .foregroundStyle(variant == .filled ? DS.Color.primaryDeep : DS.Color.onPrimary)
            .padding(.horizontal, DS.Space.rowPadH)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: size.height)
            .background(variant == .filled ? DS.Color.onPrimary : DS.Color.onPrimarySoft, in: Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

extension OnPrimaryButton where Accessory == EmptyView {
    init(_ title: LocalizedStringKey, variant: Variant = .filled, size: Size = .regular, fillsWidth: Bool = true, action: @escaping () -> Void) {
        self.init(title: title, variant: variant, size: size, fillsWidth: fillsWidth, action: action) { EmptyView() }
    }
}

// MARK: - OutlineButton

/// 44 pt transparent capsule. `.line` = 1.5 pt `line` border + `ink` text;
/// `.emphasis` = 2 pt `primary` border + unsubscribe ink (Unsubscribe button).
struct OutlineButton: View {
    enum Variant { case line, emphasis }

    let title: LocalizedStringKey
    var variant: Variant = .line
    var fillsWidth = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .textStyle(DS.TextStyle.label.weight(.extraBold))
                .lineLimit(1)
                .foregroundStyle(variant == .emphasis ? DS.Color.unsubscribeInk : DS.Color.ink)
                .padding(.horizontal, DS.Space.rowPadH)
                .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: DS.Size.buttonS)
                .overlay {
                    Capsule()
                        .strokeBorder(
                            variant == .emphasis ? DS.Color.primary : DS.Color.line,
                            lineWidth: variant == .emphasis ? DS.Border.emphasis : DS.Border.hairline
                        )
                }
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

// MARK: - Previews

private struct ButtonsPreview: View {
    var body: some View {
        VStack(spacing: DS.Space.stack) {
            HStack(spacing: DS.Space.rowGap) {
                IconButton(systemName: "chevron.left", accessibilityLabel: "Back") {}
                IconButton(.archive, accessibilityLabel: "Archive") {}
                IconButton(.delete, accessibilityLabel: "Delete") {}
                IconButton(.compose, accessibilityLabel: "Compose", variant: .filled) {}
            }
            PrimaryButton(title: "Show 24 emails") {}
            PrimaryButton(title: "Remind me Jan 15", size: .small) {}
            HeroCard {
                OnPrimaryButton(title: "Start Morning Drop") {} accessory: {
                    CountBadge("5 cards", style: .inline)
                }
                HStack(spacing: DS.Space.rowGap) {
                    OnPrimaryButton("Archive all") {}
                    OnPrimaryButton("Review first", variant: .secondary) {}
                }
            }
            HStack(spacing: DS.Space.rowGap) {
                OutlineButton(title: "Open email") {}
                OutlineButton(title: "Unsubscribe", variant: .emphasis) {}
            }
        }
        .dsPreviewSurface()
    }
}

#Preview("Day") { ButtonsPreview().preferredColorScheme(.light) }
#Preview("Night") { ButtonsPreview().preferredColorScheme(.dark) }
