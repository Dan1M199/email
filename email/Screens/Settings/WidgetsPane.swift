import SwiftUI

/// Settings → Widgets (C3.6), edited the way the Home Screen is: the shelf as it sits on the Inbox,
/// swipeable page by page and rocking gently like edit mode. Tap a widget to change it, "−" takes a page
/// off, "Add widget" opens the gallery, where the size you pick decides the page's shape.
struct WidgetsPane: View {
    @AppStorage(Prefs.showShelf) private var showShelf = true
    @AppStorage(Prefs.shelfLayout) private var layout = ShelfLayout.standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var gallery: GalleryTarget?
    @State private var page: Int? = 0
    /// Each page's natural height; the shelf follows the page on screen, as on the Inbox.
    @State private var heights: [Int: CGFloat] = [:]

    var body: some View {
        VStack(spacing: DS.Space.s16) {
            if showShelf {
                shelf
                    .transition(.opacity)
            } else {
                emptyShelf
                    .transition(.opacity)
            }
            if !showShelf || layout.canAddPage {
                addButton
                    .transition(.opacity)
            }
            Text(!showShelf ? "Widgets sit above your mail on the Inbox."
                 : layout.canAddPage ? "Tap a widget to change it."
                 : "Tap a widget to change it. The shelf holds \(ShelfLayout.maxPages) pages.")
                .textStyle(.caption)
                .foregroundStyle(DS.Color.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .animation(DS.Motion.standard, value: layout)
        .animation(DS.Motion.standard, value: showShelf)
        .onChange(of: layout) {
            if (page ?? 0) >= layout.pages.count { page = layout.pages.count - 1 }
        }
        .sheet(item: $gallery) { target in
            WidgetGallery(target: target, layout: showShelf ? layout : ShelfLayout(pages: [])) { widget, shape in
                pick(widget, as: shape, for: target)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(DS.Radius.r36)
            .presentationBackground(DS.Color.bg)
        }
    }

    // MARK: Shelf

    private var shelf: some View {
        VStack(spacing: DS.Space.s16) {
            ScrollView(.horizontal) {
                // Wider than the Inbox's page gap so the next page's "−" badge stays off screen.
                HStack(alignment: .top, spacing: DS.Space.s32) {
                    ForEach(Array(layout.pages.enumerated()), id: \.offset) { index, page in
                        editablePage(index: index, page: page)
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
            // The "−" badges sit over the pages' corners, outside the scroll view's bounds.
            .scrollClipDisabled()
            .contentMargins(.horizontal, DS.Space.screenH, for: .scrollContent)
            .padding(.horizontal, -DS.Space.screenH)
            .frame(height: heights[min(page ?? 0, max(layout.pages.count - 1, 0))] ?? WidgetCard<EmptyView>.height,
                   alignment: .top)
            .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.standard, value: page)

            if layout.pages.count > 1 {
                PageDots(count: layout.pages.count, current: min(page ?? 0, layout.pages.count - 1))
            }
        }
    }

    /// One page, rocking as a unit with its "−" badge, like a Home Screen widget in edit mode.
    private func editablePage(index: Int, page: ShelfPage) -> some View {
        Group {
            switch page {
            case let .wide(widget):
                slot(widget, page: index, slot: 0, shape: .wide, fill: .card)
            case let .squares(first, second):
                WidgetPair {
                    slot(first, page: index, slot: 0, shape: .square, fill: .primary)
                    slot(second, page: index, slot: 1, shape: .square, fill: .card)
                }
            }
        }
        .overlay(alignment: .topLeading) { removeBadge(index: index, page: page) }
        .modifier(Jiggle(isOn: !reduceMotion, startsLeft: index.isMultiple(of: 2)))
    }

    private func slot(_ widget: ShelfWidget, page: Int, slot: Int, shape: ShelfSlotShape, fill: WidgetFill) -> some View {
        Button {
            gallery = .replace(page: page, slot: slot, shape: shape)
        } label: {
            ShelfWidgetView(widget: widget, slot: shape, fill: fill)
                .allowsHitTesting(false)
                .contentShape(.ds(DS.Radius.r30))
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(widget.title), page \(page + 1)")
        .accessibilityHint("Choose a different widget")
    }

    /// The Home Screen's "−": `ink` circle, `bg` minus, centred just inside the page's corner curve.
    private func removeBadge(index: Int, page: ShelfPage) -> some View {
        Button {
            remove(index)
        } label: {
            Image(systemName: "minus")
                .font(.system(size: DS.Icon.label, weight: .bold))
                .foregroundStyle(DS.Color.bg)
                .frame(width: DS.Size.chevronCircle, height: DS.Size.chevronCircle)
                .background(DS.Color.ink, in: Circle())
                .frame(width: DS.Size.minHit, height: DS.Size.minHit)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .offset(x: -DS.Space.s16, y: -DS.Space.s16)
        .accessibilityLabel(page.isWide ? "Remove \(page.widgets[0].title)" : "Remove page \(index + 1)")
    }

    private var emptyShelf: some View {
        Button {
            gallery = .add
        } label: {
            Text("No widgets on your Inbox")
                .textStyle(DS.TextStyle.label.weight(.extraBold))
                .foregroundStyle(DS.Color.muted)
                .frame(maxWidth: .infinity)
                .frame(height: WidgetCard<EmptyView>.height)
                .overlay {
                    // Dashed: where widgets go, nothing there yet.
                    RoundedRectangle.ds(DS.Radius.r30)
                        .strokeBorder(DS.Color.line, style: StrokeStyle(lineWidth: DS.Border.hairline, dash: [DS.Space.s8, DS.Space.s4]))
                }
                .contentShape(.ds(DS.Radius.r30))
        }
        .buttonStyle(PressableStyle(scale: 0.98))
    }

    private var addButton: some View {
        Button {
            gallery = .add
        } label: {
            HStack(spacing: DS.Space.s8) {
                Image(systemName: "plus")
                    .font(.system(size: DS.Icon.label, weight: .bold))
                Text("Add widget")
                    .textStyle(DS.TextStyle.label.weight(.extraBold))
            }
            .foregroundStyle(DS.Color.softInk)
            .padding(.horizontal, DS.Space.s24)
            .frame(minHeight: DS.Size.buttonS)
            .background(DS.Color.soft, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }

    // MARK: Changes

    private func remove(_ index: Int) {
        withAnimation(DS.Motion.standard) {
            if layout.pages.count > 1 {
                layout.removePage(at: index)
                page = max(0, index - 1)
            } else {
                // The last page off = no shelf, as removing the last widget leaves an empty Home Screen.
                showShelf = false
            }
        }
    }

    private func pick(_ widget: ShelfWidget, as shape: ShelfSlotShape, for target: GalleryTarget) {
        withAnimation(DS.Motion.standard) {
            switch target {
            case .add:
                if showShelf {
                    layout.add(widget, as: shape)
                } else {
                    var fresh = ShelfLayout(pages: [])
                    fresh.add(widget, as: shape)
                    layout = fresh
                    showShelf = true
                }
            case let .replace(page, slot, _):
                layout.put(widget, as: shape, page: page, slot: slot)
            }
        }
        if case .add = target {
            // Show the new page once it's laid out.
            Task { @MainActor in
                withAnimation(DS.Motion.standard) { page = layout.pages.count - 1 }
            }
        }
    }
}

/// What the gallery is choosing for: a new page, or one slot on the shelf.
enum GalleryTarget: Identifiable, Hashable {
    case add
    case replace(page: Int, slot: Int, shape: ShelfSlotShape)

    var id: String {
        switch self {
        case .add: "add"
        case let .replace(page, slot, _): "\(page)-\(slot)"
        }
    }
}

/// Home Screen edit mode: the page rocks a little either way, neighbours out of step.
private struct Jiggle: ViewModifier {
    let isOn: Bool
    let startsLeft: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.phaseAnimator([false, true]) { view, phase in
                view.rotationEffect(.degrees(phase == startsLeft ? DS.Widget.jiggleAngle : -DS.Widget.jiggleAngle))
            } animation: { _ in
                DS.Widget.jiggle
            }
        } else {
            content
        }
    }
}

// MARK: - Gallery

/// The widget gallery, Home Screen style: every widget drawn with your real mail, wide ones across the
/// sheet and squares two to a row, name and one line centred under each. Widgets that come in both
/// sizes show in both; the size you pick decides the page's shape.
private struct WidgetGallery: View {
    let target: GalleryTarget
    let layout: ShelfLayout
    let onPick: (ShelfWidget, ShelfSlotShape) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage(Prefs.seenWidgets) private var seenWidgets = ""
    /// What was new when the sheet opened: the dots stay for this visit, then they're gone.
    @State private var newOnOpen: Set<ShelfWidget>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.section) {
                Text(target == .add ? "Add a widget" : "Change widget")
                    .textStyle(.heading)
                    .padding(.top, DS.Space.s8)
                family(.signature)
                family(.everyday)
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.sheet.top)
            .padding(.bottom, DS.Space.cardPadHero)
        }
        .scrollIndicators(.hidden)
        .onAppear {
            newOnOpen = Set(ShelfWidget.allCases.filter { SeenWidgets.isNew($0, raw: seenWidgets, layout: layout) })
        }
        .onDisappear { seenWidgets = SeenWidgets.allSeen }
    }

    @ViewBuilder
    private func family(_ family: ShelfWidget.Family) -> some View {
        let members = ShelfWidget.allCases.filter { $0.family == family }
        let wides = members.filter { $0.fitsWide || $0.isComing }
        let squares = members.filter(\.fitsSquare)
        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            GroupLabel(title: LocalizedStringKey(family.rawValue))
                .padding(.leading, DS.Space.s16)
            VStack(spacing: DS.Space.section) {
                ForEach(wides) { tile($0, shape: .wide, fill: .card) }
                ForEach(Array(stride(from: 0, to: squares.count, by: 2)), id: \.self) { index in
                    WidgetPair {
                        tile(squares[index], shape: .square, fill: squareFill(0))
                        if index + 1 < squares.count {
                            tile(squares[index + 1], shape: .square, fill: squareFill(1))
                        } else if !type.isAccessibilitySize {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
    }

    /// Squares preview in the fill they'd get: the slot's when changing one, else by column.
    private func squareFill(_ column: Int) -> WidgetFill {
        if case let .replace(_, slot, .square) = target { return slot == 0 ? .primary : .card }
        return column == 0 ? .primary : .card
    }

    private func tile(_ widget: ShelfWidget, shape: ShelfSlotShape, fill: WidgetFill) -> some View {
        let isCurrent: Bool = {
            guard case let .replace(page, slot, slotShape) = target else { return false }
            return slotShape == shape && layout.pages[safe: page]?.widgets[safe: slot] == widget
        }()
        let sitsOn = layout.pages.firstIndex { $0.widgets.contains(widget) }
        // Adding never moves a widget off another page; changing a slot can (the two trade places).
        let isBlocked = widget.isComing || isCurrent || (target == .add && sitsOn != nil)
        let note: String = {
            if widget.isComing { return "Arrives with AI sorting" }
            if isCurrent { return "On the shelf here" }
            if let sitsOn {
                if case let .replace(page, _, _) = target, page == sitsOn { return "On this page" }
                return "On page \(sitsOn + 1)"
            }
            return widget.blurb
        }()

        return Button {
            onPick(widget, shape)
            dismiss()
        } label: {
            VStack(spacing: DS.Space.s12) {
                ShelfWidgetView(widget: widget, slot: shape, fill: fill)
                    .allowsHitTesting(false)
                    .overlay {
                        if isCurrent {
                            // `ink`, not `primary`: the preview itself is often green.
                            RoundedRectangle.ds(DS.Radius.r30)
                                .strokeBorder(DS.Color.ink, lineWidth: DS.Border.emphasis)
                        }
                    }
                VStack(spacing: DS.Space.tight) {
                    HStack(spacing: DS.Space.s8) {
                        if newOnOpen?.contains(widget) == true {
                            NewDot()
                        }
                        Text(widget.title)
                            .textStyle(DS.TextStyle.label.weight(.extraBold))
                            .foregroundStyle(DS.Color.ink)
                    }
                    Text(note)
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, DS.Space.s8)
            }
            .opacity(widget.isComing || (target == .add && sitsOn != nil) ? DS.Widget.comingOpacity : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .disabled(isBlocked)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(newOnOpen?.contains(widget) == true ? "New. " : "")\(widget.title), \(shape == .wide ? "wide" : "square"). \(note)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
