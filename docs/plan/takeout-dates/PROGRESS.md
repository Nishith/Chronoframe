# Google Takeout dates — progress

Status: **built through G2** on `feature/takeout-dates` (base 3bd8f632), 2026-12-06. Not pushed, no PR. Open: B-1 (app smoke). Written from `feature/find-and-account` at 58f4f350 (PR #315, open). Prefix `TKO`. Status values: todo, in-progress, review, done, blocked. "done" requires the Done-when commands with exit 0 recorded in Notes. After a context compaction: re-read `../next-half/AGENT_RULES.md`, this file and `BLOCKED.md`, then continue from the first WP that is not done.

## Baseline (WP-00)
Run 2026-12-06 by the orchestrator.
- `git fetch origin main`: exit 0. `git log origin/main --oneline --grep='#315' -1`: `3bd8f632 Find and account: Copy Summary, See Every File, Find a Photo (#315)` (merged). `git switch -c feature/takeout-dates origin/main`: exit 0; `git branch --unset-upstream`: done (`git rev-parse @{u}` → no upstream). Base 3bd8f632.
- `docs/plan/next-half/bin/cf_swift.sh build`: exit 0
- `docs/plan/next-half/bin/cf_swift.sh suite`: exit 0 (48 shards; no `failed` test case, only existing skips)
- `script/check_agents_invariants_have_tests.sh`: exit 0 (32 invariants)
- Line references re-verified with `grep -n` on 3bd8f632. Unchanged: `companionExtensions` :16, `isCompanionFile` :40, `walk` :151, branch :182–184, `enumerateManifest` :374, branch :425–433, `discoverMediaAndCompanions` :72, `resolveResolvedDate` :367/:394, `addingDateReview` :475 (day rule :501), `DateClassification` :124, `resolveSourceDate` :138, `plan` :156, `planAsync` :556, `CompanionResolver.resolve` calls :510 and :910, `companionCandidatePaths` :958, `planCompanions` :989, `reviewIssues` :1031, `UnresolvedCompanion` :4, model lines :3/:55/:119/:198, the four role sites (`RunOutcomeRecord.swift:336`, `:382`, `MediaLookupIndex.swift:267`, `SwiftOrganizerEngine.swift:1501`), `ReorganizeExecutor.swift:588`, `PreviewReviewPanel.swift:187–199` and `:313–328`, `PreviewReviewStore.saveOverride` :151. **Moved, fixed in `CONTRACTS.md`:** `plan` discovery `:177–193` → `:176–190`; `planAsync` discovery `:586` → `:576`; `PreviewReviewItem.alternativeDate` `:224` → `:235` (`:224` is the struct declaration).

## Plan history
- 2026-12-06 plan written. Owner answers recorded as D-TKO-05a to D-TKO-05c (approved): keep the shortened-name variant strict and labelled; offer the Takeout date on no-date rows; Organize only. Approved the same day: UTC day (D-TKO-11), always on (D-TKO-17), the one FAQ sentence (D-TKO-18), P-TKO-1 not in this build; D-TKO-07, D-TKO-12 and the C-09 invariant text approved as written. Proposals P-TKO-2 to P-TKO-6 stay unaccepted and out of scope.

## Work packages
| WP | Title | Status | Compiled | Tested | Reviewer | Commit | Notes |
|---|---|---|---|---|---|---|---|
| WP-00 | Branch, baseline, plan commit | done | build 0 | suite 0, invariants 0 | n/a | 05da9b27 | #315 merged; 3 line refs fixed |
| WP-01 | Matcher, reader, fixtures | done | build 0 | ResolverTests 0 (18), ReaderTests 0 (9), FixtureBuilderTests 0 (2, smoke skipped unset) | approved, round 1 | 46b0d871 | new files only; failing-first: resolver class did not compile (types missing); smoke path checked with `TKO_SMOKE_DIR` set: exit 0, 31 files; `git diff --check` 0; one test comment reworded by orchestrator ("rescued" → "fall back to", D-TKO-18) |
| WP-02a | Rules and discovery routing | done | build 0 | TakeoutDiscoveryTests 0 (8), MediaDiscoveryTests 0 (14), CompanionResolverTests 0 (10) | approved, round 1 | 09e0eb5c | failing-first: test target did not compile (entry and predicate missing); `git diff --check` 0; every `MediaDiscovery.swift` line traces to C-03 (reviewer and orchestrator read the diff) |
| WP-02b | Planner offers the date | done | build 0 | TakeoutDateReviewTests 0 (9), TakeoutPlannerDatesTests 0 (9, 1 extra case-sensitive-volume test skipped), DryRunPlannerParityTests 0 (17), DryRunPlannerExtraTests 0 (7), PreviewReviewModelsTests 0 (7) | approved, round 1 | 4fc2ebaf | failing-first: four classes did not compile (`TakeoutDateReview`, `.takeoutMetadata` missing); `git diff --check` 0; switches extended: only `DateResolutionSource.title`; existing `testUserVisibleTitlesCoverAllReviewStates` array gained "Google Takeout" (allCases list, necessary) |
| WP-03 | Copy the matched sidecar | done | build 0 | TakeoutCompanionPlanningTests 0 (11), TakeoutCompanionTransferTests 0 (7), CompanionResolverTests 0 (13), CompanionPlanningTests 0 (20), CompanionTransferTests 0 (12), CompanionPreviewTests 0 (4), RunOutcomeRecordTests 0 (30), MediaLookupIndexTests 0 (47), SwiftOrganizerEngineOutcomeRecordTests 0 (22); also TakeoutPlannerDatesTests 0, DryRunPlannerParityTests 0 | approved, round 1 | b26b03c4 | failing-first: two new classes did not compile (`merging` missing); role lines proven by temporary revert (3 tests failed, e.g. count `0`); two WP-02b assertions updated by orchestrator (D-TKO-117); `git diff --check` 0 |
| G1 | Invariant tags, coverage scope | done | n/a | suite 0, coverage 0, invariants 0 | n/a | 16e4267d | `grep -rn "AGENTS-INVARIANT: TKO-A" ui/Tests \| wc -l` = 13 (≥12); all C-09 tests tagged (fifth name mapped per D-TKO-112); numbered 1, 4, 7, 8, 9, 15 present in Takeout tests; orchestrator added `TKO-A` lines to four WP-01/02a tests (D-TKO-112); three basenames added to `MEANINGFUL_BASENAMES`; meaningful coverage 96.34% (TakeoutDateReview 94.6%, TakeoutSidecarReader 95.0%, TakeoutSidecarResolver 99.3%); `git diff --check` 0; `AGENTS.md` not edited (D-TKO-04) |
| WP-04 | Preview screen | done | build 0 | PreviewReviewDateTextTests 0 (10), PreviewReviewStoreTakeoutTests 0 (3), PreviewReviewUndoTests 0 (10); `check_no_raw_animations.sh` 0 | approved, round 1 | bc849e3a | failing-first: text tests did not compile (`alternativeSummary` missing); store tests are characterization tests (D-TKO-118); new string keys: `Google Takeout`, `No date found. Alternative date %@, %@.`; `git diff --check` 0; not verified in the running app |
| WP-05 | Docs, strings, wording test | done | build 0 | TakeoutWordingTests 0 (4); app.json parses 0 | approved, round 1 | 0e948f58 | failing-first: 12 failures in 3 tests (no markers, no app.json); `git diff --check` 0. Sections changed: README "What You Can Do" (one row after "Fix uncertain dates"); FAQ "Dates & Organization" (two Q&As before "What does 'Low Confidence Date' mean?"); TROUBLESHOOTING "Preview Issues" (new entry at the end); SAFETY_AND_RECOVERY new subsection "Takeout dates and their `.json` files" after "Sidecar companions"; TECHNICAL new subsection "Takeout dates" after "Sidecar companions". Additions only, all inside markers. Orchestrator applied five reviewer wording notes (D-TKO-119) |
| G2 | Final gate | done (app smoke blocked, B-1) | xcode 0 | suite 0, coverage 0, invariants 0, guards 0, German 0, TakeoutWordingTests via suite | n/a | a0cc51a3 (this commit's record) | strings applied: `add_translated_keys.py` added 2 keys, exit 0; no Core string; wording sweep read; app smoke not driven (B-1), smoke fixture written to `.tmp/tko-smoke` (31 files); owner rows stay `todo-hardware` |

## Orchestrator diff reviews
Required for WP-02b and WP-03 (what to confirm is in `IMPLEMENTATION_PLAN.md`).

**WP-02b, 2026-12-06 (orchestrator read `git diff ui/Sources/ChronoframeCore/DryRunPlanner.swift PreviewReviewModels.swift` and the new `TakeoutDateReview.swift` in full).**
- Both planners changed identically: the discovery branch, the resolve block, the two exclusion loops, the `resolveSourceDate(…, takeoutDate: takeoutResolution.datesByMedia[path], …)` call, the `takeoutDatesOffered` counter and the `takeout:` summary are textually the same in `plan` and `planAsync` (C-04.1–6).
- `reviewIssues(for:status:)` is not in the diff (C-04.4). `dateReviewIssue` reaches only `reviewIssues` (`:1157`), i.e. review rows, never the plan.
- No destination input reads `takeoutDate`: it is passed only to `resolveSourceDate`, which hands it only to `TakeoutDateReview.applying`, which writes only `alternativeDate` and `dateReviewIssue` (C-05, INV-TKO-A). Buckets, names, sequence numbers, collisions, free batch, hashing and cache are untouched.
- `sourceDateHints` non-empty: the `else` branch calls `discoverMediaAndCompanions` with the same arguments as before, candidates are `[]`, the resolver is not called, and the hint path of `resolveSourceDate` is unchanged (C-04.1, D-TKO-19).
- Day rule in `TakeoutDateReview` compared with `MediaDateResolver.addingDateReview` (`:492–512`): same UTC gregorian calendar, same bucket-offset shift, same `startOfDay` and absolute day difference, same `> 1` threshold.
- `PreviewReviewModels.swift`: one case appended after `.unknown` and its title; nothing iterates `DateResolutionSource.allCases` in Sources (grep).
- Every changed line traces to C-04 or C-05. Result: pass.

**WP-03, 2026-12-06 (orchestrator read `git diff ui/Sources/` in full).**
- `git diff --stat`: production changes only in `CompanionResolver.swift`, `DryRunPlanner.swift`, `RunOutcomeRecord.swift`, `MediaLookupIndex.swift`, `SwiftOrganizerEngine.swift`. No executor, revert, database, lock, recovery, Reorganize or Dedupe file (D-TKO-22).
- `CompanionResolver.swift`: `Resolution.takeoutSuffixByCompanion` (default `[:]`) and its init parameter (C-07.1); `merging` adds matches to `ownersByCompanion` plus the suffix and appends `ambiguous` to `unresolved` (C-07.1); in `plan` the old single `guard` (owner and `nameForm`) became `guard` (owner) plus `if suffix … else if nameForm … else continue`, which is the same path for every companion without a Takeout suffix (C-07.2); new private `takeoutDestinationPath` = owner destination directory + owner's full file name + suffix (C-07.2, D-TKO-15). The later nameTaken, unreadable and owner-skipped handling is shared and unchanged. `resolve`, `nameForm`, `destinationPath` and `companionExtensions` are not in the diff.
- `DryRunPlanner.swift`: exactly the two `CompanionResolver.resolve(...)` results wrapped in `CompanionResolver.merging(..., takeout: takeoutResolution)`, identical in `plan` and `planAsync` (C-07.3).
- Role lines: `RunOutcomeRecord.swift:336`, `:382`, `MediaLookupIndex.swift:267`, `SwiftOrganizerEngine.swift:1501`, each an exact `isCompanionFile` → `isCopiedCompanionFile` swap (C-07.4).
- Every changed line traces to C-07. Result: pass.

## Runtime decisions logged
- WP-05: D-TKO-119.
- WP-04: D-TKO-118.
- WP-03: D-TKO-112 (tag plan, before WP-03), D-TKO-113 to D-TKO-117.
- WP-02b: D-TKO-109 to D-TKO-111.
- WP-02a: D-TKO-107, D-TKO-108.
- WP-01: D-TKO-101 to D-TKO-106 (Error conformance, full-path keys, disagreeing definition, exact forms read once, numeric timestamp forms, open-errno mapping).

## Log
- 2026-12-06 G2 done:
  - Step 1: `python3 docs/plan/first-run-experience/bin/add_translated_keys.py ui/Sources/ChronoframeApp/Resources/Localizable.xcstrings docs/plan/takeout-dates/strings/app.json` exit 0 ("added 2, German filled 0, kept 0"). No Core string added by WP-02b or WP-03, so no `core.json`.
  - Step 2: `cf_swift.sh suite` 0 (no failed test case); `cf_swift.sh coverage` 0 (96.37%); `script/check_agents_invariants_have_tests.sh` 0; `cf_swift.sh guards origin/main` 0 (all 14 guards 0); `cf_swift.sh xcode` 0 (BUILD SUCCEEDED); `git diff --check` 0.
  - Step 3: `xcodebuild … SWIFT_EMIT_LOC_STRINGS=YES build` 0; `python3 script/check_german_localization.py --baseline-ref origin/main --stringsdata-directory …` 0 (zero missing German keys).
  - Step 4: wording sweep (both greps) read in full. Hits: `docs/plan/batch-clock` lines from the BCL plan commit in this history (not Google), local temp-folder cleanup and destination-side undo test names, and the banned patterns and examples inside `TakeoutWordingTests`. None concerns Google; nothing to fix.
  - Step 5: `TKO_SMOKE_DIR=$PWD/.tmp/tko-smoke … test TakeoutFixtureBuilderTests/testBuilderWritesSmokeFolderWhenAsked` 0; driving the app not possible from this session → BLOCKED B-1. Not "verified".
  - Step 6: 2.1 tracker row 5 → `built` and acceptance rows through cf-data-entry.
- 2026-12-06 WP-05 done: `git diff --check` 0, `python3 -I -c "import json,sys; json.load(open('docs/plan/takeout-dates/strings/app.json'))"` 0, `cf_swift.sh test TakeoutWordingTests` 0, `cf_swift.sh build` 0 (orchestrator runs, after the wording fixes).
- 2026-12-06 WP-04 done: `cf_swift.sh test PreviewReviewDateTextTests` 0, `… PreviewReviewStoreTakeoutTests` 0, `… PreviewReviewUndoTests` 0, `script/check_no_raw_animations.sh` 0, `cf_swift.sh build` 0, `git diff --check` 0 (orchestrator runs).
- 2026-12-06 G1 done: `script/check_agents_invariants_have_tests.sh` 0 (32 invariants), `cf_swift.sh suite` 0 (no failed test case), `cf_swift.sh coverage` 0 (96.34%), `git diff --check` 0. Acceptance matrix rows A-TKO-01 to A-TKO-14 updated through cf-data-entry.
- 2026-12-06 WP-03 done: the nine Done-when test classes plus `TakeoutPlannerDatesTests` and `ChronoframeCoreDryRunPlannerParityTests` each exit 0, `cf_swift.sh build` 0, `git diff --check` 0 (orchestrator runs).
- 2026-12-06 WP-02b done: `cf_swift.sh test ChronoframeCoreTakeoutDateReviewTests` 0, `… TakeoutPlannerDatesTests` 0, `… ChronoframeCoreDryRunPlannerParityTests` 0, `… DryRunPlannerExtraTests` 0, `… ChronoframeCorePreviewReviewModelsTests` 0, `cf_swift.sh build` 0, `git diff --check` 0 (orchestrator runs).
- 2026-12-06 WP-02a done: `cf_swift.sh test ChronoframeCoreTakeoutDiscoveryTests` 0, `… ChronoframeCoreMediaDiscoveryTests` 0, `… CompanionResolverTests` 0, `cf_swift.sh build` 0, `git diff --check` 0 (orchestrator runs).
- 2026-12-06 Note for owner: `65cb1076 BCL WP-00: plan` (docs/plan/batch-clock only, made by the parallel batch-clock session while this checkout was on `feature/takeout-dates`) sits between the base 3bd8f632 and `TKO WP-00`. It is also the base of `feature/batch-clock`. Dropped before the PR at the owner's request: the TKO commits were cherry-picked onto origin/main (tree identical apart from docs/plan/batch-clock) and every hash in this folder was remapped.
- 2026-12-06 WP-01 done: `cf_swift.sh test ChronoframeCoreTakeoutSidecarResolverTests` 0, `… ChronoframeCoreTakeoutSidecarReaderTests` 0, `… TakeoutFixtureBuilderTests` 0, `cf_swift.sh build` 0, `git diff --check` 0 (orchestrator runs).
- 2026-12-06 WP-00 done: branch, baseline, plan commit.
- 2026-12-06 plan files written: `CONTRACTS.md`, `DECISIONS.md`, `IMPLEMENTATION_PLAN.md`, `PROGRESS.md`, `ACCEPTANCE_MATRIX.md`, `BLOCKED.md`, `EVIDENCE_LEDGER.md`. Nothing was built, run or committed.
