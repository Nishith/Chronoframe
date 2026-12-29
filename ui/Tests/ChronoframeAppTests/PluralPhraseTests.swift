import XCTest
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
@testable import ChronoframeAppCore
@testable import ChronoframeApp

/// A count of 1 chooses a complete singular phrase ("1 frame", "Show this file")
/// and German agrees in case and number. Zero stays plural.
@MainActor
final class PluralPhraseTests: XCTestCase {
    private let enUS = Locale(identifier: "en_US")
    private let utc = TimeZone(identifier: "UTC")!

    // MARK: Noun phrases

    func testNounPhrases() {
        XCTAssertEqual(PluralPhrases.files(1), "1 file")
        XCTAssertEqual(PluralPhrases.files(0), "0 files")
        XCTAssertEqual(PluralPhrases.folders(1), "1 folder")
        XCTAssertEqual(PluralPhrases.folders(2), "2 folders")
        XCTAssertEqual(PluralPhrases.frames(1), "1 frame")
        XCTAssertEqual(PluralPhrases.frames(0), "0 frames")
        XCTAssertEqual(PluralPhrases.copies(1), "1 copy")
        XCTAssertEqual(PluralPhrases.copies(3), "3 copies")
        XCTAssertEqual(PluralPhrases.months(1), "1 month")
        XCTAssertEqual(PluralPhrases.months(12), "12 months")
        XCTAssertEqual(PluralPhrases.days(1), "1 day")
        XCTAssertEqual(PluralPhrases.days(29), "29 days")
        XCTAssertEqual(PluralPhrases.years(1), "1 year")
        XCTAssertEqual(PluralPhrases.years(2), "2 years")
        XCTAssertEqual(PluralPhrases.workers(1), "1 worker")
        XCTAssertEqual(PluralPhrases.workers(8), "8 workers")
    }

    func testHistorySummaryJoinsTwoIndependentPhrases() {
        XCTAssertEqual(PluralPhrases.historySummary(reports: 1, folders: 1), "1 report or log · 1 reusable folder.")
        XCTAssertEqual(PluralPhrases.historySummary(reports: 1, folders: 4), "1 report or log · 4 reusable folders.")
        XCTAssertEqual(PluralPhrases.historySummary(reports: 3, folders: 0), "3 reports and logs · 0 reusable folders.")
    }

    // MARK: Timelines

    func testArchiveOverviewLabel() {
        XCTAssertEqual(
            PluralPhrases.archiveOverview(frames: 1, copies: 1),
            "Archive overview: 1 frame archived across 1 copy."
        )
        XCTAssertEqual(
            PluralPhrases.archiveOverview(frames: 12, copies: 3),
            "Archive overview: 12 frames archived across 3 copies."
        )
    }

    func testTimelineAccessibilityValues() {
        XCTAssertEqual(
            PluralPhrases.timelineSelectedValue(month: "Apr 2021", countPhrase: PluralPhrases.copies(1), monthCount: 1),
            "Selected month: Apr 2021, 1 copy. Timeline contains 1 month."
        )
        XCTAssertEqual(
            PluralPhrases.timelineSelectedValue(month: "2021-04", countPhrase: TimelinePlurals.plannedFiles(40), monthCount: 3),
            "Selected month: 2021-04, 40 planned files. Timeline contains 3 months."
        )
        XCTAssertEqual(
            PluralPhrases.timelineUnselectedValue(countPhrase: PluralPhrases.copies(1), monthCount: 1),
            "Timeline containing 1 copy across 1 month. Unselected."
        )
        XCTAssertEqual(
            PluralPhrases.timelineUnselectedValue(countPhrase: TimelinePlurals.plannedFiles(0), monthCount: 2),
            "Timeline containing 0 planned files across 2 months. Unselected."
        )
    }

    // MARK: Contact sheet, dedupe, triage

    func testContactSheetLabel() {
        XCTAssertEqual(PluralPhrases.contactSheetShowing(1), "Contact sheet showing 1 preview frame from the source.")
        XCTAssertEqual(PluralPhrases.contactSheetShowing(0), "Contact sheet showing 0 preview frames from the source.")
        XCTAssertEqual(PluralPhrases.contactSheetShowing(9), "Contact sheet showing 9 preview frames from the source.")
    }

    func testTrustProofGroupSentences() {
        XCTAssertEqual(PluralPhrases.groupsWillBeProcessed(1), "1 group will be processed.")
        XCTAssertEqual(PluralPhrases.groupsWillBeProcessed(0), "0 groups will be processed.")
        XCTAssertEqual(PluralPhrases.unreviewedGroupsUntouched(1), "1 unreviewed group remains completely untouched.")
        XCTAssertEqual(PluralPhrases.unreviewedGroupsUntouched(5), "5 unreviewed groups remain completely untouched.")
        XCTAssertEqual(PluralPhrases.groupsReviewedLabel(1), "1 group reviewed.")
        XCTAssertEqual(PluralPhrases.groupsReviewedLabel(2), "2 groups reviewed.")
        XCTAssertEqual(PluralPhrases.groupsUntouchedLabel(1), "1 group untouched.")
        XCTAssertEqual(PluralPhrases.groupsUntouchedLabel(0), "0 groups untouched.")
    }

    func testTriageProgressFollowsTheTotal() {
        XCTAssertEqual(PluralPhrases.triageProgress(current: 1, total: 1), "1 of 1 group reviewed")
        XCTAssertEqual(PluralPhrases.triageProgress(current: 1, total: 6), "1 of 6 groups reviewed")
        XCTAssertEqual(PluralPhrases.triageProgress(current: 0, total: 0), "0 of 0 groups reviewed")
    }

    // MARK: Unlock sheet

    func testFreeTestBatchFileButtons() {
        XCTAssertEqual(PluralPhrases.showTheseFiles(1), "Show this file")
        XCTAssertEqual(PluralPhrases.showTheseFiles(25), "Show these 25 files")
        XCTAssertEqual(PluralPhrases.copyTheseFiles(1), "Copy This File")
        XCTAssertEqual(PluralPhrases.copyTheseFiles(25), "Copy These 25 Files")
    }

    // MARK: NAS

    func testNASSummaryAndProgressLines() {
        XCTAssertEqual(PluralPhrases.foldersChecked(1), "1 folder checked")
        XCTAssertEqual(PluralPhrases.foldersChecked(0), "0 folders checked")
        XCTAssertEqual(PluralPhrases.photosAndVideos(count: 1, size: "4 MB"), "1 photo or video, 4 MB")
        XCTAssertEqual(PluralPhrases.photosAndVideos(count: 2, size: "4 MB"), "2 photos and videos, 4 MB")
        XCTAssertEqual(PluralPhrases.groupsOfIdenticalFiles(1), "1 group of identical files")
        XCTAssertEqual(PluralPhrases.groupsOfIdenticalFiles(3), "3 groups of identical files")
        XCTAssertEqual(PluralPhrases.scanProgress(folders: 1, files: 1), "1 folder, 1 file")
        XCTAssertEqual(PluralPhrases.scanProgress(folders: 3, files: 1), "3 folders, 1 file")
        XCTAssertEqual(PluralPhrases.scanProgress(folders: 1, files: 0), "1 folder, 0 files")
    }

    func testOrganizeIntentResultMessage() {
        XCTAssertEqual(OrganizeFolderIntent.finishedMessage(copiedCount: 1), "Successfully organized folder. Transferred 1 file.")
        XCTAssertEqual(OrganizeFolderIntent.finishedMessage(copiedCount: 0), "Successfully organized folder. Transferred 0 files.")
        XCTAssertEqual(OrganizeFolderIntent.finishedMessage(copiedCount: 12), "Successfully organized folder. Transferred 12 files.")
    }

    // MARK: Review and Photos

    func testNeedsAttentionMessage() {
        XCTAssertEqual(PluralPhrases.itemsNeedAttention(1), "1 item needs attention. Originals stay untouched.")
        XCTAssertEqual(PluralPhrases.itemsNeedAttention(4), "4 items need attention. Originals stay untouched.")
    }

    // MARK: Camera clock (BCL)

    func testCameraClockSummaryPhrases() {
        XCTAssertEqual(PluralPhrases.batchClockSelected(1), "1 selected")
        XCTAssertEqual(PluralPhrases.batchClockSelected(0), "0 selected")
        XCTAssertEqual(PluralPhrases.batchClockPartners(1), "1 more because it belongs with them")
        XCTAssertEqual(PluralPhrases.batchClockPartners(3), "3 more because they belong with them")
        XCTAssertEqual(PluralPhrases.batchClockChanging(1), "1 will change date")
        XCTAssertEqual(PluralPhrases.batchClockChanging(14), "14 will change date")
        XCTAssertEqual(PluralPhrases.batchClockMoving(1), "1 will move to another folder")
        XCTAssertEqual(PluralPhrases.batchClockMoving(5), "5 will move to another folder")
    }

    func testCameraClockActionPhrases() {
        XCTAssertEqual(PluralPhrases.batchClockApply(1), "Apply to 1 Item")
        XCTAssertEqual(PluralPhrases.batchClockApply(0), "Apply to 0 Items")
        XCTAssertEqual(PluralPhrases.batchClockApply(12), "Apply to 12 Items")
        XCTAssertEqual(
            PluralPhrases.batchClockApplied(1),
            "Camera clock corrected for 1 item. Rebuild the preview before copying."
        )
        XCTAssertEqual(
            PluralPhrases.batchClockApplied(8),
            "Camera clock corrected for 8 items. Rebuild the preview before copying."
        )
        XCTAssertEqual(PluralPhrases.batchClockUndone(1), "Undid the clock correction for 1 item.")
        XCTAssertEqual(PluralPhrases.batchClockUndone(9), "Undid the clock correction for 9 items.")
        XCTAssertEqual(
            PluralPhrases.batchClockKept(1),
            "1 was changed after the batch and was left as it is."
        )
        XCTAssertEqual(
            PluralPhrases.batchClockKept(2),
            "2 were changed after the batch and were left as they are."
        )
    }

    private func resumable(ready: Int, total: Int, at date: Date) -> PhotosResumableImport {
        let checkpoint = PhotosImportCheckpoint(
            importID: UUID(),
            createdAt: date,
            destinationPath: "/tmp/dest",
            destinationBookmarkKeys: [],
            plan: PhotosExportPlan(entries: [])
        )
        return PhotosResumableImport(
            stagingDirectoryURL: URL(fileURLWithPath: "/tmp/staging", isDirectory: true),
            checkpoint: checkpoint,
            readyCount: ready,
            totalCount: total,
            interruptedAt: date,
            destinationMatches: true
        )
    }

    func testPhotosResumeBodyFollowsTheTotal() {
        let date = Date(timeIntervalSince1970: 1_794_393_000)
        var style = Date.FormatStyle().month().day().hour().minute().locale(enUS)
        style.timeZone = utc
        let formatted = date.formatted(style)
        XCTAssertEqual(
            PhotosPreparationText.resumeBody(resumable(ready: 1, total: 1, at: date), locale: enUS, timeZone: utc),
            "1 of 1 item from Photos was prepared on \(formatted) and is ready to import. Your Photos library was not changed."
        )
        XCTAssertEqual(
            PhotosPreparationText.resumeBody(resumable(ready: 1, total: 2, at: date), locale: enUS, timeZone: utc),
            "1 of 2 items from Photos were prepared on \(formatted) and are ready to import. Your Photos library was not changed."
        )
    }

    func testPhotosSupersedeMessageIsSingularForOne() {
        XCTAssertEqual(
            PhotosPreparationText.supersedeMessage(readyCount: 1, locale: enUS),
            "Starting a new import discards the prepared item from the interrupted one. Your Photos library is not affected either way."
        )
        XCTAssertEqual(
            PhotosPreparationText.supersedeMessage(readyCount: 0, locale: enUS),
            "Starting a new import discards the 0 prepared items from the interrupted one. Your Photos library is not affected either way."
        )
    }

    // MARK: German agreement

    func testGermanSingularPhrasesAgreeInCaseAndNumber() throws {
        let de = try germanAppBundle()
        XCTAssertEqual(PluralPhrases.frames(1, bundle: de), "1 Aufnahme")
        XCTAssertEqual(PluralPhrases.frames(5, bundle: de), "5 Aufnahmen")
        // History counts copy operations, not copied files.
        XCTAssertEqual(PluralPhrases.copies(1, bundle: de), "1 Kopiervorgang")
        XCTAssertEqual(PluralPhrases.copies(2, bundle: de), "2 Kopiervorgänge")
        // The words under "Since …" and on a folder's card.
        XCTAssertEqual(AppLocalization.string("copy", bundle: de), "Kopiervorgang")
        XCTAssertEqual(AppLocalization.string("copies", bundle: de), "Kopiervorgänge")
        XCTAssertEqual(PluralPhrases.months(1, bundle: de), "1 Monat")
        XCTAssertEqual(PluralPhrases.months(2, bundle: de), "2 Monate")
        XCTAssertEqual(PluralPhrases.days(1, bundle: de), "1 Tag")
        XCTAssertEqual(PluralPhrases.days(2, bundle: de), "2 Tage")
        XCTAssertEqual(PluralPhrases.years(1, bundle: de), "1 Jahr")
        XCTAssertEqual(PluralPhrases.years(2, bundle: de), "2 Jahre")
        XCTAssertEqual(PluralPhrases.workers(1, bundle: de), "1 Arbeits-Thread")
        XCTAssertEqual(PluralPhrases.workers(4, bundle: de), "4 Arbeits-Threads")
        XCTAssertEqual(
            PluralPhrases.historySummary(reports: 1, folders: 1, bundle: de),
            "1 Bericht oder Protokoll · 1 wiederverwendbarer Ordner."
        )
        XCTAssertEqual(
            PluralPhrases.historySummary(reports: 3, folders: 2, bundle: de),
            "3 Berichte und Protokolle · 2 wiederverwendbare Ordner."
        )
        XCTAssertEqual(
            PluralPhrases.archiveOverview(frames: 1, copies: 1, bundle: de),
            "Archivübersicht: 1 Aufnahme archiviert, 1 Kopiervorgang."
        )
        XCTAssertEqual(
            PluralPhrases.archiveOverview(frames: 5, copies: 3, bundle: de),
            "Archivübersicht: 5 Aufnahmen archiviert, 3 Kopiervorgänge."
        )
        XCTAssertEqual(
            PluralPhrases.timelineSelectedValue(month: "Apr 2021", countPhrase: PluralPhrases.copies(1, bundle: de), monthCount: 1, bundle: de),
            "Ausgewählter Monat: Apr 2021, 1 Kopiervorgang. Die Zeitleiste umfasst 1 Monat."
        )
        XCTAssertEqual(
            PluralPhrases.timelineUnselectedValue(countPhrase: PluralPhrases.copies(2, bundle: de), monthCount: 3, bundle: de),
            "Zeitleiste: 2 Kopiervorgänge in 3 Monaten. Keine Auswahl."
        )
        XCTAssertEqual(
            PluralPhrases.contactSheetShowing(1, bundle: de),
            "Kontaktbogen mit 1 Vorschaubild aus der Quelle."
        )
        XCTAssertEqual(PluralPhrases.groupsWillBeProcessed(1, bundle: de), "1 Gruppe wird bearbeitet.")
        XCTAssertEqual(PluralPhrases.groupsWillBeProcessed(3, bundle: de), "3 Gruppen werden bearbeitet.")
        XCTAssertEqual(
            PluralPhrases.unreviewedGroupsUntouched(1, bundle: de),
            "1 ungeprüfte Gruppe bleibt vollständig unangetastet."
        )
        XCTAssertEqual(
            PluralPhrases.unreviewedGroupsUntouched(3, bundle: de),
            "3 ungeprüfte Gruppen bleiben vollständig unangetastet."
        )
        XCTAssertEqual(PluralPhrases.groupsReviewedLabel(1, bundle: de), "1 Gruppe geprüft.")
        XCTAssertEqual(PluralPhrases.groupsUntouchedLabel(1, bundle: de), "1 Gruppe unangetastet.")
        XCTAssertEqual(PluralPhrases.triageProgress(current: 1, total: 1, bundle: de), "1 von 1 Gruppe geprüft")
        XCTAssertEqual(PluralPhrases.triageProgress(current: 1, total: 4, bundle: de), "1 von 4 Gruppen geprüft")
        XCTAssertEqual(PluralPhrases.showTheseFiles(1, bundle: de), "Diese Datei anzeigen")
        XCTAssertEqual(PluralPhrases.showTheseFiles(3, bundle: de), "Diese 3 Dateien anzeigen")
        XCTAssertEqual(PluralPhrases.copyTheseFiles(1, bundle: de), "Diese Datei kopieren")
        XCTAssertEqual(PluralPhrases.copyTheseFiles(3, bundle: de), "Diese 3 Dateien kopieren")
        XCTAssertEqual(PluralPhrases.foldersChecked(1, bundle: de), "1 Ordner geprüft")
        XCTAssertEqual(PluralPhrases.photosAndVideos(count: 1, size: "4 MB", bundle: de), "1 Foto oder Video, 4 MB")
        XCTAssertEqual(PluralPhrases.photosAndVideos(count: 2, size: "4 MB", bundle: de), "2 Fotos und Videos, 4 MB")
        XCTAssertEqual(PluralPhrases.groupsOfIdenticalFiles(1, bundle: de), "1 Gruppe identischer Dateien")
        XCTAssertEqual(PluralPhrases.scanProgress(folders: 1, files: 1, bundle: de), "1 Ordner, 1 Datei")
        XCTAssertEqual(PluralPhrases.itemsNeedAttention(1, bundle: de), "1 Element braucht Aufmerksamkeit. Originale bleiben unangetastet.")
        XCTAssertEqual(PluralPhrases.itemsNeedAttention(2, bundle: de), "2 Elemente brauchen Aufmerksamkeit. Originale bleiben unangetastet.")
    }

    func testGermanPhotosPhrases() throws {
        let de = try germanAppBundle()
        let date = Date(timeIntervalSince1970: 1_794_393_000)
        XCTAssertTrue(
            PhotosPreparationText.resumeBody(resumable(ready: 1, total: 1, at: date), locale: enUS, timeZone: utc, bundle: de)
                .hasPrefix("1 von 1 Element aus Fotos wurde am")
        )
        XCTAssertTrue(
            PhotosPreparationText.resumeBody(resumable(ready: 1, total: 3, at: date), locale: enUS, timeZone: utc, bundle: de)
                .hasPrefix("1 von 3 Elementen aus Fotos wurden am")
        )
        XCTAssertEqual(
            PhotosPreparationText.supersedeMessage(readyCount: 1, locale: enUS, bundle: de),
            "Ein neuer Import verwirft das vorbereitete Element des unterbrochenen Imports. Deine Fotos-Mediathek bleibt in beiden Fällen unverändert."
        )
    }

    // MARK: Library shape label

    func testLibraryShapeVerbAgreesWithTheReviewCount() {
        XCTAssertEqual(PluralPhrases.needReview(1), "1 needs review")
        XCTAssertEqual(PluralPhrases.needReview(0), "0 need review")
        XCTAssertEqual(PluralPhrases.needReview(3), "3 need review")
        XCTAssertEqual(
            PluralPhrases.libraryShape(healthy: 4, needReview: 1, critical: 0),
            "Library shape: 4 healthy, 1 needs review, 0 critical"
        )
        XCTAssertEqual(
            PluralPhrases.libraryShape(healthy: 2, needReview: 3, critical: 1),
            "Library shape: 2 healthy, 3 need review, 1 critical"
        )
        XCTAssertEqual(
            PluralPhrases.libraryShape(healthy: 0, needReview: 0, critical: 0),
            "Library shape: 0 healthy, 0 need review, 0 critical"
        )
    }

    func testGermanLibraryShapeLabel() throws {
        let de = try germanAppBundle()
        XCTAssertEqual(
            PluralPhrases.libraryShape(healthy: 4, needReview: 1, critical: 0, bundle: de),
            "Zustand der Mediathek: 4 einwandfrei, 1 zu prüfen, 0 kritisch"
        )
        XCTAssertEqual(
            PluralPhrases.libraryShape(healthy: 2, needReview: 3, critical: 1, bundle: de),
            "Zustand der Mediathek: 2 einwandfrei, 3 zu prüfen, 1 kritisch"
        )
    }
}
