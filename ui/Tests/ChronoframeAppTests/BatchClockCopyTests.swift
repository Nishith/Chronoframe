#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp
@testable import ChronoframeAppCore

/// BCL C-05: the words the Fix Camera Clock sheet and Review panel use. Pure
/// copy tests; no view is rendered.
@MainActor
final class BatchClockCopyTests: XCTestCase {
    func testSummaryLineOmitsZeroPartsAndUsesSingularForOne() {
        XCTAssertEqual(
            BatchClockCopy.summaryLine(selected: 12, partners: 3, changing: 14, moving: 5),
            "12 selected, 3 more because they belong with them. 14 will change date, 5 will move to another folder."
        )
        XCTAssertEqual(
            BatchClockCopy.summaryLine(selected: 1, partners: 1, changing: 1, moving: 1),
            "1 selected, 1 more because it belongs with them. 1 will change date, 1 will move to another folder."
        )
        XCTAssertEqual(
            BatchClockCopy.summaryLine(selected: 12, partners: 0, changing: 12, moving: 0),
            "12 selected. 12 will change date."
        )
        XCTAssertEqual(
            BatchClockCopy.summaryLine(selected: 4, partners: 0, changing: 0, moving: 0),
            "4 selected."
        )
        XCTAssertEqual(
            BatchClockCopy.summaryLine(selected: 0, partners: 0, changing: 0, moving: 0),
            BatchClockCopy.nothingSelected
        )
    }

    func testBannerSentenceFollowsTheStoreNotice() {
        XCTAssertEqual(
            BatchClockCopy.noticeMessage(.applied(count: 2)),
            "Camera clock corrected for 2 items. Rebuild the preview before copying."
        )
    }

    // AGENTS-INVARIANT: 36
    func testReviewHeaderSaysToRebuildWhenTheRowsAreOutOfDate() {
        XCTAssertEqual(
            PreviewReviewPanel.headerMessage(rowsAreOutOfDate: true, isStale: true, needsAttentionCount: 3),
            "The dates shown may be out of date. Rebuild the preview to keep editing."
        )
        XCTAssertEqual(
            PreviewReviewPanel.headerMessage(rowsAreOutOfDate: false, isStale: true, needsAttentionCount: 3),
            "Your changes are saved. Rebuild the preview before copying."
        )
    }

    // AGENTS-INVARIANT: 36
    func testRowEditorsAreOffWhileACorrectionIsBeingWrittenOrTheRowsAreOutOfDate() {
        XCTAssertFalse(PreviewReviewPanel.rowEditorsAreDisabled(rowsAreOutOfDate: false, isBatchWorkPending: false))
        XCTAssertTrue(PreviewReviewPanel.rowEditorsAreDisabled(rowsAreOutOfDate: false, isBatchWorkPending: true))
        XCTAssertTrue(PreviewReviewPanel.rowEditorsAreDisabled(rowsAreOutOfDate: true, isBatchWorkPending: false))
    }

    func testEverySkipReasonHasATitle() {
        // The switch has no default: a new reason stops compiling here until it gets a title.
        func expected(_ reason: BatchClockSkipReason) -> String {
            switch reason {
            case .alreadyInLibrary: return "Already in your library"
            case .unreadable: return "Could not be read"
            case .noDate: return "No date to shift"
            case .outOfRange: return "Result is outside a valid date range"
            case .identicalCopyBlocks: return "An identical copy cannot be corrected, so this file is left as it is"
            case .partnerBlocks: return "The file it belongs with cannot be corrected, so this file is left as it is"
            }
        }
        let all: [BatchClockSkipReason] = [.alreadyInLibrary, .unreadable, .noDate, .outOfRange, .identicalCopyBlocks, .partnerBlocks]
        for reason in all {
            XCTAssertEqual(BatchClockCopy.skipReasonTitle(reason), expected(reason))
        }
        XCTAssertEqual(Set(all.map(BatchClockCopy.skipReasonTitle)).count, all.count)
    }

    func testAppliedAndUndoMessagesUseSingularForOne() {
        XCTAssertEqual(
            BatchClockCopy.appliedMessage(count: 1),
            "Camera clock corrected for 1 item. Rebuild the preview before copying."
        )
        XCTAssertEqual(
            BatchClockCopy.appliedMessage(count: 40),
            "Camera clock corrected for 40 items. Rebuild the preview before copying."
        )
        XCTAssertEqual(
            BatchClockCopy.undoMessage(restored: 1, removed: 0, kept: 0),
            "Undid the clock correction for 1 item."
        )
        XCTAssertEqual(
            BatchClockCopy.undoMessage(restored: 5, removed: 2, kept: 0),
            "Undid the clock correction for 7 items."
        )
        XCTAssertEqual(
            BatchClockCopy.undoMessage(restored: 5, removed: 0, kept: 1),
            "Undid the clock correction for 5 items. 1 was changed after the batch and was left as it is."
        )
        XCTAssertEqual(
            BatchClockCopy.undoMessage(restored: 1, removed: 0, kept: 3),
            "Undid the clock correction for 1 item. 3 were changed after the batch and were left as they are."
        )
        XCTAssertEqual(BatchClockCopy.pairedWith("IMG_1.CR3"), "With IMG_1.CR3")
        XCTAssertEqual(BatchClockCopy.rowMoves, "Moves")
        XCTAssertEqual(BatchClockCopy.unknownCamera, "Unknown camera")
        XCTAssertEqual(
            BatchClockCopy.applyFailed,
            "Chronoframe couldn't save the clock correction. Nothing was changed."
        )
        XCTAssertEqual(
            BatchClockCopy.undoFailed,
            "Chronoframe couldn't undo the clock correction. Nothing was changed."
        )
    }

    func testNoStringSaysRunRevertMetadataChangedOrSafeToDelete() throws {
        var strings: [String] = []
        for reason in [BatchClockSkipReason.alreadyInLibrary, .unreadable, .noDate, .outOfRange, .identicalCopyBlocks, .partnerBlocks] {
            strings.append(BatchClockCopy.skipReasonTitle(reason))
        }
        for count in [0, 1, 2, 250] {
            strings.append(BatchClockCopy.appliedMessage(count: count))
            strings.append(BatchClockCopy.undoMessage(restored: count, removed: count, kept: count))
            strings.append(BatchClockCopy.undoMessage(restored: count, removed: 0, kept: 0))
            strings.append(BatchClockCopy.summaryLine(selected: count, partners: count, changing: count, moving: count))
            strings.append(PluralPhrases.batchClockApply(count))
        }
        strings += [
            BatchClockCopy.unknownCamera, BatchClockCopy.applyFailed, BatchClockCopy.undoFailed,
            BatchClockCopy.rowMoves, BatchClockCopy.pairedWith("IMG_1.JPG"), BatchClockCopy.nothingSelected,
            BatchClockCopy.originalsNote, BatchClockCopy.pairsNote, BatchClockCopy.finalNamesNote,
            BatchClockCopy.everythingInThisPreview, BatchClockCopy.shiftClampedNote,
            BatchClockCopy.rowAccessibilityLabel(
                file: "IMG_1.JPG", dateNow: "Jun 15, 2024", folderNow: "2024/06/15",
                newDate: "Jun 16, 2024", newFolder: "2024/06/16"
            ),
            BatchClockCopy.skippedRowAccessibilityLabel(file: "IMG_1.JPG", reason: "No date to shift"),
        ]

        let forbidden = try [
            NSRegularExpression(pattern: "\\brun(s|ning)?\\b", options: .caseInsensitive),
            NSRegularExpression(pattern: "\\brevert", options: .caseInsensitive),
            NSRegularExpression(pattern: "metadata (was |were )?changed", options: .caseInsensitive),
            NSRegularExpression(pattern: "safe to delete", options: .caseInsensitive),
        ]
        for string in strings {
            XCTAssertFalse(string.isEmpty)
            let range = NSRange(string.startIndex..., in: string)
            for expression in forbidden {
                XCTAssertNil(expression.firstMatch(in: string, range: range), "Forbidden wording in: \(string)")
            }
        }
    }

    func testAccessibilityLabelPartsComeFromLocalizedTemplates() throws {
        XCTAssertEqual(
            BatchClockCopy.skippedRowAccessibilityLabel(file: "IMG_1.JPG", reason: "No date to shift"),
            "IMG_1.JPG, not changed. No date to shift"
        )
        XCTAssertEqual(
            BatchClockCopy.partnerAccessibilityLabel("IMG_1.JPG", partnerFileName: "IMG_1.CR2"),
            "IMG_1.JPG, belongs with IMG_1.CR2"
        )
        XCTAssertEqual(BatchClockCopy.movesAccessibilityLabel("IMG_1.JPG"), "IMG_1.JPG, moves to another folder")

        // Each template is a catalog key with its own German entry.
        let german = try germanAppBundle()
        XCTAssertEqual(
            AppLocalization.format("%1$@, not changed. %2$@", "IMG_1.JPG", "Kein Datum", bundle: german),
            "IMG_1.JPG, nicht geändert. Kein Datum"
        )
        XCTAssertEqual(
            AppLocalization.format("%1$@, belongs with %2$@", "IMG_1.JPG", "IMG_1.CR2", bundle: german),
            "IMG_1.JPG, gehört zu IMG_1.CR2"
        )
        XCTAssertEqual(
            AppLocalization.format("%@, moves to another folder", "IMG_1.JPG", bundle: german),
            "IMG_1.JPG, wird in einen anderen Ordner verschoben"
        )
    }

    func testRowAccessibilityLabelReadsAsOneSentence() {
        XCTAssertEqual(
            BatchClockCopy.rowAccessibilityLabel(
                file: "IMG_1.JPG", dateNow: "Jun 15, 2024", folderNow: "2024/06/15",
                newDate: "Jun 16, 2024", newFolder: "2024/06/16"
            ),
            "IMG_1.JPG, now Jun 15, 2024 in 2024/06/15, becomes Jun 16, 2024 in 2024/06/16"
        )
    }
}
