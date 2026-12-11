#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

/// The words of the Verify workspace (C-08). Plain, specific, and never a claim that
/// a folder is "safe": Verify notices changes, it cannot prove a file was never damaged.
final class VerifyCopyTests: XCTestCase {
    func testEveryStatusHasDetailText() {
        for status in GuardianIntegrityStatus.allCases where status != .verified {
            let text = VerifyCopy.detail(for: status)
            XCTAssertNotNil(text, "\(status) has no detail text")
            XCTAssertFalse(text?.isEmpty ?? true, "\(status) has empty detail text")
        }
        // A verified file never becomes a row (C-04), so it has no detail line.
        XCTAssertNil(VerifyCopy.detail(for: .verified))

        XCTAssertEqual(VerifyCopy.detail(for: .corrupt), "Content changed, date unchanged")
        XCTAssertEqual(VerifyCopy.detail(for: .modified), "Content and modification date changed")
        XCTAssertEqual(VerifyCopy.detail(for: .missing), "Missing")
        XCTAssertEqual(VerifyCopy.detail(for: .unreadable), "Couldn't be read")
        XCTAssertEqual(VerifyCopy.detail(for: .dataless), "Not downloaded from iCloud")
        XCTAssertEqual(VerifyCopy.detail(for: .changedDuringScan), "Changed while being checked")
        XCTAssertEqual(VerifyCopy.detail(for: .new), "Not tracked yet")
    }

    func testCountPhrasesUseSingularForOne() {
        XCTAssertEqual(VerifyCopy.unchanged(1), "1 file unchanged")
        XCTAssertEqual(VerifyCopy.unchanged(2), "2 files unchanged")
        XCTAssertEqual(VerifyCopy.unchanged(0), "0 files unchanged")
        XCTAssertEqual(VerifyCopy.changed(1), "1 file changed")
        XCTAssertEqual(VerifyCopy.changed(3), "3 files changed")
        XCTAssertEqual(VerifyCopy.missing(1), "1 file missing")
        XCTAssertEqual(VerifyCopy.missing(4), "4 files missing")
        XCTAssertEqual(VerifyCopy.couldNotCheck(1), "1 file couldn't be checked")
        XCTAssertEqual(VerifyCopy.couldNotCheck(5), "5 files couldn't be checked")
        XCTAssertEqual(VerifyCopy.notTracked(1), "1 file not tracked yet")
        XCTAssertEqual(VerifyCopy.notTracked(6), "6 files not tracked yet")

        XCTAssertEqual(
            VerifyCopy.receiptMatches(1),
            "1 file matches Chronoframe's copy receipts and will be tracked from it."
        )
        XCTAssertEqual(
            VerifyCopy.receiptMatches(7),
            "7 files match Chronoframe's copy receipts and will be tracked from them."
        )
        XCTAssertEqual(
            VerifyCopy.receiptMismatches(1),
            "1 file no longer matches Chronoframe's copy receipts, so it is recorded from its receipt, not as it is today. The next check lists it as changed."
        )
        XCTAssertEqual(
            VerifyCopy.receiptMismatches(4),
            "4 files no longer match Chronoframe's copy receipts, so they are recorded from the receipts, not as they are today. The next check lists them as changed."
        )
        XCTAssertEqual(
            VerifyCopy.trackingConfirmMessage(count: 1),
            "Chronoframe will record 1 file as it is today. Nothing in the folder is changed."
        )
        XCTAssertEqual(
            VerifyCopy.trackingConfirmMessage(count: 8),
            "Chronoframe will record 8 files as they are today. Nothing in the folder is changed."
        )
        XCTAssertEqual(
            VerifyCopy.markExpectedConfirmMessage(count: 1),
            "Chronoframe will record the current state of 1 file as correct, and stop expecting files that were removed. Use this only for changes you made on purpose."
        )
        XCTAssertEqual(
            VerifyCopy.markExpectedConfirmMessage(count: 2),
            "Chronoframe will record the current state of 2 files as correct, and stop expecting files that were removed. Use this only for changes you made on purpose."
        )
        XCTAssertEqual(
            VerifyCopy.trackedLine(count: 1, date: "Dec 2, 2026"),
            "Tracking 1 file as of Dec 2, 2026. The next check compares every tracked photo and video against this record."
        )
        XCTAssertEqual(
            VerifyCopy.trackedLine(count: 9, date: "Dec 2, 2026"),
            "Tracking 9 files as of Dec 2, 2026. The next check compares every tracked photo and video against this record."
        )
        XCTAssertEqual(
            VerifyCopy.notificationBody(folderName: "Archive", count: 1),
            "1 file in Archive changed or went missing since the last check. Nothing in the folder was changed."
        )
        XCTAssertEqual(
            VerifyCopy.notificationBody(folderName: "Archive", count: 3),
            "3 files in Archive changed or went missing since the last check. Nothing in the folder was changed."
        )
        XCTAssertEqual(VerifyCopy.notificationTitle, "Verify found changes")
    }

    func testHiddenPickerLabelsAreSpokenAndLocalized() throws {
        // The schedule interval and findings filter pickers hide their visible label;
        // VoiceOver still reads these, so they must be non-empty and in the catalog.
        XCTAssertEqual(VerifyCopy.scheduleIntervalLabel, "How often to check")
        XCTAssertEqual(VerifyCopy.filterLabel, "Filter findings")
        for label in [VerifyCopy.scheduleIntervalLabel, VerifyCopy.filterLabel] {
            XCTAssertFalse(label.trimmingCharacters(in: .whitespaces).isEmpty)
            XCTAssertTrue(VerifyCopy.allFixedStrings.contains(label))
        }
    }

    func testMissingCountUsesItsOwnSingularAndPluralKeys() {
        XCTAssertEqual(VerifyCopy.missing(1), "1 file missing")
        XCTAssertEqual(VerifyCopy.missing(4), "4 files missing")
        XCTAssertTrue(VerifyCopy.allFixedStrings.contains("1 file missing"))
        XCTAssertTrue(VerifyCopy.allFixedStrings.contains("%@ files missing"))
        XCTAssertFalse(VerifyCopy.allFixedStrings.contains("%@ missing"))
    }

    func testNoStringSaysSafeRepairFixOrGuardian() throws {
        let banned = try NSRegularExpression(
            pattern: "\\b(safe|safely|healthy|repair|repaired|fix|fixed|guardian|mirror|mirrored)\\b",
            options: [.caseInsensitive]
        )
        let built: [String] = [
            VerifyCopy.unchanged(1), VerifyCopy.changed(2), VerifyCopy.missing(3),
            VerifyCopy.couldNotCheck(4), VerifyCopy.notTracked(5),
            VerifyCopy.receiptMatches(1), VerifyCopy.receiptMatches(2),
            VerifyCopy.receiptMismatches(1), VerifyCopy.receiptMismatches(2),
            VerifyCopy.trackingConfirmMessage(count: 1), VerifyCopy.trackingConfirmMessage(count: 2),
            VerifyCopy.markExpectedConfirmMessage(count: 2),
            VerifyCopy.trackedLine(count: 2, date: "Dec 2, 2026"),
            VerifyCopy.lastChecked("Dec 2, 2026"), VerifyCopy.nextCheck("Dec 9, 2026"),
            VerifyCopy.notificationTitle, VerifyCopy.notificationBody(folderName: "Archive", count: 2),
            VerifyCopy.dateText(nil),
        ]
        let everything = VerifyCopy.allFixedStrings + built
        XCTAssertFalse(everything.isEmpty)
        for string in everything {
            let range = NSRange(string.startIndex..., in: string)
            XCTAssertNil(banned.firstMatch(in: string, range: range), "Banned word in \"\(string)\"")
            // No catalog key may be only punctuation.
            XCTAssertTrue(
                string.contains(where: { $0.isLetter || $0.isNumber }),
                "\"\(string)\" has no letters or digits"
            )
        }

        // "Restore" appears once: in the advice that points the user to their own backup.
        let restoring = VerifyCopy.allFixedStrings.filter { $0.localizedCaseInsensitiveContains("restore") }
        XCTAssertEqual(restoring, [VerifyCopy.advice])
        XCTAssertEqual(
            VerifyCopy.advice,
            "Restore changed or missing files from your backup. Chronoframe doesn't change or replace files in this folder."
        )
    }

    func testTrackingNoteSaysItProvesNothingAboutEarlierDamage() {
        XCTAssertEqual(
            VerifyCopy.trackingNote,
            "This records today's state of each photo and video. It can't tell whether a file was already damaged before today."
        )
        XCTAssertTrue(VerifyCopy.trackingNote.contains("can't tell whether a file was already damaged before today"))
        XCTAssertEqual(
            VerifyCopy.notTrackedBody,
            "To notice changes later, Chronoframe first records what every photo and video looks like today."
        )
    }

    // C-08 A: Verify hashes photos and videos only, and the words say so.

    func testScopeWordingNamesPhotosAndVideos() {
        XCTAssertEqual(
            VerifyCopy.notTrackedBody,
            "To notice changes later, Chronoframe first records what every photo and video looks like today."
        )
        XCTAssertEqual(
            VerifyCopy.trackingNote,
            "This records today's state of each photo and video. It can't tell whether a file was already damaged before today."
        )
        XCTAssertEqual(
            VerifyCopy.trackedTemplate,
            "Tracking %1$@ as of %2$@. The next check compares every tracked photo and video against this record."
        )
        XCTAssertEqual(VerifyCopy.allClear, "Every tracked photo and video matches its record.")
        for sentence in [VerifyCopy.notTrackedBody, VerifyCopy.trackingNote, VerifyCopy.trackedTemplate, VerifyCopy.allClear] {
            XCTAssertTrue(sentence.contains("photo"), "\"\(sentence)\" does not say photo")
            XCTAssertTrue(sentence.contains("video"), "\"\(sentence)\" does not say video")
        }

        XCTAssertEqual(
            VerifyCopy.scopeNote,
            "Verify checks photos and videos. Other files in the folder, including edit sidecars such as .xmp, aren't checked."
        )
        XCTAssertTrue(VerifyCopy.scopeNote.contains(".xmp"))
        XCTAssertTrue(VerifyCopy.allFixedStrings.contains(VerifyCopy.scopeNote))
    }

    func testScopeNoteIsNotInTheNotification() {
        XCTAssertFalse(VerifyCopy.notificationTitle.contains(VerifyCopy.scopeNote))
        for count in [1, 3] {
            let body = VerifyCopy.notificationBody(folderName: "Archive", count: count)
            XCTAssertFalse(body.contains(VerifyCopy.scopeNote))
            XCTAssertFalse(body.contains(".xmp"))
        }
        XCTAssertFalse(VerifyCopy.notificationBodyTemplate.contains(".xmp"))
    }

    func testTrackedTemplateStillFillsBothPlaceholders() {
        let one = VerifyCopy.trackedLine(count: 1, date: "Dec 2, 2026")
        let many = VerifyCopy.trackedLine(count: 12, date: "Dec 3, 2026")
        XCTAssertTrue(one.contains("1 file"))
        XCTAssertTrue(one.contains("Dec 2, 2026"))
        XCTAssertTrue(many.contains("12 files"))
        XCTAssertTrue(many.contains("Dec 3, 2026"))
        for line in [one, many] {
            XCTAssertFalse(line.contains("%"), "Unfilled placeholder in \"\(line)\"")
            XCTAssertTrue(line.hasSuffix("compares every tracked photo and video against this record."))
        }
    }

    func testDatesRenderNeverWhenNil() {
        XCTAssertEqual(VerifyCopy.dateText(nil), "Never")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let text = VerifyCopy.dateText(date)
        XCTAssertNotEqual(text, "Never")
        XCTAssertFalse(text.isEmpty)
    }
}
