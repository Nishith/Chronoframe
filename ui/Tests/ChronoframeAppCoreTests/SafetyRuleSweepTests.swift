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
///
/// An invariant gets a sweep here when its rule spans several parts of a feature.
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

    /// A folder of its own under `root`, spelled as the engine reports paths (/private/var, not /var).
    private func realFolder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let real = try XCTUnwrap(realpath(url.path, nil))
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: true)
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
                access: AllowedPhotosLibrary(), catalog: catalog, exporter: NamedBytesPhotosExporter(), stagingParentURL: staging,
                checkpointStore: checkpoints, exportExecutorFactory: factory
            )
            : PhotosImportStore(
                access: AllowedPhotosLibrary(), catalog: catalog, exporter: NamedBytesPhotosExporter(), stagingParentURL: staging,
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
            let useLivePath = runsOnLivePath
            func rows() async throws -> [String: PreviewReviewItem] {
                let items = try await Self.planOnSelectedPathAsync(
                    runsOnLivePath: useLivePath,
                    planner, sourceRoot: builder.takeoutURL, destinationRoot: destination
                ).previewReviewItems
                return Dictionary(items.map { (URL(fileURLWithPath: $0.sourcePath).lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
            }

            let before = try await rows()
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

            let after = try await rows()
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

    // MARK: - A copy's account claims only what there is evidence for

    /// Every mix of the things that stop a file being copied or read, through the engine with the
    /// app's default settings. Then everything that reads the account afterwards (Undo, Find a Photo)
    /// is asked about copies it can no longer look at.
    // AGENTS-INVARIANT: 30
    @MainActor
    func testACopysAccountNeverClaimsMoreThanItsReceiptAndTheDisk() async throws {
        let manager = FileManager.default
        var verified = 0
        var held = 0
        for mask in 0..<32 {
            let alreadyThere = mask & 1 != 0
            let unreadableFile = mask & 2 != 0
            let unreadableFolder = mask & 4 != 0
            let blockedYear = mask & 8 != 0
            let sidecar = mask & 16 != 0
            let label = "already there \(alreadyThere), unreadable file \(unreadableFile), unreadable folder "
                + "\(unreadableFolder), blocked year \(blockedYear), sidecar \(sidecar)"

            let world = try realFolder("account-\(mask)")
            let source = world.appendingPathComponent("source", isDirectory: true)
            // Spelled as a chosen folder is (no /private prefix). Through a link, or with the prefix,
            // Undo miscounts an unreadable copy; see the test below.
            var destination = world.appendingPathComponent("destination", isDirectory: true)
            try manager.createDirectory(at: destination, withIntermediateDirectories: true)
            destination = destination.resolvingSymlinksInPath()
            var media = [
                "IMG_20240102_101010.jpg": "first", "IMG_20240103_101010.jpg": "second",
                "IMG_20230505_101010.jpg": "old", "IMG_20240104_101010.jpg": "perhaps unreadable",
                "locked/IMG_20240105_101010.jpg": "perhaps in an unreadable folder",
            ]
            if sidecar { media["IMG_20240102_101010.xmp"] = "rating" }
            for (name, text) in media { try write(text, to: source.appendingPathComponent(name)) }
            if alreadyThere { try write("second", to: destination.appendingPathComponent("2024/01/03/2024-01-03_001.jpg")) }
            let oldYear = destination.appendingPathComponent("2023", isDirectory: true)
            if blockedYear { try manager.createDirectory(at: oldYear, withIntermediateDirectories: true) }

            let restricted = [
                unreadableFile ? source.appendingPathComponent("IMG_20240104_101010.jpg") : nil,
                unreadableFolder ? source.appendingPathComponent("locked") : nil,
            ].compactMap { $0 }
            for url in restricted { try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path) }
            if blockedYear { try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: oldYear.path) }
            defer {
                for url in restricted + [oldYear, destination.appendingPathComponent("2024")] {
                    try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
                }
            }
            let before = FolderSnapshot(of: destination)

            let engine = SwiftOrganizerEngine(authorizer: UnrestrictedTrialAuthorizer())
            let run = try await engine.prepare(RunConfiguration(
                mode: .transfer, sourcePath: source.path, destinationPath: destination.path
            ))
            var summary: RunSummary?
            for try await event in try engine.start(run.preflight.configuration) {
                if case let .complete(value) = event { summary = value }
            }
            run.lease.release()
            for url in restricted { try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }

            let recordPath = try XCTUnwrap(summary?.artifacts.outcomeRecordPath, "no account was written: \(label)")
            let record = try RunOutcomeRecordIO.read(at: URL(fileURLWithPath: recordPath))
            let logs = destination.appendingPathComponent(".organize_logs")
            let receipts = try manager.contentsOfDirectory(atPath: logs.path)
                .filter { $0.hasPrefix("audit_receipt_") && $0.hasSuffix(".json") }
                .map { try RevertExecutor().loadReceipt(at: logs.appendingPathComponent($0)) }
            let listed = Dictionary(
                receipts.flatMap(\.transfers).map { ($0.source, $0.dest) }, uniquingKeysWith: { first, _ in first }
            )
            let items = Dictionary(record.items.map { ($0.sourcePath, $0) }, uniquingKeysWith: { first, _ in first })

            for item in record.items {
                let name = item.sourceName
                XCTAssertEqual(
                    item.outcome == .copiedVerified, listed[item.sourcePath] != nil,
                    "\(name) is \(item.outcome.rawValue) against what the receipt lists: \(label)"
                )
                if item.outcome == .copiedVerified {
                    verified += 1
                    XCTAssertEqual(item.destinationPath, listed[item.sourcePath], "\(name): \(label)")
                    XCTAssertEqual(
                        item.destinationPath.flatMap { manager.contents(atPath: $0) }, manager.contents(atPath: item.sourcePath),
                        "\(name) is called a verified copy and is not one: \(label)"
                    )
                } else {
                    held += 1
                }
                if item.outcome == .alreadyPresent {
                    let text = String(decoding: manager.contents(atPath: item.sourcePath) ?? Data(), as: UTF8.self)
                    XCTAssertTrue(before.contents.contains(text), "\(name) was not there before: \(label)")
                }
            }
            for name in media.keys {
                let path = source.appendingPathComponent(name).path
                let unassessed = record.exclusions.unassessedDirectories.contains { path.hasPrefix($0 + "/") }
                XCTAssertTrue(items[path] != nil || unassessed, "\(name) is not accounted for: \(label)")
            }
            if unreadableFile {
                let outcome = items[source.appendingPathComponent("IMG_20240104_101010.jpg").path]?.outcome
                XCTAssertTrue(outcome == .unreadable || outcome == .failed, "\(String(describing: outcome)): \(label)")
            }
            if unreadableFolder {
                XCTAssertFalse(record.exclusions.unassessedDirectories.isEmpty, "the folder is not reported: \(label)")
                XCTAssertFalse(record.isComplete, "called complete with a folder nobody looked in: \(label)")
            }

            // The copies from 2024 can no longer be looked at. Nothing may call them missing.
            let locked = destination.appendingPathComponent("2024", isDirectory: true)
            let underLock = listed.values.filter { $0.hasPrefix(locked.path + "/") }.count
            XCTAssertGreaterThan(underLock, 0, label)
            let lookup = MediaLookupStore(
                index: { try MediaLookupIndex(url: world.appendingPathComponent("lookup.db")) }
            )
            await lookup.ingest(
                from: try RunHistoryIndexer().index(destinationRoot: destination.path), destinationRoot: destination.path
            )
            try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
            lookup.query.nameContains = "IMG_"
            await lookup.search()
            let found = lookup.hits.filter { $0.destinationPath?.hasPrefix(locked.path + "/") == true }
            XCTAssertFalse(found.isEmpty, "Find a Photo knows none of the copies: \(label)")
            for hit in found {
                XCTAssertEqual(lookup.presence[hit.id], .unavailable, "\(hit.sourceName): \(label)")
            }

            var undone = RunMetrics()
            let receiptURL = URL(fileURLWithPath: try XCTUnwrap(summary?.artifacts.receiptPath))
            for try await event in try engine.revert(receiptURL: receiptURL, destinationRoot: destination.path) {
                if case let .complete(value) = event { undone = value.metrics }
            }
            XCTAssertEqual(undone.missingCount, 0, "Undo called a file it could not look at missing: \(label)")
            XCTAssertEqual(undone.unavailableCount, underLock, "not every locked copy was reported as unchecked: \(label)")
        }
        XCTAssertGreaterThan(verified, 32, "hardly anything was copied, so this proves little")
        XCTAssertGreaterThan(held, 32, "hardly anything was held back, so this proves little")
    }

    /// The same question with the destination reached through a link: a folder inside it cannot be
    /// read, so Undo cannot know what is in it.
    // AGENTS-INVARIANT: 30
    @MainActor
    func testUndoThroughALinkReportsAnUnreadableCopyAsUnchecked() async throws {
        let manager = FileManager.default
        let world = try realFolder("linked-account")
        let source = world.appendingPathComponent("source", isDirectory: true)
        let real = world.appendingPathComponent("real", isDirectory: true)
        let link = world.appendingPathComponent("destination", isDirectory: true)
        try write("first", to: source.appendingPathComponent("IMG_20240102_101010.jpg"))
        try manager.createDirectory(at: real, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: link, withDestinationURL: real)

        let engine = SwiftOrganizerEngine(authorizer: UnrestrictedTrialAuthorizer())
        let run = try await engine.prepare(RunConfiguration(mode: .transfer, sourcePath: source.path, destinationPath: link.path))
        var receipt: String?
        for try await event in try engine.start(run.preflight.configuration) {
            if case let .complete(summary) = event { receipt = summary.artifacts.receiptPath }
        }
        run.lease.release()

        let year = real.appendingPathComponent("2024", isDirectory: true)
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: year.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: year.path) }
        var undone = RunMetrics()
        let receiptURL = URL(fileURLWithPath: try XCTUnwrap(receipt))
        for try await event in try engine.revert(receiptURL: receiptURL, destinationRoot: link.path) {
            if case let .complete(summary) = event { undone = summary.metrics }
        }

        XCTAssertEqual(undone.revertedCount, 0)
        XCTAssertEqual(undone.missingCount, 0, "Undo called a file it could not look at missing")
        XCTExpectFailure("Undo through a link calls an unreadable copy outside the destination (tracker issue pending)") {
            XCTAssertEqual(undone.unavailableCount, 1, "the copy was not reported as unchecked")
            XCTAssertEqual(undone.skippedCount, 0, "the copy was reported as something else")
        }
    }

    // MARK: - Deduplicate: protected folders

    /// Protect a few folders, review at random with the settings the app starts with, sometimes change
    /// the list or a folder before cleaning up, and clean up through the real engine. Nothing in a
    /// protected folder moves; a list or folder that cannot be checked stops every removal.
    // AGENTS-INVARIANT: 35
    @MainActor
    func testNoCleanUpMovesAnythingOutOfAProtectedFolder() async throws {
        let manager = FileManager.default
        let folders = ["Keepers", "Keepers/Old", "Loose", "Raw", "Backup"]
        let files = [
            "Keepers/shot1.jpg": "one", "Loose/shot1 copy.jpg": "one",
            "Loose/shot2.jpg": "two", "Keepers/Old/shot2.jpg": "two",
            "Raw/IMG_9.CR3": "raw", "Raw/IMG_9.JPG": "developed",
            "Backup/IMG_9.CR3": "raw", "Backup/IMG_9.JPG": "developed", "Backup/IMG_9.xmp": "edits",
        ]
        enum Upset: CaseIterable { case none, protectMore, deleteProtected, damageList }
        var random = SplitMix(state: 0x0F01_DE25)
        var roundsThatRemoved = 0
        var roundsProtectingAndRemoving = 0
        var roundsBlocked = 0

        for round in 0..<32 {
            let world = try realFolder("protect-\(round)")
            let library = world.appendingPathComponent("library", isDirectory: true)
            for (name, text) in files { try write(text, to: library.appendingPathComponent(name)) }
            let rulesStore = DeduplicateFolderRulesFileStore(directory: world.appendingPathComponent("rules"))
            var rules = DeduplicateFolderRules(folderPath: library.path, savedAt: Date())
            var protected: [String] = []
            for folder in folders where random.below(3) == 0 {
                // A folder already covered by a protected one is refused, as in the app.
                let added: Void? = try? rules.addProtectedFolder(
                    library.appendingPathComponent(folder), root: library.path, now: Date()
                )
                if added != nil { protected.append(folder) }
            }
            try rulesStore.save(rules)
            func resolved() -> ResolvedDeduplicateFolderRules {
                DeduplicateFolderRulesResolver.resolve(rulesStore.load(folderPath: library.path), root: library.path)
            }

            let preferences = PreferencesStore(
                defaults: try XCTUnwrap(UserDefaults(suiteName: temporaryDefaultsSuiteName("SafetyRuleSweep")))
            )
            let store = DeduplicateSessionStore(
                engine: NativeDeduplicateEngine(
                    authorizer: UnrestrictedTrialAuthorizer(),
                    executor: DeduplicateExecutor(fileOperations: FolderTrash(root: world.appendingPathComponent("trash")))
                ),
                runHistoryStore: UserDefaultsDeduplicateRunHistoryStore(
                    defaults: try XCTUnwrap(UserDefaults(suiteName: temporaryDefaultsSuiteName("SafetyRuleSweep")))
                ),
                reviewSnapshotStore: ForgetfulReviewStore()
            )
            try manager.createDirectory(at: world.appendingPathComponent("trash"), withIntermediateDirectories: true)
            let atScan = resolved()
            store.startScan(
                configuration: preferences.makeDeduplicateConfiguration(destinationPath: library.path, folderRules: atScan),
                folderRules: atScan
            )
            let ready = await waitForCondition(timeoutNanoseconds: 60_000_000_000) { store.status == .readyToReview }
            XCTAssertTrue(ready, "round \(round): \(store.status)")

            var actions: [String] = []
            for _ in 0..<8 where !store.clusters.isEmpty {
                let cluster = store.clusters[random.below(store.clusters.count)]
                let member = cluster.members[random.below(cluster.members.count)]
                let name = String(member.path.dropFirst(library.path.count + 1))
                switch random.below(5) {
                case 0: store.setDecision(.delete, forPath: member.path); actions.append("delete \(name)")
                case 1: store.setDecision(.keep, forPath: member.path); actions.append("keep \(name)")
                case 2, 3: store.acceptSuggestionsForCluster(cluster); actions.append("accept \(name)")
                default: store.approveCluster(cluster.id); actions.append("approve \(name)")
                }
            }

            let upset = Upset.allCases[random.below(Upset.allCases.count)]
            switch upset {
            case .none:
                break
            case .protectMore:
                let folder = folders[random.below(folders.count)]
                let added: Void? = try? rules.addProtectedFolder(
                    library.appendingPathComponent(folder), root: library.path, now: Date()
                )
                if added != nil { protected.append(folder) }
                try rulesStore.save(rules)
            case .deleteProtected:
                if let folder = protected.first {
                    // Moved out of the library, so what was protected is still there to check.
                    try manager.moveItem(
                        at: library.appendingPathComponent(folder), to: world.appendingPathComponent("moved-away")
                    )
                }
            case .damageList:
                for name in (try? manager.contentsOfDirectory(atPath: world.appendingPathComponent("rules").path)) ?? [] {
                    try write("{", to: world.appendingPathComponent("rules/\(name)"))
                }
            }
            let before = FolderSnapshot(of: library)

            // As the app does: the list is read again immediately before anything moves.
            let now = resolved()
            store.applyFolderRules(now, forRoot: library.path)
            let listExists = !((try? manager.contentsOfDirectory(atPath: world.appendingPathComponent("rules").path)) ?? []).isEmpty
            let mustStop = (upset == .damageList && listExists) || (upset == .deleteProtected && !protected.isEmpty)
            let started = store.commitReviewed(
                configuration: preferences.makeDeduplicateConfiguration(destinationPath: library.path, folderRules: now)
            )
            if started {
                let ended = await waitForCondition(timeoutNanoseconds: 60_000_000_000) { store.status != .committing }
                XCTAssertTrue(ended, "round \(round): \(store.status)")
            }
            let after = FolderSnapshot(of: library)
            let removed = before.difference(to: after)
            let label = "round \(round), protected \(protected), \(upset), after \(actions)"

            if mustStop {
                roundsBlocked += 1
                XCTAssertEqual(removed, [], "removed although protection could not be checked: \(label)")
            }
            let touched = removed.filter { path in protected.contains { path == $0 || path.hasPrefix($0 + "/") } }
            XCTAssertEqual(touched, [], "moved out of a protected folder: \(label)")
            if !removed.isEmpty {
                roundsThatRemoved += 1
                if !protected.isEmpty { roundsProtectingAndRemoving += 1 }
            }
        }
        XCTAssertGreaterThan(roundsThatRemoved, 6, "clean-ups hardly ever removed anything, so this proves little")
        XCTAssertGreaterThan(roundsProtectingAndRemoving, 2, "removal was hardly ever tried beside a protected folder")
        XCTAssertGreaterThan(roundsBlocked, 3, "the fail-closed cases were hardly reached")
    }

    // MARK: - Camera clock: the preview is the plan

    /// Every correction against every selection, over a folder with a RAW pair, an identical twin and a
    /// photo already in the library: preview, correct, rebuild, copy, undo. What the sheet promised is
    /// what the planner then does, and no source file is touched.
    // AGENTS-INVARIANT: 36
    @MainActor
    func testACameraClockCorrectionIsWhatThePlannerThenDoesAndTouchesNoSourceFile() async throws {
        let manager = FileManager.default
        let corrections: [BatchClockCorrection] = [
            .shift(seconds: 3_600), .shift(seconds: -40 * 86_400), .assignDay(year: 2019, month: 7, day: 4),
        ]
        var checkedRows = 0
        for (number, correction) in corrections.enumerated() {
            for chosen in [nil, "A", "B"] {
                let label = "\(correction), \(chosen ?? "everything")"
                let world = try realFolder("clock-\(number)-\(chosen ?? "all")")
                let source = world.appendingPathComponent("source", isDirectory: true)
                let destination = world.appendingPathComponent("destination", isDirectory: true)
                let files = [
                    "A/IMG_20240102_101010.CR3": "raw", "A/IMG_20240102_101010.JPG": "developed",
                    "A/IMG_20240101_003000.jpg": "just after new year", "B/IMG_20240615_103000.jpg": "summer",
                    "B/IMG_20240101_003000.jpg": "just after new year", "B/IMG_20230505_101010.jpg": "already there",
                ]
                for (name, text) in files { try write(text, to: source.appendingPathComponent(name)) }
                try write("already there", to: destination.appendingPathComponent("2023/05/05/2023-05-05_001.jpg"))
                func sourceState() throws -> [String: String] {
                    var state: [String: String] = [:]
                    for name in (try manager.subpathsOfDirectory(atPath: source.path)) {
                        let url = source.appendingPathComponent(name)
                        let modified = try manager.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
                        state[name] = "\(manager.contents(atPath: url.path).map { String(decoding: $0, as: UTF8.self) } ?? "folder") \(String(describing: modified))"
                    }
                    return state
                }
                let original = try sourceState()

                let engine = SwiftOrganizerEngine(authorizer: UnrestrictedTrialAuthorizer())
                let configuration = RunConfiguration(mode: .preview, sourcePath: source.path, destinationPath: destination.path)
                func preview(into store: PreviewReviewStore) async throws {
                    await store.resetAfterPendingWrites()
                    let run = try await engine.prepare(configuration)
                    defer { run.lease.release() }
                    var artifact: String?
                    for try await event in try engine.start(run.preflight.configuration) {
                        if case let .complete(summary) = event { artifact = summary.artifacts.previewReviewPath }
                    }
                    await store.load(
                        artifactPath: try XCTUnwrap(artifact), destinationRoot: destination.path,
                        sourceRoot: source.path, folderStructure: configuration.folderStructure
                    )
                }
                func planned(_ store: PreviewReviewStore) -> [String: PreviewReviewItem] {
                    Dictionary(store.items.map { ($0.sourcePath, $0) }, uniquingKeysWith: { first, _ in first })
                }

                let store = PreviewReviewStore()
                try await preview(into: store)
                let first = planned(store)
                XCTAssertEqual(first.count, files.count, label)
                let context = BatchClockContext(
                    sourceRoot: source.path, destinationRoot: destination.path,
                    folderStructure: configuration.folderStructure
                )
                let sheet = BatchClockPlanner.preview(
                    items: store.items,
                    selection: BatchClockSelection(folders: chosen.map { [source.appendingPathComponent($0).path] } ?? []),
                    correction: correction,
                    partners: await BatchClockUnits.partners(for: store.items.map(\.sourcePath)),
                    context: context
                )
                let applied = await store.applyBatch(sheet, correction: correction)
                XCTAssertNotNil(applied, "\(label): \(store.batchMessage ?? "")")
                XCTAssertTrue(store.isStale, "the old plan may still be copied: \(label)")

                try await preview(into: store)
                XCTAssertFalse(store.isStale, label)
                let rebuilt = planned(store)
                let changing = sheet.rows.filter { $0.outcome == .changes }
                XCTAssertFalse(changing.isEmpty, "nothing was corrected: \(label)")
                for (path, item) in rebuilt {
                    let name = String(path.dropFirst(source.path.count + 1))
                    if let row = changing.first(where: { $0.sourcePath == path }) {
                        checkedRows += 1
                        XCTAssertEqual(item.resolvedDate, row.newDate, "\(name): \(label)")
                        XCTAssertEqual(
                            item.plannedDestinationPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path },
                            row.newFolder, "\(name) is planned elsewhere than the sheet showed: \(label)"
                        )
                    } else {
                        XCTAssertEqual(item.resolvedDate, first[path]?.resolvedDate, "\(name) moved unasked: \(label)")
                    }
                }

                let transfer = try await engine.prepare(RunConfiguration(
                    mode: .transfer, sourcePath: source.path, destinationPath: destination.path
                ))
                var receiptPath: String?
                for try await event in try engine.start(transfer.preflight.configuration) {
                    if case let .complete(summary) = event { receiptPath = summary.artifacts.receiptPath }
                }
                transfer.lease.release()
                let receipt = try RevertExecutor().loadReceipt(at: URL(fileURLWithPath: try XCTUnwrap(receiptPath)))
                for copy in receipt.transfers {
                    guard let row = changing.first(where: { $0.sourcePath == copy.source }) else { continue }
                    // An identical twin is filed under Duplicate, inside the same dated folders.
                    let folder = URL(fileURLWithPath: copy.dest).deletingLastPathComponent().path
                    let dated = row.newFolder.map { String($0.dropFirst(destination.path.count + 1)) } ?? ""
                    XCTAssertTrue(
                        folder.hasSuffix(dated.replacingOccurrences(of: "Duplicate/", with: "")),
                        "\(row.fileName) was copied to \(folder), not \(dated): \(label)"
                    )
                }

                let undone = await store.undoLastBatch()
                XCTAssertEqual(undone?.keptBecauseChanged, 0, label)
                XCTAssertTrue(store.isStale, "the corrected plan may still be copied after Undo: \(label)")
                try await preview(into: store)
                for (path, item) in planned(store) {
                    XCTAssertEqual(item.resolvedDate, first[path]?.resolvedDate, "Undo did not give the date back: \(label)")
                }
                XCTAssertEqual(try sourceState(), original, "a source file or its dates changed: \(label)")
            }
        }
        XCTAssertGreaterThan(checkedRows, 20, "the corrections hardly reached any file")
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
                let unit = names.filter { stem($0) == shot }.count
                let copied = chosen.filter { stem($0) == shot }.count
                XCTAssertTrue(copied == 0 || copied == unit, "limit \(limit) copies \(copied) of \(unit) files of \(shot)")
            }
        }
        XCTAssertEqual(
            FreeMonthBatchPlanner.select(from: result, monthKey: "2024-06", limit: result.copyJobs.count).count,
            result.copyJobs.count, "an allowance that covers the month must copy all of it"
        )
        XCTAssertEqual(result.copyJobs.count, names.count, "every pair and companion must be planned")
    }
}

// MARK: - Stand-ins

private struct ForgetfulReviewStore: DeduplicateReviewSnapshotStoring {
    func load(folderPath: String) -> DeduplicateReviewSnapshot? { nil }
    func save(_ snapshot: DeduplicateReviewSnapshot) throws {}
    func remove(folderPath: String) {}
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
