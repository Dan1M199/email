import PaperMailShared
import SwiftUI
import WidgetKit

private struct Entry: TimelineEntry {
    let date = Date.now
    let unread: Int?
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(unread: 12) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : Entry(unread: MailboxSnapshot.unread))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(unread: MailboxSnapshot.unread)], policy: .never))
    }
}

@main
struct PaperWidgets: WidgetBundle {
    init() { DS.Font.registerFonts() }

    var body: some Widget {
        PaperMailbox()
        AskWidget()
    }
}

struct PaperMailbox: Widget {

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: MailboxSnapshot.kind, provider: Provider()) { entry in
            MailboxFace(unread: entry.unread)
                .privacySensitive()
                .containerBackground(DS.Color.oatChai, for: .widget)
                .widgetURL(WidgetDestination.unread.url)
        }
        .configurationDisplayName("Mailbox")
        .description("See unread mail across all your inboxes.")
        .supportedFamilies([.systemMedium])
    }
}
