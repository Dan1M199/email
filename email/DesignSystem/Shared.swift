import SwiftUI
import UIKit

// MARK: - ScreenHeader

/// Pushed-screen header: back IconButton, gap 10, then the `displayXL` title (Cleanup, Settings).
struct ScreenHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    var subline: LocalizedStringKey?
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                IconButton(systemName: "chevron.left", accessibilityLabel: "Back") { dismiss() }
                Spacer()
                trailing()
            }
            if let subline {
                Text(subline)
                    .textStyle(.label)
                    .foregroundStyle(DS.Color.muted)
            }
            Text(title)
                .textStyle(.displayXL)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
        }
        .foregroundStyle(DS.Color.ink)
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(title: LocalizedStringKey, subline: LocalizedStringKey? = nil) {
        self.init(title: title, subline: subline) { EmptyView() }
    }
}

/// Top-level tab title: optional `muted` subline + `displayXL`.
struct TabTitle<Trailing: View>: View {
    let title: LocalizedStringKey
    var subline: LocalizedStringKey?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                if let subline {
                    Text(subline)
                        .textStyle(.label)
                        .foregroundStyle(DS.Color.muted)
                }
                Text(title)
                    .textStyle(.displayXL)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: DS.Space.rowGap)
            trailing()
        }
        .foregroundStyle(DS.Color.ink)
    }
}

extension TabTitle where Trailing == EmptyView {
    init(title: LocalizedStringKey, subline: LocalizedStringKey? = nil) {
        self.init(title: title, subline: subline) { EmptyView() }
    }
}

// MARK: - SearchFieldButton

/// Looks like SearchField but is a button (Inbox: tap → Ask tab with the keyboard up).
struct SearchFieldButton: View {
    var placeholder: LocalizedStringKey = "Search all mail"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: DS.Icon.button, weight: .semibold))
                Text(placeholder)
                    .font(DS.Font.bitter(16, .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(DS.Color.muted)
            .padding(.horizontal, 18)
            .frame(height: DS.Size.fieldSearch)
            .background(DS.Color.card, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.98))
    }
}

// MARK: - SectionHeader

/// "Priority" `section` title with an optional `link` action ("See all").
struct SectionHeader: View {
    let title: String
    var actionTitle: LocalizedStringKey?
    var action: () -> Void = {}

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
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
            }
        }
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
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: LocalizedStringKey?
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: DS.Space.inner) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .semibold))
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
                    .padding(.top, 4)
            }
        }
        .padding(DS.Space.cardPadDrop)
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
            HStack(spacing: 6) {
                Text(title)
                    .textStyle(DS.TextStyle.label.weight(.extraBold))
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .heavy))
            }
            .foregroundStyle(DS.Color.softInk)
            .padding(.horizontal, 14)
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
                        Toast(message: LocalizedStringKey(item.message), kind: item.kind) { toasts.performUndo() }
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

/// Every pushed screen draws its own back button and hides the system bar, which disables
/// the edge-swipe back gesture by default. C5 requires that gesture, so re-enable it.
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
    func successPulse<T: Equatable>(_ trigger: T) -> some View { modifier(SuccessPulse(trigger: trigger)) }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .onChange(of: trigger) {
                guard !reduceMotion else { return }
                withAnimation(DS.Motion.pulse) { scale = DS.Motion.pulseScale } completion: {
                    withAnimation(DS.Motion.pulse) { scale = 1 }
                }
            }
    }
}
