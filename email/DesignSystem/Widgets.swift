import SwiftUI

// MARK: - WidgetCard

/// A widget's fill. Outside `WidgetCard` so it doesn't tie a widget's content type to its color.
/// `oat` is Paper stack's own fill (B1 accent): warm paper for a widget about paper.
enum WidgetFill { case primary, card, oat }

/// In-app widget container (C3.1): square 169×169 or wide (full width × 169), r30, padding 16.
/// In a pair, the first square uses `.primary` and the second `.card` so they never look like twins.
struct WidgetCard<Content: View>: View {
    typealias Fill = WidgetFill
    enum Shape { case square, wide }

    static var height: CGFloat { 169 }

    var fill: Fill = .card
    var shape: Shape = .square
    var height: CGFloat = Self.height
    var hasActions = false
    @ViewBuilder var content: () -> Content
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(DS.Space.cardPadAnswer)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // Exactly one shelf row (B4: squares 169×169, wide 350×169). Only accessibility sizes let it grow,
        // so a tall neighbour or a long line can never stretch a widget off the grid.
        .frame(minHeight: height, maxHeight: type.isAccessibilitySize ? nil : height, alignment: .topLeading)
        .foregroundStyle(textColor)
        .background(fillColor, in: .ds(DS.Radius.r30))
        .clipShape(.ds(DS.Radius.r30))
        .accessibilityElement(children: hasActions ? .contain : .combine)
    }
}

private extension WidgetCard {
    var fillColor: Color {
        switch fill {
        case .primary: DS.Color.primary
        case .card: DS.Color.card
        case .oat: DS.Color.oatChai
        }
    }

    var textColor: Color {
        switch fill {
        case .primary: DS.Color.onPrimary
        case .card: DS.Color.ink
        case .oat: DS.Color.onOatChai
        }
    }
}

/// Keep the pair on one page while giving each widget a full line at accessibility sizes.
struct WidgetPair<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var type
    @ViewBuilder var content: () -> Content

    var body: some View {
        if type.isAccessibilitySize {
            VStack(spacing: DS.Space.s16) { content() }
        } else {
            HStack(alignment: .top, spacing: DS.Space.inner) { content() }
        }
    }
}

/// Widget label: 14 Bold, with `sparkles` 16 for AI widgets.
struct WidgetLabel: View {
    let title: LocalizedStringKey
    var isAI = false

    var body: some View {
        HStack(spacing: DS.Space.tight) {
            if isAI {
                PMIconView(.sparkle, size: DS.Icon.label)
            }
            Text(title)
                .textStyle(DS.TextStyle.label.weight(.bold))
                .lineLimit(1)
        }
    }
}

// MARK: - PageDots

/// 6 pt dots, gap 8; active = `ink`, inactive = `line`.
struct PageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: DS.Space.s8) {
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
