import Foundation
import XCTest
@testable import ChronoframeAppCore

final class PreferencesStoreTests: XCTestCase {
    // Class is intentionally nonisolated so the nonisolated XCTestCase
    // setUp/tearDown overrides compile under Swift 6 strict concurrency
    // (calling `super.setUp()` from a @MainActor subclass triggers
    // "sending main actor-isolated value of type XCTestCase to
    // nonisolated context"). Test methods that touch the @MainActor
    // PreferencesStore are individually marked `@MainActor` instead.
    // `nonisolated(unsafe)` is safe because XCTest invokes setUp,
    // tearDown, and each test method serially on the main thread, so
    // there's no concurrent access in practice.
    private nonisolated(unsafe) var suiteName: String!
    private nonisolated(unsafe) var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = temporaryDefaultsSuiteName("PreferencesStoreTests")
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    @MainActor
    func testFreshDefaultsUseYearMonth() {
        let store = PreferencesStore(defaults: defaults)
        XCTAssertEqual(store.folderStructure, .yyyyMM)
    }

    @MainActor
    func testPriorUseWithoutStoredLayoutKeepsYearMonthDay() {
        let priorUseSetups: [(String, (UserDefaults) -> Void)] = [
            ("destination path", { $0.set("/Volumes/Archive", forKey: "lastManualDestinationPath") }),
            ("source path", { $0.set("/Users/example/Unsorted", forKey: "lastManualSourcePath") }),
            ("source items", { $0.set(["/Users/example/Unsorted"], forKey: "manualSourceItemPaths") }),
            ("bookmark", { $0.set(Data([1]), forKey: "bookmark.manual.destination.data") }),
            ("history destination", { $0.set(Data([1]), forKey: "history.destination.QUJD") }),
        ]

        for (label, setup) in priorUseSetups {
            let suite = temporaryDefaultsSuiteName("PreferencesStoreTests-prior")
            let scoped = UserDefaults(suiteName: suite)!
            defer { scoped.removePersistentDomain(forName: suite) }
            setup(scoped)

            let store = PreferencesStore(defaults: scoped)

            XCTAssertEqual(store.folderStructure, .yyyyMMDD, label)
        }

        // Empty values are not prior use.
        defaults.set("", forKey: "lastManualDestinationPath")
        defaults.set("", forKey: "lastManualSourcePath")
        defaults.set([String](), forKey: "manualSourceItemPaths")
        XCTAssertEqual(PreferencesStore(defaults: defaults).folderStructure, .yyyyMM)
    }

    @MainActor
    func testStoredLayoutIsNeverChanged() {
        defaults.set(FolderStructure.yyyy.rawValue, forKey: "folderStructure")
        XCTAssertEqual(PreferencesStore(defaults: defaults).folderStructure, .yyyy)
        XCTAssertEqual(defaults.string(forKey: "folderStructure"), FolderStructure.yyyy.rawValue)

        // A stored Year/Month/Day stays even with no sign of prior use.
        defaults.set(FolderStructure.yyyyMMDD.rawValue, forKey: "folderStructure")
        XCTAssertEqual(PreferencesStore(defaults: defaults).folderStructure, .yyyyMMDD)

        // A stored Year/Month stays even when prior use is present.
        defaults.set(FolderStructure.yyyyMM.rawValue, forKey: "folderStructure")
        defaults.set("/Volumes/Archive", forKey: "lastManualDestinationPath")
        XCTAssertEqual(PreferencesStore(defaults: defaults).folderStructure, .yyyyMM)
        XCTAssertEqual(defaults.string(forKey: "folderStructure"), FolderStructure.yyyyMM.rawValue)
    }

    @MainActor
    func testResolvedLayoutIsWrittenOnce() {
        XCTAssertNil(defaults.string(forKey: "folderStructure"))
        let first = PreferencesStore(defaults: defaults)
        XCTAssertEqual(first.folderStructure, .yyyyMM)
        XCTAssertEqual(defaults.string(forKey: "folderStructure"), FolderStructure.yyyyMM.rawValue)

        // Later use does not flip a person who started fresh to Year/Month/Day.
        defaults.set("/Volumes/Archive", forKey: "lastManualDestinationPath")
        defaults.set(Data([1]), forKey: "bookmark.manual.destination.data")
        XCTAssertEqual(PreferencesStore(defaults: defaults).folderStructure, .yyyyMM)

        // And prior use is written as Year/Month/Day once, then stays.
        let suite = temporaryDefaultsSuiteName("PreferencesStoreTests-once")
        let scoped = UserDefaults(suiteName: suite)!
        defer { scoped.removePersistentDomain(forName: suite) }
        scoped.set("/Volumes/Archive", forKey: "lastManualDestinationPath")
        XCTAssertEqual(PreferencesStore(defaults: scoped).folderStructure, .yyyyMMDD)
        XCTAssertEqual(scoped.string(forKey: "folderStructure"), FolderStructure.yyyyMMDD.rawValue)
        scoped.set("", forKey: "lastManualDestinationPath")
        XCTAssertEqual(PreferencesStore(defaults: scoped).folderStructure, .yyyyMMDD)
    }

    @MainActor
    func testGuardianPreferenceDefaults() {
        let store = PreferencesStore(defaults: defaults)
        XCTAssertFalse(store.guardianAutoScrubEnabled)
        XCTAssertFalse(store.guardianAutoMirrorEnabled)
        XCTAssertTrue(store.guardianNotifyOnBitRot)
        XCTAssertEqual(store.guardianScrubIntervalSeconds, PreferencesStore.defaultGuardianScrubIntervalSeconds)
    }

    @MainActor
    func testGuardianScrubIntervalIsClampedToMinimum() {
        let store = PreferencesStore(defaults: defaults)
        store.guardianScrubIntervalSeconds = 5
        XCTAssertEqual(store.guardianScrubIntervalSeconds, PreferencesStore.minimumGuardianScrubIntervalSeconds)

        // A below-minimum stored value is clamped on reload too.
        defaults.set(1, forKey: "guardianScrubIntervalSeconds")
        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.guardianScrubIntervalSeconds, PreferencesStore.minimumGuardianScrubIntervalSeconds)
    }

    @MainActor
    func testVerifyAutoCheckDefaultsOff() {
        let store = PreferencesStore(defaults: defaults)
        XCTAssertFalse(store.verifyAutoCheckEnabled)
        XCTAssertEqual(store.verifyCheckIntervalSeconds, 604_800)

        store.verifyAutoCheckEnabled = true
        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertTrue(reloaded.verifyAutoCheckEnabled)
        // The hidden Guardian preference is a separate key.
        XCTAssertFalse(reloaded.guardianAutoScrubEnabled)
    }

    @MainActor
    func testVerifyIntervalAcceptsWeekOrMonthOnly() {
        let store = PreferencesStore(defaults: defaults)

        store.verifyCheckIntervalSeconds = 2_592_000
        XCTAssertEqual(store.verifyCheckIntervalSeconds, 2_592_000)
        XCTAssertEqual(PreferencesStore(defaults: defaults).verifyCheckIntervalSeconds, 2_592_000)

        store.verifyCheckIntervalSeconds = 86_400
        XCTAssertEqual(store.verifyCheckIntervalSeconds, 604_800)
        XCTAssertEqual(PreferencesStore(defaults: defaults).verifyCheckIntervalSeconds, 604_800)

        store.verifyCheckIntervalSeconds = 604_800
        XCTAssertEqual(store.verifyCheckIntervalSeconds, 604_800)

        // Any other stored value reads as a week.
        for stored in [0, -1, 1, 3_600, 1_000_000, 2_592_001] {
            defaults.set(stored, forKey: "verifyCheckIntervalSeconds")
            XCTAssertEqual(PreferencesStore(defaults: defaults).verifyCheckIntervalSeconds, 604_800, "\(stored)")
        }
    }

    @MainActor
    func testGuardianPreferencesPersistAcrossReinit() {
        let store = PreferencesStore(defaults: defaults)
        store.guardianAutoScrubEnabled = true
        store.guardianAutoMirrorEnabled = true
        store.guardianNotifyOnBitRot = false
        store.guardianScrubIntervalSeconds = 86_400

        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertTrue(reloaded.guardianAutoScrubEnabled)
        XCTAssertTrue(reloaded.guardianAutoMirrorEnabled)
        XCTAssertFalse(reloaded.guardianNotifyOnBitRot)
        XCTAssertEqual(reloaded.guardianScrubIntervalSeconds, 86_400)
    }

    @MainActor
    func testManualSourceItemPathsRoundTrip() {
        let store = PreferencesStore(defaults: defaults)
        XCTAssertEqual(store.manualSourceItemPaths, [])

        store.manualSourceItemPaths = ["/tmp/b", "/tmp/a"]

        XCTAssertEqual(defaults.stringArray(forKey: "manualSourceItemPaths"), ["/tmp/b", "/tmp/a"])
        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.manualSourceItemPaths, ["/tmp/b", "/tmp/a"])
    }

    @MainActor
    func testPersistsScalarPreferencesAcrossReinit() {
        let store = PreferencesStore(defaults: defaults)
        store.workerCount = 12
        store.verifyCopies = true
        store.parallelTransferEnabled = true
        store.lastManualSourcePath = "/tmp/source"
        store.lastManualDestinationPath = "/tmp/destination"
        store.lastDeduplicateDestinationPath = "/tmp/dedupe"
        store.lastSelectedProfileName = "travel"
        store.dedupePerceptualVideoMatchingEnabled = true

        let reloaded = PreferencesStore(defaults: defaults)

        XCTAssertEqual(reloaded.workerCount, 12)
        XCTAssertTrue(reloaded.verifyCopies)
        XCTAssertTrue(reloaded.parallelTransferEnabled)
        XCTAssertEqual(reloaded.lastManualSourcePath, "/tmp/source")
        XCTAssertEqual(reloaded.lastManualDestinationPath, "/tmp/destination")
        XCTAssertEqual(reloaded.lastDeduplicateDestinationPath, "/tmp/dedupe")
        XCTAssertEqual(reloaded.lastSelectedProfileName, "travel")
        XCTAssertTrue(reloaded.dedupePerceptualVideoMatchingEnabled)
    }

    @MainActor
    func testPerceptualVideoIsOffByDefaultAndExactPresetSuppressesIt() {
        let store = PreferencesStore(defaults: defaults)
        XCTAssertFalse(store.dedupePerceptualVideoMatchingEnabled)
        XCTAssertFalse(store.makeDeduplicateConfiguration(destinationPath: "/tmp/dest", folderRules: Self.noFolderRules).perceptualVideoMatchingEnabled)

        store.dedupePerceptualVideoMatchingEnabled = true
        store.dedupeSimilarityPreset = .balanced
        let balanced = store.makeDeduplicateConfiguration(destinationPath: "/tmp/dest", folderRules: Self.noFolderRules)
        XCTAssertTrue(balanced.perceptualVideoMatchingEnabled)
        XCTAssertEqual(balanced.videoPerceptualMatchConfiguration, VideoPerceptualMatchConfiguration())

        store.dedupeSimilarityPreset = .strict
        XCTAssertFalse(store.makeDeduplicateConfiguration(destinationPath: "/tmp/dest", folderRules: Self.noFolderRules).perceptualVideoMatchingEnabled)
    }

    @MainActor
    func testPerceptualVideoMatchingDefaultsOffAndPlumbsIntoConfiguration() {
        let store = PreferencesStore(defaults: defaults)
        // Off by default so a fresh install never decodes video unasked.
        XCTAssertFalse(store.dedupePerceptualVideoMatchingEnabled)
        XCTAssertFalse(
            store.makeDeduplicateConfiguration(destinationPath: "/tmp/dest", folderRules: Self.noFolderRules).perceptualVideoMatchingEnabled
        )

        store.dedupePerceptualVideoMatchingEnabled = true
        XCTAssertTrue(
            store.makeDeduplicateConfiguration(destinationPath: "/tmp/dest", folderRules: Self.noFolderRules).perceptualVideoMatchingEnabled
        )

        // Survives a reload from the same defaults.
        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertTrue(reloaded.dedupePerceptualVideoMatchingEnabled)
    }

    private static let noFolderRules = ResolvedDeduplicateFolderRules(
        protectedFolders: [],
        preferredFolders: [],
        problems: []
    )

    @MainActor
    func testMakeDeduplicateConfigurationCarriesTheResolvedFolders() {
        let store = PreferencesStore(defaults: defaults)
        let rules = ResolvedDeduplicateFolderRules(
            protectedFolders: ["/tmp/dest/Albums/Best Of", "/tmp/dest/Family"],
            preferredFolders: ["/tmp/dest/Originals"],
            problems: [.protectedFolderMissing(relativePath: "Family")]
        )

        let configuration = store.makeDeduplicateConfiguration(destinationPath: "/tmp/dest", folderRules: rules)
        XCTAssertEqual(configuration.protectedFolders, ["/tmp/dest/Albums/Best Of", "/tmp/dest/Family"])
        XCTAssertEqual(configuration.destinationPath, "/tmp/dest")

        let plain = store.makeDeduplicateConfiguration(destinationPath: "/tmp/dest", folderRules: Self.noFolderRules)
        XCTAssertEqual(plain.protectedFolders, [])
    }

    @MainActor
    func testLogBufferCapacityClampsToConfiguredBounds() {
        let store = PreferencesStore(defaults: defaults)

        store.logBufferCapacity = 1
        XCTAssertEqual(store.logBufferCapacity, PreferencesStore.minimumLogCapacity)

        store.logBufferCapacity = PreferencesStore.maximumLogCapacity + 500
        XCTAssertEqual(store.logBufferCapacity, PreferencesStore.maximumLogCapacity)
    }

    @MainActor
    func testBookmarkRoundTripAndRemoval() {
        let store = PreferencesStore(defaults: defaults)
        let bookmark = FolderBookmark(
            key: "manual.source",
            path: "/Volumes/Card",
            data: Data([0x01, 0x02, 0x03])
        )

        store.storeBookmark(bookmark)
        XCTAssertEqual(store.bookmark(for: "manual.source"), bookmark)

        store.removeBookmark(for: "manual.source")
        XCTAssertNil(store.bookmark(for: "manual.source"))
    }

    // MARK: - Schema migration framework

    @MainActor
    func testInitOnFreshDefaultsStampsCurrentSchemaVersion() {
        XCTAssertEqual(PreferencesStore.storedSchemaVersion(in: defaults), 0)
        _ = PreferencesStore(defaults: defaults)
        XCTAssertEqual(
            PreferencesStore.storedSchemaVersion(in: defaults),
            PreferencesStore.currentPreferencesSchemaVersion
        )
    }

    @MainActor
    func testRunPendingMigrationsIsIdempotentOnAlreadyCurrentDefaults() {
        // First init writes the version.
        _ = PreferencesStore(defaults: defaults)
        // Second invocation is a no-op (current == target).
        PreferencesStore.runPendingMigrations(in: defaults)
        XCTAssertEqual(
            PreferencesStore.storedSchemaVersion(in: defaults),
            PreferencesStore.currentPreferencesSchemaVersion
        )
    }

    @MainActor
    func testLegacyDefaultsWithoutVersionAreMigratedWithoutLosingValues() {
        // Simulate a pre-versioning install: stored values exist but the
        // schema-version key is absent. Construction must seed the
        // version while leaving every existing value intact.
        defaults.set(20, forKey: "workerCount")
        defaults.set("/legacy/source", forKey: "lastManualSourcePath")
        XCTAssertEqual(PreferencesStore.storedSchemaVersion(in: defaults), 0)

        let store = PreferencesStore(defaults: defaults)

        XCTAssertEqual(
            PreferencesStore.storedSchemaVersion(in: defaults),
            PreferencesStore.currentPreferencesSchemaVersion
        )
        XCTAssertEqual(store.workerCount, 20)
        XCTAssertEqual(store.lastManualSourcePath, "/legacy/source")
    }
}
