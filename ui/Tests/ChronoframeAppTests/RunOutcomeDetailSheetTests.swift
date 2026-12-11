#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

/// C-08: the pure helpers behind the "Every File in This Copy" sheet. No view
/// is rendered; the sheet itself only lays these rows out.
@MainActor
final class RunOutcomeDetailSheetTests: XCTestCase {
    private func item(
        _ name: String,
        outcome: RunItemOutcome,
        role: RunItemRole = .media,
        owner: String? = nil,
        destination: String? = nil
    ) -> RunOutcomeItem {
        RunOutcomeItem(
            sourcePath: "/Source/\(name)",
            sourceName: name,
            role: role,
            ownerSourcePath: owner,
            outcome: outcome,
            destinationPath: destination
        )
    }

    private func record(
        scope: RunOutcomeScope = .full,
        items: [RunOutcomeItem],
        exclusions: RunDiscoveryExclusions = RunDiscoveryExclusions()
    ) -> RunOutcomeRecord {
        RunOutcomeRecord(
            runID: UUID(),
            scope: scope,
            sourceKind: .folder,
            receiptRelativePaths: [],
            sourceRoot: "/Source",
            destinationRoot: "/Dest",
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            finishedAt: Date(timeIntervalSince1970: 1_700_000_100),
            runStatus: "finished",
            items: items,
            exclusions: exclusions
        )
    }

    func testRebuildPreviewOnlyForARecordOfTheFoldersInSetup() {
        let rec = record(items: [])  // source "/Source", destination "/Dest"

        XCTAssertTrue(RunOutcomeDetailSheet.canRebuildPreview(record: rec, setupSourcePath: "/Source", setupDestinationPath: "/Dest"))
        XCTAssertTrue(
            RunOutcomeDetailSheet.canRebuildPreview(record: rec, setupSourcePath: " /Source/ ", setupDestinationPath: "/Dest/./"),
            "Trailing slashes and surrounding spaces are not a different folder"
        )
        XCTAssertFalse(RunOutcomeDetailSheet.canRebuildPreview(record: rec, setupSourcePath: "/Other", setupDestinationPath: "/Dest"))
        XCTAssertFalse(RunOutcomeDetailSheet.canRebuildPreview(record: rec, setupSourcePath: "/Source", setupDestinationPath: "/Elsewhere"))
        XCTAssertFalse(RunOutcomeDetailSheet.canRebuildPreview(record: rec, setupSourcePath: "/Source-old", setupDestinationPath: "/Dest"))
        XCTAssertFalse(RunOutcomeDetailSheet.canRebuildPreview(record: rec, setupSourcePath: "", setupDestinationPath: "/Dest"))
        XCTAssertFalse(RunOutcomeDetailSheet.canRebuildPreview(record: rec, setupSourcePath: "/Source", setupDestinationPath: "  "))
    }

    private func sampleItems() -> [RunOutcomeItem] {
        [
            item("IMG_0001.JPG", outcome: .copiedVerified, destination: "/Dest/2024/01/IMG_0001.JPG"),
            item("IMG_0002.JPG", outcome: .alreadyPresent, destination: "/Dest/2024/01/IMG_0002.JPG"),
            item("IMG_0003.JPG", outcome: .skipped, destination: "/Dest/2024/01/IMG_0003.JPG"),
            item("IMG_0004.JPG", outcome: .failed),
            item("IMG_0005.JPG", outcome: .unreadable),
            item("IMG_0006.JPG", outcome: .unresolved),
            item("IMG_0007.XMP", outcome: .companionNotCopied, role: .companion),
        ]
    }

    private func names(_ rows: [RunOutcomeDetailSheet.Row]) -> [String] {
        rows.compactMap { row in
            if case let .item(item) = row.content { return item.sourceName }
            return nil
        }
    }

    func testFilterAndSearchReduceRows() {
        let record = record(items: sampleItems())

        XCTAssertEqual(RunOutcomeDetailSheet.filteredRows(record: record, filter: .all, search: "").count, 7)
        XCTAssertEqual(
            names(RunOutcomeDetailSheet.filteredRows(record: record, filter: .copied, search: "")),
            ["IMG_0001.JPG"]
        )
        XCTAssertEqual(
            names(RunOutcomeDetailSheet.filteredRows(record: record, filter: .alreadyThere, search: "")),
            ["IMG_0002.JPG", "IMG_0003.JPG"]
        )
        XCTAssertEqual(
            names(RunOutcomeDetailSheet.filteredRows(record: record, filter: .notCopied, search: "")),
            ["IMG_0004.JPG", "IMG_0005.JPG", "IMG_0006.JPG", "IMG_0007.XMP"]
        )
        // Search is a case-insensitive match on the file name, inside the filter.
        XCTAssertEqual(
            names(RunOutcomeDetailSheet.filteredRows(record: record, filter: .all, search: "img_0003")),
            ["IMG_0003.JPG"]
        )
        XCTAssertEqual(
            names(RunOutcomeDetailSheet.filteredRows(record: record, filter: .copied, search: "0003")),
            []
        )
        XCTAssertEqual(
            names(RunOutcomeDetailSheet.filteredRows(record: record, filter: .all, search: "  xmp ")),
            ["IMG_0007.XMP"]
        )
    }

    func testCompanionsAndEditedVersionsFollowTheirOwner() {
        let owner = "/Source/IMG_0100.JPG"
        let record = record(items: [
            item("IMG_0100.JPG", outcome: .copiedVerified, destination: "/Dest/IMG_0100.JPG"),
            item("IMG_0100-edited.JPG", outcome: .copiedVerified, role: .editedVersion, owner: owner, destination: "/Dest/IMG_0100-edited.JPG"),
            item("IMG_0100.XMP", outcome: .copiedVerified, role: .companion, owner: owner, destination: "/Dest/IMG_0100.XMP"),
            item("IMG_0101.JPG", outcome: .copiedVerified, destination: "/Dest/IMG_0101.JPG"),
            // A sidecar the planner listed without an owner has nobody to sit under.
            item("IMG_0102.XMP", outcome: .companionNotCopied, role: .companion),
        ])

        let rows = RunOutcomeDetailSheet.filteredRows(record: record, filter: .all, search: "")
        XCTAssertEqual(
            names(rows),
            ["IMG_0100.JPG", "IMG_0100-edited.JPG", "IMG_0100.XMP", "IMG_0101.JPG", "IMG_0102.XMP"]
        )
        XCTAssertEqual(rows.map(\.isIndented), [false, true, true, false, false])
    }

    func testWaitingFilterOnlyForFreeBatch() {
        // Only a free batch has files that wait for the next copy.
        let full = record(scope: .full, items: sampleItems())
        let batch = record(scope: .freeBatch, items: sampleItems() + [item("IMG_0008.JPG", outcome: .waiting)])

        XCTAssertFalse(RunOutcomeDetailSheet.availableFilters(for: full).contains(.waiting))
        XCTAssertTrue(RunOutcomeDetailSheet.availableFilters(for: batch).contains(.waiting))
        XCTAssertEqual(
            RunOutcomeDetailSheet.availableFilters(for: full),
            [.all, .copied, .alreadyThere, .notCopied, .leftOut]
        )
        XCTAssertEqual(
            names(RunOutcomeDetailSheet.filteredRows(record: batch, filter: .waiting, search: "")),
            ["IMG_0008.JPG"]
        )
        XCTAssertEqual(RunOutcomeDetailSheet.filteredRows(record: full, filter: .waiting, search: "").count, 0)
    }

    func testLeftOutShowsMoreRowWhenCapped() {
        var exclusions = RunDiscoveryExclusions()
        exclusions.record(RunExcludedItem(path: "/Source/.DS_Store", reason: .hidden))
        exclusions.record(RunExcludedItem(path: "/Source/notes.txt", reason: .unsupportedType))
        // Counts are complete; only two were listed (the cap in the real record is 5,000).
        exclusions.counts[RunExclusionReason.hidden.rawValue] = 6
        exclusions.recordUnassessed("/Source/Locked")
        let record = record(items: sampleItems(), exclusions: exclusions)

        let rows = RunOutcomeDetailSheet.filteredRows(record: record, filter: .leftOut, search: "")
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows[0].content, .leftOut(path: "/Source/.DS_Store", reason: .hidden))
        XCTAssertEqual(rows[1].content, .leftOut(path: "/Source/notes.txt", reason: .unsupportedType))
        XCTAssertEqual(rows[2].content, .leftOut(path: "/Source/Locked", reason: nil))
        // 7 left out in total (6 hidden + 1 unsupported), 2 listed.
        XCTAssertEqual(rows[3].content, .more(count: 5))
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)

        // Not capped: no "and N more" row.
        var complete = RunDiscoveryExclusions()
        complete.record(RunExcludedItem(path: "/Source/.DS_Store", reason: .hidden))
        let uncapped = RunOutcomeDetailSheet.filteredRows(
            record: self.record(items: [], exclusions: complete), filter: .leftOut, search: ""
        )
        XCTAssertEqual(uncapped.count, 1)
    }

    func testLeftOutDoesNotShowAPathTwice() {
        // D-FAA-134: a path can be both listed as left out and reported as an
        // unreadable folder. It is one row, under its left-out reason.
        var exclusions = RunDiscoveryExclusions()
        exclusions.record(RunExcludedItem(path: "/Source/Link", reason: .symlinkOrPackage))
        exclusions.recordUnassessed("/Source/Link")
        exclusions.recordUnassessed("/Source/Other")
        let record = record(items: [], exclusions: exclusions)

        let rows = RunOutcomeDetailSheet.filteredRows(record: record, filter: .leftOut, search: "")
        XCTAssertEqual(rows.map(\.content), [
            .leftOut(path: "/Source/Link", reason: .symlinkOrPackage),
            .leftOut(path: "/Source/Other", reason: nil),
        ])
        // Searching the last path component narrows the list and drops the "more" row.
        XCTAssertEqual(
            RunOutcomeDetailSheet.filteredRows(record: record, filter: .leftOut, search: "other").count,
            1
        )
    }

    func testRevealUsesDestinationThenSource() {
        let copied = item("a.jpg", outcome: .copiedVerified, destination: "/Dest/a.jpg")
        let failed = item("b.jpg", outcome: .failed)
        let emptyDestination = item("c.jpg", outcome: .skipped, destination: "")
        XCTAssertEqual(RunOutcomeDetailSheet.revealPath(for: copied), "/Dest/a.jpg")
        XCTAssertEqual(RunOutcomeDetailSheet.revealPath(for: failed), "/Source/b.jpg")
        XCTAssertEqual(RunOutcomeDetailSheet.revealPath(for: emptyDestination), "/Source/c.jpg")
    }

    func testNotesFollowTheRecordAndSkipReconciliationWithoutMetrics() {
        // 3 media files found; the shipped line says 2 were found.
        let items = [
            item("a.jpg", outcome: .copiedVerified, destination: "/Dest/a.jpg"),
            item("b.jpg", outcome: .copiedVerified, destination: "/Dest/b.jpg"),
            item("c.jpg", outcome: .unresolved),
        ]
        let full = record(items: items)
        let metrics = RunMetrics(discoveredCount: 2, plannedCount: 2, copiedCount: 2)

        let withMetrics = RunOutcomeDetailSheet.notes(for: full, metrics: metrics)
        XCTAssertNil(withMetrics.partial)
        XCTAssertEqual(
            withMetrics.mismatch,
            "This list and the summary differ by 1. Open History for the full record."
        )
        XCTAssertEqual(
            withMetrics.unresolved,
            "1 could not be confirmed. Preview again to see what is left to copy."
        )

        // Opened from History: no summary line, nothing to compare against.
        let fromHistory = RunOutcomeDetailSheet.notes(for: full, metrics: nil)
        XCTAssertNil(fromHistory.mismatch)
        XCTAssertNotNil(fromHistory.unresolved)

        let resumed = RunOutcomeDetailSheet.notes(for: record(scope: .resumed, items: items), metrics: metrics)
        XCTAssertEqual(resumed.partial, RunOutcomeCopy.partialNote)
        XCTAssertNil(resumed.mismatch)

        let agreeing = RunOutcomeDetailSheet.notes(
            for: record(items: Array(items.prefix(2))),
            metrics: metrics
        )
        XCTAssertNil(agreeing.mismatch)
        XCTAssertNil(agreeing.unresolved)
    }

    func testRecordLoadsOffMainAndFailureIsPlain() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("outcome-sheet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let good = directory.appendingPathComponent("run_outcome_ok.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let source = record(items: sampleItems())
        try encoder.encode(source).write(to: good)
        let loaded = try await RunOutcomeDetailSheet.loadRecord(atPath: good.path)
        XCTAssertEqual(loaded, source)

        let bad = directory.appendingPathComponent("run_outcome_bad.json")
        try Data("not json".utf8).write(to: bad)
        do {
            _ = try await RunOutcomeDetailSheet.loadRecord(atPath: bad.path)
            XCTFail("Expected a read failure")
        } catch {
            // The view shows RunOutcomeDetailSheet.loadFailureMessage, never the raw error.
        }
        XCTAssertEqual(
            RunOutcomeDetailSheet.loadFailureMessage,
            "Chronoframe couldn't open the list for this copy. Your copies and the receipt are not affected."
        )
    }
}
