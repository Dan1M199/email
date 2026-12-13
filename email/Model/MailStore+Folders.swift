import Foundation

/// Folders, favorites and the open folder's mail (C2.2). Live data comes from the backend through
/// `SyncEngine`; previews build a plausible folder list from the mock mail.
@MainActor
extension MailStore {

    // MARK: - Folder lists

    /// What the switcher lists for a scope. All mail lists the roles only, each combining every
    /// account (counts summed); an account lists its roles, then its own labels as a tree.
    func folderList(for scope: MailboxScope) -> [FolderInfo] {
        switch scope {
        case let .account(id):
            return folders[id] ?? FolderRole.allCases.map { FolderInfo(ref: .role($0), path: $0.title, parentID: nil) }
        case .all:
            return FolderRole.allCases.map { role in
                let perAccount = connectedAccounts.compactMap { folders[$0.id]?.first { $0.ref == .role(role) } }
                func sum(_ value: (FolderInfo) -> Int?) -> Int? {
                    let values = perAccount.compactMap(value)
                    return values.isEmpty ? nil : values.reduce(0, +)
                }
                return FolderInfo(ref: .role(role), path: role.title, parentID: nil, unread: sum(\.unread), total: sum(\.total))
            }
        }
    }

    /// The folder's live count for its row. Inbox and Snoozed use the mail on the phone, so they move
    /// the moment you archive or snooze; the rest come from the provider's counts.
    func count(of folder: FolderInfo, in scope: MailboxScope) -> Int? {
        switch folder.ref {
        case .inbox:
            let unread = unreadCount(for: scope)
            return unread > 0 ? unread : nil
        case .role(.snoozed):
            let snoozed = snoozedMails.filter { scope == .all || scope.accountID == $0.accountID }.count
            return snoozed > 0 ? snoozed : nil
        default:
            return folder.count
        }
    }

    /// Fetches folder lists (every account for All mail) older than `maxAge`. Keeps what it had if offline.
    func loadFolders(for scope: MailboxScope, maxAge: TimeInterval = 0) async {
        let now = Date.now
        let ids = (scope.accountID.map { [$0] } ?? connectedAccounts.map(\.id)).filter { id in
            folders[id] == nil || foldersFetchedAt[id].map { now.timeIntervalSince($0) >= maxAge } ?? true
        }
        guard !ids.isEmpty else { return }
        for id in ids { foldersFetchedAt[id] = now }
        guard let sync else {
            for id in ids where folders[id] == nil { folders[id] = previewFolders(accountID: id) }
            return
        }
        await withTaskGroup(of: (String, Result<[FolderInfo], Error>).self) { group in
            for id in ids {
                group.addTask { @MainActor in
                    do { return (id, .success(try await sync.folders(accountID: id))) } catch { return (id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                switch result {
                case let .success(list):
                    folders[id] = list
                    folderErrors[id] = nil
                case let .failure(error):
                    foldersFetchedAt[id] = nil
                    folderErrors[id] = (error as? APIError)?.kind == .needsReauth
                        ? "Sign in again to see folders"
                        : "Couldn't load folders"
                }
            }
        }
    }

    /// The folder's name for a selection ("Sent", "Receipts"), resolving renamed labels.
    func folderName(_ folder: FolderRef, in scope: MailboxScope) -> String {
        guard let id = folder.labelID, let accountID = scope.accountID else { return folder.name }
        return folders[accountID]?.first { $0.ref.labelID == id }?.name ?? folder.name
    }

    // MARK: - The open folder

    /// Shows the selected folder: at once from this session's cache, then fresh from the server.
    /// Inbox and Snoozed are already on the phone, so there's nothing to fetch.
    func openFeed() async {
        let selection = mailbox
        guard !selection.isLocal else { return }
        let key = selection.key
        if feedKey != key {
            feedKey = key
            let cached = feedCache[key]
            feedMails = cached?.mails ?? []
            feedCursor = cached?.cursor
        }
        await reloadFeed()
    }

    /// First page again (pull to refresh, retry).
    func reloadFeed() async {
        let selection = mailbox
        guard !selection.isLocal else { return }
        let key = selection.key
        // Rows already on screen (cache) stay put while fresh ones load: no skeleton, no flash.
        if feedMails.isEmpty { feedPhase = .loading }
        do {
            let page = try await fetchPage(selection, cursor: nil)
            guard feedKey == key else { return }
            feedMails = page.mails
            feedCursor = page.cursor
            feedPhase = .loaded
            feedCache[key] = (page.mails, page.cursor)
        } catch is CancellationError {
            if feedKey == key { feedPhase = .idle }
        } catch {
            guard feedKey == key else { return }
            feedPhase = .failed(Self.message(for: error, folder: folderName(selection.folder, in: selection.scope)))
        }
    }

    /// Prefetch before the tap (C11): a finger landed on a folder in the switcher, so its first page
    /// starts loading now and is usually there by the time the panel has folded away.
    func prefetchFeed(_ selection: MailboxSelection) {
        guard !selection.isLocal, feedCache[selection.key] == nil, !feedPrefetches.contains(selection.key) else { return }
        feedPrefetches.insert(selection.key)
        Task {
            defer { feedPrefetches.remove(selection.key) }
            guard let page = try? await fetchPage(selection, cursor: nil) else { return }
            // A load the folder started itself wins; this only fills an empty slot.
            if feedCache[selection.key] == nil { feedCache[selection.key] = (page.mails, page.cursor) }
            if feedKey == selection.key, feedMails.isEmpty {
                feedMails = page.mails
                feedCursor = page.cursor
                feedPhase = .loaded
            }
        }
    }

    /// The next page, when the list nears its end.
    func loadMoreFeed() async {
        let selection = mailbox
        let key = selection.key
        guard !selection.isLocal, feedKey == key, let cursor = feedCursor, feedPhase == .loaded else { return }
        feedPhase = .loading
        do {
            let page = try await fetchPage(selection, cursor: cursor)
            guard feedKey == key else { return }
            let known = Set(feedMails.map(\.id))
            feedMails += page.mails.filter { !known.contains($0.id) }
            feedCursor = page.cursor
            feedPhase = .loaded
            feedCache[key] = (feedMails, page.cursor)
        } catch {
            guard feedKey == key else { return }
            // The rows already shown stay; the footer offers Try again.
            feedPhase = .failed(Self.message(for: error, folder: folderName(selection.folder, in: selection.scope)))
        }
    }

    private func fetchPage(_ selection: MailboxSelection, cursor: String?) async throws -> (mails: [Mail], cursor: String?) {
        if let sync { return try await sync.folderPage(selection, cursor: cursor) }
        // Preview data: starred = pinned; other folders have nothing in the mock bundle.
        try await Task.sleep(for: .milliseconds(300))
        let mails = selection.folder == .role(.starred) ? inboxMails.filter(\.isPinned) : []
        return (mails, nil)
    }

    private static func message(for error: Error, folder: String) -> String {
        switch (error as? APIError)?.kind {
        case .offline: "You're offline. \(folder) loads when you're back."
        case .unreachable: "Can't reach the server. \(folder) loads when it answers."
        case .needsReauth: "Sign in to this account again to see \(folder)."
        default: "Couldn't load \(folder)."
        }
    }

    // MARK: - Favorites

    func isFavorite(_ folder: FolderRef, in scope: MailboxScope) -> Bool {
        favorites.contains { $0.scope == scope && $0.folder == folder }
    }

    func toggleFavorite(_ folder: FolderRef, in scope: MailboxScope) {
        if isFavorite(folder, in: scope) {
            favorites.removeAll { $0.scope == scope && $0.folder == folder }
        } else {
            favorites.append(FavoriteFolder(scope: scope, folder: folder))
        }
    }

    /// Favorites shown under a scope's row, in the order they were added. Inbox never needs one.
    func favorites(for scope: MailboxScope) -> [FavoriteFolder] {
        favorites.filter { $0.scope == scope && $0.folder != .inbox }
    }

    // MARK: - Labels (folder actions)

    /// Creates a label (inside `parent` when given). Returns an error message, or nil on success.
    func createLabel(_ name: String, in accountID: String, parent: FolderInfo? = nil) async -> String? {
        await editFolders(accountID) { sync in
            try await sync.createFolder(accountID: accountID, name: name, parentID: parent?.ref.labelID)
        } preview: { list in
            let path = parent.map { "\($0.path)/\(name)" } ?? name
            list.append(FolderInfo(ref: .label(id: path, name: name), path: path, parentID: parent?.ref.labelID))
        }
    }

    func renameLabel(_ folder: FolderInfo, to name: String, in accountID: String) async -> String? {
        guard let labelID = folder.ref.labelID else { return nil }
        let error = await editFolders(accountID) { sync in
            try await sync.renameFolder(accountID: accountID, labelID: labelID, name: name)
        } preview: { list in
            if let index = list.firstIndex(where: { $0.ref == folder.ref }) {
                let parentPath = folder.path.split(separator: "/").dropLast().joined(separator: "/")
                let path = parentPath.isEmpty ? name : "\(parentPath)/\(name)"
                list[index] = FolderInfo(ref: .label(id: labelID, name: name), path: path, parentID: folder.parentID, unread: folder.unread, total: folder.total)
            }
        }
        if error == nil { relabel(labelID, in: accountID) }
        return error
    }

    func deleteLabel(_ folder: FolderInfo, in accountID: String) async -> String? {
        guard let labelID = folder.ref.labelID else { return nil }
        let error = await editFolders(accountID) { sync in
            try await sync.deleteFolder(accountID: accountID, labelID: labelID)
        } preview: { list in
            list.removeAll { $0.ref == folder.ref }
        }
        if error == nil {
            favorites.removeAll { $0.scope == .account(accountID) && $0.folder.labelID == labelID }
            if mailbox.scope == .account(accountID), mailbox.folder.labelID == labelID {
                mailbox = MailboxSelection(scope: .account(accountID))
            }
        }
        return error
    }

    /// After a rename, favorites and the open selection carry the label's new name.
    private func relabel(_ labelID: String, in accountID: String) {
        guard let name = folders[accountID]?.first(where: { $0.ref.labelID == labelID })?.name else { return }
        let renamed = FolderRef.label(id: labelID, name: name)
        favorites = favorites.map { favorite in
            favorite.scope == .account(accountID) && favorite.folder.labelID == labelID
                ? FavoriteFolder(scope: favorite.scope, folder: renamed)
                : favorite
        }
        if mailbox.scope == .account(accountID), mailbox.folder.labelID == labelID {
            mailbox.folder = renamed
        }
    }

    private func editFolders(
        _ accountID: String,
        live: (SyncEngine) async throws -> [FolderInfo],
        preview: (inout [FolderInfo]) -> Void
    ) async -> String? {
        // Optimistic (C11): the change shows at once; the server's list replaces it when it answers,
        // and a failure puts the old list back.
        let before = folders[accountID]
        var list = before ?? previewFolders(accountID: accountID)
        preview(&list)
        folders[accountID] = list.nested()
        guard let sync else { return nil }
        do {
            folders[accountID] = try await live(sync)
            return nil
        } catch let error as APIError {
            folders[accountID] = before
            if case .server(409) = error.kind { return "A label with that name already exists." }
            return error.message
        } catch {
            folders[accountID] = before
            return error.localizedDescription
        }
    }

    // MARK: - Preview data

    /// Mock folders: real counts for Inbox and Snoozed, plausible ones elsewhere, a few labels.
    private func previewFolders(accountID: String) -> [FolderInfo] {
        let roles = FolderRole.allCases.map { role in
            FolderInfo(
                ref: .role(role), path: role.title, parentID: nil,
                unread: role == .junk ? 3 : role == .starred ? 1 : nil,
                total: role == .drafts ? 2 : nil
            )
        }
        let labels = ["Receipts", "Travel", "Work", "Work/Clients"].map { path in
            let parent = path.contains("/") ? String(path.split(separator: "/").first!) : nil
            return FolderInfo(
                ref: .label(id: "\(accountID)-\(path)", name: String(path.split(separator: "/").last!)),
                path: path, parentID: parent.map { "\(accountID)-\($0)" }
            )
        }
        return (roles + labels).nested()
    }
}
