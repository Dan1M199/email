import SwiftUI

/// A rolling view of messages still in the selected inbox. No network request
/// or extra classification pass. Each message contributes to exactly one group.
struct InboxReport {
    enum Kind: Hashable {
        case categories, senders, files

        var title: String {
            switch self {
            case .categories: ShelfWidget.inboxMix.title
            case .senders: ShelfWidget.topSenders.title
            case .files: ShelfWidget.recentFiles.title
            }
        }
    }

    struct Bucket: Identifiable {
        let id: String
        let name: String
        let latest: Mail
        let mails: [Mail]
        var count: Int { mails.count }
    }

    let buckets: [Bucket]
    let total: Int

    init(kind: Kind, store: MailStore, now: Date = .now, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        let accounts = store.filter.accounts
        let selected = store.mailbox.scope.accountID
        var groups: [String: [Mail]] = [:]
        var count = 0
        for mail in store.mails {
            guard mail.snoozedUntil == nil, mail.receivedAt >= start, mail.receivedAt <= now,
                  accounts.isEmpty ? (selected == nil || selected == mail.accountID) : accounts.contains(mail.accountID)
            else { continue }
            let key: String
            switch kind {
            case .categories: key = Self.category(mail)
            case .senders: key = mail.fromEmail.isEmpty ? mail.fromName : mail.fromEmail.lowercased()
            case .files:
                guard mail.hasAttachments else { continue }
                key = "Attachments"
            }
            groups[key, default: []].append(mail)
            count += 1
        }
        total = count
        buckets = groups.compactMap { key, mails -> Bucket? in
            guard let latest = mails.max(by: { $0.receivedAt < $1.receivedAt }) else { return nil }
            return Bucket(id: key, name: kind == .senders ? latest.fromName : key, latest: latest, mails: mails)
        }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            if kind == .senders, $0.latest.receivedAt != $1.latest.receivedAt {
                return $0.latest.receivedAt > $1.latest.receivedAt
            }
            return $0.id < $1.id
        }
    }

    private static func category(_ mail: Mail) -> String {
        switch mail.category {
        case .needsReply: mail.needsAction == .reply ? "Needs reply" : "Replied"
        case .people: "People"
        case .bills: "Bills"
        case .receipts: "Receipts"
        case .newsletters: "Newsletters"
        case .promos: "Promos"
        case .other:
            if !mail.tag.isEmpty { "Other" }
            else if mail.hasListUnsubscribe { "Mailing lists" }
            else if mail.hasAttachments { "With files" }
            else { "Unsorted" }
        }
    }
}

struct InboxReportWidget: View {
    let kind: InboxReport.Kind
    let height: CGFloat
    var fill: WidgetFill = .card
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.calendar) private var calendar

    var body: some View {
        let report = InboxReport(kind: kind, store: store, calendar: calendar)
        Button {
            router.push(.inboxReport(kind))
        } label: {
            WidgetCard(fill: fill, shape: kind == .files ? .square : .wide, height: height) {
                HStack(spacing: DS.Space.rowGap) {
                    Text(kind.title).textStyle(.cardTitle)
                    Spacer(minLength: 0)
                    if kind != .files {
                        Text("Last 30 days").textStyle(.caption).foregroundStyle(DS.Color.muted)
                    }
                    Image(systemName: kind == .files ? "paperclip" : "chevron.right")
                        .font(.system(size: DS.Icon.label, weight: .semibold))
                }
                Spacer(minLength: DS.Space.rowGap)
                if let first = report.buckets.first {
                    switch kind {
                    case .categories:
                        mix(report)
                        Spacer(minLength: 0)
                    case .senders:
                        senders(report, peak: first.count)
                        Spacer(minLength: 0)
                    case .files:
                        Text(first.latest.subject).textStyle(.bodyStrong).lineLimit(2)
                        Text(first.latest.fromName).textStyle(.caption).lineLimit(1)
                        Spacer(minLength: DS.Space.rowGap)
                        Text("Last 30 days").textStyle(.caption)
                    }
                } else {
                    Text(kind == .files ? "No recent attachments" : "No recent mail")
                        .textStyle(.bodyStrong)
                    Spacer(minLength: 0)
                }
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityHint("Opens matching emails from the last 30 days")
    }

    private func mix(_ report: InboxReport) -> some View {
        var entries = report.buckets.prefix(3).map { ($0.name, $0.count) }
        let rest = report.buckets.dropFirst(3)
        if let fourth = rest.first {
            entries.append((rest.count == 1 ? fourth.name : "Remaining",
                            rest.reduce(0) { $0 + $1.count }))
        }
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: DS.Space.inner))
                                             : AnyLayout(HStackLayout(spacing: DS.Space.stack))
        return layout {
            ZStack {
                Canvas { context, size in
                    let rect = CGRect(origin: .zero, size: size).insetBy(dx: DS.Widget.mixStroke / 2, dy: DS.Widget.mixStroke / 2)
                    var start = -90.0
                    for (index, entry) in entries.enumerated() {
                        let angle = 360 * Double(entry.1) / Double(report.total)
                        let gap = entries.count == 1 ? 0 : min(3, angle / 4)
                        var arc = Path()
                        arc.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2,
                                   startAngle: .degrees(start), endAngle: .degrees(start + angle - gap), clockwise: false)
                        context.stroke(arc, with: .color(DS.Widget.mixColors[index]), lineWidth: DS.Widget.mixStroke)
                        start += angle
                    }
                }
                .accessibilityHidden(true)
                Text(report.total.formatted()).textStyle(.titleS)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .padding(.horizontal, DS.Space.s16)
                    .accessibilityLabel("\(report.total) emails")
            }
            .frame(width: DS.Widget.mixDiameter, height: DS.Widget.mixDiameter)
            VStack(spacing: DS.Space.tight) {
                ForEach(entries.indices, id: \.self) { index in
                    HStack(spacing: DS.Space.rowGap) {
                        Circle().fill(DS.Widget.mixColors[index])
                            .frame(width: DS.Space.s8, height: DS.Space.s8)
                        Text(entries[index].0).textStyle(.label).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(entries[index].1.formatted()).textStyle(.bodyStrong).monospacedDigit()
                    }
                }
            }
        }
    }

    private func senders(_ report: InboxReport, peak: Int) -> some View {
        VStack(spacing: DS.Space.rowGap) {
            ForEach(report.buckets.prefix(3)) { group in
                HStack(spacing: DS.Space.inner) {
                    Avatar(initials: group.latest.initials, email: group.latest.fromEmail, diameter: DS.Widget.miniAvatar)
                    VStack(spacing: DS.Space.tight) {
                        HStack {
                            Text(group.name).textStyle(.label).lineLimit(1)
                            Spacer(minLength: DS.Space.rowGap)
                            Text(group.count.formatted()).textStyle(.label).monospacedDigit()
                        }
                        GeometryReader { proxy in
                            Capsule().fill(DS.Color.sunken)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(DS.Color.primary)
                                        .frame(width: proxy.size.width * CGFloat(group.count) / CGFloat(peak))
                                }
                        }
                        .frame(height: DS.Widget.senderBar)
                    }
                }
            }
        }
    }
}

/// Expand a category or sender without changing the user's existing Inbox filters.
struct InboxReportView: View {
    let kind: InboxReport.Kind
    @Environment(MailStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: String?

    var body: some View {
        let report = InboxReport(kind: kind, store: store)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DS.Space.rowGap) {
                ScreenHeader(title: LocalizedStringKey(kind.title), subline: "\(store.viewTitle) · Last 30 days")
                    .padding(.bottom, DS.Space.rowGap)
                if report.total == 0 {
                    Text("No matching mail in the last 30 days.").textStyle(.body)
                }
                ForEach(report.buckets) { group in
                    if kind != .files {
                        Button {
                            withAnimation(DS.Motion.resolve(DS.Motion.quick, reduceMotion: reduceMotion)) {
                                expanded = expanded == group.id ? nil : group.id
                            }
                        } label: {
                            HStack(spacing: DS.Space.inner) {
                                VStack(alignment: .leading, spacing: DS.Space.tight) {
                                    Text(group.name).textStyle(.bodyStrong)
                                    if kind == .senders && group.id != group.name {
                                        Text(group.id).textStyle(.caption).foregroundStyle(DS.Color.muted)
                                    }
                                }
                                Spacer(minLength: 0)
                                Text(group.count.formatted()).textStyle(.cardTitle)
                                Image(systemName: expanded == group.id ? "chevron.up" : "chevron.down")
                                    .font(.system(size: DS.Icon.label, weight: .semibold))
                            }
                            .padding(DS.Space.stack)
                            .frame(minHeight: DS.Size.minHit)
                            .background(DS.Color.card, in: .ds(DS.Radius.r22))
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityValue(expanded == group.id ? "Expanded" : "Collapsed")
                    }
                    if kind == .files || expanded == group.id {
                        let mails = group.mails.sorted { $0.receivedAt > $1.receivedAt }
                        let ids = mails.map(\.id)
                        ForEach(mails) { mail in
                            MailListRow(mail: mail, context: ids)
                                .transition(.opacity)
                        }
                    }
                }
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.vertical, DS.Space.stack)
        }
        .foregroundStyle(DS.Color.ink)
        .background(DS.Color.bg.ignoresSafeArea())
    }
}
