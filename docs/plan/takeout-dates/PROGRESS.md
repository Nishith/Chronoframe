# Google Takeout dates — progress

Status: **in progress** on `feature/takeout-dates` (base 3bd8f632). Written from `feature/find-and-account` at 58f4f350 (PR #315, open). Prefix `TKO`. Status values: todo, in-progress, review, done, blocked. "done" requires the Done-when commands with exit 0 recorded in Notes. After a context compaction: re-read `../next-half/AGENT_RULES.md`, this file and `BLOCKED.md`, then continue from the first WP that is not done.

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
| WP-00 | Branch, baseline, plan commit | done | build 0 | suite 0, invariants 0 | n/a | f2fb2b53 | #315 merged; 3 line refs fixed |
| WP-01 | Matcher, reader, fixtures | done | build 0 | ResolverTests 0 (18), ReaderTests 0 (9), FixtureBuilderTests 0 (2, smoke skipped unset) | approved, round 1 | 62da2429 | new files only; failing-first: resolver class did not compile (types missing); smoke path checked with `TKO_SMOKE_DIR` set: exit 0, 31 files; `git diff --check` 0; one test comment reworded by orchestrator ("rescued" → "fall back to", D-TKO-18) |
| WP-02a | Rules and discovery routing | done | build 0 | TakeoutDiscoveryTests 0 (8), MediaDiscoveryTests 0 (14), CompanionResolverTests 0 (10) | approved, round 1 | c58a9224 | failing-first: test target did not compile (entry and predicate missing); `git diff --check` 0; every `MediaDiscovery.swift` line traces to C-03 (reviewer and orchestrator read the diff) |
| WP-02b | Planner offers the date | done | build 0 | TakeoutDateReviewTests 0 (9), TakeoutPlannerDatesTests 0 (9, 1 extra case-sensitive-volume test skipped), DryRunPlannerParityTests 0 (17), DryRunPlannerExtraTests 0 (7), PreviewReviewModelsTests 0 (7) | approved, round 1 | (WP-02b commit) | failing-first: four classes did not compile (`TakeoutDateReview`, `.takeoutMetadata` missing); `git diff --check` 0; switches extended: only `DateResolutionSource.title`; existing `testUserVisibleTitlesCoverAllReviewStates` array gained "Google Takeout" (allCases list, necessary) |
| WP-03 | Copy the matched sidecar | todo | | | | | orchestrator diff review of `CompanionResolver.swift` and four role lines |
| G1 | Invariant tags, coverage scope | todo | | | n/a | | no `AGENTS.md` edit (D-TKO-04) |
| WP-04 | Preview screen | todo | | | | | |
| WP-05 | Docs, strings, wording test | todo | | | | | |
| G2 | Final gate | todo | | | n/a | | app smoke may be blocked (as FAA B-1) |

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

## Runtime decisions logged
- WP-02b: D-TKO-109 to D-TKO-111.
- WP-02a: D-TKO-107, D-TKO-108.
- WP-01: D-TKO-101 to D-TKO-106 (Error conformance, full-path keys, disagreeing definition, exact forms read once, numeric timestamp forms, open-errno mapping).

## Log
- 2026-12-06 WP-02b done: `cf_swift.sh test ChronoframeCoreTakeoutDateReviewTests` 0, `… TakeoutPlannerDatesTests` 0, `… ChronoframeCoreDryRunPlannerParityTests` 0, `… DryRunPlannerExtraTests` 0, `… ChronoframeCorePreviewReviewModelsTests` 0, `cf_swift.sh build` 0, `git diff --check` 0 (orchestrator runs).
- 2026-12-06 WP-02a done: `cf_swift.sh test ChronoframeCoreTakeoutDiscoveryTests` 0, `… ChronoframeCoreMediaDiscoveryTests` 0, `… CompanionResolverTests` 0, `cf_swift.sh build` 0, `git diff --check` 0 (orchestrator runs).
- 2026-12-06 Note for owner: `65cb1076 BCL WP-00: plan` (docs/plan/batch-clock only, made by the parallel batch-clock session while this checkout was on `feature/takeout-dates`) sits between the base 3bd8f632 and `TKO WP-00`. It is also the base of `feature/batch-clock`. Left in place (no history rewrite); to drop it before a PR: `git rebase --onto origin/main 65cb1076 feature/takeout-dates`.
- 2026-12-06 WP-01 done: `cf_swift.sh test ChronoframeCoreTakeoutSidecarResolverTests` 0, `… ChronoframeCoreTakeoutSidecarReaderTests` 0, `… TakeoutFixtureBuilderTests` 0, `cf_swift.sh build` 0, `git diff --check` 0 (orchestrator runs).
- 2026-12-06 WP-00 done: branch, baseline, plan commit.
- 2026-12-06 plan files written: `CONTRACTS.md`, `DECISIONS.md`, `IMPLEMENTATION_PLAN.md`, `PROGRESS.md`, `ACCEPTANCE_MATRIX.md`, `BLOCKED.md`, `EVIDENCE_LEDGER.md`. Nothing was built, run or committed.
