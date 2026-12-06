# Verify my archive (B9) — acceptance matrix

Refreshed 2026-12-05. The first table maps each requirement (press scope, `next-half/README.md`) to its tests; the second keeps the per-WP class table of the 2026-12-02 build and adds the refresh rows. "Auto status" means the test passed at the build on d3ad03fe; it is re-proved at WP-00 and G3 on the merged tree.

## Requirements

| ID | Requirement | Automated coverage | Hardware row | Auto status | Hardware status |
|---|---|---|---|---|---|
| A-GVF-01 | Scrub is read-only and nothing in the checked folder is written (INV-23, INV-GVF-A) | SwiftGuardianVerifyEngineTests/testVerifyNeverWritesTheLibrary, testStateDirectoryInsideLibraryIsRefused; ChronoframeCoreGuardianVerifyBaselineTests/testReaderNeverWritesIntoLibrary | H-GVF-1 | pass on d3ad03fe; re-proved at G3 on merged tree (2026-12-06) | todo-hardware |
| A-GVF-02 | "Start tracking this folder as it is today" baselines a whole existing folder through `accept`, only after a complete scan, never re-blessing a changed file | ChronoframeCoreGuardianVerifyBaselineTests/testFreshFolderMakesEveryHashedFileEligible, testTrustedFileIsNeverEligible, testPendingReviewFileIsNeverEligibleEvenWhenBytesMatchAgain, testPartialScanMakesNothingEligible; SwiftGuardianVerifyEngineTests/testStartTrackingSeedsReceiptMatchesThenAcceptsTheRest, testStartTrackingRefusesPartialScan, testStartTrackingNeverReblessesAChangedFile, testStartTrackingRechecksEligibilityAgainstCurrentManifest | H-GVF-1, H-GVF-2 | pass on d3ad03fe; re-proved at G3 on merged tree (2026-12-06) | todo-hardware |
| A-GVF-03 | Copy says tracking records today's state and proves nothing about earlier damage | VerifyCopyTests/testTrackingNoteSaysItProvesNothingAboutEarlierDamage | H-GVF-8 | pass on d3ad03fe; re-proved at G3 on merged tree (2026-12-06) | todo-hardware |
| A-GVF-04 | Copy says what is covered: photos and videos only (approved, C-08 A) | VerifyCopyTests/testScopeWordingNamesPhotosAndVideos, testScopeNoteIsNotInTheNotification, testTrackedTemplateStillFillsBothPlaceholders; VerifyViewTests/testScopeNoteShownBeforeAndAfterTracking | H-GVF-10 | pass (WP-07, 2026-12-06) | todo-hardware |
| A-GVF-05 | Report names each changed or missing file with its path, the date it was last verified and the date the change was found | ChronoframeCoreGuardianVerifyReportTests/testFirstFoundDateIsSetOnFirstDetection, testFirstFoundDateSurvivesLaterChecks, testLastVerifiedComesFromManifestAndFoundFromLog; SwiftGuardianVerifyEngineTests/testFlippedByteIsReportedChangedWithDates, testDeletedFileIsReportedMissingWithDates, testFoundDateStableAcrossTwoChecks | H-GVF-2 | pass on d3ad03fe; re-proved at G3 on merged tree (2026-12-06) | todo-hardware |
| A-GVF-06 | The list exports as CSV, safely, outside the checked folder | ChronoframeCoreGuardianVerifyReportTests/testCSVHeaderAndDates, testCSVQuotesCommasQuotesAndNewlines, testCSVNeutralisesFormulaPrefixes, testCSVEmptyDatesAreEmptyFields; GuardianVerifyStoreTests/testExportRefusesLocationInsideLibrary, testExportRefusesLibraryItselfAndSymlinkIntoLibrary, testExportWritesCSVOutsideLibrary | H-GVF-2, H-GVF-9 | pass on d3ad03fe; re-proved at G3 on merged tree (2026-12-06) | todo-hardware |
| A-GVF-07 | Mirror and restore are unreachable from Verify; copy tells the user to restore from a backup | script/check_verify_never_reaches_mirror_or_restore.sh; VerifyViewTests/testNoMirrorOrRestoreControlExists; VerifyCopyTests/testNoStringSaysSafeRepairFixOrGuardian | H-GVF-8 | pass on d3ad03fe; re-proved at G3 on merged tree (2026-12-06) | todo-hardware |
| A-GVF-08 | Scheduled check is in-app, off by default, one catch-up, notifies only on findings, never tracks or marks | GuardianVerifyStoreTests/testDueCheckRunsOnceAndAdvancesSchedule, testDueCheckSkipsWhenDisabledOrNoBaseline, testDueCheckNotifiesOnlyWhenChangedOrMissing, testDueCheckNeverTracksOrMarks; PreferencesStoreTests/testVerifyAutoCheckDefaultsOff | H-GVF-5 | pass on d3ad03fe; re-proved at G3 on merged tree (2026-12-06) | todo-hardware |
| A-GVF-09 | Works alongside find-and-account: its Copy Summaries are not read as receipts and sidecar receipt entries are not counted as matches (C-12) | ChronoframeCoreGuardianVerifyBaselineTests/testReaderIgnoresRunOutcomeRecordsAndSpoolFiles; SwiftGuardianVerifyEngineTests/testCompanionReceiptEntriesAreNeverCountedAsReceiptMatches | H-GVF-11 | pass (WP-08, 2026-12-06) | todo-hardware |
| A-GVF-10 | Merged tree is green: build, suite, guards, German check, coverage | WP-00 step 7 and G3 commands | n/a | pass (WP-00 and G3, 2026-12-06) | n/a |

## Work packages

One row per acceptance class. "Compiled" = `cf_swift.sh build` exit 0; "tested" = the class passes and its new tests were seen failing first; "verified" = observed in the running app with a screenshot path (G2 only).

| WP | Test class | Contract | Invariant tags | Compiled | Tested | Verified | Evidence |
|---|---|---|---|---|---|---|---|
| WP-01 | `ChronoframeCoreGuardianVerifyBaselineTests` | C-01, C-02 | 33 | pass | pass | n/a | 7d8b9138: test 0, build 0 |
| WP-02 | `ChronoframeCoreGuardianVerifyReportTests` | C-03, C-04 | — | pass | pass | n/a | 4e249d6d: test 0, build 0 |
| WP-03 | `SwiftGuardianVerifyEngineTests` | C-05 | 23, 33 | pass | pass | n/a | 16b7d5e7: test 0, build 0 |
| WP-04 | `GuardianVerifyStoreTests`, `PreferencesStoreTests` | C-06 | 33 | pass | pass | n/a | f1b35e74: test 0, build 0 |
| G1 | invariant script, guard script, suite, coverage | C-09, C-10 | 33 | pass | pass | n/a | d8cb67aa: invariants 0, guard 0 (1 on injected violation), suite 0, coverage 0 (96.32%) |
| WP-05 | `VerifyCopyTests`, `VerifyViewTests`, `VerifyAppStateTests`, `AccessibilityTests` | C-07, C-08 | — | pass | pass | blocked (B-1) | f1a12594: 5 classes 0, xcode 0 |
| WP-06 | localization build and check | C-08 | — | pass | pass | n/a | 17aba802: loc build 0, German check 0 |
| G2 | final gate (d3ad03fe) | all | — | pass | pass | blocked (B-1) | (G2 commit): suite 0 (2925 passed, 0 failed), coverage 0 (96.28%), invariants 0, guards 0, xcode 0 |
| WP-00 (refresh) | merge `origin/main` after #315, re-apply strings, baseline | C-09 working id, D-GVF-150, D-GVF-157 | 33 | pass | pass | n/a | 37cbf670, f49ba4d8: build 0, suite 0 (3110 passed, 0 failed), invariants 0 (33), guards origin/main 0, xcode 0, diff-check 0 |
| WP-07 (refresh) | `VerifyCopyTests`, `VerifyViewTests`, `AccessibilityTests` | C-08 A | — | pass | pass | n/a | (WP-07 commit): VerifyCopyTests 0 (9), VerifyViewTests 0 (7), AccessibilityTests 0 (8), check_no_raw_animations 0, build 0, diff-check 0, loc build 0, German check 0 (app 1943 / core 344, zero missing) |
| WP-08 (refresh) | `ChronoframeCoreGuardianVerifyBaselineTests`, `SwiftGuardianVerifyEngineTests` | C-12 | 33 | pass | pass (pinning, D-GVF-156) | n/a | 325471ea: ChronoframeCoreGuardianVerifyBaselineTests 0 (20), SwiftGuardianVerifyEngineTests 0 (22), build 0, diff-check 0; no production file changed |
| G3 (refresh) | final gate on the merged tree | all | — | pass | pass | blocked (B-1) | (G3 commit): suite 0 (3116 passed, 0 failed), coverage 0 (96.37%), invariants 0 (33), verify guard 0, guards origin/main 0, xcode 0, loc build 0, German check 0, diff-check 0; app check not run (B-1) |
