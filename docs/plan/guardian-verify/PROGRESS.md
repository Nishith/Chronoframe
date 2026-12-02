# Verify my archive (B9) — progress

Worktree `/Users/nishithnand/Code/Chronoframe-gvf`, branch `feature/guardian-verify`, base `origin/main` d3ad03fe. After a context compaction: re-read `docs/plan/next-half/AGENT_RULES.md`, this file and `BLOCKED.md`, confirm `git rev-parse --show-toplevel` is the worktree, continue from the first WP that is not done.

## State
Plan approved 2026-12-02 (owner answers in `DECISIONS.md`).

| WP | Title | State | Commit | Notes |
|---|---|---|---|---|
| WP-00 | Plan and baseline | done | 05c6fbf8 | build exit 0; suite exit 0 (2814 test cases passed, 0 failed) |
| WP-01 | Capability, sidebar case, baseline planner, receipt reader | done | 7d8b9138 | safety-critical; compiled + tested |
| WP-02 | Change log, report builder, CSV | done | | |
| WP-03 | Verify engine | done | 16b7d5e7 | safety-critical; compiled + tested |
| WP-04 | Verify store and preferences | done | f1b35e74 | export refusal safety-critical |
| G1 | INV-33, guard script, coverage scope | done | | |
| WP-05 | Verify workspace in the app | done | f1a12594 | reviewer approved; 5 test classes, 4 guards, build, xcode, diff-check all 0 |
| WP-06 | Documentation and strings | done | 17aba802 | review changes applied; 55 keys added (46 app, 9 core), 0 lost or changed; loc build 0, German check 0, SwiftPM build 0, diff-check 0 |
| G2 | Final gate and app check | done (app check blocked, B-1) | (this commit) | suite 0 (2925/0), coverage 0 (96.28%), invariants 0, guards 0, xcode 0, loc build 0, German check 0, diff-check 0 |

## Log
- 2026-12-02: worktree created from origin/main d3ad03fe; upstream unset. Phase 0 read AGENT_RULES, next-half README (B9), release-2.1 tracker, product review, AGENTS INV-23 to INV-32, SAFETY_AND_RECOVERY Guardian section, the Guardian Core/AppCore/App sources and the FAA plan (via `git show`). Plan written; 8 questions asked; answers recorded.
- 2026-12-02: WP-00 baseline `cf_swift.sh build` exit 0; `cf_swift.sh suite` exit 0.
- 2026-12-02: WP-01 implemented (cf-implementer), reviewer verdict approved (adversarial). Orchestrator diff review: every changed line in GuardianVerifyBaseline.swift and GuardianVerifyCapability.swift traces to C-01/C-02; ProfileModels.swift change is SidebarDestination only; App switch edits are the minimal `.verify` cases; three exact-list tests extended, none weakened. Gates run by orchestrator: `cf_swift.sh test ChronoframeCoreGuardianVerifyBaselineTests` 0, `cf_swift.sh build` 0, `git diff --check` 0.
- 2026-12-02: WP-02 implemented; review approved with 3 follow-ups (D-GVF-106, test gaps) applied by the same implementer and re-checked by the orchestrator. Gates: `cf_swift.sh test ChronoframeCoreGuardianVerifyReportTests` 0 (18 tests), `cf_swift.sh build` 0, `git diff --check` 0.
- 2026-12-02: WP-03 implemented; adversarial review approved; follow-ups D-GVF-117/118 and two tests applied by the same implementer (seen failing first). Orchestrator diff review: every write in SwiftGuardianVerifyEngine.swift is under the resolved state directory (manifest store, durablyWrite); no library write, no Mirror/Restore reference; GuardianPaths.swift change is `verifyChangeLogURL` only; each changed line traces to C-05 or a logged decision (D-GVF-109 to 120). Gates: `cf_swift.sh test SwiftGuardianVerifyEngineTests` 0 (21 tests), `cf_swift.sh test ChronoframeCoreGuardianScanTests` 0, `cf_swift.sh build` 0, `git diff --check` 0.
- 2026-12-02: WP-04 implemented; follow-up D-GVF-121 (relaunch catch-up); adversarial review approved (export refusal probed against the real filesystem); pinning tests, generation-guard tests and D-GVF-124 added by the same implementer; export canonicalisation rewritten (D-GVF-123) and read in full by the orchestrator: `realpath` on the deepest existing ancestor, only non-existent components appended, unresolvable paths refused; every line traces to C-06 or D-GVF-121 to 126. Gates: `cf_swift.sh test GuardianVerifyStoreTests` 0 (34 tests), `PreferencesStoreTests` 0, `GuardianStoreTests` 0, `cf_swift.sh build` 0, `script/check_no_await_in_xctassert.sh` 0, `git diff --check` 0.
- 2026-12-02: G1. INV-33 appended to AGENTS.md after INV-32; `script/check_verify_never_reaches_mirror_or_restore.sh` added (exit 0 on the branch; exit 1 on a scratch copy with an injected `GuardianMirrorPlanner()`, comment lines ignored), wired into `.github/workflows/ci.yml` and `cf_swift.sh guards`; `GuardianVerifyBaseline`, `GuardianVerifyReport` added to MEANINGFUL_BASENAMES. Gates: `script/check_agents_invariants_have_tests.sh` 0 (32 invariants tagged), `cf_swift.sh suite` 0 (0 failed cases), `cf_swift.sh coverage` 0 (meaningful 96.32%; GuardianVerifyBaseline 98.4%, GuardianVerifyReport 97.9%), `git diff --check` 0. Noted: one deprecation warning (`String(cString:)`) in GuardianVerifyStore.swift; not an error.
