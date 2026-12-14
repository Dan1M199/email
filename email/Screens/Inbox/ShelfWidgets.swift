import SwiftUI

// MARK: - Dispatcher

/// Draws one shelf widget in its slot. Squares take their fill from their place in the pair (first
/// `primary`, second `card`, C3.1); wide widgets choose their own, and Paper stack is always oat chai.
struct ShelfWidgetView: View {
    let widget: ShelfWidget
    let slot: ShelfSlotShape
    var fill: WidgetFill = .card
    var height: CGFloat = WidgetCard<EmptyView>.height

    var body: some View {
        switch widget {
        case .inboxMix: InboxReportWidget(kind: .categories, height: height)
        case .topSenders: InboxReportWidget(kind: .senders, height: height)
        case .recentFiles: InboxReportWidget(kind: .files, height: height, fill: fill)
        case .needsYou: NeedsYouWidget()
        case .unread: UnreadByAccountWidget(isWide: slot == .wide, height: height, fill: slot == .wide ? .primary : fill)
        case .billsDue: BillsDueWidget(height: height, fill: fill)
        case .newSince: NewSinceWidget(fill: fill, height: height)
        case .paperStack: PaperStackWidget(fill: .oat, height: height)
        case .tide: TideWidget(height: height)
        case .letter: LetterWidget(isWide: slot == .wide, fill: slot == .wide ? .card : fill, height: height)
        case .clock: ArrivalClockWidget(fill: fill, height: height)
        case .snoozed: SnoozedWidget(fill: fill, height: height)
        case .quieted: QuietedWidget(fill: fill, height: height)
        case .upNext, .waitingOn: ComingWidget(widget: widget, height: height)
        }
    }
}

// MARK: - New since you looked

/// How much arrived since the app last went to the background, with the newest senders.
struct NewSinceWidget: View {
    @Environment(MailStore.self) private var store
    @AppStorage(Prefs.lastLooked) private var lastLooked: Double = 0
    var fill: WidgetFill = .primary
    var height: CGFloat = WidgetCard<EmptyView>.height

    /// Never looked yet: count from the start of today.
    private var since: Date {
        lastLooked > 0 ? Date(timeIntervalSince1970: lastLooked) : Calendar.current.startOfDay(for: .now)
    }

    private var sinceLabel: String {
        guard lastLooked > 0 else { return "today" }
        let calendar = Calendar.current
        if calendar.isDateInToday(since) { return "since \(since.formatted(date: .omitted, time: .shortened))" }
        if calendar.isDateInYesterday(since) { return "since yesterday" }
        return "since \(since.formatted(.dateTime.weekday(.wide)))"
    }

    var body: some View {
        let cutoff = since
        let fresh = store.inboxMails.filter { $0.receivedAt > cutoff }.sorted { $0.receivedAt > $1.receivedAt }
        var seen = Set<String>()
        let senders = fresh.filter { seen.insert($0.fromEmail).inserted }.prefix(DS.Widget.miniAvatarMax)
        WidgetCard(fill: fill, height: height) {
            WidgetLabel(title: "New")
            Group {
                if fresh.isEmpty {
                    Text("Nothing new").textStyle(.section)
                } else {
                    Text(fresh.count.formatted())
                        .textStyle(.displayXL)
                        .contentTransition(.numericText(value: Double(fresh.count)))
                        .minimumScaleFactor(0.5)
                }
            }
            .lineLimit(1)
            .padding(.top, DS.Space.s8)
            .padding(.bottom, DS.Space.s4)
            Text(sinceLabel)
                .textStyle(.caption)
                .foregroundStyle(fill == .card ? DS.Color.muted : DS.Color.onPrimary)
                .lineLimit(1)
            Spacer(minLength: DS.Space.s8)
            HStack(spacing: DS.Widget.miniAvatarOverlap) {
                ForEach(Array(senders)) { mail in
                    Avatar(initials: mail.initials, email: mail.fromEmail, diameter: DS.Widget.miniAvatar)
                        .overlay {
                            // A ring in the card's own color separates the overlapping circles.
                            Circle().strokeBorder(fill == .card ? DS.Color.card : DS.Color.primary, lineWidth: DS.Border.emphasis)
                        }
                }
            }
            .animation(DS.Motion.quick, value: senders.map(\.id))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(fresh.count) new \(sinceLabel)")
    }
}

// MARK: - Paper stack

/// Unread mail as a stack of envelopes, newest on top, each tinted by its account. Reading or
/// archiving one slides the top envelope off.
struct PaperStackWidget: View {
    @Environment(MailStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var fill: WidgetFill = .card
    var height: CGFloat = WidgetCard<EmptyView>.height

    var body: some View {
        let unread = store.inboxMails.filter(\.isUnread).sorted { $0.receivedAt > $1.receivedAt }
        Button {
            withAnimation(DS.Motion.quick) { store.filter.show = [.unread] }
        } label: {
            WidgetCard(fill: fill, height: height) {
                WidgetLabel(title: "Unread")
                Spacer(minLength: 0)
                if unread.isEmpty {
                    allRead
                } else {
                    HStack(alignment: .bottom, spacing: DS.Space.s8) {
                        Text(unread.count.formatted())
                            .textStyle(.displayXL)
                            .contentTransition(.numericText(value: Double(unread.count)))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Spacer(minLength: 0)
                        stack(Array(unread.prefix(DS.Widget.envelopeMax)))
                    }
                }
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(unread.isEmpty ? "Paper stack: all read" : "Paper stack: \(unread.count) unread")
        .accessibilityHint("Shows unread mail")
    }

    /// Bottom envelope first so the newest draws on top.
    private func stack(_ mails: [Mail]) -> some View {
        let count = mails.count
        return ZStack(alignment: .bottom) {
            ForEach(Array(mails.reversed().enumerated()), id: \.element.id) { index, mail in
                let level = count - 1 - index // 0 = top of the stack
                Envelope(tint: mail.account.fill)
                    .rotationEffect(.degrees(level.isMultiple(of: 2) ? DS.Widget.envelopeTilt : -DS.Widget.envelopeTilt))
                    .offset(
                        x: level.isMultiple(of: 2) ? DS.Widget.envelopeJitter : -DS.Widget.envelopeJitter,
                        y: -CGFloat(index) * DS.Widget.envelopeStep
                    )
                    .transition(reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .offset(y: -DS.Space.s24).combined(with: .opacity),
                            removal: .offset(x: DS.Space.s24, y: -DS.Space.s24).combined(with: .opacity)
                        ))
            }
        }
        .frame(
            width: DS.Widget.envelope.width + 2 * DS.Widget.envelopeJitter,
            height: DS.Widget.envelope.height + DS.Widget.envelopeStep * CGFloat(DS.Widget.envelopeMax - 1),
            alignment: .bottom
        )
        .animation(reduceMotion ? DS.Motion.reduced : DS.Motion.standard, value: mails.map(\.id))
    }

    private var allRead: some View {
        VStack(alignment: .leading, spacing: DS.Space.s8) {
            PMIconView(.read, size: DS.Icon.bar)
            Text("All read")
                .textStyle(.section)
        }
        .transition(.opacity)
    }
}

/// A flat envelope: account-tinted paper, a hairline edge and the flap's V.
private struct Envelope: View {
    let tint: Color

    var body: some View {
        RoundedRectangle.ds(DS.Widget.envelopeRadius)
            .fill(tint)
            .overlay {
                EnvelopeFlap()
                    .stroke(DS.Color.onTint, style: StrokeStyle(lineWidth: DS.Border.hairline, lineJoin: .round))
                    .clipShape(.ds(DS.Widget.envelopeRadius))
            }
            .overlay {
                RoundedRectangle.ds(DS.Widget.envelopeRadius)
                    .strokeBorder(DS.Color.onTint, lineWidth: DS.Border.hairline)
            }
            .frame(width: DS.Widget.envelope.width, height: DS.Widget.envelope.height)
    }
}

private struct EnvelopeFlap: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
    }
}

// MARK: - Tide

/// This week's mail as a tide: the pale water is everything that arrived over the last 7 days (four
/// points a day), the deep water what's still unread, so reading mail lowers it. A dot marks now.
/// A week rather than today, so a quiet morning still shows a real shape.
struct TideWidget: View {
    @Environment(MailStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var height: CGFloat = WidgetCard<EmptyView>.height

    private static let days = 7
    private static let perDay = 4

    var body: some View {
        let start = Self.windowStart
        let week = store.inboxMails.filter { $0.receivedAt >= start }
        let unread = week.filter(\.isUnread)
        let total = Self.smoothed(Self.buckets(week, from: start))
        let wet = Self.smoothed(Self.buckets(unread, from: start))
        let peak = max(total.max() ?? 0, 1)
        let now = CGFloat(Date.now.timeIntervalSince(start) / Self.window)

        WidgetCard(fill: .card, shape: .wide, height: height) {
            WidgetLabel(title: "This week's tide")
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s8) {
                if week.isEmpty {
                    Text("Calm all week").textStyle(.titleS)
                } else {
                    Text(unread.isEmpty ? "All read" : "\(unread.count) unread")
                        .textStyle(.titleS)
                        .contentTransition(.numericText(value: Double(unread.count)))
                    Text("of \(week.count) this week")
                        .textStyle(.caption)
                        .foregroundStyle(DS.Color.muted)
                }
            }
            .lineLimit(1)
            .padding(.top, DS.Space.s4)
            Spacer(minLength: DS.Space.s8)
            ZStack(alignment: .bottomLeading) {
                TideCurve(values: AnimatableVector(total.map { $0 / peak }), closed: true)
                    .fill(DS.Color.soft)
                TideCurve(values: AnimatableVector(wet.map { $0 / peak }), closed: true)
                    .fill(DS.Color.primary)
                TideCurve(values: AnimatableVector(total.map { $0 / peak }), closed: false)
                    .stroke(DS.Color.primary, style: StrokeStyle(lineWidth: DS.Widget.tideStroke, lineCap: .round, lineJoin: .round))
                Rectangle()
                    .fill(DS.Color.line)
                    .frame(height: DS.Border.hairline)
                GeometryReader { proxy in
                    Circle()
                        .fill(DS.Color.ink)
                        .frame(width: DS.Widget.nowDot, height: DS.Widget.nowDot)
                        .position(x: proxy.size.width * min(now, 1), y: proxy.size.height)
                }
            }
            .frame(height: DS.Widget.tideHeight)
            .animation(reduceMotion ? nil : DS.Motion.standard, value: total)
            .animation(reduceMotion ? nil : DS.Motion.standard, value: wet)
            dayMarks(from: start)
                .padding(.top, DS.Space.s4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(week: week, unread: unread.count, start: start))
    }

    /// One short day name under the middle of each day; the last reads Today.
    private func dayMarks(from start: Date) -> some View {
        let calendar = Calendar.current
        let labels = (0..<Self.days).map { offset -> String in
            guard offset < Self.days - 1, let day = calendar.date(byAdding: .day, value: offset, to: start) else { return "Today" }
            return day.formatted(.dateTime.weekday(.abbreviated))
        }
        return HStack(spacing: 0) {
            ForEach(Array(labels.enumerated()), id: \.offset) { _, label in
                Text(label)
                    .textStyle(.micro)
                    .foregroundStyle(DS.Color.muted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }

    private func accessibilityText(week: [Mail], unread: Int, start: Date) -> String {
        guard !week.isEmpty else { return "This week's tide: calm, no mail in the last 7 days" }
        var text = "This week's tide: \(week.count) arrived, \(unread) still unread"
        let byDay = Dictionary(grouping: week) { Calendar.current.startOfDay(for: $0.receivedAt) }
        if let busiest = byDay.max(by: { $0.value.count < $1.value.count })?.key {
            text += ", busiest on \(busiest.formatted(.dateTime.weekday(.wide)))"
        }
        return text
    }

    /// Midnight six days ago: the window is today plus the six days before it.
    private static var windowStart: Date {
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: -(days - 1), to: calendar.startOfDay(for: .now)) ?? .now
    }

    private static var window: TimeInterval { TimeInterval(days * 24 * 3600) }

    /// Mail per quarter-day across the window, plus a closing point at the end.
    private static func buckets(_ mails: [Mail], from start: Date) -> [Double] {
        let count = days * perDay
        var counts = [Double](repeating: 0, count: count + 1)
        let size = window / Double(count)
        for mail in mails {
            let index = Int(mail.receivedAt.timeIntervalSince(start) / size)
            if counts.indices.contains(index) { counts[index] += 1 }
        }
        return counts
    }

    /// A light 1-2-1 blur so single emails read as swells, not spikes.
    private static func smoothed(_ values: [Double]) -> [Double] {
        values.indices.map { index in
            let previous = values[max(index - 1, 0)]
            let next = values[min(index + 1, values.count - 1)]
            return (previous + 2 * values[index] + next) / 4
        }
    }
}

/// A smooth curve through evenly spaced values (0…1, bottom to top), closed to the baseline for fills.
private struct TideCurve: Shape {
    var values: AnimatableVector
    var closed: Bool

    var animatableData: AnimatableVector {
        get { values }
        set { values = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let points = values.values.enumerated().map { index, value in
            CGPoint(
                x: rect.minX + rect.width * CGFloat(index) / CGFloat(max(values.values.count - 1, 1)),
                y: rect.maxY - rect.height * CGFloat(min(max(value, 0), 1))
            )
        }
        guard let first = points.first else { return Path() }
        return Path { path in
            path.move(to: first)
            // Quadratic segments through the midpoints keep the curve smooth and inside the band.
            for index in 1..<points.count {
                let mid = CGPoint(x: (points[index - 1].x + points[index].x) / 2, y: (points[index - 1].y + points[index].y) / 2)
                path.addQuadCurve(to: mid, control: points[index - 1])
            }
            if let last = points.last { path.addLine(to: last) }
            if closed {
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.closeSubpath()
            }
        }
    }
}

/// A list of numbers SwiftUI can animate between (the tide's hourly levels).
struct AnimatableVector: VectorArithmetic {
    var values: [Double]

    init(_ values: [Double]) { self.values = values }

    static var zero: AnimatableVector { AnimatableVector([]) }

    private static func combine(_ lhs: AnimatableVector, _ rhs: AnimatableVector, _ op: (Double, Double) -> Double) -> AnimatableVector {
        let count = max(lhs.values.count, rhs.values.count)
        return AnimatableVector((0..<count).map { index in
            op(index < lhs.values.count ? lhs.values[index] : 0, index < rhs.values.count ? rhs.values[index] : 0)
        })
    }

    static func + (lhs: AnimatableVector, rhs: AnimatableVector) -> AnimatableVector { combine(lhs, rhs, +) }
    static func - (lhs: AnimatableVector, rhs: AnimatableVector) -> AnimatableVector { combine(lhs, rhs, -) }

    mutating func scale(by rhs: Double) { values = values.map { $0 * rhs } }

    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }
}

// MARK: - Snoozed, coming back

/// How much is snoozed and when the next one returns, with its sender. Tap: the Snoozed folder.
struct SnoozedWidget: View {
    @Environment(MailStore.self) private var store
    var fill: WidgetFill = .primary
    var height: CGFloat = WidgetCard<EmptyView>.height

    var body: some View {
        let snoozed = store.snoozedMails
        let next = snoozed.first
        Button {
            withAnimation(DS.Motion.quick) {
                store.select(MailboxSelection(scope: store.mailbox.scope, folder: .role(.snoozed)))
            }
        } label: {
            WidgetCard(fill: fill, height: height) {
                WidgetLabel(title: "Snoozed")
                if let next, let until = next.snoozedUntil {
                    Text(snoozed.count.formatted())
                        .textStyle(.displayXL)
                        .contentTransition(.numericText(value: Double(snoozed.count)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.top, DS.Space.s8)
                        .padding(.bottom, DS.Space.s4)
                    Text("next back \(Self.when(until))")
                        .textStyle(.caption)
                        .foregroundStyle(fill == .card ? DS.Color.muted : DS.Color.onPrimary)
                        .lineLimit(1)
                    Spacer(minLength: DS.Space.s8)
                    HStack(spacing: DS.Space.s8) {
                        Avatar(initials: next.initials, email: next.fromEmail, diameter: DS.Widget.miniAvatar)
                        Text(next.fromName)
                            .textStyle(DS.TextStyle.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                } else {
                    Spacer()
                    PMIconView(.snooze, size: DS.Icon.bar)
                        .padding(.bottom, DS.Space.s8)
                    Text("Nothing snoozed").textStyle(.section)
                }
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(next?.snoozedUntil.map { "\(snoozed.count) snoozed. Next back \(Self.when($0)): \(next?.fromName ?? "")" } ?? "Nothing snoozed")
        .accessibilityHint("Opens Snoozed")
    }

    /// "at 6 PM" today, "tomorrow, 8 AM", else "Mon, 8 AM".
    static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "at \(time)" }
        if calendar.isDateInTomorrow(date) { return "tomorrow, \(time)" }
        return "\(date.formatted(.dateTime.weekday(.abbreviated))), \(time)"
    }
}

// MARK: - Quieted

/// Senders you've unsubscribed from (swipe, long-press or Cleanup) and how many emails they'd sent.
/// Tap: Cleanup, where more can go.
struct QuietedWidget: View {
    @Environment(Router.self) private var router
    @AppStorage(Prefs.quieted) private var raw = ""
    var fill: WidgetFill = .card
    var height: CGFloat = WidgetCard<EmptyView>.height

    var body: some View {
        let senders = Quieted.load(raw)
        let emails = senders.values.reduce(0, +)
        Button {
            router.push(.cleanup)
        } label: {
            WidgetCard(fill: fill, height: height) {
                WidgetLabel(title: "Quieted")
                if senders.isEmpty {
                    Spacer()
                    Text("No one yet").textStyle(.section)
                    Text("Unsubscribe from a sender and they'll count here.")
                        .textStyle(.caption)
                        .foregroundStyle(fill == .card ? DS.Color.muted : DS.Color.onPrimary)
                        .lineLimit(3)
                        .padding(.top, DS.Space.s4)
                } else {
                    Text(senders.count.formatted())
                        .textStyle(.displayXL)
                        .contentTransition(.numericText(value: Double(senders.count)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.top, DS.Space.s8)
                        .padding(.bottom, DS.Space.s4)
                    Text(senders.count == 1 ? "sender unsubscribed" : "senders unsubscribed")
                        .textStyle(.caption)
                        .lineLimit(1)
                    Spacer(minLength: DS.Space.s8)
                    Text("They'd sent you \(emails.formatted()) \(emails == 1 ? "email" : "emails")")
                        .textStyle(DS.TextStyle.caption.weight(.semibold))
                        .foregroundStyle(fill == .card ? DS.Color.muted : DS.Color.onPrimary)
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(senders.isEmpty ? "Quieted: no one yet" : "Quieted: \(senders.count) senders unsubscribed. They'd sent you \(emails) emails")
        .accessibilityHint("Opens Cleanup")
    }
}

// MARK: - A line from a letter

/// The opening of the newest email from a person (no List-Unsubscribe header, not a no-reply
/// address), set large in the body serif like a note. Tap: that email.
struct LetterWidget: View {
    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    var isWide = false
    var fill: WidgetFill = .card
    var height: CGFloat = WidgetCard<EmptyView>.height

    /// A person, best guess: no List-Unsubscribe header, not an automated address, and a name that
    /// reads like a person's (two or three capitalised words, none of them company words).
    /// TODO(spec): M5's `people` category replaces this guess once mail is classified.
    private static func isPersonal(_ mail: Mail, busyDomains: Set<String>) -> Bool {
        guard !mail.hasListUnsubscribe, !busyDomains.contains(domain(of: mail)) else { return false }
        let local = mail.fromEmail.split(separator: "@").first.map { $0.lowercased() } ?? ""
        let automated = ["reply", "notification", "news", "info", "hello", "team", "support", "marketing", "alert",
                         "account", "order", "billing", "service", "security", "update", "mail", "contact", "store"]
        guard !automated.contains(where: { local.contains($0) }) else { return false }
        let words = mail.fromName.split(separator: " ")
        // A brand is usually named for its domain ("Monarch Dallas" at monarchdallas.com).
        let joined = words.joined().lowercased()
        guard !domain(of: mail).replacingOccurrences(of: "-", with: "").contains(joined) else { return false }
        let companyWords: Set<String> = ["orders", "team", "inc", "llc", "usa", "card", "bank", "store", "shop", "app",
                                         "news", "support", "service", "services", "credit", "union", "offers", "club",
                                         "account", "accounts", "security", "rewards", "delivery", "updates"]
        return (2...3).contains(words.count) && words.allSatisfy { word in
            word.first?.isUppercase == true && word.allSatisfy(\.isLetter) && !companyWords.contains(word.lowercased())
        }
    }

    /// Personal mail providers: a shared domain there says nothing about the sender.
    private static let personalDomains: Set<String> = ["gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com",
                                                       "outlook.com", "hotmail.com", "live.com", "yahoo.com", "proton.me", "protonmail.com"]

    private static func domain(of mail: Mail) -> String {
        mail.fromEmail.split(separator: "@").last.map { $0.lowercased() } ?? ""
    }

    /// Company domains: any non-personal domain that's written from 2 or more addresses (orders@,
    /// account@, news@…). A person at a firm writes from one.
    private static func busyDomains(_ mails: [Mail]) -> Set<String> {
        let addresses = Dictionary(grouping: mails) { domain(of: $0) }.mapValues { Set($0.map { $0.fromEmail.lowercased() }).count }
        return Set(addresses.filter { $0.value >= 2 && !personalDomains.contains($0.key) }.keys)
    }

    var body: some View {
        let mails = store.inboxMails
        let busy = Self.busyDomains(mails)
        let letter = mails.filter { Self.isPersonal($0, busyDomains: busy) }.max { $0.receivedAt < $1.receivedAt }
        let secondary = fill == .card ? DS.Color.muted : DS.Color.onPrimary
        Button {
            if let letter { router.openMessage(letter.id, in: [letter.id]) }
        } label: {
            WidgetCard(fill: fill, shape: isWide ? .wide : .square, height: height) {
                if let letter {
                    Text("\u{201C}\(Self.opening(letter))")
                        .textStyle(.letter)
                        .lineLimit(isWide ? DS.Widget.letterLinesWide : DS.Widget.letterLinesSquare)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: DS.Space.s8)
                    HStack(spacing: DS.Space.s8) {
                        Avatar(initials: letter.initials, email: letter.fromEmail, diameter: DS.Widget.miniAvatar)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(letter.fromName)
                                .textStyle(DS.TextStyle.caption.weight(.semibold))
                                .lineLimit(1)
                            Text(letter.timeLabel)
                                .textStyle(.caption)
                                .foregroundStyle(secondary)
                                .lineLimit(1)
                        }
                    }
                } else {
                    WidgetLabel(title: "A line from a letter")
                    Spacer()
                    Text("No letters lately").textStyle(.section)
                    Text("Mail from people shows here.")
                        .textStyle(.caption)
                        .foregroundStyle(secondary)
                        .padding(.top, DS.Space.s4)
                }
            }
        }
        .buttonStyle(PressableStyle())
        .disabled(letter == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(letter.map { "A line from \($0.fromName): \(Self.opening($0))" } ?? "No letters lately")
        .accessibilityHint(letter == nil ? "" : "Opens the email")
    }

    /// The first sentence or so of the snippet, without leading whitespace.
    private static func opening(_ mail: Mail) -> String {
        let text = mail.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? mail.subject : text
    }
}

// MARK: - Arrival clock

/// A 24-hour dial of when mail lands (the cached inbox), midnight at the top: each hour a bar as
/// long as its share, a hand at now. Beside it, the busiest two hours.
struct ArrivalClockWidget: View {
    @Environment(MailStore.self) private var store
    var fill: WidgetFill = .card
    var height: CGFloat = WidgetCard<EmptyView>.height

    var body: some View {
        let hours = Self.hours(store.inboxMails)
        let peak = Self.peakWindow(hours)
        let ink = fill == .card ? DS.Color.primary : DS.Color.onPrimary
        let faint = fill == .card ? DS.Color.line : DS.Color.onPrimarySoft
        WidgetCard(fill: fill, height: height) {
            HStack(alignment: .top) {
                WidgetLabel(title: "Arrivals")
                Spacer(minLength: 0)
                Dial(hours: hours, bar: ink, faint: faint, hand: fill == .card ? DS.Color.ink : DS.Color.onPrimary)
                    .frame(width: DS.Widget.clockSize, height: DS.Widget.clockSize)
            }
            Spacer(minLength: DS.Space.s4)
            if let peak {
                Text("Busiest")
                    .textStyle(.caption)
                    .foregroundStyle(fill == .card ? DS.Color.muted : DS.Color.onPrimary)
                Text(Self.label(peak))
                    .textStyle(.section)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } else {
                Text("No mail yet").textStyle(.section)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(peak.map { "Arrival clock: most mail lands \(Self.label($0))" } ?? "Arrival clock: no mail yet")
    }

    private static func hours(_ mails: [Mail]) -> [Double] {
        var counts = [Double](repeating: 0, count: 24)
        let calendar = Calendar.current
        for mail in mails { counts[calendar.component(.hour, from: mail.receivedAt)] += 1 }
        return counts
    }

    /// The start of the busiest two-hour stretch (wrapping past midnight).
    private static func peakWindow(_ hours: [Double]) -> Int? {
        guard hours.contains(where: { $0 > 0 }) else { return nil }
        return (0..<24).max { hours[$0] + hours[($0 + 1) % 24] < hours[$1] + hours[($1 + 1) % 24] }
    }

    /// "9–11 AM", "11 AM–1 PM".
    private static func label(_ start: Int) -> String {
        let calendar = Calendar.current
        let from = calendar.date(bySettingHour: start, minute: 0, second: 0, of: .now) ?? .now
        let to = calendar.date(bySettingHour: (start + 2) % 24, minute: 0, second: 0, of: .now) ?? .now
        let fromText = from.formatted(.dateTime.hour())
        let toText = to.formatted(.dateTime.hour())
        let sameHalf = (start < 12) == ((start + 2) % 24 < 12) && start + 2 < 24
        // The hour format separates "AM" with a narrow no-break space, so look for any whitespace.
        if sameHalf, let space = fromText.lastIndex(where: \.isWhitespace) {
            return "\(fromText[..<space])–\(toText)"
        }
        return "\(fromText)–\(toText)"
    }

    private struct Dial: View {
        let hours: [Double]
        let bar: Color
        let faint: Color
        let hand: Color

        var body: some View {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let outer = min(size.width, size.height) / 2 - DS.Widget.clockBar / 2
                let inner = DS.Widget.clockInner
                let peak = max(hours.max() ?? 0, 1)
                let style = StrokeStyle(lineWidth: DS.Widget.clockBar, lineCap: .round)
                for hour in 0..<24 {
                    let angle = Angle.degrees(Double(hour) / 24 * 360 - 90).radians
                    let reach = inner + (outer - inner) * CGFloat(hours[hour] / peak)
                    let direction = CGPoint(x: cos(angle), y: sin(angle))
                    // Every hour keeps a faint full-length track; the bar on top is its share.
                    var track = Path()
                    track.move(to: CGPoint(x: center.x + direction.x * inner, y: center.y + direction.y * inner))
                    track.addLine(to: CGPoint(x: center.x + direction.x * outer, y: center.y + direction.y * outer))
                    context.stroke(track, with: .color(faint), style: style)
                    guard hours[hour] > 0 else { continue }
                    var path = Path()
                    path.move(to: CGPoint(x: center.x + direction.x * inner, y: center.y + direction.y * inner))
                    path.addLine(to: CGPoint(x: center.x + direction.x * reach, y: center.y + direction.y * reach))
                    context.stroke(path, with: .color(bar), style: style)
                }
                // The hand: now, from the middle out past the bars' start.
                let now = Date.now.timeIntervalSince(Calendar.current.startOfDay(for: .now)) / 86_400
                let angle = Angle.degrees(now * 360 - 90).radians
                var handPath = Path()
                handPath.move(to: center)
                handPath.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
                context.stroke(handPath, with: .color(hand), style: StrokeStyle(lineWidth: DS.Border.emphasis, lineCap: .round))
                let dot = DS.Widget.nowDot
                context.fill(Path(ellipseIn: CGRect(x: center.x - dot / 2, y: center.y - dot / 2, width: dot, height: dot)), with: .color(hand))
            }
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Coming (gallery only)

/// What a not-yet-built widget will show: its name and a line saying what it waits for.
struct ComingWidget: View {
    let widget: ShelfWidget
    var height: CGFloat = WidgetCard<EmptyView>.height

    var body: some View {
        WidgetCard(fill: .card, shape: .wide, height: height) {
            WidgetLabel(title: LocalizedStringKey(widget.title), isAI: true)
            Spacer()
            Text("Arrives with AI sorting")
                .textStyle(.section)
                .foregroundStyle(DS.Color.muted)
        }
    }
}
