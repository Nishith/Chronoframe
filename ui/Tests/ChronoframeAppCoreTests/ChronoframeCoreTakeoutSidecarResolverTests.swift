import Foundation
import XCTest
@testable import ChronoframeCore

/// A reader answering from a table of sidecar path to result.
private struct TableSidecarReader: TakeoutSidecarReading {
    var results: [String: Result<TakeoutSidecarInfo, TakeoutSidecarRejection>]

    func read(path: String, scanDate: Date) -> Result<TakeoutSidecarInfo, TakeoutSidecarRejection> {
        results[path] ?? .failure(.unreadable)
    }
}

/// Counts reads and delegates to the real reader (for builder trees) or to a
/// closure.
private final class CountingSidecarReader: TakeoutSidecarReading, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    private let answer: @Sendable (String, Date) -> Result<TakeoutSidecarInfo, TakeoutSidecarRejection>

    init(_ answer: @escaping @Sendable (String, Date) -> Result<TakeoutSidecarInfo, TakeoutSidecarRejection> = { path, scanDate in
        FileTakeoutSidecarReader().read(path: path, scanDate: scanDate)
    }) {
        self.answer = answer
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return reads
    }

    func read(path: String, scanDate: Date) -> Result<TakeoutSidecarInfo, TakeoutSidecarRejection> {
        lock.lock()
        reads += 1
        lock.unlock()
        return answer(path, scanDate)
    }
}

final class ChronoframeCoreTakeoutSidecarResolverTests: XCTestCase {
    private let scanDate = TakeoutFixtureBuilder.scanDate

    private func makeBuilder() throws -> TakeoutFixtureBuilder {
        let builder = try TakeoutFixtureBuilder()
        addTeardownBlock { builder.remove() }
        return builder
    }

    private func resolve(
        _ builder: TakeoutFixtureBuilder,
        reader: any TakeoutSidecarReading = FileTakeoutSidecarReader()
    ) throws -> TakeoutResolution {
        try TakeoutSidecarResolver.resolve(
            candidatePaths: builder.sidecarPaths,
            mediaPaths: builder.mediaPaths,
            reader: reader,
            scanDate: scanDate,
            isCancelled: { false }
        )
    }

    private func resolve(
        candidates: [String],
        media: [String],
        results: [String: Result<TakeoutSidecarInfo, TakeoutSidecarRejection>]
    ) throws -> TakeoutResolution {
        try TakeoutSidecarResolver.resolve(
            candidatePaths: candidates,
            mediaPaths: media,
            reader: TableSidecarReader(results: results),
            scanDate: scanDate,
            isCancelled: { false }
        )
    }

    private func info(title: String?, taken: Date? = nil, rejected: Bool = false) -> Result<TakeoutSidecarInfo, TakeoutSidecarRejection> {
        .success(TakeoutSidecarInfo(title: title, photoTaken: taken, dateRejected: rejected))
    }

    private func name(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    private func matchNames(_ resolution: TakeoutResolution) -> [String] {
        resolution.matches.map { name($0.jsonPath) }
    }

    // MARK: - Forms

    func testFullNameMatchesIgnoringCaseAndUnicodeForm() throws {
        let builder = try makeBuilder()
        try builder.tf01Plain()
        try builder.tf11CaseAndUnicode()

        let resolution = try resolve(builder)

        XCTAssertEqual(resolution.matches.count, 3)
        XCTAssertEqual(resolution.unmatched, [])
        XCTAssertEqual(resolution.ambiguous, [])
        XCTAssertTrue(resolution.matches.allSatisfy { $0.form == .fullName && $0.destinationSuffix == ".json" })

        let plain = try XCTUnwrap(resolution.matches.first { name($0.jsonPath) == "IMG_20190603_153000.jpg.json" })
        XCTAssertEqual(name(plain.mediaPath), "IMG_20190603_153000.jpg")
        XCTAssertEqual(plain.photoTaken, TakeoutFixtureBuilder.utc(2019, 6, 3, 15, 30, 0))
        XCTAssertEqual(resolution.datesByMedia[plain.mediaPath], plain.photoTaken)

        let upper = try XCTUnwrap(resolution.matches.first { name($0.jsonPath) == "img_15.jpg.JSON" })
        XCTAssertEqual(name(upper.mediaPath), "IMG_15.JPG")

        let cafe = try XCTUnwrap(resolution.matches.first { name($0.jsonPath).hasSuffix(".jpg.json") && name($0.mediaPath).hasPrefix("Caf") })
        XCTAssertEqual(cafe.form, .fullName)

        // The file system may fold one Unicode form into the other, so the
        // two forms are also given to the resolver as plain strings.
        let composed = "/a/Caf\u{E9}.jpg.json"
        let decomposed = "/a/Cafe\u{301}.jpg"
        XCTAssertNotEqual(Array(composed.unicodeScalars.dropLast(5)), Array(decomposed.unicodeScalars))
        let strings = try resolve(
            candidates: [composed],
            media: [decomposed],
            results: [composed: info(title: nil, taken: scanDate.addingTimeInterval(-86_400))]
        )
        XCTAssertEqual(strings.matches.map(\.mediaPath), [decomposed])
        XCTAssertEqual(resolution.matches.map(\.jsonPath), resolution.matches.map(\.jsonPath).sorted())
    }

    func testSupplementalNameMatches() throws {
        let builder = try makeBuilder()
        try builder.tf02Supplemental()

        let resolution = try resolve(builder)

        let match = try XCTUnwrap(resolution.matches.first)
        XCTAssertEqual(resolution.matches.count, 1)
        XCTAssertEqual(match.form, .supplementalName)
        XCTAssertEqual(match.destinationSuffix, ".supplemental-metadata.json")
        XCTAssertEqual(name(match.mediaPath), "DSC_0042.jpg")
        XCTAssertEqual(match.photoTaken, TakeoutFixtureBuilder.utc(2018, 7, 21, 10, 0, 0))
    }

    // AGENTS-INVARIANT: TKO-A
    func testLegacyShortenedNameMatchesByRecordedTitle() throws {
        let builder = try makeBuilder()
        try builder.tf03LegacyShortened()

        let resolution = try resolve(builder)

        let match = try XCTUnwrap(resolution.matches.first)
        XCTAssertEqual(resolution.matches.count, 1)
        XCTAssertEqual(match.form, .shortenedName)
        XCTAssertEqual(match.destinationSuffix, ".json")
        XCTAssertEqual(name(match.mediaPath), TakeoutFixtureBuilder.legacyLongName)
        XCTAssertEqual(match.photoTaken, TakeoutFixtureBuilder.utc(2019, 7, 12, 9, 15, 0))
        XCTAssertEqual(resolution.unmatched, [])
    }

    func testSupplementalShortenedNameTakesSuffixOnlyWhenCutFallsInsideTheSuffix() throws {
        let builder = try makeBuilder()
        try builder.tf04SupplementalShortened()
        try builder.tf04bSupplementalCutShortName()

        let resolution = try resolve(builder)

        XCTAssertEqual(resolution.matches.count, 2)
        XCTAssertTrue(resolution.matches.allSatisfy { $0.form == .shortenedName })
        let insideSuffix = try XCTUnwrap(resolution.matches.first { name($0.mediaPath).count == 40 })
        XCTAssertGreaterThan(name(insideSuffix.jsonPath).count - 5, name(insideSuffix.mediaPath).count)
        XCTAssertEqual(insideSuffix.destinationSuffix, ".supplemental-metadata.json")
        let insideName = try XCTUnwrap(resolution.matches.first { name($0.mediaPath).count == 68 })
        XCTAssertLessThan(name(insideName.jsonPath).count - 5, name(insideName.mediaPath).count)
        XCTAssertEqual(insideName.destinationSuffix, ".json")
    }

    func testSharedPrefixMatchesOnlyThePhotoTheTitleNames() throws {
        let builder = try makeBuilder()
        let files = try builder.tf05SharedPrefix()

        let resolution = try resolve(builder)

        XCTAssertEqual(resolution.matches.count, 1)
        let match = try XCTUnwrap(resolution.matches.first)
        XCTAssertTrue(name(match.mediaPath).hasSuffix("part_one.jpg"))
        XCTAssertEqual(match.form, .shortenedName)
        XCTAssertEqual(resolution.unmatched.count, 2)
        XCTAssertEqual(Set(resolution.unmatched), Set(files.sidecars.map(\.path)).subtracting([match.jsonPath]))
        XCTAssertEqual(Set(resolution.datesByMedia.keys), [match.mediaPath])
        let partTwo = try XCTUnwrap(files.media.first { $0.lastPathComponent.hasSuffix("part_two.jpg") })
        XCTAssertNil(resolution.datesByMedia[partTwo.path])
    }

    func testEditedCopyNeverInheritsTheOriginalsSidecar() throws {
        let builder = try makeBuilder()
        let files = try builder.tf06EditedCopies()

        let resolution = try resolve(builder)

        XCTAssertEqual(matchNames(resolution), ["IMG_1.jpg.json"])
        XCTAssertEqual(resolution.unmatched.map(name), ["IMG_3.jpg.json"])
        let edited = try XCTUnwrap(files.media.first { $0.lastPathComponent == "IMG_1-edited.jpg" })
        let orphanEdited = try XCTUnwrap(files.media.first { $0.lastPathComponent == "IMG_3-edited.jpg" })
        XCTAssertNil(resolution.datesByMedia[edited.path])
        XCTAssertNil(resolution.datesByMedia[orphanEdited.path])
        XCTAssertEqual(resolution.datesByMedia.count, 1)
    }

    func testNumberedDuplicateSidecarStaysUnmatched() throws {
        let builder = try makeBuilder()
        let files = try builder.tf07NumberedDuplicates()

        let resolution = try resolve(builder)

        XCTAssertEqual(matchNames(resolution), ["Photo.jpg.json"])
        XCTAssertEqual(resolution.unmatched.map(name), ["Photo.jpg(1).json"])
        let numbered = try XCTUnwrap(files.media.first { $0.lastPathComponent == "Photo(1).jpg" })
        XCTAssertNil(resolution.datesByMedia[numbered.path])
    }

    func testAlbumAndAccountJSONAreUnmatched() throws {
        let builder = try makeBuilder()
        try builder.tf08AlbumAndNoise()

        let resolution = try resolve(builder)

        XCTAssertEqual(matchNames(resolution), ["IMG_20190610_100000.jpg.json"])
        XCTAssertEqual(
            Set(resolution.unmatched.map(name)),
            ["metadata.json", "print-subscriptions.json", "shared_album_comments.json", "user-generated-memory-titles.json"]
        )
        XCTAssertEqual(resolution.ambiguous, [])
    }

    // AGENTS-INVARIANT: TKO-A
    func testSidecarInAnotherFolderIsUnmatched() throws {
        let builder = try makeBuilder()
        try builder.tf12SplitFolders()

        let reader = CountingSidecarReader()
        let resolution = try resolve(builder, reader: reader)

        XCTAssertEqual(resolution.matches, [])
        XCTAssertEqual(resolution.unmatched.map(name), ["IMG_16.jpg.json"])
        XCTAssertEqual(reader.count, 0, "no photo in that folder, so nothing is read")
    }

    // MARK: - Title and shape

    func testPresentTitleThatDiffersRejectsAnExactName() throws {
        let resolution = try resolve(
            candidates: ["/a/IMG_1.jpg.json", "/a/IMG_2.jpg.supplemental-metadata.json"],
            media: ["/a/IMG_1.jpg", "/a/IMG_2.jpg"],
            results: [
                "/a/IMG_1.jpg.json": info(title: "Other.jpg", taken: scanDate.addingTimeInterval(-86_400)),
                "/a/IMG_2.jpg.supplemental-metadata.json": info(title: "Different.jpg", taken: scanDate.addingTimeInterval(-86_400)),
            ]
        )

        XCTAssertEqual(resolution.matches, [])
        XCTAssertEqual(resolution.unmatched, ["/a/IMG_1.jpg.json", "/a/IMG_2.jpg.supplemental-metadata.json"])
        XCTAssertEqual(resolution.datesByMedia, [:])
    }

    func testAbsentTitleDoesNotRejectAnExactName() throws {
        let taken = scanDate.addingTimeInterval(-86_400)
        let resolution = try resolve(
            candidates: ["/a/IMG_1.jpg.json", "/a/IMG_2.jpg.json"],
            media: ["/a/IMG_1.jpg", "/a/IMG_2.jpg"],
            results: [
                "/a/IMG_1.jpg.json": info(title: nil, taken: taken),
                // A title that only differs in case and Unicode form is the same name.
                "/a/IMG_2.jpg.json": info(title: "img_2.JPG", taken: taken),
            ]
        )

        XCTAssertEqual(resolution.matches.map(\.jsonPath), ["/a/IMG_1.jpg.json", "/a/IMG_2.jpg.json"])
        XCTAssertEqual(resolution.matches.map(\.form), [.fullName, .fullName])
        XCTAssertEqual(resolution.unmatched, [])
    }

    func testFileThatIsNotGoogleShapedIsNeverMatched() throws {
        let resolution = try resolve(
            candidates: ["/a/IMG_1.jpg.json", "/a/IMG_2.jpg.json", "/a/IMG_3.jpg.json", "/a/IMG_4.jpg.json"],
            media: ["/a/IMG_1.jpg", "/a/IMG_2.jpg", "/a/IMG_3.jpg", "/a/IMG_4.jpg"],
            results: [
                "/a/IMG_1.jpg.json": .failure(.notGoogleShaped),
                "/a/IMG_2.jpg.json": .failure(.notJSON),
                "/a/IMG_3.jpg.json": .failure(.tooLarge),
                "/a/IMG_4.jpg.json": .failure(.notRegularFile),
            ]
        )

        XCTAssertEqual(resolution.matches, [])
        XCTAssertEqual(resolution.ambiguous, [])
        // Not Google-shaped and not JSON are verdicts on the file; too large and
        // not a regular file are reported as unreadable (below).
        XCTAssertEqual(resolution.unmatched, ["/a/IMG_1.jpg.json", "/a/IMG_2.jpg.json"])
        XCTAssertEqual(resolution.unreadable, ["/a/IMG_3.jpg.json", "/a/IMG_4.jpg.json"])
    }

    // AGENTS-INVARIANT: 30
    func testAnExactNameSidecarThatCannotBeReadIsUnreadableNotUnmatched() throws {
        let resolution = try resolve(
            candidates: [
                "/a/IMG_1.jpg.json", "/a/IMG_2.jpg.supplemental-metadata.json", "/a/IMG_3.jpg.json",
                "/a/notes.json", "/a/album.json",
            ],
            media: ["/a/IMG_1.jpg", "/a/IMG_2.jpg", "/a/IMG_3.jpg"],
            results: [
                "/a/IMG_1.jpg.json": .failure(.unreadable),
                "/a/IMG_2.jpg.supplemental-metadata.json": .failure(.tooLarge),
                "/a/IMG_3.jpg.json": .success(TakeoutSidecarInfo(title: "IMG_3.jpg", photoTaken: nil, dateRejected: false)),
                // No photo has these names, so reading them is speculative: they stay unmatched.
                "/a/notes.json": .failure(.unreadable),
                "/a/album.json": .failure(.tooLarge),
            ]
        )

        XCTAssertEqual(resolution.unreadable, ["/a/IMG_1.jpg.json", "/a/IMG_2.jpg.supplemental-metadata.json"])
        XCTAssertEqual(resolution.unmatched, ["/a/album.json", "/a/notes.json"])
        XCTAssertEqual(resolution.matches.map(\.jsonPath), ["/a/IMG_3.jpg.json"])
        // Each is left out once, with a reason that matches what happened.
        XCTAssertEqual(
            resolution.leftOutExclusions,
            [
                RunExcludedItem(path: "/a/album.json", reason: .unsupportedType),
                RunExcludedItem(path: "/a/notes.json", reason: .unsupportedType),
                RunExcludedItem(path: "/a/IMG_1.jpg.json", reason: .attributesUnreadable),
                RunExcludedItem(path: "/a/IMG_2.jpg.supplemental-metadata.json", reason: .attributesUnreadable),
            ]
        )
    }

    // AGENTS-INVARIANT: TKO-A
    func testAmbiguousSidecarIsNeverGuessedOrCopied() throws {
        let taken = scanDate.addingTimeInterval(-86_400)
        let resolution = try resolve(
            candidates: ["/a/photo.jpg.json"],
            media: ["/a/Photo.jpg", "/a/PHOTO.JPG"],
            results: ["/a/photo.jpg.json": info(title: "Photo.jpg", taken: taken)]
        )

        XCTAssertEqual(resolution.matches, [])
        XCTAssertEqual(resolution.ambiguous, [UnresolvedCompanion(sourcePath: "/a/photo.jpg.json", reason: .multipleOwners)])
        XCTAssertEqual(resolution.unmatched, [])
        XCTAssertEqual(resolution.datesByMedia, [:])
        XCTAssertEqual(resolution.disagreeingMedia, [])
    }

    // MARK: - Dates

    func testTwoAgreeingSidecarsGiveOneDate() throws {
        let builder = try makeBuilder()
        let files = try builder.tf10BothForms()

        let resolution = try resolve(builder)

        let agreeing = try XCTUnwrap(files.media.first { $0.lastPathComponent == "IMG_12.jpg" })
        let forms = resolution.matches.filter { $0.mediaPath == agreeing.path }.map(\.form)
        XCTAssertEqual(Set(forms), [.fullName, .supplementalName])
        XCTAssertEqual(forms.count, 2)
        XCTAssertEqual(resolution.datesByMedia[agreeing.path], TakeoutFixtureBuilder.utc(2019, 9, 9, 9, 0, 0))
        XCTAssertFalse(resolution.disagreeingMedia.contains(agreeing.path))
    }

    func testDisagreeingSidecarsGiveNoDateButBothMatch() throws {
        let builder = try makeBuilder()
        let files = try builder.tf10BothForms()

        let resolution = try resolve(builder)

        let disagreeing = try XCTUnwrap(files.media.first { $0.lastPathComponent == "IMG_13.jpg" })
        XCTAssertEqual(resolution.matches.filter { $0.mediaPath == disagreeing.path }.count, 2)
        XCTAssertNil(resolution.datesByMedia[disagreeing.path])
        XCTAssertEqual(resolution.disagreeingMedia, [disagreeing.path])
        XCTAssertEqual(resolution.matches.count, 4)
    }

    func testRejectedDateStillMatchesAndIsCounted() throws {
        let builder = try makeBuilder()
        let files = try builder.tf09HostileFiles()

        let resolution = try resolve(builder)

        // Zero and future timestamps, and a Google-shaped file with no date:
        // matched, no date, and the two rejected timestamps are counted.
        XCTAssertEqual(
            Set(matchNames(resolution)),
            ["IMG_8.jpg.json", "IMG_10.jpg.json", "IMG_11.jpg.json"]
        )
        XCTAssertEqual(resolution.rejectedDateCount, 2)
        XCTAssertEqual(resolution.datesByMedia, [:])
        XCTAssertEqual(resolution.disagreeingMedia, [])
        // Cut off and array files are unmatched; the symlink and the oversized
        // file could not be read, which is said separately.
        XCTAssertEqual(
            Set(resolution.unmatched.map(name)),
            ["IMG_7.jpg.json", "IMG_14.jpg.json"]
        )
        XCTAssertEqual(
            Set(resolution.unreadable.map(name)),
            ["IMG_5.jpg.json", "IMG_6.jpg.json"]
        )
        XCTAssertEqual(files.media.count, 7)

        // A table reader gives the same shape for a rejected date.
        let table = try resolve(
            candidates: ["/a/IMG_1.jpg.json"],
            media: ["/a/IMG_1.jpg"],
            results: ["/a/IMG_1.jpg.json": info(title: "IMG_1.jpg", taken: nil, rejected: true)]
        )
        XCTAssertEqual(table.matches.count, 1)
        XCTAssertNil(table.matches.first?.photoTaken)
        XCTAssertEqual(table.rejectedDateCount, 1)
    }

    // MARK: - Scale and cancellation

    func testResolverFinishesTwentyThousandPairs() throws {
        let paths = TakeoutFixtureBuilder.scalePaths(root: "/scale/Takeout/Google Photos", photoCount: 20_000, folderCount: 40)
        let taken = scanDate.addingTimeInterval(-86_400)
        let reader = CountingSidecarReader { path, _ in
            let title = URL(fileURLWithPath: path).lastPathComponent.dropLast(".json".count)
            return .success(TakeoutSidecarInfo(title: String(title), photoTaken: taken, dateRejected: false))
        }

        let start = Date()
        let resolution = try TakeoutSidecarResolver.resolve(
            candidatePaths: paths.sidecars,
            mediaPaths: paths.media,
            reader: reader,
            scanDate: scanDate,
            isCancelled: { false }
        )
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(resolution.matches.count, 20_000)
        XCTAssertEqual(resolution.datesByMedia.count, 20_000)
        XCTAssertEqual(resolution.unmatched, [])
        XCTAssertLessThan(elapsed, 10)
    }

    func testCancellationThrowsAndStopsReading() throws {
        let paths = TakeoutFixtureBuilder.scalePaths(root: "/cancel", photoCount: 10, folderCount: 1)
        let reader = CountingSidecarReader { path, _ in
            .success(TakeoutSidecarInfo(title: nil, photoTaken: nil, dateRejected: false))
        }

        XCTAssertThrowsError(
            try TakeoutSidecarResolver.resolve(
                candidatePaths: paths.sidecars,
                mediaPaths: paths.media,
                reader: reader,
                scanDate: scanDate,
                isCancelled: { reader.count >= 3 }
            )
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(reader.count, 3)
    }
}
