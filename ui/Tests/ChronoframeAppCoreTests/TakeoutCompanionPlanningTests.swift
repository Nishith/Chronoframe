import Foundation
import XCTest
@testable import ChronoframeCore

/// A matched Google Takeout `.json` is planned as an ordinary companion copy
/// job beside its photo (CONTRACTS C-07). Every planner test runs `plan` and
/// `planAsync` over the same fixture folder.
final class TakeoutCompanionPlanningTests: XCTestCase {
    private var builders: [TakeoutFixtureBuilder] = []

    override func setUpWithError() throws {
        builders = []
    }

    override func tearDownWithError() throws {
        for builder in builders {
            builder.remove()
        }
        builders = []
    }

    // MARK: - Helpers

    private func makeBuilder() throws -> TakeoutFixtureBuilder {
        let builder = try TakeoutFixtureBuilder()
        builders.append(builder)
        return builder
    }

    private func destination(for builder: TakeoutFixtureBuilder) throws -> URL {
        let url = builder.containerURL.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func planner(for builder: TakeoutFixtureBuilder) -> DryRunPlanner {
        DryRunPlanner(
            dateResolver: FileDateResolver(
                metadataReader: builder.metadataReader,
                scanDateProvider: { TakeoutFixtureBuilder.scanDate }
            )
        )
    }

    /// Plans with both entry points and checks they agree on the companion
    /// outputs before handing one result back.
    private func planBoth(
        _ builder: TakeoutFixtureBuilder,
        destination: URL
    ) async throws -> DryRunPlanningResult {
        let planner = planner(for: builder)
        let sync = try planner.plan(sourceRoot: builder.takeoutURL, destinationRoot: destination)
        let async = try await planner.planAsync(sourceRoot: builder.takeoutURL, destinationRoot: destination)
        XCTAssertEqual(sync.transfers, async.transfers)
        XCTAssertEqual(sync.companionOwners, async.companionOwners)
        XCTAssertEqual(sync.copyPlan.unresolvedCompanions, async.copyPlan.unresolvedCompanions)
        return async
    }

    private func transfer(_ url: URL, in result: DryRunPlanningResult) throws -> PlannedTransfer {
        try XCTUnwrap(
            result.transfers.first { $0.sourcePath == url.path },
            "no planned transfer for \(url.lastPathComponent)"
        )
    }

    private func fileName(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    private func directory(_ path: String) -> String {
        URL(fileURLWithPath: path).deletingLastPathComponent().path
    }

    // MARK: - Planning

    func testMatchedSidecarIsPlannedBesideItsPhoto() async throws {
        let builder = try makeBuilder()
        let files = try builder.tf01Plain()
        let photo = try XCTUnwrap(files.media.first)
        let sidecar = try XCTUnwrap(files.sidecars.first)

        let result = try await planBoth(builder, destination: try destination(for: builder))

        let photoJob = try transfer(photo, in: result)
        let sidecarJob = try transfer(sidecar, in: result)
        XCTAssertEqual(result.transfers.count, 2)
        XCTAssertEqual(sidecarJob.destinationPath, photoJob.destinationPath + ".json")
        XCTAssertEqual(fileName(sidecarJob.destinationPath), "2019-06-03_001.jpg.json")
        XCTAssertEqual(directory(sidecarJob.destinationPath), directory(photoJob.destinationPath))
        XCTAssertEqual(sidecarJob.dateBucket, photoJob.dateBucket)
        XCTAssertEqual(sidecarJob.isDuplicate, photoJob.isDuplicate)
        XCTAssertEqual(sidecarJob.identity, try FileIdentityHasher().hashIdentity(at: sidecar))
        XCTAssertEqual(result.companionOwners, [sidecar.path: photo.path])
        XCTAssertEqual(result.copyPlan.unresolvedCompanions, [])
        XCTAssertEqual(result.takeout.matchedSidecars, 1)
    }

    func testSupplementalFormKeepsItsSuffixAndShortenedFormsTakeTheCanonicalOne() async throws {
        let builder = try makeBuilder()
        let supplemental = try builder.tf02Supplemental()            // TF-02
        let legacy = try builder.tf03LegacyShortened()               // TF-03
        let cutInsideSuffix = try builder.tf04SupplementalShortened()  // TF-04
        let cutInsideName = try builder.tf04bSupplementalCutShortName() // TF-04b

        let result = try await planBoth(builder, destination: try destination(for: builder))

        let expected: [(TakeoutFixtureFiles, String)] = [
            (supplemental, ".supplemental-metadata.json"),
            (legacy, ".json"),
            (cutInsideSuffix, ".supplemental-metadata.json"),
            (cutInsideName, ".json"),
        ]
        XCTAssertEqual(result.transfers.count, 8)
        for (files, suffix) in expected {
            let photoJob = try transfer(try XCTUnwrap(files.media.first), in: result)
            let sidecarJob = try transfer(try XCTUnwrap(files.sidecars.first), in: result)
            XCTAssertEqual(sidecarJob.destinationPath, photoJob.destinationPath + suffix)
            XCTAssertEqual(directory(sidecarJob.destinationPath), directory(photoJob.destinationPath))
        }
        XCTAssertEqual(result.copyPlan.unresolvedCompanions, [])
    }

    // AGENTS-INVARIANT: 4
    func testSidecarFollowsItsPhotosCollisionName() async throws {
        let builder = try makeBuilder()
        let files = try builder.tf17Collision()   // the same photo name in two folders, one date
        let destinationRoot = try destination(for: builder)

        let result = try await planBoth(builder, destination: destinationRoot)

        XCTAssertEqual(result.transfers.count, 4)
        var photoNames: Set<String> = []
        for (photo, sidecar) in zip(files.media, files.sidecars) {
            let photoJob = try transfer(photo, in: result)
            let sidecarJob = try transfer(sidecar, in: result)
            XCTAssertEqual(sidecarJob.destinationPath, photoJob.destinationPath + ".json")
            photoNames.insert(fileName(photoJob.destinationPath))
        }
        // The two photos could not both take the first name, so their sidecars
        // carry two different names too.
        XCTAssertEqual(photoNames.count, 2)
        XCTAssertEqual(
            Set(result.transfers.map { $0.destinationPath.lowercased() }).count,
            result.transfers.count
        )
        XCTAssertEqual(result.copyPlan.unresolvedCompanions, [])

        // A photo already holding the first name in the destination moves both
        // names on, and the sidecars still follow their photos.
        let taken = result.transfers.first { $0.sourcePath == files.media[0].path }
        let takenPath = try XCTUnwrap(taken).destinationPath
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: directory(takenPath)),
            withIntermediateDirectories: true
        )
        try Data("a different photo".utf8).write(to: URL(fileURLWithPath: takenPath))
        let again = try await planBoth(builder, destination: destinationRoot)
        for (photo, sidecar) in zip(files.media, files.sidecars) {
            let photoJob = try transfer(photo, in: again)
            XCTAssertNotEqual(photoJob.destinationPath, takenPath)
            XCTAssertEqual(try transfer(sidecar, in: again).destinationPath, photoJob.destinationPath + ".json")
        }
    }

    // AGENTS-INVARIANT: 4
    func testExistingDestinationNameSkipsTheSidecarNotThePhoto() async throws {
        let builder = try makeBuilder()
        let destinationRoot = try destination(for: builder)
        let files = try builder.tf18ExistingDestination(destinationRoot: destinationRoot)   // TF-18
        let photo = try XCTUnwrap(files.media.first)
        let sidecar = try XCTUnwrap(files.sidecars.first)
        let existing = destinationRoot.appendingPathComponent("2019/06/03/2019-06-03_001.jpg.json")

        let result = try await planBoth(builder, destination: destinationRoot)

        XCTAssertEqual(result.transfers.map(\.sourcePath), [photo.path])
        XCTAssertEqual(
            try transfer(photo, in: result).destinationPath,
            destinationRoot.appendingPathComponent("2019/06/03/2019-06-03_001.jpg").path
        )
        XCTAssertEqual(
            result.copyPlan.unresolvedCompanions,
            [UnresolvedCompanion(sourcePath: sidecar.path, reason: .nameTaken)]
        )
        XCTAssertEqual(result.companionOwners, [:])
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "already here\n")
    }

    // AGENTS-INVARIANT: TKO-A
    func testAmbiguousSidecarIsListedNotCopied() throws {
        // Two photos whose names differ only by case cannot coexist on this
        // volume (D-TKO-111), so the ambiguity is handed in as the resolver's
        // own result and driven through the same merge and plan steps the
        // planner uses.
        let photo = "/src/Photos from 2019/IMG_1.jpg"
        let ambiguous = "/src/Photos from 2019/IMG_1.jpg.json"
        let ownerTransfer = PlannedTransfer(
            sourcePath: photo,
            destinationPath: "/dst/2019/06/03/2019-06-03_001.jpg",
            identity: FileIdentity(size: 5, digest: "photo"),
            dateBucket: "2019-06-03",
            isDuplicate: false
        )
        var takeout = TakeoutResolution()
        takeout.ambiguous = [UnresolvedCompanion(sourcePath: ambiguous, reason: .multipleOwners)]

        let merged = CompanionResolver.merging(
            CompanionResolver.resolve(companionPaths: [], mediaPaths: [photo]),
            takeout: takeout
        )
        XCTAssertEqual(merged.ownersByCompanion, [:])
        XCTAssertEqual(merged.takeoutSuffixByCompanion, [:])
        XCTAssertEqual(merged.unresolved, [UnresolvedCompanion(sourcePath: ambiguous, reason: .multipleOwners)])

        var identityRequests: [String] = []
        let planned = CompanionResolver.plan(
            ownerTransfers: [ownerTransfer],
            resolution: merged,
            identity: { identityRequests.append($0); return FileIdentity(size: 1, digest: "x") },
            fileExists: { _ in false }
        )
        XCTAssertEqual(planned.transfers, [])
        XCTAssertEqual(planned.companionOwners, [:])
        XCTAssertEqual(planned.unresolved, [UnresolvedCompanion(sourcePath: ambiguous, reason: .multipleOwners)])
        XCTAssertEqual(identityRequests, [], "an ambiguous sidecar is never read or hashed for copying")
    }

    // AGENTS-INVARIANT: 30
    func testAmbiguousSidecarGetsExactlyOneOutcomeInTheCopySummary() {
        let ambiguous = "/src/Photos from 2019/IMG_1.jpg.json"
        let unmatched = "/src/Photos from 2019/metadata.json"
        var takeout = TakeoutResolution()
        takeout.ambiguous = [UnresolvedCompanion(sourcePath: ambiguous, reason: .multipleOwners)]
        takeout.unmatched = [unmatched]

        var exclusions = RunDiscoveryExclusions()
        for item in takeout.leftOutExclusions {
            exclusions.record(item)
        }
        let merged = CompanionResolver.merging(CompanionResolver.Resolution(), takeout: takeout)
        let record = RunOutcomeRecordBuilder.build(RunOutcomeRecordBuilder.Input(
            runID: UUID(),
            scope: .full,
            sourceRoot: "/src",
            destinationRoot: "/dst",
            startedAt: Date(timeIntervalSince1970: 0),
            finishedAt: Date(timeIntervalSince1970: 1),
            runStatus: "finished",
            unresolvedCompanions: merged.unresolved,
            exclusions: exclusions
        ))

        let outcomes = record.items.filter { $0.sourcePath == ambiguous }
        XCTAssertEqual(outcomes.map(\.outcome), [.companionNotCopied])
        XCTAssertEqual(outcomes.first?.detail, UnresolvedCompanion.Reason.multipleOwners.rawValue)
        XCTAssertEqual(
            record.exclusions.listed,
            [RunExcludedItem(path: unmatched, reason: .unsupportedType)],
            "an ambiguous sidecar is not also listed as left out"
        )
        XCTAssertEqual(record.exclusions.total, 1)
    }

    func testSidecarOfASkippedOwnerIsSkippedWithIt() async throws {
        let builder = try makeBuilder()
        let destinationRoot = try destination(for: builder)
        let files = try builder.tf01Plain()
        let photo = try XCTUnwrap(files.media.first)
        let sidecar = try XCTUnwrap(files.sidecars.first)
        // The photo's exact bytes are already in the destination.
        let present = destinationRoot.appendingPathComponent("2019/06/03/2019-06-03_001.jpg")
        try FileManager.default.createDirectory(at: present.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: photo).write(to: present)
        // Positive control: another photo with its sidecar still plans.
        let control = try builder.addMedia("IMG_20190604_090000.jpg", metadataDate: TakeoutFixtureBuilder.utc(2019, 6, 4, 9, 0, 0))
        let controlSidecar = try builder.sidecar(for: control, takenAt: TakeoutFixtureBuilder.utc(2019, 6, 4, 9, 0, 0))

        let result = try await planBoth(builder, destination: destinationRoot)

        XCTAssertEqual(result.counts.alreadyInDestinationCount, 1)
        XCTAssertEqual(Set(result.transfers.map(\.sourcePath)), [control.path, controlSidecar.path])
        XCTAssertFalse(result.transfers.contains { $0.sourcePath == sidecar.path })
        XCTAssertEqual(
            result.copyPlan.unresolvedCompanions,
            [UnresolvedCompanion(sourcePath: sidecar.path, reason: .ownerNotCopied)]
        )
        XCTAssertEqual(result.companionOwners, [controlSidecar.path: control.path])
    }

    // AGENTS-INVARIANT: 30
    func testSidecarOfAnUncopiedPhotoIsReportedInTheCopySummary() async throws {
        let builder = try makeBuilder()
        let destinationRoot = try destination(for: builder)
        let files = try builder.tf01Plain()
        let photo = try XCTUnwrap(files.media.first)
        let sidecar = try XCTUnwrap(files.sidecars.first)
        // The photo's exact bytes are already in the destination, so it is not copied.
        let present = destinationRoot.appendingPathComponent("2019/06/03/2019-06-03_001.jpg")
        try FileManager.default.createDirectory(at: present.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: photo).write(to: present)
        let control = try builder.addMedia("IMG_20190604_090000.jpg", metadataDate: TakeoutFixtureBuilder.utc(2019, 6, 4, 9, 0, 0))
        let controlSidecar = try builder.sidecar(for: control, takenAt: TakeoutFixtureBuilder.utc(2019, 6, 4, 9, 0, 0))

        let result = try await planBoth(builder, destination: destinationRoot)

        let record = RunOutcomeRecordBuilder.build(RunOutcomeRecordBuilder.Input(
            runID: UUID(),
            scope: .full,
            sourceRoot: builder.takeoutURL.path,
            destinationRoot: destinationRoot.path,
            startedAt: Date(timeIntervalSince1970: 0),
            finishedAt: Date(timeIntervalSince1970: 1),
            runStatus: "dryRunFinished",
            previewItems: result.previewReviewItems,
            companionOwners: result.companionOwners,
            unresolvedCompanions: result.copyPlan.unresolvedCompanions,
            exclusions: result.exclusions
        ))

        // Every sidecar found has exactly one outcome; none is left out of the record.
        for found in [sidecar, controlSidecar] {
            let outcomes = record.items.filter { $0.sourcePath == found.path }
            XCTAssertEqual(outcomes.count, 1, "\(found.lastPathComponent) must have exactly one outcome")
            XCTAssertFalse(record.exclusions.listed.contains { $0.path == found.path })
        }
        let uncopied = try XCTUnwrap(record.items.first { $0.sourcePath == sidecar.path })
        XCTAssertEqual(uncopied.outcome, .companionNotCopied)
        XCTAssertEqual(uncopied.role, .companion)
        XCTAssertEqual(uncopied.detail, UnresolvedCompanion.Reason.ownerNotCopied.rawValue)
        // The photo's own outcome is unchanged.
        XCTAssertEqual(record.items.first { $0.sourcePath == photo.path }?.outcome, .alreadyPresent)
        // The preview does not warn about it: it is not a sidecar the user could have had copied.
        XCTAssertEqual(result.copyPlan.warnedCompanions, [])
    }

    func testEditedCopyNeverGainsASidecar() async throws {
        let builder = try makeBuilder()
        let files = try builder.tf06EditedCopies()   // TF-06
        let original = try XCTUnwrap(files.media.first { $0.lastPathComponent == "IMG_1.jpg" })
        let edited = try XCTUnwrap(files.media.first { $0.lastPathComponent == "IMG_1-edited.jpg" })
        let orphanEdited = try XCTUnwrap(files.media.first { $0.lastPathComponent == "IMG_3-edited.jpg" })
        let sidecar = try XCTUnwrap(files.sidecars.first { $0.lastPathComponent == "IMG_1.jpg.json" })
        let orphanSidecar = try XCTUnwrap(files.sidecars.first { $0.lastPathComponent == "IMG_3.jpg.json" })

        let result = try await planBoth(builder, destination: try destination(for: builder))

        XCTAssertEqual(
            Set(result.transfers.map(\.sourcePath)),
            [original.path, edited.path, orphanEdited.path, sidecar.path]
        )
        XCTAssertEqual(result.companionOwners, [sidecar.path: original.path])
        XCTAssertEqual(
            try transfer(sidecar, in: result).destinationPath,
            try transfer(original, in: result).destinationPath + ".json"
        )
        XCTAssertFalse(result.transfers.contains { $0.sourcePath == orphanSidecar.path })
        XCTAssertEqual(result.takeout.unmatched, 1)
    }

    func testBothFormsCopyWithDistinctNames() async throws {
        let builder = try makeBuilder()
        let files = try builder.tf10BothForms()   // TF-10
        let agreeing = try XCTUnwrap(files.media.first { $0.lastPathComponent == "IMG_12.jpg" })
        let disagreeing = try XCTUnwrap(files.media.first { $0.lastPathComponent == "IMG_13.jpg" })

        let result = try await planBoth(builder, destination: try destination(for: builder))

        XCTAssertEqual(result.transfers.count, 6)
        for photo in [agreeing, disagreeing] {
            let photoJob = try transfer(photo, in: result)
            let plain = try transfer(
                try XCTUnwrap(files.sidecars.first { $0.lastPathComponent == photo.lastPathComponent + ".json" }),
                in: result
            )
            let supplemental = try transfer(
                try XCTUnwrap(files.sidecars.first {
                    $0.lastPathComponent == photo.lastPathComponent + ".supplemental-metadata.json"
                }),
                in: result
            )
            XCTAssertEqual(plain.destinationPath, photoJob.destinationPath + ".json")
            XCTAssertEqual(supplemental.destinationPath, photoJob.destinationPath + ".supplemental-metadata.json")
            XCTAssertNotEqual(plain.destinationPath, supplemental.destinationPath)
        }
        XCTAssertEqual(result.companionOwners.count, 4)
        XCTAssertEqual(result.copyPlan.unresolvedCompanions, [])
        XCTAssertEqual(
            Set(result.transfers.map { $0.destinationPath.lowercased() }).count,
            result.transfers.count
        )
    }

    func testFreeBatchKeepsASidecarWithItsPhoto() async throws {
        let builder = try makeBuilder()
        let files = try builder.tf01Plain()
        let photo = try XCTUnwrap(files.media.first)
        let sidecar = try XCTUnwrap(files.sidecars.first)
        let other = try builder.addMedia("IMG_20190604_100000.jpg", metadataDate: TakeoutFixtureBuilder.utc(2019, 6, 4, 10, 0, 0))

        let plan = try await planBoth(builder, destination: try destination(for: builder))
        let identities = Dictionary(uniqueKeysWithValues: plan.transfers.map { ($0.sourcePath, $0.identity) })
        XCTAssertEqual(plan.companionOwners, [sidecar.path: photo.path])

        // A batch that holds the sidecar but not its photo leaves the sidecar out.
        let sidecarOnly = FreeTestBatchSelection(confirmedIdentities: [
            sidecar.path: try XCTUnwrap(identities[sidecar.path]),
            other.path: try XCTUnwrap(identities[other.path]),
        ])
        let withoutPhoto = plan.reduced(to: sidecarOnly)
        XCTAssertEqual(withoutPhoto.transfers.map(\.sourcePath), [other.path])
        XCTAssertEqual(withoutPhoto.companionOwners, [:])

        // A batch with both keeps them together.
        let both = FreeTestBatchSelection(confirmedIdentities: [
            photo.path: try XCTUnwrap(identities[photo.path]),
            sidecar.path: try XCTUnwrap(identities[sidecar.path]),
        ])
        let together = plan.reduced(to: both)
        XCTAssertEqual(Set(together.transfers.map(\.sourcePath)), [photo.path, sidecar.path])
        XCTAssertEqual(together.companionOwners, [sidecar.path: photo.path])
    }

    func testSidecarsCountAsSidecarFilesInTheMetrics() async throws {
        let builder = try makeBuilder()
        try builder.tf01Plain()
        try builder.tf10BothForms()
        try builder.tf13Video()

        let result = try await planBoth(builder, destination: try destination(for: builder))

        // Four photos or videos and six sidecars.
        XCTAssertEqual(result.discoveredSourceCount, 4)
        XCTAssertEqual(result.transferCount, 10)
        XCTAssertEqual(result.companionOwners.count, 6)
        XCTAssertEqual(result.counts.newCount, 4)

        // The same arithmetic the engine feeds the preview headline and the
        // Copy Summary: sidecars are planned files, not new photos.
        let metrics = RunMetrics(
            discoveredCount: result.discoveredSourceCount,
            plannedCount: result.transferCount,
            alreadyInDestinationCount: result.counts.alreadyInDestinationCount,
            duplicateCount: result.counts.duplicateCount,
            hashErrorCount: result.counts.hashErrorCount,
            plannedCompanionCount: result.companionOwners.count,
            unresolvedCompanionCount: result.copyPlan.unresolvedCompanions.count
        )
        let accounting = RunAccounting.preview(metrics)
        XCTAssertEqual(accounting.new, 4)
        XCTAssertTrue(accounting.isBalanced)
    }

    func testNoSidecarMeansNoChangeToCompanionPlanning() async throws {
        // Unit level: merging an empty Takeout result changes nothing, so the
        // existing .xmp and .aae planning is the same value as before.
        let media = ["/src/a/IMG_1.jpg", "/src/a/IMG_3.HEIC"]
        let companions = ["/src/a/IMG_1.xmp", "/src/a/IMG_1.jpg.xmp", "/src/a/IMG_E3.AAE", "/src/a/orphan.xmp"]
        let resolved = CompanionResolver.resolve(companionPaths: companions, mediaPaths: media)
        let merged = CompanionResolver.merging(resolved, takeout: TakeoutResolution())
        XCTAssertEqual(merged, resolved)
        XCTAssertEqual(merged.takeoutSuffixByCompanion, [:])

        // Planner level: a photo with an .xmp and a Takeout .json plans both,
        // and the .xmp keeps the name it has always had.
        let builder = try makeBuilder()
        let files = try builder.tf01Plain()
        let photo = try XCTUnwrap(files.media.first)
        let sidecar = try XCTUnwrap(files.sidecars.first)
        let xmp = photo.deletingPathExtension().appendingPathExtension("xmp")
        try Data("<x:xmpmeta/>".utf8).write(to: xmp)

        let result = try await planBoth(builder, destination: try destination(for: builder))

        let photoJob = try transfer(photo, in: result)
        XCTAssertEqual(
            try transfer(xmp, in: result).destinationPath,
            (photoJob.destinationPath as NSString).deletingPathExtension + ".xmp"
        )
        XCTAssertEqual(try transfer(sidecar, in: result).destinationPath, photoJob.destinationPath + ".json")
        XCTAssertEqual(result.companionOwners, [xmp.path: photo.path, sidecar.path: photo.path])
        XCTAssertEqual(result.copyPlan.unresolvedCompanions, [])
    }
}
