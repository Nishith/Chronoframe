import Darwin
import Foundation
import XCTest
@testable import ChronoframeCore

/// WP-03 of the batch-clock plan: what the preview promises is what the real
/// `DryRunPlanner` then does, and no source file is ever touched.
class ChronoframeCoreBatchClockParityTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreBatchClockParityTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    // AGENTS-INVARIANT: 36
    func testPlannerPutsEveryItemInTheFolderThePreviewPromised() throws {
        let corrections: [BatchClockCorrection] = [
            // 22 hours crosses a local midnight for the +05:00 photo and the year end for root.jpg.
            .shift(seconds: 22 * 3_600),
            .shift(seconds: -3 * 86_400 - 7_200),
            .assignDay(year: 2024, month: 7, day: 4),
        ]
        var checkedRows = 0
        var sawExactCopyInDuplicateDirectory = false
        var sawAMove = false

        for structure in FolderStructure.allCases {
            for (index, correction) in corrections.enumerated() {
                let scenario = try makeScenario(named: "parity-\(structure.rawValue.replacingOccurrences(of: "/", with: "-"))-\(index)")
                try scenario.seedEventName("June Trip", forFileAt: "Trip/Day2/c.jpg")

                let before = try scenario.plan(structure)
                let context = scenario.context(structure)
                let preview = BatchClockPlanner.preview(
                    items: before.previewReviewItems,
                    selection: BatchClockSelection(),
                    correction: correction,
                    partners: [:],
                    context: context
                )
                XCTAssertEqual(preview.rows.count, 5, "\(structure) \(correction)")
                XCTAssertEqual(preview.changeCount, 5, "\(structure) \(correction)")

                try scenario.apply(preview, correction: correction)
                let after = try scenario.plan(structure)
                let plannedBySource = Dictionary(
                    uniqueKeysWithValues: after.previewReviewItems.map { ($0.sourcePath, $0) }
                )

                for row in preview.rows where row.outcome == .changes {
                    let planned = try XCTUnwrap(
                        plannedBySource[row.sourcePath]?.plannedDestinationPath,
                        "\(structure) \(row.sourcePath)"
                    )
                    XCTAssertEqual(
                        URL(fileURLWithPath: planned).deletingLastPathComponent().path,
                        row.newFolder,
                        "\(structure) \(correction) \(row.sourcePath)"
                    )
                    // The date the preview promised is the date the planner now resolves.
                    XCTAssertEqual(plannedBySource[row.sourcePath]?.resolvedDate, row.newDate, row.sourcePath)
                    // A written date always carries an explicit offset (0 where the row had none).
                    XCTAssertEqual(
                        plannedBySource[row.sourcePath]?.bucketTimeZoneOffsetSeconds,
                        row.writtenBucketTimeZoneOffsetSeconds,
                        row.sourcePath
                    )
                    checkedRows += 1
                    if row.status == .duplicate, row.newFolder?.contains("/Duplicate") == true {
                        sawExactCopyInDuplicateDirectory = true
                    }
                    if row.movesToAnotherFolder { sawAMove = true }
                }
            }
        }

        XCTAssertEqual(checkedRows, FolderStructure.allCases.count * corrections.count * 5)
        XCTAssertTrue(sawExactCopyInDuplicateDirectory, "the exact copy must be checked in the duplicate directory")
        XCTAssertTrue(sawAMove)
    }

    func testPreviewOldFolderEqualsThePlannersCurrentFolder() throws {
        for structure in FolderStructure.allCases {
            let scenario = try makeScenario(named: "old-\(structure.rawValue.replacingOccurrences(of: "/", with: "-"))")
            try scenario.seedEventName("June Trip", forFileAt: "Trip/Day2/c.jpg")

            let before = try scenario.plan(structure)
            // The +05:00 photo files under its local day, which the preview must also show.
            let offsetItem = try XCTUnwrap(before.previewReviewItems.first { $0.sourcePath.hasSuffix("/a.jpg") })
            XCTAssertEqual(offsetItem.bucketTimeZoneOffsetSeconds, 5 * 3_600)

            let preview = BatchClockPlanner.preview(
                items: before.previewReviewItems,
                selection: BatchClockSelection(),
                correction: .shift(seconds: 22 * 3_600),
                partners: [:],
                context: scenario.context(structure)
            )

            let plannedBySource = Dictionary(
                uniqueKeysWithValues: before.previewReviewItems.map { ($0.sourcePath, $0) }
            )
            XCTAssertEqual(preview.rows.count, 5)
            for row in preview.rows {
                let planned = try XCTUnwrap(plannedBySource[row.sourcePath]?.plannedDestinationPath, row.sourcePath)
                XCTAssertEqual(
                    URL(fileURLWithPath: planned).deletingLastPathComponent().path,
                    row.oldFolder,
                    "\(structure) \(row.sourcePath)"
                )
            }
        }
    }

    // AGENTS-INVARIANT: 36
    func testPlannerAndPreviewAgreeWhenOnlyOneExactTwinIsSelected() throws {
        // Trip/b.jpg and Other/b.jpg are identical files. A lone override on one of them reaches the other
        // through the planner's identity fallback, including its accepted event name.
        for structure in FolderStructure.allCases {
            for (chosenFolder, seeded) in [("Trip", true), ("Other", true), ("Trip", false), ("Other", false)] {
                let name = "twin-\(structure.rawValue.replacingOccurrences(of: "/", with: "-"))-\(chosenFolder)-\(seeded)"
                let scenario = try makeScenario(named: name)
                if seeded {
                    try scenario.seedEventName("June Trip", forFileAt: "Trip/b.jpg")
                }

                let before = try scenario.plan(structure)
                let selection = BatchClockSelection(folders: [try scenario.discoveredPath(chosenFolder)])
                let correction = BatchClockCorrection.shift(seconds: 22 * 3_600)
                let preview = BatchClockPlanner.preview(
                    items: before.previewReviewItems,
                    selection: selection,
                    correction: correction,
                    partners: [:],
                    context: scenario.context(structure)
                )
                let twinRows = preview.rows.filter { $0.sourcePath.hasSuffix("/b.jpg") }
                XCTAssertEqual(twinRows.count, 2, "\(structure) \(chosenFolder) \(seeded): both twins are in the batch")
                XCTAssertEqual(twinRows.filter { $0.pairedWith != nil }.count, 1, "\(structure) \(chosenFolder) \(seeded)")

                try scenario.apply(preview, correction: correction)
                let after = try scenario.plan(structure)
                let beforeBySource = Dictionary(uniqueKeysWithValues: before.previewReviewItems.map { ($0.sourcePath, $0) })
                let afterBySource = Dictionary(uniqueKeysWithValues: after.previewReviewItems.map { ($0.sourcePath, $0) })

                var changed = Set<String>()
                for row in preview.rows where row.outcome == .changes {
                    changed.insert(row.sourcePath)
                    let planned = try XCTUnwrap(afterBySource[row.sourcePath]?.plannedDestinationPath, row.sourcePath)
                    XCTAssertEqual(
                        URL(fileURLWithPath: planned).deletingLastPathComponent().path,
                        row.newFolder,
                        "\(structure) \(chosenFolder) \(seeded) \(row.sourcePath)"
                    )
                }
                // Nothing the preview left out may have moved.
                for (path, item) in beforeBySource where !changed.contains(path) {
                    XCTAssertEqual(
                        afterBySource[path]?.plannedDestinationPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path },
                        item.plannedDestinationPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path },
                        "\(structure) \(chosenFolder) \(seeded) \(path) was not in the preview"
                    )
                    XCTAssertEqual(afterBySource[path]?.resolvedDate, item.resolvedDate, path)
                }
            }
        }
    }

    /// Checks what the preview promised against a plan made after the batch: every changed row is in the
    /// folder and has the date it showed, and nothing else left its folder or changed its date.
    private func assertPlannerAgrees(
        preview: BatchClockPreview,
        before: DryRunPlanningResult,
        after: DryRunPlanningResult,
        _ label: String
    ) throws {
        func folder(_ item: PreviewReviewItem?) -> String? {
            item?.plannedDestinationPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        }
        let beforeBySource = Dictionary(uniqueKeysWithValues: before.previewReviewItems.map { ($0.sourcePath, $0) })
        let afterBySource = Dictionary(uniqueKeysWithValues: after.previewReviewItems.map { ($0.sourcePath, $0) })
        var changed = Set<String>()
        for row in preview.rows {
            if row.outcome == .changes {
                changed.insert(row.sourcePath)
                XCTAssertEqual(folder(afterBySource[row.sourcePath]), row.newFolder, "\(label) \(row.sourcePath)")
                XCTAssertEqual(afterBySource[row.sourcePath]?.resolvedDate, row.newDate, "\(label) \(row.sourcePath)")
            } else if case .skipped(.identicalCopyBlocks) = row.outcome {
                XCTAssertEqual(folder(afterBySource[row.sourcePath]), row.oldFolder, "\(label) blocked \(row.sourcePath)")
            }
        }
        for (path, item) in beforeBySource where !changed.contains(path) {
            XCTAssertEqual(folder(afterBySource[path]), folder(item), "\(label) \(path) was not written")
            XCTAssertEqual(afterBySource[path]?.resolvedDate, item.resolvedDate, "\(label) \(path) was not written")
        }
    }

    // AGENTS-INVARIANT: 36
    func testPlannerAndPreviewAgreeWhenAPartnerHasAnExactCopy() throws {
        let when = PhotoMetadataDate(date: Date(timeIntervalSince1970: 1_718_359_200))
        for structure in FolderStructure.allCases {
            let label = "partner-copy \(structure)"
            let scenario = try makeScenario(
                named: "partner-copy-\(structure.rawValue.replacingOccurrences(of: "/", with: "-"))",
                extraFiles: [
                    ("Pair/IMG_1.jpg", "pair-jpeg", PhotoMetadataDate(
                        date: Date(timeIntervalSince1970: 1_718_359_200), cameraModel: "Canon S"
                    )),
                    ("Pair/IMG_1.CR2", "pair-raw", when),
                    ("Elsewhere/IMG_1.CR2", "pair-raw", when),
                ]
            )
            let before = try scenario.plan(structure)
            let jpeg = try scenario.discoveredPath("Pair/IMG_1.jpg")
            let raw = try scenario.discoveredPath("Pair/IMG_1.CR2")
            let copy = try scenario.discoveredPath("Elsewhere/IMG_1.CR2")
            let correction = BatchClockCorrection.shift(seconds: 22 * 3_600)
            let preview = BatchClockPlanner.preview(
                items: before.previewReviewItems,
                selection: BatchClockSelection(cameraModels: ["Canon S"]),
                correction: correction,
                partners: [jpeg: [raw], raw: [jpeg]],
                context: scenario.context(structure)
            )
            XCTAssertEqual(Set(preview.rows.map(\.sourcePath)), [jpeg, raw, copy], label)
            XCTAssertEqual(preview.rows.first { $0.sourcePath == copy }?.pairedWith, raw, label)
            XCTAssertEqual(preview.changeCount, 3, label)

            try scenario.apply(preview, correction: correction)
            let after = try scenario.plan(structure)
            try assertPlannerAgrees(preview: preview, before: before, after: after, label)
        }
    }

    // AGENTS-INVARIANT: 36
    func testPlannerAndPreviewAgreeWhenATwinCannotChange() throws {
        let corrections: [BatchClockCorrection] = [
            // t1 is already on the target day at the same time; t2 is not.
            .assignDay(year: 2024, month: 7, day: 4),
            // u2 has no date to shift.
            .shift(seconds: 22 * 3_600),
        ]
        for structure in FolderStructure.allCases {
            for (index, correction) in corrections.enumerated() {
                let label = "cannot-change \(structure) \(correction)"
                let scenario = try makeScenario(
                    named: "cannot-change-\(structure.rawValue.replacingOccurrences(of: "/", with: "-"))-\(index)",
                    extraFiles: [
                        ("Twins/t1.jpg", "twin-t", PhotoMetadataDate(date: Date(timeIntervalSince1970: 1_720_087_200))),
                        ("Twins/t2.jpg", "twin-t", PhotoMetadataDate(date: Date(timeIntervalSince1970: 1_718_362_800))),
                        ("Twins/u1.jpg", "twin-u", PhotoMetadataDate(date: Date(timeIntervalSince1970: 1_718_800_000))),
                        ("Twins/u2.jpg", "twin-u", nil),
                    ]
                )
                let before = try scenario.plan(structure)
                let preview = BatchClockPlanner.preview(
                    items: before.previewReviewItems,
                    selection: BatchClockSelection(),
                    correction: correction,
                    partners: [:],
                    context: scenario.context(structure)
                )
                let blocked = preview.rows.filter { $0.outcome == .skipped(.identicalCopyBlocks) }
                XCTAssertEqual(blocked.count, 2, label)
                XCTAssertTrue(
                    blocked.allSatisfy { $0.sourcePath.contains(index == 0 ? "/t" : "/u") },
                    label
                )
                XCTAssertGreaterThan(preview.changeCount, 0, label)

                try scenario.apply(preview, correction: correction)
                let after = try scenario.plan(structure)
                try assertPlannerAgrees(preview: preview, before: before, after: after, label)
            }
        }
    }

    // AGENTS-INVARIANT: 36
    func testUndoOfATwinRestoresTheDateItInheritedFromAHandMadeRow() throws {
        // Trip/b.jpg has a hand-made date and event name; the identical Other/b.jpg has no row and gets
        // both through the planner's identity fallback. Apply and undo must leave the plan as it was.
        let scenario = try makeScenario(named: "twin-undo")
        try scenario.seedOverride(
            date: Date(timeIntervalSince1970: 1_718_000_000),
            eventName: "June Trip",
            forFileAt: "Trip/b.jpg"
        )

        let before = try scenario.plan(.yyyyMonEvent)
        let rowsBefore = try scenario.overrideRows()
        let twins = before.previewReviewItems.filter { $0.sourcePath.hasSuffix("/b.jpg") }
        XCTAssertEqual(twins.count, 2)
        XCTAssertEqual(Set(twins.map(\.dateSource)), [.userOverride], "both copies get the hand-made date")
        let correction = BatchClockCorrection.shift(seconds: 40 * 3_600)
        let preview = BatchClockPlanner.preview(
            items: before.previewReviewItems,
            selection: BatchClockSelection(),
            correction: correction,
            partners: [:],
            context: scenario.context(.yyyyMonEvent)
        )
        let batchID = UUID()
        try scenario.apply(preview, correction: correction, batchID: batchID)
        let during = try scenario.plan(.yyyyMonEvent)
        XCTAssertNotEqual(
            during.copyJobs.map(\.destinationPath).sorted(),
            before.copyJobs.map(\.destinationPath).sorted()
        )

        let undone = try scenario.undo(batchID)
        XCTAssertEqual(undone.keptBecauseChanged, 0)
        // Only Trip/b.jpg had a row of its own. The row the batch made for Other/b.jpg is deleted, so
        // the identity is back to one row and the planner's fallback reaches every copy again.
        XCTAssertEqual(undone.restored, 1)
        XCTAssertEqual(undone.removed, 4)
        XCTAssertEqual(try scenario.overrideRows(), rowsBefore, "undo leaves exactly the rows that were there before")

        let after = try scenario.plan(.yyyyMonEvent)
        XCTAssertEqual(
            after.previewReviewItems.sorted { $0.sourcePath < $1.sourcePath },
            before.previewReviewItems.sorted { $0.sourcePath < $1.sourcePath }
        )
        XCTAssertEqual(
            after.copyJobs.map(\.destinationPath).sorted(),
            before.copyJobs.map(\.destinationPath).sorted()
        )
    }

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 36
    func testApplyingABatchLeavesSourceFilesByteAndTimeIdentical() throws {
        let scenario = try makeScenario(named: "source-readonly")
        try scenario.seedEventName("June Trip", forFileAt: "Trip/Day2/c.jpg")
        // An extended attribute on a source file must survive too.
        let attributeName = "com.chronoframe.test.marker"
        let marked = scenario.source.appendingPathComponent("Trip/a.jpg")
        let marker = Array("keep".utf8)
        XCTAssertEqual(setxattr(marked.path, attributeName, marker, marker.count, 0, 0), 0)
        // Old, distinct modification times, so a touched file would show.
        let fixed = Date(timeIntervalSince1970: 1_500_000_000)
        for url in scenario.sourceFiles {
            try FileManager.default.setAttributes([.modificationDate: fixed], ofItemAtPath: url.path)
        }

        let snapshotBefore = try snapshot(of: scenario.source)
        XCTAssertEqual(snapshotBefore.files.count, 5)
        XCTAssertEqual(snapshotBefore.files["Trip/a.jpg"]?.extendedAttributeNames.contains(attributeName), true)

        let planBefore = try scenario.plan(.yyyyMMDD)
        let correction = BatchClockCorrection.shift(seconds: 22 * 3_600)
        let preview = BatchClockPlanner.preview(
            items: planBefore.previewReviewItems,
            selection: BatchClockSelection(),
            correction: correction,
            partners: [:],
            context: scenario.context(.yyyyMMDD)
        )
        let batchID = UUID()
        try scenario.apply(preview, correction: correction, batchID: batchID)
        XCTAssertEqual(try snapshot(of: scenario.source), snapshotBefore, "after apply")

        _ = try scenario.plan(.yyyyMMDD)
        XCTAssertEqual(try snapshot(of: scenario.source), snapshotBefore, "after re-plan")

        let undone = try scenario.undo(batchID)
        XCTAssertEqual(undone.keptBecauseChanged, 0)
        _ = try scenario.plan(.yyyyMMDD)
        XCTAssertEqual(try snapshot(of: scenario.source), snapshotBefore, "after undo and re-plan")
    }

    // AGENTS-INVARIANT: 36
    func testBatchThenUndoThenPlanMatchesThePlanBeforeTheBatch() throws {
        let scenario = try makeScenario(named: "round-trip")
        try scenario.seedEventName("June Trip", forFileAt: "Trip/Day2/c.jpg")
        // A hand-made date the batch will replace and undo must bring back.
        let handMade = Date(timeIntervalSince1970: 1_718_000_000)
        try scenario.seedDate(handMade, forFileAt: "Trip/a.jpg")

        let before = try scenario.plan(.yyyyMonEvent)
        let correction = BatchClockCorrection.shift(seconds: 40 * 3_600)
        let preview = BatchClockPlanner.preview(
            items: before.previewReviewItems,
            selection: BatchClockSelection(),
            correction: correction,
            partners: [:],
            context: scenario.context(.yyyyMonEvent)
        )
        let batchID = UUID()
        try scenario.apply(preview, correction: correction, batchID: batchID)

        let during = try scenario.plan(.yyyyMonEvent)
        XCTAssertNotEqual(
            during.copyJobs.map(\.destinationPath).sorted(),
            before.copyJobs.map(\.destinationPath).sorted(),
            "the batch must change the plan, or this test proves nothing"
        )

        let undone = try scenario.undo(batchID)
        // a.jpg (hand-made date) and c.jpg (event name) keep their rows; the other three rows go.
        XCTAssertEqual(undone.restored, 2)
        XCTAssertEqual(undone.removed, 3)
        XCTAssertEqual(undone.keptBecauseChanged, 0)

        let after = try scenario.plan(.yyyyMonEvent)
        XCTAssertEqual(
            after.previewReviewItems.sorted { $0.sourcePath < $1.sourcePath },
            before.previewReviewItems.sorted { $0.sourcePath < $1.sourcePath }
        )
        XCTAssertEqual(
            after.copyJobs.map(\.destinationPath).sorted(),
            before.copyJobs.map(\.destinationPath).sorted()
        )
    }

    // MARK: - Scenario

    private struct Scenario {
        let source: URL
        let destination: URL
        let planner: DryRunPlanner
        let sourceFiles: [URL]
        /// The test running the scenario, which picks the planner's entry point.
        unowned let testCase: XCTestCase

        var databaseURL: URL {
            destination.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
        }

        func plan(_ structure: FolderStructure) throws -> DryRunPlanningResult {
            try testCase.planOnSelectedPath(planner, sourceRoot: source, destinationRoot: destination, folderStructure: structure)
        }

        func context(_ structure: FolderStructure) -> BatchClockContext {
            BatchClockContext(sourceRoot: source.path, destinationRoot: destination.path, folderStructure: structure)
        }

        /// The path the planner discovers a source file under (/private/var/... for a temp folder).
        /// `resolvingSymlinksInPath` strips /private, so use realpath.
        func discoveredPath(_ relativePath: String) throws -> String {
            let url = source.appendingPathComponent(relativePath)
            var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
            guard realpath(url.path, &resolved) != nil else {
                throw CocoaError(.fileNoSuchFile)
            }
            return String(cString: resolved)
        }

        func identity(ofFileAt relativePath: String) throws -> (FileIdentity, String) {
            let url = source.appendingPathComponent(relativePath)
            return (try FileIdentityHasher().hashIdentity(at: url), try discoveredPath(relativePath))
        }

        func seedEventName(_ name: String, forFileAt relativePath: String) throws {
            let (identity, path) = try identity(ofFileAt: relativePath)
            let database = try OrganizerDatabase(url: databaseURL)
            defer { database.close() }
            try database.saveReviewOverride(ReviewOverride(identity: identity, sourcePath: path, eventName: name))
        }

        func seedDate(_ date: Date, forFileAt relativePath: String) throws {
            let (identity, path) = try identity(ofFileAt: relativePath)
            let database = try OrganizerDatabase(url: databaseURL)
            defer { database.close() }
            try database.saveReviewOverride(ReviewOverride(identity: identity, sourcePath: path, captureDate: date))
        }

        func seedOverride(date: Date, eventName: String, forFileAt relativePath: String) throws {
            let (identity, path) = try identity(ofFileAt: relativePath)
            let database = try OrganizerDatabase(url: databaseURL)
            defer { database.close() }
            try database.saveReviewOverride(
                ReviewOverride(identity: identity, sourcePath: path, captureDate: date, eventName: eventName)
            )
        }

        func apply(_ preview: BatchClockPreview, correction: BatchClockCorrection, batchID: UUID = UUID()) throws {
            let database = try OrganizerDatabase(url: databaseURL)
            defer { database.close() }
            _ = try database.applyReviewOverrideBatch(
                id: batchID,
                kind: correction.kind,
                detail: "{}",
                createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                entries: preview.entries
            )
        }

        /// Every override row as (path, date, offset, event, conflict), without timestamps or batch ids.
        func overrideRows() throws -> [String] {
            let database = try OrganizerDatabase(url: databaseURL)
            defer { database.close() }
            return try database.loadReviewOverrides().map { row in
                [
                    row.identity.rawValue,
                    row.sourcePath,
                    row.captureDate.map { String($0.timeIntervalSince1970) } ?? "-",
                    row.bucketTimeZoneOffsetSeconds.map(String.init) ?? "-",
                    row.eventName ?? "-",
                    String(row.dateConflictAccepted),
                ].joined(separator: "|")
            }.sorted()
        }

        func undo(_ batchID: UUID) throws -> ReviewOverrideBatchUndoResult {
            let database = try OrganizerDatabase(url: databaseURL)
            defer { database.close() }
            return try database.undoReviewOverrideBatch(id: batchID, undoneAt: Date(timeIntervalSince1970: 1_800_000_100))
        }
    }

    /// Five real source files: two with EXIF-style offsets, one at the year end, and an exact copy.
    /// `extraFiles`: more source files as (relative path, content, metadata date or nil for none).
    private func makeScenario(
        named name: String,
        extraFiles: [(path: String, content: String, date: PhotoMetadataDate?)] = []
    ) throws -> Scenario {
        let root = temporaryDirectoryURL.appendingPathComponent(name, isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        let fileManager = FileManager.default
        for folder in ["Trip/Day2", "Other"] {
            try fileManager.createDirectory(
                at: source.appendingPathComponent(folder, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)

        var files: [URL] = []
        func write(_ relativePath: String, _ content: String) throws {
            let url = source.appendingPathComponent(relativePath)
            try Data(content.utf8).write(to: url)
            files.append(url)
        }
        try write("Trip/a.jpg", "photo-a-\(name)")
        try write("Trip/b.jpg", "photo-b-\(name)")
        try write("Trip/Day2/c.jpg", "photo-c-\(name)")
        try write("root.jpg", "photo-root-\(name)")
        // An exact copy of Trip/b.jpg in another folder (same name, same bytes).
        try write("Other/b.jpg", "photo-b-\(name)")

        var extraDates: [String: PhotoMetadataDate] = [:]
        for extra in extraFiles {
            let folder = (extra.path as NSString).deletingLastPathComponent
            try fileManager.createDirectory(
                at: source.appendingPathComponent(folder, isDirectory: true),
                withIntermediateDirectories: true
            )
            try write(extra.path, extra.content)
            if let date = extra.date {
                extraDates[(extra.path as NSString).lastPathComponent] = date
            }
        }
        var dates: [String: PhotoMetadataDate] = [
            // 2024-06-14 21:00 UTC is 02:00 on 15 June at +05:00.
            "a.jpg": PhotoMetadataDate(
                date: Date(timeIntervalSince1970: 1_718_398_800),
                bucketTimeZoneOffsetSeconds: 5 * 3_600,
                cameraModel: "Canon EOS R5"
            ),
            "b.jpg": PhotoMetadataDate(date: Date(timeIntervalSince1970: 1_718_359_200)),
            // 2024-06-15 23:30 UTC is 15:30 on 15 June at -08:00.
            "c.jpg": PhotoMetadataDate(
                date: Date(timeIntervalSince1970: 1_718_494_200),
                bucketTimeZoneOffsetSeconds: -8 * 3_600
            ),
            // 2024-12-31 23:00 UTC.
            "root.jpg": PhotoMetadataDate(date: Date(timeIntervalSince1970: 1_735_686_000)),
        ]
        dates.merge(extraDates) { _, extra in extra }
        let reader = DateMapReader(dates: dates)
        return Scenario(
            source: source,
            destination: destination,
            planner: DryRunPlanner(dateResolver: FileDateResolver(metadataReader: reader)),
            sourceFiles: files,
            testCase: self
        )
    }

    // MARK: - Source snapshot

    private struct FileSnapshot: Equatable {
        let size: Int64
        let digest: String
        let modificationTime: Date?
        let creationTime: Date?
        let extendedAttributeNames: [String]
    }

    private struct SourceSnapshot: Equatable {
        let files: [String: FileSnapshot]
        let directories: [String]
    }

    private func snapshot(of root: URL) throws -> SourceSnapshot {
        let fileManager = FileManager.default
        let rootPath = root.path
        var files: [String: FileSnapshot] = [:]
        var directories: [String] = []
        let enumerator = try XCTUnwrap(fileManager.enumerator(atPath: rootPath))
        for case let relative as String in enumerator {
            let full = (rootPath as NSString).appendingPathComponent(relative)
            let attributes = try fileManager.attributesOfItem(atPath: full)
            if (attributes[.type] as? FileAttributeType) == .typeDirectory {
                directories.append(relative)
                continue
            }
            let identity = try FileIdentityHasher().hashIdentity(at: URL(fileURLWithPath: full))
            files[relative] = FileSnapshot(
                size: (attributes[.size] as? NSNumber)?.int64Value ?? -1,
                digest: identity.digest,
                modificationTime: attributes[.modificationDate] as? Date,
                creationTime: attributes[.creationDate] as? Date,
                extendedAttributeNames: extendedAttributeNames(atPath: full)
            )
        }
        return SourceSnapshot(files: files, directories: directories.sorted())
    }

    private func extendedAttributeNames(atPath path: String) -> [String] {
        let length = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard length > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: length)
        let read = listxattr(path, &buffer, length, XATTR_NOFOLLOW)
        guard read > 0 else { return [] }
        let bytes = buffer.prefix(read).map { UInt8(bitPattern: $0) }
        return bytes
            .split(separator: 0)
            .map { String(decoding: $0, as: UTF8.self) }
            .sorted()
    }
}

/// Answers a metadata date by file name; nothing is read from the file.
private struct DateMapReader: MediaMetadataDateReading {
    let dates: [String: PhotoMetadataDate]

    func photoMetadataDate(at url: URL) -> Date? { dates[url.lastPathComponent]?.date }
    func photoMetadataResolvedDate(at url: URL) -> PhotoMetadataDate? { dates[url.lastPathComponent] }
    func fileSystemCreationDate(at url: URL) -> Date? { nil }
    func fileSystemModificationDate(at url: URL) -> Date? { nil }
}

/// The same tests through the entry points the app uses (LivePathSupport.swift).
final class ChronoframeCoreBatchClockParityLivePathTests: ChronoframeCoreBatchClockParityTests {}
