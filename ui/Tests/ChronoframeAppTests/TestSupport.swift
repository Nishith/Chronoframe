#if canImport(ChronoframeAppCore)
@testable import ChronoframeAppCore
#endif
import Darwin
import Dispatch
import Foundation
import XCTest
@testable import ChronoframeApp

enum AppTestFailure: Error, LocalizedError {
    case expectedFailure(String)

    var errorDescription: String? {
        switch self {
        case let .expectedFailure(message):
            return message
        }
    }
}

func appTestScanSnapshot(for clusters: [DuplicateCluster]) -> DeduplicateScanSnapshot {
    let identities = Dictionary(uniqueKeysWithValues: clusters.flatMap(\.members).map { member in
        (member.path, FileIdentity(size: member.size, digest: Data(member.path.utf8).base64EncodedString()))
    })
    return DeduplicateScanSnapshot(identitiesByPath: identities)
}

/// The labels for a group with no protected folder, where the star is the clusterer's pick.
extension DeduplicateAccessibilityText {
    private static func scannerPick(_ cluster: DuplicateCluster) -> (PhotoCandidate) -> Bool {
        { cluster.suggestedKeeperIDs.prefix(1).contains($0.id) }
    }

    static func suggestedKeeperName(in cluster: DuplicateCluster) -> String? {
        suggestedKeeperName(in: cluster, isSuggestedKeeper: scannerPick(cluster))
    }

    static func clusterRowLabel(cluster: DuplicateCluster) -> String {
        clusterRowLabel(cluster: cluster, isSuggestedKeeper: scannerPick(cluster))
    }

    static func rapidTriageLabel(cluster: DuplicateCluster, currentIndex: Int, totalCount: Int) -> String {
        rapidTriageLabel(
            cluster: cluster,
            currentIndex: currentIndex,
            totalCount: totalCount,
            isSuggestedKeeper: scannerPick(cluster)
        )
    }
}

@MainActor
func waitForCondition(
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    pollNanoseconds: UInt64 = 20_000_000,
    _ condition: @escaping @MainActor () -> Bool
) async -> Bool {
    let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds

    while DispatchTime.now().uptimeNanoseconds < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: pollNanoseconds)
    }

    return condition()
}

/// A `UserDefaults` suite name that keeps its file in the temporary directory. A suite named
/// without a path is written to the developer's real ~/Library/Preferences, even with
/// `CFFIXED_USER_HOME` set, because cfprefsd does not read it.
func temporaryDefaultsSuiteName(_ prefix: String) -> String {
    NSTemporaryDirectory() + "\(prefix)-\(UUID().uuidString)"
}

@MainActor
final class AppStateHarness {
    let suiteName: String
    let defaults: UserDefaults
    let preferencesStore: PreferencesStore
    let setupStore: SetupStore
    let runLogStore: RunLogStore
    let historyStore: HistoryStore
    let repository: MockProfilesRepository
    let folderAccessService: MockFolderAccessService
    let finderService: MockFinderService
    let engine: MockOrganizerEngine
    let deduplicateEngine: MockDeduplicateEngine
    let runSessionStore: RunSessionStore
    let deduplicateSessionStore: DeduplicateSessionStore
    /// Staging parent of the Photos store `makeAppState` hands to AppState by
    /// default, so a launch refresh never reaches the real Application Support.
    let photosStagingParent: URL
    /// Guardian and Verify state of the stores `makeAppState` hands to AppState,
    /// so a check never writes into the real Application Support (#131).
    let guardianStateParent: URL

    /// `relaunching` reads the preferences another harness wrote, with blank
    /// stores and services, as after quitting and reopening the app.
    init(relaunching previous: AppStateHarness? = nil) {
        photosStagingParent = FileManager.default.temporaryDirectory
            .appendingPathComponent("appstate-harness-photos-\(UUID().uuidString)", isDirectory: true)
        guardianStateParent = FileManager.default.temporaryDirectory
            .appendingPathComponent("appstate-harness-guardian-\(UUID().uuidString)", isDirectory: true)
        suiteName = previous?.suiteName ?? temporaryDefaultsSuiteName("AppStateTests")
        defaults = UserDefaults(suiteName: suiteName)!
        if previous == nil {
            defaults.removePersistentDomain(forName: suiteName)
        }

        preferencesStore = PreferencesStore(defaults: defaults)
        setupStore = SetupStore()
        runLogStore = RunLogStore(capacity: 300)
        historyStore = HistoryStore()
        repository = MockProfilesRepository()
        folderAccessService = MockFolderAccessService()
        finderService = MockFinderService()
        engine = MockOrganizerEngine(
            preflightResult: .success(
                RunPreflight(
                    configuration: RunConfiguration(mode: .preview, sourcePath: "/tmp/source", destinationPath: "/tmp/destination"),
                    resolvedSourcePath: "/tmp/source",
                    resolvedDestinationPath: "/tmp/destination"
                )
            ),
            startMode: .events([
                .complete(
                    RunSummary(
                        status: .dryRunFinished,
                        title: "Preview complete",
                        metrics: RunMetrics(plannedCount: 1),
                        artifacts: RunArtifactPaths(destinationRoot: "/tmp/destination")
                    )
                )
            ])
        )
        runSessionStore = RunSessionStore(engine: engine, logStore: runLogStore, historyStore: historyStore)
        deduplicateEngine = MockDeduplicateEngine()
        deduplicateSessionStore = DeduplicateSessionStore(
            engine: deduplicateEngine,
            runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(defaults: defaults)
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: photosStagingParent)
        try? FileManager.default.removeItem(at: guardianStateParent)
    }

    func guardianStateDirectory() -> @Sendable (GuardianLibraryIdentity) -> URL {
        let parent = guardianStateParent
        return { parent.appendingPathComponent($0.libraryUUID, isDirectory: true) }
    }

    func makeGuardianStore(engine: (any GuardianEngine)? = nil) -> GuardianStore {
        GuardianStore(
            engine: engine ?? SwiftGuardianEngine(stateDirectoryProvider: guardianStateDirectory()),
            schedulePersistence: AppTestSchedulePersistence()
        )
    }

    func makeVerifyStore() -> GuardianVerifyStore {
        GuardianVerifyStore(
            engine: SwiftGuardianVerifyEngine(
                probe: GuardianLibraryProbe(),
                receiptReader: GuardianVerifyReceiptReader(),
                clock: { Date() },
                stateDirectory: guardianStateDirectory()
            ),
            schedulePersistence: GuardianVerifyFileSchedulePersistence(stateDirectory: guardianStateDirectory())
        )
    }

    func makeAppState(
        photosImportStore: PhotosImportStore? = nil,
        watchedSourcesStore: WatchedSourcesStore? = nil,
        guardianStore: GuardianStore? = nil,
        deduplicateSessionStore: DeduplicateSessionStore? = nil,
        verifyStore: GuardianVerifyStore? = nil,
        performInitialBootstrap: Bool = true,
        restoreBookmarksDuringBootstrap: Bool = true,
        entitlementStore: EntitlementStore? = nil,
        volumeClassifier: NASVolumeClassifier = AppStateHarness.localClassifier,
        droppedItemStager: DroppedItemStager = DroppedItemStager(),
        showSettingsWindowAction: @escaping @MainActor () -> Void = {}
    ) -> AppState {
        AppState(
            preferencesStore: self.preferencesStore,
            setupStore: self.setupStore,
            runLogStore: self.runLogStore,
            historyStore: self.historyStore,
            runSessionStore: self.runSessionStore,
            deduplicateSessionStore: deduplicateSessionStore ?? self.deduplicateSessionStore,
            watchedSourcesStore: watchedSourcesStore,
            photosImportStore: photosImportStore ?? PhotosImportStore(
                access: AppStatePhotosAccessStub(),
                catalog: AppStatePhotosCatalogStub(),
                exporter: AppStatePhotosExporterStub(),
                stagingParentURL: photosStagingParent
            ),
            guardianStore: guardianStore ?? makeGuardianStore(),
            verifyStore: verifyStore ?? makeVerifyStore(),
            folderAccessService: self.folderAccessService,
            finderService: self.finderService,
            profilesRepository: self.repository,
            droppedItemStager: droppedItemStager,
            performInitialBootstrap: performInitialBootstrap,
            restoreBookmarksDuringBootstrap: restoreBookmarksDuringBootstrap,
            entitlementStore: entitlementStore,
            volumeClassifier: volumeClassifier,
            showSettingsWindowAction: showSettingsWindowAction
        )
    }

    /// Every path classifies as a local APFS volume, so tests that pick real or
    /// fictional folders are never refused by Deduplicate's network check.
    nonisolated static let localClassifier = NASVolumeClassifier { _ in
        NASStatfsSnapshot(
            fileSystemType: "apfs",
            mountedOn: "/",
            mountedFrom: "/dev/disk3s1",
            flags: UInt32(MNT_LOCAL),
            fileSystemID: 1
        )
    }

    /// Every path classifies as an SMB share.
    nonisolated static let remoteClassifier = NASVolumeClassifier { _ in
        NASStatfsSnapshot(
            fileSystemType: "smbfs",
            mountedOn: "/Volumes/Share",
            mountedFrom: "//user@nas.local/Share",
            flags: 0,
            fileSystemID: 2
        )
    }
}

final class AppTestSchedulePersistence: GuardianSchedulePersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var states: [String: GuardianScheduleState] = [:]

    func load(for identity: GuardianLibraryIdentity) -> GuardianScheduleState {
        lock.withLock { states[identity.libraryUUID] ?? GuardianScheduleState() }
    }

    func save(_ state: GuardianScheduleState, for identity: GuardianLibraryIdentity) {
        lock.withLock { states[identity.libraryUUID] = state }
    }
}

struct AppStatePhotosAccessStub: PhotosLibraryAccessing {
    func currentAuthorization() -> PhotosAuthorizationStatus { .authorized }
    func requestReadAccess() async -> PhotosAuthorizationStatus { .authorized }
}

struct AppStatePhotosCatalogStub: PhotosCatalogReading {
    func albums() -> [PhotosAlbumSummary] { [] }
    func assetPage(in album: PhotosAlbumSummary, pageIndex: Int, pageSize: Int) -> PhotosCatalogPage {
        PhotosCatalogPage(assets: [], pageIndex: pageIndex, pageSize: pageSize, totalCount: 0)
    }
}

/// Every asset in these tests is already completed, so nothing is exported.
struct AppStatePhotosExporterStub: PhotosResourceExporting {
    func originalResources(forAssetID id: String) async throws -> [PhotosExportableResource] { [] }
    func writeResource(_ resource: PhotosExportableResource, to destinationURL: URL) async throws {}
}

@MainActor
final class MockDeduplicateEngine: DeduplicateEngine {
    var clustersToEmit: [DuplicateCluster] = []
    var summary: DeduplicateSummary = DeduplicateSummary()
    var commitEvents: [DeduplicateCommitEvent] = []
    var revertEvents: [DeduplicateCommitEvent] = []
    var scanError: Error?
    var commitError: Error?
    var commitCallCount = 0
    var lastScanConfiguration: DeduplicateConfiguration?
    var lastCommitPlan: DeduplicationPlan?
    var lastCommitConfiguration: DeduplicateConfiguration?
    /// When true, `scan` emits `.startup` and then leaves the stream open so the
    /// session store stays in its working (`.scanning`) state until
    /// `finishHeldScan()` is called. Lets a test assert that a concurrent
    /// organize run is rejected while a deduplicate scan is in flight.
    var holdScanOpen = false
    private var heldScanContinuation: AsyncThrowingStream<DeduplicateEvent, Error>.Continuation?

    func finishHeldScan() {
        heldScanContinuation?.finish()
        heldScanContinuation = nil
    }

    func scan(_ configuration: DeduplicateConfiguration) throws -> AsyncThrowingStream<DeduplicateEvent, Error> {
        lastScanConfiguration = configuration
        if let scanError {
            throw scanError
        }
        let clusters = clustersToEmit
        var summary = summary
        if summary.scanSnapshot.identitiesByPath.isEmpty {
            summary.scanSnapshot = appTestScanSnapshot(for: clusters)
        }
        let hold = holdScanOpen
        return AsyncThrowingStream { continuation in
            Task { @MainActor in
                continuation.yield(.startup)
                if hold {
                    self.heldScanContinuation = continuation
                    return
                }
                for cluster in clusters {
                    continuation.yield(.clusterDiscovered(cluster))
                }
                continuation.yield(.complete(summary))
                continuation.finish()
            }
        }
    }

    func cancelCurrentScan() {}

    func commit(
        plan: DeduplicationPlan,
        configuration: DeduplicateConfiguration
    ) throws -> AsyncThrowingStream<DeduplicateCommitEvent, Error> {
        commitCallCount += 1
        lastCommitPlan = plan
        lastCommitConfiguration = configuration
        if let commitError { throw commitError }
        let events = commitEvents
        return AsyncThrowingStream { continuation in
            Task { @MainActor in
                for event in events {
                    continuation.yield(event)
                }
                continuation.finish()
            }
        }
    }

    func revert(receiptURL: URL, destinationRoot: String) throws -> AsyncThrowingStream<DeduplicateCommitEvent, Error> {
        let events = revertEvents
        return AsyncThrowingStream { continuation in
            Task { @MainActor in
                for event in events {
                    continuation.yield(event)
                }
                continuation.finish()
            }
        }
    }
}

extension XCTestCase {
    /// Skips a test that lays out German views when the resource bundle has no compiled
    /// German table, because the views would silently render, and measure, English.
    /// `script/run_swift_test_suites.sh`, which CI uses, compiles the table first; a plain
    /// `swift test` on a toolchain older than Swift 6.4 does not.
    func requireCompiledGermanStrings() throws {
        let german = AppLocalization.resourceBundle.path(forResource: "de", ofType: "lproj")
        guard let german, FileManager.default.fileExists(atPath: german + "/Localizable.strings") else {
            throw XCTSkip("No compiled German strings: run script/run_swift_test_suites.sh")
        }
    }

    /// Older SwiftPM toolchains (Xcode 16.4's Swift 6.1) copy `.xcstrings`
    /// without compiling it into `de.lproj`, leaving only `InfoPlist.strings`
    /// there. Compile the catalog here when the packaged table is missing.
    func germanAppBundle() throws -> Bundle {
        let resources = AppLocalization.resourceBundle
        let packaged = try XCTUnwrap(resources.path(forResource: "de", ofType: "lproj"))
        if FileManager.default.fileExists(atPath: packaged + "/Localizable.strings") {
            return try XCTUnwrap(Bundle(path: packaged))
        }
        let catalog = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ChronoframeApp/Resources/Localizable.xcstrings")
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("GermanAppBundle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: output) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xcstringstool", "compile", "-o", output.path, catalog.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let german = output.appendingPathComponent("de.lproj", isDirectory: true)
        let infoPlist = german.appendingPathComponent("InfoPlist.strings")
        if !FileManager.default.fileExists(atPath: infoPlist.path) {
            try FileManager.default.copyItem(atPath: packaged + "/InfoPlist.strings", toPath: infoPlist.path)
        }
        return try XCTUnwrap(Bundle(path: german.path))
    }
}
