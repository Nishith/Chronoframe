# Protected folders, then keeper preference — progress

Status: **plan approved 2026-12-06; ready to run once PR #315 is on `main`.** Nothing is built, compiled or run. Stage 1 (protected folders) and stage 2 (keeper preference) are planned; stage 2 is gated (`DECISIONS.md` D-PRF-GATE, `BLOCKED.md` B-1).

Prefix `PRF`. Branch `feature/protected-folders` (not created yet; WP-00 creates it from `origin/main` after PR #315). Status values: todo, in-progress, review, done, blocked, gated. After a context compaction: re-read `../next-half/AGENT_RULES.md`, this file and `BLOCKED.md`, then continue from the first WP that is not done.

## Baseline (WP-00)
Run 2026-12-06 in the worktree `/Users/nishithnand/Code/Chronoframe-wt-protected` on `feature/protected-folders` at 3bd8f632 (`origin/main`, contains #315). Preconditions: `git fetch origin main` exit 0; `git log origin/main --oneline --grep='#315'` printed `3bd8f632`; the main checkout had an unrelated uncommitted edit to `docs/plan/next-half/README.md` (not touched, not staged; the worktree has no tracked modifications). Step 2 greps matched the plan exactly (6 `plan(` sites, 2 preview sites, `makeDeduplicateConfiguration(` at `PreferencesStore.swift:234`, `AppState.swift:854` and `:868`, `DeduplicateView.swift:1062`, `UITestAppStateFactory.swift:301`; no `AGENTS-INVARIANT: 35`, no `INV-35`).
| Command | Exit |
|---|---|
| `docs/plan/next-half/bin/cf_swift.sh build` | 0 |
| `docs/plan/next-half/bin/cf_swift.sh suite` | 0 (48 shards, 2998 test cases passed, 0 failed) |
| `script/check_agents_invariants_have_tests.sh` | 0 (32 invariants tagged) |
| `docs/plan/next-half/bin/cf_swift.sh guards origin/main` | 0 (all 14 guards 0) |
| `git diff --check` | 0 |

## Work packages
| WP | Title | Stage | Safety-critical | Status | Compiled | Tested | Reviewer | Commit | Notes |
|---|---|---|---|---|---|---|---|---|---|
| WP-00 | Branch, baseline | 1 | | done | build 0 | suite 0 | n/a | (this commit) | worktree `/Users/nishithnand/Code/Chronoframe-wt-protected` (D-PRF-101) |
| WP-01 | Matcher, configuration field, plan count | 1 | | todo | | | | | |
| WP-02 | Planner rules | 1 | **yes** | todo | | | | | orchestrator reads `DeduplicationPlanner.swift` in full |
| WP-03 | Folder rules store, resolver, builder | 1 | | todo | | | | | four call sites compile only with `folderRules:` |
| WP-04 | Session store | 1 | **yes** | todo | | | | | one test per plan entry point |
| WP-05 | Engine guard | 1 | **yes** | todo | | | | | executor not edited |
| G1 | INV-35, coverage scope | 1 | | todo | | | n/a | | |
| WP-06a | Card, AppState wiring, blocked line | 1 | | todo | | | | | |
| WP-06b | Lock, disabled Delete, shortcut, footer | 1 | | todo | | | | | |
| WP-07 | Documentation, strings | 1 | | todo | | | | | |
| G2 | Stage 1 final, then HALT | 1 | | todo | | | n/a | | B-1 stays open by design |
| WP-08 | Preference model, rules, configuration | 2 | | gated | | | | | |
| WP-09 | Comparator | 2 | **yes** | gated | | | | | golden test with empty preference |
| WP-10 | Keeper reason, Preferred Folders section | 2 | | gated | | | | | |
| WP-11 | Documentation, strings | 2 | | gated | | | | | |
| G3 | Stage 2 final | 2 | | gated | | | n/a | | |

## Planning log
- 2026-12-06: **plan-writing session** (planning only: no code, no commit, no branch switch, no build or test run; branch stayed `feature/find-and-account` at 58f4f350, where this folder is untracked beside `docs/plan/batch-clock/` and `docs/plan/guardian-verify/`, which belong to other sessions and were not touched). Commands run: `git fetch -q origin main` (refreshes the `origin/main` ref only; it stayed d3ad03fe), `git log`, `git status`, `git branch`, `grep`, `sed`, `wc`, `ls`. Read: `CLAUDE.md`, `AGENTS.md`, `docs/plan/next-half/README.md`, `AGENT_RULES.md`, `ORCHESTRATOR_KICKOFF.md`, the seven `find-and-account` files (structure and depth model; CONTRACTS read to line 120), `docs/plan/dedupe-persistence/IMPLEMENTATION_PLAN.md` and `DECISIONS.md`, `docs/plan/guardian-verify/IMPLEMENTATION_PLAN.md`, `DECISIONS.md` and `CONTRACTS.md` C-09 (working-invariant-id convention), `docs/plan/release-2.1/PROGRESS.md`, and the sources named in `CONTRACTS.md` "Facts": `DeduplicationPlanner.swift` (full), `DeduplicateModels.swift`, `DuplicateClusterer.swift:155–272`, `ClusterAnnotator.swift:60–130`, `DeduplicateScanner.swift:360–575`, `DeduplicateSessionStore.swift:150–640, :880–950`, `DeduplicateExecutor.swift:40–140`, `DeduplicateEngine.swift:200–262`, `FreeDedupeBatchPlanner.swift:1–38`, `DeduplicatePairDetector.swift` (grep), `DeduplicateReviewSnapshot.swift:95–133`, `DeduplicateReviewSnapshotStore.swift:1–60`, `PreferencesStore.swift:225–250`, `AppState.swift:835–880`, `DeduplicateView.swift:505–600, :1050–1066`, `ClusterDetailPane.swift:596–640`, `script/check_agents_invariants_have_tests.sh`, `cf_swift.sh guards`. Not read: `ClusterListPane.swift`, `RapidTriageView.swift`, `DeduplicateEngine.swift` outside `:200–262`; WP-04, WP-06b and WP-10 list them as reads.
- 2026-12-06: owner answered four questions, all the recommended option: same plan with the orchestrator halting at a stage gate (D-PRF-02); a protected copy is the keeper of an exact group (D-PRF-03); card plus group-detail shortcut (D-PRF-04); preference for exact groups only, below the partner rule (D-PRF-05).
- 2026-12-06: gaps the session resolved without asking, all in `DECISIONS.md`: protection lives in the configuration (D-PRF-10), matching rule (D-PRF-11), relative storage (D-PRF-12), fail closed on an unreadable list (D-PRF-13), **a missing protected folder blocks commit (D-PRF-14, a proposal)**, engine second layer with the executor untouched (D-PRF-15), pair carve-out (D-PRF-19), preference set unordered (D-PRF-23), exact-group order with a preference (D-PRF-24), working invariant id 35 (D-PRF-27).
- 2026-12-06: **Findings that change the card (B7).** (1) `folderPriority` exists but applies only to exact videos and only to `additionalSources`, which no UI sets, so the card's "keeper-priority substrate" is smaller than the card says: preference is new comparator work (WP-09), not a hookup. (2) Pairs, sidecars and edited variants never span directories, so a subfolder prefix protects a unit by construction; the card's "unit that contains one" clause is built as a second layer and proved with hand-built cross-directory candidates. (3) The card says "refuses any destructive target", but without a keeper rule a protected copy of an exact group would leave both copies standing when the suggested keeper is the outside one; D-PRF-03 fixes that. (4) The next-half README still says `AGENTS.md` has no INV-30; the find-and-account branch (which #315 merges) adds it, so after #315 the ids 30 to 32 are taken and 33 is claimed by guardian-verify. WP-00 step 2 re-checks that 35 is free.
- 2026-12-06: second round of owner answers, all the recommended option: D-PRF-14 approved (missing protected folder blocks removal); D-PRF-10 to D-PRF-30 approved as written (D-PRF-32); working invariant id 35 confirmed; no app smoke (D-PRF-31). The plan is ready to run; the only open items are B-1 (stage gate, by design) and B-2 (#315 not yet merged).
- 2026-12-06 00:2x PST: **run attempt 1, stopped at WP-00.** `git fetch origin main` exit 0; #315 present (3bd8f632). Created `feature/protected-folders` at 3bd8f632, unset upstream, then found another Claude session active in the same checkout (takeout-dates suite running) and a batch-clock commit on `feature/takeout-dates`; switched back to `feature/takeout-dates` (65cb1076) so that session keeps its branch. No baseline build or suite run, no commit, nothing staged. See `BLOCKED.md` B-3. Branch `feature/protected-folders` exists with no commits; resume with `git switch feature/protected-folders` once the checkout is free (WP-00 step 1 is then already done).
- 2026-12-06: **run attempt 2, WP-00 done in a worktree.** Owner instructed "Create a worktree instead" after attempt 1 hit B-3. `git worktree add /Users/nishithnand/Code/Chronoframe-wt-protected feature/protected-folders` exit 0 (extensions.worktreeConfig not set before or after). Plan folder copied into the worktree (the main checkout's untracked copy is left in place). Worktree must be removed before finishing: `git worktree remove` (D-PRF-101).
