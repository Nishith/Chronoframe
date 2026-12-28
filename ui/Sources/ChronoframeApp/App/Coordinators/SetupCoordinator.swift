import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif

@MainActor
final class SetupCoordinator {
    private let preferencesStore: PreferencesStore
    private let setupStore: SetupStore
    private let historyStore: HistoryStore
    private let folderAccessService: any FolderAccessServicing
    private let profilesRepository: any ProfilesRepositorying
    private let droppedItemStager: DroppedItemStager
    private let bookmarkPathResolver: BookmarkPathResolver
    private let navigate: @MainActor (AppRoute) -> Void
    private let setTransientErrorMessage: @MainActor (String?) -> Void
    private let isRunActive: @MainActor () -> Bool
    /// The staging directory this coordinator built for the current folder
    /// list, so it can be removed when the list is rebuilt or shrinks.
    private var stagingDirectory: URL?
    /// Saved folders that can't be reached (an unmounted drive, or the Trash).
    /// They are kept in the saved list, never inferred missing, written back
    /// after every edit of the visible list, and listed in Setup, where each
    /// blocks preview and copy until it is back or removed.
    private var unreachableSavedItems: [FolderBookmark] = [] {
        didSet {
            overlappingPaths.formIntersection(unreachableSavedItems.map(\.path))
            publishUnreachableSources()
        }
    }
    /// Those of them that are there but overlap the destination: they are
    /// described as that, and reported once.
    private var overlappingPaths: Set<String> = [] {
        didSet { publishUnreachableSources() }
    }
    private static let sourceItemKeyPrefix = "manual.sourceItem."
    /// Which of the given paths are on disk, asked off the main actor: a share
    /// whose server is asleep can take a long time to answer. Tests replace it
    /// to control when the answer arrives.
    var sourcePresenceProbe: @Sendable ([String]) async -> Set<String> = { paths in
        await Task.detached(priority: .userInitiated) {
            Set(paths.filter { FileManager.default.fileExists(atPath: $0) })
        }.value
    }
    /// The checks asked for and the newest one applied, so a slow answer never
    /// overrides a later one.
    private var probeCount = 0
    private var appliedProbe = 0
    /// The folder-list edit in flight. Each edit waits for it, so it reads the
    /// list only after the previous edit has been applied and saved.
    private var listEditTail: Task<Void, Never>?

    init(
        preferencesStore: PreferencesStore,
        setupStore: SetupStore,
        historyStore: HistoryStore,
        folderAccessService: any FolderAccessServicing,
        profilesRepository: any ProfilesRepositorying,
        droppedItemStager: DroppedItemStager,
        bookmarkPathResolver: BookmarkPathResolver,
        navigate: @escaping @MainActor (AppRoute) -> Void,
        setTransientErrorMessage: @escaping @MainActor (String?) -> Void,
        isRunActive: @escaping @MainActor () -> Bool = { false }
    ) {
        self.preferencesStore = preferencesStore
        self.setupStore = setupStore
        self.historyStore = historyStore
        self.folderAccessService = folderAccessService
        self.profilesRepository = profilesRepository
        self.droppedItemStager = droppedItemStager
        self.bookmarkPathResolver = bookmarkPathResolver
        self.navigate = navigate
        self.setTransientErrorMessage = setTransientErrorMessage
        self.isRunActive = isRunActive
    }

    private func canMutateSetupDuringSession() -> Bool {
        !isRunActive()
    }

    func bootstrap(restoreBookmarks: Bool = true) {
        droppedItemStager.cleanupAllStagingDirectories()
        if restoreBookmarks {
            bookmarkPathResolver.restoreManualPaths(into: setupStore, mounting: .never)
            restoreSourceItems(mounting: .never)
        }
        refreshProfiles()
        if restoreBookmarks, let activeProfile = setupStore.activeProfile {
            bookmarkPathResolver.restoreProfilePaths(named: activeProfile.name, into: setupStore, mounting: .never)
        }
        reloadHistory(destinationRoot: setupStore.destinationPath)
    }

    /// Records the destination synchronously (so the UI reflects it at once)
    /// and offloads the run-history disk scan so a slow/network destination
    /// can't freeze the main thread.
    private func reloadHistory(destinationRoot: String) {
        historyStore.setDestinationRoot(destinationRoot)
        let store = historyStore
        Task { await store.loadEntries() }
    }

    func chooseSourceFolder() async {
        guard canMutateSetupDuringSession() else { return }
        let startingPath = droppedItemStager.isStagingPath(setupStore.sourcePath) ? nil : setupStore.sourcePath
        let chosen = folderAccessService.chooseFolders(
            startingAt: startingPath,
            prompt: "Add Folders"
        )
        guard !chosen.isEmpty else {
            return
        }

        await addSourceItems(chosen)
    }

    /// Guided setup's single-folder choice. The panel opens at `directory` (nil: the default start); a
    /// chosen folder goes through the same validation and bookmark path as every other source and becomes
    /// the one source folder. True only when that folder is now the source.
    func chooseSourceFolder(openingAt directory: URL?) async -> Bool {
        guard canMutateSetupDuringSession() else { return false }
        let prompt = "Choose This Folder"
        let chosen: URL?
        if let directory {
            chosen = folderAccessService.chooseFolder(openingAt: directory, prompt: prompt)
        } else {
            chosen = folderAccessService.chooseFolder(startingAt: nil, prompt: prompt)
        }
        guard let chosen else {
            return false
        }

        await selectSourceFolder(chosen)
        let items = setupStore.sourceItems
        return items.count == 1
            && items[0].resolvingSymlinksInPath().path == chosen.resolvingSymlinksInPath().path
    }

    func addSourceItems(_ urls: [URL]) async {
        _ = await addSourceItemsReportingApplied(urls)
    }

    /// Returns true when the new list was applied. A rejected item is reported
    /// and skipped; the rest are still added. Adding while a profile is active
    /// leaves profile mode, but only once the list was applied, so a failed add
    /// doesn't leave the store half-switched.
    private func addSourceItemsReportingApplied(_ urls: [URL]) async -> Bool {
        guard !urls.isEmpty, canMutateSetupDuringSession() else { return false }
        return await serializedListEdit { await self.addSourceItemsNow(urls) }
    }

    private func addSourceItemsNow(_ urls: [URL]) async -> Bool {
        guard canMutateSetupDuringSession() else { return false }
        // Set aside a folder that has gone before the list is saved again.
        await recheckSourceReachabilityNow()

        // Hold security-scoped access across validation, the staging manifest
        // and bookmark creation, then release on return. (Open-panel URLs are
        // already granted via Powerbox, so this is a harmless no-op for them.)
        var accessed: [URL] = []
        defer { for url in accessed { url.stopAccessingSecurityScopedResource() } }

        let leavingProfile = setupStore.usingProfile
        let before = currentSourceItemList()
        var list = before
        var rejections: [String] = []
        for url in urls {
            if url.startAccessingSecurityScopedResource() { accessed.append(url) }

            // A loose file is staged rather than chosen as a folder, so only
            // folders go through folder validation; `list.add` still refuses a
            // path that is not on disk.
            if !Self.isExistingFile(url), let message = await validationMessage(for: url, role: .source) {
                rejections.append(message)
                continue
            }
            do {
                try list.add(url, destinationPath: setupStore.destinationPath)
            } catch {
                rejections.append(error.localizedDescription)
            }
        }
        if !rejections.isEmpty {
            var seen = Set<String>()
            let distinct = rejections.filter { seen.insert($0).inserted }
            setTransientErrorMessage(distinct.joined(separator: "\n"))
        }

        // Leaving a profile applies the list even when it equals the profile's
        // own folder, as long as nothing was rejected.
        guard list != before || (leavingProfile && rejections.isEmpty) else { return false }
        if leavingProfile {
            adoptProfileDestination()
        }
        let applied = await applySourceItems(list)
        if applied {
            if leavingProfile {
                setupStore.clearProfileSelection()
            }
            preferencesStore.lastSelectedProfileName = ""
        }
        return applied
    }

    private static func isExistingFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    func removeSourceItem(_ url: URL) async {
        guard canMutateSetupDuringSession() else { return }
        await serializedListEdit {
            guard self.canMutateSetupDuringSession() else { return }
            await self.recheckSourceReachabilityNow()
            // The folder whose row was clicked may just have been found gone.
            if !self.setupStore.usingProfile,
               self.unreachableSavedItems.contains(where: { $0.path == url.path }) {
                self.forgetUnreachable(paths: [url.path])
                self.removeSavedSourceEntry(atPath: url.path)
                return
            }
            let before = self.shownSourceItemList()
            var list = before
            list.remove(url)
            guard list != before else { return }
            let leavingProfile = self.setupStore.usingProfile
            if leavingProfile {
                self.adoptProfileDestination()
            }
            if await self.applySourceItems(list), leavingProfile {
                self.setupStore.clearProfileSelection()
                self.preferencesStore.lastSelectedProfileName = ""
            }
        }
    }

    /// Runs one folder-list edit after the previous one has finished. Without
    /// this, two edits started together (two quick remove clicks) both read the
    /// list from before either applied, and the later write brings back a
    /// folder the user removed.
    private func serializedListEdit<T: Sendable>(_ edit: @escaping @MainActor () async -> T) async -> T {
        let previous = listEditTail
        let task = Task { @MainActor in
            await previous?.value
            return await edit()
        }
        listEditTail = Task { @MainActor in _ = await task.value }
        return await task.value
    }

    /// Runs `replace`, which swaps the whole folder list from outside Setup
    /// (History's "Use Again"), after any list edit in flight has finished, so
    /// a suspended add or remove cannot write its stale list over it. A profile
    /// that `replace` leaves keeps the destination Setup shows, as add/remove do.
    func replaceSourceList(_ replace: @escaping @MainActor () -> Void) async {
        await serializedListEdit {
            self.adoptProfileDestination()
            replace()
        }
    }

    /// Editing the list while a profile is active leaves profile mode. The
    /// destination Setup shows becomes the manual destination, so a run, which
    /// no longer reads the profile's keys, and a relaunch both reach the folder
    /// still shown. A manual bookmark that already describes it (a destination
    /// chosen while the profile was active) is kept; otherwise the profile's
    /// bookmark is copied when it describes it. Runs before the list is
    /// applied: applying re-retains scope from the manual bookmarks and drops
    /// the profile's.
    private func adoptProfileDestination() {
        let name = setupStore.selectedProfileName
        let path = setupStore.destinationPath
        guard setupStore.usingProfile, !name.isEmpty, !path.isEmpty else { return }
        preferencesStore.lastManualDestinationPath = path
        let manualKey = bookmarkPathResolver.bookmarkKey(for: .destination, profileName: nil)
        let profileKey = bookmarkPathResolver.bookmarkKey(for: .destination, profileName: name)
        if preferencesStore.bookmark(for: manualKey)?.path == path {
            return
        }
        if let bookmark = preferencesStore.bookmark(for: profileKey), bookmark.path == path {
            preferencesStore.storeBookmark(FolderBookmark(key: manualKey, path: bookmark.path, data: bookmark.data))
        } else {
            // No bookmark describes the shown folder (a profile with paths
            // only): an older manual bookmark would restore a different
            // folder at launch than the one shown.
            preferencesStore.removeBookmark(for: manualKey)
        }
    }

    /// Symmetric to `adoptProfileDestination`: choosing a manual destination
    /// while a profile is active leaves profile mode while preserving the
    /// profile's source folder and bookmark as the manual source.
    private func adoptProfileSource() async {
        let name = setupStore.selectedProfileName
        let path = setupStore.sourcePath
        guard setupStore.usingProfile, !name.isEmpty else { return }
        guard !path.isEmpty, !droppedItemStager.isStagingPath(path) else {
            return
        }
        preferencesStore.lastManualSourcePath = path
        let manualKey = bookmarkPathResolver.bookmarkKey(for: .source, profileName: nil)
        let profileKey = bookmarkPathResolver.bookmarkKey(for: .source, profileName: name)
        if preferencesStore.bookmark(for: manualKey)?.path != path {
            if let bookmark = preferencesStore.bookmark(for: profileKey), bookmark.path == path {
                preferencesStore.storeBookmark(FolderBookmark(key: manualKey, path: bookmark.path, data: bookmark.data))
            } else {
                preferencesStore.removeBookmark(for: manualKey)
            }
        }
        await bookmarkPathResolver.persistSourceItemBookmarks(for: [])
        preferencesStore.manualSourceItemPaths = [path]
        unreachableSavedItems = []
        let sourceURL = URL(fileURLWithPath: path)
        setupStore.sourceURL = sourceURL
        setupStore.setSourceItems([sourceURL])
    }

    func selectSourceFolder(_ url: URL) async {
        guard canMutateSetupDuringSession() else { return }
        await serializedListEdit { await self.selectSourceFolderNow(url) }
    }

    private func selectSourceFolderNow(_ url: URL) async {
        guard canMutateSetupDuringSession() else { return }
        // Hold security-scoped access across the off-main validation and
        // bookmark creation below, then release on return. (Open-panel URLs are
        // already granted via Powerbox, so this is a harmless no-op for them.)
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        if let message = await validationMessage(for: url, role: .source) {
            setTransientErrorMessage(message)
            return
        }

        var list = SourceItemList()
        do {
            try list.add(url, destinationPath: setupStore.destinationPath)
        } catch {
            setTransientErrorMessage(error.localizedDescription)
            return
        }

        let leavingProfile = setupStore.usingProfile
        if leavingProfile {
            adoptProfileDestination()
        }
        // An explicit replacement: it also ends the saved list's unreachable entries.
        unreachableSavedItems = []
        let applied = await applySourceItems(list)
        if applied {
            if leavingProfile {
                setupStore.clearProfileSelection()
            }
            preferencesStore.lastSelectedProfileName = ""
        }
    }

    /// Drops the saved list's unreachable entries after the list was replaced
    /// outside this coordinator (a folder chosen from History), as an explicit
    /// replacement here does.
    func forgetUnreachableSavedItems() {
        unreachableSavedItems = []
    }

    /// The folder list as the user sees it. With a profile active the list is
    /// seeded from the profile's own folder (what Setup shows), never from the
    /// manual state the profile hides. After a relaunch with one plain folder
    /// the store's list is empty, so that remembered folder seeds it; otherwise
    /// adding a second folder would silently drop the first.
    private func currentSourceItemList() -> SourceItemList {
        var list = SourceItemList()
        if setupStore.usingProfile {
            let path = setupStore.sourcePath
            if !path.isEmpty, !droppedItemStager.isStagingPath(path) {
                try? list.add(URL(fileURLWithPath: path), destinationPath: "")
            }
            return list
        }
        if !setupStore.sourceItems.isEmpty {
            return SourceItemList(items: setupStore.sourceItems)
        }
        let remembered = preferencesStore.lastManualSourcePath
        // A saved list of other folders means the last plain folder was replaced.
        let saved = preferencesStore.manualSourceItemPaths
        if !remembered.isEmpty, !droppedItemStager.isStagingPath(remembered),
           saved.isEmpty || saved == [remembered] {
            try? list.add(URL(fileURLWithPath: remembered), destinationPath: "")
        }
        return list
    }

    /// The list a remove button acts on: `currentSourceItemList()`, or the one
    /// plain folder still shown when it can't be reached. Adding a folder checks
    /// that it is on disk, which would make an unreachable one impossible to
    /// remove (chronoframe-planning#85).
    private func shownSourceItemList() -> SourceItemList {
        let list = currentSourceItemList()
        let path = setupStore.sourcePath
        guard list.items.isEmpty, !path.isEmpty, !droppedItemStager.isStagingPath(path) else { return list }
        return SourceItemList(items: [URL(fileURLWithPath: path)])
    }

    /// `persist: false` is for rebuilding the list at launch from what is
    /// already saved: it stages and shows the list but writes no bookmarks or
    /// paths, so entries that could not be reached this session stay saved.
    @discardableResult
    private func applySourceItems(_ list: SourceItemList, persist: Bool = true) async -> Bool {
        let items = list.items
        let previousStagingDirectory = stagingDirectory

        if items.isEmpty {
            removeStagingDirectory(previousStagingDirectory)
            setupStore.sourcePath = ""
            setupStore.sourceURL = nil
            setupStore.clearDroppedSource()
            if persist {
                preferencesStore.lastManualSourcePath = ""
                bookmarkPathResolver.removeBookmark(for: .source, profileName: nil)
                // Unreachable folders are listed with their own remove button,
                // so removing the last reachable one leaves them saved.
                await persistSavedList([])
            }
        } else if !list.needsStaging {
            let url = items[0]
            removeStagingDirectory(previousStagingDirectory)
            setupStore.sourcePath = url.path
            setupStore.sourceURL = url
            setupStore.clearDroppedSource()
            if persist {
                // A folder chosen again is no longer unreachable.
                forgetUnreachable(paths: [url.path])
                preferencesStore.lastManualSourcePath = url.path
                await bookmarkPathResolver.persistBookmark(for: url, role: .source, profileName: nil)
                if unreachableSavedItems.isEmpty {
                    await bookmarkPathResolver.persistSourceItemBookmarks(for: [])
                    preferencesStore.manualSourceItemPaths = [url.path]
                } else {
                    await persistSavedList(items)
                }
            }
        } else {
            let staged: StagedDrop
            do {
                staged = try droppedItemStager.stage(urls: items)
            } catch {
                setTransientErrorMessage(UserFacingErrorMessage.message(for: error, context: .droppedItems))
                return false
            }
            removeStagingDirectory(previousStagingDirectory)
            stagingDirectory = staged.sourceDirectory
            setupStore.sourcePath = staged.sourceDirectory.path
            setupStore.sourceURL = staged.sourceDirectory
            setupStore.droppedSourceLabel = SourceItemList.summaryLabel(count: items.count)
            setupStore.droppedSourceItemCount = items.count
            if persist {
                forgetUnreachable(paths: Set(items.map(\.path)))
                // The saved list, not `lastManualSourcePath` (which never holds
                // a staging path), is what launch restores for a staged list.
                await persistSavedList(items)
            }
        }

        setupStore.setSourceItems(items)
        return true
    }

    /// Saves the visible items and then the unreachable entries after them.
    private func persistSavedList(_ items: [URL]) async {
        await bookmarkPathResolver.persistSourceItemBookmarks(for: items)
        var paths = items.map(\.path)
        var moved: [FolderBookmark] = []
        for bookmark in unreachableSavedItems {
            let key = bookmarkPathResolver.sourceItemBookmarkKey(index: paths.count)
            let entry = FolderBookmark(key: key, path: bookmark.path, data: bookmark.data)
            preferencesStore.storeBookmark(entry)
            moved.append(entry)
            paths.append(bookmark.path)
        }
        // A bookmark refreshed when the folder returns is saved under its
        // entry's key, so the entry must carry the key it has now.
        unreachableSavedItems = moved
        preferencesStore.manualSourceItemPaths = paths
    }

    /// Removes a staging directory this coordinator created. Anything outside
    /// the staging root is left alone.
    private func removeStagingDirectory(_ url: URL?) {
        if let url {
            droppedItemStager.cleanup(stagingDirectory: url)
        }
        let current = setupStore.sourceURL
        if let current, droppedItemStager.isStagingPath(current.path) {
            droppedItemStager.cleanup(stagingDirectory: current)
        }
        stagingDirectory = nil
    }

    /// Rebuilds the saved folder list at launch (staging is wiped on every
    /// launch) or after a profile is cleared. Items that do not resolve this
    /// session (an unmounted drive, a deleted file) are skipped but stay in the
    /// saved list; resolving never deletes a bookmark. The list that was last
    /// chosen wins over the older single folder, even when it holds one item.
    private func restoreSourceItems(mounting: BookmarkMounting = .allowed) {
        let resolved = resolveSavedSourceItems(mounting: mounting)
        let saved = resolved + savedFoldersWithoutBookmark(besides: resolved)
        unreachableSavedItems = saved.filter { $0.url == nil }.map(\.bookmark)
        guard !saved.isEmpty else {
            listUnreachablePlainFolder(mounting: mounting)
            return
        }

        let reachable: [FoundSourceFolder] = saved.compactMap { item in
            item.url.map { (bookmark: item.bookmark, url: $0) }
        }
        guard !reachable.isEmpty else {
            // Nothing reachable: do not fall back to an older folder the user replaced.
            if !setupStore.usingProfile, !setupStore.usingDroppedSource {
                setupStore.sourcePath = ""
                setupStore.sourceURL = nil
            }
            clearStaleSourceItems()
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.serializedListEdit { await self.applyRestoredSourceItems(reachable) }
        }
    }

    private func applyRestoredSourceItems(_ reachable: [FoundSourceFolder]) async {
        // Bail unless the manual view is still current: a selected
        // profile owns the source (D-CLP-21), and a different list
        // applied since must not be overwritten.
        guard !setupStore.usingProfile else { return }
        var accessed: [URL] = []
        defer { for url in accessed { url.stopAccessingSecurityScopedResource() } }
        for folder in reachable where folder.url.startAccessingSecurityScopedResource() {
            accessed.append(folder.url)
        }
        var list = SourceItemList()
        let (rejected, overlapping) = admit(reachable, into: &list)
        if !setupStore.sourceItems.isEmpty,
           setupStore.sourceItems != list.items || setupStore.usingDroppedSource {
            // A stale list must not outlive the folder a run will use;
            // a newer staged list (or a profile) is left as it is.
            clearStaleSourceItems()
            return
        }
        unreachableSavedItems += rejected
        overlappingPaths = overlapping
        if !(await applySourceItems(list, persist: false)) {
            // Nothing could be shown: no folder may drop out of both lists.
            unreachableSavedItems += reachable.map(\.bookmark).filter { !rejected.contains($0) }
        }
    }

    private typealias FoundSourceFolder = (bookmark: FolderBookmark, url: URL)

    /// Adds saved folders that are on disk to `list`, and returns those that
    /// can't join it: they stay listed rather than vanish. One inside a listed
    /// folder is dropped, since the parent covers it. An overlap with the
    /// destination is reported when it is new.
    private func admit(
        _ folders: [FoundSourceFolder],
        into list: inout SourceItemList
    ) -> (rejected: [FolderBookmark], overlapping: Set<String>) {
        var rejected: [FolderBookmark] = []
        var overlapping: Set<String> = []
        var messages: [String] = []
        for folder in folders {
            do {
                try list.add(folder.url, destinationPath: setupStore.destinationPath)
            } catch SourceItemListError.insideListed {
                continue
            } catch SourceItemListError.overlapsDestination(let name) {
                rejected.append(folder.bookmark)
                overlapping.insert(folder.bookmark.path)
                if !overlappingPaths.contains(folder.bookmark.path) {
                    messages.append(SourceItemListError.overlapsDestination(name: name).localizedDescription)
                }
            } catch {
                // It went away again; its row says so.
                rejected.append(folder.bookmark)
            }
        }
        if !messages.isEmpty {
            setTransientErrorMessage(messages.joined(separator: "\n"))
        }
        return (rejected, overlapping)
    }

    private struct SavedSourceItem {
        let bookmark: FolderBookmark
        /// Nil when the bookmark did not resolve this time.
        let url: URL?
    }

    /// Resolves the saved folder list in index order without removing anything:
    /// a bookmark that does not resolve is reported, not deleted (an
    /// inaccessible folder is not a missing one).
    private func resolveSavedSourceItems(mounting: BookmarkMounting) -> [SavedSourceItem] {
        let prefix = Self.sourceItemKeyPrefix
        let keys = preferencesStore.bookmarkKeys(withPrefix: prefix)
            .compactMap { key -> (index: Int, key: String)? in
                Int(key.dropFirst(prefix.count)).map { ($0, key) }
            }
            .sorted { $0.index < $1.index }
            .map(\.key)
        return keys.compactMap { key in
            guard let bookmark = preferencesStore.bookmark(for: key) else { return nil }
            return resolveSavedSourceItem(bookmark, mounting: mounting)
        }
    }

    /// Listed folders that have no saved bookmark (writing one failed). They
    /// can't be opened, so they are listed as unreachable, never left out.
    private func savedFoldersWithoutBookmark(besides saved: [SavedSourceItem]) -> [SavedSourceItem] {
        let paths = preferencesStore.manualSourceItemPaths
        // One path and no list entry is the plain folder, saved on its own.
        guard !saved.isEmpty || paths.count > 1 else { return [] }
        let covered = Set(saved.map(\.bookmark.path))
        return paths.enumerated()
            .filter { !covered.contains($0.element) }
            .map { index, path in
                let key = bookmarkPathResolver.sourceItemBookmarkKey(index: index)
                return SavedSourceItem(bookmark: FolderBookmark(key: key, path: path, data: Data()), url: nil)
            }
    }

    /// Resolves one saved folder, recording whether it is now in the Trash.
    private func resolveSavedSourceItem(
        _ bookmark: FolderBookmark,
        mounting: BookmarkMounting,
        present: Set<String> = []
    ) -> SavedSourceItem {
        // An entry without bookmark data has nothing to resolve.
        let resolved = bookmark.data.isEmpty
            ? nil
            : folderAccessService.resolveBookmark(bookmark, mounting: mounting)
        if let resolved, bookmarkPathResolver.noteIfMovedToTrash(resolved.url, savedAt: bookmark) {
            return SavedSourceItem(bookmark: bookmark, url: nil)
        }
        bookmarkPathResolver.forgetTrashed(path: bookmark.path)
        // A folder that isn't on disk is listed, never silently left out.
        guard let resolved,
              present.contains(resolved.url.path) || FileManager.default.fileExists(atPath: resolved.url.path)
        else {
            return SavedSourceItem(bookmark: bookmark, url: nil)
        }
        if let refreshed = resolved.refreshedBookmark {
            preferencesStore.storeBookmark(refreshed)
            // The saved path list follows, so the old path isn't taken for
            // a folder without a bookmark.
            preferencesStore.manualSourceItemPaths = preferencesStore.manualSourceItemPaths
                .map { $0 == bookmark.path ? refreshed.path : $0 }
        }
        return SavedSourceItem(bookmark: resolved.refreshedBookmark ?? bookmark, url: resolved.url)
    }

    /// One plain folder is saved on its own, not in the list. When it can't be
    /// reached it is listed like any other (chronoframe-planning#127).
    private func listUnreachablePlainFolder(mounting: BookmarkMounting) {
        let path = preferencesStore.lastManualSourcePath
        let listed = preferencesStore.manualSourceItemPaths
        guard !setupStore.usingProfile, !setupStore.usingDroppedSource,
              !path.isEmpty, !droppedItemStager.isStagingPath(path),
              listed.isEmpty || listed == [path],
              !FileManager.default.fileExists(atPath: path) else { return }
        let key = bookmarkPathResolver.bookmarkKey(for: .source, profileName: nil)
        let bookmark = preferencesStore.bookmark(for: key)
        // A bookmark that still resolves follows a folder that was only moved.
        if let bookmark, folderAccessService.resolveBookmark(bookmark, mounting: mounting) != nil { return }
        unreachableSavedItems = [bookmark ?? FolderBookmark(key: key, path: path, data: Data())]
        setupStore.sourcePath = ""
        setupStore.sourceURL = nil
        clearStaleSourceItems()
    }

    private func publishUnreachableSources() {
        setupStore.setUnreachableSources(unreachableSavedItems.map { bookmark in
            UnreachableSourceFolder(
                path: bookmark.path,
                isInTrash: bookmarkPathResolver.trashedFolderPaths.contains(bookmark.path),
                overlapsDestination: overlappingPaths.contains(bookmark.path)
            )
        })
    }

    private func forgetUnreachable(paths: Set<String>) {
        guard unreachableSavedItems.contains(where: { paths.contains($0.path) }) else { return }
        for path in paths { bookmarkPathResolver.forgetTrashed(path: path) }
        unreachableSavedItems.removeAll { paths.contains($0.path) }
    }

    /// The remove button of a folder that can't be reached. It edits the saved
    /// list directly, so it never depends on the visible list having been
    /// rebuilt yet.
    func removeUnreachableSource(atPath path: String) async {
        guard canMutateSetupDuringSession() else { return }
        await serializedListEdit {
            guard self.canMutateSetupDuringSession(),
                  self.unreachableSavedItems.contains(where: { $0.path == path }) else { return }
            self.forgetUnreachable(paths: [path])
            self.removeSavedSourceEntry(atPath: path)
        }
    }

    private func removeSavedSourceEntry(atPath path: String) {
        let keys = bookmarkPathResolver.sourceItemKeysInIndexOrder()
        let stored = keys.compactMap { preferencesStore.bookmark(for: $0) }.filter { $0.path != path }
        // An unreachable entry may have no stored bookmark yet; it is saved now.
        let remaining = stored + unreachableSavedItems.filter { entry in
            entry.path != path && !stored.contains { $0.path == entry.path }
        }
        for key in keys {
            preferencesStore.removeBookmark(for: key)
        }
        let renumbered = remaining.enumerated().map { index, bookmark in
            let key = bookmarkPathResolver.sourceItemBookmarkKey(index: index)
            return FolderBookmark(key: key, path: bookmark.path, data: bookmark.data)
        }
        for bookmark in renumbered {
            preferencesStore.storeBookmark(bookmark)
        }
        unreachableSavedItems = unreachableSavedItems.map { entry in
            renumbered.first { $0.path == entry.path } ?? entry
        }
        preferencesStore.manualSourceItemPaths = preferencesStore.manualSourceItemPaths.filter { $0 != path }
        // The single-folder keys may still name it, or an older folder the list replaced.
        if preferencesStore.lastManualSourcePath == path || preferencesStore.manualSourceItemPaths.isEmpty {
            preferencesStore.lastManualSourcePath = ""
            bookmarkPathResolver.removeBookmark(for: .source, profileName: nil)
        }
    }

    /// Looks again at every listed folder: one that is back (a drive plugged in,
    /// a folder put back from the Trash) joins the list, and one that has gone
    /// is listed as unreachable. Only what is shown changes; the saved list
    /// already holds them all. Never mounts a share.
    ///
    /// The disk is asked before the list is touched, so a slow answer holds up
    /// neither the window nor other edits. `stillWanted` is asked when it arrives.
    func recheckSourceReachability(onlyIf stillWanted: @escaping @MainActor () -> Bool = { true }) async {
        guard canMutateSetupDuringSession(), !setupStore.usingProfile else { return }
        await listEditTail?.value
        let presence = await probeSources()
        await serializedListEdit {
            guard stillWanted() else { return }
            await self.applySourceReachability(presence)
        }
    }

    /// The recheck an add or remove makes from inside its own edit.
    private func recheckSourceReachabilityNow() async {
        guard canMutateSetupDuringSession(), !setupStore.usingProfile else { return }
        await applySourceReachability(await probeSources())
    }

    private struct SourcePresence {
        let order: Int
        let asked: Set<String>
        let present: Set<String>
    }

    private func probeSources() async -> SourcePresence {
        probeCount += 1
        let order = probeCount
        let paths = setupStore.sourceItems.map(\.path) + unreachableSavedItems.map(\.path)
        let present = await sourcePresenceProbe(paths)
        return SourcePresence(order: order, asked: Set(paths), present: present)
    }

    /// Applies an answer to the list as it is now. A folder removed since is not
    /// brought back, and one added since is left as it is.
    private func applySourceReachability(_ presence: SourcePresence) async {
        guard canMutateSetupDuringSession(), !setupStore.usingProfile,
              presence.order > appliedProbe else { return }
        appliedProbe = presence.order
        let listed = setupStore.sourceItems
        let lost = listed.filter { presence.asked.contains($0.path) && !presence.present.contains($0.path) }

        let lostBookmarks = lost.map { savedBookmark(forPath: $0.path) }
        let notAsked = unreachableSavedItems.filter { !presence.asked.contains($0.path) }
        let notAskedOverlapping = overlappingPaths.intersection(notAsked.map(\.path))
        var stillUnreachable = notAsked
        var found: [FoundSourceFolder] = []
        // A listed folder that was only moved or renamed is followed, as at launch.
        for bookmark in unreachableSavedItems.filter({ presence.asked.contains($0.path) }) + lostBookmarks {
            if let url = resolveSavedSourceItem(bookmark, mounting: .never, present: presence.present).url {
                found.append((bookmark, url))
            } else {
                stillUnreachable.append(bookmark)
            }
        }

        guard !found.isEmpty || !lost.isEmpty else {
            // The reason a folder is unreachable can change while it stays so.
            overlappingPaths = notAskedOverlapping
            publishUnreachableSources()
            return
        }

        var accessed: [URL] = []
        defer { for url in accessed { url.stopAccessingSecurityScopedResource() } }
        var list = SourceItemList(items: listed.filter { !lost.contains($0) })
        for folder in found where folder.url.startAccessingSecurityScopedResource() {
            accessed.append(folder.url)
        }
        let admission = admit(found, into: &list)
        stillUnreachable += admission.rejected
        // Rebuilding an unchanged list would stage it afresh and drop a
        // finished preview.
        let changed = list.items != listed
        var applied = true
        if changed {
            applied = await applySourceItems(list, persist: false)
        }
        // If the list can't be rebuilt, no folder may drop out of both lists.
        if applied {
            unreachableSavedItems = stillUnreachable
        } else {
            unreachableSavedItems += lostBookmarks
        }
        overlappingPaths = admission.overlapping.union(notAskedOverlapping)
        if changed {
            bookmarkPathResolver.retainManualScopedAccess(mounting: .never)
        }
    }

    /// The saved authorization for a listed folder: its list entry, or the
    /// single-folder bookmark.
    private func savedBookmark(forPath path: String) -> FolderBookmark {
        let manualKey = bookmarkPathResolver.bookmarkKey(for: .source, profileName: nil)
        return savedSourceBookmark(forPath: path)
            ?? FolderBookmark(key: manualKey, path: path, data: Data())
    }

    private func savedSourceBookmark(forPath path: String, profileNames: [String] = []) -> FolderBookmark? {
        let manualKey = bookmarkPathResolver.bookmarkKey(for: .source, profileName: nil)
        let profileKeys = profileNames.filter { !$0.isEmpty }
            .map { bookmarkPathResolver.bookmarkKey(for: .source, profileName: $0) }
        let keys = bookmarkPathResolver.sourceItemKeysInIndexOrder() + [manualKey] + profileKeys
        return keys.lazy.compactMap { self.preferencesStore.bookmark(for: $0) }.first { $0.path == path }
    }

    private func clearStaleSourceItems() {
        if !setupStore.usingProfile, !setupStore.usingDroppedSource {
            setupStore.setSourceItems([])
        }
    }

    /// Runs the blocking filesystem validation off the main actor and returns
    /// a user-facing message when the folder is unusable, or nil when valid.
    private func validationMessage(for url: URL, role: FolderRole) async -> String? {
        let service = folderAccessService
        return await Task.detached(priority: .userInitiated) { () -> String? in
            do {
                try service.validateFolder(url, role: role)
                return nil
            } catch {
                return UserFacingErrorMessage.message(for: error, context: .setup)
            }
        }.value
    }

    func applyDrop(urls: [URL]) async {
        guard !urls.isEmpty, canMutateSetupDuringSession() else { return }

        // Adding leaves profile mode only once the drop has been applied, so a
        // failed drop doesn't leave the store half-switched, and the window
        // only changes when the drop changed something.
        if await addSourceItemsReportingApplied(urls) {
            navigate(.organize(.setup))
        }
    }

    func chooseDestinationFolder() async {
        guard canMutateSetupDuringSession() else { return }
        guard let url = folderAccessService.chooseDestinationFolder(
            startingAt: setupStore.destinationPath,
            prompt: "Choose Destination Folder"
        ) else {
            return
        }

        await selectDestinationFolder(url)
    }

    func selectDestinationFolder(_ url: URL) async {
        guard canMutateSetupDuringSession() else { return }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        if let message = await validationMessage(for: url, role: .destination) {
            setTransientErrorMessage(message)
            return
        }

        // Check the folders the run would use. While a profile is active the
        // store's list is the hidden manual one, not what Setup shows.
        let sources = setupStore.usingProfile ? currentSourceItemList() : SourceItemList(items: setupStore.sourceItems)
        if let conflict = sources.firstConflict(withDestination: url.path) {
            setTransientErrorMessage(conflict.localizedDescription)
            return
        }

        let leavingProfile = setupStore.usingProfile
        if leavingProfile {
            await adoptProfileSource()
            setupStore.clearProfileSelection()
        }
        setupStore.destinationPath = url.path
        preferencesStore.lastManualDestinationPath = url.path
        preferencesStore.lastSelectedProfileName = ""
        await bookmarkPathResolver.persistBookmark(for: url, role: .destination, profileName: nil)
        // A folder set aside for overlapping the old destination may fit now.
        if !overlappingPaths.isEmpty {
            await recheckSourceReachability()
        }
        // Scope is still held here, so the destination scan can read it.
        await historyStore.refresh(destinationRoot: url.path)
    }

    func useProfile(named name: String) {
        guard canMutateSetupDuringSession() else { return }
        setupStore.selectProfile(named: name)
        preferencesStore.lastSelectedProfileName = setupStore.selectedProfileName

        if let activeProfile = setupStore.activeProfile {
            bookmarkPathResolver.restoreProfilePaths(named: activeProfile.name, into: setupStore)
            reloadHistory(destinationRoot: setupStore.destinationPath)
        } else if !setupStore.usingProfile {
            reloadHistory(destinationRoot: setupStore.destinationPath)
        }
    }

    func clearSelectedProfile() {
        guard canMutateSetupDuringSession() else { return }
        setupStore.clearProfileSelection()
        preferencesStore.lastSelectedProfileName = ""
        bookmarkPathResolver.restoreManualPaths(into: setupStore)
        // The list a profile hid is rebuilt from the saved list, which is the
        // truth; a partly reachable one must not be mistaken for a newer list.
        setupStore.setSourceItems([])
        restoreSourceItems()
        reloadHistory(destinationRoot: setupStore.destinationPath)
    }

    func refreshProfiles() {
        do {
            let profiles = try profilesRepository.loadProfiles()
            setupStore.updateProfiles(profiles)
            if setupStore.usingProfile {
                setupStore.selectProfile(named: setupStore.selectedProfileName)
            }
        } catch {
            setTransientErrorMessage(UserFacingErrorMessage.message(for: error, context: .profiles))
        }
    }

    func saveCurrentPathsAsProfile() {
        guard canMutateSetupDuringSession() else { return }
        let name = setupStore.newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            setTransientErrorMessage(String(localized: "Enter a profile name before saving.", bundle: .module))
            return
        }

        // A folder that can't be reached is part of the list too: saving a
        // profile without it would drop it and clear the block.
        guard setupStore.sourceItems.count + setupStore.blockingUnreachableSources.count <= 1 else {
            setTransientErrorMessage(String(localized: "A saved profile holds one folder. Keep this list as it is (Chronoframe remembers it), or remove the extra folders to save a profile.", bundle: .module))
            return
        }

        guard !setupStore.sourcePath.isEmpty, !setupStore.destinationPath.isEmpty else {
            setTransientErrorMessage(String(localized: "Choose both a source and destination before saving a profile.", bundle: .module))
            return
        }

        let profile = Profile(
            name: name,
            sourcePath: setupStore.sourcePath,
            destinationPath: setupStore.destinationPath
        )

        do {
            try profilesRepository.save(profile: profile)

            let manualDestinationKey = bookmarkPathResolver.bookmarkKey(for: .destination, profileName: nil)
            let profileSourceKey = bookmarkPathResolver.bookmarkKey(for: .source, profileName: name)
            let profileDestinationKey = bookmarkPathResolver.bookmarkKey(for: .destination, profileName: name)

            // Only a bookmark of this very folder: selecting the profile
            // follows its bookmark, wherever that leads.
            if let sourceBookmark = savedSourceBookmark(
                forPath: profile.sourcePath,
                profileNames: [setupStore.selectedProfileName, name]
            ) {
                preferencesStore.storeBookmark(
                    FolderBookmark(key: profileSourceKey, path: sourceBookmark.path, data: sourceBookmark.data)
                )
            } else {
                preferencesStore.removeBookmark(for: profileSourceKey)
            }

            if let destinationBookmark = preferencesStore.bookmark(for: manualDestinationKey) {
                preferencesStore.storeBookmark(
                    FolderBookmark(key: profileDestinationKey, path: destinationBookmark.path, data: destinationBookmark.data)
                )
            }

            setupStore.newProfileName = ""
            refreshProfiles()
            useProfile(named: name)
        } catch {
            setTransientErrorMessage(UserFacingErrorMessage.message(for: error, context: .profiles))
        }
    }

    func overwriteProfile(named name: String) {
        setupStore.newProfileName = name
        saveCurrentPathsAsProfile()
    }

    func deleteProfile(named name: String) {
        guard canMutateSetupDuringSession() else { return }
        do {
            try profilesRepository.deleteProfile(named: name)
            bookmarkPathResolver.removeBookmark(for: .source, profileName: name)
            bookmarkPathResolver.removeBookmark(for: .destination, profileName: name)
            if setupStore.selectedProfileName == name {
                clearSelectedProfile()
            }
            refreshProfiles()
        } catch {
            setTransientErrorMessage(UserFacingErrorMessage.message(for: error, context: .profiles))
        }
    }
}
