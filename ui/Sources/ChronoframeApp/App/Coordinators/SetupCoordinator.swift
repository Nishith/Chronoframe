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
    private let isImportPending: @MainActor () -> Bool
    /// The staging directory this coordinator built for the current folder
    /// list, so it can be removed when the list is rebuilt or shrinks.
    private var stagingDirectory: URL?
    /// The person's own source folders, in order: the only in-memory form of
    /// them, one folder or several (chronoframe-planning#127). Each is listed
    /// (part of a run) or blocking it; one leaves only when the person removes
    /// or replaces it, or a listed folder comes to cover it. `SetupStore` shows
    /// this list and `records` saves it; nothing else writes either.
    private var sources: [SavedSource] = [] {
        didSet { publishUnreachableSources() }
    }
    private lazy var records = SavedSourceRecords(
        preferencesStore: preferencesStore,
        resolver: bookmarkPathResolver,
        folderAccessService: folderAccessService,
        isStagingPath: { [droppedItemStager] in droppedItemStager.isStagingPath($0) }
    )
    /// Whether a path is on disk, asked off the main actor: a share whose
    /// server is asleep can take a long time to answer. Tests replace it to
    /// control when the answer arrives.
    var sourcePresenceProbe: @Sendable (String) async -> Bool = { path in
        await SourcePresenceCheck.shared.exists(path)
    }
    /// A path with no answer after this long counts as one that can't be reached.
    var sourceProbeTimeout: Duration = .seconds(4)
    /// The checks asked for and the newest one applied, so a slow answer never
    /// overrides a later one.
    private var probeCount = 0
    private var appliedProbe = 0
    /// Paths whose answer is overdue and still awaited.
    private var overduePaths: Set<String> = []
    /// The folder-list edit in flight. Each edit waits for it, so it reads the
    /// list only after the previous edit has been applied and saved.
    private var listEditTail: Task<Void, Never>?
    /// Counts the times the person picked or left a profile. An edit still
    /// waiting its turn was asked for what Setup showed before that.
    private var profileChoices = 0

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
        isRunActive: @escaping @MainActor () -> Bool = { false },
        isImportPending: @escaping @MainActor () -> Bool = { false }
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
        self.isImportPending = isImportPending
    }

    private func canMutateSetupDuringSession() -> Bool {
        !isRunActive()
    }

    /// `canMutateSetupDuringSession`, saying so when not: for a change the
    /// person asked for and a run has since overtaken.
    private func canStillEdit() -> Bool {
        guard canMutateSetupDuringSession() else {
            setTransientErrorMessage(String(localized: "That change wasn't made because a copy or preview is running.", bundle: .module))
            return false
        }
        return true
    }

    func bootstrap(restoreBookmarks: Bool = true) {
        droppedItemStager.cleanupAllStagingDirectories()
        if restoreBookmarks {
            bookmarkPathResolver.restoreManualPaths(into: setupStore, mounting: .never)
        }
        loadProfiles()
        if restoreBookmarks {
            if let activeProfile = setupStore.activeProfile {
                bookmarkPathResolver.restoreProfilePaths(named: activeProfile.name, into: setupStore, mounting: .never)
            } else if !setupStore.usingProfile {
                restoreSources(mounting: .never)
            }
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
        let choice = profileChoices
        return await serializedListEdit {
            guard choice == self.profileChoices else { return false }
            return await self.addSourceItemsNow(urls, choice: choice)
        }
    }

    private func addSourceItemsNow(_ urls: [URL], choice: Int) async -> Bool {
        guard canStillEdit() else { return false }
        // The profile Setup shows now ("" for none): the edit is for that one.
        let profile = setupStore.selectedProfileName
        // Set aside a folder that has gone before the list is saved again.
        await recheckSourcesNow()
        guard choice == profileChoices, setupStore.selectedProfileName == profile, canStillEdit() else { return false }

        // Hold security-scoped access across validation, the staging manifest
        // and bookmark creation, then release on return. (Open-panel URLs are
        // already granted via Powerbox, so this is a harmless no-op for them.)
        var accessed: [URL] = []
        defer { for url in accessed { url.stopAccessingSecurityScopedResource() } }

        let leavingProfile = !profile.isEmpty
        let before = leavingProfile ? await profileSources() : sources
        var next = before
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
            // Whether it may join; `settle` decides what it then covers.
            var list = SourceItemList(items: next.compactMap(\.listedURL))
            let added = url.resolvingSymlinksInPath().standardizedFileURL
            do {
                try list.add(url, destinationPath: setupStore.destinationPath)
            } catch SourceItemListError.insideListed where Self.isSkipped(added, inside: list.items) {
                // Not covered: reading the listed folder never reaches it.
                // `settle` keeps it and says so.
            } catch {
                rejections.append(error.localizedDescription)
                continue
            }
            let made = await records.makeBookmark(for: added)
            let bookmark = made
                ?? records.storedBookmark(forPath: added.path)
                ?? FolderBookmark(key: "", path: added.path, data: Data())
            var source = SavedSource(
                bookmark: FolderBookmark(key: bookmark.key, path: added.path, data: bookmark.data),
                state: .listed(added, isFile: false)
            )
            // A folder chosen again replaces its entry, listed or not.
            if let index = next.firstIndex(where: { $0.path == added.path }) {
                source.id = next[index].id
                next[index] = source
            } else {
                next.append(source)
            }
        }
        if !rejections.isEmpty {
            var seen = Set<String>()
            let distinct = rejections.filter { seen.insert($0).inserted }
            setTransientErrorMessage(distinct.joined(separator: "\n"))
        }

        // Leaving a profile applies the list even when it equals the profile's
        // own folder, as long as nothing was rejected.
        let changed = Self.savedContent(next) != Self.savedContent(before)
            || (leavingProfile && rejections.isEmpty)
        guard changed || next != before, canStillEdit() else { return false }
        guard leavingProfile else {
            return commit(next, from: profile)
        }
        guard changed else { return false }
        adoptProfileDestination(from: profile)
        return commit(next, from: profile)
    }

    /// Whether `url` is in one of `folders` where reading that folder never looks.
    private static func isSkipped(_ url: URL, inside folders: [URL]) -> Bool {
        guard let parent = folders.first(where: { url.path.hasPrefix($0.path + "/") }) else { return false }
        return !SavedSourceDisk.reading(parent, reaches: url)
    }

    private static func isExistingFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    func removeSourceItem(_ url: URL) async {
        guard canMutateSetupDuringSession() else { return }
        let choice = profileChoices
        await serializedListEdit {
            guard choice == self.profileChoices, self.canStillEdit() else { return }
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            if self.setupStore.usingProfile {
                let profile = self.setupStore.selectedProfileName
                let before = await self.profileSources()
                let next = before.filter { $0.path != path && $0.path != url.path }
                guard next != before, self.canStillEdit() else { return }
                self.adoptProfileDestination(from: profile)
                self.commit(next, from: profile)
                return
            }
            // By identity: the recheck may find the folder gone or moved.
            let clicked = self.sources.first { $0.path == path || $0.path == url.path }?.id
            await self.recheckSourcesNow()
            guard let clicked else { return }
            self.removeSource(withID: clicked)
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

    /// History's "Use as source again": the folder at `path` replaces the list,
    /// after any list edit in flight. It is looked up like a saved folder, so
    /// one that can't be opened is listed as such.
    func replaceSources(withPath path: String) async {
        let choice = profileChoices
        await serializedListEdit {
            guard self.canMutateSetupDuringSession(), choice == self.profileChoices else { return }
            let profile = self.setupStore.selectedProfileName
            let url = URL(fileURLWithPath: path)
            var bookmark = self.records.storedBookmark(forPath: path)
            if bookmark == nil {
                bookmark = await self.records.makeBookmark(for: url)
            }
            var source = SavedSource(
                bookmark: bookmark ?? FolderBookmark(key: "", path: path, data: Data()),
                state: .unreachable
            )
            let answer = await self.ask(about: path)
            guard self.canMutateSetupDuringSession() else { return }
            if let isThere = answer {
                source = self.lookUp(source, mounting: .allowed, isThere: isThere)
            }
            self.adoptProfileDestination(from: profile)
            self.commit([source], from: profile)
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
    private func adoptProfileDestination(from name: String) {
        let path = setupStore.destinationPath
        guard !name.isEmpty, setupStore.selectedProfileName == name, !path.isEmpty else { return }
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
    /// Expects `setupStore.destinationPath` to already hold the new destination
    /// when settling so sources are checked against it rather than the old one.
    private func adoptProfileSource(from profile: String, newDestinationPath: String) async -> Bool {
        let next = await profileSources()
        guard canMutateSetupDuringSession(), setupStore.selectedProfileName == profile else { return false }
        setupStore.destinationPath = newDestinationPath
        if next.isEmpty {
            // A profile with no folder of its own brings the manual list back.
            setupStore.clearProfileSelection()
            restoreSources(mounting: .never, recordTrashed: false)
            return true
        }
        return commit(next, from: profile)
    }

    /// The folder Setup shows while a profile is active, as a list to edit.
    private func profileSources() async -> [SavedSource] {
        let path = setupStore.sourcePath
        guard !path.isEmpty, !droppedItemStager.isStagingPath(path) else { return [] }
        let url = URL(fileURLWithPath: path)
        let profileKey = bookmarkPathResolver.bookmarkKey(for: .source, profileName: setupStore.selectedProfileName)
        var bookmark = records.storedBookmark(forPath: path, preferring: [profileKey])
        if bookmark == nil {
            bookmark = await records.makeBookmark(for: url)
        }
        let source = SavedSource(
            bookmark: bookmark ?? FolderBookmark(key: "", path: path, data: Data()),
            state: .unreachable
        )
        guard let isThere = await ask(about: path) else { return [source] }
        return [lookUp(source, mounting: .never, isThere: isThere)]
    }

    func selectSourceFolder(_ url: URL) async {
        guard canMutateSetupDuringSession() else { return }
        let choice = profileChoices
        await serializedListEdit {
            guard choice == self.profileChoices else { return }
            await self.selectSourceFolderNow(url)
        }
    }

    private func selectSourceFolderNow(_ url: URL) async {
        guard canMutateSetupDuringSession() else { return }
        let profile = setupStore.selectedProfileName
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
        let chosen = list.items[0]
        let made = await records.makeBookmark(for: chosen)
        let bookmark = made
            ?? records.storedBookmark(forPath: chosen.path)
            ?? FolderBookmark(key: "", path: chosen.path, data: Data())

        guard canMutateSetupDuringSession() else { return }
        adoptProfileDestination(from: profile)
        // An explicit replacement: it also ends the list's unreachable entries.
        let source = SavedSource(
            bookmark: FolderBookmark(key: bookmark.key, path: chosen.path, data: bookmark.data),
            state: .listed(chosen, isFile: false)
        )
        commit([source], from: profile)
    }

    // MARK: - The one list

    /// What is saved about each entry, whatever the order.
    private static func savedContent(_ sources: [SavedSource]) -> [String] {
        sources.map { "\($0.path)\u{0}\($0.bookmark.data.base64EncodedString())" }.sorted()
    }

    /// The one way to change the list after launch: decides what may run, shows
    /// it, then saves it. False when nothing was changed. `profile` is the one
    /// selected when the edit began ("" for none); committing leaves it.
    @discardableResult
    private func commit(_ next: [SavedSource], from profile: String) -> Bool {
        // Asked here, after every wait an edit made: a run may have started, or
        // another profile (or none) may be selected, whose folders Setup now
        // shows.
        guard canStillEdit(), setupStore.selectedProfileName == profile else { return false }
        let accessed = Self.startAccessingListedURLs(in: next)
        defer { for url in accessed { url.stopAccessingSecurityScopedResource() } }
        let settled = settle(next)
        guard show(settled) else { return false }
        if !profile.isEmpty {
            setupStore.clearProfileSelection()
            preferencesStore.lastSelectedProfileName = ""
        }
        for gone in sources where !settled.contains(where: { $0.path == gone.path }) {
            bookmarkPathResolver.forgetTrashed(path: gone.path)
        }
        sources = records.save(announcingFollowed(settled))
        retainSourceAccess()
        return true
    }

    /// Applies what a look at the disk found (launch, or a later check). Nothing
    /// is written unless the saved content changed (including removals made by
    /// `settle`).
    private func apply(_ looked: [SavedSource], over before: [String]) {
        guard canMutateSetupDuringSession() else { return }
        let accessed = Self.startAccessingListedURLs(in: looked)
        defer { for url in accessed { url.stopAccessingSecurityScopedResource() } }
        var settled = settle(looked)
        if !show(settled) {
            // Nothing could be shown: no folder may drop out of the list.
            settled = looked.map { source in
                var source = source
                if source.listedURL != nil { source.state = .unreachable }
                return source
            }
            _ = show(settled)
        }
        if Self.savedContent(settled) == before {
            sources = settled
        } else {
            sources = records.save(announcingFollowed(settled))
        }
        retainSourceAccess()
    }

    /// Opens security-scoped access on every `.listed` URL so `settle` and `show`
    /// can inspect and stage them in the App Sandbox before `retainSourceAccess`
    /// installs the session lease.
    private static func startAccessingListedURLs(in sources: [SavedSource]) -> [URL] {
        var accessed: [URL] = []
        for source in sources {
            guard let url = source.listedURL else { continue }
            if url.startAccessingSecurityScopedResource() {
                accessed.append(url)
            }
        }
        return accessed
    }

    /// Rebuilds the list from what is saved, at launch (staging is wiped on
    /// every launch) or when a profile is left.
    private func restoreSources(mounting: BookmarkMounting, recordTrashed: Bool = true) {
        let saved = records.load(mounting: mounting)
            .map { SavedSource(bookmark: $0, state: .unreachable) }
        let looked = saved.map { lookUp($0, mounting: mounting, isThere: false, recordTrashed: recordTrashed) }
        apply(looked, over: Self.savedContent(saved))
    }

    /// Looks one entry up: listed when its folder is there and can be opened.
    /// Never deletes anything (an inaccessible folder is not a missing one).
    private func lookUp(
        _ source: SavedSource,
        mounting: BookmarkMounting,
        isThere: Bool,
        recordTrashed: Bool = false
    ) -> SavedSource {
        var next = source
        next.state = .unreachable
        // An entry without bookmark data has nothing to resolve.
        guard !source.bookmark.data.isEmpty else {
            if SavedSourceDisk.canRead(source.path) {
                next.state = .listed(URL(fileURLWithPath: source.path), isFile: false)
            }
            return next
        }
        guard let resolved = folderAccessService.resolveBookmark(source.bookmark, mounting: mounting) else {
            // A local folder that was gone and is back at its path: its old
            // bookmark is dead, and it is usable if the app can still open it.
            if source.wasMissing, !BookmarkPathResolver.shouldPreserveUnresolvedBookmark(source.bookmark),
               SavedSourceDisk.canRead(source.path) {
                next.bookmark.data = Data()
                next.state = .listed(URL(fileURLWithPath: source.path), isFile: false)
                next.wasMissing = false
            } else {
                next.wasMissing = source.wasMissing
                    || !(isThere || FileManager.default.fileExists(atPath: source.path))
            }
            return next
        }
        next.wasMissing = false
        let url = resolved.url
        let movedToTrash = recordTrashed
            ? bookmarkPathResolver.noteIfMovedToTrash(url, savedAt: source.bookmark)
            : BookmarkPathResolver.wasMovedToTrash(url, savedAt: source.bookmark)
        if movedToTrash {
            next.state = .inTrash
            return next
        }
        bookmarkPathResolver.forgetTrashed(path: source.path)
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        guard (isThere && url.path == source.path) || FileManager.default.fileExists(atPath: url.path) else {
            return next
        }
        // A folder that was only moved or renamed is followed.
        next.bookmark = FolderBookmark(
            key: source.bookmark.key,
            path: url.resolvingSymlinksInPath().standardizedFileURL.path,
            data: resolved.refreshedBookmark?.data ?? source.bookmark.data
        )
        next.followedFrom = source.path
        next.state = .listed(url, isFile: false)
        return next
    }

    /// Says which listed folders are being saved at a new place. One that can't be
    /// used there has its own message.
    private func announcingFollowed(_ next: [SavedSource]) -> [SavedSource] {
        next.map { source in
            var source = source
            if let from = source.followedFrom, source.listedURL != nil {
                bookmarkPathResolver.noteIfFollowed(from: from, to: source.path)
            }
            source.followedFrom = nil
            return source
        }
    }

    /// Decides which of the folders that are there may run together, by the
    /// rules of `SourceItemList`: one that overlaps the destination blocks, one
    /// a listed folder covers is dropped, and one a listed folder would skip
    /// blocks. An overlap with the destination is reported when it is new.
    private func settle(_ next: [SavedSource]) -> [SavedSource] {
        let reportedOverlaps = Set(sources.filter { $0.state == .overlapsDestination }.map(\.path))
        // Whether a listed folder skips one is decided again each time: the one
        // that did may have just been removed.
        var settled = next.map { source in
            var source = source
            if case .unread = source.state {
                source.state = .listed(URL(fileURLWithPath: source.path), isFile: false)
            }
            return source
        }
        var list = SourceItemList()
        var messages: [String] = []
        for index in settled.indices {
            guard let url = settled[index].listedURL else { continue }
            do {
                try list.add(url, destinationPath: setupStore.destinationPath)
            } catch SourceItemListError.insideListed {
                continue
            } catch SourceItemListError.overlapsDestination(let name) {
                settled[index].state = .overlapsDestination
                if !reportedOverlaps.contains(settled[index].path) {
                    messages.append(SourceItemListError.overlapsDestination(name: name).localizedDescription)
                }
            } catch {
                // It went away again; its row says so.
                settled[index].state = .unreachable
            }
        }
        var claimed = Set<String>()
        var covered = Set<UUID>()
        for index in settled.indices {
            guard let url = settled[index].listedURL else { continue }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            if let parent = list.items.first(where: { resolved.path.hasPrefix($0.path + "/") }) {
                if SavedSourceDisk.reading(parent, reaches: resolved) {
                    covered.insert(settled[index].id)
                } else {
                    settled[index].state = .unread(inside: parent.lastPathComponent)
                }
            } else if claimed.insert(resolved.path).inserted {
                settled[index].state = .listed(resolved, isFile: SavedSourceDisk.isFile(resolved))
                settled[index].bookmark.path = resolved.path
            } else {
                covered.insert(settled[index].id)
            }
        }
        if !messages.isEmpty {
            setTransientErrorMessage(messages.joined(separator: "\n"))
        }
        return settled.filter { !covered.contains($0.id) }
    }

    /// Shows the listed folders in Setup, staging them when there is more than
    /// one. An unchanged list is left alone: staging it afresh would drop a
    /// finished preview. False when it could not be staged.
    private func show(_ next: [SavedSource]) -> Bool {
        let items = next.compactMap(\.listedURL)
        let files = Set(next.compactMap { source -> URL? in
            guard case let .listed(url, isFile) = source.state, isFile else { return nil }
            return url
        })
        let needsStaging = items.count > 1 || !files.isEmpty
        let isShown = items == setupStore.sourceItems && (needsStaging
            ? stagingDirectory != nil && setupStore.sourcePath == stagingDirectory?.path
            : setupStore.sourcePath == (items.first?.path ?? "") && !setupStore.usingDroppedSource)
        if !isShown {
            if needsStaging {
                let staged: StagedDrop
                do {
                    staged = try droppedItemStager.stage(urls: items)
                } catch {
                    setTransientErrorMessage(UserFacingErrorMessage.message(for: error, context: .droppedItems))
                    return false
                }
                removeStagingDirectory(stagingDirectory)
                stagingDirectory = staged.sourceDirectory
                setupStore.sourcePath = staged.sourceDirectory.path
                setupStore.sourceURL = staged.sourceDirectory
                setupStore.droppedSourceLabel = SourceItemList.summaryLabel(count: items.count)
                setupStore.droppedSourceItemCount = items.count
            } else {
                removeStagingDirectory(stagingDirectory)
                setupStore.sourcePath = items.first?.path ?? ""
                setupStore.sourceURL = items.first
                setupStore.clearDroppedSource()
            }
        }
        setupStore.setSourceItems(items, looseFiles: files)
        return true
    }

    /// Session access to the listed folders and the destination. Never mounts.
    private func retainSourceAccess() {
        bookmarkPathResolver.retainManualScopedAccess(
            sources: sources.filter { $0.listedURL != nil }.map(\.bookmark),
            mounting: .never
        )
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

    private func publishUnreachableSources() {
        setupStore.setUnreachableSources(sources.compactMap { source in
            switch source.state {
            case .listed:
                return nil
            case .unreachable:
                return UnreachableSourceFolder(path: source.path)
            case .inTrash:
                return UnreachableSourceFolder(path: source.path, isInTrash: true)
            case .overlapsDestination:
                return UnreachableSourceFolder(path: source.path, overlapsDestination: true)
            case let .unread(parent):
                return UnreachableSourceFolder(path: source.path, unreadInside: parent)
            }
        })
    }

    /// The remove button of a folder that can't be used.
    func removeUnreachableSource(atPath path: String) async {
        guard canMutateSetupDuringSession() else { return }
        await serializedListEdit {
            guard self.canStillEdit(),
                  let clicked = self.sources.first(where: { $0.path == path && $0.listedURL == nil })?.id
            else { return }
            // Another folder's share may have stopped answering since.
            await self.recheckSourcesNow()
            self.removeSource(withID: clicked)
        }
    }

    private func removeSource(withID id: UUID) {
        guard sources.contains(where: { $0.id == id }) else { return }
        commit(sources.filter { $0.id != id }, from: "")
    }

    // MARK: - Checking the disk

    /// Looks again at every folder on the list: one that is back (a drive
    /// plugged in, a folder put back from the Trash) joins a run, one that has
    /// gone blocks it. Never mounts a share.
    ///
    /// The disk is asked before the list is touched, so a slow answer holds up
    /// neither the window nor other edits. `stillWanted` is asked when it arrives.
    func recheckSourceReachability(
        onlyIf stillWanted: @escaping @MainActor () -> Bool = { true },
        awaitingLateAnswers: Bool = true
    ) async {
        guard canMutateSetupDuringSession(), !setupStore.usingProfile else { return }
        await listEditTail?.value
        let presence = await probeSources(awaitingLateAnswers: awaitingLateAnswers)
        await serializedListEdit {
            guard stillWanted() else { return }
            self.applySourceReachability(presence)
        }
    }

    /// The recheck an add or remove makes from inside its own edit.
    private func recheckSourcesNow() async {
        guard canMutateSetupDuringSession(), !setupStore.usingProfile else { return }
        applySourceReachability(await probeSources())
    }

    private struct SourcePresence {
        let order: Int
        /// The answer for each entry asked about; nil when none came in time.
        let answers: [UUID: Bool?]
    }

    /// Whether `path` is on disk, or nil when no answer comes within the limit.
    private func ask(about path: String, awaitingLateAnswer: Bool = true) async -> Bool? {
        let probe = sourcePresenceProbe
        let pending = Task.detached(priority: .userInitiated) { await probe(path) }
        let answer = await SourcePresenceCheck.answer(within: sourceProbeTimeout) { await pending.value }
        if answer == nil, awaitingLateAnswer {
            recheck(whenAnswered: pending, about: path)
        }
        return answer
    }

    /// A folder that is only slow mustn't stay blocked: once its answer is in,
    /// the folders are looked at once more. That look doesn't wait for late
    /// answers itself, so a share that stays slow isn't asked without end.
    private func recheck(whenAnswered pending: Task<Bool, Never>, about path: String) {
        guard overduePaths.insert(path).inserted else { return }
        Task { @MainActor [weak self] in
            _ = await pending.value
            guard let self else { return }
            self.overduePaths.remove(path)
            guard !self.isImportPending() else { return }
            await self.recheckSourceReachability(
                onlyIf: { [weak self] in self?.isImportPending() == false },
                awaitingLateAnswers: false
            )
        }
    }

    private func probeSources(awaitingLateAnswers: Bool = true) async -> SourcePresence {
        probeCount += 1
        let order = probeCount
        let asked = sources.map { (id: $0.id, path: $0.path) }
        let answers = await withTaskGroup(of: (UUID, Bool?).self) { group in
            for entry in asked {
                group.addTask {
                    (entry.id, await self.ask(about: entry.path, awaitingLateAnswer: awaitingLateAnswers))
                }
            }
            var answers: [UUID: Bool?] = [:]
            for await (id, answer) in group {
                answers.updateValue(answer, forKey: id)
            }
            return answers
        }
        return SourcePresence(order: order, answers: answers)
    }

    /// Applies an answer to the list as it is now. A folder removed since is not
    /// brought back, and one added since is left as it is.
    private func applySourceReachability(_ presence: SourcePresence) {
        guard canMutateSetupDuringSession(), !setupStore.usingProfile,
              presence.order > appliedProbe else { return }
        appliedProbe = presence.order
        let next = sources.map { source -> SavedSource in
            guard let answer = presence.answers[source.id] else { return source }
            guard let isThere = answer else {
                // No answer: the disk must not be touched for it here either.
                var silent = source
                silent.state = .unreachable
                return silent
            }
            if isThere, source.listedURL != nil { return source }
            return lookUp(source, mounting: .never, isThere: isThere)
        }
        guard next != sources else { return }
        apply(next, over: Self.savedContent(sources))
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

    /// The folders Setup shows as the source right now.
    private func listShown() -> SourceItemList {
        guard setupStore.usingProfile else { return SourceItemList(items: setupStore.sourceItems) }
        let path = setupStore.sourcePath
        guard !path.isEmpty, !droppedItemStager.isStagingPath(path) else { return SourceItemList() }
        return SourceItemList(items: [URL(fileURLWithPath: path)])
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
        let choice = profileChoices
        let profile = setupStore.selectedProfileName
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        if let message = await validationMessage(for: url, role: .destination) {
            setTransientErrorMessage(message)
            return
        }

        let applied = await serializedListEdit { () async -> Bool in
            // Check the folders the run would use. While a profile is active the
            // store's list is the hidden manual one, not what Setup shows.
            guard self.canMutateSetupDuringSession(),
                  choice == self.profileChoices,
                  self.setupStore.selectedProfileName == profile
            else { return false }
            if let conflict = self.listShown().firstConflict(withDestination: url.path) {
                self.setTransientErrorMessage(conflict.localizedDescription)
                return false
            }

            if !profile.isEmpty {
                guard await self.adoptProfileSource(from: profile, newDestinationPath: url.path) else { return false }
                self.setupStore.clearProfileSelection()
            } else {
                self.setupStore.destinationPath = url.path
            }
            self.preferencesStore.lastManualDestinationPath = url.path
            self.preferencesStore.lastSelectedProfileName = ""
            await self.bookmarkPathResolver.persistBookmark(for: url, role: .destination, profileName: nil)
            // A folder set aside for overlapping the old destination may fit now.
            if self.sources.contains(where: { $0.state == .overlapsDestination }) {
                await self.recheckSourcesNow()
            }
            return true
        }
        guard applied else { return }
        // Scope is still held here, so the destination scan can read it.
        await historyStore.refresh(destinationRoot: url.path)
    }

    func useProfile(named name: String) {
        guard canMutateSetupDuringSession() else { return }
        profileChoices += 1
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
        profileChoices += 1
        setupStore.clearProfileSelection()
        preferencesStore.lastSelectedProfileName = ""
        restoreManualSetup()
        reloadHistory(destinationRoot: setupStore.destinationPath)
    }

    /// The person's own folders, which a profile hid, rebuilt from what is saved.
    private func restoreManualSetup() {
        bookmarkPathResolver.restoreManualPaths(into: setupStore)
        restoreSources(mounting: .allowed)
    }

    func refreshProfiles() {
        // A profile gone from disk would leave Setup mid-run showing its folder
        // as the person's own.
        guard canMutateSetupDuringSession() else { return }
        let wasUsingProfile = setupStore.usingProfile
        loadProfiles()
        // The selected profile is gone, so Setup shows the person's own folders.
        if wasUsingProfile, !setupStore.usingProfile {
            restoreManualSetup()
        }
    }

    private func loadProfiles() {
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
            let profileKeys = [setupStore.selectedProfileName, name].filter { !$0.isEmpty }
                .map { bookmarkPathResolver.bookmarkKey(for: .source, profileName: $0) }
            if let sourceBookmark = records.storedBookmark(forPath: profile.sourcePath, preferring: profileKeys) {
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
