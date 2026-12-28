#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import XCTest
@testable import ChronoframeApp

@MainActor
final class GuardianAppStateTests: XCTestCase {
    func testGuardianLibraryPathFollowsTheOrganizeDestination() {
        let harness = AppStateHarness()
        harness.setupStore.destinationPath = "/Volumes/Photos/Library"
        let appState = harness.makeAppState(performInitialBootstrap: false)

        XCTAssertEqual(appState.guardianLibraryPath, "/Volumes/Photos/Library")
    }

    func testGuardianMirrorPathIsEmptyUntilAMirrorIsChosen() {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)

        XCTAssertTrue(appState.guardianMirrorPath.isEmpty)
    }

    func testGuardianStoreStartsIdleWithNoReport() {
        let harness = AppStateHarness()
        let appState = harness.makeAppState(performInitialBootstrap: false)

        XCTAssertNil(appState.guardianStore.report)
        XCTAssertFalse(appState.guardianStore.isScanning)
    }

    // AGENTS-INVARIANT: 23
    // AGENTS-INVARIANT: 24
    // AGENTS-INVARIANT: 25
    func testSwitchingOrganizeDestinationClearsStaleGuardianReport() async {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("GuardianSwitch-\(UUID().uuidString)", isDirectory: true)
        let libraryA = sandbox.appendingPathComponent("LibraryA", isDirectory: true)
        let libraryB = sandbox.appendingPathComponent("LibraryB", isDirectory: true)
        let stateRoot = sandbox.appendingPathComponent("State", isDirectory: true)
        try? FileManager.default.createDirectory(at: libraryA, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: libraryB, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: stateRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let engine = SwiftGuardianEngine { identity in
            stateRoot.appendingPathComponent(identity.libraryUUID, isDirectory: true)
        }
        let harness = AppStateHarness()
        let store = harness.makeGuardianStore(engine: engine)
        harness.setupStore.destinationPath = libraryA.path
        let appState = harness.makeAppState(guardianStore: store, performInitialBootstrap: false)

        await appState.scanGuardianLibrary()
        XCTAssertEqual(appState.guardianStore.report?.libraryRoot, libraryA.path)

        // Switching Organize destination without re-scanning must clear Library A's report.
        appState.setupStore.destinationPath = libraryB.path
        XCTAssertNil(appState.guardianStore.report, "switching Organize destination must discard Library A's Guardian report")
        XCTAssertNil(appState.guardianStore.restorePlan)
    }

    // AGENTS-INVARIANT: 23
    // AGENTS-INVARIANT: 25
    func testEquivalentDestinationPathAndUnrelatedHistoryChangePreserveGuardianReport() async {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("GuardianPreserve-\(UUID().uuidString)", isDirectory: true)
        let libraryA = sandbox.appendingPathComponent("LibraryA", isDirectory: true)
        let libraryB = sandbox.appendingPathComponent("LibraryB", isDirectory: true)
        let stateRoot = sandbox.appendingPathComponent("State", isDirectory: true)
        try? FileManager.default.createDirectory(at: libraryA, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: libraryB, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: stateRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let engine = SwiftGuardianEngine { identity in
            stateRoot.appendingPathComponent(identity.libraryUUID, isDirectory: true)
        }
        let harness = AppStateHarness()
        let store = harness.makeGuardianStore(engine: engine)
        harness.setupStore.destinationPath = libraryA.path
        let appState = harness.makeAppState(guardianStore: store, performInitialBootstrap: false)

        await appState.scanGuardianLibrary()
        XCTAssertEqual(appState.guardianStore.report?.libraryRoot, libraryA.path)

        // Positive: changing historyStore.destinationRoot while setupStore.destinationPath is pinned to A keeps A's report.
        await appState.historyStore.refresh(destinationRoot: libraryB.path)
        XCTAssertEqual(appState.guardianStore.report?.libraryRoot, libraryA.path)

        // Positive: re-assigning canonically identical path (trailing slash) keeps A's report.
        appState.setupStore.destinationPath = libraryA.path + "/"
        XCTAssertEqual(appState.guardianStore.report?.libraryRoot, libraryA.path)

        // Negative: clearing setupStore.destinationPath falls back to historyStore (Library B), clearing Library A's report.
        appState.setupStore.destinationPath = ""
        XCTAssertNil(appState.guardianStore.report)
    }

    // AGENTS-INVARIANT: 25
    func testLaunchRecoveryCoversTheHistoryRootGuardianLibraryWhenSetupHasNoDestination() {
        // Setup has no destination, so Guardian protects the History root. Launch
        // recovery only visits the Setup and Deduplicate folders, so that library
        // needs its own Guardian recovery pass.
        XCTAssertEqual(
            AppState.guardianOnlyRecoveryPath(guardianLibraryPath: "/Volumes/Photos/History", alreadyRecovered: []),
            "/Volumes/Photos/History"
        )
        // Already covered inside the destination-lock pass: no second pass.
        XCTAssertNil(AppState.guardianOnlyRecoveryPath(
            guardianLibraryPath: "/Volumes/Photos/Library",
            alreadyRecovered: ["/Volumes/Photos/Library"]
        ))
        // No library at all.
        XCTAssertNil(AppState.guardianOnlyRecoveryPath(guardianLibraryPath: "  ", alreadyRecovered: []))
    }
}
