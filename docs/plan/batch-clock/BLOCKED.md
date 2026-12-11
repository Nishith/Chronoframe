# Batch camera-clock correction — blocked items

Status: none open. The plan was written without running code, so nothing could block it.

Entry format: see "Blocked items" in `docs/plan/next-half/AGENT_RULES.md`. Only Nishith marks an item resolved.

Entries the orchestrator should expect to write (not blockers yet):
- **WP-00** if PR #315 is not in `origin/main`: log it as B-1 and stop, because the branch cannot be created from the agreed base (D-BCL-01).
- **G2 step 5**: not a blocker. The owner decided (D-BCL-124) that the app smoke check is skipped; do not request app control and do not log a BLOCKED entry.
- **WP-01** if `OrganizerDatabase.swift` has a new migration 5 on the base: another 2.1 branch took version 5. Renumber this plan's migration to the next free version in `CONTRACTS.md` C-01 and in the WP-01 tests, and log it as a runtime decision, before writing code.
