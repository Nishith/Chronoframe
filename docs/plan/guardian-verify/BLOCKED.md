# Verify my archive (B9) — blocked items

Format: `docs/plan/next-half/AGENT_RULES.md` "Blocked items". Only Nishith marks an item resolved. Refreshed 2026-12-05: B-1 carries over; B-2 is open now; the orchestrator creates B-3 and later numbers only if a WP-00 stop condition fires.

### B-1 — G2 app check not run (no screen-control approval)
- **WP:** G2
- **Command:** computer-use `request_access` for `com.nishith.chronoframe` (DEBUG build `.tmp/ChronoframeDerivedData/Build/Products/Debug/Chronoframe.app`, launched with `CFFIXED_USER_HOME=/private/tmp/gvf-appcheck/home` on 12 synthetic PNGs in `/private/tmp/gvf-appcheck/Archive`)
- **Error:** "No response to the app access request within the time limit, and its approval card has closed." (owner working over Remote Control)
- **Tried:** one request with a message to the owner; the card timed out. No retry without the owner.
- **Options:** 1) Owner approves screen control in a later session and the orchestrator captures the four states (not tracked, tracked, flipped byte found, CSV). 2) Owner runs the same steps by hand and drops screenshots in `evidence/`.
- **Recommendation:** Option 1: rerun the app check before merge; fixtures and launch line are ready.
- **G3 attempt (2026-12-06):** no computer-use tool was loaded in the orchestrator session (only a tool search turned up nothing matching screen control), so no access request could be made despite the pre-grant. Not retried; nothing marked verified. The worktree (and its DEBUG build) is removed at the end of the run (D-GVF-162); rebuild with `docs/plan/next-half/bin/cf_swift.sh xcode` on `feature/guardian-verify` to run the check.
- **Status:** open

### B-2 — Base not ready: PR #315 (find-and-account) is not merged
- **WP:** WP-00
- **Command:** `gh pr list --state all --limit 6` (2026-12-05)
- **Error:** `315	Find and account: Copy Summary, See Every File, Find a Photo	feature/find-and-account	OPEN`
- **Tried:** nothing; planning session only. WP-00 must not start from a base that lacks #315, or the catalogs and `TECHNICAL.md` would conflict a second time at merge.
- **Options:** 1) Wait for #315 to merge, then run the kickoff. 2) Stack on `feature/find-and-account` (edit D-GVF-150 first; the merge recipe is the same but the base ref changes and the branch must be re-merged after the squash).
- **Recommendation:** option 1; Verify does not depend on find-and-account's code, so waiting costs only ordering.
- **Status:** resolved (owner's mark, 2026-12-20: #315 merged 2026-12-06)

### B-3 — Shared checkout taken over mid-WP-00 by another session
- **WP:** WP-00 (after step 4, before step 5)
- **Command:** `python3 docs/plan/first-run-experience/bin/add_translated_keys.py ui/Sources/ChronoframeApp/Resources/Localizable.xcstrings docs/plan/guardian-verify/strings/app.json` (2026-12-06)
- **Error:** `FileNotFoundError: [Errno 2] No such file or directory: 'docs/plan/guardian-verify/strings/app.json'`. Cause: `git reflog` shows `HEAD@{0}: checkout: moving from feature/guardian-verify to feature/batch-clock` right after this run's merge commit; another Claude session (pid 9708, `cf_swift.sh build`, `swift-build` pid 9714) switched the normal checkout to `feature/batch-clock` and is building in the shared `ui/.build`.
- **Tried:** nothing that touches the tree. Did not switch back (would pull the tree from under the other build). No worktree (AGENT_RULES, D-GVF-151).
- **State left:** `feature/guardian-verify` = 37cbf670 `GVF WP-00: merge main after #315` (steps 1–4 done; four conflicts resolved, see PROGRESS). Backup ref `feature/guardian-verify-d3ad03fe` = d94aa503. Refreshed plan files are in `.tmp/gvf-plan-refresh/` (this file included). Uncommitted `docs/plan/next-half/README.md` edit is still in the working tree, untouched. Steps 5–8, WP-07, WP-08, G3 not started.
- **Options:** 1) Let the batch-clock session finish, then rerun this kickoff: on resume, `git switch feature/guardian-verify` and continue at WP-00 step 5 (merge commit exists; do not re-merge). 2) Approve a worktree for one of the two plans (needs a rule change and `git worktree remove` + `git config --unset extensions.worktreeConfig` afterwards).
- **Recommendation:** Option 1: run plan orchestrators in this checkout one at a time.
- **Owner instruction (2026-12-06):** work in an own worktree (option 2, D-GVF-162). The run continued in `/Users/nishithnand/Code/Chronoframe-gvf` from WP-00 step 5.
- **Status:** resolved (owner's mark, 2026-12-20: the build finished in its own worktree and merged in #316 on 2026-12-11)
