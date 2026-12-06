# Batch camera-clock correction — progress

Status: **plan written 2026-12-06; owner approved all decisions 2026-12-06; ready to run after PR #315 merges.** Not started: no branch, no code. The plan session changed only `docs/plan/batch-clock/`; it did not edit `AGENTS.md`, the 2.1 tracker or the next-half README, did not switch branches and did not commit.

Prefix `BCL`. Status values: todo, in-progress, review, done, blocked. After a context compaction: re-read `../next-half/AGENT_RULES.md`, this file and `BLOCKED.md`, then continue from the first WP that is not done.

## Baseline (WP-00)
2026-12-06, base `3bd8f632` (origin/main, "(#315)"), branch `feature/batch-clock`, upstream unset.
- `git log origin/main --oneline -100 | grep '(#315)'` printed `3bd8f632 Find and account: Copy Summary, See Every File, Find a Photo (#315)`.
- `git switch -c feature/batch-clock origin/main` ok; `git branch --unset-upstream` exit 0.
- `docs/plan/next-half/bin/cf_swift.sh build` exit 0.
- `docs/plan/next-half/bin/cf_swift.sh suite` exit 0.
- Pre-existing modification `docs/plan/next-half/README.md` carried across the switch; not mine, not staged.
- Another session (GVF) shares this checkout; its merge commit 37cbf670 landed before the switch.

## Pre-plan check (README "Before each implementation plan is written", B6)
- **Question:** can `ReviewOverrides` record which batch wrote an override, so undo removes exactly that batch?
- **Answer: no.** Columns are `identity, source_path, capture_date, event_name, updated_at, date_conflict_accepted` with primary key `(identity, source_path)`; `saveOverride` is `REPLACE INTO`, so a second write replaces the first and keeps nothing of it (`OrganizerDatabase.swift:277–287`, `:1031–1060`). Neither a batch id nor a replaced row's prior value survives.
- **Plan:** schema version 5 — two columns on `ReviewOverrides` and two ledger tables, additive, through the existing migration runner (CONTRACTS C-01, D-BCL-02). Evidence for the claim: the reads listed under "Facts" in `CONTRACTS.md`; nothing was run.

## Plan notes, what was checked (2026-12-06)
- Read: `CLAUDE.md`, `AGENTS.md` (INV-01 to INV-32), `docs/plan/next-half/README.md` (B6, 2.1 scope, "Before each implementation plan", press additions), `AGENT_RULES.md`, `ORCHESTRATOR_KICKOFF.md`, all seven files of `docs/plan/find-and-account/`, `docs/plan/release-2.1/PROGRESS.md` (read only).
- Code read for the contracts: `OrganizerDatabase.swift` (schema, migrations, override SQL), `PreviewReviewModels.swift`, `PreviewReviewStore.swift`, `PreviewReviewPanel.swift`, `PreviewReviewDateText.swift`, `DryRunPlanner.swift` (override matching, item construction, destination path), `PlanningPathBuilder.swift`, `MediaDateResolver.swift`, `DeduplicatePairDetector.swift`, `AppState.swift` (stale gate), `PreviewReviewUndoTests.swift`.
- Two findings that changed the plan: no camera model exists anywhere (planner change, D-BCL-120); an override drops the EXIF time-zone offset, which would put shifted offset-bearing photos in the wrong day folder (D-BCL-123).
- The owner answered four questions on 2026-12-06 (all the recommended option): D-BCL-120 to D-BCL-123.
- Nothing was compiled or run. Test names and line numbers are plan content, not results.

## Work packages
| WP | Title | Status | Compiled | Tested | Reviewer | Commit | Notes |
|---|---|---|---|---|---|---|---|
| WP-00 | Branch, baseline, plan commit | done | build exit 0 | suite exit 0 | n/a | 65cb1076 | #315 confirmed in origin/main (3bd8f632); branch created, upstream unset; Facts line refs re-checked, no drift; schema still v4, no renumber; AGENTS.md has no camera-clock or batch-override invariant |
| WP-01 | Schema v5, batch ledger, override columns | done | build exit 0 | 5 classes exit 0 (17+21+23+10+7 tests) | approved | 6200e052 | safety-critical file; orchestrator diff review |
| WP-02 | Camera model and offset carriage | done | build exit 0 | 5 classes exit 0 (10+11+7+16+7 tests) | approved | 73b9a669 | |
| WP-03 | Batch engine (pure) | done | build exit 0 | 5 classes exit 0 (31+4+8+23+21 tests) | approved (round 2) | 1a4b9b9c | planner-parity test is the key evidence |
| WP-04 | Store | done | build exit 0 | 2 classes exit 0 (15+11 tests) | approved | 25716cec | |
| G1 | Coverage scope, pending-tag count | done | build exit 0 | suite exit 0; coverage exit 0 | n/a | G1HASH | |
| WP-05 | Sheet, panel, copy | todo | | | | | |
| WP-06 | Docs, strings | todo | | | | | |
| G2 | Final gate | todo | | | n/a | | app smoke may be blocked as in earlier plans |

## Proposals not in scope (for the owner to accept or drop later)
- **"Fix from one photo".** Pick a photo, type its true date and time, compute the offset. A pure function producing `BatchClockCorrection.shift`, one control in the sheet. Declined for this build (D-BCL-121).
- **Export the batch table as CSV.** Useful for a reviewer's screenshot or a bug report; not in the card.
- **Show the new file name.** Needs a dry-run planner inside the sheet; see D-BCL-107.
- **A "Batches" list to undo older batches.** Declined (D-BCL-122).

## Log
- 2026-12-06 G1 (orchestrator, in the worktree): added `BatchClock` to `MEANINGFUL_BASENAMES` in `script/swift_meaningful_coverage.sh` (one line). `script/check_agents_invariants_have_tests.sh` exit 0 ("All 32 safety invariants have at least one tagged test") with no `AGENTS.md` change (`git diff --name-only main -- AGENTS.md` empty). `docs/plan/next-half/bin/cf_swift.sh suite` exit 0. `cf_swift.sh coverage` exit 0: meaningful coverage 96.35% (23517/24409), `BatchClock.swift` 98.56% (478/485). `git diff --check` exit 0. `grep -rn 'AGENTS-INVARIANT-PENDING: BCL-A' ui/Tests | wc -l` = 18 (three files: ChronoframeCoreReviewOverrideBatchTests, ChronoframeCoreBatchClockParityTests, PreviewReviewBatchTests); the plan needs at least ten. WP-05 adds one more (`AppStateTests`).
- 2026-12-06 WP-04: failing-first `cf_swift.sh test PreviewReviewBatchTests` failed to compile (`cannot find type 'BatchClockApplyResult' in scope`); with only the D-BCL-106 line reverted, `PreviewReviewUndoTests/testRestoringAUserOverrideItemKeepsItsTimeZoneOffset` failed (`nil` is not equal to `Optional(19800)`). Orchestrator ran in the worktree: `PreviewReviewBatchTests` exit 0 (15 tests), `PreviewReviewUndoTests` exit 0 (11), `script/check_no_await_in_xctassert.sh` exit 0, `cf_swift.sh build` exit 0, `git diff --check` exit 0. cf-reviewer: approved, no blocking findings. Orchestrator diff review of `PreviewReviewStore.swift` (full `git diff`, ~390 lines added): existing lines changed are exactly three — `reset()` clears `lastBatch`, `batchMessage` and the local batch state; `load()` clears the local state when it reloads and ends with `await refreshLastBatch()` (C-04: "called after load"); `persistOverrideInBackground` passes `bucketTimeZoneOffsetSeconds` (C-04 / D-BCL-106) — and every other hunk is new batch code behind the C-04 API (`BatchClockApplyResult`, `lastBatch`, `batchMessage`, `refreshLastBatch`, `applyBatch`, `undoLastBatch`, `completeApply`, `performUndo`) plus private helpers; `saveOverride`, `keepCurrentDate`, `enqueuePersist`, `persistOverride`, `applyRestore` untouched. Runtime decisions D-BCL-143 to D-BCL-147.
- 2026-12-06 WP-03: implementer found a real INV-BCL-A hole (exact copies share a lone override through `DryRunPlanner.identityOnlyOverride`); I confirmed it by reading the planner and chose the fail-closed fix (D-BCL-137 to 139, CONTRACTS C-03 rule 3a, C-01 apply note). Review round 1: changes required (twins of partners not pulled in; groups with a non-changing member). Round 2: approved. Failing-first: `cf_swift.sh test ChronoframeCoreBatchClockPlannerTests` exit 1 (`cannot find 'BatchClockUnits' in scope`); round-2 tests failed before the fixes (twin-group and effective-prior tests). Orchestrator ran in the worktree: `ChronoframeCoreBatchClockPlannerTests` exit 0 (31 tests), `ChronoframeCoreBatchClockUnitsTests` exit 0 (4), `ChronoframeCoreBatchClockParityTests` exit 0 (8), `ChronoframeCoreReviewOverrideBatchTests` exit 0 (23), `ChronoframeCoreDatabaseTests` exit 0 (21), `cf_swift.sh build` exit 0, `git diff --check` exit 0. `OrganizerDatabase.swift` untouched in this WP; `OrganizerDatabase+ReviewOverrideBatches.swift` extended by 19 lines (D-BCL-138, read by me). Pending-tag count `grep -rn AGENTS-INVARIANT-PENDING ui/Tests | wc -l` taken at G1.
- 2026-12-06 WP-02: failing-first `cf_swift.sh test ChronoframeCoreBatchClockDateTests` exit 1 (`value of type 'PhotoMetadataDate' has no member 'cameraModel'`). Orchestrator ran: `ChronoframeCoreBatchClockDateTests` exit 0 (10 tests), `MediaDateResolverNativeReaderTests` exit 0 (11), `ChronoframeCorePreviewReviewModelsTests` exit 0 (7), `ChronoframeCoreDryRunPlannerParityTests` exit 0 (16), `DryRunPlannerExtraTests` exit 0 (7), `cf_swift.sh build` exit 0, `git diff --check` exit 0. DryRunPlanner diff read: exactly eight one-line `cameraModel:` additions. cf-reviewer approved, no blocking findings. Runtime decisions D-BCL-135, D-BCL-136.
- 2026-12-06 WP-01: implementer reported compiled and tested; failing-first `cf_swift.sh test ChronoframeCoreReviewOverrideBatchTests` exit 1 (`cannot find type 'ReviewOverrideBatchEntry' in scope`). Orchestrator ran in the worktree: `cf_swift.sh test ChronoframeCoreReviewOverrideBatchTests` exit 0 (17 tests), `ChronoframeCoreDatabaseTests` exit 0 (21), `ChronoframeCoreDatabaseExtraTests` exit 0 (23), `OrganizerDatabaseLinkTests` exit 0 (10), `ChronoframeCorePreviewReviewModelsTests` exit 0 (7), `cf_swift.sh build` exit 0, `git diff --check` exit 0. Five tests carry `AGENTS-INVARIANT-PENDING: BCL-A` (`grep -rn AGENTS-INVARIANT-PENDING ui/Tests` = 5); no numbered tag. cf-reviewer: approved, no blocking findings. Runtime decisions D-BCL-131 to D-BCL-134.
- 2026-12-06 WP-01 orchestrator diff review of `OrganizerDatabase.swift` (full `git diff`): every hunk traces to C-01 — two columns appended to the `ReviewOverrides` CREATE; one call to `createReviewOverrideBatchTables`; `currentSchemaVersion` 4 to 5; `migrations[5]` (two ALTERs tolerating `isDuplicateColumnName`, then the table helper); `batch_id` and `bucket_tz_offset` added to the two SELECTs and filled into `ReviewOverride`; the two binds and widened REPLACE in `saveReviewOverride`. The save guard, every other table, migration and method are untouched. No rename or clean-up.
- 2026-12-06: the shared checkout was switched between branches by other sessions mid-run; the WP-00 commit first landed on feature/takeout-dates (same hash 65cb1076, still there; owner may reset that branch to 3bd8f632). Owner then authorised a worktree: all further work runs in `.claude/worktrees/batch-clock` on feature/batch-clock (D-BCL-130). Remove it with `git worktree remove` and `git config --unset extensions.worktreeConfig` at the end.
- 2026-12-06: WP-00 done (see Baseline).
- 2026-12-06: owner approved D-BCL-101, 102, 103, 105, 106, 107 as written (recommended options).
- 2026-12-06: owner approved D-BCL-104 and 108 to 118 as written; D-BCL-124: no app smoke at G2.
- 2026-12-06: plan written (CONTRACTS, DECISIONS, IMPLEMENTATION_PLAN, PROGRESS, ACCEPTANCE_MATRIX, BLOCKED, EVIDENCE_LEDGER). Owner answered four questions; recommended options chosen.
