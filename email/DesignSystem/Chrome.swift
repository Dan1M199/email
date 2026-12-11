import SwiftUI

// MARK: - BottomBar

/// Dec 10: the bar carries Mailbox and Search only. Later and Today are parked (their views stay in
/// `Screens/LaterToday/`, unwired); snoozed mail is reached from the switcher's Snoozed folder.
enum AppTab: String, CaseIterable, Identifiable {
    case inbox, ask

    var id: String { rawValue }

    var icon: PMIcon {
        switch self {
        case .inbox: .inbox
        case .ask: .ask
        }
    }

    var title: String {
        switch self {
        case .inbox: "Mailbox"
        case .ask: "Search"
        }
    }
}

/// [Filter] [Mailbox · Search] [Compose], sitting on the bottom safe area.
struct BottomBar: View {
    @Binding var selection: AppTab
    var activeFilterCount = 0
    var onFilter: () -> Void = {}
    var onCompose: () -> Void = {}
    /// Shrunk while scrolling down or after a tap elsewhere; any touch on the bar brings it back.
    var isMinimized = false
    /// Bumped when filters are confirmed: the filter button pulses (C11 success pulse).
    var filterConfirmed = 0
    /// Bumped the moment the filter tray has folded back into the button: it pulses as it takes over.
    var filterLanded = 0
    /// The filter tray covers the button (open, or folding back into it): the tray draws its own copy.
    var isFilterCovered = false
    var onExpand: () -> Void = {}
    /// Reports the filter button's global frame (the filter tray grows out of it).
    var onFilterFrame: ((CGRect) -> Void)?
    /// Long-press on the Inbox tab (opens the account dropdown, C2.2).
    var onLongPressInbox: (() -> Void)?

    var body: some View {
        HStack(spacing: DS.Space.rowGap) {
            filterButton
            // The pill hugs its two tabs and sits centered between Filter and Compose.
            Spacer(minLength: 0)
            tabPill
            Spacer(minLength: 0)
            composeButton
        }
        .padding(.horizontal, DS.Space.rowPadH)
        .scaleEffect(isMinimized && !reduceMotion ? DS.Bar.minimizedScale : 1, anchor: .bottom)
        .opacity(isMinimized && reduceMotion ? 0.85 : 1)
        // A touch on the shrunk bar restores it while the touched control still acts.
        .simultaneousGesture(
            DragGesture(minimumDistance: 0).onChanged { _ in
                if isMinimized { onExpand() }
            }
        )
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var filterButton: some View {
        Button(action: onFilter) {
            // Duotone while filters are on (B3: active states only).
            PMIconView(.filter, size: DS.Icon.barFilter, style: activeFilterCount > 0 ? .duotone : .line)
                .foregroundStyle(DS.Color.ink)
                .frame(width: DS.Size.barItem, height: DS.Size.barItem)
                .background { BarGlass(shape: Circle()) }
                .overlay { Circle().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
                .overlay(alignment: .topTrailing) {
                    if activeFilterCount > 0 {
                        Text(activeFilterCount.formatted())
                            .font(DS.Font.bitter(12, .extraBold, relativeTo: .caption))
                            // The count rolls to its new value as filters change.
                            .contentTransition(.numericText(value: Double(activeFilterCount)))
                            .animation(DS.Motion.quick, value: activeFilterCount)
                            .foregroundStyle(DS.Color.onPrimary)
                            .padding(.horizontal, DS.Space.s8)
                            .frame(minWidth: DS.Badge.min, minHeight: DS.Badge.min)
                            .background(DS.Color.primary, in: Capsule())
                            .overlay { Capsule().stroke(DS.Color.bg, lineWidth: DS.Border.emphasis) }
                            .offset(x: DS.Badge.offset, y: -DS.Badge.offset)
                    }
                }
        }
        .buttonStyle(PressableStyle())
        // The tray's copy stands in for it while the tray is up; the swap is instant, never faded.
        .opacity(isFilterCovered ? 0 : 1)
        .animation(nil, value: isFilterCovered)
        // Only the full-size bar's frame: the tray opens with a touch on the bar, which restores it, so
        // the button is full size by the time the tray folds back. A frame read while the bar is shrunk
        // (0.88) would land the fold beside the button, in empty space.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if !isMinimized { onFilterFrame?(frame) }
        }
        // After the frame is read, so the pulse never moves the tray's origin.
        // The button catches the tray: it pulses as the fold lands, however the tray was closed.
        .successPulse(filterLanded)
        .sensoryFeedback(.success, trigger: filterConfirmed)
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
                    PMIconView(tab.icon, size: DS.Icon.barTab, style: isActive ? .duotone : .line)
                        .foregroundStyle(isActive ? DS.Color.softInk : DS.Color.muted)
                        .frame(width: DS.Size.tabItem, height: DS.Size.tabItem)
                        .background(isActive ? DS.Color.soft : .clear, in: Circle())
                        .frame(width: DS.Size.barItem, height: DS.Size.barItem)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(isActive ? .isSelected : [])
                .modifier(InboxLongPress(isInbox: tab == .inbox, action: onLongPressInbox))
            }
        }
        .padding(.horizontal, DS.Space.s4)
        .frame(height: DS.Size.barItem)
        .background { BarGlass(shape: Capsule()) }
        .overlay { Capsule().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
    }

    private var composeButton: some View {
        Button(action: onCompose) {
            PMIconView(.compose, size: DS.Icon.compose)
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

/// `bg` gradient behind Ask's input: 0% → 100% opacity by 55% of its height, continuing through the
/// home-indicator area. Not hit-testable. Place it so its bottom sits on the bottom safe-area edge.
struct BottomFade: View {
    let height: CGFloat

    var body: some View {
        // A fixed frame can't grow into the safe area, so the fade is a flexible background of one.
        Color.clear
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .background {
                LinearGradient(
                    stops: [
                        .init(color: DS.Color.bg.opacity(0), location: 0),
                        .init(color: DS.Color.bg, location: 0.55),
                        .init(color: DS.Color.bg, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(.container, edges: .bottom)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Bar glass

/// Frosted fill for the bar's controls: a material blur under a `card` tint.
struct BarGlass<S: Shape>: View {
    let shape: S

    var body: some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(DS.Color.card.opacity(DS.Bar.glassTint))
        }
    }
}

// MARK: - FloatingSheet

/// Custom floating sheet: `scrim` behind, an inset (8 pt) `bg` card with r36 and a grabber.
/// Dismiss by tapping the scrim or dragging the card down.
///
/// With an `origin` (the filter button) the card grows out of that control and folds back into it
/// (C2.1). That card stays mounted while closed (hidden, not hit-testable), so opening never pays for
/// building and laying out the sheet: the morph is a clip shape and a few opacities, interpolated per
/// frame by the renderer with no view updates.
///
/// Dragging lives in `FloatingSheetCard`, so a drag frame updates that one small view, never this
/// modifier (whose `content` is the whole app).
private struct FloatingSheetModifier<SheetContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let usageKey: String
    /// Global frame of the control the sheet grows out of (the filter button); nil rises from the bottom.
    let origin: CGRect?
    /// `true` while the morphing card covers the control (hide the real one), `false` the moment it has
    /// folded back into it (show it again, pulse). Without a morph, `false` as the sheet closes.
    let onCover: ((Bool) -> Void)?
    @ViewBuilder var sheetContent: () -> SheetContent

    /// The morphing card's own global frame, measured on it (outside its drag offset). The control's
    /// frame minus this one places the control in the card's space exactly, wherever the card's safe
    /// area ends.
    @State private var cardFrame: CGRect = .zero
    /// Morph: 0 = the control, 1 = the card. Only ever changed inside an animation.
    @State private var morph: CGFloat = 0
    /// The morphing card is drawn (open, or still folding back into the control).
    @State private var morphShown = false
    /// The open has finished: the button-coloured underlayer switches off (the opaque card covers it).
    @State private var settledOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Full curve the first couple of times, then quicker (C11 frequency of use). The morph eases in
    /// without overshoot, so the card never shrinks past the control or bounces off it.
    private var animation: Animation {
        if reduceMotion { return DS.Motion.quick }
        return morphOrigin == nil
            ? DS.Motion.byUse(usageKey, full: DS.Motion.standard)
            : DS.Motion.byUse(usageKey, full: DS.Tray.morph, frequent: DS.Tray.morphFrequent)
    }

    private var morphOrigin: CGRect? {
        reduceMotion ? nil : origin
    }

    func body(content: Content) -> some View {
        content
            // Stage the focus (C11): what's behind steps back, instantly. No blur here: blurring the
            // whole app costs a full-screen offscreen pass on every frame the sheet moves (C11 note).
            .scaleEffect(isPresented && !reduceMotion ? DS.Focus.scale : 1)
            .allowsHitTesting(!isPresented)
            .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim, value: isPresented)
            // The scaled screen's edges show `bg`, never the window behind.
            .background { DS.Color.bg.ignoresSafeArea() }
            .overlay {
                ZStack(alignment: .bottom) {
                    // Holds the ZStack at full screen whether or not the scrim is in it, so the card's
                    // place never changes when the scrim comes and goes (it would jump by the bar's inset).
                    Color.clear
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    if isPresented {
                        DS.Color.scrim
                            .ignoresSafeArea()
                            .onTapGesture { dismiss() }
                            .transition(.opacity.animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim))
                            .zIndex(0)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel("Dismiss")
                    }
                    if let origin = morphOrigin {
                        card(morph: TrayMorph(
                            origin: origin,
                            card: cardFrame,
                            inset: DS.Space.rowGap,
                            progress: morph,
                            isOpen: morph >= 1,
                            showsFill: morphShown && !settledOpen
                        ))
                        // Measured here, outside the card's drag offset: its resting frame.
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardFrame = $0 }
                        .opacity(morphShown ? 1 : 0)
                        .allowsHitTesting(isPresented)
                        .accessibilityHidden(!isPresented)
                        .ignoresSafeArea(edges: .bottom)
                        .zIndex(1)
                    } else if isPresented {
                        // Always above the scrim, even while the two transition on different curves.
                        card(morph: nil)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                            .ignoresSafeArea(edges: .bottom)
                            .zIndex(1)
                    }
                }
                .animation(animation, value: isPresented)
            }
            .onChange(of: isPresented) { _, shown in
                // The curve this open or close is drawn with (the card's drag release uses it too);
                // read before counting the use, which can switch it to the quicker one for next time.
                let animation = animation
                if !shown { DS.Motion.recordUse(usageKey) }
                guard morphOrigin != nil else {
                    if !shown { onCover?(false) }
                    return
                }
                var instant = Transaction()
                instant.disablesAnimations = true
                if shown {
                    withTransaction(instant) {
                        morphShown = true
                        settledOpen = false
                    }
                    onCover?(true)
                    withAnimation(animation) { morph = 1 } completion: {
                        if isPresented { withTransaction(instant) { settledOpen = true } }
                    }
                } else {
                    withTransaction(instant) { settledOpen = false }
                    withAnimation(animation) { morph = 0 } completion: {
                        guard !isPresented else { return }
                        // The card is the control now, pixel for pixel: swap in the real one.
                        withTransaction(instant) { morphShown = false }
                        onCover?(false)
                    }
                }
            }
    }

    private func card(morph: TrayMorph?) -> some View {
        FloatingSheetCard(morph: morph, release: animation, dismiss: dismiss) {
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
            // Its children move as one block; nothing inside animates its own layout mid-morph.
            .geometryGroup()
        }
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
    /// `origin` (a global frame) makes the card grow out of that control instead of rising from the bottom;
    /// `onCover` reports when the card covers it (`true`) and when it has folded back in (`false`).
    func floatingSheet<Content: View>(
        isPresented: Binding<Bool>,
        usageKey: String = "sheet",
        origin: CGRect? = nil,
        onCover: ((Bool) -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        modifier(FloatingSheetModifier(isPresented: isPresented, usageKey: usageKey, origin: origin, onCover: onCover, sheetContent: content))
    }
}

/// The floating card plus its drag-to-dismiss. Holds the drag offset itself, so a drag frame re-runs only
/// this body: the card's content is a built value whose body doesn't run again.
private struct FloatingSheetCard<Card: View>: View {
    let morph: TrayMorph?
    /// The sheet's open/close curve; a drag that dismisses springs back on it, in step with the morph, so
    /// the card folds into the button in one motion (no bounce up first).
    let release: Animation
    let dismiss: () -> Void
    @ViewBuilder let card: Card

    @State private var dragOffset: CGFloat = 0
    /// The translation when the drag was recognized: subtracted, so the card doesn't jump by the
    /// recognition distance and then follows the finger 1:1 from where it was touched.
    @State private var dragStart: CGFloat?

    var body: some View {
        morphed
            .offset(y: dragOffset)
            .gesture(
                DragGesture(minimumDistance: DS.Space.s8)
                    .onChanged { value in
                        let start = dragStart ?? value.translation.height
                        if dragStart == nil { dragStart = start }
                        let distance = value.translation.height - start
                        // Down follows the finger; up rubber-bands and springs back.
                        dragOffset = distance >= 0 ? distance : DS.Motion.rubberBand(distance)
                    }
                    .onEnded { value in
                        let start = dragStart ?? 0
                        dragStart = nil
                        let distance = value.translation.height - start
                        let projected = value.predictedEndTranslation.height - start
                        if distance > DS.Sheet.dismissDistance || projected > DS.Sheet.dismissProjection {
                            dismiss()
                            withAnimation(release) { dragOffset = 0 }
                        } else {
                            withAnimation(DS.Motion.standard) { dragOffset = 0 }
                        }
                    }
            )
    }

    @ViewBuilder
    private var morphed: some View {
        if let morph {
            card.modifier(morph)
        } else {
            card
        }
    }
}

/// The sheet card morphing out of the round filter button (C2.1). Its body runs per frame while the morph
/// moves (cheap: a few modifiers around the card, whose own body doesn't run again).
///
/// Layers, inside the morphing clip: the button's fill at the bottom, the card above it, and the button's
/// icon on top. Opening, the icon and hairline fade off and the card fades in over the fill; closing, the
/// card fades away first, so what shrinks is the button itself (fill, hairline, icon), and it lands
/// looking like the button it hands over to.
///
/// The fill is solid `card`, not the button's material: a backdrop blur inside an animated clip trails
/// the clip by several frames (a pale ghost of the tray drifting over the landed button). Over the
/// Inbox the button's glass renders within a few levels of `card`, so the swap doesn't show.
private struct TrayMorph: ViewModifier, Animatable {
    /// The control's global frame.
    let origin: CGRect
    /// The card view's global frame (`FloatingSheetModifier.cardFrame`).
    let card: CGRect
    /// Transparent margin between the card view's bounds and the visible card.
    let inset: CGFloat
    /// Interpolated per frame (this modifier is `Animatable`), so the clip, the fill, the hairline and the
    /// icon are all drawn from one value on every frame. An animatable clip shape is animated on its own
    /// track instead, and trailed the hairline by several frames: a ghost of the tray over the landed button.
    var progress: CGFloat
    /// Where the morph is headed (the model value, not interpolated): drives the fades.
    let isOpen: Bool
    /// Draw the button-coloured underlayer (while moving; off once the open has settled).
    let showsFill: Bool

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let control = CGRect(
            x: origin.minX - card.minX,
            y: origin.minY - card.minY,
            width: origin.width,
            height: origin.height
        )
        let shape = TrayMorphShape(control: control, inset: inset, progress: progress)
        content
            .opacity(isOpen ? 1 : 0)
            .animation(DS.Tray.copyFade, value: isOpen)
            .background {
                if showsFill { DS.Color.card }
            }
            .overlay(alignment: .topLeading) {
                PMIconView(.filter, size: DS.Icon.barFilter)
                    .foregroundStyle(DS.Color.ink)
                    .frame(width: control.width, height: control.height)
                    .offset(x: control.minX, y: control.minY)
                    .opacity(isOpen ? 0 : 1)
                    .animation(DS.Tray.copyFade, value: isOpen)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .clipShape(shape)
            .overlay {
                // Inside the outline, as the button draws its own (`strokeBorder`).
                shape.strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline)
                    .opacity(isOpen ? 0 : 1)
                    .animation(DS.Tray.copyFade, value: isOpen)
                    .allowsHitTesting(false)
            }
    }
}

/// The morph's outline: the control's frame at 0, the card (bounds less `inset`, `r36`) at 1. Progress is
/// clamped, so even a curve that overshoots never takes the outline past the control or the card. Not
/// animatable itself: `TrayMorph` hands it the frame's progress.
private nonisolated struct TrayMorphShape: InsettableShape {
    /// The control's frame in the card view's own space.
    let control: CGRect
    let inset: CGFloat
    var progress: CGFloat
    /// From `strokeBorder`: draws the outline inside the edge.
    var strokeInset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let to = rect.insetBy(dx: inset, dy: inset)
        let t = min(max(progress, 0), 1)
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        let morph = CGRect(
            x: lerp(control.minX, to.minX),
            y: lerp(control.minY, to.minY),
            width: max(lerp(control.width, to.width), 0),
            height: max(lerp(control.height, to.height), 0)
        ).insetBy(dx: strokeInset, dy: strokeInset)
        let radius = max(lerp(min(control.width, control.height) / 2, DS.Radius.r36) - strokeInset, 0)
        return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: morph)
    }

    func inset(by amount: CGFloat) -> TrayMorphShape {
        var shape = self
        shape.strokeInset += amount
        return shape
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
        HStack(spacing: DS.Space.s8) {
            GlyphView(kind == .success ? .pm(.check) : .sf("exclamationmark.circle.fill"), size: DS.Icon.label, weight: .bold)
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
        .padding(.horizontal, DS.Space.s16)
        .background(DS.Color.ink, in: Capsule())
    }
}

// MARK: - Avatar menu

/// Avatar menu (C2): a native `Menu` anchored to the avatar button it pops from. Cleanup carries what's
/// left to clear as its subtitle; Settings follows. Fixed order, so Cleanup stays first.
struct AvatarMenu: View {
    var initials = "DM"
    var cleanupCount = 0
    let onCleanup: () -> Void
    let onSettings: () -> Void

    var body: some View {
        Menu {
            Button(action: onCleanup) {
                Label("Cleanup", pm: .cleanup)
                if cleanupCount > 0 {
                    Text("\(cleanupCount.formatted()) to clear")
                }
            }
            Button(action: onSettings) { Label("Settings", pm: .settings) }
        } label: {
            Avatar(initials: initials, fill: DS.Color.primary, textColor: DS.Color.onPrimary)
                .contentShape(Circle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Account menu")
    }
}

// MARK: - Native sheet

extension View {
    /// Native sheet look (B4 Sheet): rises from the bottom with the system grabber, medium and large
    /// detents, r36 corners, frosted background. Apply to the sheet's content.
    func dsSheetPresentation(_ detents: Set<PresentationDetent> = [.medium, .large]) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .foregroundStyle(DS.Color.ink)
            .presentationDetents(detents)
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(DS.Radius.r36)
            .presentationBackground(.ultraThinMaterial)
    }

    /// Stage the focus (C11) behind a sheet or menu: the screen steps back (0.96, 2 pt blur) at once.
    /// The system already dims and blocks taps behind a native sheet. Reduce Motion keeps the dim only.
    func stagedFocus(_ isActive: Bool) -> some View {
        modifier(StagedFocus(isActive: isActive))
    }
}

private struct StagedFocus: ViewModifier {
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(isActive && !reduceMotion ? DS.Focus.scale : 1)
            .blur(radius: isActive && !reduceMotion ? DS.Focus.blur : 0)
            .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.dim, value: isActive)
            // The scaled screen's edges show `bg`, never the window behind.
            .background { DS.Color.bg.ignoresSafeArea() }
    }
}

// MARK: - Previews

private struct ChromePreview: View {
    @State private var tab = AppTab.inbox
    @State private var showSheet = false

    var body: some View {
        VStack(spacing: DS.Space.stack) {
            AvatarMenu(cleanupCount: 1206, onCleanup: {}, onSettings: {})
            Toast(message: "Archived")
            PrimaryButton(title: "Show sheet", size: .medium) { showSheet = true }
            Spacer()
        }
        .dsPreviewSurface()
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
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
