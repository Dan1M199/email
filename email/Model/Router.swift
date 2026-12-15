import SwiftUI
import Observation

/// Pushed destinations. One NavigationStack serves every tab; the bottom bar hides while anything is pushed.
enum Route: Hashable {
    /// `context` is the list the message was opened from, so Archive/Delete can move to the next one.
    /// `folder` is the folder the list shows, so the Message view's Archive and Delete mean the same.
    case message(id: String, context: [String], prefill: String? = nil, folder: FolderRef = .inbox)
    case inboxReport(InboxReport.Kind)
    case cleanup
    case settings
    case settingsPage(SettingsPage)
    /// Settings → an account, by `ConnectedAccount.id`.
    case account(String)
    case addAccount
    /// iCloud's address + app-specific password page; `email` when signing in again.
    case icloudSignIn(email: String?)
    case components
}

enum SettingsPage: String, Hashable {
    /// `swipeCustomize` is the full five-slot page behind Swipe actions' "More customization".
    case swipeActions, swipeCustomize, widgets, notifications, aiSorting, morningDrop
}

@Observable
final class Router {
    var path: [Route] = []
    var tab = AppTab.inbox
    var showFilter = false
    /// Bumped by "Show N emails": the filter button gives the success haptic.
    var filterConfirmed = 0
    /// Bumped as the tray lands back in the filter button (however it was closed): the button pulses.
    var filterLanded = 0
    /// The filter tray covers the filter button (open, or still folding back): the real button hides.
    var filterCovered = false
    /// The bottom bar is shrunk (scrolling down the Inbox, or a tap elsewhere on the screen).
    var barMinimized = false
    /// The filter button's frame in global space at rest, so the tray can grow out of it (C2.1).
    @ObservationIgnored var filterButtonFrame: CGRect?
    /// The Inbox account dropdown is open (C2.2). Open and close it through `openSwitcher` /
    /// `closeSwitcher` so the title morph knows which name travels.
    var showSwitcher = false
    /// The mailbox the open dropdown was opened from; it's row 1 and stays first until it next opens.
    var switcherAnchor: MailboxScope?
    /// The dropdown's page: the mailbox list, or one mailbox's folders (C2.2).
    var switcherPage = SwitcherPage.mailboxes
    /// Read by the switcher's transitions at the moment they run; not observed.
    @ObservationIgnored let switcherMotion = SwitcherMotion()
    /// The name ID the title shows, and the name IDs on the open page; kept by the switcher so a close
    /// from outside (scrim, tab change) can morph back when the title's name is on screen.
    @ObservationIgnored var switcherTitleID = ""
    @ObservationIgnored var switcherPageNames: Set<String> = []
    /// Bumped to ask the Inbox to scroll to the top and open the dropdown (long-press on the Inbox tab).
    var switcherOpenRequest = 0
    var showCompose = false
    var showDrop = false
    /// Compose draft kept for the session, so closing the sheet never loses text.
    var composeDraft = ComposeDraft()

    /// Multi-select (C4.4). While selecting, the selection bar replaces the tab bar.
    var isSelecting = false
    /// Observed as a whole (selection bar, header count). Rows watch `row(_:)` instead, so a tap
    /// redraws only the rows whose state changed.
    var selectedIDs: Set<String> {
        get {
            access(keyPath: \.selectedIDs)
            return selection
        }
        set {
            guard newValue != selection else { return }
            withMutation(keyPath: \.selectedIDs) {
                let changed = selection.symmetricDifference(newValue)
                selection = newValue
                for id in changed { rowStates[id]?.isSelected = newValue.contains(id) }
            }
        }
    }
    /// The one swipe row allowed to rest open (C4.2: swiping one row closes any other).
    var openSwipeID: String? {
        get {
            access(keyPath: \.openSwipeID)
            return openSwipe
        }
        set {
            guard newValue != openSwipe else { return }
            withMutation(keyPath: \.openSwipeID) {
                if let openSwipe { rowStates[openSwipe]?.isSwipeOpen = false }
                openSwipe = newValue
                if let newValue { rowStates[newValue]?.isSwipeOpen = true }
            }
        }
    }
    @ObservationIgnored private var selection: Set<String> = []
    @ObservationIgnored private var openSwipe: String?
    /// One per row ever shown; kept for the session (a few bytes each) so a row never holds a stale one.
    @ObservationIgnored private var rowStates: [String: RowState] = [:]

    /// A message row's slice of `selectedIDs` and `openSwipeID`.
    @Observable
    final class RowState {
        fileprivate(set) var isSelected: Bool
        fileprivate(set) var isSwipeOpen: Bool

        fileprivate init(isSelected: Bool, isSwipeOpen: Bool) {
            self.isSelected = isSelected
            self.isSwipeOpen = isSwipeOpen
        }
    }

    /// The row's own state. Reading it observes only that row, not the whole selection.
    func row(_ id: String) -> RowState {
        if let state = rowStates[id] { return state }
        let state = RowState(isSelected: selection.contains(id), isSwipeOpen: openSwipe == id)
        rowStates[id] = state
        return state
    }

    /// A row's swipe opened or closed; opening one closes any other.
    func setSwipeOpen(_ open: Bool, for id: String) {
        if open {
            openSwipeID = id
        } else if openSwipe == id {
            openSwipeID = nil
        }
    }
    /// Messages waiting on a destination or a snooze time; non-empty presents the matching sheet.
    var moveRequest: [String] = []
    /// The folder the mail in `moveRequest` is shown in (Move takes it out of there).
    var moveSource = FolderRef.inbox
    var snoozeRequest: [String] = []

    /// Bumped to ask a screen to do something once (focus the Ask field, scroll to top).
    var askFocusRequest = 0
    /// Hardware keyboards may focus the field without showing an onscreen keyboard.
    var askInputFocused = false
    var scrollToTopRequest = 0
    private var reTapCount = 0

    var isAtRoot: Bool { path.isEmpty }

    func push(_ route: Route) {
        path.append(route)
    }

    func openMessage(_ id: String, in context: [String], prefill: String? = nil, folder: FolderRef = .inbox) {
        openSwipeID = nil
        path.append(.message(id: id, context: context.isEmpty ? [id] : context, prefill: prefill, folder: folder))
    }

    func beginSelection(with id: String? = nil) {
        openSwipeID = nil
        isSelecting = true
        if let id { selectedIDs.insert(id) }
    }

    func toggleSelection(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    func endSelection() {
        isSelecting = false
        selectedIDs = []
    }

    func openAsk(focus: Bool) {
        tab = .ask
        if focus { askFocusRequest += 1 }
    }

    /// Tab bar tap. Re-tapping the active tab scrolls to top; a second re-tap clears filters (C2).
    /// Returns true when filters should be cleared.
    func select(_ newTab: AppTab) -> Bool {
        guard newTab == tab else {
            tab = newTab
            reTapCount = 0
            if newTab == .ask { askFocusRequest += 1 }
            return false
        }
        reTapCount += 1
        scrollToTopRequest += 1
        if reTapCount >= 2 {
            reTapCount = 0
            return true
        }
        return false
    }
}

/// The account dropdown's two pages.
enum SwitcherPage: Hashable {
    case mailboxes
    case folders(MailboxScope)
}

/// One Undo for the whole app (C11, C15). Holds the last action's inverse, drives the toast, and
/// runs the action's `commit` (the server call, from M3) only once the undo window closes.
/// One toast at a time: a new one ends the previous window and its action stays done.
@Observable
final class UndoCenter {
    struct Item: Identifiable, Equatable {
        enum Kind { case success, error }
        let id = UUID()
        let message: String
        let hasUndo: Bool
        var kind = Kind.success
        /// The toast's action word: "Undo", or "Open" for a send that didn't go out (C7).
        var actionTitle = "Undo"
    }

    /// 5 s for single actions, 10 s for bulk actions (C11).
    static let single = Duration.seconds(5)
    static let bulk = Duration.seconds(10)

    // Send has its own deadline. Ordinary toast replacement and backgrounding
    // must never commit an outbound message early.
    private(set) var sendDeadline: ContinuousClock.Instant?
    private var cancelSend: (() -> Void)?
    private var sendTask: Task<Void, Never>?

    func holdSend(commit: @escaping () -> Void, undo: @escaping () -> Void) {
        guard sendDeadline == nil else { return }
        let deadline = ContinuousClock.now.advanced(by: Self.single)
        sendDeadline = deadline
        cancelSend = undo
        AccessibilityNotification.Announcement("Sending in five seconds. Undo Send available.").post()
        sendTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, self.sendDeadline == deadline else { return }
            self.clearSend()
            commit()
        }
    }

    func undoSend() {
        guard let cancelSend else { return }
        sendTask?.cancel()
        clearSend()
        cancelSend()
    }

    private func clearSend() {
        sendDeadline = nil
        sendTask = nil
        cancelSend = nil
    }

    private(set) var current: Item?
    /// Bumped for a `.success` haptic that the root view plays (e.g. unsubscribe, C11).
    private(set) var successCount = 0
    /// Bumped for an `.error` haptic (send failed, sync failed, C11).
    private(set) var errorCount = 0
    private var undoAction: (() -> Void)?
    private var commitAction: (() -> Void)?
    private var dismissTask: Task<Void, Never>?

    func show(_ message: String, duration: Duration = UndoCenter.single, undo: (() -> Void)? = nil) {
        show(message, duration: duration, commit: nil, undo: undo)
    }

    /// `commit` runs when the window closes without Undo (M3: the delayed server call).
    func show(_ message: String, duration: Duration, commit: (() -> Void)?, undo: (() -> Void)?) {
        show(message, kind: .success, duration: duration, commit: commit, undo: undo)
    }

    /// A failure: `.error` haptic and the toast's warning icon.
    func showError(_ message: String) {
        errorCount += 1
        show(message, kind: .error, duration: Self.single, commit: nil, undo: nil)
    }

    /// A toast whose action isn't Undo ("Didn't send · Open").
    func show(_ message: String, actionTitle: String, kind: Item.Kind = .success, action: @escaping () -> Void) {
        if kind == .error { errorCount += 1 }
        show(message, kind: kind, duration: Self.single, commit: nil, undo: action, actionTitle: actionTitle)
    }

    private func show(
        _ message: String, kind: Item.Kind, duration: Duration, commit: (() -> Void)?, undo: (() -> Void)?,
        actionTitle: String = "Undo"
    ) {
        finishWindow()
        undoAction = undo
        commitAction = commit
        let item = Item(message: message, hasUndo: undo != nil, kind: kind, actionTitle: actionTitle)
        current = item
        AccessibilityNotification.Announcement(undo == nil ? message : "\(message). \(actionTitle) available.").post()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, self?.current?.id == item.id else { return }
            self?.dismiss()
        }
    }

    /// Bulk actions keep the toast up longer.
    func showBulk(_ message: String, undo: (() -> Void)? = nil) {
        show(message, duration: Self.bulk, undo: undo)
    }

    func signalSuccess() {
        successCount += 1
    }

    func signalError() {
        errorCount += 1
    }

    func performUndo() {
        let action = undoAction
        undoAction = nil
        commitAction = nil
        dismiss()
        action?()
    }

    /// Ends the undo window; the action stays done. Also called when the app goes to the background (C13).
    func dismiss() {
        finishWindow()
        current = nil
    }

    private func finishWindow() {
        dismissTask?.cancel()
        let commit = commitAction
        undoAction = nil
        commitAction = nil
        commit?()
    }
}

/// Settings stored in UserDefaults via @AppStorage.
enum Prefs {
    static let showShelf = "showShelf"
    static let shelfLayout = "shelfLayout"
    /// When the app last went to the background: "New since you looked" counts mail after it.
    static let lastLooked = "lastLooked"
    /// Unsubscribed senders and their email counts (`Quieted`).
    static let quieted = "quieted"
    static let seenWidgets = "seenWidgets"
    static let notifications = "notifications"
    static let aiSorting = "aiSorting"
    static let cloudAsk = "cloudAsk"
    static let dropNudge = "dropNudge"
    static let swipeLeft = "swipeLeft"
    static let swipeRight = "swipeRight"
    static let swipeLeftShort = "swipeLeftShort"
    static let swipeLeftShort2 = "swipeLeftShort2"
    static let swipeRightShort = "swipeRightShort"
}

enum NotificationLevel: String, CaseIterable, Identifiable {
    case all, priority, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All new mail"
        case .priority: "Priority only"
        case .off: "Off"
        }
    }
}

enum DropNudge: String, CaseIterable, Identifiable {
    case six = "6", seven = "7", eight = "8", nine = "9", off
    var id: String { rawValue }
    var title: String { self == .off ? "Off" : "\(rawValue) AM" }
}
