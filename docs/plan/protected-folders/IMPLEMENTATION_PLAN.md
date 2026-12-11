# Protected folders, then keeper preference — implementation plan

Status: **plan approved 2026-12-06; ready to run once PR #315 is on `main`.** Prefix `PRF`. Branch `feature/protected-folders` from `origin/main` **after PR #315**. Read first: `docs/plan/next-half/AGENT_RULES.md`, `CONTRACTS.md`, `DECISIONS.md`. Repository root for every command and path: `/Users/nishithnand/Code/Chronoframe`, the normal checkout, no worktree.

## Run order
Stage 1: WP-00 → WP-01 → WP-02 → WP-03 → WP-04 → WP-05 → G1 → WP-06a → WP-06b → WP-07 → G2 → **HALT (gate for stage 2)**.
Stage 2 (starts only after the owner marks `BLOCKED.md` B-1 resolved and `DECISIONS.md` D-PRF-GATE reads open): WP-08 → WP-09 → WP-10 → WP-11 → G3.
One at a time (SwiftPM shares one build directory).

**For the shipped kickoff.** The kickoff's "final gate" for the first run is G2. WP-08 to WP-11 and G3 depend on open `BLOCKED.md` B-1, so the kickoff's stop rule ends the run after G2 and its final report lists B-1 as open with this plan's recommendation. The resume prompt continues from the first WP that is not done once B-1 is resolved. The kickoff text needs no change.

Every implementer WP: tests first with the exact names below, seen failing or not compiling before the change; `cf_swift.sh build` exit 0; `git diff --check` exit 0. Strings in AppCore go through `CoreL10n.text`; in App through `AppLocalization`, `PluralPhrases` or a `Text("…")` literal; nobody but the orchestrator edits `.xcstrings`, `AGENTS.md` or `CLAUDE.md`. Tests use temp directories only; never `/Volumes`, a NAS, Photos or the owner's folders. New App and AppCore files guard Core imports with `#if canImport(ChronoframeCore)`.

## Safety-critical work packages
WP-02 (planner), WP-04 (session store gates what plan is built and committed), WP-05 (engine guard) and, in stage 2, WP-09 (keeper selection feeds automatic deletion). For each: every changed line in the named safety-critical file must trace to a contract item; **the orchestrator reads the full diff of the file itself and records the review in `PROGRESS.md` before committing**; no rename, no clean-up, no adjacent tightening (root `CLAUDE.md` "Change discipline"). WP-01 and WP-03 are not safety-critical but their types feed these; the orchestrator reads the two new type files in full.

## Files the orchestrator reads in full
Before WP-01, once, for context (not agents): `DeduplicationPlanner.swift` (395 lines), `FreeDedupeBatchPlanner.swift`, and `DeduplicateExecutor.swift:40–140` (to confirm what the plan feeds; the file is never edited). After the named WP, in full, the final text of:

| File | When | Why |
|---|---|---|
| `DeduplicationProtection.swift` (new) | WP-01 | the matcher every layer shares; fail-closed behavior |
| `DeduplicationPlanner.swift` | WP-02, full file and full diff | the single plan source |
| `DeduplicateFolderRules.swift`, `DeduplicateFolderRulesStore.swift` (new) | WP-03 | `.unreadable` vs `.none`, resolver, validation |
| `DeduplicateSessionStore.swift` | WP-04, full diff plus lines `150–330`, `480–640`, `880–950` of the final file | every plan entry point and every Delete setter |
| `DeduplicateEngine.swift` | WP-05, the whole `commit(plan:configuration:)` method before and after | the guard must precede the authorizer call |
| `DuplicateClusterer.swift` | WP-09, lines `155–272` of the final file and the full diff | the comparator |

## Shared files this build touches (sequence the branches)
Other 2.1 plans run in parallel (`guardian-verify`, `batch-clock`, `shortcuts-actions` later). Expect these conflicts; each is resolved by re-applying this plan's additions to the other branch's version, never by taking a whole side.

| File | Edited by this plan | Also edited by | Notes |
|---|---|---|---|
| `ui/Sources/ChronoframeCore/DeduplicationPlanner.swift` | WP-02 | none known open | safety-critical |
| `ui/Sources/ChronoframeCore/DeduplicateModels.swift` | WP-01 (config field, plan count), WP-08 | none known open | additive |
| `ui/Sources/ChronoframeAppCore/Stores/DeduplicateSessionStore.swift` | WP-04 | none known open | safety-critical |
| `ui/Sources/ChronoframeAppCore/Services/DeduplicateEngine.swift` | WP-05 | none known open | safety-critical |
| `ui/Sources/ChronoframeAppCore/Stores/PreferencesStore.swift` | WP-03 (one signature) | any plan adding a preference | |
| `ui/Sources/ChronoframeApp/App/AppState.swift` | WP-03 (two call sites), WP-06a | guardian-verify, batch-clock, FAA, shortcuts | **hot**; small additive hunks |
| `ui/Sources/ChronoframeApp/Views/Deduplicate/DeduplicateView.swift`, `ClusterDetailPane.swift` | WP-03, WP-06a, WP-06b, WP-10 | none known open | |
| `ui/Sources/ChronoframeApp/App/AccessibilityIdentifiers.swift` | WP-06a, WP-06b | every UI plan | add ids and the `all` list entries |
| `ui/Sources/ChronoframeApp/Resources/Localizable.xcstrings`, `ui/Sources/ChronoframeAppCore/Resources/LocalizableCore.xcstrings` | G2, G3 (strings from `strings/*.json`) | every plan | re-run `add_translated_keys.py` after any merge; never take a whole side |
| `AGENTS.md` | G1 (INV-35, after INV-32), G3 (one sentence) | guardian-verify (INV-33) | same insertion point; keep both bullets |
| `CLAUDE.md` | G2 (on-disk and state sentence, `:145`) | find-and-account, guardian-verify | one sentence |
| `script/swift_meaningful_coverage.sh` | G1 (`MEANINGFUL_BASENAMES`) | guardian-verify, find-and-account | additive list entries |
| `docs/SAFETY_AND_RECOVERY.md`, `docs/TECHNICAL.md`, `docs/FAQ.md`, `docs/PRIVACY_POLICY.md` | WP-07, WP-11 | guardian-verify, find-and-account | new subsections |
| `docs/plan/release-2.1/PROGRESS.md` | G2, G3 (row 6 only) | every plan | tracker; orchestrator applies one row |
| `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreFreeDedupeBatchPlannerTests.swift`, `DeduplicateSessionStoreTests.swift` (read only), `PreferencesStoreTests.swift` | WP-02, WP-03 | none known open | one added test each |

---

## WP-00 — Branch and baseline (orchestrator)
Preconditions (stop and log `BLOCKED.md` B-2 if any fails): `git fetch origin main` exit 0; `git log origin/main --oneline --grep='#315'` prints one commit; `git status --short` shows no modified tracked files (untracked `docs/plan/` folders of other plans and `marketing/` are fine and are never staged).
1. `git switch -c feature/protected-folders origin/main` then `git branch --unset-upstream` if it was set, so nothing can be pushed by accident. This plan's untracked folder `docs/plan/protected-folders/` travels with the switch.
2. Re-check the quoted declarations in `CONTRACTS.md` "Facts": `git grep -n "DeduplicationPlanner.plan(" ui/Sources` lists exactly the 6 `plan` sites named in `CONTRACTS.md` "Facts" and `git grep -n "DeduplicationPlanner.suggestedDecisions(\|DeduplicationPlanner.automaticDecisions(" ui/Sources` the 2 preview sites; `git grep -n "makeDeduplicateConfiguration(" ui/Sources` lists exactly `PreferencesStore.swift`, `AppState.swift` (2), `DeduplicateView.swift`, `UITestAppStateFactory.swift`; `git grep -n "AGENTS-INVARIANT: 35" ui/Tests` and `git grep -n "INV-35" AGENTS.md` print nothing (id free). If any differs, log a `D-PRF-1NN` with the new lines; if an extra plan or builder site exists, add it to WP-02/WP-03 owned paths in this file first.
3. `cf_swift.sh build`, `cf_swift.sh suite`, `script/check_agents_invariants_have_tests.sh`, `cf_swift.sh guards origin/main`, `git diff --check`. Record each exit code and the suite's test-case count.
4. Commit the plan folder: `git add docs/plan/protected-folders/*.md` (explicit names) and commit `PRF WP-00: plan and baseline`.
- **Done when:** every command in step 3 exits 0 and the commit exists.

---

# Stage 1 — Protected folders

## WP-01 — Matcher, configuration field, plan count
- **Owned paths:** `ui/Sources/ChronoframeCore/DeduplicationProtection.swift` (new), `ui/Sources/ChronoframeCore/DeduplicateModels.swift` (`DeduplicateConfiguration.protectedFolders` and `protection`, `DeduplicationPlan.protectedKeptCount` and its init parameter; nothing else), `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreDeduplicationProtectionTests.swift` (new).
- **Read for reference:** `DeduplicateModels.swift:97–172, :659–725`; `DeduplicateReviewSnapshot.swift:95–133`; `DeduplicationPlanner.swift:273–294`.
- **Contracts:** C-01, C-03. **Decisions:** D-PRF-10, D-PRF-11, D-PRF-17.
- **Acceptance** (`ChronoframeCoreDeduplicationProtectionTests`; the `// AGENTS-INVARIANT: 35` tags go on the first four): `testFolderProtectsItsFilesAndNestedFolders`, `testSharedPrefixSiblingIsNotProtected`, `testDotDotCannotEscapeOrEnterAProtectedFolder`, `testNonAbsoluteOrEmptyEntryProtectsEverything`; `testMatchIgnoresCase`, `testMatchIgnoresUnicodeNormalizationForm`, `testTrailingSlashAndDotSegmentsAreStandardized`, `testEmptyProtectionContainsNothingAndIsEmpty`, `testMatcherNeverTouchesTheFilesystem` (paths that do not exist), `testConfigurationDefaultsToNoProtection`, `testFingerprintIgnoresProtectedFolders` (two configurations differing only in `protectedFolders` have equal `reviewFingerprint`), `testPlanProtectedKeptCountDefaultsToZero`.
- **Done when:** `cf_swift.sh test ChronoframeCoreDeduplicationProtectionTests` exit 0; `cf_swift.sh test DeduplicateTests` exit 0 (existing tests unchanged); build exit 0.

## WP-02 — Planner rules (**safety-critical**)
- **Owned paths:** `ui/Sources/ChronoframeCore/DeduplicationPlanner.swift`, `ui/Tests/ChronoframeAppCoreTests/DeduplicationPlannerProtectionTests.swift` (new), `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreFreeDedupeBatchPlannerTests.swift` (one added test).
- **Read for reference:** `DeduplicationPlanner.swift` in full; `DeduplicationPlannerGroupRailTests.swift:1–60` and `DeduplicationPlannerPartnerFanoutTests.swift:1–60` (candidate helpers and style); `FreeDedupeBatchPlanner.swift:20–110`; `DeduplicatePairDetector.swift:100–180`.
- **Contracts:** C-02, C-03, C-04. **Decisions:** D-PRF-03, D-PRF-10, D-PRF-16, D-PRF-19, D-PRF-20.
- **Acceptance** (`DeduplicationPlannerProtectionTests`, helpers copied from the rail tests; tags in brackets):
  - Never a target: `testProtectedMemberMarkedDeleteIsNeverInThePlan` [35], `testProtectedMemberInANestedSubfolderIsNeverInThePlan` [35], `testSiblingFolderWithASharedPrefixIsStillPlanned`, `testProtectedMemberIsNeverAFanoutPartner` [35, 14], `testPairUnitWithAProtectedHalfIsLeftWholeEvenAcrossFolders` [35] (hand-built candidates whose `pairedPath` lies in another directory), `testSidecarInAProtectedFolderIsNeverAnItem` [35], `testSidecarSharedWithAProtectedOwnerSurvives` [35], `testProtectedMemberInAnUnreviewedGroupIsStillNotPlanned`.
  - Exact groups: `testExactGroupWithAProtectedCopyRemovesOnlyTheUnprotectedCopies` [35], `testExactGroupWithTwoProtectedCopiesKeepsBoth` [35], `testExplicitKeepOnAnUnprotectedCopyBeatsTheProtectedKeeperRule`, `testProtectedKeeperRuleIgnoresTheSuggestedKeeper`, `testProtectedKeeperDoesNotAutoRemoveACopyThatOwnsAPartnerWhenTheProtectedCopyHasNone` [14], `testProtectedKeeperRemovesAPairedCopyWhenTheProtectedCopyHasItsOwnPartner` [14], `testProtectedKeeperNeverSelectsAnEditedVariant` [31], `testProtectedKeeperRuleAppliesToExactVideoGroups`.
  - Not exact: `testNearDuplicateGroupWithAProtectedMemberSelectsNothingAutomatically` [6, 35], `testMediumConfidenceGroupWithAProtectedMemberKeepsTheDefaults`.
  - Rail and counts: `testGroupWithAProtectedMemberIsNeverEmptiedAndNeverSkippedAsAllDelete` [32], `testAllMembersProtectedProducesNoItems`, `testProtectedKeptCountCountsRefusedDeletes`, `testProtectedKeptCountCountsAUnitMemberKeptBecauseItsPartnerIsProtected`, `testProtectedKeptCountIgnoresFilesThatWereKeepAnyway`, `testProtectedKeptCountIsZeroWithoutProtection`.
  - Previews equal plans: `testSuggestedDecisionsNeverMarkAProtectedPathDelete` [35], `testSuggestedDecisionsAndPlanAgreeForEveryFixture`, `testAutomaticDecisionsRespectProtection`.
  - Tripwire and baseline: `testSweepRemovesAProtectedItemAndItsWholeMutationUnit` [35] (calls `removingProtectedUnits` through `@testable`), `testSweepRemovesASidecarWhoseOwnerWasRemoved`, `testSweepLeavesAnUnprotectedPlanUntouched`, `testEmptyProtectionLeavesEveryPlanUnchanged` (fixtures from the rail and fan-out tests produce identical plans with `protectedFolders: []`), `testPlanIsDeterministicForTheSameInput`.
  - `ChronoframeCoreFreeDedupeBatchPlannerTests/testFreeBatchNeverContainsAProtectedPath` [35].
- **Every changed line in `DeduplicationPlanner.swift` must trace to C-02.** No renames, no clean-ups, no changes to the existing header comment except the one added paragraph for step 0.
- **Done when:** `cf_swift.sh test DeduplicationPlannerProtectionTests`, `DeduplicationPlannerGroupRailTests`, `DeduplicationPlannerPartnerFanoutTests`, `DeduplicationPlannerPropertyTests`, `DeduplicateTests`, `ChronoframeCoreFreeDedupeBatchPlannerTests`, `DeduplicateSessionStoreTests` exit 0; build exit 0; orchestrator diff review recorded in `PROGRESS.md`.

## WP-03 — Folder rules store, resolver, configuration builder
- **Owned paths:** `ui/Sources/ChronoframeAppCore/Services/DeduplicateFolderRules.swift` (new), `ui/Sources/ChronoframeAppCore/Services/DeduplicateFolderRulesStore.swift` (new), `ui/Sources/ChronoframeAppCore/Stores/PreferencesStore.swift` (`makeDeduplicateConfiguration` only), `ui/Sources/ChronoframeApp/App/AppState.swift` (the two `makeDeduplicateConfiguration` calls at `:854` and `:868`, passing `folderRules: .none`-shaped empty rules until WP-06a), `ui/Sources/ChronoframeApp/Views/Deduplicate/DeduplicateView.swift` (the call at `:1062`, same), `ui/Sources/ChronoframeApp/App/UITesting/UITestAppStateFactory.swift` (the call at `:301`, same), `ui/Tests/ChronoframeAppCoreTests/DeduplicateFolderRulesStoreTests.swift` (new), `ui/Tests/ChronoframeAppCoreTests/PreferencesStoreTests.swift` (one test).
- **Read for reference:** `DeduplicateReviewSnapshotStore.swift:1–110`; `DeduplicateReviewSnapshot.swift:95–104`; `MutationRecoveryCoordinator.swift:4–26`; `PreferencesStore.swift:225–250`; `DestinationMetadataFile.swift` only to confirm none of its helpers apply (this is app-side state, not a destination record, INV-26 does not apply).
- **Contracts:** C-05. **Decisions:** D-PRF-12, D-PRF-13, D-PRF-14, D-PRF-21.
- **Acceptance** (`DeduplicateFolderRulesStoreTests`; `[35]` on the first three): `testCorruptFileLoadsAsUnreadableNotNone` [35], `testNewerVersionLoadsAsUnreadable` [35], `testUnreadableResolvesToAProblemAndNoFolders` [35], `testMissingFileLoadsAsNone`, `testSaveAndLoadRoundTrip`, `testEmptyRulesRemoveTheFile`, `testFileLivesUnderTheDirectoryNeverInsideTheDedupeRoot`, `testFileNameUsesTheReviewFolderKey`, `testDefaultDirectoryIsTemporaryUnderXCTest`; `testRelativePathsResolveAgainstTheRoot`, `testRenamedRootStillResolvesTheSameRelativePaths`, `testMissingProtectedFolderIsStillListedAndReportedMissing` [35], `testInaccessibleProtectedFolderReportsUnavailableNotMissing` [35] (presence double), `testPreferredRelativePathsDefaultToEmptyAndDecodeWhenAbsent`; `testAddRefusesTheRoot`, `testAddRefusesAFolderOutsideTheRoot`, `testAddRefusesAFile`, `testAddRefusesASymbolicLink`, `testAddRefusesAFolderAlreadyCovered`, `testAddingAParentReplacesItsNestedEntries`, `testAddKeepsTheChosenSpellingOfTheRelativePath`, `testRelativePathsNeverContainDotComponents`; `PreferencesStoreTests/testMakeDeduplicateConfigurationCarriesTheResolvedFolders`.
- **Done when:** `cf_swift.sh test DeduplicateFolderRulesStoreTests`, `PreferencesStoreTests`, `DeduplicateReviewSnapshotStoreTests` exit 0; `cf_swift.sh build` exit 0 (it proves the four call sites compile only with the argument).

## WP-04 — Session store (**safety-critical**)
- **Owned paths:** `ui/Sources/ChronoframeAppCore/Stores/DeduplicateSessionStore.swift`, `ui/Tests/ChronoframeAppCoreTests/DeduplicateSessionStoreProtectionTests.swift` (new).
- **Read for reference:** `DeduplicateSessionStore.swift:52–120, :150–330, :387–410, :489–640, :676–690, :880–950`; `DeduplicateSessionStoreTests.swift` (builders, mock engine); `DeduplicateReviewPersistenceTests.swift` (saved-review fixtures).
- **Contracts:** C-06. **Decisions:** D-PRF-10, D-PRF-13, D-PRF-14, D-PRF-16, D-PRF-26.
- **Acceptance** (`DeduplicateSessionStoreProtectionTests`; every plan entry point has one test):
  - Entry points: `testCurrentDeletionPlanExcludesProtectedPaths` [35], `testReviewedDeletionPlanExcludesProtectedPaths` [35], `testPreparedCommitPlanExcludesProtectedPaths` [35], `testFreeBatchOfferExcludesProtectedPaths` [35], `testPreparedFreeBatchPlanExcludesProtectedPaths` [35], `testLaneSummariesCountOnlyUnprotectedFiles` [35], `testAcceptSuggestionsNeverMarksAProtectedPathDelete` [35].
  - Setters: `testSetDecisionDeleteOnAProtectedPathIsIgnored` [35] (no undo entry, no save scheduled), `testDeleteAllInClusterKeepsProtectedMembers` [35], `testKeepAllStillWorksOnProtectedMembers`.
  - Changing protection: `testApplyingFolderRulesAfterAScanChangesThePlanWithoutARescan` [35], `testApplyingFolderRulesReconcilesSavedDeleteChoicesToKeep` [35], `testRestoredDeleteOnANewlyProtectedPathIsReconciledToKeep` [29, 35] (INV-29: restore builds no plan), `testReconcileIsOneUndoStep`, `testRemovingProtectionRestoresTheUnprotectedPlan`.
  - Fail closed: `testUnreadableListEmptiesEveryPlanAndRefusesCommit` [35], `testMissingProtectedFolderEmptiesEveryPlanAndRefusesCommit` [35], `testBlockClearsWhenTheProblemIsResolved`, `testCommitReviewedWithABlockStartsNoCommit` [35] (mock engine records zero `commit` calls), `testRulesChangeDuringACommitDoesNotAlterTheRunningCommit`.
  - Keeper star: `testIsSuggestedKeeperIsTheProtectedMemberOfAnExactGroupWithOne`, `testIsSuggestedKeeperFollowsTheClustererOtherwise`.
- **Every changed line in the store must trace to C-06.**
- **Done when:** `cf_swift.sh test DeduplicateSessionStoreProtectionTests`, `DeduplicateSessionStoreTests`, `DeduplicateReviewPersistenceTests`, `DeduplicateTests` exit 0; `script/check_no_await_in_xctassert.sh` exit 0; build exit 0; orchestrator diff review recorded.

## WP-05 — Engine guard (**safety-critical**)
- **Owned paths:** `ui/Sources/ChronoframeAppCore/Services/DeduplicateEngine.swift` (the `commit` method and the new error type), `ui/Sources/ChronoframeAppCore/Support/UserFacingErrorMessage.swift` (one case), `ui/Tests/ChronoframeAppCoreTests/DeduplicateEngineProtectionTests.swift` (new), `ui/Tests/ChronoframeAppCoreTests/UserFacingErrorMessageTests.swift` (one test).
- **Read for reference:** `DeduplicateEngine.swift:150–300` (the whole `commit`); `DeduplicateEngineTrialGateTests.swift` and `DeduplicateEngineNetworkRefusalTests.swift` (how a commit is driven with a fake authorizer and executor).
- **Contracts:** C-07. **Decisions:** D-PRF-15, D-PRF-28.
- **Acceptance** (`DeduplicateEngineProtectionTests`): `testCommitRefusesAPlanNamingAProtectedPathBeforeReservingAnything` [35] (authorizer double sees zero calls; executor double sees zero calls), `testRefusalHoldsNoLockAndWritesNoReceipt` [35], `testCommitUsesTheConfigurationItWasStartedWith` [35], `testCommitProceedsWhenNoItemIsProtected`, `testGuardRunsBeforeTheNASAndAuthorizerChecks` (order pinned), `testRefusalCountsItemsButNeverNamesPaths`; `UserFacingErrorMessageTests/testProtectionRefusalIsPlainAndSaysNothingWasMoved`.
- **`DeduplicateExecutor.swift` is not edited**; the reviewer confirms with `git diff --stat`.
- **Done when:** `cf_swift.sh test DeduplicateEngineProtectionTests`, `DeduplicateEngineTrialGateTests`, `DeduplicateEngineNetworkRefusalTests`, `UserFacingErrorMessageTests` exit 0; build exit 0; orchestrator diff review recorded.

## Gate G1 — Invariant and coverage (orchestrator)
1. Append INV-PRF-A (C-10) to `AGENTS.md` after the last existing invariant, written as **INV-35** (C-10 "Working id"; stage-2 sentence not yet). 2. Add `DeduplicationProtection` and `DeduplicateFolderRulesStore` (the file-store and resolver file) to `MEANINGFUL_BASENAMES` in `script/swift_meaningful_coverage.sh`. 3. `script/check_agents_invariants_have_tests.sh` (35 tagged in 4 test files), `cf_swift.sh suite`, `cf_swift.sh coverage`, `cf_swift.sh guards origin/main`, `git diff --check`. 4. Commit `PRF G1: INV-35 and coverage scope`. Pass when all exit 0.

## WP-06a — Card, `AppState` wiring, blocked-commit line
- **Owned paths:** `ui/Sources/ChronoframeApp/Views/Deduplicate/ProtectedFoldersCard.swift` (new), `ui/Sources/ChronoframeApp/Views/Deduplicate/ProtectedFoldersCopy.swift` (new, pure copy and plural helpers), `ui/Sources/ChronoframeApp/Views/Deduplicate/DeduplicateView.swift` (card placement in the idle layout; the blocked-commit line and disabled commit buttons), `ui/Sources/ChronoframeApp/App/AppState.swift` (C-08 only), `ui/Sources/ChronoframeApp/App/AccessibilityIdentifiers.swift` (card ids and `all` entries), `ui/Sources/ChronoframeApp/Views/PluralPhrases.swift` (new phrases only), `ui/Tests/ChronoframeAppTests/ProtectedFoldersCopyTests.swift` (new), `ui/Tests/ChronoframeAppTests/ProtectedFoldersCardModelTests.swift` (new), `ui/Tests/ChronoframeAppTests/AppStateTests.swift`, `ui/Tests/ChronoframeAppTests/AccessibilityTests.swift`.
- **Read for reference:** `DeduplicateView.swift:200–360, :500–560, :1050–1070`; `AppState.swift:721–780, :817–880`; `WatchedSourcesView.swift` (the Add Folder panel pattern; reuse its helper if it has one); `PluralPhrases.swift:180–200`; `AccessibilityIdentifiers.swift:90–110, :230–240`.
- **Contracts:** C-08, C-09 (card, blocked line, strings). **Decisions:** D-PRF-04, D-PRF-14, D-PRF-26, D-PRF-28.
- **Acceptance:** `ProtectedFoldersCopyTests/testKeptNoteUsesCompleteSingularAndPluralPhrases`, `testEveryRefusalHasPlainCopy`, `testMissingAndUnavailableCopyDifferAndSayNothingWasChanged`, `testNoStringSaysSafeToDeleteOrPromisesMoreThanTheTrash`; `ProtectedFoldersCardModelTests/testAddFolderOutsideTheRootShowsTheOutsideRootMessage`, `testAddingAndRemovingUpdatesRulesStoreAndSessionStore`, `testRemoveIsOnlyOfferedWhenIdle`, `testUnreadableListOffersStartANewListNotRows`, `testStartANewListRemovesTheFileAfterConfirmation`; `AppStateTests/testScanConfigurationCarriesResolvedProtectedFolders` [35], `testCommitConfigurationCarriesResolvedProtectedFolders` [35], `testCommitIsRefusedWhileTheProtectionBlockIsSet` [35], `testRulesAreRefreshedWhenTheDedupeFolderChanges`, `testAddingAFolderDuringReviewAppliesWithoutARescan`; existing `AccessibilityTests` pass with the new identifiers.
- **Done when:** `cf_swift.sh test` for `ProtectedFoldersCopyTests`, `ProtectedFoldersCardModelTests`, `AppStateTests`, `AccessibilityTests`, `DeduplicateReviewViewsTests` exit 0; `script/check_no_raw_animations.sh`, `script/check_detail_views_set_navigation_title.sh`, `script/check_app_layer_changes_have_tests.sh origin/main` exit 0; build exit 0.

## WP-06b — Review surfaces: lock, disabled Delete, shortcut, footer line
- **Owned paths:** `ui/Sources/ChronoframeApp/Views/Deduplicate/ClusterDetailPane.swift`, `ui/Sources/ChronoframeApp/Views/Deduplicate/ClusterListPane.swift` and `RapidTriageView.swift` (only if they set a decision without the store guard; list the change), `ui/Sources/ChronoframeApp/Views/Deduplicate/DedupeDecisionGlyph.swift` (lock glyph), `ui/Sources/ChronoframeApp/Views/Deduplicate/DeduplicateAccessibilityText.swift`, `ui/Sources/ChronoframeApp/Views/Deduplicate/DeduplicateView.swift` (footer line only), `ui/Sources/ChronoframeApp/App/AccessibilityIdentifiers.swift` (row ids), `ui/Tests/ChronoframeAppTests/DeduplicateProtectedReviewTests.swift` (new), `ui/Tests/ChronoframeAppTests/DeduplicateAccessibilityTextTests.swift`, `ui/Tests/ChronoframeAppTests/DedupeDecisionGlyphTests.swift`, `ui/Tests/ChronoframeAppTests/AccessibilityTests.swift`.
- **Read for reference:** `ClusterDetailPane.swift:590–700, :840–850`; `DeduplicateView.swift:518–560`; `DeduplicateEditedVersionsFooterTests.swift` (the pattern to copy); `DedupeDecisionGlyph.swift`; `RapidTriageView.swift` (every `setDecision` call).
- **Contracts:** C-09 (rows, shortcut, footer). **Decisions:** D-PRF-04, D-PRF-16, D-PRF-20.
- **Acceptance** (`DeduplicateProtectedReviewTests`): `testProtectedMemberShowsTheLockAndTheDeleteChoiceIsDisabled` [35], `testProtectedMemberReadsKeepEvenWithASavedDelete` [35], `testContextMenuHasNoDeleteForAProtectedMember`, `testRapidTriageDeleteOnAProtectedMemberDoesNothing` [35], `testProtectThisFolderTargetsTheParentFolderInsideTheRoot`, `testProtectThisFolderIsHiddenForAFileDirectlyInTheRoot`, `testFooterShowsTheKeptNoteOnlyWhenTheCountIsNotZero` [35], `testFooterNoteSitsBesideTheEditedVersionsLine`, `testSuggestedStarSitsOnTheProtectedMemberOfAnExactGroup`; `DeduplicateAccessibilityTextTests/testProtectedMemberLabelNamesTheProtectedFolderAndKeep`; `DedupeDecisionGlyphTests/testLockGlyphForProtected`.
- **Done when:** `cf_swift.sh test` for `DeduplicateProtectedReviewTests`, `DeduplicateAccessibilityTextTests`, `DedupeDecisionGlyphTests`, `AccessibilityTests`, `DeduplicateEditedVersionsFooterTests` exit 0; the three UI guards of WP-06a exit 0; build exit 0.

## WP-07 — Documentation and strings (stage 1)
- **Owned paths:** `docs/SAFETY_AND_RECOVERY.md`, `docs/TECHNICAL.md`, `docs/FAQ.md`, `docs/PRIVACY_POLICY.md` (one local-data sentence), `README.md` (only if Deduplicate features are listed), `docs/plan/protected-folders/strings/app.json` (new), `docs/plan/protected-folders/strings/core.json` (new).
- **Contract:** C-11. **Decisions:** D-PRF-18, D-PRF-28.
- **Task:** list every new user-facing string added by WP-03, WP-05, WP-06a and WP-06b (read `git diff origin/main -- ui/Sources`) with a German translation each, in the two JSON files; placeholders identical in key and translation; reuse of shipped keys is not duplicated. Update the docs, changing only affected sections: the guarantee, the fail-closed cases, "Deduplicate only", the stored file, what the free allowance does (nothing).
- **Done when:** `git diff --check` exit 0; both JSON files parse; the reviewer confirms each doc claim against the code and each key against a source literal.

## Gate G2 — Stage 1 final (orchestrator)
1. Apply strings: `python3 docs/plan/first-run-experience/bin/add_translated_keys.py ui/Sources/ChronoframeApp/Resources/Localizable.xcstrings docs/plan/protected-folders/strings/app.json` and the same for `ui/Sources/ChronoframeAppCore/Resources/LocalizableCore.xcstrings` with `core.json`. Add the `dedupe_folder_rules/` state and INV-35 to root `CLAUDE.md` (`:145`).
2. `cf_swift.sh suite`, `cf_swift.sh coverage`, `script/check_agents_invariants_have_tests.sh`, `cf_swift.sh guards origin/main`, `cf_swift.sh xcode`, `git diff --check`.
3. German: the `SWIFT_EMIT_LOC_STRINGS=YES` build and `script/check_german_localization.py --baseline-ref origin/main --stringsdata-directory …` exactly as in root `CLAUDE.md`.
4. App smoke: **skipped by owner decision (D-PRF-31); make no app-control request.** Record "not verified in the app". (Original text, not run: temp library with a protected folder holding one photo and an identical copy outside it, plus a RAW+JPEG pair; add the protected folder; scan; confirm the protected row shows the lock and the outside copy is the Delete; screenshot `docs/plan/protected-folders/evidence/protected-card.png` and `evidence/protected-review.png`. Leave it to H-PRF-1 to H-PRF-3.)
5. Set the tracker row 6 in `docs/plan/release-2.1/PROGRESS.md` to `built (stage 1)` with one note line. Commit `PRF G2: stage 1 strings, gate and evidence`.
- **Pass when:** every command exits 0; INV-35 tagged in 4 or more test files; owner rows stay `todo-hardware`.
- **Then HALT.** Write the final report. B-1 (stage 2 gate) is open by design; the report names it, lists H-PRF-1 to H-PRF-7 with their commands, and says what the owner changes to open stage 2 (`BLOCKED.md` B-1 to resolved, `DECISIONS.md` D-PRF-GATE to open). The orchestrator does not start WP-08.

---

# Stage 2 — Keeper preference (gated)

Preconditions the orchestrator checks first: `BLOCKED.md` B-1 reads resolved and `DECISIONS.md` D-PRF-GATE reads open with a date; otherwise stop. Re-run `cf_swift.sh build` and `cf_swift.sh suite` and record them as the stage 2 baseline (the owner may have merged stage 1 and rebased).

## WP-08 — Preference model, rules and configuration
- **Owned paths:** `ui/Sources/ChronoframeCore/DeduplicationProtection.swift` (`DeduplicationPreference` only), `ui/Sources/ChronoframeCore/DeduplicateModels.swift` (`preferredFolders`, `preference`), `ui/Sources/ChronoframeCore/DeduplicateReviewSnapshot.swift` (`reviewFingerprint` appends the preferred list), `ui/Sources/ChronoframeAppCore/Services/DeduplicateFolderRules.swift` and `DeduplicateFolderRulesStore.swift` (preferred operations and resolution), `ui/Sources/ChronoframeAppCore/Stores/PreferencesStore.swift` (the same builder: sets `preferredFolders`), `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreDeduplicationProtectionTests.swift`, `ChronoframeCoreDeduplicateReviewSnapshotTests.swift`, `DeduplicateFolderRulesStoreTests.swift`, `PreferencesStoreTests.swift`.
- **Contracts:** C-12. **Decisions:** D-PRF-17, D-PRF-23, D-PRF-24, D-PRF-25.
- **Acceptance:** `testPreferenceMatchesLikeTheProtectionMatcher`, `testPreferenceIgnoresAnUninterpretableEntry`, `testEmptyPreferenceIsNone`; `ChronoframeCoreDeduplicateReviewSnapshotTests/testFingerprintChangesWithPreferredFolders`, `testFingerprintOrderOfShippedFieldsIsUnchanged` (a pinned hash of a fixed configuration with no preferred folders equals the value before this plan), `testFingerprintStillIgnoresProtectedFolders`; `DeduplicateFolderRulesStoreTests/testPreferredFoldersRoundTrip`, `testPreferredFolderMayOverlapAProtectedFolder`, `testMissingPreferredFolderIsSkippedNotBlocking`, `testFileWithoutPreferredKeyDecodesAsEmpty`, `testAddPreferredFolderUsesTheSameRefusals`; `PreferencesStoreTests/testMakeDeduplicateConfigurationCarriesPreferredFolders`.
- **Done when:** those classes plus `ChronoframeCoreDeduplicationProtectionTests` exit 0; `DeduplicateReviewPersistenceTests` exit 0; build exit 0.

## WP-09 — Comparator (**safety-critical**)
- **Owned paths:** `ui/Sources/ChronoframeCore/DuplicateClusterer.swift`, `ui/Sources/ChronoframeCore/DeduplicateScanner.swift` (the one `exactDuplicateClusters` call at `:~398`), `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreKeeperPreferenceTests.swift` (new), `ui/Tests/ChronoframeAppCoreTests/DeduplicateScannerTests.swift` (one test).
- **Read for reference:** `DuplicateClusterer.swift:150–272`; `DeduplicateScanner.swift:375–445`; `VideoPerceptualMatcher.swift:250–330`; `ClusterAnnotator.swift:70–130`; `DeduplicationPlannerPartnerFanoutTests.swift` (INV-14 tests that must stay green).
- **Contracts:** C-13. **Decisions:** D-PRF-05, D-PRF-24.
- **Acceptance** (`ChronoframeCoreKeeperPreferenceTests`):
  - Golden: `testEmptyPreferenceKeepsTheShippedPhotoOrder` (table of 12 fixtures from `DeduplicateTests`, expected ids recorded from the pre-change comparator), `testEmptyPreferenceKeepsTheShippedVideoOrder`, `testNearAndBurstClustersIgnorePreference` [6].
  - Behavior: `testPreferredFolderCopyIsTheSuggestedKeeperOfAnExactGroup`, `testPreferenceBeatsQualityNoiseInAByteIdenticalGroup`, `testPartnerRuleStillOutranksPreference` [14], `testLoneCopyIsStillTheOneRemovedWhenOnlyTheOtherCopyHasAPartner` [14], `testTwoPreferredCopiesFallBackToTheShippedChain`, `testNoPreferredCopyFallsBackToTheShippedChain`, `testExactVideoGroupHonorsPreferenceAfterFolderPriority`, `testPerceptualVideoClusterIgnoresPreference` [6], `testSuggestedKeeperIsStillExactlyOneId`, `testBytesIfPrunedFollowsThePreferredKeeper`.
  - Plan integration: `testPlanKeepsThePreferredCopyAndSelectsTheOthers` (through `DeduplicationPlanner.plan`), `testExplicitDecisionAndProtectionBeatPreference` [35], `testPreferenceDoesNotChangeAnUnprotectedNonExactPlan`.
  - `DeduplicateScannerTests/testExactClustersFromAScanFollowTheConfiguredPreference`.
- **Every changed line in `DuplicateClusterer.swift` must trace to C-13.**
- **Done when:** `cf_swift.sh test ChronoframeCoreKeeperPreferenceTests`, `DeduplicateTests`, `DeduplicateVideoTests`, `DeduplicateVideoPerceptualScannerTests`, `DeduplicationPlannerPartnerFanoutTests`, `DeduplicateScannerTests`, `DeduplicateScannerExtraTests` exit 0; build exit 0; orchestrator diff review recorded.

## WP-10 — Keeper reason and the Preferred Folders section
- **Owned paths:** `ui/Sources/ChronoframeCore/ClusterAnnotation.swift` (the `KeeperFactor` case), `ui/Sources/ChronoframeCore/ClusterAnnotator.swift` (`buildKeeperReason` only), `ui/Sources/ChronoframeApp/Views/Deduplicate/ProtectedFoldersCard.swift` (second section; keep the file name, the card is "Folders"), `ui/Sources/ChronoframeApp/Views/Deduplicate/ProtectedFoldersCopy.swift`, `ui/Sources/ChronoframeApp/Views/Deduplicate/MatchReasonFormatter.swift` (where `KeeperFactor` is rendered), `ui/Sources/ChronoframeApp/App/AppState.swift` (add and remove preferred), `ui/Sources/ChronoframeApp/App/AccessibilityIdentifiers.swift`, `ui/Tests/ChronoframeAppCoreTests/DeduplicateTests.swift` (one annotator test), `ui/Tests/ChronoframeAppTests/MatchReasonFormatterBranchTests.swift`, `ui/Tests/ChronoframeAppTests/ProtectedFoldersCopyTests.swift`, `ProtectedFoldersCardModelTests.swift`, `AppStateTests.swift`, `AccessibilityTests.swift`.
- **Contracts:** C-14. **Decisions:** D-PRF-25, D-PRF-26.
- **Acceptance:** `testKeeperReasonNamesAPreferredFolderOnlyWhenTheKeeperIsPreferredAndAnotherMemberIsNot`, `MatchReasonFormatterBranchTests/testPreferredFolderFactorHasPlainCopy`, `testPreferredRowsAreEditableOnlyWhenIdle`, `testPreferredCopyExplainsItAppliesFromTheNextScan`, `testScanConfigurationCarriesPreferredFolders`, `testChangingPreferenceDoesNotReRankAnOpenReview`, `testPreferredSectionNeverBlocksCommit`.
- **Done when:** those classes exit 0; UI guards of WP-06a exit 0; build exit 0.

## WP-11 — Documentation and strings (stage 2)
- **Owned paths:** the WP-07 docs, `docs/plan/protected-folders/strings/app.json` (additions only).
- **Contract:** C-15. **Task:** the "Keeper preference" subsection and FAQ entry (exact copies only; after the RAW and Live Photo rule; never overrides protection or a decision; applies from the next scan), German for the three new strings. **Done when:** `git diff --check` exit 0; JSON parses; reviewer confirms each claim.

## Gate G3 — Stage 2 final (orchestrator)
Apply the new strings with `add_translated_keys.py`; add the stage-2 sentence to INV-35 in `AGENTS.md` (C-10); then every G2 command again (suite, coverage, invariants, guards against `origin/main`, Xcode build, German check, `git diff --check`) and the app smoke for preference if the app can be driven (`evidence/preferred-keeper.png`). Set tracker row 6 to `built`. Commit `PRF G3: stage 2 gate`. **Pass when:** every command exits 0.

## Owner handoff (todo-hardware)
H-PRF-1 to H-PRF-9 in `EVIDENCE_LEDGER.md`. Stage 1 rows are H-PRF-1 to H-PRF-7.
