# Batch camera-clock correction — evidence ledger (owner rows)

Status: planned 2026-12-06. No row is run. Only Nishith marks a row. Use copies of real libraries and destination databases, never the originals.

| Row | What to run | Pass when | Status | Evidence |
|---|---|---|---|---|
| H-BCL-1 | A folder of at least 200 real photos from two cameras where one camera's clock was wrong by a known amount (or fake it: copy 200 photos and treat one camera's as wrong). In Preview & Copy choose "Fix Camera Clock…", pick that camera, "Shift Time" by the known offset. Screenshot the sheet. Apply, "Rebuild Preview", then copy to an empty temporary destination. Compare the sheet's "New Folder" for ten rows (including two that cross midnight) with `ls -R <destination>` | The sheet lists old date, new date, old folder and new folder for every row and scrolls past 250 rows; every compared row's folder matches; the copy button refuses until the preview is rebuilt; original files are unchanged (`shasum -a 256` before and after). Keep the screenshot: it is the press image | todo-hardware | screenshot + command output; agent-run 2026-12-28, awaiting owner: function pass, layout #117 |
| H-BCL-2 | After H-BCL-1's Apply: quit and reopen Chronoframe, open the same preview, press "Undo Last Batch". Then rebuild the preview. Repeat with ⌘Z in the same session | Both ways return every item to its original folder; an item you edited by hand between Apply and Undo keeps your edit and the message says how many were left as they are; the button disappears when there is no batch | todo-hardware | screenshot; agent-run 2026-12-28, awaiting owner: pass as written; #114, #116 |
| H-BCL-3 | Copy a real destination's `.organize_cache.db` made by the current release into a scratch destination that has the same source preview; open it in this build. Run `sqlite3 <scratch>/.organize_cache.db "PRAGMA table_info(ReviewOverrides); SELECT value FROM Meta WHERE key='schema_version';"` | Existing date and event edits still apply in the preview; the two new columns exist and the version reads `5` | todo-hardware | command output; agent-run 2026-12-28, awaiting owner: not run |
| H-BCL-4 | Photos from an iPhone taken between 23:00 and 01:00 local time while travelling in a zone that is not UTC. Shift them by 1 hour and by −1 hour | Each photo's new folder is the day it was taken in that zone after the shift (not the UTC day); the sheet and the rebuilt preview agree | todo-hardware | screenshot; agent-run 2026-12-28, awaiting owner: FAIL, #116 (wrong date saved without a rebuild between steps) |
| H-BCL-5 | A real RAW+JPEG pair and a real Live Photo pair from two models. Select only the JPEG, then only the camera model of the Live Photo | The RAW and the video are listed as "With …", get the same correction and land in the same folder as their partner; camera names read sensibly and videos group under "Unknown camera" | todo-hardware | screenshot; agent-run 2026-12-28, awaiting owner: not run |
| H-BCL-6 | VoiceOver through the sheet (English and German): correction fields, filters, one table row, Apply, Undo Last Batch. Read the sheet copy for the words "run", "revert", "metadata" and "safe to delete" | Each row reads its file, old date and folder, new date and folder; no clipped German label; none of those four words appears | todo-hardware | note; agent-run 2026-12-28, awaiting owner: FAIL in German, #118; VoiceOver not run |
| H-BCL-7 | UI-test lane: `xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -destination "platform=macOS" test`. Then open the sheet on a preview of about 20,000 files | Exit 0, including `testAccessibilityAuditAcrossScenarios`; the sheet opens in under 2 s and typing in a filter stays responsive | todo-hardware | command output; agent-run 2026-12-28, awaiting owner: partial: under-2-s bar and filter typing not shown; UI-test lane not run (automation mode timed out) |

G2 evidence collected 2026-12-06: migration smoke at docs/plan/batch-clock/evidence/migration-smoke.md; app smoke not done (D-BCL-124), left to H-BCL-1.

## Owner merge steps (the plan's session did not do these)

Do them on `feature/batch-clock` when you merge it, after the rows above you care about:

1. Pick the next free invariant number `N` (today the list ends at INV-32; another 2.1 branch may take 33 first).
2. Append the INV-BCL-A bullet from `CONTRACTS.md` C-06 to `AGENTS.md` under "## Safety Invariants" as `- **INV-N:** <text>`. If `AGENTS.md` describes the destination cache's tables, add `ReviewOverrideBatches` and `ReviewOverrideBatchItems`.
3. Rewrite the tests' markers: `git grep -l "AGENTS-INVARIANT-PENDING: BCL-A" -- ui/Tests | xargs sed -i '' 's|AGENTS-INVARIANT-PENDING: BCL-A|AGENTS-INVARIANT: N|'`, replacing `N`. Tests that already carry `// AGENTS-INVARIANT: 1` keep both lines.
4. Run `script/check_agents_invariants_have_tests.sh` (expect exit 0) and `git diff --check`; commit.
5. Update the row in `docs/plan/release-2.1/PROGRESS.md` and the status line in `docs/plan/next-half/README.md` (B6 shipped, PR number).
6. If another branch merged a schema version 5 first, see `BLOCKED.md` before merging this one.
