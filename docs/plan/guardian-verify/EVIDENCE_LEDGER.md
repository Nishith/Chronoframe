# Verify my archive (B9) — evidence ledger

Agent rows record a command and its exit code. Owner rows (`H-GVF-*`) stay `todo-hardware` until Nishith runs them and records the result; agents never mark them. Because Verify is on in release (D-GVF-01), run these before merging.

## Agent evidence
| Row | Command | Exit | Commit | Notes |
|---|---|---|---|---|
| A-1 | `cf_swift.sh suite` | 0 | G2 | 2925 test cases passed, 0 failed |
| A-2 | `cf_swift.sh coverage` | 0 | G2 | meaningful 96.28%; GuardianVerifyBaseline 98.4%, GuardianVerifyReport 97.9% |
| A-3 | `script/check_agents_invariants_have_tests.sh` | 0 | G2 | 32 invariants tagged, incl. INV-33 |
| A-4 | `cf_swift.sh guards origin/main` | 0 | G2 | includes check_verify_never_reaches_mirror_or_restore |
| A-5 | `cf_swift.sh xcode` | 0 | G2 | BUILD SUCCEEDED |
| A-6 | `xcodebuild … SWIFT_EMIT_LOC_STRINGS=YES build` | 0 | 17aba802 | catalogs unchanged since |
| A-7 | `python3 script/check_german_localization.py --baseline-ref origin/main …` | 0 | 17aba802 | app 1892 / core 342 German strings; zero missing keys |
| A-8 | `git diff --check origin/main...HEAD` | 0 | G2 | |
| A-9 | App check (DEBUG build, /private/tmp fixtures) | — | — | not run: screen-control approval timed out (B-1) |

## Owner checks
| Row | What | How | Status |
|---|---|---|---|
| H-GVF-1 | Real archive, receipts | In the release-signed build, Verify › Choose Folder… on a Chronoframe-organized archive; Check Now; Start Tracking This Folder as It Is Today. The confirmation names the receipt-matched count; after tracking, Check Now reports every file unchanged. | todo-hardware |
| H-GVF-2 | Find a change on an external drive | On a scratch copy of a few photos on an external drive (never the real archive): track it, change one byte of one file (`printf 'x' \| dd of=<file> bs=1 seek=100 conv=notrunc`), delete another, Check Now. Both appear with path, last-verified and change-found dates; Export List… opens in Numbers with the same rows. | todo-hardware |
| H-GVF-3 | Large archive | Track and check the 65,000-file library; record duration and peak memory (Activity Monitor). The app stays responsive and Stop works. | todo-hardware |
| H-GVF-4 | Sandbox relaunch | MAS build: choose a folder on an external drive, quit, relaunch, Check Now without re-choosing; detach the drive and check: a plain "couldn't finish" message, nothing marked missing. | todo-hardware |
| H-GVF-5 | Scheduled check | Turn on "Check automatically", set Every week, quit; move the clock or wait; relaunch: one catch-up check, a notification only if something changed. | todo-hardware |
| H-GVF-6 | VoiceOver | Navigate the Verify workspace, table, filters and both confirmations with VoiceOver. | todo-hardware |
| H-GVF-7 | German read-through | Switch to German; read every Verify string, the notification and the confirmations. | todo-hardware |
| H-GVF-8 | Wording for press | Read the not-tracked note and the findings advice aloud: no "safe", no promise about damage before tracking started. | todo-hardware |
| H-GVF-9 | Export in the MAS sandbox | Signed MAS build: pick a folder, run a check, Export List… to ~/Desktop. Expect a CSV, not a refusal (export resolves the folder path without its scope). | todo-hardware |
