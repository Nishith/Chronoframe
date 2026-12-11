# Google Takeout dates — blocked items

Status: one open item (B-1, app smoke). Build finished through G2 on 2026-12-06.

Entry format: see "Blocked items" in `docs/plan/next-half/AGENT_RULES.md`. Only Nishith marks an item resolved.

## Open items

### B-1 — App smoke check cannot be driven (G2 step 5)
- **WP:** G2
- **Command:** G2 step 5 after `TKO_SMOKE_DIR=$PWD/.tmp/tko-smoke docs/plan/next-half/bin/cf_swift.sh test TakeoutFixtureBuilderTests/testBuilderWritesSmokeFolderWhenAsked` (exit 0; 31 files written to `.tmp/tko-smoke/Takeout/Google Photos/…`)
- **Error:** the orchestrator session has no tool that launches and drives a macOS app (no computer-use or app-control tool; only Chrome automation), so it cannot open Preview & Copy, filter, press "Use Google Takeout Date", Start Copying or Undo from History.
- **Tried:** 1) wrote the smoke fixture folder (above); 2) checked the available tools for app control (none).
- **Options:** 1) owner runs G2 step 5 by hand on `.tmp/tko-smoke` and saves `docs/plan/takeout-dates/evidence/preview-offer.png` and `preview-no-date.png`; 2) leave it to H-TKO-2, which covers the same screens on a real export.
- **Recommendation:** 1, because the fixture folder is ready and takes about five minutes; H-TKO-2 still runs on a real export.
- **Status:** open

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
