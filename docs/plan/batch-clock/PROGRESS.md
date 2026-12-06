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
| WP-00 | Branch, baseline, plan commit | done | build exit 0 | suite exit 0 | n/a | see log | #315 confirmed in origin/main (3bd8f632); branch created, upstream unset; Facts line refs re-checked, no drift; schema still v4, no renumber; AGENTS.md has no camera-clock or batch-override invariant |
| WP-01 | Schema v5, batch ledger, override columns | todo | | | | | safety-critical file; orchestrator diff review |
| WP-02 | Camera model and offset carriage | todo | | | | | |
| WP-03 | Batch engine (pure) | todo | | | | | planner-parity test is the key evidence |
| WP-04 | Store | todo | | | | | |
| G1 | Coverage scope, pending-tag count | todo | | | n/a | | |
| WP-05 | Sheet, panel, copy | todo | | | | | |
| WP-06 | Docs, strings | todo | | | | | |
| G2 | Final gate | todo | | | n/a | | app smoke may be blocked as in earlier plans |

## Proposals not in scope (for the owner to accept or drop later)
- **"Fix from one photo".** Pick a photo, type its true date and time, compute the offset. A pure function producing `BatchClockCorrection.shift`, one control in the sheet. Declined for this build (D-BCL-121).
- **Export the batch table as CSV.** Useful for a reviewer's screenshot or a bug report; not in the card.
- **Show the new file name.** Needs a dry-run planner inside the sheet; see D-BCL-107.
- **A "Batches" list to undo older batches.** Declined (D-BCL-122).

## Log
- 2026-12-06: WP-00 done (see Baseline).
- 2026-12-06: owner approved D-BCL-101, 102, 103, 105, 106, 107 as written (recommended options).
- 2026-12-06: owner approved D-BCL-104 and 108 to 118 as written; D-BCL-124: no app smoke at G2.
- 2026-12-06: plan written (CONTRACTS, DECISIONS, IMPLEMENTATION_PLAN, PROGRESS, ACCEPTANCE_MATRIX, BLOCKED, EVIDENCE_LEDGER). Owner answered four questions; recommended options chosen.
