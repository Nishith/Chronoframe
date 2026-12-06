#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

/// C-08: the words the "Every File in This Copy" sheet uses. Pure copy tests;
/// no view is rendered.
@MainActor
final class RunOutcomeCopyTests: XCTestCase {
    func testEveryOutcomeRoleExclusionAndPresenceHasTitle() {
        let expectedOutcomes: [RunItemOutcome: String] = [
            .copiedVerified: "Copied",
            .alreadyPresent: "Already There",
            .skipped: "Already There",
            .unreadable: "Could not read file",
            .failed: "Not copied",
            .waiting: "Waiting for the next copy",
            .companionNotCopied: "Sidecar not copied",
            .unresolved: "Not confirmed",
        ]
        for outcome in RunItemOutcome.allCases {
            XCTAssertEqual(RunOutcomeCopy.outcomeTitle(outcome), expectedOutcomes[outcome], "\(outcome)")
        }

        XCTAssertEqual(RunOutcomeCopy.roleLabel(.companion), "Sidecar")
        XCTAssertEqual(RunOutcomeCopy.roleLabel(.editedVersion), "Edited version")
        XCTAssertNil(RunOutcomeCopy.roleLabel(.media))

        let expectedReasons: [RunExclusionReason: String] = [
            .hidden: "Hidden file",
            .unsupportedType: "Not a photo or video",
            .skipRule: "System file",
            .symlinkOrPackage: "Link or package",
            .cloudDataless: "Not downloaded from iCloud",
            .attributesUnreadable: "Could not read file",
            .outsideRoot: "Outside the chosen folder",
        ]
        for reason in RunExclusionReason.allCases {
            XCTAssertEqual(RunOutcomeCopy.exclusionTitle(reason), expectedReasons[reason], "\(reason)")
        }

        XCTAssertEqual(RunOutcomeCopy.presenceTitle(.present), "Present")
        XCTAssertEqual(RunOutcomeCopy.presenceTitle(.missing), "Missing")
        XCTAssertEqual(RunOutcomeCopy.presenceTitle(.unavailable), "Unavailable")
        XCTAssertEqual(RunOutcomeCopy.presenceTitle(.notApplicable), "—")
    }

    func testNotesUseSingularForOne() {
        XCTAssertEqual(
            RunOutcomeCopy.partialNote,
            "This list covers only the files handled after the copy was continued."
        )
        XCTAssertEqual(
            RunOutcomeCopy.mismatchNote(difference: 1),
            "This list and the summary differ by 1. Open History for the full record."
        )
        XCTAssertEqual(
            RunOutcomeCopy.mismatchNote(difference: 3),
            "This list and the summary differ by 3. Open History for the full record."
        )
        XCTAssertEqual(
            RunOutcomeCopy.unresolvedNote(count: 1),
            "1 could not be confirmed. Preview again to see what is left to copy."
        )
        XCTAssertEqual(
            RunOutcomeCopy.unresolvedNote(count: 4),
            "4 could not be confirmed. Preview again to see what is left to copy."
        )
        XCTAssertEqual(RunOutcomeCopy.moreLeftOut(count: 12), "and 12 more")
    }

    func testNoStringSaysRunRevertOrSafeToDelete() {
        var strings: [String] = []
        strings += RunItemOutcome.allCases.map(RunOutcomeCopy.outcomeTitle)
        strings += [RunItemRole.media, .companion, .editedVersion].compactMap(RunOutcomeCopy.roleLabel)
        strings += RunExclusionReason.allCases.map(RunOutcomeCopy.exclusionTitle)
        strings += [MediaLookupPresence.present, .missing, .unavailable, .notApplicable].map(RunOutcomeCopy.presenceTitle)
        strings += [RunOutcomeCopy.partialNote, RunOutcomeCopy.unassessedFolderTitle]
        for count in [0, 1, 2, 10] {
            strings += [
                RunOutcomeCopy.mismatchNote(difference: count),
                RunOutcomeCopy.unresolvedNote(count: count),
                RunOutcomeCopy.moreLeftOut(count: count),
            ]
        }
        // Strings added outside C-08 (the sheet, the timeline, VoiceOver).
        strings += [
            RunOutcomeDetailSheet.loadFailureMessage,
            AppLocalization.string("Loading the list…"),
            AppLocalization.string("Search file names"),
            AppLocalization.string("Every File in This Copy"),
            AppLocalization.string("Some copies could not be checked, so they were left where they are."),
            AppLocalization.string("Undo not finished. Some copies could not be checked. Nothing there was removed."),
            AppLocalization.string("Undo not finished"),
        ]
        strings += RunOutcomeDetailSheet.Filter.allCases.map(\.title)
        for count in [0, 1, 2] {
            strings.append(PluralPhrases.copiesCouldNotBeChecked(count))
        }
        XCTAssertFalse(strings.isEmpty)

        let banned = try! NSRegularExpression(
            pattern: #"\b(run|runs|revert|reverted|reverting|artifact|artifacts)\b|safe to delete"#,
            options: [.caseInsensitive]
        )
        for string in strings {
            let range = NSRange(string.startIndex..., in: string)
            XCTAssertNil(banned.firstMatch(in: string, range: range), "Banned wording in: \(string)")
        }
    }
}
