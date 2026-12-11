import SwiftUI

// MARK: - Filter tray (C2.1)

/// Edits the live filter so the main button's count updates as chips are tapped.
/// Every dismissal path (button, scrim, drag) keeps the filters.
///
/// Each group shows three choices up front (`FilterState.upFront`); a round + beside its label unfolds
/// a second row with the finer choices. One group is open at a time, so the tray stays one screen tall.
struct FilterTraySheet: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts

    /// The group showing its finer choices, if any (one at a time).
    @State private var expanded: String?

    var body: some View {
        // Falls back to scrolling at large Dynamic Type or on small phones instead of clipping.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
                .scrollIndicators(.hidden)
        }
        // Every open starts on the up-front choices. Watched in a child so opening the tray doesn't
        // re-run this body (and re-measure the sheet) on the morph's first frame.
        .background {
            TrayOpenWatcher {
                guard expanded != nil else { return }
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { expanded = nil }
            }
        }
    }

    private var content: some View {
        @Bindable var store = store
        let count = store.visibleCount

        return VStack(alignment: .leading, spacing: DS.Space.stack) {
            SheetHeader(title: "Filter and sort") {
                Button(action: reset) {
                    Text("Reset")
                        .textStyle(DS.TextStyle.label.weight(.extraBold))
                        .foregroundStyle(DS.Color.link)
                        .padding(.horizontal, DS.Space.rowPadH)
                        .frame(minHeight: DS.Size.buttonS)
                        .background(DS.Color.card, in: Capsule())
                }
                .buttonStyle(PressableStyle())
                .disabled(!store.filter.isActive)
            }

            group("Sort by", FilterState.Sort.allCases, title: \.title) { store.filter.sort == $0 } toggle: { store.filter.sort = $0 }
            group("Show only", FilterState.Show.allCases, title: \.title) { store.filter.show.contains($0) } toggle: { store.filter.show.formSymmetricDifference([$0]) }
            group("Accounts", store.connectedAccounts, title: \.name) { store.filter.accounts.contains($0.id) } toggle: { store.filter.accounts.formSymmetricDifference([$0.id]) }
            group("Category", FilterCategory.allCases, title: \.title) { store.filter.categories.contains($0) } toggle: { store.filter.categories.formSymmetricDifference([$0]) }
            group("Date", FilterState.DateRange.allCases, title: \.title) { store.filter.date == $0 } toggle: { store.filter.date = $0 }

            PrimaryButton(
                title: count == 0 ? "No emails match" : (count == 1 ? "Show 1 email" : "Show \(count) emails"),
                isEnabled: count > 0
            ) {
                router.filterConfirmed += 1
                router.showFilter = false
            }
            .contentTransition(.numericText())
            .animation(DS.Motion.quick, value: count)
        }
        .padding(EdgeInsets(top: DS.Space.inner, leading: DS.Space.screenH, bottom: DS.Space.screenH, trailing: DS.Space.screenH))
    }

    private func group<Option: Hashable>(
        _ label: String,
        _ options: [Option],
        title: KeyPath<Option, String>,
        isOn: @escaping (Option) -> Bool,
        toggle: @escaping (Option) -> Void
    ) -> some View {
        FilterGroupRow(
            label: label,
            options: options,
            title: { $0[keyPath: title] },
            isOn: isOn,
            toggle: toggle,
            isExpanded: expanded == label
        ) {
            withAnimation(DS.Motion.standard) { expanded = expanded == label ? nil : label }
        }
    }

    private func reset() {
        let previous = store.filter
        store.filter.reset()
        toasts.show("Filters cleared") { store.filter = previous }
    }
}

/// One tray group (C2.1): label and its + toggle, then a row of the first three choices. Open, a second
/// row with the remaining choices unfolds under it. Rows bleed to the sheet's edges.
private struct FilterGroupRow<Option: Hashable>: View {
    let label: String
    let options: [Option]
    let title: (Option) -> String
    let isOn: (Option) -> Bool
    let toggle: (Option) -> Void
    let isExpanded: Bool
    let onExpand: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let upFront = Array(options.prefix(FilterState.upFront))
        let more = Array(options.dropFirst(FilterState.upFront))

        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            HStack(spacing: DS.Space.s8) {
                GroupLabel(title: LocalizedStringKey(label))
                Spacer(minLength: 0)
                if !more.isEmpty {
                    GroupExpandToggle(
                        isOpen: isExpanded,
                        hiddenOn: more.filter(isOn).count,
                        label: label,
                        action: onExpand
                    )
                }
            }
            chipRow(upFront)
            if isExpanded {
                chipRow(more)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: -DS.Space.s8)),
                                removal: .opacity
                            )
                    )
            }
        }
    }

    /// One horizontally scrolling chip row bleeding to the sheet edges (content inset 16).
    private func chipRow(_ items: [Option]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: DS.Space.chipGap) {
                ForEach(items, id: \.self) { option in
                    Chip(title: LocalizedStringKey(title(option)), isOn: isOn(option)) { toggle(option) }
                }
            }
            .padding(.horizontal, DS.Space.screenH)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .padding(.horizontal, -DS.Space.screenH)
    }
}

/// The round + at the end of a group's label line. Open, it turns 45° into ×
/// and fills `ink`. Closed with a finer choice turned on, it fills `primary` (the filter badge's green),
/// so a choice tucked away is never invisible. Draws 32, takes a 44 touch.
private struct GroupExpandToggle: View {
    let isOpen: Bool
    let hiddenOn: Int
    let label: String
    let action: () -> Void

    var body: some View {
        let flagged = hiddenOn > 0 && !isOpen
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: DS.Icon.label, weight: .bold))
                .foregroundStyle(isOpen ? DS.Color.bg : (flagged ? DS.Color.onPrimary : DS.Color.ink))
                .rotationEffect(.degrees(isOpen ? 45 : 0))
                .frame(width: DS.Size.groupToggle, height: DS.Size.groupToggle)
                .background(isOpen ? DS.Color.ink : (flagged ? DS.Color.primary : DS.Color.card), in: Circle())
                .overlay {
                    Circle().strokeBorder(isOpen || flagged ? .clear : DS.Color.line, lineWidth: DS.Border.hairline)
                }
                // 44 touch around the 32 circle, without growing the label line.
                .padding(DS.Size.groupToggleHitInset)
                .contentShape(Circle())
                .padding(-DS.Size.groupToggleHitInset)
        }
        .buttonStyle(PressableStyle())
        .animation(DS.Motion.quick, value: isOpen)
        .animation(DS.Motion.quick, value: flagged)
        .sensoryFeedback(.selection, trigger: isOpen)
        .accessibilityLabel(isOpen ? "Fewer \(label) options" : "More \(label) options")
        .accessibilityValue(hiddenOn > 0 ? "\(hiddenOn) on" : "")
    }
}

/// Calls `onOpen` each time the filter tray opens. Its own view, so only it re-runs on open.
private struct TrayOpenWatcher: View {
    @Environment(Router.self) private var router
    let onOpen: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: router.showFilter) { _, shown in
                if shown { onOpen() }
            }
            .accessibilityHidden(true)
    }
}
