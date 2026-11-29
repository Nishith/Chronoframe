# First-run experience — progress

Status: in progress (M1).

Prefix `FRX`. Status values: todo, in-progress, review, done, blocked. "Compiled", "Tested" and "Rendered" are recorded separately; "Verified in the running app" is never claimed here (owner rows).

## Baseline
- Branch `feature/first-run-trust` cut from `origin/main` 3ca134a (#299 merged; `git show origin/main:AGENTS.md | grep -c "INV-31"` printed 1).
- M1 anchor refresh (Explore, haiku, 2026-11-28): every fact 1–16 still true. Moved: fact 13 `FolderStructure.default` is at `EngineDomainModels.swift:332` (cited :325). Notes: the `"audit_receipt_"` literal is `auditReceiptPrefix` at `EngineDomainModels.swift:321` (stem helper still `TransferExecutor.swift:1425`); `"Unknown_Date"` is `namingRules.unknownDateDirectoryName` at `EngineDomainModels.swift:359`; `acceptAllHighConfidence()` is at `DeduplicateView.swift:717`. All WP-01 to WP-05 ranges resolve. CONTRACTS not edited.
- Baseline on aa56f84: `cf_swift.sh build` exit 0; `cf_swift.sh suite` exit 0, 2513 test cases passed, 0 failed, 1 skipped.

## Work packages
| WP | Title | Status | Compiled | Tested | Reviewer | Commit | Notes |
|---|---|---|---|---|---|---|---|
| WP-00 | Branch, plan folder, baseline | done | build exit 0 | suite exit 0 (2513 passed) | n/a | a09eca6, aa56f84 | INV-31 on main: 1 |
| WP-01 | Render evidence harness | done | build exit 0 | `test ScreenRenderEvidenceTests` exit 0 (3 skipped without marker; 3 run, 3 PNGs with marker) | approve (round 1) | fb09f36 | rendered: harness produces non-blank PNGs; D-FRX-101 |
| WP-02 | Core: accounting, free month, model fields | done | build exit 0 | RunAccounting 8, FreeMonthBatchPlanner 14, FreeTestBatchPlanner 19 tests, all exit 0 | approve (round 1) | 682f714 | orchestrator read the FreeTestBatchPlanner.swift and RunModels.swift diffs: additions only; D-FRX-102 |
| WP-03 | AppCore: engine, offer, unlock presentation | done | build exit 0 | TrialRemaining 4, FreeMonthBatchOffer 11, UnlockPresentation 19, UnlockSheetBatchOffer 14, FreeTestBatchOffer 9, FreeTestBatchRun 4, SwiftOrganizerEngineIntegration 43 tests, all exit 0 | approve (round 1) | (WP-03 commit) | orchestrator read the full SwiftOrganizerEngine.swift and TrialAuthorizer.swift diffs: every changed line traces to C-03/C-06; the month-request branch throws before `plan.reduced(to:)`, so it reaches neither `authorizeTransfer` nor the job queue; D-FRX-103, D-FRX-104 |
| WP-04 | App: preview free limit and free month | in-progress | | | | | |
| WP-05 | App: accounted-for line, Undo, add folder | todo | | | | | INV-8 tag on the undo test |
| WP-06 | Docs and strings, M1 | todo | | | | | |
| G1 | Gate, M1 | todo | | | n/a | | |
| WP-10 | Branch and baseline, M2 | todo | | | n/a | | |
| WP-11 | Core: review lane, free removal batch | todo | | | | | safety-critical; extra opus review |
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

## Renders checked
| Gate | File | Checked against | Result |
|---|---|---|---|

## Log
- 2026-11-28 WP-01 Done-when (orchestrator): `cf_swift.sh test ScreenRenderEvidenceTests` exit 0 without marker (3 skipped); with `.tmp/frx-evidence/.enabled` exit 0, 3 PNGs (`m1-copy-complete`, `m1-unlock-organize`, `m1-unlock-dedupe`); `cf_swift.sh build` exit 0; `git diff --check` exit 0. Marker removed afterwards.
- 2026-11-28 WP-02 Done-when (orchestrator): `cf_swift.sh test ChronoframeCoreRunAccountingTests` exit 0 (8 tests); `cf_swift.sh test ChronoframeCoreFreeMonthBatchPlannerTests` exit 0 (14); `cf_swift.sh test FreeTestBatchPlannerTests` exit 0 (19); `cf_swift.sh build` exit 0; `git diff --check` exit 0. No user-facing strings, no existing assertions changed.
- 2026-11-28 WP-03 Done-when (orchestrator): `cf_swift.sh test` exit 0 for TrialRemainingTests (4), FreeMonthBatchOfferTests (11), UnlockPresentationTests (19), UnlockSheetBatchOfferTests (14), FreeTestBatchOfferTests (9), FreeTestBatchRunTests (4), SwiftOrganizerEngineIntegrationTests (43); `cf_swift.sh build` exit 0; `script/check_authorizer_has_no_default.sh` exit 0; `script/check_storekit_config_matches_policy.sh` exit 0; `script/check_agents_invariants_have_tests.sh` exit 0; `git diff --check` exit 0. No existing assertions changed.
- WP-03 strings for WP-06 (all Core, `UnlockPresentation.swift`, via `CoreL10n.text`): `Organize all %@ files`; `Organize all %@ file`; `Remove all %@ duplicates`; `Remove all %@ duplicate`; `One-time purchase with Family Sharing. No subscription.`; `Copies %@ now, %@, and leaves %@ for later.`; `Copy %@ free`; `These %@ new photos and videos will be copied into your library. Nothing else is copied, and your originals are not changed.`; `This %@ new photo or video will be copied into your library. Nothing else is copied, and your originals are not changed.`
