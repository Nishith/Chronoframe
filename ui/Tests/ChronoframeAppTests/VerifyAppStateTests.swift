#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

@MainActor
final class VerifyAppStateTests: XCTestCase {
    private var tempRoot: URL!
    private var touchedDefaultsKeys: [String] = []

    override func setUp() async throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("verify-appstate-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        UserDefaults.standard.removeObject(forKey: AppState.verifyLibraryUUIDKey)
        touchedDefaultsKeys.append(AppState.verifyLibraryUUIDKey)
        UserDefaults.standard.removeObject(forKey: AppState.verifyFolderIdentitiesKey)
        touchedDefaultsKeys.append(AppState.verifyFolderIdentitiesKey)
    }

    override func tearDown() async throws {
        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = nil
        #endif
        for key in touchedDefaultsKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        touchedDefaultsKeys = []
        try? FileManager.default.removeItem(at: tempRoot)
    }

    /// The folder identity keeps its UUID in standard defaults, keyed by path.
    private func trackIdentityKey(for url: URL) {
        touchedDefaultsKeys.append("guardian.libraryUUID." + url.path)
    }

    private func makeFolder(_ name: String) -> URL {
        let url = tempRoot.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        trackIdentityKey(for: url)
        return url
    }

    /// A check made by a test must leave its record in the harness's temporary
    /// directory, never in the real Application Support (#131).
    func testCheckWritesItsRecordUnderTheHarnessDirectory() async throws {
        let harness = AppStateHarness()
        let chosen = makeFolder("isolated")
        try Data("x".utf8).write(to: chosen.appendingPathComponent("a.jpg"))
        harness.folderAccessService.nextChosenFolder = chosen
        let appState = harness.makeAppState(performInitialBootstrap: false)
        await appState.chooseVerifyFolder()

        await appState.runVerify()

        let uuid = try XCTUnwrap(appState.verifyStore.libraryIdentity?.libraryUUID)
        let manifest = harness.guardianStateParent
            .appendingPathComponent(uuid, isDirectory: true)
            .appendingPathComponent("manifest.db")
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifest.path))
    }

    func testVerifyFolderDefaultsToEmptyAndPickerStartsAtDestination() async {
        let harness = AppStateHarness()
        let destination = makeFolder("organized")
        let chosen = makeFolder("archive")
        harness.setupStore.destinationPath = destination.path
        harness.folderAccessService.nextChosenFolder = chosen
        let appState = harness.makeAppState(performInitialBootstrap: false)

        XCTAssertEqual(appState.verifyLibraryPath, "")
        XCTAssertEqual(appState.verifyStore.phase, .noFolder)

        await appState.chooseVerifyFolder()

        XCTAssertEqual(harness.folderAccessService.chooseFolderCalls.count, 1)
        XCTAssertEqual(harness.folderAccessService.chooseFolderCalls.last?.startingAt, destination.path)
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "verify.library")?.path, chosen.path)
        XCTAssertEqual(appState.verifyLibraryPath, chosen.path)
        XCTAssertEqual(appState.verifyStore.libraryURL?.path, chosen.path)
        XCTAssertEqual(appState.verifyStore.phase, .idle)

        // The next time the picker opens, it starts at the saved folder.
        await appState.chooseVerifyFolder()
        XCTAssertEqual(harness.folderAccessService.chooseFolderCalls.last?.startingAt, chosen.path)
    }

    func testChoosingTheSameFolderAgainKeepsItsIdentity() async {
        let harness = AppStateHarness()
        let chosen = makeFolder("stable")
        harness.folderAccessService.nextChosenFolder = chosen
        let appState = harness.makeAppState(performInitialBootstrap: false)

        await appState.chooseVerifyFolder()
        let first = appState.verifyStore.libraryIdentity
        XCTAssertNotNil(first)

        await appState.chooseVerifyFolder()
        XCTAssertEqual(appState.verifyStore.libraryIdentity?.libraryUUID, first?.libraryUUID)
    }

    // AGENTS-INVARIANT: 33
    func testNewFolderAtAnOldPathDoesNotInheritTheOldRecordAndTheRenamedOneKeepsIt() async throws {
        let harness = AppStateHarness()
        let original = makeFolder("Photos")
        harness.folderAccessService.nextChosenFolder = original
        let appState = harness.makeAppState(performInitialBootstrap: false)
        await appState.chooseVerifyFolder()
        let oldUUID = try XCTUnwrap(appState.verifyStore.libraryIdentity?.libraryUUID)

        // The user renames the folder and a different folder is created at the old path.
        let renamed = tempRoot.appendingPathComponent("Photos (renamed)", isDirectory: true)
        trackIdentityKey(for: renamed)
        try FileManager.default.moveItem(at: original, to: renamed)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)

        harness.folderAccessService.nextChosenFolder = original
        await appState.chooseVerifyFolder()
        let newUUID = try XCTUnwrap(appState.verifyStore.libraryIdentity?.libraryUUID)
        XCTAssertNotEqual(newUUID, oldUUID, "a new folder at the old path must not take the old folder's baseline")

        // Choosing the renamed folder again finds the folder it was, not a new one.
        harness.folderAccessService.nextChosenFolder = renamed
        await appState.chooseVerifyFolder()
        XCTAssertEqual(appState.verifyStore.libraryIdentity?.libraryUUID, oldUUID)

        // And the new folder at the old path keeps its own record on a later pick.
        harness.folderAccessService.nextChosenFolder = original
        await appState.chooseVerifyFolder()
        XCTAssertEqual(appState.verifyStore.libraryIdentity?.libraryUUID, newUUID)
    }

    func testSavedVerifyFolderIsRestoredAtLaunch() {
        let harness = AppStateHarness()
        let saved = makeFolder("saved")
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "verify.library", path: saved.path, data: Data()))
        let appState = harness.makeAppState(performInitialBootstrap: false)

        XCTAssertEqual(appState.verifyStore.phase, .noFolder)
        appState.restoreVerifyFolder()

        XCTAssertEqual(appState.verifyStore.libraryURL?.path, saved.path)
        XCTAssertEqual(appState.verifyStore.phase, .idle)
    }

    func testRenamedVerifyFolderKeepsItsRecord() async {
        let harness = AppStateHarness()
        let original = makeFolder("Photos")
        let renamed = makeFolder("Photos-2024")
        harness.folderAccessService.nextChosenFolder = original
        let first = harness.makeAppState(performInitialBootstrap: false)
        await first.chooseVerifyFolder()
        let identity = first.verifyStore.libraryIdentity
        XCTAssertNotNil(identity)

        // The user renames the folder; on relaunch the bookmark follows it.
        harness.folderAccessService.resolvedBookmarks["verify.library"] = ResolvedFolderBookmark(
            url: renamed,
            refreshedBookmark: FolderBookmark(key: "verify.library", path: renamed.path, data: Data(renamed.path.utf8))
        )
        let relaunched = harness.makeAppState(performInitialBootstrap: false)
        relaunched.restoreVerifyFolder()

        XCTAssertEqual(relaunched.verifyStore.libraryURL?.path, renamed.path)
        XCTAssertEqual(relaunched.verifyStore.libraryIdentity?.libraryUUID, identity?.libraryUUID, "a rename keeps the folder's record")
        XCTAssertNotEqual(relaunched.guardianLibraryIdentity(for: renamed.path).libraryUUID, identity?.libraryUUID)
        XCTAssertEqual(relaunched.verifyLibraryPath, renamed.path, "the refreshed bookmark is saved")
    }

    func testFolderSavedBeforeUpgradeAdoptsItsOriginalPathIdentity() {
        let harness = AppStateHarness()
        let original = makeFolder("Archive")
        let moved = makeFolder("Archive-moved")
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "verify.library", path: original.path, data: Data()))
        harness.folderAccessService.resolvedBookmarks["verify.library"] = ResolvedFolderBookmark(url: moved)
        let appState = harness.makeAppState(performInitialBootstrap: false)
        let originalUUID = appState.guardianLibraryIdentity(for: original.path).libraryUUID

        appState.restoreVerifyFolder()

        XCTAssertEqual(appState.verifyStore.libraryURL?.path, moved.path)
        XCTAssertEqual(appState.verifyStore.libraryIdentity?.libraryUUID, originalUUID)
        XCTAssertEqual(UserDefaults.standard.string(forKey: AppState.verifyLibraryUUIDKey), originalUUID)
    }

    func testFolderOnDisconnectedDriveIsKeptAndPickedUpLater() async {
        let harness = AppStateHarness()
        let saved = makeFolder("external")
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "verify.library", path: saved.path, data: Data()))
        harness.folderAccessService.bookmarkResolutionFailures = ["verify.library"]
        harness.preferencesStore.verifyAutoCheckEnabled = true
        let appState = harness.makeAppState(performInitialBootstrap: false)

        appState.restoreVerifyFolder()

        XCTAssertEqual(appState.verifyStore.libraryURL?.path, saved.path, "the folder isn't forgotten while its drive is away")
        XCTAssertEqual(appState.verifyStore.phase, .idle)
        XCTAssertEqual(appState.verifyLibraryPath, saved.path)

        // The drive is connected (and the folder was renamed meanwhile): the next tick
        // resolves the bookmark again before deciding anything.
        let remounted = makeFolder("external-renamed")
        harness.folderAccessService.bookmarkResolutionFailures = []
        harness.folderAccessService.resolvedBookmarks["verify.library"] = ResolvedFolderBookmark(url: remounted)
        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = true
        #endif
        _ = await appState.runScheduledVerifyTick()
        XCTAssertEqual(appState.verifyStore.libraryURL?.path, remounted.path)
    }

    func testPickerRefusesFolderHoldingChronoframeRecords() async {
        let harness = AppStateHarness()
        harness.folderAccessService.nextChosenFolder = RuntimePaths.applicationSupportDirectory()
        let appState = harness.makeAppState(performInitialBootstrap: false)

        await appState.chooseVerifyFolder()

        XCTAssertEqual(
            appState.transientErrorMessage,
            GuardianVerifyEngineError.folderContainsAppRecords.errorDescription
        )
        XCTAssertNil(harness.preferencesStore.bookmark(for: "verify.library"))
        XCTAssertEqual(appState.verifyStore.phase, .noFolder)
        XCTAssertNil(UserDefaults.standard.string(forKey: AppState.verifyLibraryUUIDKey))
    }

    // Verify ships on, so only the DEBUG override can turn it off.
    #if DEBUG
    func testScheduledTickDoesNothingWhenCapabilityOverriddenOff() async {
        let harness = AppStateHarness()
        harness.preferencesStore.verifyAutoCheckEnabled = true
        let appState = harness.makeAppState(performInitialBootstrap: false)

        GuardianVerifyCapability.isEnabledOverride = false
        XCTAssertFalse(appState.verifyScheduledChecksAllowed)
        let ran = await appState.runScheduledVerifyTick()
        XCTAssertFalse(ran)
        XCTAssertEqual(appState.verifyStore.phase, .noFolder)
    }
    #endif

    func testScheduledTickDoesNothingWhenPreferenceOff() async {
        let harness = AppStateHarness()
        harness.preferencesStore.verifyAutoCheckEnabled = false
        let appState = harness.makeAppState(performInitialBootstrap: false)

        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = true
        #endif
        XCTAssertFalse(appState.verifyScheduledChecksAllowed)
        let ran = await appState.runScheduledVerifyTick()
        XCTAssertFalse(ran)
        XCTAssertEqual(appState.verifyStore.phase, .noFolder)

        // Both on: the tick is allowed, and the interval is the stored preference.
        harness.preferencesStore.verifyAutoCheckEnabled = true
        harness.preferencesStore.verifyCheckIntervalSeconds = 2_592_000
        XCTAssertTrue(appState.verifyScheduledChecksAllowed)
        XCTAssertEqual(appState.verifyCheckInterval, 2_592_000)
    }

    func testExportDefaultNameUsesDate() {
        let utc = TimeZone(identifier: "UTC")!
        // 2026-12-02 12:00:00 UTC
        let date = Date(timeIntervalSince1970: 1_796_212_800)
        XCTAssertEqual(
            AppState.verifyExportDefaultName(for: date, timeZone: utc),
            "Chronoframe Verify 2026-12-02.csv"
        )
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        // 16:00 UTC on the 2nd is already 01:00 on the 3rd in Tokyo.
        XCTAssertEqual(
            AppState.verifyExportDefaultName(for: date.addingTimeInterval(4 * 3600), timeZone: tokyo),
            "Chronoframe Verify 2026-12-03.csv"
        )
    }

    // AGENTS-INVARIANT: 33
    func testRunVerifyAndScheduledTickAcquireScopeBeforeRestoringFolder() async {
        let harness = AppStateHarness()
        let saved = makeFolder("scoped-verify")
        harness.preferencesStore.storeBookmark(FolderBookmark(key: "verify.library", path: saved.path, data: Data()))
        harness.preferencesStore.verifyAutoCheckEnabled = true
        let appState = harness.makeAppState(performInitialBootstrap: false)
        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = true
        #endif

        await appState.runVerify()
        XCTAssertTrue(
            harness.folderAccessService.openScopesAtResolve.contains { openScopes in
                openScopes.contains(["verify.library"])
            },
            "runVerify() must acquire verify.library security scope before restoreVerifyFolder() stats the folder (CF-44)"
        )
        XCTAssertFalse(
            harness.folderAccessService.openScopedAccessKeys.contains(["verify.library"]),
            "runVerify() must close verify.library scope when the check finishes"
        )

        let scheduledHarness = AppStateHarness()
        scheduledHarness.preferencesStore.storeBookmark(FolderBookmark(key: "verify.library", path: saved.path, data: Data()))
        scheduledHarness.preferencesStore.verifyAutoCheckEnabled = true
        let scheduledAppState = scheduledHarness.makeAppState(performInitialBootstrap: false)
        _ = await scheduledAppState.runScheduledVerifyTick()
        XCTAssertTrue(
            scheduledHarness.folderAccessService.openScopesAtResolve.contains { openScopes in
                openScopes.contains(["verify.library"])
            },
            "runScheduledVerifyTick() must acquire verify.library security scope before restoreVerifyFolder() stats the folder (CF-44)"
        )
        XCTAssertFalse(
            scheduledHarness.folderAccessService.openScopedAccessKeys.contains(["verify.library"]),
            "runScheduledVerifyTick() must close verify.library scope when the tick finishes"
        )
    }

    // AGENTS-INVARIANT: 33
    func testVerifyFolderKeyAvoidsEphemeralDeviceFallbackOnUUIDLessVolumes() throws {
        let folder = makeFolder("uuidless-volume")

        // Negative: when neither volume UUID nor remount URL is available (or UUID is empty),
        // return nil instead of an ephemeral `device-\(st_dev)` key that drifts across remounts (CF-44).
        XCTAssertNil(AppState.verifyFolderKey(for: folder) { _ in (nil, nil) })
        XCTAssertNil(AppState.verifyFolderKey(for: folder) { _ in ("", nil) })

        // Negative: missing path or regular file must return nil.
        let missing = tempRoot.appendingPathComponent("does-not-exist", isDirectory: true)
        XCTAssertNil(AppState.verifyFolderKey(for: missing) { _ in ("VOL-UUID-123", nil) })
        let regularFile = tempRoot.appendingPathComponent("file.jpg")
        try Data("x".utf8).write(to: regularFile)
        XCTAssertNil(AppState.verifyFolderKey(for: regularFile) { _ in ("VOL-UUID-123", nil) })

        // Positive: when a stable remount URL is available (e.g. SMB share), use it instead of st_dev.
        let smbKey = AppState.verifyFolderKey(for: folder) { _ in
            (nil, URL(string: "smb://nas.local/Photos"))
        }
        XCTAssertEqual(smbKey?.hasPrefix("remount:smb://nas.local/Photos:"), true)

        // Positive: when volume UUID is available, keep the canonical `<uuid>:<inode>` format.
        let uuidKey = AppState.verifyFolderKey(for: folder) { _ in ("VOL-UUID-123", nil) }
        XCTAssertEqual(uuidKey?.hasPrefix("VOL-UUID-123:"), true)
    }
}
