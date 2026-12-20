# Protected folders, then keeper preference — blocked items

Status: one open item, B-1 (stage 2 is gated; tracked on chronoframe-planning#75). B-2 and B-3 resolved on 2026-12-20.

Entry format: see "Blocked items" in `docs/plan/next-half/AGENT_RULES.md`. Only Nishith marks an item resolved.

### B-1 — Stage 2 (keeper preference) is gated
- **WP:** WP-08, WP-09, WP-10, WP-11, G3
- **Command:** none (a scope gate, not a failure)
- **Error:** none
- **Tried:** n/a. The owner chose on 2026-12-06 that the orchestrator runs stage 1 and halts (D-PRF-02).
- **Options:** 1) Record the stage 1 owner rows (`EVIDENCE_LEDGER.md` H-PRF-1 to H-PRF-7), mark this item resolved and change `DECISIONS.md` D-PRF-GATE to `open, <date>`; the resume prompt then runs stage 2 on the same branch. 2) Merge stage 1 first and run stage 2 on a new branch from `main`; edit D-PRF-01 and this plan's branch name first. 3) Decide not to build stage 2 for 2.1; mark this item resolved with a note and strike WP-08 to G3 in `PROGRESS.md`.
- **Recommendation:** option 1 after H-PRF-1 to H-PRF-3 pass on a real library; stage 2 reuses stage 1's card and rules file, so a separate branch only adds a rebase.
- **Status:** open

### B-2 — Base branch not ready: PR #315 is not on `main`
- **WP:** WP-00
- **Command:** `git log origin/main --oneline --grep='#315'`
- **Error:** printed nothing on 2026-12-06; `origin/main` was d3ad03fe (#313)
- **Tried:** `git fetch -q origin main`; `git log origin/main --oneline -1`
- **Options:** 1) Wait for #315 to merge, then run WP-00. 2) Stack on `feature/find-and-account` and edit D-PRF-01 and WP-00 first; this plan touches none of its files except `AppState.swift`, both `.xcstrings`, `CLAUDE.md` and `docs/plan/release-2.1/PROGRESS.md`, so a later rebase is mechanical.
- **Recommendation:** option 1; the owner asked for `main` after #315 and nothing in this plan needs the stack.
- **Status:** resolved (owner's mark, 2026-12-20: #315 merged 2026-12-06)

### B-3 — Checkout is in use by another session; WP-00 not run
- **WP:** WP-00
- **Command:** `git switch -c feature/protected-folders origin/main` (ran 2026-12-06 ~00:23 PST; reverted ~00:25 with `git switch feature/takeout-dates`)
- **Error:** none from git. `ps` showed another Claude Code session in this same checkout running `docs/plan/next-half/bin/cf_swift.sh suite > .tmp/tko/wp00-suite.log` (takeout-dates WP-00 baseline), and `feature/takeout-dates` had just received commit 65cb1076 `BCL WP-00: plan` (batch-clock plan). Switching branches moved that session's HEAD under it. `feature/protected-folders` was created at 3bd8f632 (= `origin/main`, #315 present, upstream unset) with no commits and still exists; the checkout is back on `feature/takeout-dates` at 65cb1076.
- **Also:** WP-00 precondition "no modified tracked files" fails: `docs/plan/next-half/README.md` has an unrelated uncommitted owner edit (guardian-verify status, +2/-1 lines). Not touched, never staged.
- **Tried:** `git fetch origin main` (exit 0; #315 is 3bd8f632 on `origin/main`); branch create (exit 0); `git branch --unset-upstream` (exit 0); stopped before steps 2 to 4 because baseline build and suite share `ui/.build` and one HEAD with the other session.
- **Options:** 1) Finish or stop the takeout-dates run (and settle the README edit by committing or reverting it), then rerun this plan's kickoff in the same checkout. 2) Give each orchestrator its own clone (`git clone` of this repo), which `AGENT_RULES.md` does not forbid; it forbids worktrees. 3) Allow `git worktree` for this plan, which needs an explicit owner decision because `AGENT_RULES.md` and the Antigravity rule say never.
- **Recommendation:** option 1; one orchestrator per checkout is what the plans assume (one HEAD, one build directory).
- **Status:** resolved (owner's mark, 2026-12-20: stage 1 was built in its own worktree and merged in #320 on 2026-12-11)
- **Update 2026-12-06:** owner chose a worktree (D-PRF-101); WP-00 and later WPs run there. Left open for the owner to mark resolved.
