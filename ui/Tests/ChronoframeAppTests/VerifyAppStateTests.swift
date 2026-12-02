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

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("verify-appstate-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDown() {
        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = nil
        #endif
        for key in touchedDefaultsKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        touchedDefaultsKeys = []
        try? FileManager.default.removeItem(at: tempRoot)
        super.tearDown()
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

    func testVerifySharesGuardianIdentityForSamePath() async {
        let harness = AppStateHarness()
        let chosen = makeFolder("shared")
        harness.folderAccessService.nextChosenFolder = chosen
        let appState = harness.makeAppState(performInitialBootstrap: false)

        await appState.chooseVerifyFolder()

        let identity = appState.guardianLibraryIdentity(for: chosen.path)
        XCTAssertEqual(appState.verifyStore.libraryIdentity, identity)
        XCTAssertEqual(appState.guardianLibraryIdentity(for: chosen.path), identity, "The identity must be stable for one path")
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

    func testScheduledTickDoesNothingWhenCapabilityOverriddenOff() async {
        let harness = AppStateHarness()
        harness.preferencesStore.verifyAutoCheckEnabled = true
        let appState = harness.makeAppState(performInitialBootstrap: false)

        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = false
        #endif
        XCTAssertFalse(appState.verifyScheduledChecksAllowed)
        let ran = await appState.runScheduledVerifyTick()
        XCTAssertFalse(ran)
        XCTAssertEqual(appState.verifyStore.phase, .noFolder)
    }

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
}
