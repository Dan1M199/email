import SwiftUI
import UIKit

// MARK: - ScreenHeader

/// Pushed-screen title (Cleanup, Settings): `pageTitle` in a 44 pt row, optional `pageSubline` under it.
/// Back lives in the system navigation bar (native button and edge swipe). Once the big title scrolls
/// away, a compact title fades into the bar, like a native large title collapsing; `trailing` sits in
/// the bar too.
struct ScreenHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    var subline: LocalizedStringKey?
    @ViewBuilder var trailing: () -> Trailing

    @State private var titleVisible = true

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.tight) {
            PageTitleText(title: title)
                .onScrollVisibilityChange(threshold: 0.3) { titleVisible = $0 }
            if let subline { PageSublineText(text: subline) }
        }
        .foregroundStyle(DS.Color.ink)
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(title)
                    .textStyle(.cardTitle)
                    .foregroundStyle(DS.Color.ink)
                    .opacity(titleVisible ? 0 : 1)
                    .animation(DS.Motion.quick, value: titleVisible)
                    .accessibilityHidden(titleVisible)
            }
            if Trailing.self != EmptyView.self {
                ToolbarItem(placement: .topBarTrailing) { trailing() }
            }
        }
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(title: LocalizedStringKey, subline: LocalizedStringKey? = nil) {
        self.init(title: title, subline: subline) { EmptyView() }
    }
}

/// Top-level tab title (Ask): `pageTitle` in a 44 pt row, optional `pageSubline` 4 pt under it,
/// `trailing` aligned to the title row. Same grid as the Inbox header.
struct TabTitle<Trailing: View>: View {
    let title: LocalizedStringKey
    var subline: LocalizedStringKey?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.tight) {
            HStack(alignment: .center, spacing: DS.Space.rowGap) {
                PageTitleText(title: title)
                Spacer(minLength: 0)
                trailing().frame(minHeight: DS.Size.minHit)
            }
            if let subline { PageSublineText(text: subline) }
        }
        .foregroundStyle(DS.Color.ink)
    }
}

extension TabTitle where Trailing == EmptyView {
    init(title: LocalizedStringKey, subline: LocalizedStringKey? = nil) {
        self.init(title: title, subline: subline) { EmptyView() }
    }
}

/// Center the natural line before scaling it for switcher rows. This gives
/// Inbox, Search and pushed pages the same baseline at each Dynamic Type size.
struct PageTitleLine: ViewModifier {
    @ScaledMetric(relativeTo: .largeTitle) private var height = DS.TextStyle.pageTitle.lineHeight
    @ScaledMetric(relativeTo: .largeTitle) private var offset = DS.TextStyle.titleOpticalOffset

    func body(content: Content) -> some View {
        content
            .font(DS.TextStyle.pageTitle.font)
            .tracking(DS.TextStyle.pageTitle.tracking)
            .lineLimit(1)
            .frame(height: height)
            .offset(y: offset)
    }
}

/// The page title itself: `pageTitle`, one line, in a 44 pt row so every screen's title sits on the
/// same line (the Inbox title row is a 44 pt button).
struct PageTitleText: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .minimumScaleFactor(0.6)
            .modifier(PageTitleLine())
            .frame(minHeight: DS.Size.minHit, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The one secondary line under a page title.
struct PageSublineText: View {
    let text: LocalizedStringKey

    var body: some View {
        Text(text)
            .textStyle(.pageSubline)
            .foregroundStyle(DS.Color.muted)
            .lineLimit(1)
    }
}

// MARK: - SearchFieldButton

/// Looks like SearchField but is a button (Inbox: tap → Ask tab with the keyboard up).
struct SearchFieldButton: View {
    var placeholder: LocalizedStringKey = "Search all mail"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.inner) {
                PMIconView(.ask, size: DS.Icon.button)
                Text(placeholder)
                    .font(DS.Font.bitter(16, .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(DS.Color.muted)
            .padding(.horizontal, DS.Space.s16)
            .frame(height: DS.Size.fieldSearch)
            .background(DS.Color.card, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.98))
    }
}

// MARK: - SectionHeader

/// "Priority" `section` title with an optional `link` action ("See all"). In a `stack` (16) column it
/// takes 24 above and 8 below, so it reads as the head of its rows rather than floating between blocks.
struct SectionHeader: View {
    let title: String
    var actionTitle: LocalizedStringKey?
    var action: () -> Void = {}

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.rowGap) {
            Text(title)
                .textStyle(.section)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let actionTitle {
                Button(action: action) {
                    Text(actionTitle)
                        .textStyle(DS.TextStyle.label.weight(.bold))
                        .foregroundStyle(DS.Color.link)
                        .frame(minHeight: DS.Size.minHit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Fitts: a 44 pt target that doesn't push the heading away from its rows.
                .padding(.vertical, -DS.Space.s12)
            }
        }
        .padding(.top, DS.Space.section - DS.Space.stack)
        .padding(.bottom, DS.Space.rowGap - DS.Space.stack)
    }
}

/// The quiet date line inside a list ("Today", "Last week"): 14 Bold `muted`, inset to the row's
/// content edge. Groups after the first get 16 more space above, so the gap does most of the grouping
/// and the words only confirm it.
struct DateGroupLabel: View {
    let title: String
    var isFirst = false

    var body: some View {
        Text(title)
            .textStyle(DS.TextStyle.label.weight(.bold))
            .foregroundStyle(DS.Color.muted)
            .padding(.leading, DS.Space.s16)
            .padding(.top, isFirst ? 0 : DS.Space.s16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Group label above a block: 14 ExtraBold `muted`.
struct GroupLabel: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .textStyle(DS.TextStyle.label.weight(.extraBold))
            .foregroundStyle(DS.Color.muted)
    }
}

// MARK: - EmptyStateCard

/// Positive empty state ("Inbox zero", "No iCloud mail") on a `card` surface.
struct EmptyStateCard: View {
    let icon: Glyph
    let title: String
    let message: String
    var actionTitle: LocalizedStringKey?
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: DS.Space.inner) {
            // Empty-state art is duotone (B3); kept SF Symbols (checkmark, exclamationmark) stay tinted.
            GlyphView(icon, size: DS.Icon.emptyState, style: .duotone)
                .foregroundStyle(DS.Color.softInk)
                .frame(width: 64, height: 64)
                .background(DS.Color.soft, in: Circle())
            Text(title)
                .textStyle(.section)
                .multilineTextAlignment(.center)
            Text(message)
                .textStyle(.caption)
                .foregroundStyle(DS.Color.muted)
                .multilineTextAlignment(.center)
            if let actionTitle {
                OutlineButton(title: actionTitle, action: action)
                    .padding(.top, DS.Space.s4)
            }
        }
        .padding(DS.Space.cardPadHero)
        .frame(maxWidth: .infinity)
        .background(DS.Color.card, in: .ds(DS.Radius.r28))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - RemovableChip

/// Active-filter chip under the Inbox title ("Unread ×"). Tap removes it.
struct RemovableChip: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.tight) {
                Text(title)
                    .textStyle(DS.TextStyle.label.weight(.extraBold))
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .heavy))
            }
            .foregroundStyle(DS.Color.softInk)
            .padding(.horizontal, DS.Space.s12)
            .frame(minHeight: 36)
            .background(DS.Color.soft, in: Capsule())
            .frame(minHeight: DS.Size.minHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Remove filter \(title)")
    }
}

// MARK: - StatusButton

/// Outline button that morphs into a `soft` done state ("Unsubscribe" → "Unsubscribed").
struct StatusButton: View {
    let title: String
    let doneTitle: String
    let isDone: Bool
    let action: () -> Void

    var body: some View {
        Group {
            if isDone {
                Text(doneTitle)
                    .textStyle(DS.TextStyle.label.weight(.extraBold))
                    .foregroundStyle(DS.Color.softInk)
                    .padding(.horizontal, DS.Space.rowPadH)
                    .frame(minHeight: DS.Size.buttonS)
                    .background(DS.Color.soft, in: Capsule())
                    .transition(.opacity)
            } else {
                OutlineButton(title: LocalizedStringKey(title), variant: .emphasis, action: action)
                    .transition(.opacity)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .animation(DS.Motion.quick, value: isDone)
        .sensoryFeedback(.success, trigger: isDone) { _, new in new }
    }
}

// MARK: - ToastHost

/// Renders the current toast at the bottom, `bottomPadding` above the safe area.
struct ToastHost: View {
    @Environment(UndoCenter.self) private var toasts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var bottomPadding: CGFloat

    var body: some View {
        ZStack {
            if let item = toasts.current {
                Group {
                    if item.hasUndo {
                        Toast(message: LocalizedStringKey(item.message), kind: item.kind, actionTitle: LocalizedStringKey(item.actionTitle)) {
                            toasts.performUndo()
                        }
                    } else {
                        Toast(message: LocalizedStringKey(item.message), kind: item.kind, actionTitle: nil)
                    }
                }
                .id(item.id)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, DS.Space.screenH)
        .padding(.bottom, bottomPadding)
        .animation(DS.Motion.quick, value: toasts.current)
        // Confirmations (no Undo) get the success haptic with their pulse; undoable actions already
        // had their gesture's haptic.
        .sensoryFeedback(trigger: toasts.current) { _, item in
            guard let item, !item.hasUndo, item.kind == .success else { return nil }
            return .success
        }
    }
}

// MARK: - Swipe back with a hidden navigation bar

/// Message hides the system bar (its header pill holds Back), which disables the edge-swipe back
/// gesture by default. C5 requires that gesture, so re-enable it.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}


// MARK: - Skeleton shimmer

extension View {
    /// Skeleton loading (C12): a soft highlight sweeps across the placeholder shapes. Reduce Motion
    /// shows the placeholders still.
    func shimmer() -> some View { modifier(Shimmer()) }

    /// Success pulse (C11): scale 1 → 1.15 → 1 on the `pulse` spring each time `trigger` changes.
    func successPulse<T: Equatable>(_ trigger: T, delay: Double = 0) -> some View { modifier(SuccessPulse(trigger: trigger, delay: delay)) }
}

private struct Shimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion {
                    GeometryReader { proxy in
                        LinearGradient(
                            colors: [.clear, DS.Color.card.opacity(0.7), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: proxy.size.width * 0.6)
                        .offset(x: phase * proxy.size.width)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(DS.Motion.shimmer) { phase = 1.4 }
            }
    }
}

private struct SuccessPulse<T: Equatable>: ViewModifier {
    let trigger: T
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .onChange(of: trigger) {
                guard !reduceMotion else { return }
                withAnimation(DS.Motion.pulse.delay(delay)) { scale = DS.Motion.pulseScale } completion: {
                    withAnimation(DS.Motion.pulse) { scale = 1 }
                }
            }
    }
}
