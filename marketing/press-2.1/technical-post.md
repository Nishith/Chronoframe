# How Chronoframe keeps a record of every file it touches

<!--
DRAFT for Chronoframe 2.1 (B14). Not for publication until the owner approves.
- Sentences tagged [depends on #N] describe a pull request that is open, not on
  main. Remove the tag when the PR merges; cut or rewrite the sentence if it
  doesn't.
- Invariant ids settled for 2.1: Verify INV-33, protected folders INV-35, Fix
  Camera Clock INV-36, RAW+JPEG shared sequence INV-37, Takeout dates INV-38
  (there is no INV-34). Each is added to `AGENTS.md` when its branch merges.
- Appendix A (claim-to-invariant table) is for review. Delete it before
  publishing.
-->

Chronoframe is a Mac app that copies a folder of photos and videos into a dated
archive, finds duplicates, and moves the ones you approve to the Trash. This
post is about the parts you don't see: how a copy is checked, what Chronoframe
writes down about it, how undo decides what it may remove, and how Verify
checks an archive later for files that changed or went missing.

The rules below are written as numbered safety invariants in the project's
`AGENTS.md`. Each one has at least one unit test tagged with its number, and a
CI script fails the build if an invariant loses its last tagged test.

## Two rules everything else depends on

**Your originals are only read.** Organize never deletes, moves, renames or
modifies a file in the source folder. A copy that fails, or a run that stops
early, says that your originals were left untouched. Chronoframe also refuses a
source and destination that overlap (one inside the other, or the same folder),
checked again at every entry point in case a folder changed after you picked
it. Folder traversal does not follow symbolic links or aliases, and skips
packages, app bundles and photo libraries.

**Nothing in the destination is overwritten.** If a name is already taken, the
new copy gets a distinct name instead.

## A verified copy

Each file is copied in five steps:

1. The file's content identity is recorded when the plan is built: its size
   and a BLAKE2b-512 digest of its bytes.
2. The bytes are written to a uniquely named temporary file next to the final
   location.
3. The temporary file is flushed with `F_FULLFSYNC`.
4. The temporary file is read back and hashed again. If the digest doesn't
   match the identity recorded for the source, the bad copy is removed and the
   file is reported as failed.
5. The verified file is renamed into place with `renamex_np` and
   `RENAME_EXCL`, which fails rather than replace an existing name.

Verification is on by default. On a local disk you can turn it off as an
explicit speed-for-integrity trade; on a network or unrecognized volume you
can't, and a run with verification off is refused before anything is written.
On those volumes a failed full flush falls back only to `fsync`, whose failure
fails the copy; a volume that can't do a no-replace rename stops the run; and a
destination volume that changes mid-run stops it before the next copy.

Some local file systems (exFAT, for one) don't support `RENAME_EXCL`. There
Chronoframe first claims the final name with an exclusive, empty placeholder,
then renames the copy over that placeholder. It still never overwrites, but the
check and the rename are two system calls, so another program could slip a
file in between them. Chronoframe's own processes are kept out by the lock
described next.

A run that keeps failing stops itself: five failures in a row, or twenty in
total.

## One change at a time

Every operation that changes files in a destination (Organize, Deduplicate,
Reorganize, and the undo of each) takes an exclusive, non-blocking `flock` on a
lock file in the destination's `.organize_logs` folder, and holds it through any prompts,
the work itself, writing the receipt and recovery. A second Chronoframe window,
the command-line tool or a Shortcuts action aimed at the same destination is
refused straight away; it is not queued.

This lock is reliable on one Mac. File locks are not reliable over SMB, so for
network destinations the app also holds a per-share lease on this Mac. Two Macs
writing to the same share are still not coordinated, and the command-line tool
refuses network destinations entirely.

## The receipt

A receipt is a JSON file in `.organize_logs/` inside the destination. An
Organize receipt lists, for every file copied, the source path, the
destination path and the content identity of what was written. Deduplicate and
Reorganize have receipts of their own.

Receipts carry a status: `PENDING`, `COMPLETED`, `ABORTED` or `FAILED`.
Deduplicate and Reorganize write a `PENDING` receipt listing what they intend
to do before they change anything. Organize records each queued copy in its
database and appends each finished copy to a spool before the final receipt is
assembled. If the app quits mid-run, the next launch takes the destination lock
and reconciles what was pending.

Deduplicate checks that it can write its receipt before it moves anything: if
`.organize_logs/` can't be written, the commit stops with no file touched.

Because the destination is a folder you chose and may already contain
anything, Chronoframe will not write a record file through a link. A receipt is
written to a new temporary file (created with `O_CREAT | O_EXCL | O_NOFOLLOW`),
flushed and renamed into place, so a symbolic or hard link planted at the
temporary or final name is replaced rather than written through. The run log,
the lock file, the spools and the cache database are refused outright if they
are a link or not a regular file.

## The Copy Summary: every file accounted for

New in 2.1, each copy also writes a Copy Summary
(`.organize_logs/run_outcome_*.json`) with one line for every photo and video
Chronoframe found, saying what became of it. It is bound to the receipt: a file
is marked Copied only when the receipt lists it. A file the copy queue records
as done but the receipt does not list is shown as Not confirmed, not Copied.

The first line of the completion screen says whether every file found is
accounted for, as copied, already in the archive, or unreadable. **Find a
Photo** in History searches these records by file name and tells you where a
file went, which copy put it there and whether it is still there.

"Still there" has three answers, not two: present, missing, or unavailable. A
file on a drive that isn't connected, or in a folder macOS won't let
Chronoframe read, is reported as unavailable, never as missing. An unmounted
drive should not make an archive look deleted.

## Undo

Undoing a copy, from the completion screen (**Undo This Copy…**) or from
History, reads the receipt and decides about each file on its own:

- It removes a copy only when the file's current BLAKE2b identity still matches
  the receipt. A file you edited after the copy is kept and reported.
- It hashes through an open file descriptor, then checks that the path still
  names that same file before removing it, so a file swapped in between the
  hash and the removal is left alone. A receipt entry that resolves outside the
  destination folder is refused even if its hash matches.
- A file it can't check, because the drive is gone or access is denied, is
  skipped, counted as "could not be checked" and not removed. Undo then ends as
  **Undo not finished** rather than **Undo complete**, and running it again
  later is safe.

Undo only ever removes copies. The originals in your source folder were never
changed, so there is nothing to put back there.

Deduplicate's undo works the same way in reverse. Deduplicate only ever moves
files to the macOS Trash; there is no hard delete in the app's commit path. For
receipts written by Chronoframe 1.2 and later, its undo puts a file back from
the Trash only when the Trash item still hashes to the identity recorded in the
receipt. An item that was changed or replaced in the Trash is left there and
reported.

## What Deduplicate checks before the Trash

Duplicates are matched by content (BLAKE2b), not by file name. Visual
similarity alone is never enough to mark a file for deletion: look-alike matches
that rest on a coarse fingerprint (dHash) alone, and other weaker matches,
start with nothing selected and are for you to review. Only near-identical
photos taken within seconds of each other can start with the extra copies
preselected, and nothing moves until you confirm the plan the screen shows.

The scan produces a fixed snapshot with the expected content identity of
every file that could be moved. One planner builds the plan from that snapshot,
and both the confirmation screen and the executor use that same plan. A file
with no recorded identity is left out of the plan. Before the Trash, each file
is renamed to a quarantine name in its own folder, opened without following
links, and checked against its expected identity. RAW+JPEG and Live Photo
pairs are checked and rolled back together. A sidecar (`.xmp` or `.aae`) goes to
the Trash only after every photo that owns it has been moved.

If either half of a RAW+JPEG or Live Photo pair is kept, both halves are kept.
A group is never emptied: if every file in a group is marked Delete, the group
is skipped. An edited version exported from Apple Photos
(`IMG_0001-edited.jpg` beside `IMG_0001.jpg`) is never chosen for the Trash
unless you mark that file yourself.

In 2.1 you can also mark folders as protected. A file inside a protected folder
is never in a Deduplicate plan, whatever you mark it, and neither is a pair
partner or sidecar of one. [depends on #320] If the list of protected folders
can't be read, or a protected folder can't be found or checked, Deduplicate
stops all removals until you fix or remove it. [depends on #320]

## Verify: checking an archive later

A verified copy proves the bytes were right on the day they were written. It
says nothing about next year. **Verify**, new in 2.1, answers a later question:
has anything in this archive changed or gone missing since Chronoframe last
recorded it? [depends on #316]

Verify re-reads every photo and video and hashes it again. It does not take a
shortcut when the size and modification date look unchanged, because silent
corruption can leave both as they were. It compares each digest with a trusted
record kept in Application Support, outside the archive, keyed by the folder's
identity. [depends on #316]

It reads only. Verify writes nothing in the folder it checks, and has no
mirror or restore. [depends on #316] Its records (the digest database, a small
change log and the schedule) live in Application Support. A CSV you export is
refused if you choose a location inside the checked folder. [depends on #316]

Trust never moves forward by itself. A file becomes trusted in only two ways:
its current bytes match a completed Chronoframe copy receipt, or you choose
**Start Tracking This Folder as It Is Today**. [depends on #316] That action
runs only after a scan that read every folder, and it records each untracked
photo and video as it is now. It can't tell you whether a file was already
damaged before tracking started; it can only notice later changes. [depends on #316]

When a trusted file changes, Verify reports it and keeps the old digest. It
does not decide that the new bytes are fine. If you changed the file on
purpose, **Mark as Expected…** records the new bytes after you confirm.
Otherwise the report tells you to restore the file from your own backup.
[depends on #316] Files that couldn't be read, iCloud files that aren't
downloaded, and files that changed while being hashed are reported as such and
never as corrupt or missing. A scan that could not read everything changes no
trust and reports no file missing. [depends on #316]

The report lists each changed or missing file with its path, when it was last
verified and when the change was found, and exports as CSV. Checks can run on
a schedule while Chronoframe is open, with a notification only when something
changed. Scheduled checks are off by default. [depends on #316] Verify checks
photos and videos only; sidecar files such as `.xmp` are not checked.
[depends on #316]

## Other 2.1 changes built on the same rules

- **Fix Camera Clock** corrects the dates of many photos at once when a
  camera's clock was wrong. It writes only Chronoframe's own date corrections
  in the destination's database, never a photo or its metadata. A batch is
  saved all or nothing, and undo restores only the rows that still hold the
  date that batch wrote. [depends on #317]
- **Google Takeout dates.** When a photo in a Takeout export has a matching
  `.json` file, the preview offers that file's date as an alternative. It is
  never applied unless you choose it for that photo. [depends on #318] The
  `.json` is read without following links, only if it is a regular file of at
  most 1 MiB, and is used only when it matches exactly one photo. [depends on #318]
  A matched `.json` is always copied beside its photo like any other
  sidecar, whether or not you choose its date: verified, recorded in the
  receipt and removed by undo only if its content is unchanged. Its date is
  applied only if you choose it. [depends on #318]

## What Chronoframe doesn't do

- It is not a backup. Organize makes a second copy, but on whatever drive you
  pick. Keep an independent backup of anything you can't replace.
- Verify finds changes; it does not repair them. Restoring is up to you, from
  your own backup. [depends on #316]
- The destination lock covers one Mac. Two Macs writing to the same network
  share are not coordinated.
- On a local disk you can turn copy verification off. It is on by default, and
  we recommend leaving it on.

## How this is tested

Every invariant above carries a permanent id (for example INV-33 for Verify
and INV-38 for Takeout dates) and at least one test tagged
`// AGENTS-INVARIANT: N`.
`script/check_agents_invariants_have_tests.sh` runs in CI and fails if any
invariant has none. A separate coverage gate holds the deterministic domain
code (planning, hashing, the executors, receipt writers) at 95% or above. The
full reference is `docs/SAFETY_AND_RECOVERY.md` in the repository.

[OWNER: link to the public repository or the site's Safety page, whichever is
the intended public reference.]

---

## Appendix A — Claim-to-invariant table (delete before publishing)

"Tagged" means the invariant has at least one test carrying
`// AGENTS-INVARIANT: N`. Rows marked *branch* are on an open PR's branch, not
`main`. Rows marked *doc only* are true per code and docs but are not stated in
an invariant's text; see Appendix B.

| # | Section | Claim | Invariant | Status |
|---|---|---|---|---|
| 1 | Two rules | Organize never deletes, moves, renames or modifies a source file | INV-01 | main |
| 2 | Two rules | A failed or stopped run says originals were left untouched | INV-10 | main |
| 3 | Two rules | Overlapping source/destination refused at every entry point | INV-21 | main |
| 4 | Two rules | Traversal doesn't follow links/aliases; skips packages, bundles, photo libraries | INV-15 | main |
| 5 | Two rules | Nothing in the destination is overwritten; collisions get a distinct name | INV-04 | main |
| 6 | Verified copy | Identity = size + BLAKE2b-512 digest | INV-05 (BLAKE2b); `FileIdentity`, `BLAKE2bHasher.digestByteCount = 64` | main |
| 7 | Verified copy | Temp file, flush, atomic rename | INV-02 | main |
| 8 | Verified copy | Flush uses `F_FULLFSYNC` | INV-02 (text being tightened in a separate PR to name `F_FULLFSYNC`); INV-28 for remote | main (see B-1) |
| 9 | Verified copy | Re-hash before install; bad copy removed | INV-07 | main |
| 10 | Verified copy | `renamex_np`/`RENAME_EXCL` no-replace install | INV-04; INV-28 (remote) | main |
| 11 | Verified copy | Verification on by default; local opt-out | INV-03, INV-07 | main |
| 12 | Verified copy | Remote: verification can't be off; fsync fallback fails copy; no-replace required; volume change stops run | INV-28 | main |
| 13 | Verified copy | exFAT placeholder fallback; never overwrites; check/rename gap | INV-04; `TransferExecutor.renameClaimingDestination`; SAFETY_AND_RECOVERY "Network Destinations" | main, gap is *doc only* |
| 14 | Verified copy | Stops after 5 consecutive or 20 total failures | INV-11 | main |
| 15 | One change at a time | Non-blocking exclusive lock on operations that change files in the destination and their undo, held through prompts, execution, receipt, recovery; second op refused. Fix Camera Clock writes only review overrides and takes no lock | INV-19 | main |
| 16 | One change at a time | Per-share lease; CLI refuses network destinations | INV-28 | main |
| 17 | One change at a time | Two Macs on one share not coordinated (limit) | SAFETY_AND_RECOVERY "One Destination-Changing Operation" | limit, *doc only* |
| 18 | Receipt | Organize receipt lists source, destination, content identity | INV-08 (revert relies on it); `RevertReceiptTransfer` | main |
| 19 | Receipt | Statuses; PENDING before mutation for Dedupe/Reorganize; Organize spool | INV-09 | main |
| 20 | Receipt | Next launch takes the lock and reconciles pending work | INV-19 (lease through recovery), INV-09 | main |
| 21 | Receipt | Dedupe receipt dir preflighted; unwritable = zero files touched | INV-13 | main |
| 22 | Receipt | Record files never written through a link; temp `O_CREAT\|O_EXCL\|O_NOFOLLOW` + rename; log/lock/spools/db refused if link | INV-26 | main |
| 23 | Copy Summary | Copied only when the receipt lists it; Not confirmed otherwise | INV-30 | main (#315) |
| 24 | Copy Summary | Present / missing / unavailable; unreachable never reported missing | INV-30 | main (#315) |
| 25 | Undo | Removes a copy only if its current hash matches the receipt | INV-08 | main |
| 26 | Undo | Hash via open fd, path re-checked before removal; out-of-destination entry refused | INV-08 (text being extended in a separate PR to cover containment; tagged test `testRevertPostHashBoundaryRecheckRefusesSymlinkSwappedPath`) | main (see B-2) |
| 27 | Undo | Unreachable file skipped, counted, not removed; "Undo not finished" | INV-30 | main |
| 28 | Undo | Undo This Copy is the same revert as History | INV-08 (tagged test `testUndoLastCopyRevertsThatReceiptOnly`) | main |
| 29 | Undo | Dedupe moves to Trash only; no hard delete in commit path | INV-12 | main |
| 30 | Undo | Dedupe undo restores only if Trash item still hashes to receipt identity, for receipts written by 1.2 and later | INV-20 | main; schema 6 introduced in #162 (2026-06-21, before the 1.2 version bump); legacy receipts (schema ≤5) restore unconditionally |
| 31 | Deduplicate | Content-based matching, BLAKE2b | INV-05 | main |
| 32 | Deduplicate | dHash-only and other weak look-alike matches never preselect deletion; near-identical matches (close Vision distance and capture time) can, until you confirm | INV-06 (dHash-only / review-only); `ClusterConfidenceScorer.baseScore`, `DeduplicationPlanner.isAutomaticCommitEligible`, `DedupeDecisions.effectiveDecision` | main |
| 33 | Deduplicate | Immutable snapshot; one plan for confirmation and executor; missing identity excluded | INV-17 | main |
| 34 | Deduplicate | Quarantine, `O_NOFOLLOW` check; RAW+JPEG and Live Photo units roll back together | INV-18 | main |
| 35 | Deduplicate | Keep-wins for pairs and sidecars; a sidecar is trashed only after every owner was (not part of unit rollback) | INV-14; `DeduplicateExecutor` sidecar ordering | main |
| 36 | Deduplicate | A group is never emptied | INV-32 | main |
| 37 | Deduplicate | Edited Photos versions never auto-selected | INV-31 | main |
| 38 | Deduplicate | Protected folder contents and their units never in a plan | INV-35 | *branch* #320 |
| 39 | Deduplicate | Protection fails closed | INV-35 | *branch* #320 |
| 40 | Verify | Re-hashes every file; no size/mtime shortcut | INV-23 | engine on main (Guardian flag off); user-facing via #316 |
| 41 | Verify | Trusted record kept in Application Support, outside the archive | INV-23, INV-33 | *branch* #316 |
| 42 | Verify | Writes nothing in the checked folder; no mirror or restore; CSV inside folder refused | INV-33; `check_verify_never_reaches_mirror_or_restore.sh` | *branch* #316 |
| 43 | Verify | Trust only from matching receipt or explicit Start Tracking; only after complete scan | INV-23, INV-33 | *branch* #316 |
| 44 | Verify | Changed trusted file keeps old digest until Mark as Expected | INV-23, INV-33 | *branch* #316 |
| 45 | Verify | Ambiguous readings and partial scans change no trust and report nothing missing | INV-23 | engine on main; user-facing via #316 |
| 46 | Verify | Report fields, CSV, schedule off by default, notify only on change; sidecars not checked | #316 SAFETY_AND_RECOVERY "Verify" (feature behavior, not safety) | *branch* #316 |
| 47 | Other 2.1 | Fix Camera Clock writes only overrides; all or nothing; undo restores only rows still holding the batch's date | INV-36 | *branch* #317 |
| 48 | Other 2.1 | Takeout date offered, never applied without choosing | INV-38 | *branch* #318 |
| 49 | Other 2.1 | Takeout `.json` read no-follow, regular file, ≤1 MiB, exactly one match | INV-38 | *branch* #318 |
| 50 | Other 2.1 | A matched Takeout `.json` is always copied as companion (date applied only if chosen): verified, receipted, hash-checked undo | INV-38; also INV-04, INV-08 | *branch* #318 |
| 51 | Doesn't do | Not a backup | SAFETY_AND_RECOVERY "The Short Version" | limit, *doc only* |
| 52 | How tested | Every invariant has a tagged test; CI script | `script/check_agents_invariants_have_tests.sh` | main |
| 53 | How tested | 95% meaningful coverage on deterministic domain logic | `script/swift_meaningful_coverage.sh` (CLAUDE.md) | main |

## Appendix B — Gaps for the owner (delete before publishing)

- **B-1, local `F_FULLFSYNC`.** Resolved 2026-12-10: keep the sentence. The
  owner is tightening INV-02's text in a separate PR. Check that PR merged
  before publishing.
- **B-2, undo path containment.** Resolved 2026-12-10: keep the sentence. INV-08's
  text is being extended in the same separate PR. Check that PR merged before
  publishing.
- **B-3, invariant numbering.** Final ids: Verify 33 (#316), protected folders
  35 (#320), Fix Camera Clock 36 (#317), RAW+JPEG shared sequence 37, Takeout
  dates 38 (#318); there is no 34. Re-check rows 38–50 against `AGENTS.md`
  after merge.
- **B-4, Verify and the free allowance.** Resolved 2026-12-10: Verify is free
  for everyone. The press page says so; the post doesn't mention price.
- **B-5, 2.1 scope.** B11 and B12 moved to 2.2 (2026-12-10); neither file
  mentions them. The post's "Shortcuts action" in the lock section refers to
  the App Intents already on main (INV-19, INV-21), not B12.
