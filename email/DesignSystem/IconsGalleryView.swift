import SwiftUI

/// Components → Icons: every `PMIcon`, line and duotone, in day and night (B3).
struct IconsGalleryView: View {
    private let columns = [GridItem(.adaptive(minimum: DS.Size.actionCircle + DS.Space.s24), spacing: DS.Space.rowGap)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                ScreenHeader(title: "Icons", subline: "Line above, duotone below · \(PMIcon.allCases.count) icons")
                panel("Day", scheme: .light)
                panel("Night", scheme: .dark)
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.bottom, DS.Space.s32)
        }
        .background(DS.Color.bg)
    }

    private func panel(_ title: String, scheme: ColorScheme) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.inner) {
            Text(title)
                .textStyle(DS.TextStyle.label.weight(.extraBold))
                .foregroundStyle(DS.Color.muted)
            LazyVGrid(columns: columns, spacing: DS.Space.rowGap) {
                ForEach(PMIcon.allCases) { icon in
                    cell(icon)
                }
            }
        }
        .padding(DS.Space.s16)
        .background(DS.Color.bg, in: .ds(DS.Radius.r24))
        .environment(\.colorScheme, scheme)
    }

    private func cell(_ icon: PMIcon) -> some View {
        VStack(spacing: DS.Space.tight) {
            PMIconView(icon, size: DS.Icon.bar)
                .foregroundStyle(DS.Color.ink)
            PMIconView(icon, size: DS.Icon.bar, style: .duotone)
            Text(icon.rawValue)
                .textStyle(.micro)
                .foregroundStyle(DS.Color.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, DS.Space.s8)
        .frame(maxWidth: .infinity)
        .background(DS.Color.card, in: .ds(DS.Radius.r18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(icon.rawValue)
    }
}

#Preview {
    NavigationStack { IconsGalleryView() }
}
