import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Safety rules checked at the end of a feature instead of inside one part of it, over every
/// combination of a small input space, with the settings the app really uses.
///
/// Each of these rules once held in the part that was tested and failed in the feature: the planner
/// preselected nothing but the store did; conflicting receipts were dropped but the next step trusted
/// the file; a failed save stopped the import only at a save interval the app does not use.
class SafetyRuleSweepTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SafetyRuleSweep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    // MARK: - Deduplicate: only what the person chose

    /// Whatever someone clicks, in whatever order, a photo in a group that is not safe to select
    /// automatically is only removed if they marked it Delete or accepted that group's suggestion.
    // AGENTS-INVARIANT: 6
    @MainActor
    func testNoSequenceOfReviewActionsRemovesAPhotoNobodyChose() async throws {
        var random = SplitMix(state: 0x5AFE_C11C)
        var plansWithRemovals = 0
        var problems: [String] = []
        for round in 0..<60 {
            let groups = (0..<3).map { group in
                Self.group(
                    named: "r\(round)g\(group)", count: 2 + Int(random.next() % 3),
                    confidence: [.high, .medium, .low, nil][Int(random.next() % 4)]
                )
            }
            let store = DeduplicateSessionStore(
                engine: MockDeduplicateEngine(clusters: groups),
                runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(
                    defaults: try XCTUnwrap(UserDefaults(suiteName: temporaryDefaultsSuiteName("SafetyRuleSweep")))
                ),
                reviewSnapshotStore: ForgetfulReviewStore()
            )
            store.startScan(configuration: DeduplicateConfiguration(destinationPath: "/sweep"))
            let ready = await waitForCondition { store.status == .readyToReview }
            XCTAssertTrue(ready)

            var chosen: Set<String> = []
            var actions: [String] = []
            for _ in 0..<8 {
                let group = groups[Int(random.next() % 3)]
                let photo = group.members[Int(random.next() % UInt64(group.members.count))]
                switch random.next() % 6 {
                case 0, 1:
                    store.setDecision(.keep, forPath: photo.path)
                    chosen.remove(photo.path)
                    actions.append("keep \(photo.path)")
                case 2:
                    store.setDecision(.delete, forPath: photo.path)
                    chosen.insert(photo.path)
                    actions.append("delete \(photo.path)")
                case 3:
                    store.approveCluster(group.id)
                    actions.append("approve \(group.members[0].path)")
                case 4:
                    store.acceptSuggestionsForCluster(group)
                    chosen.formUnion(group.members.map(\.path))
                    actions.append("accept \(group.members[0].path)")
                default:
                    store.keepAllInCluster(group)
                    chosen.subtract(group.members.map(\.path))
                    actions.append("keep all \(group.members[0].path)")
                }

                let removed = Set(store.reviewedDeletionPlan().items.map(\.path))
                if !removed.isEmpty { plansWithRemovals += 1 }
                for group in groups where group.annotation?.confidence != .high {
                    let unasked = removed.intersection(group.members.map(\.path)).subtracting(chosen)
                    if !unasked.isEmpty { problems.append("nobody chose to remove \(unasked.sorted()), after: \(actions)") }
                }
                for group in groups {
                    if removed.isSuperset(of: group.members.map(\.path)) {
                        problems.append("\(group.members[0].path)'s group was emptied, after: \(actions)")
                    }
                }
            }
        }
        XCTAssertEqual(problems.count, 0, "shortest: \(problems.min { $0.count < $1.count } ?? "")")
        XCTAssertGreaterThan(plansWithRemovals, 50, "the sweep hardly ever planned a removal, so it proves little")
    }

    private static func group(named name: String, count: Int, confidence: ConfidenceLevel?) -> DuplicateCluster {
        let members = (0..<count).map { PhotoCandidate(path: "/sweep/\(name)-\($0).jpg", size: 100, modificationTime: 0) }
        return DuplicateCluster(
            kind: .nearDuplicate, members: members, suggestedKeeperIDs: [members[0].id],
            bytesIfPruned: Int64(100 * (count - 1)),
            annotation: confidence.map { ClusterAnnotation(confidence: $0, matchReason: MatchReason(kind: .nearDuplicate)) }
        )
    }

    // MARK: - Verify: trust needs evidence

    /// Every way up to three receipts can describe one file, against every state the file can be in.
    /// Once a receipt exists, a file none of them describes is never trusted. Refusing is fine.
    // AGENTS-INVARIANT: 33
    func testAFileNoReceiptDescribesIsNeverTrusted() async throws {
        let versions = ["first", "second"]
        var trustedCases = 0
        for count in 0...3 {
            for combination in 0..<(1 << count) {
                let recorded = (0..<count).map { versions[(combination >> $0) & 1] }
                for current in versions + ["neither"] {
                    let label = "receipts \(recorded), file now \(current)"
                    let library = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    let state = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    let photo = library.appendingPathComponent("2024/photo.jpg")
                    var transfers: [[String: Any]] = []
                    for version in recorded {
                        try write(version, to: photo)
                        let hash = try FileIdentityHasher().hashIdentity(at: photo).rawValue
                        transfers.append(["source": "/src/photo.jpg", "dest": photo.path, "hash": hash])
                    }
                    try write(current, to: photo)
                    for (index, transfer) in transfers.enumerated() {
                        let receipt = try JSONSerialization.data(
                            withJSONObject: ["schemaVersion": 3, "status": "COMPLETED", "transfers": [transfer]] as [String: Any]
                        )
                        try write(
                            String(decoding: receipt, as: UTF8.self),
                            to: library.appendingPathComponent(".organize_logs/audit_receipt_2026010\(index + 1)_000000.json")
                        )
                    }

                    let identity = GuardianLibraryIdentity(libraryUUID: "sweep")
                    let engine = SwiftGuardianVerifyEngine(
                        probe: GuardianLibraryProbe(), receiptReader: GuardianVerifyReceiptReader(),
                        clock: { Date(timeIntervalSince1970: 1_700_000_000) }, stateDirectory: { _ in state }
                    )
                    let outcome = try await engine.verify(
                        libraryURL: library, libraryIdentity: identity, isCancelled: { false }
                    )
                    _ = try? await engine.startTracking(libraryURL: library, outcome: outcome, libraryIdentity: identity)

                    let store = try GuardianManifestStore(
                        url: state.appendingPathComponent("manifest.db"), libraryIdentity: identity
                    )
                    defer { store.close() }
                    let trusted = try store.loadKeyed()["2024/photo.jpg"]?.trustState == .trusted
                    if trusted { trustedCases += 1 }
                    if !recorded.isEmpty, !recorded.contains(current) {
                        XCTAssertFalse(trusted, "trusted a file that matches none of its receipts: \(label)")
                    }
                    if Set(recorded).count <= 1, recorded.first ?? current == current {
                        XCTAssertTrue(trusted, "evidence that agrees must still be enough: \(label)")
                    }
                }
            }
        }
        XCTAssertGreaterThan(trustedCases, 0)
    }

    // MARK: - Photos import: a finished import is recorded as finished

    /// Fails each save in turn, once or from then on, with the app's own save interval and with every
    /// save written. An import handed to a copy must be recorded on disk as ready, with every item.
    // AGENTS-INVARIANT: 22
    @MainActor
    func testAnImportIsOnlyHandedOnWhenItsRecordSaysItIsReady() async throws {
        let ids = ["a", "b", "c"]
        for usesAppInterval in [true, false] {
            for failingSave in 0...6 {
                for keepsFailing in [true, false] {
                    let label = "\(usesAppInterval ? "app interval" : "every save"), save \(failingSave) fails"
                        + (keepsFailing ? " and all later ones" : " once")
                    let staging = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    let store = importStore(
                        ids: ids, staging: staging,
                        checkpoints: FailingCheckpointStore(failingSave: failingSave, keepsFailing: keepsFailing),
                        usesAppInterval: usesAppInterval
                    )
                    let context = await store.prepareImport(
                        destination: .init(path: root.appendingPathComponent("dest").path, bookmarkKeys: ["k"])
                    )
                    if let context {
                        let record = PhotosImportFileCheckpointStore().load(in: context.stagingDirectoryURL)
                        XCTAssertEqual(record?.state, .ready, "handed on without a ready record: \(label)")
                        XCTAssertEqual(record?.completed.map(\.assetID), ids, "handed on with items unrecorded: \(label)")
                    } else {
                        XCTAssertNotEqual(failingSave, 0, "nothing failed, yet nothing was imported: \(label)")
                        XCTAssertNotNil(store.statusMessage, "stopped without saying why: \(label)")
                    }
                }
            }
        }
    }

    @MainActor
    private func importStore(
        ids: [String], staging: URL, checkpoints: FailingCheckpointStore, usesAppInterval: Bool
    ) -> PhotosImportStore {
        let assets = ids.map {
            PhotosAssetSummary(
                id: $0, mediaKind: .photo, creationDate: nil, pixelWidth: 1, pixelHeight: 1,
                originalFilename: "\($0).jpg", isFavorite: false, isCloudStoredOnly: false
            )
        }
        let album = PhotosAlbumSummary(id: "all", title: "all", kind: .allPhotos, approximateCount: ids.count)
        let catalog = FakePhotosCatalog(albums: [album], assetsByAlbum: ["all": assets])
        let factory: (any PhotosResourceExporting) -> PhotosExportExecutor = {
            PhotosExportExecutor(exporter: $0, timeZone: .gmt, freeSpaceProvider: { _ in nil })
        }
        // The first form must not name an interval: a default chosen for tests is what hid this once.
        let store = usesAppInterval
            ? PhotosImportStore(
                access: AlwaysAllowed(), catalog: catalog, exporter: PlainExporter(), stagingParentURL: staging,
                checkpointStore: checkpoints, exportExecutorFactory: factory
            )
            : PhotosImportStore(
                access: AlwaysAllowed(), catalog: catalog, exporter: PlainExporter(), stagingParentURL: staging,
                checkpointStore: checkpoints, exportExecutorFactory: factory, progressSaveInterval: 0
            )
        store.loadAlbumsIfAuthorized()
        for id in ids { store.toggleSelection(id) }
        return store
    }

    // MARK: - Takeout: a chosen date belongs to one file

    /// Chooses the Takeout date on each file in turn, through the review store as the app does. Nothing
    /// else may move, least of all another copy of the same photo.
    // AGENTS-INVARIANT: 38
    @MainActor
    func testChoosingOneTakeoutDateChangesNoOtherFile() async throws {
        let placed = [("First", "A.jpg"), ("Second", "A copy.jpg"), ("Second", "B.jpg"), ("Third", "C.jpg"), ("Third", "A again.jpg")]
        for chosenIndex in placed.indices {
            let builder = try TakeoutFixtureBuilder()
            defer { builder.remove() }
            var media: [URL] = []
            for (index, (folder, name)) in placed.enumerated() {
                let url = try builder.addMedia(name, in: folder)
                if name.hasPrefix("A "), let first = media.first { try Data(contentsOf: first).write(to: url) }
                _ = try builder.sidecar(for: url, takenAt: TakeoutFixtureBuilder.utc(2010 + index, 7, 21, 10))
                media.append(url)
            }
            let destination = builder.containerURL.appendingPathComponent("Destination", isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let planner = DryRunPlanner(dateResolver: FileDateResolver(
                metadataReader: builder.metadataReader, scanDateProvider: { TakeoutFixtureBuilder.scanDate }
            ))
            func rows() throws -> [String: PreviewReviewItem] {
                let items = try planOnSelectedPath(planner, sourceRoot: builder.takeoutURL, destinationRoot: destination).previewReviewItems
                return Dictionary(items.map { (URL(fileURLWithPath: $0.sourcePath).lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
            }

            let before = try rows()
            XCTAssertEqual(before.count, placed.count)
            let lines = try before.values.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
            let artifact = builder.containerURL.appendingPathComponent("preview_review_sweep.jsonl")
            try lines.joined(separator: "\n").write(to: artifact, atomically: true, encoding: .utf8)
            let store = PreviewReviewStore()
            await store.load(artifactPath: artifact.path, destinationRoot: destination.path)

            let chosenName = placed[chosenIndex].1
            let row = try XCTUnwrap(store.items.first { $0.sourcePath.hasSuffix("/" + chosenName) })
            let date = try XCTUnwrap(row.alternativeDate?.date, "no Takeout date was offered for \(chosenName)")
            await store.saveOverride(for: row, captureDate: date, eventName: nil, actionName: "Use Alternative Date")

            let after = try rows()
            XCTAssertEqual(after[chosenName]?.resolvedDate, date, "the choice on \(chosenName) was not used")
            for name in before.keys.sorted() where name != chosenName {
                XCTAssertEqual(
                    after[name]?.resolvedDate, before[name]?.resolvedDate, "choosing a date for \(chosenName) moved \(name)"
                )
                XCTAssertEqual(
                    after[name]?.alternativeDate, before[name]?.alternativeDate, "choosing for \(chosenName) changed the offer on \(name)"
                )
            }
        }
    }

    // MARK: - Free month: a pair is copied together or not yet

    /// Every allowance from nothing to everything, over days that mix pairs, sidecars and single files.
    // AGENTS-INVARIANT: 37
    func testNoAllowanceSplitsARawPair() throws {
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let names = [
            "IMG_20240615_103000.CR3", "IMG_20240615_103000.JPG", "IMG_20240615_103001.JPG",
            "IMG_20240615_103002.JPG", "IMG_20240615_103002.JPG.xmp", "IMG_20240615_103002.DNG",
            "IMG_20240616_090000.CR3", "IMG_20240616_090000.JPG", "IMG_20240616_090000.CR3.xmp",
        ]
        for name in names { try write("contents of \(name)", to: source.appendingPathComponent("trip/\(name)")) }
        let result = try planOnSelectedPath(DryRunPlanner(), sourceRoot: source, destinationRoot: destination)

        func stem(_ path: String) -> String { String(URL(fileURLWithPath: path).lastPathComponent.prefix(19)) }
        for limit in 0...(names.count + 1) {
            let chosen = FreeMonthBatchPlanner.select(from: result, monthKey: "2024-06", limit: limit).map(\.sourcePath)
            XCTAssertLessThanOrEqual(chosen.count, limit)
            for shot in Set(names.map(stem)) {
                let photos = names.filter { stem($0) == shot && !$0.hasSuffix(".xmp") }.count
                let copied = chosen.filter { stem($0) == shot && !$0.hasSuffix(".xmp") }.count
                XCTAssertTrue(copied == 0 || copied == photos, "limit \(limit) copies \(copied) of \(photos) files of \(shot)")
            }
        }
        XCTAssertEqual(
            FreeMonthBatchPlanner.select(from: result, monthKey: "2024-06", limit: result.copyJobs.count).count,
            result.copyJobs.count, "an allowance that covers the month must copy all of it"
        )
        XCTAssertGreaterThanOrEqual(result.copyJobs.count, 7, "the pairs were not planned, so this proves nothing")
    }
}

// MARK: - Stand-ins

private struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private struct ForgetfulReviewStore: DeduplicateReviewSnapshotStoring {
    func load(folderPath: String) -> DeduplicateReviewSnapshot? { nil }
    func save(_ snapshot: DeduplicateReviewSnapshot) throws {}
    func remove(folderPath: String) {}
}

private struct AlwaysAllowed: PhotosLibraryAccessing {
    func currentAuthorization() -> PhotosAuthorizationStatus { .authorized }
    func requestReadAccess() async -> PhotosAuthorizationStatus { .authorized }
}

private struct PlainExporter: PhotosResourceExporting {
    func originalResources(forAssetID id: String) async throws -> [PhotosExportableResource] {
        [PhotosExportableResource(assetID: id, resourceIndex: 0, fileExtension: "jpg", originalFilename: "\(id).jpg")]
    }
    func editedStillResource(forAssetID id: String) async throws -> PhotosExportableResource? { nil }
    func writeResource(_ resource: PhotosExportableResource, to destinationURL: URL) async throws {
        try Data("bytes of \(resource.assetID)".utf8).write(to: destinationURL)
    }
}

/// The real record store, with one save (counted from 1; 0 for none) failing like a full disk.
private final class FailingCheckpointStore: PhotosImportCheckpointStoring, @unchecked Sendable {
    private struct DiskFull: Error {}
    private let inner = PhotosImportFileCheckpointStore()
    private let lock = NSLock()
    private var saves = 0
    private let failingSave: Int
    private let keepsFailing: Bool

    init(failingSave: Int, keepsFailing: Bool) {
        self.failingSave = failingSave
        self.keepsFailing = keepsFailing
    }

    func load(in stagingDirectory: URL) -> PhotosImportCheckpoint? { inner.load(in: stagingDirectory) }
    func save(_ checkpoint: PhotosImportCheckpoint, in stagingDirectory: URL) throws {
        let number = lock.withLock { () -> Int in saves += 1; return saves }
        if failingSave > 0, number == failingSave || (keepsFailing && number > failingSave) { throw DiskFull() }
        try inner.save(checkpoint, in: stagingDirectory)
    }
    func remove(in stagingDirectory: URL) { inner.remove(in: stagingDirectory) }
}

/// The same tests through the entry points the app uses (LivePathSupport.swift).
final class SafetyRuleSweepLivePathTests: SafetyRuleSweepTests {}
