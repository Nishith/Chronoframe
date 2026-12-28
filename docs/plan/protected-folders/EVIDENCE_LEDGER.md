# Protected folders, then keeper preference — evidence ledger

Status: plan written 2026-12-06. No owner row is run. Only Nishith marks a row. Use a **copy** of a real library or a disposable folder, never the only copy of anything; Deduplicate moves files to the Trash and the receipt can restore them (Run History → Revert), but do not rely on that for irreplaceable files.

## Owner rows

| Row | What to run | Pass when | Status | Evidence |
|---|---|---|---|---|
| H-PRF-1 | Copy a real library subset (a few thousand files) to a test folder that has a curated subfolder, for example `Best Of`, whose photos also exist as exact copies in other folders. Before: `find "<test>/Best Of" -type f \| wc -l`. In Deduplicate: Add Folder… → `Best Of`; Start Scan; Accept every group; look at the footer; Move to Trash. After: the same `find`, then `find "<test>" -type f \| wc -l` | The `Best Of` count is identical before and after; no `Best Of` file is in the Trash or the new `dedupe_audit_receipt_*.json` (`grep -c "Best Of" <test>/.organize_logs/dedupe_audit_receipt_*.json` prints 0 for the removed paths); the footer says how many files were kept because of the protected folder | todo-hardware | command output + footer screenshot; agent-run 2026-12-28, awaiting owner: safety pass, footer count fails (#109) |
| H-PRF-2 | In an exact group with one copy in `Best Of` and one outside, before touching any choice | The `Best Of` copy shows the lock and Keep; the outside copy is pre-marked Delete and the star is on the protected copy; in a near-duplicate group with a `Best Of` member nothing is pre-marked Delete | todo-hardware | 2 screenshots; agent-run 2026-12-28, awaiting owner: not as written (near-copy groups pre-mark, D-PRF-03) |
| H-PRF-3 | Rename `Best Of` to `Best Of 2` in Finder, reopen Deduplicate. Then try Add Folder… with the dedupe folder itself, with a folder outside it, with an alias, with `Best Of` again. Then remove the missing entry and add `Best Of 2` | After the rename: the card says it can't find the folder, the commit buttons are disabled with the paused line, nothing in the Trash changed. Each refused add shows its plain message. After re-adding: commit works | todo-hardware | screenshots; agent-run 2026-12-28, awaiting owner: partial: greyed-out fails (#128), add refusals not run |
| H-PRF-4 | In `Best Of` keep a RAW+JPEG pair and an `.xmp`; put identical copies of the JPEG outside; scan and commit | The pair and the sidecar are still there afterwards and never listed in the receipt; the outside JPEG copy follows the carve-out (stays when its own RAW partner is outside and the protected copy has none) | todo-hardware | `ls` before and after; agent-run 2026-12-28, awaiting owner: pass |
| H-PRF-5 | Add a protected folder, quit and reopen the app, open Deduplicate; then scan, mark a file Delete, pause; add its folder as protected from the group detail ("Protect This Folder") without rescanning; reopen a saved review made before the folder was protected | The list is still there after relaunch; the pause-and-protect case turns that file to Keep immediately and the footer count updates; a restored saved Delete on a now-protected file reads Keep | todo-hardware | screenshots; agent-run 2026-12-28, awaiting owner: partial: restored saved Delete only unit-tested |
| H-PRF-6 | VoiceOver through the card, a protected row, "Protect This Folder" and the footer line, English and German | Labels read folder, state and action; no clipped German label; the lock is not the only cue (Differentiate Without Color) | todo-hardware | note; agent-run 2026-12-28, awaiting owner: not verified |
| H-PRF-7 | UI-test lane: `xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -destination "platform=macOS" test` | Exit 0, including `testAccessibilityAuditAcrossScenarios` | todo-hardware | command output; UI-test lane not run (automation mode timed out) |
| H-PRF-8 | Stage 2: add `Albums` as a preferred folder, scan a folder with exact copies in `Albums` and elsewhere; then change the preferred folder with a review open | The `Albums` copy is the suggested keeper of each exact group; the open review is not re-ranked; the next scan is | gated | screenshot |
| H-PRF-9 | Stage 2: an exact group where the non-preferred copy owns a RAW partner and the preferred copy has none | The copy with the partner is still suggested (INV-14 first); a group where both or neither have a partner follows the preferred folder | gated | screenshot |

## Plan-session evidence (2026-12-06)
Read-only facts the plan rests on. Nothing here is a build or test result.

| Row | Fact | How it was read |
|---|---|---|
| P-1 | `DeduplicationPlanner.plan` has 6 production call sites, its two preview entry points have 2 more, and `plan(` has 69 test call sites | `grep -rn "DeduplicationPlanner\.\(plan\|suggestedDecisions\|automaticDecisions\)(" ui/Sources`; per-file `grep -c` over `ui/Tests` |
| P-2 | `makeDeduplicateConfiguration(destinationPath:)` is called from `AppState.swift` (2), `DeduplicateView.swift`, `UITestAppStateFactory.swift` | `grep -rn` |
| P-3 | Pair, sidecar and edited-variant matching is per parent directory | `grep` and `sed` of `DeduplicatePairDetector.swift` |
| P-4 | `folderPriority` is used only by `isPreferredVideoKeeper`; `additionalSources` has no UI | `grep` of `DuplicateClusterer.swift`, `DeduplicateScanner.swift`, `Sources/ChronoframeApp` |
| P-5 | `origin/main` is d3ad03fe and has no #315 | `git log origin/main --oneline --grep='#315'` printed nothing |
| P-6 | The invariant script takes numeric ids only; 33 is claimed by `feature/guardian-verify` | `script/check_agents_invariants_have_tests.sh`; `docs/plan/guardian-verify/CONTRACTS.md` C-09 |
