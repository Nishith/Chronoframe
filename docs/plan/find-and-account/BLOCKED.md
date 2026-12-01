# Find and account — blocked items

Status: built; one open item. It blocks no work package: G2's automated steps all passed.

Entry format: see "Blocked items" in `docs/plan/next-half/AGENT_RULES.md`. Only Nishith marks an item resolved.

### B-1 — App smoke check not done (G2 step 4)
- **WP:** G2
- **Command:** request to control the Chronoframe app (`request_access`, apps: Chronoframe)
- **Error:** `denied: com.nishith.chronoframe, reason user_denied`
- **Tried:** one access request, with a reason stating it would use a development build, temporary folders and an isolated home. Not retried. As a partial substitute, a command-line copy on temporary folders, recorded in `evidence/cli-run.md`; it shows the record on disk, not the sheet or Find a Photo.
- **Options:** 1) Nishith runs owner rows H-FAA-1 and H-FAA-2, which cover the same two screens. 2) Nishith allows app control in a later session and the orchestrator takes the two screenshots.
- **Recommendation:** option 1; the owner rows are needed anyway and cover more.
- **Status:** open
