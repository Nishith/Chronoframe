# How Chronoframe keeps a record of every file it touches

<!--
STATUS: final draft for 2.1, not published. Final scope settled 2026-12-19.
- Every safety claim below traces to a numbered invariant in `AGENTS.md`
  (## Safety Invariants) and a test tagged `// AGENTS-INVARIANT: N`. The
  appendix at the end lists claim, invariant and one test. Delete the appendix
  before publishing.
- Owner to fill before publishing: the repository or Safety page link at the
  end ([OWNER: ...]). Check that the invariant text in `AGENTS.md` still
  matches the sentences here (INV-02 and INV-08 were reworded for this post in
  #325).
- Not in 2.1 and deliberately absent: Shortcuts actions, Finder Quick Actions,
  Photos "already archived" view, keeper preference, Guardian mirror and
  restore, NAS Library workspace.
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
3. The temporary file is flushed with `F_FULLFSYNC`. On a local disk there is
   no fallback: if that flush fails, the copy fails.
4. The temporary file is read back and hashed again. If the digest doesn't
   match the identity recorded for the source, the bad copy is removed and the
   file is reported as failed.
5. The verified file is renamed into place with `renamex_np` and
   `RENAME_EXCL`, which fails rather than replace an existing name. The folder
   it landed in is then flushed too, on a best-effort basis: that last result
   is ignored.

Verification is on by default. On a local disk you can turn it off as an
explicit speed-for-integrity trade; on a network or unrecognized volume you
can't, and a run with verification off is refused before anything is written.
On those volumes only a share that reports `F_FULLFSYNC` as unsupported falls
back to `fsync`, and a failed `fsync` fails the copy; a volume that can't do a
no-replace rename stops the run; and a destination volume that changes mid-run
stops it before the next copy.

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
the work itself, writing the receipt and recovery. A second Chronoframe window
or the command-line tool aimed at the same destination is refused straight
away; it is not queued.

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
accounted for, as copied, already in the archive, or unreadable. **See Every
File…** lists each one. **Find a Photo** in History searches these records by
file name and tells you where a file went, which copy put it there and whether
it is still there.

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
changed, so there is nothing to put back there. Undo is never held back by the
free allowance.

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
start with nothing selected and are for you to review. Only exact matches and
near-identical photos taken within a few seconds of each other can start with
the extra copies preselected, and nothing moves until you confirm the plan the
screen shows.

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
is skipped.

**Edited versions are kept.** An edited version exported from Apple Photos
(`IMG_0001-edited.jpg` beside `IMG_0001.jpg`) is never chosen for the Trash
unless you mark that file yourself, and deleting its original does not delete
it. Organize also files it beside its original in the organized library, so
Deduplicate can still recognize the pair later.

**Protected folders** are new in 2.1. Choose **Protect This Folder** and a file
inside it is never in a Deduplicate plan, whatever you mark it, and neither is
a pair partner or sidecar of one. The commit independently refuses any plan
that names a protected path. If the list of protected folders can't be read, or
a protected folder can't be found or checked, Deduplicate stops all removals
until you fix or remove it. If a protected copy is in a group of exact
duplicates, it is the one kept; protection never selects anything in a
near-duplicate group.

**Reviews survive a relaunch.** A review you haven't finished is saved per
folder and restored on the next scan, but only for files whose content is
unchanged. A saved choice for a file that changed is dropped and reported.
Restoring a review never builds a plan or approves a commit: you still confirm
the plan on screen.

## Verify: checking an archive later

A verified copy proves the bytes were right on the day they were written. It
says nothing about next year. **Verify**, new in 2.1 and free for everyone,
answers a later question: has anything in this archive changed or gone missing
since Chronoframe last recorded it?

Verify re-reads every photo and video and hashes it again. It does not take a
shortcut when the size and modification date look unchanged, because silent
corruption can leave both as they were. It compares each digest with a trusted
record kept in Application Support, outside the archive, keyed by the folder's
identity.

It reads only. Verify writes nothing in the folder it checks. Its records (the
digest database, a small change log and the schedule) live in Application
Support. A CSV you export (**Export List…**) is refused if you choose a
location inside the checked folder.

Trust never moves forward by itself. A file becomes trusted in only two ways:
its current bytes match a completed Chronoframe copy receipt, or you choose
**Start Tracking This Folder as It Is Today**. That action runs only after a
scan that read every folder, and it records each untracked photo and video as
it is now. It can't tell you whether a file was already damaged before
tracking started; it can only notice later changes. A file whose bytes already
differ from its receipt is recorded from the receipt and listed as changed,
never accepted as it is today.

When a trusted file changes, Verify reports it and keeps the old digest. It
does not decide that the new bytes are fine. If you changed the file on
purpose, **Mark as Expected…** records the new bytes after you confirm.
Otherwise the report tells you to restore the file from your own backup.
Files that couldn't be read, iCloud files that aren't downloaded, and files
that changed while being hashed are reported as such and never as corrupt or
missing. A scan that could not read everything changes no trust and reports no
file missing.

The report lists each changed or missing file with its path, when it was last
verified and when the change was found. Checks can run on a schedule while
Chronoframe is open, with a notification only when something changed.
Scheduled checks are off by default. Verify checks photos and videos only;
sidecar files such as `.xmp` are not checked.

## Other 2.1 changes built on the same rules

- **Fix Camera Clock** corrects the dates of many photos at once when a
  camera's clock was wrong: **Shift Time** by a set amount, or **Set Date** to
  one day. The sheet shows each photo's old date, new date and folder before
  you apply. It writes only Chronoframe's own date corrections in the
  destination's database, never a photo or its metadata, and the dates and
  folders it previews are the ones the planner then uses. A batch is saved all
  or nothing, and undo restores only the rows that still hold the date that
  batch wrote. After a batch the preview is stale, and no copy starts until it
  is rebuilt.
- **Google Takeout dates.** When a photo in a Takeout export has a matching
  `.json` file, the preview offers that file's date as an alternative when it
  is more than a day from the photo's own date, or the photo has none. It is
  never applied unless you choose it for that photo, and planning with or
  without the `.json` files gives the same destination paths for every photo
  you haven't chosen. The `.json` is read without following links, only if it
  is a regular file of at most 1 MiB, and is used only when it matches exactly
  one photo; anything ambiguous or unmatched is left out, never guessed. A
  matched `.json` is copied beside its photo like any other sidecar, whether
  or not you choose its date: verified, recorded in the receipt and removed by
  undo only if its content is unchanged.
- **Edit files travel with their photo.** `.xmp` and `.aae` files are copied
  beside the photo they belong to, listed in the receipt, and removed by undo
  only if unchanged.
- **RAW and JPEG keep one name.** When a RAW file and its JPEG or HEIC partner
  (same folder, same base name) are both new copies filed on the same day,
  Organize gives them one shared sequence number. Two files with the same
  extension never share a number, so no two destinations differ only by case.
  Partners filed on different days are numbered on their own.
- **Photos import can be stopped and resumed.** Importing from Apple Photos
  only reads your library: it copies each selected photo's original into a
  Chronoframe staging folder, then runs the normal verified copy. A stopped
  import keeps the photos it already staged and offers Resume. Chronoframe
  never changes, moves or deletes anything in your Photos library.
- **A release-wide audit.** Ahead of 2.1 the code went through an audit and 60
  issues were fixed.

## What Chronoframe doesn't do

- It is not a backup. Organize makes a second copy, but on whatever drive you
  pick. Keep an independent backup of anything you can't replace.
- Verify finds changes; it does not repair them. Restoring is up to you, from
  your own backup.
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

## Appendix: claim to evidence (delete before publishing)

Each row is a claim in the post, the invariant that states it (wording in
`AGENTS.md`, `## Safety Invariants`), and one test carrying
`// AGENTS-INVARIANT: N` that covers it. Test names are under `ui/Tests/`.
A dagger (†) marks a claim whose evidence is partial; see the notes below the
table.

| # | Claim | Invariant | Test |
|---|---|---|---|
| 1 | Organize never deletes, moves, renames or modifies a source file | INV-01 | `CompanionTransferTests.testSourceFilesAreUntouched` |
| 2 | A failed or stopped run says originals were left untouched | INV-10 | `RunWorkspaceModelTests.testFailureAndStopCopySayOriginalsNotChanged` |
| 3 | Overlapping source and destination refused at every entry point, including resume | INV-21 | `SwiftOrganizerEngineIntegrationTests.testStartAndResumeRejectOverlapEvenWhenPreflightWasSkipped` |
| 4 | Traversal does not follow links or aliases; skips packages, bundles, photo libraries † | INV-15 | `ChronoframeCoreFolderSizeEstimatorTests.testSkipsSymlinksWithoutFollowing` |
| 5 | Nothing in the destination is overwritten; collisions get a distinct name | INV-04 | `ChronoframeCoreTransferExecutorBehaviorTests.testCopyAppliesCollisionSuffixWhenDestinationExists` |
| 6 | Identity is a BLAKE2b digest; duplicates matched by content | INV-05 | `DeduplicateScannerTests.testScannerE2EExactDuplicate` |
| 7 | Local disk: failed `F_FULLFSYNC` of the file fails the copy, no `fsync` fallback | INV-02 | `ChronoframeCoreNASRemoteCopyPolicyTests.testLocalFullFsyncFailureStillThrows` |
| 8 | Network share reporting `F_FULLFSYNC` unsupported falls back to `fsync`; a failed `fsync` fails the copy | INV-02, INV-28 | `ChronoframeCoreNASRemoteCopyPolicyTests.testRemoteFsyncFailureFailsCopyAndLeavesNoFinalFile` |
| 9 | Folder flushed after the rename, best effort, result ignored † | INV-02 | no dedicated test; stated in the INV-02 text |
| 10 | Copy is re-hashed; a bad copy is removed | INV-07 | `ChronoframeCoreTransferExecutorBehaviorTests.testVerifyCopiesRemovesFileWhenHashMismatchAndMarksJobFailed` |
| 11 | Exclusive-rename fallback never overwrites (exFAT placeholder) | INV-04 | `ChronoframeCoreTransferExecutorBehaviorTests.testExclusiveRenameFallbackNeverOverwritesAnExistingDestination` |
| 12 | Network volume: verification can't be off, run refused before any write | INV-03, INV-28 | `OrganizerEnginePrepareNetworkGateTests.testTransferPrepareOnNetworkFolderWithVerificationOffIsRefusedBeforeAnythingIsWritten` |
| 13 | Destination volume change stops the run before the next copy | INV-28 | `ChronoframeCoreNASRemoteCopyPolicyTests.testRemoteVolumeChangeAbortsBeforeNextJob` |
| 14 | Five failures in a row stop a run; twenty in total † | INV-11 | `ChronoframeCoreTransferExecutorBehaviorTests.testRunAbortsAfterConsecutiveFailureThreshold` |
| 15 | One exclusive, non-blocking lock; a second operation is refused at once | INV-19 | `DestinationOperationLockTests.testSecondLeaseFailsImmediatelyWithOwnerDiagnostic` |
| 16 | Command-line tool refuses network destinations | INV-28 | `NASRemoteDestinationRefusalTests.testTransferToRemoteDestinationIsRefusedBeforeAnyWrite` |
| 17 | Pending work reconciled on the next launch | INV-09 | `MutationRecoveryCoordinatorTests.testRecoverConsolidatesPendingOrganizeReceiptSoItIsRevertable` |
| 18 | Deduplicate stops before moving anything if the receipt folder can't be written | INV-13 | `DeduplicateTests.testCommitAbortsBeforeMutationWhenReceiptDirectoryIsUnwritable` |
| 19 | Record files never written through a link; temporary file plus rename | INV-26 | `ReceiptDurabilityTests.testLinkAtReceiptNameIsReplacedNotWrittenThrough` |
| 20 | Copy Summary: Copied only when the receipt lists it; Not confirmed otherwise | INV-30 | `ChronoframeCoreRunOutcomeRecordTests.testCopiedJobWithoutReceiptIsUnresolved` |
| 21 | Unreachable drive reads Unavailable, never Missing | INV-30 | `MediaLookupViewTests.testUnavailableIsNeverShownAsMissing` |
| 22 | Undo removes a copy only if its hash still matches the receipt; an edited file is kept † | INV-08 | `CompanionTransferTests.testRevertRemovesCompanionWithOwnerAndChecksHash` |
| 23 | Undo re-checks the path after hashing; swapped file left alone | INV-08 | `ChronoframeCoreRevertExecutorTests.testRevertPostHashBoundaryRecheckRefusesSymlinkSwappedPath` |
| 24 | Entry resolving outside the destination is refused | INV-08 | `ChronoframeCoreRevertExecutorTests.testRevertRefusesSymlinkEscapedPathInsideDestinationBoundary` |
| 25 | Unreachable file counted "could not be checked", not removed | INV-30 | `ChronoframeCoreRevertExecutorTests.testInaccessibleDestinationIsCountedUnavailableAndNotDeleted` |
| 26 | Undo This Copy reverts only that receipt | INV-08 | `AppStateTests.testUndoLastCopyRevertsThatReceiptOnly` |
| 27 | Edit files and Takeout `.json` removed by undo only if unchanged | INV-08 | `CompanionTransferTests.testRevertLeavesModifiedCompanion` |
| 28 | Deduplicate moves to the Trash only, no hard delete | INV-12 | `ChronoframeCoreDeduplicateReviewRestorerTests.testRestoreNeverSetsHardDelete` |
| 29 | Deduplicate undo restores a Trash item only if it still hashes to the receipt | INV-20 | `DeduplicateTests.testRevertRefusesToRestoreTamperedTrashItem` |
| 30 | Weaker matches start with nothing selected | INV-06 | `DeduplicationPlannerPropertyTests.testPropertyNonHighConfidenceClustersHaveZeroAutomaticDeletes` † |
| 31 | One snapshot, one plan for confirmation and executor | INV-17 | `DeduplicateSessionStoreTests.testPreparedDialogPlanIsExactEngineCommitPlan` |
| 32 | Quarantine, `O_NOFOLLOW` check; pairs roll back together | INV-18 | `DeduplicateExecutorQuarantineTests.testPairMemberContentChangeRestoresWholeMutationUnit` |
| 33 | Keeping one half of a pair keeps both; sidecars follow their photos | INV-14 | `DeduplicationPlannerPartnerFanoutTests.testPartnerThatIsItselfADuplicateStillGoes` |
| 34 | A group is never emptied | INV-32 | `DeduplicationPlannerGroupRailTests.testPairFanoutNeverEmptiesAGroupTheRailSkipped` |
| 35 | Edited Apple Photos version never chosen unless you mark it; deleting the original keeps it | INV-31 | `DeduplicateTests.testDeletingOriginalDoesNotFanOutToEditedVariant` |
| 36 | Organize files an edited version beside its original | INV-31 | `EditedVariantDestinationsTests.testOrganizeKeepsEditedVariantBesideItsOriginal` |
| 37 | Protected-folder files and their units never in a plan | INV-35 | `DeduplicationPlannerProtectionTests.testExactGroupWithAProtectedCopyRemovesOnlyTheUnprotectedCopies` |
| 38 | Commit refuses a plan naming a protected path | INV-35 | `DeduplicateEngineProtectionTests.testCommitRefusesAPlanNamingAProtectedPathBeforeReservingAnything` |
| 39 | Unreadable list or missing protected folder blocks all removals | INV-35 | `DeduplicateSessionStoreProtectionTests.testUnreadableListEmptiesEveryPlanAndRefusesCommit` and `testMissingProtectedFolderEmptiesEveryPlanAndRefusesCommit` |
| 40 | Saved review applies only where content is unchanged; never approves a commit | INV-29 | `ChronoframeCoreDeduplicateReviewRestorerTests.testRestoresDecisionOnlyWhenIdentityMatches` and `DeduplicateReviewPersistenceTests.testRestoredApprovalStillRequiresPrepareAndCommit` |
| 41 | Verify re-hashes with no size/date shortcut † | INV-23 | `ChronoframeCoreGuardianScanTests.testClassifierFlagsSilentCorruptionWhenSizeAndMtimeUnchanged` |
| 42 | Verify writes nothing in the checked folder | INV-33 | `SwiftGuardianVerifyEngineTests.testVerifyNeverWritesTheLibrary` |
| 43 | CSV inside the checked folder refused | INV-33 | `GuardianVerifyStoreTests.testExportRefusesLocationInsideLibrary` |
| 44 | Trust starts only from a matching receipt or Start Tracking, after a complete scan | INV-33 | `SwiftGuardianVerifyEngineTests.testStartTrackingRefusesPartialScan` |
| 45 | A file that differs from its receipt is never accepted as it is today | INV-33 | `SwiftGuardianVerifyEngineTests.testStartTrackingNeverTrustsAFileThatNoLongerMatchesItsReceipt` |
| 46 | A changed file keeps its old digest until you mark it expected | INV-33 | `SwiftGuardianVerifyEngineTests.testStartTrackingNeverReblessesAChangedFile` |
| 47 | Unreadable, iCloud-only and partial scans change no trust and report nothing missing | INV-23 | `ChronoframeCoreGuardianScanTests.testProbeRecordsCloudDatalessFilesAndMarksEvictedDirectoryPartial` |
| 48 | Fix Camera Clock writes only review overrides, never a photo | INV-36 | `ChronoframeCoreBatchClockParityTests.testApplyingABatchLeavesSourceFilesByteAndTimeIdentical` |
| 49 | A batch is all or nothing | INV-36 | `ChronoframeCoreReviewOverrideBatchTests.testApplyIsAllOrNothingWhenAnEntryFails` |
| 50 | Undo restores only rows still holding the batch's date | INV-36 | `ChronoframeCoreReviewOverrideBatchTests.testUndoKeepsRowsWhoseDateWasChangedSinceTheBatch` |
| 51 | No copy starts after a batch until the preview is rebuilt | INV-36 | `AppStateTests.testStartTransferIsRefusedAfterABatchUntilThePreviewIsRebuilt` |
| 52 | Takeout date only offered until chosen; destinations identical without it | INV-38 | `TakeoutPlannerDatesTests.testPlanningWithAndWithoutSidecarsGivesIdenticalDestinations` |
| 53 | Takeout `.json` read without links, regular file, at most 1 MiB | INV-38 | `ChronoframeCoreTakeoutSidecarReaderTests.testReaderRefusesSymlinkAndOversizedFile` |
| 54 | Ambiguous or unmatched `.json` never guessed | INV-38 | `ChronoframeCoreTakeoutSidecarResolverTests.testAmbiguousSidecarIsNeverGuessedOrCopied` |
| 55 | Matched `.json` copied verified and receipted; undo only if unchanged | INV-38 | `TakeoutCompanionTransferTests.testSidecarCopyIsByteIdenticalVerifiedAndReceipted`, `testUndoLeavesAnAlteredSidecarInPlace` |
| 56 | RAW and JPEG partners share one sequence number | INV-37 | `ChronoframeCorePairedSequenceTests.testRawAndJpegPartnersShareOneSequenceInEitherOrder` |
| 57 | Same-extension files never share a number; different days numbered separately | INV-37 | `ChronoframeCorePairedSequenceTests.testTwoPartnersWithTheSameExtensionNeverShareAName`, `testPartnersOnDifferentDaysAreNumberedPerDay` |
| 58 | Photos import only reads the library; stop keeps staged photos | INV-22 | `PhotosImportResumeTests.testStopKeepsCompletedAssetsAndMarksStopped` |
| 59 | Every invariant has a tagged test; CI script | n/a | `script/check_agents_invariants_have_tests.sh` |

Not invariant claims (sourced elsewhere, check before publishing):

- Verify is free for everyone: owner decision 2026-12-10
  (`docs/plan/release-2.1/PROGRESS.md`); no entitlement gate in the Verify
  code. Undo is never gated: `docs/release-2.0-direct-free-access.md`.
- "60 issues fixed" in the release-wide audit: count from the tracker issue
  (#334 to #340); not an invariant.
- 95% coverage on deterministic domain code: `script/swift_meaningful_coverage.sh`
  (the figure is a gate threshold, not a measured number for 2.1).
- Scheduled checks off by default and notify-only-on-change: Verify behavior,
  `VerifyAppStateTests.testScheduledTickDoesNothingWhenPreferenceOff` (untagged).
- Takeout offered "when more than a day from the photo's own date, or the photo
  has none": `TakeoutDateReview.applying` (code, no tagged test for the
  threshold).

Notes on partial evidence (†):

- Row 4: the tagged INV-15 tests cover links; the package, app bundle and photo
  library skip is covered by the untagged
  `ChronoframeCoreMediaDiscoveryTests.testWalkEntriesSkipsSymbolicLinksAndPackages`
  and the INV-15 text.
- Row 9: the INV-02 text states the best-effort folder flush; no test pins it.
  Cut the sentence if you want only test-backed claims.
- Row 14: the tagged INV-11 test covers five in a row; the twenty-total
  threshold is in the INV-11 text and covered only by untagged tests with
  non-default thresholds.
- Row 22: the tagged INV-08 test covers the hash check for companion files; the
  direct organize-copy case is the untagged
  `ChronoframeCoreRevertExecutorTests.testRevertPreservesFilesWithMismatchedHash`
  plus the INV-08 text.
- Row 30: "within a few seconds" comes from `ClusterConfidenceScorer.baseScore`
  (vision distance under 0.10 and under 5 seconds apart); the tagged tests
  prove the "nothing preselected" half.
- Row 41: the classifier test is untagged; INV-23 states the claim and its
  tagged tests cover trust handling, not the size/date shortcut.
