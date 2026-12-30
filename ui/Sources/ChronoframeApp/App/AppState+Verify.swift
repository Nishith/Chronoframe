import AppKit
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import UniformTypeIdentifiers

// MARK: - Verify
//
// Kept in its own file so `script/check_verify_never_reaches_mirror_or_restore.sh`
// scans every AppState path Verify calls through (INV-33).

extension AppState {
    /// The folder Verify checks, or empty when none has been chosen. Verify has its own
    /// picker (D-GVF-06); the choice is remembered as the `verify.library` bookmark.
    var verifyLibraryPath: String {
        preferencesStore.bookmark(for: Self.verifyBookmarkKey)?.path ?? ""
    }

    /// Whether a scheduled check may run at all: Verify is available and the user
    /// turned the schedule on.
    var verifyScheduledChecksAllowed: Bool {
        GuardianVerifyCapability.isEnabled && preferencesStore.verifyAutoCheckEnabled
    }

    /// The chosen cadence: a week or a month.
    var verifyCheckInterval: TimeInterval {
        TimeInterval(preferencesStore.verifyCheckIntervalSeconds)
    }

    /// `Chronoframe Verify 2026-12-02.csv`
    static func verifyExportDefaultName(for date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return "Chronoframe Verify \(formatter.string(from: date)).csv"
    }

    /// Point the Verify store at the saved folder. Does not read the folder.
    ///
    /// When the bookmark resolves (the folder may have been renamed or moved), the
    /// store follows it. When it doesn't, most often because the drive isn't
    /// connected, the store keeps the saved path: a check then says the folder can't
    /// be opened right now, and the next check resolves the bookmark again.
    /// `mounting: .never` at launch and for scheduled checks; a check the user
    /// starts may mount the drive or share (CF-25).
    func restoreVerifyFolder(mounting: BookmarkMounting = .allowed) {
        guard verifyStore.phase == .idle || verifyStore.phase == .noFolder,
              let bookmark = preferencesStore.bookmark(for: Self.verifyBookmarkKey)
        else { return }
        let url: URL
        let bookmarkResolved: Bool
        // A folder now in the Trash reads as unavailable, not as the folder to check.
        if let resolved = folderAccessService.resolveBookmark(bookmark, mounting: mounting),
           !BookmarkPathResolver.wasMovedToTrash(resolved.url, savedAt: bookmark) {
            if let current = bookmarkPathResolver.followed(resolved, savedAt: bookmark) {
                preferencesStore.storeBookmark(current)
            }
            url = resolved.url
            bookmarkResolved = true
        } else {
            url = URL(fileURLWithPath: bookmark.path, isDirectory: true)
            bookmarkResolved = false
        }
        let didAccess = bookmarkResolved ? url.startAccessingSecurityScopedResource() : false
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        verifyStore.configure(
            libraryIdentity: verifyLibraryIdentity(for: url, savedPath: bookmark.path, bookmarkResolved: bookmarkResolved),
            libraryURL: URL(fileURLWithPath: url.path, isDirectory: true)
        )
    }

    /// A key for the folder itself rather than its path: the stable volume
    /// identifier (UUID or remount URL) and the folder's inode, which survive a
    /// rename or move on the same volume. Returns `nil` when the folder can't be
    /// read or sits on a volume with no stable identifier — never an ephemeral
    /// `device-\(st_dev)` that changes across remounts (CF-44).
    static func verifyFolderKey(
        for url: URL,
        volumeIdentifiers: (URL) -> (uuid: String?, remountURL: URL?) = defaultVerifyVolumeIdentifiers
    ) -> String? {
        var info = stat()
        guard stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        let identifiers = volumeIdentifiers(url)
        if let uuid = identifiers.uuid, !uuid.isEmpty {
            return "\(uuid):\(info.st_ino)"
        }
        if let remount = identifiers.remountURL?.absoluteString, !remount.isEmpty {
            return "remount:\(remount):\(info.st_ino)"
        }
        return nil
    }

    private nonisolated static func defaultVerifyVolumeIdentifiers(for url: URL) -> (uuid: String?, remountURL: URL?) {
        let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLForRemountingKey])
        return (values?.volumeUUIDString, values?.volumeURLForRemounting)
    }

    /// The Verify folder's identity, keyed by the folder itself (`verifyFolderKey`), not
    /// by its path (INV-33: a baseline belongs to the folder it was recorded for).
    ///
    /// - A folder seen before keeps its UUID, through a rename or move, and when it is
    ///   chosen again.
    /// - A folder chosen by the user that was never seen gets a fresh UUID, even at a
    ///   path an earlier folder used: it must not take that folder's baseline.
    /// - On restore, a bookmark that resolved still names the folder the user chose, so
    ///   a folder not yet in the table keeps the saved UUID, or, for one saved before
    ///   UUIDs were stored, adopts the UUID of the path it was saved under (shared with
    ///   Guardian), so its existing record carries over (D-GVF-167). A bookmark that did
    ///   not resolve, with a different folder now under the saved path, is a new folder.
    func verifyLibraryIdentity(for url: URL, savedPath: String?, bookmarkResolved: Bool) -> GuardianLibraryIdentity {
        let defaults = identityDefaults
        var byFolder = defaults.dictionary(forKey: Self.verifyFolderIdentitiesKey) as? [String: String] ?? [:]
        let folderKey = Self.verifyFolderKey(for: url)
        let saved = defaults.string(forKey: Self.verifyLibraryUUIDKey).flatMap { $0.isEmpty ? nil : $0 }

        let uuid: String
        if let folderKey, let known = byFolder[folderKey] {
            uuid = known
        } else if let savedPath, bookmarkResolved || folderKey == nil || byFolder.isEmpty {
            uuid = saved ?? guardianLibraryIdentity(for: savedPath).libraryUUID
        } else {
            uuid = UUID().uuidString
        }
        if let folderKey {
            byFolder[folderKey] = uuid
            defaults.set(byFolder, forKey: Self.verifyFolderIdentitiesKey)
        }
        defaults.set(uuid, forKey: Self.verifyLibraryUUIDKey)
        let volumeID = (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
        return GuardianLibraryIdentity(libraryUUID: uuid, volumeIdentifier: volumeID)
    }

    /// Choose the folder Verify checks, starting at the saved folder, else the Organize
    /// destination. Verify only reads the folder, so it must be readable, not writable.
    func chooseVerifyFolder() async {
        let start = verifyLibraryPath.isEmpty ? guardianLibraryPath : verifyLibraryPath
        guard let url = folderAccessService.chooseFolder(
            startingAt: start,
            prompt: "Choose Folder to Check"
        ) else {
            return
        }
        // A folder holding Chronoframe's own records can never be checked; say so now
        // rather than failing every check later.
        guard !SwiftGuardianVerifyEngine.folderOverlapsAppRecords(url) else {
            transientErrorMessage = GuardianVerifyEngineError.folderContainsAppRecords.errorDescription
            return
        }
        do {
            try folderAccessService.validateFolder(url, role: .source)
            let bookmark = try folderAccessService.makeBookmark(for: url, key: Self.verifyBookmarkKey)
            preferencesStore.storeBookmark(bookmark)
        } catch {
            transientErrorMessage = UserFacingErrorMessage.message(for: error, context: .setup)
            return
        }
        // A folder seen before keeps its record; a new one starts with none, even at a
        // path an earlier folder used.
        let identity = verifyLibraryIdentity(for: url, savedPath: nil, bookmarkResolved: false)
        verifyStore.configure(
            libraryIdentity: identity,
            libraryURL: URL(fileURLWithPath: url.path, isDirectory: true)
        )
    }

    /// Check the folder against its record. The folder's scope is held for the whole
    /// check. The bookmark is resolved again first, so a drive connected since launch
    /// or a renamed folder is picked up.
    func runVerify() async {
        let scope = scopedAccess(forKeys: [Self.verifyBookmarkKey])
        defer { scope?.close() }
        restoreVerifyFolder()
        guard verifyStore.libraryURL != nil else { return }
        await verifyStore.verify(scheduleInterval: verifyCheckInterval)
    }

    func startVerifyTracking() async {
        guard verifyStore.libraryURL != nil else { return }
        let scope = scopedAccess(forKeys: [Self.verifyBookmarkKey])
        defer { scope?.close() }
        await verifyStore.startTracking(scheduleInterval: verifyCheckInterval)
    }

    func markVerifyExpected() async {
        guard verifyStore.libraryURL != nil else { return }
        let scope = scopedAccess(forKeys: [Self.verifyBookmarkKey])
        defer { scope?.close() }
        await verifyStore.markSelectedExpected()
    }

    /// Save the findings as CSV. No library scope is held: the file goes wherever the
    /// user chooses, and the store refuses anywhere inside the checked folder.
    func exportVerifyReport() {
        guard verifyStore.outcome != nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = Self.verifyExportDefaultName()
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        verifyStore.exportCSV(to: url)
    }

    /// One scheduled check when it is due. Does nothing unless Verify is available and
    /// the schedule is on; resolves the saved folder again (a drive connected since
    /// launch is picked up) and holds its scope for the whole check. Returns whether a
    /// check ran.
    @discardableResult
    func runScheduledVerifyTick(now: Date = Date()) async -> Bool {
        guard verifyScheduledChecksAllowed else { return false }
        let scope = scopedAccess(forKeys: [Self.verifyBookmarkKey], mounting: .never)
        defer { scope?.close() }
        restoreVerifyFolder(mounting: .never)
        guard verifyStore.libraryURL != nil else { return false }
        return await verifyStore.runDueCheckIfNeeded(interval: verifyCheckInterval, enabled: true, now: now)
    }

    /// Starts the scheduled checks: one now (catching up a check missed while the app
    /// was closed), one each time the app becomes active, and one every hour while it
    /// runs. Called from the post-launch async hook, never from init.
    func startVerifySchedule() async {
        #if CHRONOFRAME_UI_FIXTURES
        guard ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_SCENARIO"] == nil else { return }
        #endif
        guard verifyTickTask == nil else { return }
        verifyActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.runScheduledVerifyTick()
            }
        }
        verifyTickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                guard !Task.isCancelled else { return }
                await self?.runScheduledVerifyTick()
            }
        }
        await runScheduledVerifyTick()
    }
}
