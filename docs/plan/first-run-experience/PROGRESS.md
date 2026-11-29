# First-run experience — progress

Status: in progress. M1 gate G1 passed 2026-11-28; M2 next.

Prefix `FRX`. Status values: todo, in-progress, review, done, blocked. "Compiled", "Tested" and "Rendered" are recorded separately; "Verified in the running app" is never claimed here (owner rows).

## Baseline
- Branch `feature/first-run-trust` cut from `origin/main` 3ca134a (#299 merged; `git show origin/main:AGENTS.md | grep -c "INV-31"` printed 1).
- M1 anchor refresh (Explore, haiku, 2026-11-28): every fact 1–16 still true. Moved: fact 13 `FolderStructure.default` is at `EngineDomainModels.swift:332` (cited :325). Notes: the `"audit_receipt_"` literal is `auditReceiptPrefix` at `EngineDomainModels.swift:321` (stem helper still `TransferExecutor.swift:1425`); `"Unknown_Date"` is `namingRules.unknownDateDirectoryName` at `EngineDomainModels.swift:359`; `acceptAllHighConfidence()` is at `DeduplicateView.swift:717`. All WP-01 to WP-05 ranges resolve. CONTRACTS not edited.
- Baseline on aa56f84: `cf_swift.sh build` exit 0; `cf_swift.sh suite` exit 0, 2513 test cases passed, 0 failed, 1 skipped.
- M2: branch `feature/first-run-duplicates` cut from `feature/first-run-trust` f461bfe. `cf_swift.sh build` exit 0. M2 anchor refresh (Explore, haiku): facts 9–12 still true. Moved: the `UnlockSheetAction` switch in `UnlockSheet.swift` is at :143–175 (cited ~133–165); in `UITestAppStateFactory.swift` the dedupe fixture is `sampleDeduplicateClusters()` at :728–785 (cited :606–653) and the dedupe scenario wiring is :192–224 (cited :167–199). `lastScanConfiguration` is at `DeduplicateSessionStore.swift:87`, outside WP-12's reference range. Callers: `acceptAllSuggestions()` at `DeduplicateView.swift:366` and `:761`; `acceptAllHighConfidence()` at `:717`. For G2 step 4: UI tests use identifiers `dedupeCommitButton`, `dedupeAcceptAllSuggestionsButton`, `dedupeCommitFooter`, the confirm button matched by "Move to Trash" (:1177), `staticTexts["96 of 100 duplicates left"]` (:1223), and A11yBaseline `deduplicateReviewWide`/`Compact` "0 groups reviewed · 12 still suggested".

## Work packages
| WP | Title | Status | Compiled | Tested | Reviewer | Commit | Notes |
|---|---|---|---|---|---|---|---|
| WP-00 | Branch, plan folder, baseline | done | build exit 0 | suite exit 0 (2513 passed) | n/a | a09eca6, aa56f84 | INV-31 on main: 1 |
| WP-01 | Render evidence harness | done | build exit 0 | `test ScreenRenderEvidenceTests` exit 0 (3 skipped without marker; 3 run, 3 PNGs with marker) | approve (round 1) | fb09f36 | rendered: harness produces non-blank PNGs; D-FRX-101 |
| WP-02 | Core: accounting, free month, model fields | done | build exit 0 | RunAccounting 8, FreeMonthBatchPlanner 14, FreeTestBatchPlanner 19 tests, all exit 0 | approve (round 1) | 682f714 | orchestrator read the FreeTestBatchPlanner.swift and RunModels.swift diffs: additions only; D-FRX-102 |
| WP-03 | AppCore: engine, offer, unlock presentation | done | build exit 0 | TrialRemaining 4, FreeMonthBatchOffer 11, UnlockPresentation 19, UnlockSheetBatchOffer 14, FreeTestBatchOffer 9, FreeTestBatchRun 4, SwiftOrganizerEngineIntegration 43 tests, all exit 0 | approve (round 1) | c1dee6f | orchestrator read the full SwiftOrganizerEngine.swift and TrialAuthorizer.swift diffs: every changed line traces to C-03/C-06; the month-request branch throws before `plan.reduced(to:)`, so it reaches neither `authorizeTransfer` nor the job queue; D-FRX-103, D-FRX-104 |
| WP-04 | App: preview free limit and free month | done | build exit 0 | RunWorkspaceModel 26, AppState 44, UnlockSheetLayout 2, UITestWindowFit 8 tests exit 0; ScreenRenderEvidence exit 0 (4 skipped without marker) | approve (round 1) | 5a0dc9d | rendered: `m1-preview-over-allowance.png` shows the C-07 line, `Copy October 2026 Free…`, `Choose Another Month`, `Unlock to Copy Everything`, no Start Copying; D-FRX-105 |
| WP-05 | App: accounted-for line, Undo, add folder | done | build exit 0 | RunAccountingText 9, RunWorkspaceModel 29, AppState 49, RunOutcomeAccuracy 14, Accessibility 8 tests exit 0 | approve (round 1) | 44ce018 | orchestrator read the AppState.swift and CurrentRunView.swift diffs: Undo is `revertHistoryEntry` unchanged, no new deletion path (INV-8 test tagged); rendered: `m1-copy-complete.png` shows the balanced line, `Undo This Copy…`, `Add Another Folder`; D-FRX-106 |
| WP-06 | Docs and strings, M1 | done | build exit 0 | n/a (strings and docs; checked at G1) | German: changes required → 3 fixes applied; docs: changes required (round 1) → approve (round 2) | 1268aaf | 38 App keys + 9 Core keys added; D-FRX-107 |
| G1 | Gate, M1 | done | build exit 0; xcode exit 0; build-for-testing exit 0 | suite exit 0 (2601 passed, 0 failed); coverage exit 0 (96.16%) | n/a | f461bfe | guards origin/main exit 0 (14 of 14); German check exit 0; 4 renders checked |
| WP-10 | Branch and baseline, M2 | done | build exit 0 | n/a | n/a | (WP-10 commit) | anchors recorded under Baseline |
| WP-11 | Core: review lane, free removal batch | in-progress | | | | | safety-critical; extra opus review |
| WP-12 | AppCore: store lanes, accept by lane, batch plan | todo | | | | | orchestrator reads the full diff |
| WP-13 | App: three lanes, Quick Review, footer, free removal | todo | | | | | |
| WP-14 | Docs and strings, M2 | todo | | | | | |
| G2 | Gate, M2 | todo | | | n/a | | |
| WP-20 | Branch and baseline, M3 | todo | | | n/a | | lists FolderAccessServicing conformers |
| WP-21 | Core and AppCore groundwork | todo | | | | | |
| WP-22 | App: guided setup | todo | | | | | |
| WP-23 | App: photos and folder picture on the preview | todo | | | | | |
| WP-24 | Docs and strings, M3 | todo | | | | | |
| G3 | Final gate | todo | | | n/a | | |

## Existing assertions changed (D-FRX-20)
| WP | Test file:line | Old expectation | New expectation | Contract |
|---|---|---|---|---|
| WP-05 | ui/Sources/ChronoframeApp/App/UITesting/UITestAppStateFactory.swift (`copyCompleteEngine`, fixture value, no test assertion) | discoveredCount 4_300 | discoveredCount 4_263 | C-08 |
| WP-05 | ui/Sources/ChronoframeApp/App/UITesting/UITestAppStateFactory.swift (`previewReviewEngine`, fixture value, no test assertion) | discoveredCount 84 | discoveredCount 72 | C-08 |
| G1 | ui/Xcode/UITests/ChronoframeUITests.swift:545, :547 | "discovered: 84, planned: 42, …" | "discovered: 72, planned: 42, …" | C-08, D-FRX-23 |
| G1 | ui/Xcode/UITests/A11yBaseline.json:48, :50 | "84, FOUND" | "72, FOUND" | C-08, D-FRX-23 |

## Renders checked
| Gate | File | Checked against | Result |
|---|---|---|---|
| G1 | .tmp/frx-evidence/m1-preview-over-allowance.png | C-07 | matches: "You can copy 500 files free. This plan has 18,412. The newest month that fits is October 2026: 212 files."; buttons `Copy October 2026 Free…`, `Choose Another Month`, `Unlock to Copy Everything`; no Start Copying |
| G1 | .tmp/frx-evidence/m1-copy-complete.png | C-02, C-04 | matches: "All 4,263 photos and videos Chronoframe found are accounted for: 4,200 copied, 63 already in your library."; `Undo This Copy…` beside `Open History`; add-folder text and `Add Another Folder` |
| G1 | .tmp/frx-evidence/m1-unlock-organize.png | C-06 | matches: title "Organize all 250 files"; terms line "One-time purchase with Family Sharing. No subscription." under the message, secondary ink; price from the StoreKit stub only |
| G1 | .tmp/frx-evidence/m1-unlock-dedupe.png | C-06 | matches: title "Remove all 25 duplicates"; same terms line |

## Log
- 2026-11-28 WP-01 Done-when (orchestrator): `cf_swift.sh test ScreenRenderEvidenceTests` exit 0 without marker (3 skipped); with `.tmp/frx-evidence/.enabled` exit 0, 3 PNGs (`m1-copy-complete`, `m1-unlock-organize`, `m1-unlock-dedupe`); `cf_swift.sh build` exit 0; `git diff --check` exit 0. Marker removed afterwards.
- 2026-11-28 WP-02 Done-when (orchestrator): `cf_swift.sh test ChronoframeCoreRunAccountingTests` exit 0 (8 tests); `cf_swift.sh test ChronoframeCoreFreeMonthBatchPlannerTests` exit 0 (14); `cf_swift.sh test FreeTestBatchPlannerTests` exit 0 (19); `cf_swift.sh build` exit 0; `git diff --check` exit 0. No user-facing strings, no existing assertions changed.
- 2026-11-28 WP-03 Done-when (orchestrator): `cf_swift.sh test` exit 0 for TrialRemainingTests (4), FreeMonthBatchOfferTests (11), UnlockPresentationTests (19), UnlockSheetBatchOfferTests (14), FreeTestBatchOfferTests (9), FreeTestBatchRunTests (4), SwiftOrganizerEngineIntegrationTests (43); `cf_swift.sh build` exit 0; `script/check_authorizer_has_no_default.sh` exit 0; `script/check_storekit_config_matches_policy.sh` exit 0; `script/check_agents_invariants_have_tests.sh` exit 0; `git diff --check` exit 0. No existing assertions changed.
- WP-03 strings for WP-06 (all Core, `UnlockPresentation.swift`, via `CoreL10n.text`): `Organize all %@ files`; `Organize all %@ file`; `Remove all %@ duplicates`; `Remove all %@ duplicate`; `One-time purchase with Family Sharing. No subscription.`; `Copies %@ now, %@, and leaves %@ for later.`; `Copy %@ free`; `These %@ new photos and videos will be copied into your library. Nothing else is copied, and your originals are not changed.`; `This %@ new photo or video will be copied into your library. Nothing else is copied, and your originals are not changed.`
- 2026-11-28 WP-04 Done-when (orchestrator): `cf_swift.sh test` exit 0 for RunWorkspaceModelTests (26), AppStateTests (44), UnlockSheetLayoutTests (2), UITestWindowFitTests (8), ScreenRenderEvidenceTests (4 skipped without marker; 4 run and 4 PNGs with it); `cf_swift.sh build` exit 0; `script/check_no_raw_animations.sh` exit 0; `script/check_detail_views_set_navigation_title.sh` exit 0; `git diff --check` exit 0. No existing assertions changed.
- WP-04 strings for WP-06 (App catalog). Templates in `RunWorkspaceModel.swift` looked up via AppLocalization: `You can copy %1$@ free. This plan has %2$@.`; `The newest month that fits is %1$@: %2$@.`; `%@ is larger than that, so the free copy takes its first days.`; `Your free copies are used up. This plan has %@.`; `Copy %@ Free…`. SwiftUI literals in `RunSectionViews.swift`: `Choose Another Month`; `Unlock to Copy Everything`; `Shows the files first. Nothing is copied until you confirm`.
- For G1 step 4: `ui/Xcode/UITests/ChronoframeUITests.swift:545` and `:547` assert `discovered: 84` for `runPreviewReview` (WP-05 changes it to 72); the UI-test `Scenario` enum has no `runPreviewOverAllowance` case (none is needed unless a UI test uses it).
- Noticed, not fixed: in the `runPreviewOverAllowance` fixture the Timeline header reads "21,140 planned files" while the plan has 18,412 (the fixture histogram does not sum to the plan). Fixture-only.
- 2026-11-28 WP-05 Done-when (orchestrator): `cf_swift.sh test` exit 0 for RunAccountingTextTests (9), RunWorkspaceModelTests (29), AppStateTests (49), RunOutcomeAccuracyTests (14), AccessibilityTests (8), ScreenRenderEvidenceTests (4 run with marker, 4 PNGs); `cf_swift.sh build` exit 0; `script/check_agents_invariants_have_tests.sh` exit 0; `script/check_no_raw_animations.sh` exit 0; `git diff --check` exit 0. No test assertion changed; two fixture values changed (table above).
- For G1 step 4: `ui/Xcode/UITests/A11yBaseline.json:48,50` hold "84, FOUND" for `runPreviewReview` and `:343` is the `runCopyComplete` baseline (gains the accounting line, Undo and Add Another Folder elements).
- 2026-11-28 WP-06: `add_translated_keys.py … Localizable.xcstrings … M1-app.json` exit 0 (added 38, kept 1); `… LocalizableCore.xcstrings … M1-core.json` exit 0 (added 9). German review (cf-reviewer): three corrections applied (`Kopie` → `Kopiervorgang` twice; parentheses in the month batch detail). Docs (C-26): QUICK_START, FAQ, README, SAFETY_AND_RECOVERY; review round 1 asked for two corrections (subset guarantee; the not-copied case) and six tidy-ups, all applied; round 2 approve. `cf_swift.sh build` exit 0 after the symbol-collision fix (D-FRX-107); `git diff --check` exit 0.
- Noticed, not fixed: C-02's unbalanced preview line uses `abs(remainder)`, so when the plan holds more files than were found it still says "N are not in this plan yet". Contract wording; left as is.
- Noticed, not fixed: `docs/QUICK_START.md` keeps the older tip "Don't delete your originals yet. Keep them for a few days…", which gently implies originals may be deleted later. Pre-existing, outside M1.
- 2026-11-28 G1 commands (orchestrator): `cf_swift.sh suite` exit 0 (2601 test cases passed, 0 failed); `cf_swift.sh coverage` exit 0 (meaningful coverage 96.16%; RunAccounting 100%, FreeMonthBatchPlanner 99.2%); `cf_swift.sh guards origin/main` exit 0 (14 guards); `cf_swift.sh xcode` exit 0; `git diff --check` exit 0; `xcodebuild … SWIFT_EMIT_LOC_STRINGS=YES build` exit 0; `python3 script/check_german_localization.py --baseline-ref origin/main …` exit 0 (app 1764, core 327 German strings; zero missing keys); `xcodebuild … build-for-testing` exit 0; `cf_swift.sh test ScreenRenderEvidenceTests` with the marker exit 0 (4 PNGs). First suite/coverage attempt failed to build on a string-symbol collision; fixed in WP-06 (D-FRX-107) and rerun.
- G1 step 4: grep of `ui/Xcode/UITests/ChronoframeUITests.swift` for M1's changed strings and identifiers found only the old fixture number (84); two literals there and two in `A11yBaseline.json` updated to 72. The `runCopyComplete` accessibility baseline was not regenerated (needs the UI suite; owner row H-FRX-8).
- G1 PNGs sent to the owner. Rendered, not verified in the running app.
