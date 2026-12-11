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
    func restoreVerifyFolder() {
        guard verifyStore.phase == .idle || verifyStore.phase == .noFolder,
              let bookmark = preferencesStore.bookmark(for: Self.verifyBookmarkKey)
        else { return }
        let url: URL
        if let resolved = folderAccessService.resolveBookmark(bookmark) {
            if let refreshed = resolved.refreshedBookmark {
                preferencesStore.storeBookmark(refreshed)
            }
            url = resolved.url
        } else {
            url = URL(fileURLWithPath: bookmark.path, isDirectory: true)
        }
        verifyStore.configure(
            libraryIdentity: verifyLibraryIdentity(adoptingPath: bookmark.path, currentPath: url.path),
            libraryURL: URL(fileURLWithPath: url.path, isDirectory: true)
        )
    }

    /// The Verify folder's identity. Its UUID is stored on its own, not by path, so
    /// renaming or moving the folder keeps its record. A folder saved before the UUID
    /// was stored adopts the UUID of the path it was saved under (shared with
    /// Guardian), so its existing record carries over.
    func verifyLibraryIdentity(adoptingPath savedPath: String, currentPath: String) -> GuardianLibraryIdentity {
        let defaults = UserDefaults.standard
        let uuid: String
        if let saved = defaults.string(forKey: Self.verifyLibraryUUIDKey), !saved.isEmpty {
            uuid = saved
        } else {
            uuid = guardianLibraryIdentity(for: savedPath).libraryUUID
            defaults.set(uuid, forKey: Self.verifyLibraryUUIDKey)
        }
        let volumeID = (try? URL(fileURLWithPath: currentPath).resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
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
        // A newly chosen folder takes the identity of its path, shared with Guardian.
        let identity = guardianLibraryIdentity(for: url.path)
        UserDefaults.standard.set(identity.libraryUUID, forKey: Self.verifyLibraryUUIDKey)
        verifyStore.configure(
            libraryIdentity: identity,
            libraryURL: URL(fileURLWithPath: url.path, isDirectory: true)
        )
    }

    /// Check the folder against its record. The folder's scope is held for the whole
    /// check. The bookmark is resolved again first, so a drive connected since launch
    /// or a renamed folder is picked up.
    func runVerify() async {
        restoreVerifyFolder()
        guard verifyStore.libraryURL != nil else { return }
        let scope = scopedAccess(forKeys: [Self.verifyBookmarkKey])
        defer { scope?.close() }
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
        restoreVerifyFolder()
        guard verifyStore.libraryURL != nil else { return false }
        let scope = scopedAccess(forKeys: [Self.verifyBookmarkKey])
        defer { scope?.close() }
        return await verifyStore.runDueCheckIfNeeded(interval: verifyCheckInterval, enabled: true, now: now)
    }

    /// Starts the scheduled checks: one now (catching up a check missed while the app
    /// was closed), one each time the app becomes active, and one every hour while it
    /// runs. Called from the post-launch async hook, never from init.
    func startVerifySchedule() async {
        guard ProcessInfo.processInfo.environment["CHRONOFRAME_UI_TEST_SCENARIO"] == nil else { return }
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
