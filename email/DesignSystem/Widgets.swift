import SwiftUI

// MARK: - WidgetCard

/// In-app widget container (C3.1): square 169×169 or wide (full width × 169), r30, padding 18.
/// In a pair, the first square uses `.primary` and the second `.card` so they never look like twins.
struct WidgetCard<Content: View>: View {
    enum Fill { case primary, card }
    enum Shape { case square, wide }

    static var height: CGFloat { 169 }

    var fill: Fill = .card
    var shape: Shape = .square
    var height: CGFloat = Self.height
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: height, alignment: .topLeading)
        .foregroundStyle(fill == .primary ? DS.Color.onPrimary : DS.Color.ink)
        .background(fill == .primary ? DS.Color.primary : DS.Color.card, in: .ds(DS.Radius.r30))
        .accessibilityElement(children: .combine)
    }
}

/// Widget label: 14 Bold, with `sparkles` 16 for AI widgets.
struct WidgetLabel: View {
    let title: LocalizedStringKey
    var isAI = false

    var body: some View {
        HStack(spacing: 6) {
            if isAI {
                Image(systemName: "sparkles")
                    .font(.system(size: DS.Icon.label, weight: .semibold))
            }
            Text(title)
                .textStyle(DS.TextStyle.label.weight(.bold))
                .lineLimit(1)
        }
    }
}

// MARK: - PageDots

/// 6 pt dots, gap 6; active = `ink`, inactive = `line`.
struct PageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(index == current ? DS.Color.ink : DS.Color.line)
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}

// MARK: - Previews

private struct WidgetsPreview: View {
    var body: some View {
        VStack(spacing: DS.Space.rowGap) {
            HStack(spacing: DS.Space.inner) {
                WidgetCard(fill: .primary) {
                    WidgetLabel(title: "Unread")
                    Spacer()
                    Text("24").textStyle(.displayXL)
                    Text("across 3 accounts").textStyle(.caption)
                }
                WidgetCard(fill: .card) {
                    WidgetLabel(title: "Bills due")
                    Spacer()
                    Text("$84").textStyle(.displayXL)
                    Text("Card Services · Dec 18").textStyle(.caption).foregroundStyle(DS.Color.muted)
                }
            }
            WidgetCard(fill: .card, shape: .wide) {
                WidgetLabel(title: "Needs you", isAI: true)
                Spacer()
                Text("4").textStyle(.displayXL)
            }
            PageDots(count: 2, current: 0)
                .padding(.top, DS.Space.rowGap)
        }
        .dsPreviewSurface()
    }
}

#Preview("Day") { WidgetsPreview().preferredColorScheme(.light) }
#Preview("Night") { WidgetsPreview().preferredColorScheme(.dark) }
