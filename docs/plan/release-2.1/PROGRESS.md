# Release 2.1 — tracker

Status (2026-12-19): every 2.1 feature row is merged (#315 to #320, #327, #328); 4 and 7 moved to 2.2. The Bug Trawl 2.1 fixes (60 items, [`../bug-trawl-2.1/`](../bug-trawl-2.1/)) merged in #334 to #340, with Guardian follow-ups in #342 and #344. Open engineering for 2.1: #345 to #348 (offer copy, unreachable dedupe folder, docs, UI-test flake) and chronoframe-planning#71 (Xcode 27 visual regressions, a release blocker). What remains is owner checks (section 2) and the release gates (section 3). The owner's to-do list is `OWNER_CHECKLIST.md` beside this file (local, not committed). 2.1 ships when every row in the three tables below is done; there is no date. Press outreach follows the release.

This file holds state and links only. Scope and order live in [`../next-half/README.md`](../next-half/README.md), "Release 2.1 scope and press lens". Detail lives in each plan folder, which stays the source of truth: when this file and a plan's `PROGRESS.md` disagree, the plan is right and this file is stale.

## How to update

- An orchestrator updates its feature row at each gate and when its PR merges, through the data-entry agent.
- Only Nishith moves an owner-check row to `pass` or `fail`; he records the result in the plan's `EVIDENCE_LEDGER.md` first, then the count here.
- Feature states, in order: `card` → `plan written` → `plan approved` → `in progress` → `built` (final gate passed on the branch) → `merged` → `verified` (owner rows for that feature pass in the running app). "Merged" never implies "verified".

## 1. Features

| # | Item | Plan folder | State | PR | Owner checks | Notes |
|---|---|---|---|---|---|---|
| 1 | Find and account (rank 4) | [`find-and-account/`](../find-and-account/) | merged | #315 | 0 pass, 0 fail, 7 open (H-FAA-5 result recorded in #319, awaiting owner) | Merged 2026-12-06. App smoke not done ([B-1](../find-and-account/BLOCKED.md)). Adds INV-30. |
| 2 | B9 Verify my archive | [`guardian-verify/`](../guardian-verify/) | merged | #316 | 0 pass, 0 fail, 11 open (H-GVF-1 to 11) | Merged 2026-12-11. `GuardianVerifyCapability` on in release (owner, 2026-12-12: leave it on). H-GVF rows run first and block the App Store build. Free. |
| 3 | B6 Batch camera-clock correction | [`batch-clock/`](../batch-clock/) | merged | #317 | 0 pass, 0 fail, 7 open (H-BCL-1 to 7) | Merged 2026-12-11. Not yet checked in the running app. |
| 4 | B11 Already-archived view in Photos import | `photos-archived-view/` (to create) | moved to 2.2 | — | — | Owner moved it to 2.2 on 2026-12-10. |
| 5 | B10 Takeout rescue | [`takeout-dates/`](../takeout-dates/) | merged | #318 | 0 pass, 0 fail, 5 open (H-TKO-1 to 5) | Merged 2026-12-11. Offers the Google Takeout date as a review alternative and copies the matched `.json` as a companion. App smoke not done. Adds INV-38. |
| 6 | B7 Protected folders (stage 1) | [`protected-folders/`](../protected-folders/) | merged (stage 1) | #320 | 0 pass, 0 fail, 7 open (H-PRF-1 to 7) | Merged 2026-12-11 with the D-PRF-134 scope fix. Stage 2 (keeper preference) is out of 2.1 (owner, 2026-12-12; chronoframe-planning#75). Residual rename gap accepted (D-PRF-143, recorded in #333). Unreachable-folder wording fix in #346. Adds INV-35. |
| 7 | B12 Shortcuts actions and Finder Quick Actions | `shortcuts-actions/` (to create) | moved to 2.2 | — | — | Owner moved it to 2.2 on 2026-12-10. |
| 8 | B13 Reviewer sample library | — | merged | #328 | — | Generator and walkthrough merged 2026-12-11. Next: run the walkthrough end to end on the release build (section 3). |
| 9 | B14 Technical post and press page | — | merged (drafts) | #327, #329 | — | Drafts under `marketing/press-2.1/` merged 2026-12-11; site labels matched in #329. Unpublished. |
| — | NAS public (rank 1) | [`nas-public/`](../nas-public/) | merged (#266), flag off | #266 | 2 pass, 0 fail, 10 open | Required for 2.1. Ships as read-from-NAS: assess, review and copy from a share to this Mac. Copying into an SMB share stays refused (D-NASP-130, D-NASP-131). |

Already merged and counted in 2.1, awaiting owner checks only (section 2): dedupe persistence (#267), Photos import resume (#268, #270), clear path (#269, #274), edit preservation (#299), first-run experience (#307 to #311).

`fix/release-2.1-second` (2.1 bug sweep, version bump and What's New draft) merged as #313.

## 2. Owner checks

Rows only Nishith can run: hardware, the running app, VoiceOver, a signed or MAS build. Counts were read from each ledger on 2026-12-10 (on `main`, or on the PR branch for unmerged plans); on 2026-12-19 the four newly merged ledgers on `main` still had no `pass` row. Totals: 81 rows, 2 pass, 0 fail, 5 with a recorded result awaiting the owner's mark, 74 not run. Stage-2 rows H-PRF-8 and 9 are not counted.

| Plan | Ledger | Rows | Pass | Fail | Awaiting owner | Not run | What they cover |
|---|---|---|---|---|---|---|---|
| NAS public | [`nas-public/EVIDENCE_LEDGER.md`](../nas-public/EVIDENCE_LEDGER.md) | 12 | 2 (H-NASP-1, H-NASP-2) | 0 | 4 (H1, H2, H6, H8) | 6 (H3, H4, H5, H7, H-NASP-3, FLAG) | Real-share probe, parity, relaunch and remount, read-only share, disconnect and sleep, verified copy, accessibility, performance, the flag flip |
| Dedupe persistence | [`dedupe-persistence/EVIDENCE_LEDGER.md`](../dedupe-persistence/EVIDENCE_LEDGER.md) | 5 | 0 | 0 | 0 | 5 (H-DDP-1 to 5) | Review restored after relaunch, changed file re-enters review, commit, VoiceOver, app smoke |
| Photos import resume | [`photos-import-resume/EVIDENCE_LEDGER.md`](../photos-import-resume/EVIDENCE_LEDGER.md) | 6 | 0 | 0 | 0 | 6 (H-PIR-1 to 6) | Stop and resume with iCloud assets, low space, destination mismatch, VoiceOver, app smoke |
| Clear path | [`clear-path/EVIDENCE_LEDGER.md`](../clear-path/EVIDENCE_LEDGER.md) | 7 | 0 | 0 | 0 | 7 (H-CLP-1 to 7) | Sandboxed folder list, the real 65,000-file library, VoiceOver, UI-test lane, screenshot recapture, a first-time user session, store and site wording |
| Edit preservation | [`edit-preservation/EVIDENCE_LEDGER.md`](../edit-preservation/EVIDENCE_LEDGER.md) | 6 | 0 | 0 | 0 | 6 (H-EPR-1 to 6) | Companions in dedupe, organize and revert; edited Photos versions; resume; wording |
| First-run experience | [`first-run-experience/EVIDENCE_LEDGER.md`](../first-run-experience/EVIDENCE_LEDGER.md) | 8 | 0 | 0 | 0 | 8 (H-FRX-1 to 8) | MAS build on a clean account: accounted-for line and Undo, free limit, duplicate lanes, free removal, guided setup, a 20,000-file collection, existing-account layout, VoiceOver |
| Find and account | [`find-and-account/EVIDENCE_LEDGER.md`](../find-and-account/EVIDENCE_LEDGER.md) | 7 | 0 | 0 | 1 (H-FAA-5, in #319) | 6 (H-FAA-1 to 4, 6, 7) | the See Every File button after a failed copy, 10,000-file copy and the See Every File sheet, Find a Photo with the drive ejected, Undo with the drive unreachable, VoiceOver in English and German, the UI-test lane, an Apple Photos import with an edited item and a sidecar |
| Verify my archive | [`guardian-verify/EVIDENCE_LEDGER.md`](../guardian-verify/EVIDENCE_LEDGER.md) | 11 | 0 | 0 | 0 | 11 (H-GVF-1 to 11) | See the ledger; checklist Section 6 |
| Camera-clock correction | [`batch-clock/EVIDENCE_LEDGER.md`](../batch-clock/EVIDENCE_LEDGER.md) | 7 | 0 | 0 | 0 | 7 (H-BCL-1 to 7) | See the ledger; checklist Section 7 |
| Takeout dates | [`takeout-dates/EVIDENCE_LEDGER.md`](../takeout-dates/EVIDENCE_LEDGER.md) | 5 | 0 | 0 | 0 | 5 (H-TKO-1 to 5) | Real Takeout name forms, the offer and undo in the running app, 20,000-photo timing, wording read-through, VoiceOver; checklist Section 9 |
| Protected folders (stage 1) | [`protected-folders/EVIDENCE_LEDGER.md`](../protected-folders/EVIDENCE_LEDGER.md) | 7 | 0 | 0 | 0 | 7 (H-PRF-1 to 7) | See the ledger; checklist Section 8 |

Several rows overlap and can be run in one sitting: the VoiceOver rows (H7, H-DDP-4, H-PIR-5, H-CLP-3, H-FRX-8), the app-smoke rows (H-DDP-5, H-PIR-6), and the clean-account MAS rows (H-FRX-1 to 5).

### Blocked items that name the owner

Pointers only; read each file for its current state.

| Plan | Item | Subject |
|---|---|---|
| First-run experience | [B-1](../first-run-experience/BLOCKED.md) | Planner fan-out fix (INV-32) is built and merged; only Nishith marks it resolved. |
| Clear path | [B-5](../clear-path/BLOCKED.md) | App smoke screenshots could not be taken by the agent. |
| Photos import resume | [B-1](../photos-import-resume/BLOCKED.md) | G2 app smoke not completed; screen access declined. |
| Edit preservation | [B-2](../edit-preservation/BLOCKED.md) | Companion follow-ups left for a later release (see root `DECISIONS.md`). |
| Find and account | [B-1](../find-and-account/BLOCKED.md) | App smoke check not done; the request to control the app was declined. |
| Find and account | [B-2](../find-and-account/BLOCKED.md) | WP-09 needed three review rounds and an orchestrator fix; owner accepted it as built on 2026-12-01 (D-FAA-250); the item is his to mark resolved. |

## 3. Release gates

Run once, on the commit that will ship, after every feature row is `merged`.

| Gate | State | Evidence |
|---|---|---|
| Full SwiftPM suite, coverage gate, invariant script, all `script/check_*.sh` | todo | command and exit code |
| Xcode build and UI-test lane | todo | command and exit code |
| German strings for every new key; `check_german_localization.py` | todo | command and exit code |
| What's New, English and German, rewritten for the final scope | draft exists for the current scope (ac29b36f); redo at the end | commit |
| `docs/screenshots/` recaptured (also H-CLP-5) | todo | commit |
| App Store metadata, site and compare page match the shipped labels (also H-CLP-7) | todo | note |
| FAQ, TROUBLESHOOTING, SAFETY_AND_RECOVERY and TECHNICAL cover every new feature | todo | commit |
| Reviewer sample library walkthrough run end to end on the release build | todo | notes |
| Technical post and press page published | todo | links |
| MAS archive built, uploaded and approved | todo | build number |

## Log

- 2026-12-01: tracker created. Owner-check counts read from the six ledgers; feature states read from each `PROGRESS.md` and `git log origin/main`. Nothing was built or run.
- 2026-12-01: H1 diagnosed (D-NASP-130): the missing exclusive rename is a macOS SMB client limit. No code or ledger status changed.
- 2026-12-01: owner chose option A (D-NASP-131). H1 reworded; it now awaits the owner's mark instead of reading fail.
- 2026-12-01: find-and-account plan refreshed and approved; feature row set to `plan approved`. `fix/release-2.1-second` merged as #313.
- 2026-12-01: find-and-account built; final gate G2 passed on the branch. Feature row set to `built`; 6 owner rows added to the count (none run).
- 2026-12-01: find-and-account follow-ups WP-08 to WP-10 built after the owner's review of the build; gate G3 passed. Feature row stays `built`.
- 2026-12-02: find-and-account third batch built after a second owner review: WP-11 (one no-copy Copy Summary per source folder), WP-12 ("See Every File…" after a failed copy); gate G4 passed. Feature row stays `built`; owner row H-FAA-7 added (7 open).
- 2026-12-10: tracker refreshed from `gh pr view` and each ledger (on `main`, or the PR branch for unmerged plans). Rows 1 to 9 and the owner-check table updated; owner checklist referenced. #320 got the D-PRF-134 scope fix; `main` merged into #318; #317 now conflicts with `main`. Nothing marked pass or fail.
- 2026-12-10: owner moved B11 and B12 to 2.2 (NAS public stays); decided Verify my archive is free (#316 has no unlock gate, checked); asked for INV-02 (`F_FULLFSYNC`) and INV-08 (destination boundary) to be reworded for the technical post.
- 2026-12-19: feature rows 2, 3, 5, 6, 8 and 9 set to `merged` from `gh pr list` (all merged 2026-12-11); plan-folder and ledger links point at `main`. Bug Trawl 2.1 report, decisions and progress committed under `docs/plan/bug-trawl-2.1/`. Nothing marked pass or fail.
