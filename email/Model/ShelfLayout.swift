import Foundation

// MARK: - Shelf widgets (C3)

/// Every widget the Inbox shelf can hold. Each one is one row high: a square (half the row) or wide
/// (the whole row). Settings → Widgets picks them; `WidgetShelf` draws them.
enum ShelfWidget: String, CaseIterable, Codable, Identifiable {
    case needsYou, newSince, paperStack, tide, letter, clock, unread, billsDue, snoozed, quieted
    case mailbox, inboxMix, topSenders, recentFiles
    /// In the gallery, dimmed, until AI sorting can fill them (M5).
    case upNext, waitingOn

    var id: String { rawValue }

    enum Family: String { case everyday = "Everyday", signature = "Signature" }

    var title: String {
        switch self {
        case .mailbox: "Mailbox"
        case .inboxMix: "Inbox mix"
        case .topSenders: "Top senders"
        case .recentFiles: "Recent files"
        case .needsYou: "Needs you"
        case .newSince: "New since you looked"
        case .paperStack: "Paper stack"
        case .tide: "Tide"
        case .unread: "Unread by account"
        case .billsDue: "Bills due"
        case .letter: "A line from a letter"
        case .clock: "Arrival clock"
        case .snoozed: "Snoozed, coming back"
        case .quieted: "Quieted"
        case .upNext: "Up next"
        case .waitingOn: "Waiting on a reply"
        }
    }

    /// One line under the gallery preview: what the widget tells you.
    var blurb: String {
        switch self {
        case .mailbox: "Watch the mailbox fill as unread mail arrives."
        case .inboxMix: "Explore the last 30 days by category."
        case .topSenders: "Who filled your inbox over the last 30 days."
        case .recentFiles: "Find recent emails with attachments."
        case .needsYou: "What to reply to, pay or sign, and Morning Drop."
        case .newSince: "How much arrived since you last opened the app."
        case .paperStack: "Your unread mail as a stack of envelopes, tinted by account."
        case .tide: "This week's mail as a tide. Reading it lowers the water."
        case .unread: "Unread mail for each account."
        case .billsDue: "The next bill and when it's due."
        case .letter: "The opening of the newest email from a person, not a company."
        case .clock: "A 24-hour dial of when your mail tends to land."
        case .snoozed: "What's snoozed and when the next one comes back."
        case .quieted: "Senders you've unsubscribed from, and how much they'd sent."
        case .upNext: "Flights, RSVPs and deliveries your mail mentions."
        case .waitingOn: "Mail you sent that hasn't had an answer."
        }
    }

    var family: Family {
        switch self {
        case .paperStack, .tide, .letter, .clock, .mailbox, .inboxMix: .signature
        default: .everyday
        }
    }

    var fitsSquare: Bool {
        switch self {
        case .recentFiles, .newSince, .paperStack, .unread, .billsDue, .letter, .clock, .snoozed, .quieted: true
        case .mailbox, .inboxMix, .topSenders, .needsYou, .tide, .upNext, .waitingOn: false
        }
    }

    var fitsWide: Bool {
        switch self {
        case .mailbox, .inboxMix, .topSenders, .needsYou, .tide, .unread, .letter, .upNext, .waitingOn: true
        case .recentFiles, .newSince, .paperStack, .billsDue, .clock, .snoozed, .quieted: false
        }
    }

    /// Not built yet: shown in the gallery as coming, never placed on the shelf.
    var isComing: Bool { self == .upNext || self == .waitingOn }

    func fits(_ slot: ShelfSlotShape) -> Bool {
        !isComing && (slot == .square ? fitsSquare : fitsWide)
    }
}

enum ShelfSlotShape { case square, wide }

/// Which widgets the owner has met (C3.6): a widget is new until the gallery has shown it once or it
/// sits on the shelf. Stored in `Prefs.seenWidgets` as comma-separated names; empty means "has seen
/// the launch set", so only widgets added after launch ever read as new.
enum SeenWidgets {
    static let launchSet: Set<ShelfWidget> = [.needsYou, .newSince, .paperStack, .tide, .unread, .billsDue, .upNext, .waitingOn]

    static func seen(_ raw: String) -> Set<ShelfWidget> {
        launchSet.union(raw.split(separator: ",").compactMap { ShelfWidget(rawValue: String($0)) })
    }

    static func isNew(_ widget: ShelfWidget, raw: String, layout: ShelfLayout) -> Bool {
        !widget.isComing && !seen(raw).contains(widget) && !layout.placed.contains(widget)
    }

    static func hasNew(raw: String, layout: ShelfLayout) -> Bool {
        ShelfWidget.allCases.contains { isNew($0, raw: raw, layout: layout) }
    }

    /// Everything in the catalog, once the gallery has shown it.
    static var allSeen: String { ShelfWidget.allCases.map(\.rawValue).joined(separator: ",") }
}

/// One shelf page: one wide widget, or two squares side by side.
enum ShelfPage: Codable, Hashable {
    case wide(ShelfWidget)
    case squares(ShelfWidget, ShelfWidget)

    var widgets: [ShelfWidget] {
        switch self {
        case let .wide(widget): [widget]
        case let .squares(first, second): [first, second]
        }
    }

    var isWide: Bool {
        if case .wide = self { true } else { false }
    }
}

/// The whole shelf: 1 to 3 pages, stored as JSON in `Prefs.shelfLayout`.
struct ShelfLayout: Codable, Hashable, RawRepresentable {
    static let maxPages = 3

    var pages: [ShelfPage]

    /// New shelves include Inbox mix. Saved layouts keep their chosen pages.
    static let standard = ShelfLayout(pages: [.wide(.needsYou), .squares(.newSince, .paperStack), .wide(.inboxMix)])

    init(pages: [ShelfPage]) { self.pages = pages }

    init?(rawValue: String) {
        guard let data = rawValue.data(using: .utf8),
              let pages = try? JSONDecoder().decode([ShelfPage].self, from: data),
              !pages.isEmpty
        else { return nil }
        self.pages = Array(pages.prefix(Self.maxPages))
    }

    var rawValue: String {
        guard let data = try? JSONEncoder().encode(pages) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    var placed: [ShelfWidget] { pages.flatMap(\.widgets) }

    var canAddPage: Bool { pages.count < Self.maxPages }

    /// Widgets that fit a slot and aren't on the shelf yet, in catalog order.
    func unused(for slot: ShelfSlotShape) -> [ShelfWidget] {
        ShelfWidget.allCases.filter { $0.fits(slot) && !placed.contains($0) }
    }

    /// Something for a new slot: an unused widget if there is one, else any that fits.
    private func pick(_ slot: ShelfSlotShape, avoiding: [ShelfWidget] = []) -> ShelfWidget {
        unused(for: slot).first { !avoiding.contains($0) }
            ?? ShelfWidget.allCases.first { $0.fits(slot) && !avoiding.contains($0) }
            ?? .unread
    }

    mutating func removePage(at index: Int) {
        guard pages.count > 1, pages.indices.contains(index) else { return }
        pages.remove(at: index)
    }

    /// Puts a widget in a slot. If it's already elsewhere on the shelf, the two trade places when the
    /// old one fits there, so a widget shows once.
    mutating func place(_ widget: ShelfWidget, page index: Int, slot: Int) {
        guard pages.indices.contains(index) else { return }
        let outgoing = pages[index].widgets[safe: slot]
        // Where the incoming widget sits now (another page, or the other slot here).
        var origin: (page: Int, slot: Int)?
        for (p, page) in pages.enumerated() {
            for (s, placedWidget) in page.widgets.enumerated() where placedWidget == widget && !(p == index && s == slot) {
                origin = (p, s)
            }
        }
        pages[index] = Self.replacing(pages[index], slot: slot, with: widget)
        if let origin, let outgoing {
            let fitsThere = pages[origin.page].isWide ? outgoing.fitsWide : outgoing.fitsSquare
            if fitsThere {
                pages[origin.page] = Self.replacing(pages[origin.page], slot: origin.slot, with: outgoing)
            }
        }
    }

    /// The gallery's pick (C3.6): a widget at the size chosen there. A wide one takes the whole page;
    /// a square on a wide page brings an unused partner. Same size as the slot behaves like `place`.
    mutating func put(_ widget: ShelfWidget, as shape: ShelfSlotShape, page index: Int, slot: Int) {
        guard pages.indices.contains(index) else { return }
        if (shape == .wide) == pages[index].isWide {
            place(widget, page: index, slot: slot)
            return
        }
        pages[index] = shape == .wide ? .wide(widget) : .squares(widget, widget)
        if shape == .square { pages[index] = .squares(widget, pick(.square, avoiding: [widget])) }
        clearDuplicates(of: widget, keeping: index)
    }

    /// A new last page holding the gallery's pick (a square brings an unused partner).
    mutating func add(_ widget: ShelfWidget, as shape: ShelfSlotShape) {
        guard canAddPage else { return }
        pages.append(shape == .wide ? .wide(widget) : .squares(widget, widget))
        let last = pages.count - 1
        if shape == .square { pages[last] = .squares(widget, pick(.square, avoiding: [widget])) }
        clearDuplicates(of: widget, keeping: last)
    }

    /// A widget shows once: anywhere else it sits gets something unused that fits.
    private mutating func clearDuplicates(of widget: ShelfWidget, keeping kept: Int) {
        for index in pages.indices where index != kept && pages[index].widgets.contains(widget) {
            switch pages[index] {
            case .wide:
                pages[index] = .wide(pick(.wide, avoiding: [widget]))
            case let .squares(first, second):
                let replacement = pick(.square, avoiding: [widget, first, second])
                pages[index] = first == widget ? .squares(replacement, second) : .squares(first, replacement)
            }
        }
    }

    private static func replacing(_ page: ShelfPage, slot: Int, with widget: ShelfWidget) -> ShelfPage {
        switch page {
        case .wide: .wide(widget)
        case let .squares(first, second): slot == 0 ? .squares(widget, second) : .squares(first, widget)
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
