# Google Takeout dates — blocked items

Status: no open items. The plan has not started.

Entry format: see "Blocked items" in `docs/plan/next-half/AGENT_RULES.md`. Only Nishith marks an item resolved.

## Conditions that would become entries (not open now)

- **B-1 — PR #315 not merged at kickoff.** WP-00 stops here (D-TKO-01). The plan reads outcome-record and lookup-index code that exists only on that branch. Options: wait for the merge, or edit D-TKO-01 to stack on `feature/find-and-account`. Recommendation: wait.
- **App smoke check cannot be driven (G2 step 5).** FAA hit this as its B-1 (`user_denied` on app control). Owner rows H-TKO-2 cover the same screens.
- **A real export contradicts a name form (H-TKO-1).** For example a sidecar whose recorded `title` legitimately differs from the extracted file name. Per D-TKO-07 the response is a decision by the owner, not a loosened matcher; log it with the file names involved, never the photos.
- **Two failed review rounds on WP-02b or WP-03.** Both edit planning code; per `AGENT_RULES.md` log the findings and continue with the next independent WP (none depends on WP-02b except WP-03 and WP-04; WP-05 can run on the docs alone).

Template:

```
### B-<n> — <short title>
- **WP:** <id>
- **Command:** `<exact command>`
- **Error:** <exact text>
- **Tried:** <what, in order>
- **Options:** 1) … 2) …
- **Recommendation:** <one option, one sentence>
- **Status:** open | resolved (<commit or decision>)
```
