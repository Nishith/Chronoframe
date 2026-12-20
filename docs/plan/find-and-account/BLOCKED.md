# Find and account — blocked items

Status: one open item (B-1); it does not block a work package. B-2 resolved on 2026-12-19.

Entry format: see "Blocked items" in `docs/plan/next-half/AGENT_RULES.md`. Only Nishith marks an item resolved.

### B-1 — App smoke check not done (G2 step 4)
- **WP:** G2
- **Command:** request to control the Chronoframe app (`request_access`, apps: Chronoframe)
- **Error:** `denied: com.nishith.chronoframe, reason user_denied`
- **Tried:** one access request, with a reason stating it would use a development build, temporary folders and an isolated home. Not retried. As a partial substitute, a command-line copy on temporary folders, recorded in `evidence/cli-run.md`; it shows the record on disk, not the sheet or Find a Photo.
- **Options:** 1) Nishith runs owner rows H-FAA-1 and H-FAA-2, which cover the same two screens. 2) Nishith allows app control in a later session and the orchestrator takes the two screenshots.
- **Recommendation:** option 1; the owner rows are needed anyway and cover more.
- **Status:** open

### B-2 — WP-09 needed two review rounds and an orchestrator fix
- **WP:** WP-09
- **Command:** `cf-reviewer` on WP-09, rounds 1 and 2
- **Error:** round 1 "changes required" (the old root's indexed mark survived a move, losing rows after a rename back). Round 2 "changes required" on two refinements the orchestrator had added in round 1: the "hide an older failure after a later copy" rule used a correlated subquery that the reviewer measured at 71 s on 80,000 rows, and the legacy-receipt cleanup could delete rows that came from an outcome record under another root.
- **Tried:** round 1 fixed by the implementer. After round 2, under the "failed the same WP twice" rule, the orchestrator applied the reviewer's two specific fixes itself in `MediaLookupIndex.swift` (a window column instead of the subquery; old roots taken from `IndexedRecords`) and added `testLegacyReingestNeverRemovesRowsThatCameFromAnOutcomeRecord`. That test was written after the fix and was not seen failing first. A third review of the orchestrator's change was requested; its verdict is in `PROGRESS.md`.
- **Options:** 1) Accept WP-09 as committed. 2) Ask for the two refinements (D-FAA-233, D-FAA-234) to be removed, leaving only the approved rename fix.
- **Recommendation:** option 1 if the third review approves; the refinements fix real duplicate and misleading rows.
- **Owner answer (2026-12-01):** accept as built (D-FAA-250). Status below is left for Nishith to change.
- **Status:** resolved (owner's mark, 2026-12-19: accept as built, D-FAA-250)
