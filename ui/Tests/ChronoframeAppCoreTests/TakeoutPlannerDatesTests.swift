import Foundation
import XCTest
@testable import ChronoframeCore

/// The planner offers a Google Takeout date and never applies it. Every test
/// runs `plan` and `planAsync` over the same fixture folder.
final class TakeoutPlannerDatesTests: XCTestCase {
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

    private struct Runs {
        let sync: DryRunPlanningResult
        let async: DryRunPlanningResult
    }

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

    private func runBoth(
        _ builder: TakeoutFixtureBuilder,
        destination: URL,
        hints: [String: SourceDateHint] = [:]
    ) async throws -> Runs {
        let planner = planner(for: builder)
        let sync = try planner.plan(
            sourceRoot: builder.takeoutURL,
            destinationRoot: destination,
            sourceDateHints: hints
        )
        let async = try await planner.planAsync(
            sourceRoot: builder.takeoutURL,
            destinationRoot: destination,
            sourceDateHints: hints
        )
        return Runs(sync: sync, async: async)
    }

    private func item(named name: String, in result: DryRunPlanningResult) throws -> PreviewReviewItem {
        try XCTUnwrap(
            result.previewReviewItems.first { URL(fileURLWithPath: $0.sourcePath).lastPathComponent == name },
            "no review item named \(name)"
        )
    }

    private func relative(_ path: String, to root: URL) -> String {
        let prefix = root.path
        guard path.hasPrefix(prefix) else { return path }
        return String(path.dropFirst(prefix.count))
    }

    /// Source path (relative to the Takeout folder) to destination path
    /// (relative to the destination folder), for every planned copy.
    private func destinations(
        of result: DryRunPlanningResult,
        source: TakeoutFixtureBuilder,
        destination: URL
    ) -> [String: String] {
        var map: [String: String] = [:]
        for transfer in result.transfers {
            map[relative(transfer.sourcePath, to: source.takeoutURL)] = relative(transfer.destinationPath, to: destination)
        }
        return map
    }

    private func snapshot(of root: URL) throws -> [String: String] {
        var entries: [String: String] = [:]
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let enumerator = try XCTUnwrap(
            FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys)
        )
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            let size = values.fileSize ?? -1
            let modified = values.contentModificationDate?.timeIntervalSince1970 ?? -1
            entries[relative(url.path, to: root)] = "\(size)|\(modified)"
        }
        return entries
    }

    private func saveOverride(
        for item: PreviewReviewItem,
        destination: URL,
        captureDate: Date? = nil,
        dateIsItemSpecific: Bool = false,
        dateConflictAccepted: Bool = false,
        dateConflictAcceptedSource: DateResolutionSource? = nil
    ) throws {
        let identity = try XCTUnwrap(item.identityRawValue.flatMap { FileIdentity(rawValue: $0) })
        let database = try OrganizerDatabase(
            url: destination.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
        )
        defer { database.close() }
        try database.saveReviewOverride(
            ReviewOverride(
                identity: identity,
                sourcePath: item.sourcePath,
                captureDate: captureDate,
                dateIsItemSpecific: dateIsItemSpecific,
                dateConflictAccepted: dateConflictAccepted,
                dateConflictAcceptedSource: dateConflictAcceptedSource
            )
        )
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        TakeoutFixtureBuilder.utc(year, month, day, hour)
    }

    // MARK: - Destinations never depend on a Takeout date

    // AGENTS-INVARIANT: 38
    // AGENTS-INVARIANT: 1
    func testPlanningWithAndWithoutSidecarsGivesIdenticalDestinations() async throws {
        func writeTrees(_ builder: TakeoutFixtureBuilder) throws {
            try builder.tf01Plain()
            try builder.tf02Supplemental()
            try builder.tf03LegacyShortened()
            try builder.tf06EditedCopies()
            try builder.tf10BothForms()
            try builder.tf14ExistingConflict()
            try builder.tf15NoDate()
            try builder.tf16DayBoundary()
            try builder.tf17Collision()
        }
        let with = try makeBuilder()
        try writeTrees(with)
        let without = try makeBuilder()
        try writeTrees(without)
        for url in without.sidecarURLs {
            try FileManager.default.removeItem(at: url)
        }
        XCTAssertFalse(with.sidecarURLs.isEmpty)

        let withDestination = try destination(for: with)
        let withoutDestination = try destination(for: without)
        let sourceBefore = try snapshot(of: with.takeoutURL)

        let withRuns = try await runBoth(with, destination: withDestination)
        let withoutRuns = try await runBoth(without, destination: withoutDestination)

        let expected = destinations(of: withoutRuns.sync, source: without, destination: withoutDestination)
        XCTAssertFalse(expected.isEmpty)
        // Every photo and video lands where it lands without sidecars; the
        // matched sidecars themselves are extra companion copies (C-07).
        func mediaOnly(_ map: [String: String]) -> [String: String] {
            map.filter { !$0.key.lowercased().hasSuffix(".json") }
        }
        XCTAssertEqual(mediaOnly(destinations(of: withRuns.sync, source: with, destination: withDestination)), expected)
        XCTAssertEqual(mediaOnly(destinations(of: withRuns.async, source: with, destination: withDestination)), expected)
        XCTAssertEqual(destinations(of: withoutRuns.async, source: without, destination: withoutDestination), expected)

        // Dates, sources, confidence and buckets of every row are the same.
        for (withResult, withoutResult) in [(withRuns.sync, withoutRuns.sync), (withRuns.async, withoutRuns.async)] {
            XCTAssertEqual(withResult.previewReviewItems.count, withoutResult.previewReviewItems.count)
            for withItem in withResult.previewReviewItems {
                let name = URL(fileURLWithPath: withItem.sourcePath)
                let key = relative(withItem.sourcePath, to: with.takeoutURL)
                let counterpart = try XCTUnwrap(
                    withoutResult.previewReviewItems.first { relative($0.sourcePath, to: without.takeoutURL) == key },
                    "\(name.lastPathComponent) missing without sidecars"
                )
                XCTAssertEqual(withItem.resolvedDate, counterpart.resolvedDate)
                XCTAssertEqual(withItem.dateSource, counterpart.dateSource)
                XCTAssertEqual(withItem.dateConfidence, counterpart.dateConfidence)
                XCTAssertEqual(withItem.bucketTimeZoneOffsetSeconds, counterpart.bucketTimeZoneOffsetSeconds)
                XCTAssertEqual(
                    withItem.plannedDestinationPath.map { relative($0, to: withDestination) },
                    counterpart.plannedDestinationPath.map { relative($0, to: withoutDestination) }
                )
                XCTAssertNotEqual(withItem.dateSource, .takeoutMetadata)
            }
        }

        // The offer itself was made, so the comparison is not vacuous.
        let offered = withRuns.sync.previewReviewItems.filter { $0.alternativeDate?.source == .takeoutMetadata }
        XCTAssertGreaterThanOrEqual(offered.count, 3)
        XCTAssertTrue(withoutRuns.sync.previewReviewItems.allSatisfy { $0.alternativeDate?.source != .takeoutMetadata })

        // Reading sidecars never touches the source folder (INV-01).
        XCTAssertEqual(try snapshot(of: with.takeoutURL), sourceBefore)
    }

    // AGENTS-INVARIANT: 38
    func testTakeoutDateIsOnlyAnAlternativeUntilChosen() async throws {
        let builder = try makeBuilder()
        try builder.tf02Supplemental()
        let destination = try destination(for: builder)
        let takeoutDay = utc(2018, 7, 21, 10)

        let before = try await runBoth(builder, destination: destination)
        for result in [before.sync, before.async] {
            let row = try item(named: "DSC_0042.jpg", in: result)
            XCTAssertEqual(row.dateSource, .fileSystemCreation)
            XCTAssertTrue(try XCTUnwrap(row.plannedDestinationPath).contains("/2024/11/02/"))
            XCTAssertEqual(row.alternativeDate, DateReviewAlternative(date: takeoutDay, source: .takeoutMetadata))
            XCTAssertTrue(row.issues.contains(.conflictingDates))
            XCTAssertTrue(try XCTUnwrap(result.copyJobs.first?.destinationPath).contains("/2024/11/02/"))
        }

        // Choosing the alternative is the existing override path.
        let chosen = try item(named: "DSC_0042.jpg", in: before.sync)
        try saveOverride(for: chosen, destination: destination, captureDate: takeoutDay)

        let after = try await runBoth(builder, destination: destination)
        for result in [after.sync, after.async] {
            let row = try item(named: "DSC_0042.jpg", in: result)
            XCTAssertEqual(row.dateSource, .userOverride)
            XCTAssertEqual(row.resolvedDate, takeoutDay)
            XCTAssertTrue(try XCTUnwrap(row.plannedDestinationPath).contains("/2018/07/21/"))
            XCTAssertNil(row.alternativeDate)
            XCTAssertFalse(row.issues.contains(.conflictingDates))
        }
    }

    // MARK: - Review rows

    func testReviewItemCarriesTheAlternativeForConflictAndForNoDate() async throws {
        let builder = try makeBuilder()
        try builder.tf02Supplemental()
        try builder.tf14ExistingConflict()
        try builder.tf15NoDate()
        try builder.tf16DayBoundary()
        let destination = try destination(for: builder)

        let runs = try await runBoth(builder, destination: destination)

        for result in [runs.sync, runs.async] {
            let conflict = try item(named: "DSC_0042.jpg", in: result)
            XCTAssertEqual(conflict.alternativeDate, DateReviewAlternative(date: utc(2018, 7, 21, 10), source: .takeoutMetadata))
            XCTAssertTrue(conflict.issues.contains(.conflictingDates))
            XCTAssertTrue(conflict.needsAttention)

            // TF-14: Takeout replaces the filename alternative on an existing conflict.
            let existing = try item(named: "IMG_20190603_160000.jpg", in: result)
            XCTAssertEqual(existing.resolvedDate, utc(2000, 1, 1))
            XCTAssertEqual(existing.dateSource, .photoMetadata)
            XCTAssertEqual(existing.alternativeDate, DateReviewAlternative(date: utc(2019, 6, 3, 16), source: .takeoutMetadata))
            XCTAssertTrue(existing.issues.contains(.conflictingDates))

            // TF-15: no usable date keeps its unknown-date flag and gains the alternative.
            let noDate = try item(named: "Scan_without_a_date.jpg", in: result)
            XCTAssertNil(noDate.resolvedDate)
            XCTAssertEqual(noDate.dateSource, .unknown)
            XCTAssertEqual(noDate.issues, [.unknownDate])
            XCTAssertEqual(noDate.alternativeDate, DateReviewAlternative(date: utc(2017, 3, 15, 12), source: .takeoutMetadata))
            let unknownFolder = PlannerNamingRules.chronoframeDefault.unknownDateDirectoryName
            XCTAssertTrue(try XCTUnwrap(noDate.plannedDestinationPath).contains("/\(unknownFolder)/"))

            // TF-16: one day apart is not a conflict, two days is.
            let oneDay = try item(named: "Boundary_one_day.jpg", in: result)
            XCTAssertNil(oneDay.alternativeDate)
            XCTAssertEqual(oneDay.issues, [])
            let twoDays = try item(named: "Boundary_two_days.jpg", in: result)
            XCTAssertEqual(twoDays.alternativeDate?.source, .takeoutMetadata)
            XCTAssertTrue(twoDays.issues.contains(.conflictingDates))
        }
    }

    // MARK: - Left out

    func testUnmatchedAndAmbiguousSidecarsAreRecordedAsLeftOut() async throws {
        let builder = try makeBuilder()
        let shared = try builder.tf05SharedPrefix()
        let numbered = try builder.tf07NumberedDuplicates()
        let album = try builder.tf08AlbumAndNoise()
        let split = try builder.tf12SplitFolders()
        let note = try builder.folder(TakeoutFixtureBuilder.folder2019).appendingPathComponent("notes.txt")
        try Data("not media".utf8).write(to: note)
        let destination = try destination(for: builder)

        let expectedUnmatched = Set(
            [shared.sidecars[1], shared.sidecars[2], numbered.sidecars[1], split.sidecars[0]]
                .map(\.path) + album.sidecars.dropFirst().map(\.path)
        )
        let matched = Set([shared.sidecars[0], numbered.sidecars[0], album.sidecars[0]].map(\.path))
        XCTAssertEqual(expectedUnmatched.count, 8)

        let runs = try await runBoth(builder, destination: destination)

        for result in [runs.sync, runs.async] {
            let leftOut = Set(result.exclusions.listed.filter { $0.reason == .unsupportedType }.map(\.path))
            XCTAssertEqual(leftOut, expectedUnmatched.union([note.path]))
            XCTAssertTrue(leftOut.isDisjoint(with: matched), "a matched sidecar is not left out")
            XCTAssertEqual(result.exclusions.counts[RunExclusionReason.unsupportedType.rawValue], expectedUnmatched.count + 1)
            XCTAssertEqual(result.exclusions.total, expectedUnmatched.count + 1)
            XCTAssertEqual(result.takeout.unmatched, expectedUnmatched.count)
            XCTAssertEqual(result.takeout.ambiguous, 0)
            XCTAssertEqual(result.takeout.matchedSidecars, matched.count)
            // Only matched sidecars are copied (C-07); unmatched ones never are.
            XCTAssertEqual(Set(result.transfers.map(\.sourcePath).filter { $0.hasSuffix(".json") }), matched)
        }
    }

    // AGENTS-INVARIANT: 30
    func testAnOversizedExactNameSidecarIsLeftOutAsUnreadable() async throws {
        let builder = try makeBuilder()
        let directory = try builder.folder(TakeoutFixtureBuilder.folder2019)
        let photo = try builder.addMedia("Big.jpg", metadataDate: utc(2019, 5, 5, 12))
        let sidecar = try builder.addSidecarFile(
            named: "Big.jpg.json",
            in: directory,
            data: TakeoutFixtureBuilder.sidecarData(
                title: "Big.jpg", takenAt: utc(2019, 5, 5, 12), paddingByteCount: 2 * 1_048_576
            )
        )
        let destination = try destination(for: builder)

        let runs = try await runBoth(builder, destination: destination)

        for result in [runs.sync, runs.async] {
            XCTAssertEqual(result.exclusions.listed, [RunExcludedItem(path: sidecar.path, reason: .attributesUnreadable)])
            XCTAssertEqual(result.takeout.unreadable, 1)
            XCTAssertEqual(result.takeout.unmatched, 0)
            XCTAssertEqual(result.takeout.matchedSidecars, 0)
            XCTAssertEqual(result.transfers.map(\.sourcePath), [photo.path], "the photo copies; the unread json does not")
        }
    }

    func testAmbiguousSidecarIsReportedOnceWhenTheVolumeIsCaseSensitive() async throws {
        let builder = try makeBuilder()
        let directory = try builder.folder(TakeoutFixtureBuilder.folder2019)
        let taken = utc(2019, 5, 5, 12)
        try builder.addMedia("Dup.jpg", metadataDate: taken)
        try builder.addMedia("dup.JPG", metadataDate: taken)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        try XCTSkipIf(names.count < 2, "this volume ignores letter case, so two photos cannot share a normalized name here")
        let sidecar = try builder.addSidecarFile(
            named: "dup.jpg.json",
            in: directory,
            data: TakeoutFixtureBuilder.sidecarData(title: "Dup.jpg", takenAt: taken)
        )
        let destination = try destination(for: builder)

        let runs = try await runBoth(builder, destination: destination)

        for result in [runs.sync, runs.async] {
            XCTAssertFalse(result.exclusions.listed.contains { $0.path == sidecar.path }, "reported once, as a sidecar not copied")
            XCTAssertEqual(result.copyPlan.unresolvedCompanions, [UnresolvedCompanion(sourcePath: sidecar.path, reason: .multipleOwners)])
            XCTAssertEqual(result.takeout.ambiguous, 1)
            XCTAssertEqual(result.takeout.matchedSidecars, 0)
            XCTAssertTrue(result.transfers.allSatisfy { !$0.sourcePath.hasSuffix(".json") })
        }
    }

    // MARK: - Photos import

    // TF-21
    func testPhotosHintsSkipTheTakeoutStep() async throws {
        let builder = try makeBuilder()
        let files = try builder.tf21StagedFilesWithJSON()
        let media = try XCTUnwrap(files.media.first)
        let sidecar = try XCTUnwrap(files.sidecars.first)
        let hintDate = utc(2020, 5, 5, 8)
        let hints = [
            SourceDateHint.pathKey(for: media.path): SourceDateHint(
                identity: try FileIdentityHasher().hashIdentity(at: media),
                resolvedDate: ResolvedMediaDate(date: hintDate, source: .photosAsset, confidence: .high)
            ),
        ]
        let destination = try destination(for: builder)

        let runs = try await runBoth(builder, destination: destination, hints: hints)

        for result in [runs.sync, runs.async] {
            let row = try item(named: "Staged_photo_0001.jpg", in: result)
            XCTAssertEqual(row.dateSource, .photosAsset)
            XCTAssertEqual(row.resolvedDate, hintDate)
            XCTAssertNil(row.alternativeDate)
            XCTAssertEqual(row.issues, [])
            XCTAssertTrue(try XCTUnwrap(row.plannedDestinationPath).contains("/2020/05/05/"))
            XCTAssertEqual(result.takeout, TakeoutPlanSummary())
            XCTAssertTrue(result.exclusions.listed.contains(RunExcludedItem(path: sidecar.path, reason: .unsupportedType)))
        }
    }

    // MARK: - Summary

    // D-TKO-103: a photo disagrees only when it has two or more sidecars, at
    // least one usable date, and the dates are not all usable and equal.
    func testSummaryCountsMatchTheFixtures() async throws {
        let builder = try makeBuilder()
        try builder.tf01Plain()                // 1 match, agrees, no offer
        try builder.tf02Supplemental()         // 1 match, offered
        try builder.tf10BothForms()            // 4 matches; IMG_13 disagrees
        try builder.tf14ExistingConflict()     // 1 match, offered
        try builder.tf15NoDate()               // 1 match, offered
        try builder.tf16DayBoundary()          // 2 matches, one offered
        try builder.tf08AlbumAndNoise()        // 1 match, 4 unmatched
        try builder.tf09HostileFiles()         // 3 matches (2 rejected dates), 2 unmatched, 1 unreadable (oversized)
        let taken = utc(2019, 10, 10, 12)
        // One usable and one rejected date: disagreeing, one rejected.
        let mixed = try builder.addMedia("Mixed_dates.jpg", metadataDate: taken)
        try builder.sidecar(for: mixed, takenAt: taken)
        try builder.sidecar(
            for: mixed,
            takenAt: nil,
            suffix: TakeoutFixtureBuilder.supplementalSuffix + ".json",
            timestampText: "0"
        )
        // Only rejected dates: not disagreeing, both counted as rejected.
        let bothBad = try builder.addMedia("Both_rejected.jpg", metadataDate: taken)
        try builder.sidecar(for: bothBad, takenAt: nil, timestampText: "0")
        try builder.sidecar(
            for: bothBad,
            takenAt: nil,
            suffix: TakeoutFixtureBuilder.supplementalSuffix + ".json",
            timestampText: "0"
        )
        let destination = try destination(for: builder)

        let runs = try await runBoth(builder, destination: destination)

        let expected = TakeoutPlanSummary(
            matchedSidecars: 18,
            datesOffered: 4,
            rejectedDates: 5,
            disagreeing: 2,
            ambiguous: 0,
            unmatched: 6,
            unreadable: 1
        )
        XCTAssertEqual(runs.sync.takeout, expected)
        XCTAssertEqual(runs.async.takeout, expected)
        for result in [runs.sync, runs.async] {
            XCTAssertNil(try item(named: "Mixed_dates.jpg", in: result).alternativeDate)
            XCTAssertNil(try item(named: "Both_rejected.jpg", in: result).alternativeDate)
            XCTAssertNil(try item(named: "IMG_13.jpg", in: result).alternativeDate)
        }
    }

    // MARK: - Overrides

    func testSavedOverrideStillWinsOverTheOffer() async throws {
        let builder = try makeBuilder()
        try builder.tf02Supplemental()
        let destination = try destination(for: builder)
        let first = try await runBoth(builder, destination: destination)
        let flagged = try item(named: "DSC_0042.jpg", in: first.sync)
        XCTAssertEqual(flagged.alternativeDate?.source, .takeoutMetadata)

        // Keeping the chosen date clears the offer and leaves the date alone.
        try saveOverride(
            for: flagged, destination: destination,
            dateConflictAccepted: true, dateConflictAcceptedSource: .takeoutMetadata
        )
        let kept = try await runBoth(builder, destination: destination)
        for result in [kept.sync, kept.async] {
            let row = try item(named: "DSC_0042.jpg", in: result)
            XCTAssertNil(row.alternativeDate)
            XCTAssertEqual(row.dateConflictAccepted, true)
            XCTAssertEqual(row.dateConflictAcceptedSource, .takeoutMetadata)
            XCTAssertEqual(result.takeout.datesOffered, 0, "an answered offer is not counted as offered")
            XCTAssertFalse(row.issues.contains(.conflictingDates))
            XCTAssertEqual(row.resolvedDate, flagged.resolvedDate)
            XCTAssertEqual(row.dateSource, flagged.dateSource)
            XCTAssertTrue(try XCTUnwrap(row.plannedDestinationPath).contains("/2024/11/02/"))
        }

        // A date the user typed wins over the offer.
        let typed = utc(2015, 5, 5, 12)
        try saveOverride(for: flagged, destination: destination, captureDate: typed)
        let chosen = try await runBoth(builder, destination: destination)
        for result in [chosen.sync, chosen.async] {
            let row = try item(named: "DSC_0042.jpg", in: result)
            XCTAssertEqual(row.dateSource, .userOverride)
            XCTAssertEqual(row.resolvedDate, typed)
            XCTAssertNil(row.alternativeDate)
            XCTAssertTrue(try XCTUnwrap(row.plannedDestinationPath).contains("/2015/05/05/"))
        }
    }

    func testAnOldKeepOnAFilenameConflictDoesNotHideATakeoutOffer() async throws {
        let builder = try makeBuilder()
        try builder.tf14ExistingConflict()
        let destination = try destination(for: builder)
        let first = try await runBoth(builder, destination: destination)
        let flagged = try item(named: "IMG_20190603_160000.jpg", in: first.sync)
        XCTAssertEqual(flagged.alternativeDate?.source, .takeoutMetadata)

        // A Keep saved before Takeout dates existed: no source recorded.
        try saveOverride(for: flagged, destination: destination, dateConflictAccepted: true)

        let after = try await runBoth(builder, destination: destination)
        for result in [after.sync, after.async] {
            let row = try item(named: "IMG_20190603_160000.jpg", in: result)
            XCTAssertEqual(row.alternativeDate, DateReviewAlternative(date: utc(2019, 6, 3, 16), source: .takeoutMetadata))
            XCTAssertTrue(row.issues.contains(.conflictingDates))
            XCTAssertNil(row.dateConflictAccepted)
            XCTAssertEqual(row.resolvedDate, flagged.resolvedDate, "the chosen date is untouched")
            XCTAssertEqual(result.takeout.datesOffered, 1)
        }
    }

    // MARK: - No candidates

    func testSidecarsAreNotReadWhenNoCandidateExists() async throws {
        let builder = try makeBuilder()
        try builder.addMedia("IMG_20190603_153000.jpg", metadataDate: utc(2019, 6, 3, 15))
        try builder.addMedia("DSC_0042.jpg")
        let note = try builder.folder(TakeoutFixtureBuilder.folder2019).appendingPathComponent("notes.txt")
        try Data("not media".utf8).write(to: note)
        let destination = try destination(for: builder)

        let runs = try await runBoth(builder, destination: destination)

        for result in [runs.sync, runs.async] {
            XCTAssertEqual(result.takeout, TakeoutPlanSummary())
            XCTAssertTrue(result.previewReviewItems.allSatisfy { $0.alternativeDate == nil })
            XCTAssertEqual(result.exclusions.listed, [RunExcludedItem(path: note.path, reason: .unsupportedType)])
        }
    }
}

extension TakeoutPlannerDatesTests {
    // AGENTS-INVARIANT: 38
    func testReview21TakeoutTwins() async throws {
        let builder = try makeBuilder()
        let a = try builder.addMedia("A.jpg", in: "First")
        let b = try builder.addMedia("B.jpg", in: "Second")
        try Data(contentsOf: a).write(to: b)
        let chosenDate = utc(2018, 7, 21, 10)
        _ = try builder.sidecar(for: a, takenAt: chosenDate)
        _ = try builder.sidecar(for: b, takenAt: utc(2017, 7, 21, 10))
        let destination = try destination(for: builder)
        let before = try await runBoth(builder, destination: destination)
        let chosen = try item(named: "A.jpg", in: before.sync)
        XCTAssertEqual(chosen.alternativeDate?.date, chosenDate)
        let other = try item(named: "B.jpg", in: before.sync)
        XCTAssertEqual(other.alternativeDate?.date, utc(2017, 7, 21, 10))
        try saveOverride(for: chosen, destination: destination, captureDate: chosenDate)
        let after = try await runBoth(builder, destination: destination)
        for result in [after.sync, after.async] {
            let row = try item(named: "B.jpg", in: result)
            XCTAssertEqual(
                row.resolvedDate, other.resolvedDate,
                "old path \(other.plannedDestinationPath ?? "-"), new \(row.plannedDestinationPath ?? "-")")
            XCTAssertEqual(row.alternativeDate, other.alternativeDate)
        }
    }
}

extension TakeoutPlannerDatesTests {
    // AGENTS-INVARIANT: 38
    func testTakeoutChoiceStaysOnItsPathAfterSidecarRemoval() async throws {
        let builder = try makeBuilder()
        let a = try builder.addMedia("A.jpg", in: "First")
        let b = try builder.addMedia("B.jpg", in: "Second")
        try Data(contentsOf: a).write(to: b)
        let chosenDate = utc(2018, 7, 21)
        let sidecar = try builder.sidecar(for: a, takenAt: chosenDate)
        _ = try builder.sidecar(for: b, takenAt: utc(2017, 7, 21, 10))
        let destination = try destination(for: builder)
        let before = try await runBoth(builder, destination: destination)
        let chosen = try item(named: "A.jpg", in: before.sync)
        let other = try item(named: "B.jpg", in: before.sync)
        try saveOverride(for: chosen, destination: destination, captureDate: chosenDate, dateIsItemSpecific: true)
        try FileManager.default.removeItem(at: sidecar)

        let after = try await runBoth(builder, destination: destination)
        for result in [after.sync, after.async] {
            let aRow = try item(named: "A.jpg", in: result)
            let bRow = try item(named: "B.jpg", in: result)
            XCTAssertEqual(aRow.resolvedDate, chosenDate)
            XCTAssertEqual(aRow.dateIsItemSpecific, true)
            XCTAssertEqual(bRow.resolvedDate, other.resolvedDate)
            XCTAssertEqual(bRow.alternativeDate, other.alternativeDate)
            XCTAssertEqual(bRow.plannedDestinationPath, other.plannedDestinationPath)
        }
    }

    // AGENTS-INVARIANT: 38
    func testOrdinaryOverrideStillFollowsAMovedFile() async throws {
        let builder = try makeBuilder()
        let original = try builder.addMedia("A.jpg", in: "First")
        let destination = try destination(for: builder)
        let before = try await runBoth(builder, destination: destination)
        let chosen = try item(named: "A.jpg", in: before.sync)
        let date = utc(2018, 7, 21)
        try saveOverride(for: chosen, destination: destination, captureDate: date)
        let moved = original.deletingLastPathComponent().appendingPathComponent("Moved.jpg")
        try FileManager.default.moveItem(at: original, to: moved)

        let after = try await runBoth(builder, destination: destination)
        for result in [after.sync, after.async] {
            let row = try item(named: "Moved.jpg", in: result)
            XCTAssertEqual(row.resolvedDate, date)
            XCTAssertEqual(row.dateSource, .userOverride)
        }
    }
}
