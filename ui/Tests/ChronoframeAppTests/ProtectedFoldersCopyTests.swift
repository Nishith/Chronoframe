#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import XCTest
@testable import ChronoframeApp

/// The words of the Protected Folders card and its blocked-commit line (C-09). Each refusal says
/// what to do next in plain language; each blocked line says that nothing was changed.
@MainActor
final class ProtectedFoldersCopyTests: XCTestCase {
    func testKeptNoteUsesCompleteSingularAndPluralPhrases() {
        XCTAssertEqual(PluralPhrases.protectedFilesKept(1), "1 file was kept because of your protected folders.")
        XCTAssertEqual(PluralPhrases.protectedFilesKept(2), "2 files were kept because of your protected folders.")
        XCTAssertEqual(PluralPhrases.protectedFilesKept(0), "0 files were kept because of your protected folders.")

        XCTAssertNil(ProtectedFoldersCopy.keptNote(count: 0), "Nothing is shown when no file was kept for this reason")
        XCTAssertEqual(ProtectedFoldersCopy.keptNote(count: 1), "1 file was kept because of your protected folders.")
        XCTAssertEqual(ProtectedFoldersCopy.keptNote(count: 5), "5 files were kept because of your protected folders.")
    }

    func testEveryRefusalHasPlainCopy() {
        let expected: [(DeduplicateFolderRulesError, String)] = [
            (.outsideRoot, "Choose a folder inside the one you're cleaning up."),
            (.isTheRoot, "That's the folder you're cleaning up. Choose a folder inside it."),
            (.alreadyProtected, "That folder is already protected."),
            (.isALink, "That's a link, not a folder. Choose the folder itself."),
            (.notAFolder, "That isn't a folder."),
        ]
        for (error, text) in expected {
            XCTAssertEqual(ProtectedFoldersCopy.refusal(for: error), text)
            for forbidden in ["error", "POSIX", "errno", "DeduplicateFolderRules", "nil"] {
                XCTAssertFalse(
                    ProtectedFoldersCopy.refusal(for: error).contains(forbidden),
                    "\(text) must not show technical wording (\(forbidden))"
                )
            }
        }
    }

    func testMissingAndUnavailableCopyDifferAndSayNothingWasChanged() {
        XCTAssertEqual(
            ProtectedFoldersCopy.statusLine(for: .protectedFolderMissing(relativePath: "Albums")),
            "Can't find this folder"
        )
        XCTAssertEqual(
            ProtectedFoldersCopy.statusLine(for: .protectedFolderUnavailable(relativePath: "Albums")),
            "Can't check this folder"
        )
        XCTAssertNil(ProtectedFoldersCopy.statusLine(for: .unreadable), "An unreadable list has no rows to annotate")

        let folderLine = ProtectedFoldersCopy.blockNote(for: [
            .protectedFolderMissing(relativePath: "Albums"),
            .protectedFolderUnavailable(relativePath: "Trips"),
        ])
        let unreadableLine = ProtectedFoldersCopy.blockNote(for: [.unreadable])

        // The review shows no folder rows, so the line names the folders itself.
        XCTAssertEqual(
            folderLine,
            "Removal is paused until these protected folders are back or removed: Albums, Trips. Nothing was changed."
        )
        XCTAssertEqual(
            ProtectedFoldersCopy.blockNote(for: [.protectedFolderMissing(relativePath: "Albums/Best Of")]),
            "Removal is paused until “Albums/Best Of” is back or removed from your protected folders. Nothing was changed."
        )
        XCTAssertEqual(
            unreadableLine,
            "We couldn't read your list of protected folders, so nothing will be moved to the Trash. Nothing was changed."
        )
        XCTAssertNotEqual(folderLine, unreadableLine)

        let unreachableLine = ProtectedFoldersCopy.blockNote(for: [.rootUnreachable])
        XCTAssertEqual(
            unreachableLine,
            "We can't reach this folder to check its protected folders, so nothing will be moved to the Trash. Nothing was changed."
        )
        XCTAssertEqual(
            ProtectedFoldersCopy.rootUnreachable,
            "We can't reach this folder to check its protected folders. Plug in its drive or choose the folder again."
        )
        XCTAssertNotEqual(unreachableLine, unreadableLine)
        XCTAssertNil(ProtectedFoldersCopy.statusLine(for: .rootUnreachable), "An unreachable folder has no rows to annotate")
        XCTAssertFalse(unreachableLine.contains("Start a New List"))
        XCTAssertTrue(folderLine.hasSuffix("Nothing was changed."))
        XCTAssertTrue(unreadableLine.hasSuffix("Nothing was changed."))
        // An unreadable list wins when both kinds of problem are present: it is the one that
        // has no rows for the person to fix.
        XCTAssertEqual(
            ProtectedFoldersCopy.blockNote(for: [.protectedFolderMissing(relativePath: "Albums"), .unreadable]),
            unreadableLine
        )
        XCTAssertEqual(
            ProtectedFoldersCopy.blockNote(for: [.protectedFolderMissing(relativePath: "Albums"), .rootUnreachable]),
            unreachableLine
        )
    }

    func testCardCopyMatchesTheContractTable() {
        XCTAssertEqual(ProtectedFoldersCopy.title, "Protected Folders")
        XCTAssertEqual(ProtectedFoldersCopy.subtitle, "Nothing in these folders is moved to the Trash.")
        XCTAssertEqual(ProtectedFoldersCopy.addFolder, "Add Folder…")
        XCTAssertEqual(ProtectedFoldersCopy.remove, "Remove")
        XCTAssertEqual(ProtectedFoldersCopy.startNewList, "Start a New List")
        XCTAssertEqual(ProtectedFoldersCopy.startNewListTitle, "Start a new list of protected folders?")
        XCTAssertEqual(ProtectedFoldersCopy.startNewListMessage, "Folders on the old list stop being protected.")
        XCTAssertEqual(
            ProtectedFoldersCopy.saveFailed,
            "We couldn't save your list of protected folders. Nothing was changed."
        )
    }

    func testNoStringSaysSafeToDeleteOrPromisesMoreThanTheTrash() {
        let strings = ProtectedFoldersCopy.allStrings
        XCTAssertGreaterThan(strings.count, 15, "The scan must cover the whole copy table")
        for string in strings {
            let lowered = string.lowercased()
            for phrase in ["safe to delete", "permanent", "guarantee", "forever", "everywhere", "never lose", "any app"] {
                XCTAssertFalse(lowered.contains(phrase), "\"\(string)\" must not say \"\(phrase)\"")
            }
        }
        XCTAssertTrue(
            strings.contains("Nothing in these folders is moved to the Trash."),
            "The promise is about the Trash, in Deduplicate, and nothing wider"
        )
    }
}
