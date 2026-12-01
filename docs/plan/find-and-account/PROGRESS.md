# Find and account — progress

Status: plan approved 2026-12-01; WP-00 done; build in progress on `feature/find-and-account`.

Prefix `FAA`. Status values: todo, in-progress, review, done, blocked. After a context compaction: re-read `../next-half/AGENT_RULES.md`, this file and `BLOCKED.md`, then continue from the first WP that is not done.

## Baseline (WP-00, 2026-12-01)
- `git switch -c feature/find-and-account origin/main` exit 0, at d3ad03fe. Upstream tracking removed so nothing can be pushed by accident.
- `docs/plan/next-half/bin/cf_swift.sh build` exit 0.
- `docs/plan/next-half/bin/cf_swift.sh suite` exit 0.

## Plan refresh (2026-12-01), what changed
- `CONTRACTS.md`: every section re-checked against d3ad03fe. C-01 rewritten (roles, owner, scope, source kind, `waiting`, `unreadable`, `companionNotCopied`; `excluded`, `duplicateInSelection` and `changed` removed; reconciliation with `RunAccounting`). C-02 now puts exclusions on the planning result and covers the drop-manifest path. C-03 covers resume, several receipts per run ID and the CLI keys. C-04 title is "Copy Summary". C-05 gains role, owner, receipt path, source kind and asset identifier columns. C-06 moves the default URL to the store and adds the scope provider. C-07 adds the `stoppedEarly` and metrics plumbing. C-08 split: sheet and viewer stay, search moved to new C-11. C-10 switches to translated-key JSON. New C-11 (Find a Photo) and C-12 (Photos asset identifier).
- `DECISIONS.md`: D-FAA-01, D-FAA-06, D-FAA-12, D-FAA-13 edited; D-FAA-120 to D-FAA-125 (owner, approved 2026-12-01); D-FAA-101 to D-FAA-115 (orchestrator).
- `IMPLEMENTATION_PLAN.md`: WP-02b added; WP-06 split into WP-06a and WP-06b; WP-01, WP-02, WP-05, WP-07, G2 re-scoped; test lists rewritten.
- `ACCEPTANCE_MATRIX.md`: A-FAA-07 to A-FAA-09 added; test names refreshed.
- `EVIDENCE_LEDGER.md`: rows reworded for the approved labels; H-FAA-5 and H-FAA-6 added.

## Work packages
| WP | Title | Status | Compiled | Tested | Reviewer | Commit | Notes |
|---|---|---|---|---|---|---|---|
| WP-00 | Branch, baseline, plan refresh | done | build exit 0 | suite exit 0 | n/a | | |
| WP-01 | Outcome record, builder, IO, discovery exclusions | done | build exit 0 | 3 classes exit 0 (21, 14, 7 tests) | approved, round 1 | (this commit) | INV-30 tags on 2 tests; D-FAA-130 to 136; two `.runOutcome` switch cases added in `RunHistoryView.swift` to keep it compiling |
| WP-02 | Engine writes the record | done | build exit 0 | 3 filters exit 0 (11, 54, 7 tests) | approved, round 1; one follow-up applied | (this commit) | D-FAA-140 to 144; record written inside the destination lease |
| WP-02b | Photos asset identifier | done | build exit 0 | 3 classes exit 0; `check_photos_import_readonly.sh` 0 | approved, round 1 | (this commit) | D-FAA-150, 151 |
| WP-03 | Lookup index, presence | done | build exit 0 | 25 tests exit 0 | approved, round 1; one follow-up applied | (this commit) | INV-30 tag; D-FAA-160 to 166 |
| WP-04 | Lookup store, History ingestion | todo | | | | | |
| WP-05 | Revert presence | in-progress | | | | | safety-critical; INV-8/30 |
| G1 | INV-30, coverage scope | todo | | | n/a | | |
| WP-06a | Sheet, Summary card, viewer | todo | | | | | |
| WP-06b | Find a Photo | todo | | | | | |
| WP-07 | Docs, strings | todo | | | | | |
| G2 | Final gate | todo | | | n/a | | |

## Log
- 2026-12-01: plan refreshed and approved (six owner answers, all the recommended option). Baseline build and suite exit 0.
- 2026-12-01: WP-01 done. Orchestrator ran: `cf_swift.sh build` 0; `cf_swift.sh test ChronoframeCoreRunOutcomeRecordTests` 0; `ChronoframeCoreMediaDiscoveryTests` 0; `RunHistoryIndexerTests` 0; `git diff --check` 0. Reviewer approved with no blocking finding. Note for WP-06a: Copy Summary entries still fall under History's "Other" filter.
- 2026-12-01: WP-02 done. Orchestrator ran: `cf_swift.sh build` 0; `cf_swift.sh test SwiftOrganizerEngineOutcomeRecordTests` 0; `SwiftOrganizerEngine` 0; `EventEmitterTests` 0; `git diff --check` 0. Reviewer approved; its finding on Undo after a continued copy became D-FAA-144 and was fixed by the same implementer; the orchestrator read that diff. Reviewer's residual note: a session reset during unwinding can release the lease before the record (and the executor's own receipt finalisation) is written; pre-existing window, not changed here.
- 2026-12-01: WP-02b done. Orchestrator ran: `cf_swift.sh build` 0; `cf_swift.sh test PhotosImportStoreTests` 0; `RunCoordinatorTests` 0; `SwiftOrganizerEngineOutcomeRecordTests` 0; `script/check_photos_import_readonly.sh` 0; `git diff --check` 0. Reviewer approved, no blocking finding.
- 2026-12-01: WP-03 done. Orchestrator ran: `cf_swift.sh build` 0; `cf_swift.sh test ChronoframeCoreMediaLookupIndexTests` 0 (25 tests); `git diff --check` 0. Reviewer approved; its receipt-link recommendation became D-FAA-162 and was applied.
- 2026-12-01: WP-04 done. Orchestrator ran: `cf_swift.sh build` 0; `cf_swift.sh test MediaLookupStoreTests` 0; `HistoryStoreTests` 0; `script/check_no_await_in_xctassert.sh` 0; `git diff --check` 0. Review round 1 required changes (a test that did not prove "once"; trailing-slash root re-read); round 2 approved. Known gap D-FAA-176.
