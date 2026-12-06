# Find and account — implementation plan

Status: **plan approved 2026-12-01**, refreshed against `origin/main` at d3ad03fe. Prefix `FAA`. Read first: `docs/plan/next-half/AGENT_RULES.md`, `CONTRACTS.md`, `DECISIONS.md`.

## Run order
WP-00 → WP-01 → WP-02 → WP-02b → WP-03 → WP-04 → WP-05 → G1 → WP-06a → WP-06b → WP-07 → G2. One at a time (SwiftPM shares one build directory).

Every implementer WP: tests first with the exact names below, seen failing or not compiling before the change; `cf_swift.sh build` exit 0; `git diff --check` exit 0. User-facing strings in AppCore go through `CoreL10n.text`, in App through `AppLocalization` or a `Text("…")` literal; nobody but the orchestrator edits `.xcstrings`.

---

## WP-00 — Branch and baseline (orchestrator)
`git fetch origin main`; `git switch -c feature/find-and-account origin/main`; `cf_swift.sh build`, `cf_swift.sh suite`; record. Done when both exit 0. Commit the plan refresh as `FAA WP-00: plan refresh`.

## WP-01 — Outcome record, builder, IO, reconciliation, discovery exclusions, artifact path
- **Owned paths:** `ui/Sources/ChronoframeCore/RunOutcomeRecord.swift` (new), `ui/Sources/ChronoframeCore/MediaDiscovery.swift`, `ui/Sources/ChronoframeCore/DryRunPlanner.swift` (the `exclusions` field and filling it, nothing else), `ui/Sources/ChronoframeCore/FreeTestBatchPlanner.swift` (only if `reduced(to:)` must pass `exclusions` explicitly), `ui/Sources/ChronoframeCore/RunModels.swift` (`RunArtifactPaths.outcomeRecordPath` only), `ui/Sources/ChronoframeCore/ProfileModels.swift` (`RunHistoryEntryKind.runOutcome`), `ui/Sources/ChronoframeAppCore/Services/RunHistoryIndexer.swift`, `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreRunOutcomeRecordTests.swift` (new), `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreMediaDiscoveryTests.swift`, `ui/Tests/ChronoframeAppCoreTests/RunHistoryIndexerTests.swift`. Any `switch` over `RunHistoryEntryKind` elsewhere that stops compiling: add the minimal case and list the file in the report.
- **Read for reference:** `MediaDiscovery.swift:28, :50–120, :140–262, :353–410`; `DryRunPlanner.swift:3–40, :127–160, :523–560`; `PreviewReviewModels.swift:178–260`; `EngineDomainModels.swift:128–160`; `RevertExecutor.swift:29–39`; `CompanionResolver.swift:4–20`; `DeduplicatePairDetector.swift:160–185`; `RunAccounting.swift`; `DestinationMetadataFile.swift:152`; `RunHistoryIndexer.swift:69–89, :131–146`; `RunModels.swift:299–322`.
- **Contracts:** C-01, C-02, C-04. **Decisions:** D-FAA-03, D-FAA-07, D-FAA-101 to D-FAA-105, D-FAA-120 to D-FAA-122.
- **Acceptance** (`ChronoframeCoreRunOutcomeRecordTests`): `testBuilderGivesEveryPreviewItemExactlyOneOutcome`, `testReceiptEntryWinsOverJobRow` (`// AGENTS-INVARIANT: 30`), `testCopiedJobWithoutReceiptIsUnresolved` (`// AGENTS-INVARIANT: 30`), `testPendingJobIsUnresolved`, `testAlreadyPresentCarriesExistingDestination`, `testFailedSkippedUnreadableMapping`, `testFreeBatchLeavesOthersWaiting`, `testCompanionIsItsOwnItemWithOwner`, `testUnresolvedCompanionIsListedWithReason`, `testEditedVersionPointsAtItsOriginal`, `testResumedScopeBuildsFromJobRows`, `testReceiptEntryOutsidePreviewStillCounted`, `testPhotosAssetIdentifierMatchedAcrossPathForms`, `testExclusionCountsCompleteWhenListTruncated` (6,000 → 5,000 listed, total 6,000), `testIsCompleteFalseWithUnassessedDirectoryOrUnresolvedOrResumed`, `testReconciliationAgreesWithRunAccounting`, `testReconciliationReportsDifference`, `testWriteUsesReplaceFileAndReadRoundTrips` (complete JSON, no temp file left), `testResumedStemNeverReplacesFirstRecord`, `testReadRejectsNewerVersion`, `testReadToleratesUnknownKeys`.
  - Discovery (`ChronoframeCoreMediaDiscoveryTests`): `testDiscoveryReportsEachExclusionReason` (hidden, unsupported, system file, symlink, package), `testManifestDiscoveryReportsExclusions`, `testCompanionIsNotReportedAsExcluded`, `testPlannerResultCarriesExclusionsAndUnreadableFolderPaths`. Existing tests unchanged.
  - Indexer (`RunHistoryIndexerTests`): `testIndexerClassifiesRunOutcomeRecords`.
- **Done when:** `cf_swift.sh test ChronoframeCoreRunOutcomeRecordTests`, `cf_swift.sh test ChronoframeCoreMediaDiscoveryTests`, `cf_swift.sh test RunHistoryIndexerTests` exit 0; build exit 0.

## WP-02 — Engine writes the record
- **Owned paths:** `ui/Sources/ChronoframeAppCore/Services/SwiftOrganizerEngine.swift`, `ui/Sources/ChronoframeCLIKit/EventEmitters.swift` (the two `artifacts` keys only), `ui/Tests/ChronoframeAppCoreTests/SwiftOrganizerEngineOutcomeRecordTests.swift` (new), `ui/Tests/ChronoframeCLIKitTests/EventEmitterTests.swift`.
- **Read for reference:** `SwiftOrganizerEngine.swift:722–1054, :1056–1223, :1364–1397`; `OrganizerDatabase.swift:866`; `TransferExecutor.swift:1394–1440`; `EventEmitters.swift:90–105`.
- **Contracts:** C-03. **Decisions:** D-FAA-03, D-FAA-04, D-FAA-104, D-FAA-108, D-FAA-109.
- **Acceptance** (`SwiftOrganizerEngineOutcomeRecordTests`, real temp source and destination): `testTransferWritesOutcomeRecordWithReceiptPathAndCounts` (1 copies, 1 already present, 1 `.txt` → copied 1, already present 1, left out 1; record reconciles with `RunAccounting.finished(summary.metrics)`), `testRecordListsCompanionUnderItsOwner`, `testCancelledTransferLeavesUnresolvedItems`, `testRecordWriteFailureIsWarningNotRunFailure` (seam or injected failing writer; run status unchanged; warning text has no errno), `testArtifactsExposeOutcomeRecordPath`, `testResumedTransferWritesResumedRecordAndReceiptPath`, `testAlreadyUpToDateWritesNoRecord`. `EventEmitterTests/testJSONArtifactsIncludeReceiptAndOutcomeRecord`.
- **Done when:** `cf_swift.sh test SwiftOrganizerEngineOutcomeRecordTests`, `cf_swift.sh test SwiftOrganizerEngine`, `cf_swift.sh test EventEmitterTests` exit 0; build exit 0.

## WP-02b — Photos asset identifier reaches the record
- **Owned paths:** `ui/Sources/ChronoframeCore/RunModels.swift` (`RunConfiguration.sourceAssetIdentifiers` only), `ui/Sources/ChronoframeAppCore/Services/PhotosImportContext.swift`, `ui/Sources/ChronoframeAppCore/Stores/PhotosImportStore.swift` (where the context is built, nothing else), `ui/Sources/ChronoframeApp/App/Coordinators/RunCoordinator.swift` (`makeConfiguration` only), `ui/Sources/ChronoframeAppCore/Services/SwiftOrganizerEngine.swift` (passing the map into the builder input, if WP-02 left a placeholder), `ui/Tests/ChronoframeAppCoreTests/PhotosImportStoreTests.swift`, `ui/Tests/ChronoframeAppTests/RunCoordinatorTests.swift`, `ui/Tests/ChronoframeAppCoreTests/SwiftOrganizerEngineOutcomeRecordTests.swift`.
- **Read for reference:** `RunModels.swift:324–380`; `PhotosImportContext.swift`; `PhotosImportCheckpoint.swift:7–30, :63–80`; `PhotosImportStore.swift:540–560`; `RunCoordinator.swift:225–250`.
- **Contracts:** C-12. **Decisions:** D-FAA-106, D-FAA-122.
- **Acceptance:** `PhotosImportStoreTests/testContextMapsStagedFilesAndEditedFileToAssetIdentifiers`; `RunCoordinatorTests/testPhotosConfigurationCarriesAssetIdentifiers`; `SwiftOrganizerEngineOutcomeRecordTests/testPhotosRunRecordCarriesAssetIdentifiersAndSourceKind`; a `RunConfiguration` encoded without the key still decodes (`testRunConfigurationDecodesWithoutAssetIdentifiers`, same class).
- **Done when:** the three test classes exit 0; `script/check_photos_import_readonly.sh` exit 0; build exit 0.

## WP-03 — Lookup index and presence evaluator
- **Owned paths:** `ui/Sources/ChronoframeCore/MediaLookupIndex.swift` (new), `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreMediaLookupIndexTests.swift` (new).
- **Read for reference:** `NASAssessmentStore.swift:14–70`, `MutationRecoveryCoordinator.swift:4–26`, `RevertExecutor.swift:29–136`.
- **Contracts:** C-05. **Decisions:** D-FAA-02, D-FAA-08, D-FAA-10, D-FAA-11, D-FAA-104, D-FAA-107.
- **Acceptance:** `testIngestIsIdempotentPerRun`, `testResumedRecordUpsertsWithoutRemovingEarlierRows`, `testLegacyReceiptIngestsAsCopiedVerified`, `testSearchByNameIsCaseInsensitiveSubstring`, `testSearchEscapesLikeWildcards`, `testEmptyNameMatchesNothing`, `testSearchFindsCompanionByItsOwnName`, `testSearchFiltersByDestinationSourcePrefixDateAndOutcome`, `testSearchOrderAndLimit`, `testHitCarriesReceiptPathRoleAndAssetIdentifier`, `testForgetRemovesDestination`, `testErrorsCarryNoSQLiteText`, `testPresenceMapsExistsMissingInaccessible` (`// AGENTS-INVARIANT: 30`; checker double), `testPresenceDoesNotFollowSymlinks`.
- **Done when:** `cf_swift.sh test ChronoframeCoreMediaLookupIndexTests` exit 0; build exit 0.

## WP-04 — Lookup store and History ingestion
- **Owned paths:** `ui/Sources/ChronoframeAppCore/Stores/MediaLookupStore.swift` (new), `ui/Sources/ChronoframeAppCore/Stores/HistoryStore.swift` (the hook only), `ui/Tests/ChronoframeAppCoreTests/MediaLookupStoreTests.swift` (new), `ui/Tests/ChronoframeAppCoreTests/HistoryStoreTests.swift`.
- **Read for reference:** `HistoryStore.swift:11–100`; `RuntimePaths.swift:20–40`; `CoreL10n.swift`.
- **Contracts:** C-06. **Decisions:** D-FAA-02, D-FAA-12.
- **Acceptance:** `MediaLookupStoreTests/testSearchPopulatesHitsAndPresenceOffMain` (no `await` inside `XCTAssert`), `testEmptyQueryClearsHits`, `testIngestIndexesNewRecordsAndLegacyReceiptsOnce`, `testLegacyReceiptSkippedWhenRunHasARecord`, `testUnreadableRecordIsSkippedNotFatal`, `testStatusMessageIsPlainOnIndexFailure` (no "SQLite"), `testPresenceRunsInsideDestinationScope`; `HistoryStoreTests/testLoadEntriesCallsEntriesLoadedHookBeforeScopeCloses`.
- **Done when:** `cf_swift.sh test MediaLookupStoreTests`, `cf_swift.sh test HistoryStoreTests` exit 0; `script/check_no_await_in_xctassert.sh` exit 0; build exit 0.

## WP-05 — Revert presence (safety-critical: INV-08, INV-30)
- **Owned paths:** `ui/Sources/ChronoframeCore/RevertExecutor.swift`, `ui/Sources/ChronoframeCore/RunModels.swift` (`RunMetrics.unavailableCount`, and `RunPhaseResult` if `missingCount` travels through it), `ui/Sources/ChronoframeAppCore/Services/SwiftOrganizerEngine.swift` (`makeRevertStream` `:185–295` only), `ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift` (the log line `:853–855` only), `ui/Sources/ChronoframeCLIKit/EventEmitters.swift` (revert line `:199` and the JSON count), `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreRevertExecutorTests.swift`, `ui/Tests/ChronoframeAppCoreTests/RunSessionStoreTests.swift`, `ui/Tests/ChronoframeCLIKitTests/EventEmitterTests.swift`.
- **Contracts:** C-07. **Decisions:** D-FAA-08, D-FAA-09, D-FAA-110, D-FAA-125.
- **Acceptance:** `ChronoframeCoreRevertExecutorTests/testInaccessibleDestinationIsCountedUnavailableAndNotDeleted` (`// AGENTS-INVARIANT: 8` and `// AGENTS-INVARIANT: 30`; checker double returns `.inaccessible` for a file that exists on disk; the file is still there afterwards), `testMissingStillCountsMissing`, `testExistingPathStillRequiresHashMatch`, `testDanglingLinkIsPreservedNotCountedMissing`; `RunSessionStoreTests/testRevertLogLineIncludesUnavailableCountOnlyWhenNonZero`; `EventEmitterTests/testRevertLineIncludesUnavailableCount`; an engine-level test in `ChronoframeCoreRevertExecutorTests` or the existing engine revert tests that an all-unavailable revert is not reported as stopped early (`testAllUnavailableRevertIsNotStoppedEarly`).
- **Every changed line in `RevertExecutor.swift` must trace to C-07.** No renames, no clean-ups.
- **Done when:** `cf_swift.sh test ChronoframeCoreRevertExecutorTests`, `cf_swift.sh test RunSessionStoreTests`, `cf_swift.sh test EventEmitterTests`, `cf_swift.sh test RevertReceiptGoldenFileTests` exit 0; build exit 0; orchestrator diff review recorded in `PROGRESS.md`.

## Gate G1 — Invariant and coverage (orchestrator)
1. Append INV-30 (C-09) to `AGENTS.md` after INV-29. 2. Add `RunOutcomeRecord` and `MediaLookupIndex` to `MEANINGFUL_BASENAMES` (`script/swift_meaningful_coverage.sh:74–149`). 3. `script/check_agents_invariants_have_tests.sh`, `cf_swift.sh suite`, `cf_swift.sh coverage`, `git diff --check`. 4. Commit `FAA G1: INV-30 and coverage scope`. Pass when all exit 0.

## WP-06a — Sheet, Summary card button, Undo wording, receipt viewer
- **Owned paths:** `ui/Sources/ChronoframeApp/Views/Run/RunOutcomeCopy.swift` (new), `ui/Sources/ChronoframeApp/Views/Run/RunOutcomeDetailSheet.swift` (new), `ui/Sources/ChronoframeApp/Views/Run/CurrentRunView.swift`, `ui/Sources/ChronoframeApp/Views/Run/RunWorkspaceModel.swift` (the outcome-record path accessor and the Undo wording only), `ui/Sources/ChronoframeApp/Views/RunHistoryView.swift`, `ui/Sources/ChronoframeApp/Views/PluralPhrases.swift` (new phrases only), `ui/Sources/ChronoframeApp/App/AppState.swift` (a reveal-path method if none exists), `ui/Sources/ChronoframeApp/App/AccessibilityIdentifiers.swift`, `ui/Tests/ChronoframeAppTests/RunOutcomeCopyTests.swift` (new), `RunOutcomeDetailSheetTests.swift` (new), `ReceiptVerificationTests.swift`, `RunWorkspaceModelTests.swift`, `RunHistoryViewTests.swift`, `AccessibilityTests.swift`.
- **Read for reference:** `CurrentRunView.swift:135–273`; `RunHistoryView.swift:9–31, :912–1070, :1157–1252`; `PreviewReviewPanel.swift:16–110`; `RunWorkspaceModel.swift:264–275, :472–483, :700–745`; `RunAccountingText.swift:140–170`; `SharedViews.swift:442`; `AppState.swift:1009–1052`; `AppLocalization.swift`; `PluralPhrases.swift:180–200`.
- **Contracts:** C-08. **Decisions:** D-FAA-101, D-FAA-111, D-FAA-113, D-FAA-120, D-FAA-121, D-FAA-124.
- **Acceptance:** `RunOutcomeCopyTests/testEveryOutcomeRoleExclusionAndPresenceHasTitle`, `testNotesUseSingularForOne`, `testNoStringSaysRunRevertOrSafeToDelete`; `RunOutcomeDetailSheetTests/testFilterAndSearchReduceRows`, `testCompanionsAndEditedVersionsFollowTheirOwner`, `testWaitingFilterOnlyForFreeBatch`, `testLeftOutShowsMoreRowWhenCapped`, `testRevealUsesDestinationThenSource`; `RunWorkspaceModelTests/testSeeEveryFileOnlyWithOutcomeRecordPath`, `testUndoMessageNamesUncheckedCopies`, `testUndoTitleNotFinishedWhenNothingCouldBeChecked`, `testAccountingLineUnchangedByOutcomeRecord`; `ReceiptVerificationTests/testInaccessibleDestinationIsUnavailableNotMissing` (`// AGENTS-INVARIANT: 30`), `testSizeBytesParsedFromIdentityHash`; `RunHistoryViewTests/testCopySummaryEntriesFilterUnderReports`; existing `AccessibilityTests` pass with the new identifier.
- **Done when:** those six test classes and `RunAccountingTextTests` exit 0; `script/check_no_raw_animations.sh`, `script/check_detail_views_set_navigation_title.sh` exit 0; build exit 0.

## WP-06b — Find a Photo in History
- **Owned paths:** `ui/Sources/ChronoframeApp/Views/History/MediaLookupView.swift` (new), `ui/Sources/ChronoframeApp/Views/RunHistoryView.swift` (the mode control and the search binding), `ui/Sources/ChronoframeApp/App/AppState.swift` (own `mediaLookupStore`, scope provider, History hook), `ui/Sources/ChronoframeApp/App/AccessibilityIdentifiers.swift`, `ui/Tests/ChronoframeAppTests/MediaLookupViewTests.swift` (new), `RunHistoryViewTests.swift`, `AppStateTests.swift`, `AccessibilityTests.swift`.
- **Read for reference:** `RunHistoryView.swift:78–160, :625–670`; `AppState.swift:186–300, :1009–1020`; C-06 store API.
- **Contracts:** C-11. **Decisions:** D-FAA-12, D-FAA-106, D-FAA-107, D-FAA-112, D-FAA-123.
- **Acceptance:** `MediaLookupViewTests/testWhereLineShowsDestinationOrNoCopy`, `testCopyLineNamesTheCopyDateByOutcome`, `testRevealOnlyWhenPresent`, `testUnavailableIsNeverShownAsMissing` (`// AGENTS-INVARIANT: 30`), `testPhotosHitSaysFromApplePhotos`, `testEmptyAndNoMatchCopy`; `RunHistoryViewTests/testSearchPromptFollowsMode`; `AppStateTests/testHistoryLoadFeedsLookupStore`.
- **Done when:** `cf_swift.sh test MediaLookupViewTests`, `RunHistoryViewTests`, `AppStateTests`, `AccessibilityTests` exit 0; `script/check_no_raw_animations.sh` exit 0; build exit 0.

## WP-07 — Documentation and strings
- **Owned paths:** `docs/SAFETY_AND_RECOVERY.md`, `docs/TECHNICAL.md`, `docs/FAQ.md`, `docs/PRIVACY_POLICY.md` (one local-data sentence), `README.md`, `docs/plan/find-and-account/strings/app.json` (new), `docs/plan/find-and-account/strings/core.json` (new).
- **Contract:** C-10. **Decisions:** D-FAA-114.
- **Task:** list every new user-facing string added by WP-02, WP-04, WP-06a and WP-06b (read their diffs with `git diff origin/main -- ui/Sources`), with a German translation each, in the two JSON files; placeholders identical in key and translation. Update the docs; change only affected sections.
- **Done when:** `git diff --check` exit 0; both JSON files parse; the reviewer confirms each doc claim against the code and each key against a source literal.

## Gate G2 — Final (orchestrator)
1. Apply strings: `python3 docs/plan/first-run-experience/bin/add_translated_keys.py ui/Sources/ChronoframeApp/Resources/Localizable.xcstrings docs/plan/find-and-account/strings/app.json` and the same for `ui/Sources/ChronoframeAppCore/Resources/LocalizableCore.xcstrings` with `core.json`. Add the `run_outcome_*.json` and `lookup/index.db` rows to root `CLAUDE.md`.
2. `cf_swift.sh suite`, `cf_swift.sh coverage`, `script/check_agents_invariants_have_tests.sh`, `cf_swift.sh guards origin/main`, `cf_swift.sh xcode`, `git diff --check`.
3. German: the `SWIFT_EMIT_LOC_STRINGS=YES` build and `script/check_german_localization.py --baseline-ref origin/main --stringsdata-directory …` exactly as in root `CLAUDE.md`.
4. App smoke (verified, only if the app can be launched and driven): temp source with one new photo, one already present, one sidecar and one `.txt`; Start Copying; "See Every File…"; screenshot `docs/plan/find-and-account/evidence/outcome-sheet.png`; History → Find a Photo → type the copied name; screenshot `evidence/find-a-photo.png`. If it cannot be done, say so and leave it to H-FAA-1.
5. Commit `FAA G2: strings and evidence`. Set the tracker row to `built`.
- **Pass when:** every command exits 0; INV-30 tagged; owner rows stay `todo-hardware`.

## Follow-ups approved 2026-12-01 (run order: WP-08 → WP-09 → WP-10 → G3)

### WP-08 — Copy Summary for endings that copy nothing
- **Owned paths:** `ui/Sources/ChronoframeAppCore/Services/SwiftOrganizerEngine.swift` (the three early summaries in `startTransfer` only), `ui/Tests/ChronoframeAppCoreTests/SwiftOrganizerEngineOutcomeRecordTests.swift`, `docs/SAFETY_AND_RECOVERY.md` and `docs/TECHNICAL.md` (only the sentences that say these endings write no record).
- **Contracts:** C-13, C-03. **Decisions:** D-FAA-213.
- **Acceptance:** `testAlreadyUpToDateWritesRecordOfAlreadyPresentFiles` (replaces `testAlreadyUpToDateWritesNoRecord`; items all `alreadyPresent`, no receipt, `receiptPath` nil, reconciles with `RunAccounting.finished`), `testUnreadableOnlyCopyWritesRecord`, `testEmptyFreeBatchWritesFreeBatchRecordWithWaitingItems`, `testNoCopyEndingKeepsStatusTitleAndMetrics`, `testNoCopyRecordWriteFailureIsOneWarning`.
- **Done when:** `cf_swift.sh test SwiftOrganizerEngineOutcomeRecordTests`, `cf_swift.sh test SwiftOrganizerEngine`, `cf_swift.sh test FreeTestBatch` exit 0; build exit 0.

### WP-09 — Rows follow the destination History shows
- **Owned paths:** `ui/Sources/ChronoframeCore/MediaLookupIndex.swift` (`ingest(record:…)` and the `search` query), `ui/Sources/ChronoframeAppCore/Stores/MediaLookupStore.swift` (`ingest` only), `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreMediaLookupIndexTests.swift`, `ui/Tests/ChronoframeAppCoreTests/MediaLookupStoreTests.swift`, `docs/SAFETY_AND_RECOVERY.md` and `docs/TECHNICAL.md` (the renamed-destination limit only).
- **Contracts:** C-14. **Decisions:** D-FAA-214.
- **Acceptance:** index: `testIngestUnderAnotherRootRewritesDestinationPaths`, `testIngestUnderAnotherRootRemovesRowsOfTheOldRoot`, `testIngestUnderAnotherRootMarksIndexedUnderThatRoot`, `testIngestWithSameOrNoRootIsUnchanged`, `testPathOutsideTheRecordRootIsNotRewritten`, `testSearchShowsOnlyTheNewestSeenAgainRowPerFile`, `testSearchKeepsEveryCopiedRow`, `testNewestSeenAgainRowIsChosenBeforeTheLimit`; store: `testRenamedDestinationShowsCurrentPaths`, `testMismatchedRootRecordIsIndexedOnceUnderTheCurrentRoot`.
- **Done when:** `cf_swift.sh test ChronoframeCoreMediaLookupIndexTests`, `cf_swift.sh test MediaLookupStoreTests` exit 0; build exit 0.

### WP-10 — Cut-off note in Find a Photo
- **Owned paths:** `ui/Sources/ChronoframeAppCore/Stores/MediaLookupStore.swift` (`search` and the new property), `ui/Sources/ChronoframeApp/Views/History/MediaLookupView.swift`, `ui/Sources/ChronoframeApp/App/AccessibilityIdentifiers.swift`, `ui/Tests/ChronoframeAppCoreTests/MediaLookupStoreTests.swift`, `ui/Tests/ChronoframeAppTests/MediaLookupViewTests.swift`, `docs/plan/find-and-account/strings/app.json` (one entry), `docs/SAFETY_AND_RECOVERY.md` (the 500-result limit sentence only).
- **Contracts:** C-15. **Decisions:** D-FAA-215.
- **Acceptance:** `MediaLookupStoreTests/testSearchReportsTruncationOnlyWhenMoreRowsExist`, `testTruncationClearsWithTheHits`; `MediaLookupViewTests/testTruncatedNoteNamesTheLimit`.
- **Done when:** `cf_swift.sh test MediaLookupStoreTests`, `cf_swift.sh test MediaLookupViewTests`, `cf_swift.sh test AccessibilityTests` exit 0; `script/check_no_raw_animations.sh` exit 0; build exit 0.

### Gate G3 (orchestrator)
Apply the new string with `add_translated_keys.py`; then every G2 command again (suite, coverage, invariants, guards against `origin/main`, Xcode build, German check, `git diff --check`). Commit `FAA G3: follow-ups gate`. Tracker row back to `built`.

## Follow-ups approved 2026-12-01, third batch (run order: WP-11 → WP-12 → G4)

### WP-11 — One no-copy Copy Summary per source folder
- **Owned paths:** `ui/Sources/ChronoframeCore/RunOutcomeRecord.swift` (`RunOutcomeRecordIO` only), `ui/Sources/ChronoframeAppCore/Services/SwiftOrganizerEngine.swift` (`noCopyArtifacts` only), `ui/Sources/ChronoframeCore/MediaLookupIndex.swift` (two new methods), `ui/Sources/ChronoframeAppCore/Stores/MediaLookupStore.swift` (`ingest` only), `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreRunOutcomeRecordTests.swift`, `SwiftOrganizerEngineOutcomeRecordTests.swift`, `ChronoframeCoreMediaLookupIndexTests.swift`, `MediaLookupStoreTests.swift`, `docs/SAFETY_AND_RECOVERY.md` and `docs/TECHNICAL.md` (one sentence each on this rule).
- **Contracts:** C-16. **Decisions:** D-FAA-251, 254, 255, 256.
- **Acceptance:** record: `testSupersededNoCopyRecordForSameSourceIsRemoved`, `testRecordOfACopyWithAReceiptFileIsNeverRemoved`, `testRecordWithACopiedItemIsNeverRemoved`, `testRecordWithAnUnresolvedItemIsNeverRemoved`, `testRecordForAnotherSourceScopeOrKindIsKept`, `testUnreadableNewerVersionAndLinkedRecordsAreKept`, `testNewerRecordIsKept`, `testRecordThatListsAReceiptRemovesNothing`; engine: `testSecondAlreadyUpToDateCopyLeavesOneRecord`, `testAlreadyUpToDateCopyKeepsTheRecordOfTheRealCopy`, `testFailedNoCopyWriteRemovesNothing`; index: `testForgetRecordRemovesItsRowsAndMarksOfThatRun`; store: `testRemovedRecordIsForgottenWhenLogsFolderIsReachable`, `testNothingIsForgottenWhenTheDestinationIsUnreachable`, `testHandDeletedRecordWithASurvivingReceiptKeepsItsCopiedRows`. The two "never removed" record tests and the unreachable store test carry `// AGENTS-INVARIANT: 30`.
- **Done when:** `cf_swift.sh test` for the four classes exit 0; `cf_swift.sh test SwiftOrganizerEngine` exit 0; build exit 0.

### WP-12 — "See Every File…" after a copy that failed
- **Owned paths:** `ui/Sources/ChronoframeApp/Views/Run/CurrentRunView.swift`, `ui/Sources/ChronoframeApp/Views/Run/RunWorkspaceModel.swift`, `ui/Tests/ChronoframeAppTests/RunWorkspaceModelTests.swift`, `ui/Tests/ChronoframeAppTests/AccessibilityTests.swift`, `docs/SAFETY_AND_RECOVERY.md` (the sentence that says this summary opens from History only).
- **Contracts:** C-17. **Decisions:** D-FAA-252.
- **Acceptance:** `RunWorkspaceModelTests/testFailedCopyWithARecordOffersSeeEveryFile`, `testFailedCopyWithoutARecordOffersNoButton`, `testFailedCopyStillShowsNoSummaryCard`.
- **Done when:** `cf_swift.sh test RunWorkspaceModelTests`, `cf_swift.sh test AccessibilityTests` exit 0; `script/check_no_raw_animations.sh` exit 0; build exit 0.

### Gate G4 (orchestrator)
Every G2 command again. Commit `FAA G4: third-batch gate`. Tracker row back to `built`.

## Owner handoff (todo-hardware)
H-FAA-1 to H-FAA-6 in `EVIDENCE_LEDGER.md`.
