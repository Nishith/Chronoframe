# First-run experience — implementation plan

Status: approved, not started. Prepared 2026-11-28. Prefix `FRX`. Read first: `docs/plan/next-half/AGENT_RULES.md`, `CONTRACTS.md`, `DECISIONS.md`.

## Run order
M1: WP-00 → WP-01 → WP-02 → WP-03 → WP-04 → WP-05 → WP-06 → G1.
M2: WP-10 → WP-11 → WP-12 → WP-13 → WP-14 → G2.
M3: WP-20 → WP-21 → WP-22 → WP-23 → WP-24 → G3.
One work package at a time (SwiftPM shares one build directory). A milestone whose gate fails does not block the write-up of the ones before it, but the next milestone does not start until the gate passes or its failure is logged in `BLOCKED.md` and is unrelated to the next milestone's files.

## Rules for every implementation work package
- **Model:** cf-implementer, then cf-reviewer. Paths are under `ui/Sources/` and `ui/Tests/` unless they start with `docs/` or `script/`.
- Core test classes live in `ui/Tests/ChronoframeAppCoreTests/ChronoframeCore<Name>Tests.swift`; AppCore tests in `ui/Tests/ChronoframeAppCoreTests/`; App tests in `ui/Tests/ChronoframeAppTests/`. App test classes are `@MainActor`.
- Where an acceptance bullet needs logic that lives in a SwiftUI view, the implementer puts that logic in a small internal pure helper beside the view and tests the helper.
- Existing assertions may change only under D-FRX-20, each listed in the report.
- Every new control gets an identifier in `AccessibilityIdentifiers.swift` and in its `all` list; no identifier is renamed (D-FRX-19).
- New user-facing strings are written as literals in code. The implementer lists every new or changed string, with its file, at the end of its report; the orchestrator collects them for the milestone's strings work package.
- **Done when**, for every WP: its named test classes exit 0, `cf_swift.sh build` exits 0, `git diff --check` exits 0, plus any extra command the WP names.

---

# Milestone 1 — Trust and paywall (`feature/first-run-trust`)

## WP-00 — Branch, plan folder, baseline (orchestrator)
1. `git status --short` shows no modified tracked file. `git fetch origin main`.
2. `git show origin/main:AGENTS.md | grep -c "INV-31"` prints 1 or more. If it prints 0, PR #299 is not merged: stop (listed stop condition).
3. `git switch -c feature/first-run-trust origin/main`.
4. Commit this plan folder as it is: `git add docs/plan/first-run-experience` → `FRX WP-00: plan folder`.
5. Mark `docs/plan/first-ten-minutes/` superseded: change the `Status:` line of each of its seven files to `Status: superseded 2026-11-28 by docs/plan/first-run-experience (D-FRX-08). Not built.`; in `docs/plan/next-half/README.md` change row 5's status cell to the same sentence and add a row for this plan. Commit `FRX WP-00: supersede first-ten-minutes`.
6. Anchor refresh: brief one Explore agent (model haiku) to check every `file:line` in CONTRACTS "Facts" and every "Read for reference" range in M1 against the working tree and return only the ones that moved, with the new line. Record the moves in `PROGRESS.md` under Baseline. Do not edit CONTRACTS for a moved line; edit it only if a fact is no longer true, and log that as a runtime decision.
7. `cf_swift.sh build`, `cf_swift.sh suite`. Done when both exit 0; record the test count.

## WP-01 — Render evidence harness
- **Owned paths:** `Tests/ChronoframeAppTests/ScreenRenderEvidenceTests.swift` (new).
- **Read for reference:** `ChronoframeApp/App/UITesting/UITestAppStateFactory.swift:30–60, :213–260`; `Tests/ChronoframeAppTests/UnlockSheetLayoutTests.swift` (how the sheet is built with stub clients); `ChronoframeApp/Views/RootSplitView.swift:137–156`.
- **Contracts:** C-00. **Decisions:** D-FRX-22.
- **Acceptance:** `testRenderCopyComplete`, `testRenderUnlockSheetOrganize`, `testRenderUnlockSheetDedupe`; each skips without the marker file and writes one PNG with it.
- **Done when:** `cf_swift.sh test ScreenRenderEvidenceTests` exits 0 without the marker (3 skipped); the orchestrator then creates `.tmp/frx-evidence/.enabled`, reruns, and finds 3 PNG files.

## WP-02 — Core: accounting, free month, model fields
- **Owned paths:** `ChronoframeCore/RunAccounting.swift` (new), `ChronoframeCore/FreeMonthBatchPlanner.swift` (new), `ChronoframeCore/FreeTestBatchPlanner.swift`, `ChronoframeCore/RunModels.swift` (`RunArtifactPaths.receiptPath`, `RunMetrics.newFilesByMonth` only), `Tests/ChronoframeAppCoreTests/ChronoframeCoreRunAccountingTests.swift` (new), `Tests/ChronoframeAppCoreTests/ChronoframeCoreFreeMonthBatchPlannerTests.swift` (new), `Tests/ChronoframeAppCoreTests/FreeTestBatchPlannerTests.swift`.
- **Read for reference:** `FreeTestBatchPlanner.swift:20–205`; `RunModels.swift:155–312`; `EngineDomainModels.swift:273–293`; `CopyPlanBuilder.swift:28–45, :435–449`; `DryRunPlanner.swift:3–81`.
- **Contracts:** C-01, C-03 (model field), C-05. **Decisions:** D-FRX-09, D-FRX-13.
- **Acceptance:**
  - `ChronoframeCoreRunAccountingTests`: `testPreviewBalancedWhenCategoriesSumToFound`, `testPreviewNewExcludesCopiesAndCompanions`, `testPreviewRemainderIsSignedWhenCountsDisagree`, `testFinishedCopiedMediaExcludesCompanions`, `testFinishedNotCopiedWhenFewerCopiedThanPlanned`, `testFreeBatchLeavesPositiveRemainder`, `testRunArtifactPathsDecodesWithoutReceiptPath`, `testRunMetricsDecodesWithoutNewFilesByMonth`.
  - `ChronoframeCoreFreeMonthBatchPlannerTests`: `testMonthKeyFromDateBucket`, `testMonthKeyNilForUnknownDate`, `testMonthCountsExcludeExactCopiesAndUndated`, `testMonthCountsIncludeCompanionsOfNewFiles`, `testOptionsNewestFirstWithFits`, `testOptionsEmptyWhenNothingRemains`, `testSuggestedOptionIsNewestThatFits`, `testSuggestedOptionFallsBackToNewestMonth`, `testSelectWholeMonthWhenItFits`, `testSelectWholeDaysWhenMonthTooLarge`, `testSelectWithinFirstDayWhenDayTooLarge`, `testSelectNeverExceedsLimit`, `testSelectKeepsCompanionsWithOwners`, `testSelectNeverIncludesExactCopies`.
  - `FreeTestBatchPlannerTests` (added): `testMonthRequestSelectionAppliesToNothing`, `testReducedToMonthRequestKeepsNothing`, `testBatchDefaultsHaveNoMonthAndAreNotRequested`, `testIdentitySelectionBehaviourUnchanged`.

## WP-03 — AppCore: engine, offer, unlock presentation
- **Owned paths:** `ChronoframeAppCore/Services/SwiftOrganizerEngine.swift` (the receipt lookup at `:1349–1372`, the preview metrics at `:535–544`, the transfer summary at `:999–1024`, the refusal at `:894–903`, the one early branch before `:757`; nothing else), `ChronoframeAppCore/Services/TrialAuthorizer.swift` (add `offeringFreeMonthBatch` and `proposingFreeMonth` only), `ChronoframeAppCore/Services/TrialRemaining.swift` (new), `ChronoframeAppCore/Services/UnlockPresentation.swift`, `Tests/ChronoframeAppCoreTests/TrialRemainingTests.swift` (new), `Tests/ChronoframeAppCoreTests/FreeMonthBatchOfferTests.swift` (new), `Tests/ChronoframeAppCoreTests/UnlockPresentationTests.swift`, `Tests/ChronoframeAppCoreTests/UnlockSheetBatchOfferTests.swift`, `Tests/ChronoframeAppCoreTests/FreeTestBatchOfferTests.swift`, `Tests/ChronoframeAppCoreTests/FreeTestBatchRunTests.swift`, `Tests/ChronoframeAppCoreTests/SwiftOrganizerEngineIntegrationTests.swift`.
- **Read for reference:** the engine ranges above; `TrialAuthorizer.swift:25–135`; `UnlockPresentation.swift:15–229`; `TrialStatusStore.swift:29–60`; `TrialIndicatorPresentation.swift:48–84`.
- **Contracts:** C-03 (engine), C-06. **Decisions:** D-FRX-04, D-FRX-10, D-FRX-13, D-FRX-20. Read `FreeTestBatchPlanner.swift:1–18` first: that rule is not negotiable.
- **Extra review:** the orchestrator reads the full diff of `SwiftOrganizerEngine.swift` and `TrialAuthorizer.swift` and confirms the month-request branch can reach neither `authorizeTransfer` nor the job queue.
- **Acceptance:**
  - `TrialRemainingTests`: `testNilWhenNotAppStoreChannel`, `testNilWhenUnlocked`, `testNilWhenUnknownOrLoading`, `testRemainingForEachMeter`.
  - `FreeMonthBatchOfferTests`: `testRefusalOffersNewestMonthThatFits`, `testOfferNeverContainsExactCopies`, `testNoOfferWhenNothingDatedAndNew`, `testNoOfferWhenNothingRemains`, `testOfferedBatchCarriesMonthKey`, `testRequestedMonthIsProposedAsRequested`, `testRequestedMonthFallsBackToSuggestedWhenEmpty`.
  - `UnlockPresentationTests`: `testAllowanceSpentOrganizeTitleNamesFileCount`, `testAllowanceSpentDedupeTitleNamesDuplicateCount`, `testPurchaseTermsLineForAllowanceSpentAndRequiresUnlock`, `testNoPurchaseTermsLineForUnconfirmedPurchaseOrVoluntaryUnlock`, `testRequestedMonthTitleAndMessage`, `testRequestedMonthPutsFreeCopyFirst`.
  - `UnlockSheetBatchOfferTests`: `testMonthBatchDetailNamesMonth`.
  - `SwiftOrganizerEngineIntegrationTests`: `testPreviewMetricsCarryNewFilesByMonth`, `testTransferSummaryCarriesReceiptPath`, `testMonthRequestCopiesNothingAndReservesNothing` (no media file appears in the destination, no receipt is written, the authorizer double records no call), `testConfirmedMonthBatchCopiesOnlyTheListedFiles` (`// AGENTS-INVARIANT: 1`: runs the offered batch's `selection`; also asserts every source file is byte-for-byte unchanged), `testConfirmedMonthBatchStillRefusedWhenAllowanceTooSmall`.
- **Done when:** the named classes exit 0; `script/check_authorizer_has_no_default.sh` and `script/check_storekit_config_matches_policy.sh` exit 0.

## WP-04 — App: preview shows the free limit and the free month
- **Owned paths:** `ChronoframeApp/Views/Run/RunWorkspaceModel.swift`, `ChronoframeApp/Views/Run/RunSectionViews.swift` (hero actions for `.dryRunFinished`), `ChronoframeApp/Views/Run/CurrentRunView.swift` (model construction), `ChronoframeApp/App/AppState.swift` (`requestedUnlockRefusal`, `startFreeMonthCopy`, `requestUnlockForPlan`, `unlockRefusal`, `dismissUnlockSheet`, `retryAfterUnlock`), `ChronoframeApp/Views/RootSplitView.swift` (`:22–24` only), `ChronoframeApp/Views/Purchase/UnlockSheet.swift` (terms line), `ChronoframeApp/App/AccessibilityIdentifiers.swift`, `ChronoframeApp/App/UITesting/UITestScenario.swift`, `ChronoframeApp/App/UITesting/UITestAppStateFactory.swift`, `Tests/ChronoframeAppTests/RunWorkspaceModelTests.swift`, `Tests/ChronoframeAppTests/AppStateTests.swift`, `Tests/ChronoframeAppTests/UnlockSheetLayoutTests.swift`, `Tests/ChronoframeAppTests/ScreenRenderEvidenceTests.swift`, `Tests/ChronoframeAppTests/UITestWindowFitTests.swift`.
- **Read for reference:** `RunWorkspaceModel.swift:99–232, :300–360`; `RunSectionViews.swift:110–192`; `CurrentRunView.swift:37–60, :93–110`; `AppState.swift:505–580`; `RootSplitView.swift:14–30, :98–126`; `UnlockSheet.swift:41–76, :130–215`; `UITestScenario.swift:4–110`; `UITestAppStateFactory.swift:62–200, :277–309, :388–420`.
- **Contracts:** C-07, C-08, C-06 (sheet rendering). **Decisions:** D-FRX-04, D-FRX-14, D-FRX-19.
- **Acceptance:**
  - `RunWorkspaceModelTests`: `testFreeCopyStateNotMeteredWithoutAllowance`, `testFreeCopyStateFitsWhenPlanWithinAllowance`, `testFreeCopyStateOverAllowanceSuggestsNewestFittingMonth`, `testFreeCopyStateSpentWhenNothingRemains`, `testFreeCopyStateNotOfferedForStalePreview`, `testOverAllowanceHeroHidesStartCopying`, `testOverAllowanceLineNamesBothNumbersAndTheSuggestedMonth`.
  - `AppStateTests`: `testStartFreeMonthCopyRequestsAProposalForThatMonth`, `testRequestUnlockForPlanPresentsOrganizeRefusal`, `testDismissUnlockSheetClearsRequestedRefusal`, `testRetryAfterUnlockWithRequestedRefusalStartsNothing`.
  - `UnlockSheetLayoutTests`: `testPurchaseTermsLineIsShown`.
  - `ScreenRenderEvidenceTests`: `testRenderPreviewOverAllowance`.
- **Done when:** the named classes exit 0; `script/check_no_raw_animations.sh` and `script/check_detail_views_set_navigation_title.sh` exit 0.

## WP-05 — App: accounted-for line, Undo, add another folder
- **Owned paths:** `ChronoframeApp/Views/Run/RunAccountingText.swift` (new), `ChronoframeApp/Views/Run/RunWorkspaceModel.swift` (`accountingLine` only), `ChronoframeApp/Views/Run/RunSectionViews.swift` (`RunPreviewSummarySection` first line only), `ChronoframeApp/Views/Run/CurrentRunView.swift` (`RunOutcomeSummaryCard`), `ChronoframeApp/App/AppState.swift` (`lastCopyUndoEntry`, `undoLastCopy`), `ChronoframeApp/App/AccessibilityIdentifiers.swift`, `ChronoframeApp/App/UITesting/UITestAppStateFactory.swift` (the two fixture corrections in C-08), `Tests/ChronoframeAppTests/RunAccountingTextTests.swift` (new), `Tests/ChronoframeAppTests/RunWorkspaceModelTests.swift`, `Tests/ChronoframeAppTests/AppStateTests.swift`, `Tests/ChronoframeAppTests/RunOutcomeAccuracyTests.swift`, and any other test file that asserts the two old fixture numbers (named in the report).
- **Read for reference:** `RunSectionViews.swift:260–315`; `CurrentRunView.swift:93–180`; `AppState.swift:925–940`; `HistoryCoordinator.swift:49–94`; `RunHistoryView.swift:155–182`; `RunSessionStore.swift:257–310`; `ProfileModels.swift:33–113`.
- **Contracts:** C-02, C-04, C-07 (last paragraph), C-08 (WP-05 part). **Decisions:** D-FRX-09, D-FRX-20, D-FRX-24.
- **Acceptance:**
  - `RunAccountingTextTests`: `testPreviewBalancedLine`, `testPreviewUnbalancedLineNamesTheGap`, `testPreviewNilWhenNothingFound`, `testFinishedBalancedLineOmitsZeroParts`, `testFinishedFreeBatchLine`, `testFinishedNotCopiedLine`, `testFinishedUnbalancedLine`, `testNoLineEverSaysSafeToDelete`.
  - `RunWorkspaceModelTests`: `testAccountingLineOnlyForReadyPreviewAndFinishedCopy` (nil for nothing-to-copy, reverted, reorganized, failed and running), `testCopyCompleteAndPreviewFixturesAreBalanced`.
  - `AppStateTests`: `testLastCopyUndoEntryMatchesReceiptPath`, `testNoUndoEntryWithoutReceiptPath`, `testNoUndoEntryForPreviewOrRevertRuns`, `testUndoLastCopyRevertsThatReceiptOnly` (`// AGENTS-INVARIANT: 8`: the harness asserts `requestRevert` receives exactly that receipt URL and nothing else is deleted).
- **Done when:** the named classes exit 0; `script/check_agents_invariants_have_tests.sh` exits 0.

## WP-06 — Docs and strings for M1 (orchestrator)
1. Collect the new and changed strings from the WP-02 to WP-05 reports. Write `docs/plan/first-run-experience/strings/M1-app.json` and `M1-core.json` (format in `bin/add_translated_keys.py`), German in the "du" voice the catalogs use. Brief a cf-reviewer to check the German against the English for meaning, placeholders and tone; apply its corrections.
2. `python3 docs/plan/first-run-experience/bin/add_translated_keys.py ui/Sources/ChronoframeApp/Resources/Localizable.xcstrings docs/plan/first-run-experience/strings/M1-app.json`, and the same for `ui/Sources/ChronoframeAppCore/Resources/LocalizableCore.xcstrings` with `M1-core.json`.
3. Docs per C-26 (cf-implementer, owned paths `docs/QUICK_START.md`, `docs/FAQ.md`, `README.md`, `docs/SAFETY_AND_RECOVERY.md`; the reviewer confirms every claim against the code).
4. Commit `FRX WP-06: strings and docs`.

## Gate G1 (orchestrator)
1. Add `RunAccounting FreeMonthBatchPlanner` to `MEANINGFUL_BASENAMES` in `script/swift_meaningful_coverage.sh`.
2. `cf_swift.sh suite`; `cf_swift.sh coverage`; `cf_swift.sh guards origin/main`; `cf_swift.sh xcode`; `git diff --check`.
3. German: the two commands under "Localization" in `CLAUDE.md` (the `SWIFT_EMIT_LOC_STRINGS=YES` build, then `script/check_german_localization.py --baseline-ref origin/main …`).
4. UI-test literals: `grep -n` in `ui/Xcode/UITests/ChronoframeUITests.swift` for every string and identifier M1 changed. For each hit, edit that test to the contract value and run `xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -derivedDataPath .tmp/ChronoframeDerivedData -destination "platform=macOS,arch=arm64" CODE_SIGNING_ALLOWED=NO build-for-testing` (D-FRX-23).
5. Renders: with `.tmp/frx-evidence/.enabled` present, `cf_swift.sh test ScreenRenderEvidenceTests`; open each PNG and check the copy and layout against C-02, C-04, C-06, C-07; record each file and what was checked in `PROGRESS.md`; send the PNGs to the owner.
6. Commit `FRX G1: gate`.
- **Pass when:** every command exits 0 and every M1 row of `ACCEPTANCE_MATRIX.md` is `pass-auto`; owner rows stay `todo-owner`.

---

# Milestone 2 — Duplicates (`feature/first-run-duplicates`)

## WP-10 — Branch and baseline (orchestrator)
`git switch -c feature/first-run-duplicates feature/first-run-trust`. Anchor refresh for M2 as in WP-00 step 6. `cf_swift.sh build`. Done when it exits 0.

## WP-11 — Core: review lane and free removal batch (safety-critical)
- **Owned paths:** `ChronoframeCore/DeduplicateReviewLane.swift` (new), `ChronoframeCore/FreeDedupeBatchPlanner.swift` (new), `Tests/ChronoframeAppCoreTests/ChronoframeCoreDeduplicateReviewLaneTests.swift` (new), `Tests/ChronoframeAppCoreTests/ChronoframeCoreFreeDedupeBatchPlannerTests.swift` (new). `DeduplicationPlanner.swift`, `DeduplicateExecutor.swift` and `DeduplicateModels.swift` are read-only.
- **Read for reference:** `DeduplicationPlanner.swift:25–325`; `DeduplicateModels.swift:196–379, :460–474, :559–591, :659–725`; `ClusterAnnotation.swift:5–8, :148–154`; `Tests/ChronoframeAppCoreTests/DeduplicationPlannerPropertyTests.swift` (fixture builders and the property style).
- **Contracts:** C-10, C-11. **Decisions:** D-FRX-05, D-FRX-11, D-FRX-15, D-FRX-24.
- **Acceptance:**
  - `ChronoframeCoreDeduplicateReviewLaneTests`: `testIneligibleClusterIsLookAtEach`, `testExactClusterWithEqualIdentitiesIsIdentical` (`// AGENTS-INVARIANT: 6`), `testExactClusterMissingAnIdentityFailsClosed`, `testExactClusterWithDifferingIdentitiesFailsClosed`, `testHighConfidenceNearDuplicateIsNearlyIdentical`, `testNonExactVideoClusterIsLookAtEach` (`// AGENTS-INVARIANT: 6`).
  - `ChronoframeCoreFreeDedupeBatchPlannerTests`: `testNilWhenWholePlanFits`, `testNilWhenLimitIsZero`, `testBatchNeverExceedsLimit`, `testIdenticalGroupsAreTakenFirst`, `testStopsAtFirstGroupThatDoesNotFit`, `testBatchPlanIsSubsetOfFullPlanWithSameIdentities` (`// AGENTS-INVARIANT: 17`), `testPairPartnerInLeftOutGroupKeepsBothHalves` (`// AGENTS-INVARIANT: 14`), `testSharedSidecarSurvivesWhenAnOwnerIsLeftOut` (`// AGENTS-INVARIANT: 14`), `testNoGroupIsEmptiedByTheBatch`, `testDeferredCountIsFullMinusBatch`, `testPairKeepOverridesArePreserved`, `testForcedKeepThatWouldUnskipAGroupStopsTheWalk` (group Y: y1 and y2 both Delete, y1 paired with z1; group Z: z1 Delete, z2 Keep; the full plan is {z1, y1}; with Z left out the planner would return {y2}, which is not in the full plan, so that candidate is rejected), `testPropertyRandomReviewsNeverExceedLimitOrLeaveTheFullPlan` (seeded, at least 200 cases).
- **Extra review:** after cf-reviewer approves, the orchestrator reads both new files in full and briefs one independent read-only reviewer (general-purpose agent, model opus) with the two files, C-10, C-11 and the planner, asking only: can the batch ever contain a deletion the full plan does not, split a pair or sidecar unit, or empty a group. Record both reviews in `PROGRESS.md`.
- **Done when:** both classes exit 0; `script/check_agents_invariants_have_tests.sh` exits 0.

## WP-12 — AppCore: store lanes, accept by lane, free batch plan
- **Owned paths:** `ChronoframeAppCore/Stores/DeduplicateSessionStore.swift` (the additions in C-12; existing code is edited only to trigger the `laneSummaries` recompute, to clear the free-batch memory in `prepareReviewedCommitPlan`/`discardPreparedCommitPlan`, and for the one `.complete` change C-12 names), `Tests/ChronoframeAppCoreTests/DeduplicateSessionStoreTests.swift`.
- **Read for reference:** `DeduplicateSessionStore.swift:40–75, :130–240, :395–545, :686–720, :775–781`; `UnlockPresentation.swift:15–153`; `DeduplicateEngine.swift:177–274`.
- **Contracts:** C-12. **Decisions:** D-FRX-05, D-FRX-15, D-FRX-25.
- **Acceptance:**
  - `DeduplicateSessionStoreTests`: `testLaneSummariesCountUnreviewedGroupsFilesAndBytes`, `testLaneSummariesUpdateAfterAccept`, `testAcceptIdenticalApprovesOnlyIdenticalGroups` (`// AGENTS-INVARIANT: 6`), `testAcceptNearlyIdenticalLeavesOtherLanesAlone`, `testAcceptLookAtEachDoesNothing`, `testAcceptInLaneSkipsReviewedGroups`, `testAcceptInLaneIsUndoable`, `testFullyMarkedClusterIDs`, `testFreeBatchOfferNilWhenPlanFits`, `testPrepareFreeBatchCommitPlanFreezesBatchPlan`, `testCommitAfterFreeBatchPassesOnlyBatchItemsToEngine`, `testPreparedCommitCountFollowsThePreparedPlan`, `testFreeBatchOfferIsCachedUntilDecisionsChange`, `testFreeBatchCommitKeepsSavedReviewForNextScan` (`// AGENTS-INVARIANT: 29`: after the commit and a rescan, a saved choice returns only for a file whose identity is unchanged, and nothing is pre-approved for commit), `testOrdinaryCommitStillRemovesSavedReview`.
- **Extra review:** the orchestrator reads the full diff of `DeduplicateSessionStore.swift` and confirms every changed line traces to C-12.
- **Done when:** the class exits 0; `script/check_agents_invariants_have_tests.sh` exits 0.

## WP-13 — App: three lanes, Quick Review scope, footer, free removal
- **Owned paths:** `ChronoframeApp/Views/Deduplicate/DeduplicateReviewLanes.swift`, `ChronoframeApp/Views/Deduplicate/DeduplicateView.swift` (lanes construction `:357–368`, footer `:510–782`, the Quick Review sheet `:745–752`, the title helpers `:1215–1246`, the commit-summary line; nothing else), `ChronoframeApp/Views/Deduplicate/RapidTriageView.swift`, `ChronoframeApp/App/Tips.swift` (`:17–18`), `ChronoframeApp/App/AppState.swift` (`requestUnlockForDuplicates`, `offeredFreeDedupeBatch`, `runOfferedFreeDedupeBatch`), `ChronoframeApp/Views/RootSplitView.swift` (the sheet's new arguments), `ChronoframeApp/Views/Purchase/UnlockSheet.swift` (the dedupe batch action), `ChronoframeAppCore/Services/UnlockPresentation.swift` (`runFreeDedupeBatch`, `offeredDedupeBatch`), `ChronoframeApp/App/AccessibilityIdentifiers.swift`, `ChronoframeApp/App/UITesting/UITestScenario.swift`, `ChronoframeApp/App/UITesting/UITestAppStateFactory.swift`, `ChronoframeApp/App/UITesting/UITestDoubles.swift`, `Tests/ChronoframeAppTests/DeduplicateReviewLanesTests.swift`, `Tests/ChronoframeAppTests/DeduplicateReviewViewsTests.swift`, `Tests/ChronoframeAppTests/DeduplicateStatusViewTests.swift`, `Tests/ChronoframeAppTests/AppStateTests.swift`, `Tests/ChronoframeAppTests/ScreenRenderEvidenceTests.swift`, `Tests/ChronoframeAppTests/UITestWindowFitTests.swift`, `Tests/ChronoframeAppCoreTests/UnlockPresentationTests.swift`, `Tests/ChronoframeAppCoreTests/UnlockSheetBatchOfferTests.swift`.
- **Read for reference:** `DeduplicateReviewLanes.swift` (whole file); `DeduplicateView.swift:340–370, :505–790, :1090–1250`; `RapidTriageView.swift:6–120, :210–309`; `UITestAppStateFactory.swift:167–199, :259–309, :606–653`; `UITestDoubles.swift:103–143`.
- **Contracts:** C-13, C-14. **Decisions:** D-FRX-04, D-FRX-05, D-FRX-11, D-FRX-12, D-FRX-14, D-FRX-19, D-FRX-20.
- **Acceptance:**
  - `DeduplicateReviewLanesTests`: `testIdenticalAndNearlyIdenticalCountsSumToSafe`, `testIdenticalSentenceCarriesFilesAndBytes`, `testRowsWithZeroGroupsAreOmitted`, `testCompactTextListsThreeLanes`; the existing tests in this file still pass unedited.
  - `DeduplicateReviewViewsTests`: `testQuickReviewScopeIsUnreviewedGroupsOfLane`, `testAcceptTheRestOnlyForNearlyIdenticalAfterFirstGroup`, `testFullyMarkedNoticeText`, `testFreeRemovalLineAndButtonTitles`, `testFooterAcceptCallsIdenticalLaneOnly`, `testConfirmationCountUsesPreparedPlan`.
  - `UnlockPresentationTests`: `testDedupeRefusalOffersFreeBatchAction`, `testNoDedupeBatchActionWithoutOffer`.
  - `DeduplicateStatusViewTests`: the three assertions C-13 names, changed as it says.
  - `AppStateTests`: `testRequestUnlockForDuplicatesPresentsDedupeRefusal`, `testOfferedFreeDedupeBatchOnlyForAllowanceSpentWithRemaining`, `testRunOfferedFreeDedupeBatchAsksForConfirmationOnly` (asserts the engine's `commit` was not called).
  - `ScreenRenderEvidenceTests`: `testRenderDeduplicateLanes`.
- **Done when:** the named classes exit 0; `script/check_no_raw_animations.sh` exits 0.

## WP-14 — Docs and strings for M2 (orchestrator)
As WP-06 with `strings/M2-app.json` and `M2-core.json`. Commit `FRX WP-14: strings and docs`.

## Gate G2 (orchestrator)
As G1 with: basenames `DeduplicateReviewLane FreeDedupeBatchPlanner`; `cf_swift.sh guards feature/first-run-trust`; renders checked against C-13; additionally `script/check_agents_invariants_have_tests.sh`. Commit `FRX G2: gate`.

---

# Milestone 3 — Guided first job (`feature/first-run-guided`)

## WP-20 — Branch and baseline (orchestrator)
`git switch -c feature/first-run-guided feature/first-run-duplicates`. Anchor refresh for M3. `cf_swift.sh build`. Done when it exits 0.

## WP-21 — Core and AppCore groundwork
- **Owned paths:** `ChronoframeCore/FolderSizeEstimator.swift` (new), `ChronoframeCore/CopyPlanBuilder.swift` (`dateHistogram(from:namingRules:)` `:270–296` only), `ChronoframeAppCore/Stores/PreferencesStore.swift` (`:196–197` only), `ChronoframeAppCore/Services/FolderAccessService.swift` (the new requirement, its protocol-extension default, the real implementation, `realHomeDirectoryURL`), `ChronoframeApp/App/UITesting/UITestAppStateFactory.swift` (explicit `.yyyyMMDD` for existing scenarios), `ChronoframeApp/App/UITesting/UITestDoubles.swift`, `Tests/ChronoframeAppCoreTests/ChronoframeCoreFolderSizeEstimatorTests.swift` (new), `Tests/ChronoframeAppCoreTests/PreferencesStoreTests.swift`, the existing test file that covers `CopyPlanBuilder.dateHistogram` and the one that covers `FolderAccessService.initialPanelDirectoryURL` (both named in the report).
- **Read for reference:** `CopyPlanBuilder.swift:262–325`; `PreferencesStore.swift:75–100, :190–275`; `FolderAccessService.swift:93–200`; `MediaDiscovery.swift` (the skip rules only).
- **Contracts:** C-20, C-21, C-22, C-25 (Core part). **Decisions:** D-FRX-06, D-FRX-20, D-FRX-24.
- **Acceptance:**
  - `ChronoframeCoreFolderSizeEstimatorTests`: `testCountsRegularFilesAndBytes`, `testSkipsSymlinksWithoutFollowing` (`// AGENTS-INVARIANT: 15`), `testSkipsHiddenFilesAndPackages`, `testNilForUnreadableRoot`, `testIncompleteWhenCancelled`, `testCreatesAndModifiesNothing` (`// AGENTS-INVARIANT: 1`).
  - Histogram: `testHistogramSamplesPreferNewFilesUpToTwelve`, `testHistogramCountsUnchangedBySampleRule`.
  - `PreferencesStoreTests`: `testFreshDefaultsUseYearMonth`, `testPriorUseWithoutStoredLayoutKeepsYearMonthDay`, `testStoredLayoutIsNeverChanged`, `testResolvedLayoutIsWrittenOnce`.
  - Folder access: `testOpeningAtExistingLocalFolderStartsThere`, `testOpeningAtMissingFolderFallsBack`, `testProtocolDefaultForwardsToStartingAt`, `testRealHomeDirectoryIsNotInsideAContainer`.
- **Done when:** the named classes exit 0.

## WP-22 — App: guided setup
- **Owned paths:** `ChronoframeApp/Views/Setup/GuidedSetupModel.swift` (new), `ChronoframeApp/Views/Setup/GuidedSetupView.swift` (new), `ChronoframeApp/Views/Setup/SetupView.swift` (the gate and the `didOnboard` binding only), `ChronoframeApp/App/AppState.swift` (`guidedSetupEligible`, `chooseSourceFolder(openingAt:)`), `ChronoframeApp/App/Coordinators/SetupCoordinator.swift` (`chooseSourceFolder(openingAt:)` only), `ChronoframeApp/App/UITesting/UITestScenario.swift`, `ChronoframeApp/App/UITesting/UITestAppStateFactory.swift`, `ChronoframeApp/App/AccessibilityIdentifiers.swift`, `Tests/ChronoframeAppTests/GuidedSetupModelTests.swift` (new), `Tests/ChronoframeAppTests/SetupCoordinatorTests.swift`, `Tests/ChronoframeAppTests/AppStateTests.swift`, `Tests/ChronoframeAppTests/ScreenRenderEvidenceTests.swift`, `Tests/ChronoframeAppTests/UITestWindowFitTests.swift`.
- **Read for reference:** `SetupView.swift:7–200`; `SetupSectionViews.swift:52–110, :233–260, :400–470`; `AppState.swift:178–260, :380–430, :456–470`; `SetupCoordinator.swift:210–230, :472–505`; `OnboardingCard.swift`; `Motion.swift:57–90`; `PhotosExportExecutor.swift:201–220`.
- **Contracts:** C-23. **Decisions:** D-FRX-08, D-FRX-16, D-FRX-17, D-FRX-19.
- **Acceptance:**
  - `GuidedSetupModelTests`: `testGateShowsOnlyForUntouchedEligibleState`, `testGateHiddenAfterOnboardOrAnyConfiguredPath`, `testGateHiddenWithHistoryOrProfiles`, `testSourceStepCopy`, `testDestinationStepCopyForFolderAndApplePhotos`, `testMeasureLineStates`, `testSpaceLineWarnsButNeverBlocks`, `testSpaceLineSaysEstimate`, `testStartingDirectoryForEachPlace`, `testCanContinueNeedsDestination`.
  - `SetupCoordinatorTests`: `testChooseSourceFolderOpeningAtSelectsThatFolder`, `testChooseSourceFolderCancelledChangesNothing`.
  - `AppStateTests`: `testGuidedSetupEligibleDefaultsTrue`, `testEveryExistingScenarioDisablesGuidedSetup`.
  - `ScreenRenderEvidenceTests`: `testRenderGuidedSource`, `testRenderGuidedDestination`.
- **Done when:** the named classes exit 0; `script/check_no_raw_animations.sh` and `script/check_detail_views_set_navigation_title.sh` exit 0.

## WP-23 — App: photos and the folder picture on the preview
- **Owned paths:** `ChronoframeApp/Views/Run/RunWorkspaceModel.swift` (the running-preview message only), `ChronoframeApp/Views/Run/RunTimelineView.swift`, `ChronoframeApp/Views/Run/LayoutPictureModel.swift` (new), `ChronoframeApp/Views/Run/RunLayoutPictureSection.swift` (new), `ChronoframeApp/Views/Run/RunSectionViews.swift` (the overview tab `:410–423` only), `ChronoframeApp/Views/Run/CurrentRunView.swift` (placing the section), `ChronoframeApp/App/AccessibilityIdentifiers.swift`, `Tests/ChronoframeAppTests/LayoutPictureModelTests.swift` (new), `Tests/ChronoframeAppTests/RunWorkspaceModelTests.swift`, `Tests/ChronoframeAppTests/RunTimelinePresentationTests.swift`, `Tests/ChronoframeAppTests/ScreenRenderEvidenceTests.swift`.
- **Read for reference:** `RunTimelineView.swift:16–135`; `InteractiveTimelineView.swift:11–110`; `FolderLayoutPresentation.swift` (whole file); `RunSectionViews.swift:396–456`; `DedupeThumbnailLoader.swift:11–90`.
- **Contracts:** C-24, C-25 (App part). **Decisions:** D-FRX-07, D-FRX-18, D-FRX-20.
- **Acceptance:**
  - `LayoutPictureModelTests`: `testCardsForThreeDateLayouts`, `testLinesUseNewFilesByMonthNewestFirst`, `testNoCardsWithoutMonthCounts`, `testFooterCounts`, `testSelectedCardMatchesPreference`, `testAtMostSixLines`.
  - `RunWorkspaceModelTests`: `testRunningPreviewMessageSaysOnlyReading`.
  - `RunTimelinePresentationTests`: `testDefaultSelectionIsNewestDatedBucket`, `testNoDefaultSelectionWithoutDatedBuckets`, `testSelectedBucketTitle`.
  - `ScreenRenderEvidenceTests`: `testRenderPreviewWithPhotosAndLayout`.
- **Done when:** the named classes exit 0; `script/check_no_raw_animations.sh` exits 0.

## WP-24 — Docs and strings for M3 (orchestrator)
As WP-06 with `strings/M3-app.json` and `M3-core.json`; set this plan's row in `docs/plan/next-half/README.md` to "built, not merged". Commit `FRX WP-24: strings and docs`.

## Gate G3 — final (orchestrator)
As G1 with: basename `FolderSizeEstimator`; `cf_swift.sh guards feature/first-run-duplicates`; renders checked against C-23 and C-25. Then, from `feature/first-run-guided`, run the whole of gate steps 2 and 3 once more against `origin/main` (`cf_swift.sh guards origin/main`) so the stack is known good as one change. Commit `FRX G3: final gate`.

## Owner handoff
Rows H-FRX-1 to H-FRX-8 in `EVIDENCE_LEDGER.md`. No agent marks them.
