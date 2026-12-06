import ChronoframeAppCore
import ChronoframeCore
import Foundation
import XCTest
@testable import ChronoframeApp

@MainActor
final class MediaLookupViewTests: XCTestCase {
    private let finished = Date(timeIntervalSince1970: 1_700_000_000)

    private func hit(
        name: String = "IMG_1234.JPG",
        outcome: RunItemOutcome = .copiedVerified,
        role: RunItemRole = .media,
        destinationRoot: String = "/Volumes/Archive/Library",
        destinationPath: String? = "/Volumes/Archive/Library/2024/IMG_1234.JPG",
        receiptRelativePath: String? = nil,
        sourceKind: RunOutcomeSourceKind = .folder,
        sourcePath: String = "/Users/test/Camera/IMG_1234.JPG"
    ) -> MediaLookupHit {
        MediaLookupHit(
            destinationRoot: destinationRoot,
            runID: UUID(),
            sourcePath: sourcePath,
            sourceName: name,
            role: role,
            ownerSourcePath: nil,
            identityRawValue: "hash",
            outcome: outcome,
            destinationPath: destinationPath,
            runFinishedAt: finished,
            receiptRelativePath: receiptRelativePath,
            sourceKind: sourceKind,
            photosAssetIdentifier: nil
        )
    }

    private func dateText() -> String {
        finished.formatted(date: .abbreviated, time: .shortened)
    }

    func testTruncatedNoteNamesTheLimit() {
        XCTAssertEqual(
            MediaLookupView.truncatedNote(limit: 500),
            "Showing the first \(500.formatted()) results. Type more of the name to narrow the list."
        )
        XCTAssertEqual(
            MediaLookupView.truncatedNote(limit: 1_200),
            "Showing the first \(1_200.formatted()) results. Type more of the name to narrow the list."
        )
        XCTAssertTrue(AccessibilityIdentifiers.all.contains("history.find.truncated"))
    }

    func testWhereLineShowsDestinationOrNoCopy() {
        XCTAssertEqual(
            MediaLookupView.whereLine(for: hit()),
            "/Volumes/Archive/Library/2024/IMG_1234.JPG"
        )
        XCTAssertEqual(
            MediaLookupView.whereLine(for: hit(outcome: .failed, destinationPath: nil)),
            "No copy was made"
        )
        XCTAssertEqual(
            MediaLookupView.whereLine(for: hit(outcome: .failed, destinationPath: "")),
            "No copy was made"
        )
    }

    func testCopyLineNamesTheCopyDateByOutcome() {
        XCTAssertEqual(MediaLookupView.copyLine(for: hit(outcome: .copiedVerified)), "Copied on \(dateText())")
        XCTAssertEqual(MediaLookupView.copyLine(for: hit(outcome: .alreadyPresent)), "Already in your library on \(dateText())")
        XCTAssertEqual(MediaLookupView.copyLine(for: hit(outcome: .skipped)), "Already in your library on \(dateText())")
        XCTAssertEqual(
            MediaLookupView.copyLine(for: hit(outcome: .failed, destinationPath: nil)),
            "\(RunOutcomeCopy.outcomeTitle(.failed)) · \(dateText())"
        )
        XCTAssertEqual(
            MediaLookupView.copyLine(for: hit(outcome: .unresolved)),
            "\(RunOutcomeCopy.outcomeTitle(.unresolved)) · \(dateText())"
        )
    }

    func testRevealOnlyWhenPresent() {
        XCTAssertTrue(MediaLookupView.canReveal(.present))
        XCTAssertFalse(MediaLookupView.canReveal(.missing))
        XCTAssertFalse(MediaLookupView.canReveal(.unavailable))
        XCTAssertFalse(MediaLookupView.canReveal(.notApplicable))
        XCTAssertFalse(MediaLookupView.canReveal(nil), "A presence that has not been checked yet is not .present")
    }

    // AGENTS-INVARIANT: 30
    func testUnavailableIsNeverShownAsMissing() {
        let unavailable = MediaLookupView.presenceBadgeTitle(for: .unavailable)
        XCTAssertEqual(unavailable, "Unavailable")
        XCTAssertNotEqual(unavailable, RunOutcomeCopy.presenceTitle(.missing))
        XCTAssertEqual(
            MediaLookupView.presenceHelp(for: .unavailable),
            "Chronoframe can't reach this folder or drive right now."
        )
        XCTAssertNil(MediaLookupView.presenceHelp(for: .missing))
        XCTAssertFalse(MediaLookupView.canReveal(.unavailable))

        // A hit whose presence has not been evaluated shows no badge at all,
        // never a guess of "Missing".
        XCTAssertNil(MediaLookupView.presenceBadgeTitle(for: nil))
        // Nothing was copied, so there is no copy to be present or missing.
        XCTAssertNil(MediaLookupView.presenceBadgeTitle(for: .notApplicable))
        XCTAssertEqual(MediaLookupView.presenceBadgeTitle(for: .missing), "Missing")
        XCTAssertEqual(MediaLookupView.presenceBadgeTitle(for: .present), "Present")
    }

    func testPhotosHitSaysFromApplePhotos() {
        XCTAssertEqual(
            MediaLookupView.sourceLine(for: hit(sourceKind: .applePhotos, sourcePath: "/tmp/staging/IMG_1234.JPG")),
            "From Apple Photos"
        )
        XCTAssertEqual(
            MediaLookupView.sourceLine(for: hit(sourceKind: .folder)),
            "/Users/test/Camera"
        )
    }

    func testEmptyAndNoMatchCopy() {
        let idle = MediaLookupView.placeholder(queryName: "  ", lastSearchedName: nil, hasHits: false, isSearching: false, statusMessage: nil)
        XCTAssertEqual(idle?.message, "Type an original file name to see where Chronoframe put it.")

        let none = MediaLookupView.placeholder(queryName: "IMG_9", lastSearchedName: "IMG_9", hasHits: false, isSearching: false, statusMessage: nil)
        XCTAssertEqual(
            none?.message,
            "No file with that name is in Chronoframe's records. Chronoframe knows only the files from copies it made."
        )

        let status = MediaLookupView.placeholder(
            queryName: "IMG_9", lastSearchedName: nil, hasHits: false, isSearching: false,
            statusMessage: "Chronoframe couldn't open its file-name index. Your library and receipts are not affected."
        )
        XCTAssertEqual(
            status?.message,
            "Chronoframe couldn't open its file-name index. Your library and receipts are not affected."
        )

        // While a search is running, or when there are hits, no placeholder.
        XCTAssertNil(MediaLookupView.placeholder(queryName: "IMG_9", lastSearchedName: "IMG_9", hasHits: false, isSearching: true, statusMessage: nil))
        XCTAssertNil(MediaLookupView.placeholder(queryName: "IMG_9", lastSearchedName: "IMG_9", hasHits: true, isSearching: false, statusMessage: nil))
    }

    func testNoMatchIsShownOnlyAfterASearchForTheCurrentNameCompleted() {
        func message(queryName: String, lastSearchedName: String?, isSearching: Bool = false) -> String? {
            MediaLookupView.placeholder(
                queryName: queryName, lastSearchedName: lastSearchedName,
                hasHits: false, isSearching: isSearching, statusMessage: nil
            )?.message
        }
        let noMatch = "No file with that name is in Chronoframe's records. Chronoframe knows only the files from copies it made."

        // Just typed: the debounced search has not started, nothing has completed.
        XCTAssertNil(message(queryName: "IMG_9", lastSearchedName: nil))
        // Searching.
        XCTAssertNil(message(queryName: "IMG_9", lastSearchedName: "IMG_9", isSearching: true))
        XCTAssertNil(message(queryName: "IMG_9", lastSearchedName: nil, isSearching: true))
        // Completed with zero hits for the same name (surrounding spaces do not matter).
        XCTAssertEqual(message(queryName: "IMG_9", lastSearchedName: "IMG_9"), noMatch)
        XCTAssertEqual(message(queryName: " IMG_9 ", lastSearchedName: "IMG_9"), noMatch)
        // Completed for an older name: the pending name has not been searched.
        XCTAssertNil(message(queryName: "IMG_91", lastSearchedName: "IMG_9"))
    }

    func testSearchingProgressHasAnAccessibilityLabel() {
        XCTAssertEqual(MediaLookupView.searchingLabel, "Searching")
    }

    func testOpenReceiptOnlyForAMatchingReceiptInTheSameDestination() {
        let relative = ".organize_logs/audit_receipt_20240101_120000_X.json"
        let receipt = RunHistoryEntry(
            kind: .auditReceipt, title: "Receipt",
            path: "/Volumes/Archive/Library/\(relative)", relativePath: relative, createdAt: finished
        )
        let summary = RunHistoryEntry(
            kind: .runOutcome, title: "Copy Summary",
            path: "/Volumes/Archive/Library/.organize_logs/run_outcome_X.json",
            relativePath: ".organize_logs/run_outcome_X.json", createdAt: finished
        )
        let linked = hit(receiptRelativePath: relative)

        XCTAssertEqual(
            MediaLookupView.receiptEntry(for: linked, in: [summary, receipt], historyDestinationRoot: "/Volumes/Archive/Library"),
            receipt
        )
        // A trailing slash on History's root is the same folder.
        XCTAssertEqual(
            MediaLookupView.receiptEntry(for: linked, in: [receipt], historyDestinationRoot: "/Volumes/Archive/Library/"),
            receipt
        )
        // No receipt link on the hit.
        XCTAssertNil(MediaLookupView.receiptEntry(for: hit(), in: [receipt], historyDestinationRoot: "/Volumes/Archive/Library"))
        // The receipt is not in the current History list.
        XCTAssertNil(MediaLookupView.receiptEntry(for: linked, in: [summary], historyDestinationRoot: "/Volumes/Archive/Library"))
        // History shows a different destination.
        XCTAssertNil(MediaLookupView.receiptEntry(for: linked, in: [receipt], historyDestinationRoot: "/Volumes/Other"))
    }

    func testOtherDestinationShowsItsFolderName() {
        XCTAssertNil(MediaLookupView.otherDestinationName(for: hit(), historyDestinationRoot: "/Volumes/Archive/Library"))
        XCTAssertNil(MediaLookupView.otherDestinationName(for: hit(), historyDestinationRoot: "/Volumes/Archive/Library/"))
        XCTAssertEqual(
            MediaLookupView.otherDestinationName(for: hit(), historyDestinationRoot: "/Volumes/Elsewhere"),
            "Library"
        )
    }

    func testSidecarsAndEditedVersionsGetARoleLabel() {
        XCTAssertNil(MediaLookupView.roleLabel(for: hit(role: .media)))
        XCTAssertEqual(MediaLookupView.roleLabel(for: hit(role: .companion)), RunOutcomeCopy.roleLabel(.companion))
        XCTAssertEqual(MediaLookupView.roleLabel(for: hit(role: .editedVersion)), RunOutcomeCopy.roleLabel(.editedVersion))
    }
}
