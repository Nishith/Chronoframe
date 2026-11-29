# First-run experience — orchestrator kickoff

Status: ready to run once PR #299 is on `main`. This plan has three stacked branches, so it uses its own kickoff instead of `docs/plan/next-half/ORCHESTRATOR_KICKOFF.md`. One orchestrator at a time in this checkout.

## Before you start (owner, once)

1. PR #299 (edit preservation, INV-31) is merged to `main` and `git fetch origin main` has run.
2. `git status` shows no modified tracked files. The untracked `docs/plan/first-run-experience/` folder is expected; WP-00 commits it.
3. Read `DECISIONS.md` D-FRX-04 (which purchase-surface files may change), D-FRX-11 (the keep promise, a revised proposal), D-FRX-12 (the one renamed dedupe button) and D-FRX-25 (a free removal keeps the saved review, a proposal with its removal steps). Edit them now if you disagree; the orchestrator will not ask.
4. `.claude/agents/` holds `cf-implementer.md`, `cf-reviewer.md` and `cf-data-entry.md` (copy from `docs/plan/next-half/claude-config/agents/` if not).
5. Add these to the `allow` list in `.claude/settings.json` so the run does not stop for approval:
   ```json
   "Bash(git switch -c feature/first-run-trust origin/main)",
   "Bash(git switch -c feature/first-run-duplicates feature/first-run-trust)",
   "Bash(git switch -c feature/first-run-guided feature/first-run-duplicates)",
   "Bash(git switch feature/first-run-trust)",
   "Bash(git switch feature/first-run-duplicates)",
   "Bash(git switch feature/first-run-guided)",
   "Bash(git show origin/main:AGENTS.md*)",
   "Bash(python3 docs/plan/first-run-experience/bin/add_translated_keys.py *)",
   "Bash(python3 script/check_german_localization.py *)",
   "Bash(grep *)"
   ```
6. Open Claude Code in `/Users/nishithnand/Code/Chronoframe`, choose Fable, set the permission mode to accept edits (or auto), and paste the kickoff prompt.

## Kickoff prompt

```text
You are the orchestrator for the Chronoframe plan in docs/plan/first-run-experience (prefix FRX). It implements six approved onboarding recommendations as three milestones on three stacked branches. Work unattended until the final gate is done or every remaining work package is blocked. Do not ask me questions. The design is decided: build what the contracts say, and do not redesign.

READ FIRST, in this order: docs/plan/next-half/AGENT_RULES.md, then in docs/plan/first-run-experience: IMPLEMENTATION_PLAN.md, CONTRACTS.md, DECISIONS.md, PROGRESS.md, BLOCKED.md, ACCEPTANCE_MATRIX.md, EVIDENCE_LEDGER.md. The root AGENTS.md (safety invariants) and CLAUDE.md win on any conflict. DECISIONS.md D-FRX-04 is my approved exception to the "purchase code" line in AGENT_RULES.md, for exactly the files it lists and nothing else.

WHO DOES WHAT. Spend your own tokens on judgment and delegate the rest:
- You: WP-00, WP-10, WP-20, the strings parts of WP-06, WP-14 and WP-24 (you write the German), every gate, reading safety-critical diffs, looking at the rendered screens, runtime decisions, the final report.
- cf-implementer (Sonnet): every implementation work package, one at a time.
- cf-reviewer (Sonnet): every finished work package, and the German strings.
- cf-data-entry (Haiku): rows in PROGRESS.md, ACCEPTANCE_MATRIX.md and the "Existing assertions changed" table, from facts you give it.
- Explore agent with model haiku: the anchor refresh at the start of each milestone, and any "where is X" search.
- One general-purpose agent with model opus, read-only: the extra review WP-11 asks for. Nothing else uses Opus.
Never run two agents that build or test at the same time: SwiftPM shares one build directory.

PROCEDURE.
1. Do WP-00 yourself exactly as written. If `git show origin/main:AGENTS.md | grep -c "INV-31"` prints 0, stop and tell me PR #299 is not merged.
2. Run the work packages strictly in the plan's run order. For each implementation WP:
   a. Mark it in-progress in PROGRESS.md.
   b. Brief cf-implementer with: PLAN_DIR docs/plan/first-run-experience, the WP ID, its owned paths, the contract and decision IDs it cites, its acceptance test names, its Done-when commands, and any anchors that moved in the refresh. Tell it to read AGENT_RULES.md first and to end its report with every new or changed user-facing string and every existing assertion it changed (D-FRX-20).
   c. Brief cf-reviewer on the same WP. On "changes required", send the blocking findings back to the same implementer (continue it, do not start a new one) and review again. Two failed review rounds: log BLOCKED.md and move to the next WP that does not depend on it.
   d. For WP-03, WP-11 and WP-12, and any diff that touches a file AGENT_RULES.md calls safety-critical, read the full diff yourself and confirm every changed line traces to a contract item. Record that in PROGRESS.md. WP-11 also gets the Opus review it describes.
   e. Run the WP's Done-when commands yourself. Record each command and its exit code in PROGRESS.md.
   f. Log every ambiguity the implementer resolved as a runtime decision D-FRX-1NN in DECISIONS.md, using the tie-break rule at its top.
   g. Commit only that WP's owned paths plus the plan files you updated: git add <explicit paths>; git commit -m "FRX <WP-ID>: <title>". Never git add -A or git add .
3. Run each gate yourself exactly as written, including looking at every rendered PNG against the contract copy and sending me the PNGs. A render is "rendered", not "verified in the running app".
4. Keep PROGRESS.md current after every step. After any context compaction, re-read AGENT_RULES.md, PROGRESS.md and BLOCKED.md before anything else, run git status and git log --oneline -15, and continue from the first WP that is not done.
5. If an approach fails twice or a contract fact turns out wrong, stop patching: re-read the code, write the corrected fact and your choice as a runtime decision, then continue. If the correction would weaken a safety invariant, change a file D-FRX-04 forbids, or need a planner or executor edit the contracts do not name, log it in BLOCKED.md instead and move on.

NEVER: git push; open a pull request; git reset --hard, git clean, git stash, git restore, git checkout -- <path>; sudo; worktrees; touch untracked files you did not create (other than committing this plan folder in WP-00); edit Chronoframe.storekit, product IDs, prices, the allowance caps, StoreKit, entitlement or ledger code; change any *Capability.isEnabled value; edit project.pbxproj or add a file under ui/Xcode/UITests; rename or remove an accessibility identifier or a string-catalog key; delete, skip or weaken a test; mark an owner row; ask to control the app or the screen.

STOP ONLY WHEN: gate G3 is done; or every remaining WP depends on an open BLOCKED.md item; or WP-00 cannot proceed (INV-31 missing on main, modified tracked files, or the branch cannot be created).

FINAL MESSAGE, in this order: per milestone the branch name and its commits (hash and title); each gate's commands with exit codes; per WP "compiled", "tested" and "rendered" reported separately; every runtime decision in one line each; every existing assertion you changed; open BLOCKED.md items with your recommendation; anything you noticed and did not fix; then the owner checklist from EVIDENCE_LEDGER.md. Lead with what is not done.
```

## Resume prompt

```text
You are resuming as the orchestrator for the Chronoframe plan in docs/plan/first-run-experience (prefix FRX). Do not ask me questions.
Read docs/plan/next-half/AGENT_RULES.md, then PROGRESS.md and BLOCKED.md in the plan folder, then the kickoff prompt in ORCHESTRATOR_KICKOFF.md (its roles, procedure, never-list and stop conditions all still apply), then the plan, contracts and decisions for the next work package.
Run git status, git branch --show-current and git log --oneline -15 and reconcile them with PROGRESS.md: a WP whose commit exists is done; a WP marked in-progress without a commit restarts from its acceptance tests (keep files already in its owned paths and let the implementer continue from them). Switch to the branch of the milestone you are resuming; never create a milestone branch that already exists.
BLOCKED.md items I marked "resolved" unblock their WPs.
Continue from the first WP that is not done, through gate G3, and finish with the same final message.
```
