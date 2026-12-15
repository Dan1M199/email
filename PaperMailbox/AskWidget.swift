import PaperMailShared
import SwiftUI
import WidgetKit

private struct AskEntry: TimelineEntry {
    let date = Date.now
}

private struct AskProvider: TimelineProvider {
    func placeholder(in context: Context) -> AskEntry { AskEntry() }

    func getSnapshot(in context: Context, completion: @escaping (AskEntry) -> Void) {
        completion(AskEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AskEntry>) -> Void) {
        completion(Timeline(entries: [AskEntry()], policy: .never))
    }
}

struct AskWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PaperAsk", provider: AskProvider()) { _ in
            AskShortcut()
                .containerBackground(DS.Color.primary, for: .widget)
                .widgetURL(WidgetDestination.ask.url)
        }
        .configurationDisplayName("Ask your inbox")
        .description("Open Paper Mail to ask a question or search your email.")
        .supportedFamilies([.systemMedium])
    }
}

// TODO(spec): No Home Screen Ask mockup. Mirror the in-app field and hero tokens.
struct AskShortcut: View {
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.inner) {
            HStack(spacing: DS.Space.rowGap) {
                PMIconView(.sparkle, size: DS.Icon.bar)
                Text("Ask your inbox").textStyle(.titleS)
            }
            .foregroundStyle(DS.Color.onPrimary)
            HStack(spacing: DS.Space.rowGap) {
                PMIconView(.ask, size: DS.Icon.rowIcon)
                Text("Ask or search…").textStyle(.bodyL)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: DS.Icon.small, weight: .bold))
                    .foregroundStyle(DS.Color.softInk)
                    .frame(width: DS.Size.buttonXS, height: DS.Size.buttonXS)
                    .background(DS.Color.soft, in: Circle())
            }
            .foregroundStyle(DS.Color.muted)
            .padding(.leading, DS.Space.s16)
            .padding(.trailing, DS.Space.s8)
            .frame(height: DS.Size.fieldAsk)
            .background(DS.Color.card, in: Capsule())
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ask or search your inbox")
        .accessibilityHint("Opens Paper Mail with the keyboard ready.")
    }
}
