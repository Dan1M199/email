import SwiftUI

// MARK: - BottomBar

enum AppTab: String, CaseIterable, Identifiable {
    case inbox, ask, later, today

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .inbox: "tray"
        case .ask: "magnifyingglass"
        case .later: "clock"
        case .today: "calendar"
        }
    }

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .ask: "Ask"
        case .later: "Later"
        case .today: "Today"
        }
    }
}

/// [Filter] [Inbox · Ask · Later · Today] [Compose], sitting on the bottom safe area.
struct BottomBar: View {
    @Binding var selection: AppTab
    var activeFilterCount = 0
    var onFilter: () -> Void = {}
    var onCompose: () -> Void = {}
    /// Long-press on the Inbox tab (opens the account dropdown, C2.2).
    var onLongPressInbox: (() -> Void)?

    var body: some View {
        HStack(spacing: DS.Space.rowGap) {
            filterButton
            tabPill
            composeButton
        }
        .padding(.horizontal, DS.Space.rowPadH)
    }

    private var filterButton: some View {
        Button(action: onFilter) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: DS.Icon.barLarge, weight: .semibold))
                .foregroundStyle(DS.Color.ink)
                .frame(width: DS.Size.barItem, height: DS.Size.barItem)
                .background(DS.Color.card, in: Circle())
                .overlay { Circle().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
                .overlay(alignment: .topTrailing) {
                    if activeFilterCount > 0 {
                        Text(activeFilterCount.formatted())
                            .font(DS.Font.bitter(12, .extraBold, relativeTo: .caption))
                            .foregroundStyle(DS.Color.onPrimary)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 24, minHeight: 24)
                            .background(DS.Color.primary, in: Capsule())
                            .overlay { Capsule().stroke(DS.Color.bg, lineWidth: DS.Border.emphasis) }
                            .offset(x: 2, y: -2)
                    }
                }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(activeFilterCount > 0 ? "Filter, \(activeFilterCount) active" : "Filter")
    }

    private var tabPill: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { tab in
                let isActive = tab == selection
                // Tabs switch on touch-down; the whole slot is the target, not just the circle.
                PressDownButton {
                    selection = tab
                } label: {
                    Image(systemName: tab.systemImage)
                        .font(.system(size: DS.Icon.bar, weight: .semibold))
                        .foregroundStyle(isActive ? DS.Color.softInk : DS.Color.muted)
                        .frame(width: DS.Size.tabItem, height: DS.Size.tabItem)
                        .background(isActive ? DS.Color.soft : .clear, in: Circle())
                        .frame(maxWidth: .infinity, minHeight: DS.Size.barItem)
                        .contentShape(Rectangle())
                }
                .frame(maxWidth: .infinity)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(isActive ? .isSelected : [])
                .modifier(InboxLongPress(isInbox: tab == .inbox, action: onLongPressInbox))
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: DS.Size.barItem)
        .background(DS.Color.card, in: Capsule())
        .overlay { Capsule().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
    }

    private var composeButton: some View {
        Button(action: onCompose) {
            Image(systemName: "pencil")
                .font(.system(size: DS.Icon.compose, weight: .semibold))
                .foregroundStyle(DS.Color.onPrimary)
                .frame(width: DS.Size.barItem, height: DS.Size.barItem)
                .background(DS.Color.primary, in: Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Compose")
    }
}

/// Long-press on the Inbox tab item, with a matching VoiceOver action.
private struct InboxLongPress: ViewModifier {
    let isInbox: Bool
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if isInbox, let action {
            content
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in action() })
                .accessibilityAction(named: "Switch mailbox", action)
        } else {
            content
        }
    }
}

// MARK: - BottomFade

/// `bg` gradient behind the bottom bar: 0% → 100% opacity by 55% of its height. Not hit-testable.
struct BottomFade: View {
    let height: CGFloat

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: DS.Color.bg.opacity(0), location: 0),
                .init(color: DS.Color.bg, location: 0.55),
                .init(color: DS.Color.bg, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - FloatingSheet

/// Custom floating sheet: `scrim` behind, an inset (8 pt) `bg` card with r36 and a grabber.
/// Dismiss by tapping the scrim or dragging the card down.
private struct FloatingSheetModifier<SheetContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let usageKey: String
    @ViewBuilder var sheetContent: () -> SheetContent

    @State private var dragOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Full spring the first couple of times, then quicker (C11 frequency of use).
    private var animation: Animation {
        reduceMotion ? DS.Motion.quick : DS.Motion.byUse(usageKey, full: DS.Motion.standard)
    }

    func body(content: Content) -> some View {
        content
            // Stage the focus (C11): what's behind steps back, instantly.
            .scaleEffect(isPresented && !reduceMotion ? DS.Focus.scale : 1)
            .blur(radius: isPresented && !reduceMotion ? DS.Focus.blur : 0)
            .allowsHitTesting(!isPresented)
            .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim, value: isPresented)
            // The scaled screen's edges show `bg`, never the window behind.
            .background { DS.Color.bg.ignoresSafeArea() }
            .overlay {
                ZStack(alignment: .bottom) {
                    if isPresented {
                        DS.Color.scrim
                            .ignoresSafeArea()
                            .onTapGesture { dismiss() }
                            .transition(.opacity.animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim))
                            .zIndex(0)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel("Dismiss")

                        // Always above the scrim, even while the two transition on different curves.
                        card
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                            .zIndex(1)
                    }
                }
                .animation(animation, value: isPresented)
            }
            .onChange(of: isPresented) { _, shown in
                if !shown { DS.Motion.recordUse(usageKey) }
            }
    }

    private var card: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(DS.Color.line)
                .frame(width: DS.Size.grabber.width, height: DS.Size.grabber.height)
                .padding(.top, DS.Space.inner)
                .accessibilityHidden(true)
            sheetContent()
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(DS.Color.ink)
        .background(DS.Color.bg, in: .ds(DS.Radius.r36))
        .padding(DS.Space.rowGap)
        .offset(y: dragOffset)
        .gesture(
            DragGesture()
                // Down follows the finger; up rubber-bands and springs back.
                .onChanged { dragOffset = $0.translation.height >= 0 ? $0.translation.height : DS.Motion.rubberBand($0.translation.height) }
                .onEnded { value in
                    if value.translation.height > 120 || value.predictedEndTranslation.height > 300 {
                        dismiss()
                    }
                    withAnimation(DS.Motion.standard) { dragOffset = 0 }
                }
        )
        .ignoresSafeArea(edges: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismiss() }
    }

    private func dismiss() {
        isPresented = false
    }
}

extension View {
    /// Presents `content` in a DS FloatingSheet. Apply near the root so the scrim covers the screen.
    /// `usageKey` counts opens, so a sheet used often animates less (C11).
    func floatingSheet<Content: View>(isPresented: Binding<Bool>, usageKey: String = "sheet", @ViewBuilder content: @escaping () -> Content) -> some View {
        modifier(FloatingSheetModifier(isPresented: isPresented, usageKey: usageKey, sheetContent: content))
    }
}

/// Sheet header: `heading` title with an optional trailing accessory (e.g. Reset).
struct SheetHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack {
            Text(title)
                .textStyle(.heading)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing()
        }
    }
}

// MARK: - Toast

/// `ink` capsule with `bg` text: "Archived · Undo".
struct Toast: View {
    let message: LocalizedStringKey
    var kind = UndoCenter.Item.Kind.success
    var actionTitle: LocalizedStringKey? = "Undo"
    var action: () -> Void = {}

    /// Flips on appear so the icon pulses once (C11 success pulse).
    @State private var appeared = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: kind == .success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: DS.Icon.label, weight: .bold))
                .foregroundStyle(kind == .success ? DS.Color.soft : DS.Color.bg)
                .successPulse(appeared)
                .onAppear { appeared = true }
                .accessibilityHidden(true)
            Text(message)
                .font(DS.Font.bitter(15, .bold, relativeTo: .callout))
                .foregroundStyle(DS.Color.bg)
            if let actionTitle {
                Text("·")
                    .font(DS.Font.bitter(15, .bold, relativeTo: .callout))
                    .foregroundStyle(DS.Color.bg)
                    .accessibilityHidden(true)
                Button(action: action) {
                    Text(actionTitle)
                        .font(DS.Font.bitter(15, .extraBold, relativeTo: .callout))
                        .foregroundStyle(DS.Color.soft)
                        // Fitts: the word is small, the target isn't.
                        .padding(.horizontal, DS.Space.rowGap)
                        .frame(minHeight: DS.Size.minHit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .padding(.vertical, -DS.Space.inner)
                .padding(.trailing, -DS.Space.rowGap)
            }
        }
        .padding(.vertical, DS.Space.inner)
        .padding(.horizontal, 18)
        .background(DS.Color.ink, in: Capsule())
    }
}

// MARK: - Menu (avatar menu)

struct MenuCardItem: Identifiable {
    let id = UUID()
    let title: LocalizedStringKey
    let systemImage: String
    var badge: String?
    let action: () -> Void
}

/// Anchored avatar menu: width 236, padding 8, r26, `card` + hairline. Items 48 high, r18.
struct MenuCard: View {
    let items: [MenuCardItem]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                Button(action: item.action) {
                    HStack(spacing: DS.Space.inner) {
                        Image(systemName: item.systemImage)
                            .font(.system(size: DS.Icon.button, weight: .semibold))
                            .frame(width: DS.Icon.button)
                        Text(item.title)
                            .textStyle(DS.TextStyle.bodyStrong.weight(.bold))
                        Spacer(minLength: DS.Space.rowGap)
                        if let badge = item.badge {
                            CountBadge(badge)
                        }
                    }
                    .foregroundStyle(DS.Color.ink)
                    .padding(.horizontal, 14)
                    .frame(minHeight: DS.Size.buttonM)
                    .contentShape(.ds(DS.Radius.r18))
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(DS.Space.rowGap)
        .frame(width: 236)
        .background(DS.Color.card, in: .ds(DS.Radius.r26))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.r26, style: .continuous)
                .strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline)
        }
    }
}

// MARK: - Previews

private struct ChromePreview: View {
    @State private var tab = AppTab.inbox
    @State private var showSheet = false

    var body: some View {
        VStack(spacing: DS.Space.stack) {
            MenuCard(items: [
                .init(title: "Cleanup", systemImage: "archivebox", badge: "1,206") {},
                .init(title: "Settings", systemImage: "gearshape") {},
            ])
            Toast(message: "Archived")
            PrimaryButton(title: "Show sheet", size: .medium) { showSheet = true }
            Spacer()
        }
        .dsPreviewSurface()
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                BottomFade(height: 130)
                BottomBar(selection: $tab, activeFilterCount: 3)
            }
        }
        .floatingSheet(isPresented: $showSheet) {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                SheetHeader(title: "Filter and sort") {}
                PrimaryButton(title: "Show 24 emails") { showSheet = false }
            }
            .padding(EdgeInsets(top: DS.Space.inner, leading: DS.Space.screenH, bottom: DS.Space.screenH, trailing: DS.Space.screenH))
        }
    }
}

#Preview("Day") { ChromePreview().preferredColorScheme(.light) }
#Preview("Night") { ChromePreview().preferredColorScheme(.dark) }
