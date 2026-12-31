# Verify my archive (B9) — evidence ledger

Refreshed 2026-12-05. Rows A-1 to A-9 are from the 2026-12-02 build on d3ad03fe and must be re-run at G3 on the merged tree. Agent rows record a command and its exit code. Owner rows (`H-GVF-*`) stay `todo-hardware` until Nishith runs them and records the result; agents never mark them. Because Verify is on in release (D-GVF-01), run these before merging.

## Agent evidence
| Row | Command | Exit | Commit | Notes |
|---|---|---|---|---|
| A-1 | `cf_swift.sh suite` | 0 | G2 | 2925 test cases passed, 0 failed |
| A-2 | `cf_swift.sh coverage` | 0 | G2 | meaningful 96.28%; GuardianVerifyBaseline 98.4%, GuardianVerifyReport 97.9% |
| A-3 | `script/check_agents_invariants_have_tests.sh` | 0 | G2 | 32 invariants tagged, incl. INV-GVF-A |
| A-4 | `cf_swift.sh guards origin/main` | 0 | G2 | includes check_verify_never_reaches_mirror_or_restore |
| A-5 | `cf_swift.sh xcode` | 0 | G2 | BUILD SUCCEEDED |
| A-6 | `xcodebuild … SWIFT_EMIT_LOC_STRINGS=YES build` | 0 | 17aba802 | catalogs unchanged since |
| A-7 | `python3 script/check_german_localization.py --baseline-ref origin/main …` | 0 | 17aba802 | app 1892 / core 342 German strings; zero missing keys |
| A-8 | `git diff --check origin/main...HEAD` | 0 | G2 | |
| A-9 | App check (DEBUG build, /private/tmp fixtures) | — | — | not run: screen-control approval timed out (B-1) |
| A-10 | `cf_swift.sh build` (WP-00, merged tree) | 0 | f49ba4d8 | worktree, D-GVF-162 |
| A-11 | `cf_swift.sh suite` (WP-00) | 0 | f49ba4d8 | 3110 test cases passed, 0 failed |
| A-12 | `script/check_agents_invariants_have_tests.sh` (WP-00) | 0 | f49ba4d8 | 33 invariants tagged |
| A-13 | `cf_swift.sh guards origin/main` (WP-00) | 0 | f49ba4d8 | 15 guards, each 0 |
| A-14 | `cf_swift.sh xcode` (WP-00) | 0 | f49ba4d8 | BUILD SUCCEEDED |
| A-15 | `add_translated_keys.py` app.json / core.json (WP-00 step 5) | 0 / 0 | f49ba4d8 | app added 47 kept 1, core added 9 kept 0; no origin/main key lost; D-GVF-163 |
| A-16 | WP-07 tests: `cf_swift.sh test VerifyCopyTests` / `VerifyViewTests` / `AccessibilityTests` | 0 / 0 / 0 | WP-07 | 9 / 7 / 8 tests |
| A-17 | WP-07 `xcodebuild … SWIFT_EMIT_LOC_STRINGS=YES build` and `check_german_localization.py --baseline-ref origin/main` | 0 / 0 | WP-07 | app 1943 / core 344 German strings; zero missing keys; 5 keys added by add_translated_keys.py (kept 48) |
| A-18 | WP-08 `cf_swift.sh test ChronoframeCoreGuardianVerifyBaselineTests` / `SwiftGuardianVerifyEngineTests` | 0 / 0 | 325471ea | 20 / 22 tests; pinning tests, not seen failing first (D-GVF-156) |
| A-19 | G3 `cf_swift.sh suite` | 0 | G3 | 3116 test cases passed, 0 failed |
| A-20 | G3 `cf_swift.sh coverage` | 0 | G3 | meaningful 96.37%; GuardianVerifyBaseline 98.4%, GuardianVerifyReport 97.9% |
| A-21 | G3 `script/check_agents_invariants_have_tests.sh` / `script/check_verify_never_reaches_mirror_or_restore.sh` | 0 / 0 | G3 | 33 invariants tagged |
| A-22 | G3 `cf_swift.sh guards origin/main` | 0 | G3 | 15 guards, each 0 |
| A-23 | G3 `cf_swift.sh xcode` | 0 | G3 | BUILD SUCCEEDED |
| A-24 | G3 `xcodebuild … SWIFT_EMIT_LOC_STRINGS=YES build` / `check_german_localization.py --baseline-ref origin/main …` | 0 / 0 | G3 | app 1943 / core 344 German strings; zero missing keys |
| A-25 | G3 `git diff --check` / `git diff --check origin/main...HEAD` | 0 / 0 | G3 | |
| A-26 | G3 app check (DEBUG build, /private/tmp fixtures) | — | — | not run: no computer-use tool loaded in the session, so no access request could be made (B-1) |

## Planning evidence (2026-12-05, read-only, no build run)
| Row | Command | Result |
|---|---|---|
| P-1 | `git merge-tree --write-tree --name-only --no-messages feature/find-and-account feature/guardian-verify` | exit 1, conflicts in `docs/TECHNICAL.md`, `docs/plan/release-2.1/PROGRESS.md`, `Localizable.xcstrings`, `LocalizableCore.xcstrings` only |
| P-2 | `git diff --name-only origin/main...feature/guardian-verify` against the same for `feature/find-and-account` (plan folders excluded) | 12 shared files; list in `IMPLEMENTATION_PLAN.md` "Shared files" |
| P-3 | `git grep -c "INV-33" <each local branch> -- AGENTS.md` | only `feature/guardian-verify` has it |
| P-4 | `git grep -n "records what every file\|compares every file\|Every tracked file matches" feature/guardian-verify -- ui/Sources ui/Tests` | the four "file" strings that C-08 A revises |
| P-5 | read `GuardianManifestUpdater.accept` (`:77–114`), `GuardianLibraryProbe.probe` (`:55–84`), `GuardianScheduler`, `SwiftGuardianEngine` | pre-plan checks in `CONTRACTS.md`; walk is media-only |

## Owner checks
| Row | What | How | Status |
|---|---|---|---|
| H-GVF-1 | Real archive, receipts | In the release-signed build, Verify › Choose Folder… on a Chronoframe-organized archive; Check Now; Start Tracking This Folder as It Is Today. The confirmation names the receipt-matched count; after tracking, Check Now reports every file unchanged. | todo-hardware |
| H-GVF-2 | Find a change on an external drive | On a scratch copy of a few photos on an external drive (never the real archive): track it, change one byte of one file (`printf 'x' \| dd of=<file> bs=1 seek=100 conv=notrunc`), delete another, Check Now. Both appear with path, last-verified and change-found dates; Export List… opens in Numbers with the same rows. | pass-hardware (2026-12-27, Nishith). Build 2.1 (554) from `1d636d33`, sandboxed Release, ad hoc signed; the external drive was an APFS disk image. 30 photos tracked and unchanged, then one byte changed in one and another deleted: 1 changed, 1 missing, with path, last-verified and change-found dates. The exported CSV holds the same two rows and opened in Numbers. The summary and list stayed on screen after every check (chronoframe-planning#78). |
| H-GVF-3 | Large archive | Track and check the 65,000-file library; record duration and peak memory (Activity Monitor). The app stays responsive and Stop works. | pass-hardware (2026-12-30, Nishith), on the agent run of 2026-12-28: 20,024 small test files on a disk image, not the 65,000-file library. Build 2.1 (578) from `b706719e`: about 17 s, memory up to about 570 MB (sampled once a second), Stop took effect at once; only a spinner shows, no count. A pipe named like a photo makes the check hang and Stop do nothing (Nishith/chronoframe-planning#159) |
| H-GVF-4 | Sandbox relaunch | MAS build: choose a folder on an external drive, quit, relaunch, Check Now without re-choosing; detach the drive and check: a plain "couldn't finish" message, nothing marked missing. | pass-hardware for this build only (2026-12-27, Nishith); repeat on the Mac App Store build. Build 2.1 (554) from `1d636d33`, sandboxed Release, ad hoc signed; the external drive was an APFS disk image. After a relaunch, Check Now worked without choosing the folder again (24 unchanged). With the drive ejected: "Chronoframe can't open this folder right now. If it's on an external drive, connect the drive and try again. Nothing was changed.", nothing marked missing. Agent-run 2026-12-28, awaiting owner, build 2.1 (578) from `b706719e`: drive pulled in the middle of a check: "this check is incomplete", nothing marked missing; folder renamed, then renamed back while the app was open: 24 of 24 still found. |
| H-GVF-5 | Scheduled check | Turn on "Check automatically", set Every week, quit; move the clock or wait; relaunch: one catch-up check, a notification only if something changed. | pass-hardware (2026-12-30, Nishith). Build 2.1 (608) from `60d39e84`, sandboxed Release, ad hoc signed; a 32-photo practice folder on an APFS disk image, weekly check on, clock moved to 2027-01-07. On opening the app one check ran by itself: 29 unchanged, 2 changed, 1 missing, with only the newly damaged photo dated that day, next check a week later, and one notification in the system log. It reached Notification Center without a banner because the app was in front (chronoframe-planning#187); the fix is not yet seen on a Mac. |
| H-GVF-6 | VoiceOver | Navigate the Verify workspace, table, filters and both confirmations with VoiceOver. | pass-hardware (2026-12-30, Nishith). 2.1 (609, local Release build), done by the owner |
| H-GVF-7 | German read-through | Switch to German; read every Verify string, the notification and the confirmations. | pass-hardware (2026-12-30, Nishith), from pictures of the findings list and both confirmations in 2.1 (608); the notification was accepted from its text only |
| H-GVF-8 | Wording for press | Read the not-tracked note, the scope note and the findings advice aloud: no "safe", no promise about damage before tracking started, nothing that suggests sidecars or other files are checked. | pass-hardware (2026-12-30, Nishith). Build 2.1 (608) from `60d39e84`, sandboxed Release, ad hoc signed: the not-tracked note, the scope note and the findings advice approved. |
| H-GVF-9 | Export in the MAS sandbox | Signed MAS build: pick a folder, run a check, Export List… to ~/Desktop. Expect a CSV, not a refusal (export resolves the folder path without its scope). | todo-hardware |
| H-GVF-10 | Scope, as a reviewer would test it | On a scratch copy: track a folder holding photos, an `.xmp` beside one and a `.txt`; edit the `.xmp` and the `.txt`; Check Now. Neither appears, "Every tracked photo and video matches its record." shows, and the scope note on screen says sidecars and other files are not checked. Then change one byte of a photo: it appears. | pass-hardware (2026-12-27, Nishith). Build 2.1 (554) from `1d636d33`, sandboxed Release, ad hoc signed; the external drive was an APFS disk image. After the `.xmp` and `.txt` were edited: 30 unchanged, neither listed, the all-clear line and the scope note shown. After one photo byte changed: 29 unchanged, 1 changed, that photo the only row. |
| H-GVF-11 | Coexists with find-and-account | On the merged build: Organize a small folder to a scratch destination, open Verify on that destination, Start Tracking (the confirmation names the receipt-matched count and counts photos and videos only, not the `.xmp`), then History › Find a Photo finds a copied name, and Verify's Check Now still reports all unchanged. Sidebar order: Verify follows Deduplicate. | pass-hardware (2026-12-27, Nishith). Build 2.1 (554) from `1d636d33`, sandboxed Release, ad hoc signed; the external drive was an APFS disk image. Organized 24 photos and 2 sidecars from two folders (receipt COMPLETED, 26 of 26). The receipt line and the confirmation both said 24 files. Find a Photo found `B_007`; Check Now then reported 24 unchanged. Verify follows Deduplicate in the sidebar. |
