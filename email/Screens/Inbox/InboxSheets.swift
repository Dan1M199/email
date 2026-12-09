import SwiftUI

// MARK: - Filter tray (C2.1)

/// Edits the live filter so the main button's count updates as chips are tapped.
/// Every dismissal path (button, scrim, drag) keeps the filters.
struct FilterTraySheet: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts

    var body: some View {
        // Falls back to scrolling at large Dynamic Type or on small phones instead of clipping.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
                .scrollIndicators(.hidden)
        }
    }

    private var content: some View {
        @Bindable var store = store
        let count = store.visibleMails.count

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
                router.showFilter = false
            }
            .contentTransition(.numericText())
            .animation(DS.Motion.quick, value: count)
        }
        .padding(EdgeInsets(top: DS.Space.inner, leading: DS.Space.screenH, bottom: DS.Space.screenH, trailing: DS.Space.screenH))
    }

    private func group<Option: Hashable>(
        _ label: LocalizedStringKey,
        _ options: [Option],
        title: KeyPath<Option, String>,
        isOn: @escaping (Option) -> Bool,
        toggle: @escaping (Option) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            GroupLabel(title: label)
            ScrollView(.horizontal) {
                HStack(spacing: DS.Space.chipGap) {
                    ForEach(options, id: \.self) { option in
                        Chip(title: LocalizedStringKey(option[keyPath: title]), isOn: isOn(option)) { toggle(option) }
                    }
                }
                .padding(.horizontal, DS.Space.screenH)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -DS.Space.screenH)
        }
    }

    private func reset() {
        let previous = store.filter
        store.filter.reset()
        toasts.show("Filters cleared") { store.filter = previous }
    }
}
