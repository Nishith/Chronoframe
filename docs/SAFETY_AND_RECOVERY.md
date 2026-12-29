# Safety And Recovery

Chronoframe is designed for media that cannot be replaced. This document is the
plain-language and technical reference for what the app protects, what it
records, and what happens after an interruption.

## The Short Version

- Organize treats the selected source folder as read-only. A staged list of
  folders is checked against the destination item by item, so none of them can
  overlap it.
- Every organize plan is previewed before copying starts.
- Copies are written to temporary files, flushed, atomically renamed, and
  re-hashed by default.
- Existing destination files are never overwritten.
- Deduplicate uses one immutable, content-verified plan for both the preview and
  the executor.
- Deduplicate moves approved files to the macOS Trash; production code has no
  hard-delete path.
- Organize, Deduplicate, Reorganize, and Undo serialize access to a destination
  so two Chronoframe processes cannot mutate the same library at once.
- Folders you mark as protected are never a Deduplicate removal target, and
  Deduplicate stops removing anything when it can't confirm that list.
- Verify only reads the folder it checks. It reports changed or missing photos
  and videos and never repairs, replaces or re-accepts one for you.
- Durable receipts and mutation state let Chronoframe reconcile interrupted work
  on the next launch. Ambiguous cases fail closed and remain visible in History.

Chronoframe is not a replacement for a backup. Keep an independent backup of an
important library, especially before a large first run or filesystem migration.

## Safety By Operation

| Operation | What can change | Main safeguards |
| :--- | :--- | :--- |
| Organize | New copies in the destination | Read-only source, preview, no overwrite, atomic copy, verification, durable queue and receipt |
| Apple Photos import | New copies in the destination; nothing in your Photos library | Read-only Photos access by design, whole items only, then the same preview, verification and receipt as Organize |
| Deduplicate | Approved destination files move to Trash | Immutable plan, expected content identity, pair-unit rules, protected folders, quarantine and descriptor verification, durable journal, Trash only |
| Fix Camera Clock | Review overrides in Chronoframe's own cache; no photo or video file | All-or-nothing write, original files and receipts never written, preview marked out of date, undo restores recorded prior values only |
| Reorganize | Existing destination files move to a new layout | Previewed move plan, content recheck, collision protection, pending receipt, per-item mutation state |
| Undo | Files created or moved by a recorded run | Receipt scope, current-content verification, path containment, no overwrite |
| Verify | Nothing in the folder. Its records are kept in Application Support | Reads only, no destination lock, starts tracking only after a complete scan, a changed or missing file keeps its old record until you mark that file as expected, mirror and restore are not part of it |
| Guardian scrub | Nothing (read-only integrity check) | No library lock, hashes against a trusted manifest kept outside the library, never advances trust automatically |
| Guardian mirror | New/updated files on the mirror volume | Copies only from a currently-verified primary, verified copy + atomic no-overwrite rename, divergent mirror quarantined, deletions never propagated, library never written |
| Guardian restore | A corrupt/missing library file is healed from the mirror | Mirror re-verified against the trusted digest at commit time, review-gated, same-directory quarantine before install, journaled crash recovery |

## What The Preview And Completion Screens Say

- **Accounting line.** The first line of the preview summary says whether every
  photo and video Chronoframe found is listed below. The first line of the
  completion summary says whether each one is accounted for as copied, already in
  your library, or could not be read. The balanced wording appears only when
  those counts add up to the files found and every planned file was copied. When
  they do not add up, the screen says how many are not in the plan or not
  accounted for and tells you to rebuild the preview or open History. When
  planned files were not copied, it says how many, that your originals were not
  changed, and points to Problems. After a free copy it says how many are waiting
  for the next copy. The line counts files; it never changes a file.
- **While the preview is built.** The screen says your originals are never
  changed and nothing is copied yet. Building a preview never changes your
  source folders, and nothing is copied. It writes only its own report, log, review data and cache in the destination.
- **First-time setup and free space.** The two-question first-time setup
  measures the folder you chose by listing it and reading file attributes. It
  never opens, changes or follows anything: it counts regular files, and skips
  hidden files, package contents and symbolic links. The result is an estimate,
  worded "about" or "at least", and it counts every file, not only photos. It
  compares that with the free space on the destination drive. If the folder may
  not fit, the screen warns you but does not block you, and says the copy pauses
  safely if space runs out. When there is room, it says space is checked again
  when the copy starts. **Look at My Photos** builds a preview and copies
  nothing.
- **Choosing a layout on a ready preview.** **How your library will be
  arranged** shows the newest folders and the number of new files in each for
  **Year / Month**, **Year / Month / Day** and **Year**. Choosing another one
  changes only the folder-layout setting and, when the preview can be rebuilt,
  rebuilds it; nothing is copied and your source is not written. While a copy or
  Deduplicate is running, or when the preview cannot be rebuilt, the layouts
  cannot be changed. On a watched-folder or Apple Photos import preview, or when
  you use **Year / Month / Event** or **One folder**, it shows the layout on one
  line, and you change it in Settings. The default layout is **Year / Month** on
  a new install and stays **Year / Month / Day** where Chronoframe finds folders
  saved from earlier use; a layout you chose is never changed. Changing the
  layout of files you have already copied is Reorganize, which needs the unlock.
- **Undo This Copy….** The completion summary offers it for the copy that just
  finished, once History has found that copy's receipt. It asks for confirmation
  and then runs the same undo History runs for that receipt, with the same
  receipt scope, content check and path containment described under Undo
  above. It is not a separate deletion path. Run from here or from History, Undo
  also removes folders it emptied, never a folder that still holds anything
  (hidden files included), never the destination folder itself, and never through
  a link.
- **Free whole month (Mac App Store build).** When a plan is larger than the
  free allowance that is left, the preview says so and offers a free copy of one
  month in place of Start Copying. A month is only a proposal. It holds new
  photos and videos and their sidecar files, never exact copies or files with no
  date. A sheet lists the files. The copy runs through the same Organize copy
  path, with the same safeguards, and copies only files from that list; a file
  that changed since it was listed is skipped. Nothing is copied before you
  confirm.

## The Copy Summary, Find a Photo And Undo

### The Copy Summary record

After a copy, Chronoframe saves a **Copy Summary**, beside the receipt when
there is one, in `.organize_logs/run_outcome_*.json`. It lists every photo, video and
sidecar file Chronoframe found, one line each, with what became of it, and the
files it left out. **See Every File…** on the completion summary and the
**Copy Summary** entry in History open it as **Every File in This Copy**.

- **It is a record, not a second opinion.** The first line of the completion
  summary stays the only headline. The list under it has to agree with that
  line; if the two differ, the sheet says by how much and points you to History.
  It never shows a total of its own.
- **"Copied" means the receipt lists the file.** A file is marked Copied only
  when the audit receipt has an entry for it. A copy that the queue records as
  finished but the receipt does not list is never promoted to Copied (see
  Not confirmed below).
- **Best effort.** The Copy Summary is written after the copy, while the
  destination is still locked. If it cannot be written, the copy still finishes,
  your copies and the receipt are untouched, and Chronoframe adds a warning that
  it couldn't save the list. A missing Copy Summary never means a copy failed.
- **Endings that copy nothing write one too.** A copy that has nothing to copy
  ("Already up to date"), an empty free batch, or a copy that finds nothing it
  can copy because the files could not be read, each writes a Copy Summary with
  no receipt. After the first two the completion summary shows **See Every
  File…**; after a copy that found nothing it could read, the Run screen shows
  the same button, and the Copy Summary is also in History. In an empty free batch the files that were planned read Waiting
  for the next copy. A continued copy with nothing left to copy still writes
  none. Only the newest of these is kept for each source folder: writing a
  new one removes the older ones for the same folder, and a Copy Summary of a
  copy that copied anything, that has a receipt, or that lists a file it could not
  confirm is never removed.

What each label means:

| Label | What it means | What to do |
| :--- | :--- | :--- |
| Copied | The receipt lists this file, and shows where its copy is | Nothing |
| Already There | The file was already in the destination, so it was not copied again | Nothing |
| Not copied | The copy of this file failed | Open Problems, fix the cause and preview again |
| Could not read file | Chronoframe could not read the file while it planned the copy | Check the file, then preview again |
| Sidecar not copied | A sidecar file had no single matching photo, its name was taken, or it could not be read | Your original sidecar is untouched; the reason is shown in Problems |
| Waiting for the next copy | A free copy did not include this file | Copy again, or choose **Unlock to Copy the Rest** |
| Not confirmed | The receipt does not list this file and nothing else shows what happened, for example because the copy was stopped, or the copy queue marks the file copied but the receipt does not list it. Chronoframe does not guess that it was copied | Choose **Rebuild Preview**; the preview shows what is still left to copy. Open the receipt in History to check one file |
| Left Out | Chronoframe never planned this file: a hidden or system file, something that is not a photo or video, a link or package, a file that is not downloaded from iCloud, a file outside the chosen folder, or a folder it could not read. Counts are complete; the list shows the first 5,000 | Download iCloud files or fix folder access, then preview again. Nothing was changed |

The **Not copied** filter in the sheet groups every file that was not copied:
failed, could not be read, sidecar not copied and not confirmed.

A sidecar file (`.xmp`, `.aae`) and an edited version are separate lines, listed
under their photo. A sidecar is left out of the headline counts, which stay
photos and videos only; an edited version is counted like any other photo. A copy that was stopped and then continued has no preview in
memory, so its Copy Summary is built from the copy queue and the receipts alone,
is saved beside the first one without replacing it, and says it covers only the
files handled after the copy was continued.

### Find a Photo

**History → Find a Photo** answers "where did IMG_1234 go?" from every Copy
Summary and receipt in the destinations History has opened. It lists the
original file name, where the file is now, which copy put it there and when,
and whether it is still there. Sidecar files are found by their own name. A file
copied once and seen again in a later copy appears twice ("Copied on…" and
"Already in your library on…"). The search is by name only.

The searchable list is a cache kept on this Mac, in Application Support
(`lookup/index.db`), outside your library. Chronoframe rebuilds it from the Copy
Summaries and receipts the next time History loads each destination, so removing
it loses nothing. Only destinations opened in History on this Mac are indexed.
Copies made before the Copy Summary existed are found from their receipts and
show only as Copied.

**Present, Missing, Unavailable.** Each row checks the file's current place
without opening, changing or following it:

- **Present** — the file is there. Only then is **Reveal in Finder** enabled.
- **Missing** — Chronoframe could reach the destination folder and the file is
  not in it.
- **Unavailable** — Chronoframe can't reach the folder or drive right now (not
  connected, locked, or outside the access it was given). It is never reported
  as Missing, because an unreachable drive says nothing about whether a file is
  gone. This follows safety invariant INV-30.

If the destination folder itself can't be reached, every file under it reads
Unavailable, so a drive that is not mounted never makes a whole library look
deleted. The cost: a destination folder you really deleted also reads
Unavailable. The same check applies in the receipt viewer, which shows
Unavailable instead of Missing for a file it could not check.

### Undo when a drive can't be reached

Undo decides about each file one at a time and leaves any file it cannot check.
If the drive or folder can't be reached, Chronoframe does not guess the file is
already gone: it counts those copies as "could not be checked", removes nothing
there, and ends with **Undo not finished** and **Needs attention** instead of
**Undo complete**, even if other copies were removed in the same undo. The
message says how many copies could not be checked, that nothing there was
removed, and to reconnect the drive or folder and choose Undo again. Undoing
again is safe: it checks every file against the receipt again, and files that
were already removed count as already missing. Nothing about the content check
changes.

### Limits

None of these removes or overwrites a file.

- **A continued copy.** The Copy Summary of a copy that was stopped and continued
  lists only the files handled after the copy was continued, and says so. When
  that copy produced two receipts, the completion summary offers no single
  **Undo This Copy…** button, because it would undo only the second part. Undo
  each receipt from History instead. For the same reason, a Find a Photo row for
  such a copy has no **Open Receipt** button.
- **A renamed or moved destination.** After you rename or move the destination
  folder and open it in History, Find a Photo follows it for copies that have a
  Copy Summary and shows their current paths. Receipts older than Copy Summary
  records keep the paths written in them, so the files of those copies read
  Unavailable, never Missing, until they are copied again. If you duplicate a
  library folder, its copies are indexed under whichever folder History showed
  last. A file that later copies saw again is listed once for those copies, with
  the newest date, and is never listed as not copied once a later copy of it
  succeeded; every copy that placed it is still listed.
- **A destination that is a link to an unmounted drive.** The check that the
  destination can be reached does not follow links, so files under such a link
  can read Missing when the drive is not mounted. Undo and the receipt viewer
  leave those files alone either way.
- **Apple Photos imports.** The original Photos file name is not stored, so Find
  a Photo matches the name of the file Chronoframe staged from it, and the row
  says "From Apple Photos".
- **Result limit.** Find a Photo shows at most 500 results per search, newest
  copies first, so a short name such as "IMG" may not list everything. The list
  tells you when it has been cut off; type more of the name.
- **Which destinations.** Only destinations opened in History on this Mac are
  indexed.
- **Large searches.** Find a Photo checks the first 200 rows of a search
  when it runs; later rows are checked as you scroll to them.

## RAW And JPEG Partners Share A Number

Organize numbers files per day. A RAW file and its JPEG or HEIC partner (same
source folder and same file name apart from the extension, the pair Deduplicate
uses for INV-14) get one shared number when both are new copies filed on the same
day, so they keep one base name in the organized library (INV-37).

This changes names only. Each file is still copied to its own temporary file,
verified, and installed without replacing anything, and each file has its own
line in the receipt, so Undo checks and removes each one on its own. Two files
with the same extension never share a number, so no two destinations differ only
by upper and lower case. Duplicates, partners filed on different days and files
already in the library are numbered as before and are never renamed.

## Fixing A Wrong Camera Clock

**Fix Camera Clock…** in the Review panel corrects the dates of many photos at
once when a camera's clock was wrong. It changes only what Chronoframe plans to
do.

**What a batch writes.** One corrected date (and the time zone it should be
filed under) per affected item, saved as review overrides in
`.organize_cache.db`, plus a ledger entry that records what each row held
before. Rows are written in one transaction: if anything fails, nothing is
changed.

**What it never touches.** Original files and their metadata are never written
to (Chronoframe only reads files to find RAW and JPEG and Live Photo pairs).
Receipts, Copy Summaries and files already in the destination are never changed
by a batch. RAW and JPEG pairs, Live Photos and exact copies of a selected photo
are corrected together; if an identical group or a pair cannot all change, all
of it is skipped and listed with the reason.

**The preview waits for a rebuild.** After a batch the preview is marked out of
date, so a copy cannot start until you choose **Rebuild Preview**. The sheet
shows the old and new date and folder of every affected item before you apply.

**What undo restores.** **Undo Last Batch** undoes the newest batch that has not
been undone. Each row the batch still owns goes back to the date and time zone
it held before the batch, and to whether you had chosen to keep a conflicting
date, or is removed if the batch created it and it holds nothing else. A row the
batch created for an exact copy that had none of its own is removed too, unless
you named its event since, so the copy follows its original again. Undo is
stored in the destination's database, so it still works after a rebuild or a
relaunch. Undo never changes a source file.

**What undo leaves alone.** A row whose date you changed by hand after the
batch, a row written by a later batch, and a row that no longer exists are left
as they are, and the message says how many. An event name you added after the
batch stays. Chronoframe keeps the last 20 batches; there is no way to choose an
older one to undo.

## One Destination-Changing Operation At A Time

Chronoframe keeps `.organize_logs/.chronoframe-operation.lock` open for the
entire destination-changing operation, including prompts, execution, receipt
finalization, and recovery. The lock is process-wide, so it also protects against
a CLI run, App Intent, or second app process targeting the same destination.

If another operation owns the destination, Chronoframe stops immediately and
asks you to wait. It does not queue a second mutation or try to infer that a
stale-looking diagnostic file means the destination is free; the operating
system lock is authoritative.

This lock reliably enforces mutual exclusion on **one machine**. It is not a
substitute for keeping a shared/NAS destination single-host: the underlying
file lock is unreliable over SMB/AFP, so two Macs pointed at the same network
volume could both proceed. Chronoframe detects a network destination and shows
a one-time warning per destination so you know this configuration isn't
supported; the warning itself changes nothing; in the app a per-share lease also
serializes changes to one share on this Mac (see Network Destinations), but two
Macs on one share are still not coordinated.

## Network Destinations

When the destination is a folder on a network share, or Chronoframe cannot tell
what kind of volume it is on, copies follow stricter rules. These rules apply to
every network destination. They are not behind the NAS Library feature flag.

In practice an SMB share, which is how a Mac normally connects to a NAS, is
refused as an Organize destination, because macOS offers no no-replace rename
there. Chronoframe tests for it before planning anything, so nothing is copied.
Organizing from a share into a folder on this Mac or an attached drive works.

- **Verification can't be turned off.** A copy run with verification off does
  not start. Nothing is copied.
- **Copies are flushed to the server.** Chronoframe asks for a full flush of each
  temporary file and falls back to a plain flush only when the share reports that
  a full flush is unsupported. If the flush fails, that copy fails.
- **A copy never replaces an existing file.** Files are installed with the
  operating system's no-replace rename. If the share can't do that, Chronoframe
  stops the run before placing the file. It never uses the check-then-rename
  fallback that it still uses on local volumes.
- **A changed or disconnected share stops the run.** Before each copy, the
  destination volume must still be the one the run started on.
- **Copy records are kept more conservatively.** `.organize_cache.db` on a network
  folder uses a rollback journal instead of write-ahead logging. If the switch
  can't be confirmed, Chronoframe refuses to open the records and copies
  nothing. It never deletes the database's side files.
- **One mutation per share on this Mac.** Besides the lock inside the destination,
  the app holds a per-share lease in Application Support. It is designed so that
  two folders on the same share, or the same share mounted twice, can't be
  changed at once. This is still one Mac: two Macs on the same share are not
  coordinated. If the lease folder can't be created, the change does not start.
- **The command-line tool refuses.** `ChronoframeCLI` will not write to a network
  destination in this version, and says so before it creates or locks anything.
  Use the app.

Originals stay untouched in every one of these cases.

## NAS Assessment

NAS Library assesses a photo library on a network share to find identical
copies. It is read-only on the library. The workspace is behind a feature flag
and isn't available in release builds yet.

- Library files are opened read-only and symlinks are not followed. Chronoframe
  never creates, renames, or deletes anything in the assessed folder.
- Everything it keeps (scan results, your review choices, the share lease) lives
  on this Mac under Application Support, never in the library. Chronoframe
  refuses to start if that location would be inside the assessed folder.
- A file whose size is unique in the library is never read, because it can't have
  an identical copy.
- Chronoframe never reports a complete assessment when a folder or file couldn't
  be read, a candidate couldn't be compared, or the scan was interrupted. It shows
  "Assessment incomplete", "Assessment stopped", or "Waiting for your NAS" instead
  of a complete result.

Your keeper choice for a group of identical files is saved on this Mac, keyed by
the files' content. It is a note for you, not an approval to delete anything. If
the files change so the chosen keeper is no longer in the group, the choice is
shown as out of date and you choose again.

**NAS Library offers no cleanup.** The NAS Library workspace has no delete, move,
or Trash control. The existing Deduplicate workspace moves files to the macOS
Trash; if you point it at a folder on a mounted network share it refuses the
folder, because Chronoframe has not verified that files moved to the Trash on a
network share can be put back.

## Content-Verified Deduplicate Plans

A deduplicate scan produces an immutable snapshot containing the expected
identity of every possible mutation target. The planner is the single source of
truth for the commit preview, item count, reclaimable bytes, receipt, and
executor.

Before Trash, Chronoframe:

1. Rejects any target whose expected identity is missing.
2. Applies Keep-wins pair and sidecar rules.
3. Writes a `PENDING` receipt and per-item recovery intent.
4. Moves each mutation unit to a unique same-directory quarantine name.
5. Opens the quarantined file without following symlinks and verifies its
   content identity.
6. Moves the verified file to the macOS Trash and records the resulting Trash
   location.

RAW+JPEG pairs, Live Photo pairs, and owned metadata sidecars are validated as a
unit. If one member changes or a journal update fails, Chronoframe restores the
unit where it safely can and stops before touching more files.

### Edited versions are protected

When Apple Photos import saves an edited version, it is named
`<name>-edited.<ext>` and sits beside the original `<name>.<ext>` in the same
folder. Deduplicate treats any file with that name beside a file with the same
name (ignoring upper and lower case, and whatever the other file's extension is)
as an edited version and protects it:

- It is never selected for the Trash by a group's suggestion or by any of the
  accept buttons, and never pulled in because a RAW+JPEG or Live Photo partner, a sidecar, or its
  original is being deleted.
- Deleting the original leaves the edited version in place. The commit footer
  says how many edited versions stay (for example "2 edited versions kept").
- It is a normal photo in the review, so you can still look at it. The only way
  it goes to the Trash is you marking that exact file Delete. That Delete is
  checked like any other: if its content no longer matches the scan, nothing is
  moved.

The link is the file name, nothing more. A file you named `holiday-edited.jpg`
yourself, beside `holiday.jpg`, is protected the same way. That errs on the safe
side: the file is never moved to the Trash on Chronoframe's own initiative.

### Protected folders

You can mark folders inside the folder you are deduplicating as protected, on
the Deduplicate start screen (**Protected Folders**). The rule is one sentence:
a file inside a protected folder is never moved to the Trash by Deduplicate
(INV-35).

**What is guaranteed.**

- A protected file is never in the plan, whatever its group, confidence or
  Keep/Delete choice. Marking it Delete does nothing: the row shows a lock, reads
  Keep, and its Delete choice is off.
- A RAW+JPEG or Live Photo partner of a protected file stays too, and so does an
  `.xmp` or `.aae` sidecar of one. The unit is left whole. This applies to a pair
  kind only while its "treat as a unit" setting is on; with the setting off,
  Chronoframe already treats the two files as separate, and only the protected one
  is held back. A file whose sidecar is protected stays, and so does every other
  file that shares that sidecar.
- Inside a group of identical copies that Chronoframe rates high confidence, a
  protected copy is the one Chronoframe suggests keeping, and it suggests the unprotected copies for the Trash, as it
  would for any single keeper. An edited version still stays unless you mark that
  exact file Delete, and a copy that owns a RAW or Live Photo partner stays unless
  a protected copy has its own partner. In a group of look-alikes protection only
  keeps the protected file; it never picks a keeper for you. A Keep or Delete you
  set yourself on an unprotected file is respected.
- Nothing moves to the Trash until you confirm, exactly as without protection.
  The commit footer says how many files were kept because of your protected
  folders when that number is above zero.

**How a path is matched.** Chronoframe compares paths as text and never looks at
the disk to decide. It resolves `.` and `..`, ignores a trailing slash, ignores
upper and lower case, and treats composed and decomposed Unicode letters as the
same. A file is inside a folder
only when the folder's path is a whole-name prefix of the file's: protecting
`Album` protects `Album/2019/a.jpg` but not `Album2/a.jpg`. Case is ignored even on
a drive that tells `Album` and `album` apart, so a protected `Album` also protects
`album`. That is deliberate: if the match is wrong, it is wrong on the side of
keeping more files. A folder you add must be a real folder inside the folder you
are deduplicating, not a link, and not the folder itself.

**When Chronoframe stops removing.** Protection fails closed. If any of these
happens, Deduplicate pauses every removal, not only the files in that folder, and
changes nothing:

- Chronoframe cannot read your list of protected folders. The start screen offers
  **Start a New List** (the old entries are dropped only after you confirm).
- A protected folder cannot be found, for example because it was renamed, moved,
  or its drive is not connected.
- A protected folder cannot be checked, for example because macOS denies access.
- The folder you are deduplicating cannot be reached, for example because its
  drive is not connected. Connect the drive or choose the folder again; the
  start screen does not offer to start a new list in this case.

While paused, the commit buttons are off and a line says why, and the plan shows
nothing to remove. The pause clears when the folder is back, or when you remove it
from the list (leave the review and use the start screen). Chronoframe re-reads the
list when you switch back to the app and again when a commit starts.

**Deduplicate only.** Protected folders apply to Deduplicate and nothing else.
Organize (which only copies), Undo, Reorganize and Library Guardian do not read
the list. Reorganize can still move a file that sits in a protected folder. The
Protected Folders card says "moved to the Trash", not "untouched", for that
reason.

**Last line of defense.** The planner is not the only check. Before a commit
takes the destination lock, reserves anything or writes a receipt,
`NativeDeduplicateEngine.commit` compares every item in the plan with the
protected folders it was given. If any item is inside one, the commit is refused
with "A file in a protected folder was in the removal list, so nothing was moved
to the Trash. Your files are untouched." Nothing is moved, and the refusal carries
a count, not file paths.

**Where it lives.** One small file per folder, at
`Application Support/Chronoframe/dedupe_folder_rules/<key>.json`. It holds the
protected folders as paths relative to the folder you are deduplicating. The
file is named for the identity of that folder (not its path), so if you rename
that folder or remount its drive under another name, it keeps its protected
folders. A folder you delete and create again, or copy or move to another
drive, starts with none. On a volume that reports no volume ID (some network
shares), the file is named for the folder's path instead, so any change to that
path also starts it with none: renaming or moving the folder or one above it, or
mounting the share under another name. The Protected Folders card shows the
empty list in each case, and nothing pauses removal, so check the card first. A protected folder inside it that is renamed or missing pauses
removal (see above). It is stored on this Mac,
outside your photo folder, and Chronoframe never writes anything into a protected
folder or into the folder you deduplicate for this feature. It holds no photo
data. Deleting the file removes the protection.

**The free removal allowance.** In the Mac App Store build, protection does not
change the allowance. It adds no limit and counts nothing itself. The free batch
and **Unlock to Remove All** use the same planner as every other commit, so a
protected file is never in either, and the counts you see are the counts of the
plan after protection.

### Saved Deduplicate reviews

Reviewing a large library can take longer than one sitting, so Chronoframe
remembers your review of a folder. This is review state only: your Keep and
Delete choices, which groups you marked as reviewed, and where you were in the
list. It is not permission to move anything to the Trash.

**Where it lives.** One small file per folder, at
`Application Support/Chronoframe/dedupe_reviews/<key>.json`, where `<key>` is
an encoded form of the folder's path. It is stored on this Mac, outside the
folder you are deduplicating, so Chronoframe writes nothing extra into your
photo folder. The file holds file paths, content fingerprints, and your
choices; it holds no photo data.

**What is saved.** Once you change anything, the save records the current
choice for every file in a group, including suggestions you left as they were,
so the counts on the card and banner include those. It also records which
groups you marked as reviewed and where you were in the list.

**When it is saved.** Shortly after you change a choice or mark a group
reviewed, and again when you pause, cancel, reset, scan again, or quit. A review
you have not touched is not saved, so opening a scan and leaving never creates
a saved review. Cancelling while a scan is still running saves nothing, because
there is no review yet. A normal quit writes any pending changes; a crash or
force-quit can lose the last half second of changes. Saving is best-effort: if
it fails (for example, the disk is full), Chronoframe doesn't interrupt your
review, and the next launch simply finds an older save.

**What comes back.** Saved reviews are applied when you scan the same folder
again; nothing is applied until that scan finishes.

- A Keep or Delete choice returns only when that file is at the same path, its
  content is unchanged since you chose, and it is still part of a duplicate
  group in the new scan.
- A group returns as reviewed only when every file in it is unchanged and had
  its own choice restored.
- Your place in the list returns when that group still exists.
- Choices come back even if you changed Deduplicate settings in between;
  Chronoframe tells you the settings changed because the groups may differ.

**What is dropped.** A file that was edited, replaced, moved, renamed, or
deleted loses its saved choice, and any group it belonged to comes back
unreviewed. A dropped file that still sits in a group gets the scan's own
suggestion; a file that was deleted or is no longer a duplicate simply has
nothing to restore. Chronoframe says so in the banner "Your earlier review was
restored.", which reports how many groups changed and need another look and how
many files had their choices cleared; that count includes files that left their
group. After a restore, the
next save replaces the file with what you see now, so cleared choices are not
kept on disk. A saved file that is missing, damaged, or written by a different
version of Chronoframe is ignored.

**Moving to Trash is unchanged.** Restoring a review never builds a plan, never
approves a commit, and never skips the reviewed-plan confirmation. You still
review, prepare the commit, and confirm, and the commit re-checks every file's
expected content before anything moves to the Trash, exactly as described
above. A restored choice is only a starting point.

**When it is removed.** After a Deduplicate commit finishes for that folder,
its saved review is removed, except after a free removal (see Free removal
below), which keeps it. Undoing a commit does not remove it, and
choosing a different folder leaves each folder's save alone. To discard one
yourself, open the Deduplicate start screen for that folder and choose
**Discard Saved Review** on the "Pick up where you left off" card. The card
appears when no paused review is open in the current session, and it also offers
**Scan and Restore Review**. Discarding deletes only Chronoframe's saved review file; your photos
are not touched.

### Review lanes, the keep suggestion and free removal

Review sorts groups into three lanes. **Accept Identical Copies** accepts only
groups whose files are the same file, byte for byte, judged from the content
identities recorded in the scan; if the scan has no identity for a file, the
group is not treated as identical. Nearly identical groups, still labelled Safe,
go through **Quick Review**, where **Accept the Rest (N)** appears after the
first group. Look-alikes and less certain groups are looked at one by one.
Every photo in them starts on Keep (INV-06), so changing one never selects another.
Accepting only marks files; the plan, the confirmation and the content check
before anything moves to the Trash are unchanged.

Chronoframe always suggests keeping one photo in every group. When every photo
in a reviewed group is marked Delete, the footer shows a notice and the planner
skips that group until one is marked Keep. The members of a skipped group stay
whichever route would remove them: pair expansion from another group does not
add them, and neither does a second group that lists the same files (INV-32).
Check the file count in the confirmation before you confirm.

**Free removal (Mac App Store build).** When the reviewed groups hold more
files than the free allowance has left, the footer says how many duplicates can
be removed free. If at least one whole group fits, **Move N Files to Trash
Free** moves whole groups, up to the limit.
It uses the same planner, the same confirmation and the same executor as any
other commit, and it removes nothing the full reviewed plan would not.
**Unlock to Remove All N** opens the unlock sheet instead. After a free removal
the saved review is kept, so the choices for the groups still waiting come back
after the next scan under the rules above, only for files that have not
changed.

## Library Guardian: Scrub, Mirror, Restore

Library Guardian protects an already-organized library from silent bit rot. It
ships behind the disabled `GuardianCapability.isEnabled` flag and is not
available in any build yet. It is built on one load-bearing rule: Guardian never creates or advances trust
automatically from an unexplained filesystem change, never replaces either copy
unless the other copy verifies against an already-trusted identity, and never
propagates a deletion without retaining a recoverable copy.

**Where Guardian keeps its state.** The trusted-digest manifest, receipts,
journals, and schedule live in Application Support, keyed by a stable library
identity — never inside the protected library. This is what lets a scrub and a
mirror-read treat the library's own bytes as strictly read-only.

**Trust never advances on its own.** Each file's trust state moves only through
explicit intent:

- `unprotected` — first seen, no provenance. Corruption that predates Guardian
  is never blessed as good.
- `trusted` — reached only by explicit user acceptance or by matching a digest
  Chronoframe itself wrote and verified in an organize/import transfer.
- `changedPendingReview` — a trusted file whose bytes changed (whether or not
  the modification time moved). A legitimate edit, metadata-changing bit rot, and
  a malicious edit are indistinguishable without your intent or a second trusted
  copy, so Guardian never silently re-baselines it. You decide: accept the new
  bytes as trusted, or restore the good copy from the mirror.
- `retired` — a deletion you explicitly acknowledged.

A scrub re-hashes every file and reports `verified`, `corrupt` (bytes differ
while size/mtime match — the classic silent rot), `modified`, `missing`, `new`,
`dataless` (iCloud-evicted, skipped, not corrupt), `unreadable`, or
`changedDuringScan` (size or mtime changed while hashing; never reported as
corruption). A scan that
couldn't fully read a subtree is conservative: it reports an incomplete check
rather than false "missing" or "corrupt" results, and changes no trust.

**The mirror is a real backup, so it never mirrors damage.** A mirror pass
copies a file only when the primary currently verifies against its trusted
digest; the primary is re-hashed immediately before the copy. Anything not
currently verified is left alone and the existing mirror copy is preserved. A
mirror copy that has diverged is moved into a mirror-side quarantine **before**
its replacement is written, so a recoverable copy is never erased. Deletions are
never propagated — a mirror file whose primary is now missing is retained until
you acknowledge it. The library volume is only ever read.

**Restore heals the library, and only from bytes it can prove are good.** A
corrupt or missing primary is restore-eligible only if the mirror copy still
hashes to the trusted digest; corrupt-on-both-sides is reported and never
"restored" from bad bytes. Restore is the one Guardian surface that writes the
library, so it is the most defensive:

1. It opens the mirror without following symlinks and hashes the **same file
   descriptor** it will copy from, so a symlink swap or content change between
   planning and commit cannot slip through.
2. It refuses a corrupt primary that changed again since planning, and refuses a
   missing primary that has reappeared (it will not overwrite a file that came
   back).
3. It moves the corrupt original into a **same-directory quarantine before**
   installing the replacement — never Trash-first, so rollback never depends on
   Trash naming or volume availability.
4. It installs via a verified copy and an atomic, no-overwrite rename.
5. Every transition is journaled (`intent → original quarantined → replacement
   installed → finalized`). If a restore is interrupted after the original is
   quarantined but before the replacement is installed, recovery rolls the
   original back into place, so the library is never left missing.

Restore only ever touches the files you selected for review, and both the
library and mirror are locked for the whole run.

### Verify

Guardian as a whole is not available yet, but Verify, its read-only check, is,
in its own **Verify** workspace. It checks the photos and videos in a folder you
choose and tells you which of them changed or went missing since Chronoframe
last recorded them. Other files in the folder, including edit sidecars such as
`.xmp`, aren't checked, so a change to one of them is not reported. It
does not use the mirror or restore, and it never changes, moves, replaces or
deletes a file. Verify's records belong to the folder itself, not its path: renaming or moving the folder keeps them, and a different folder created at the old path starts with none. A
file that was never tracked and then disappears is not reported as missing,
because there is no record of it to compare against.

- **It reads only.** Verify writes nothing in the folder it checks. Its records
  (the trusted-digest manifest, a small change log, `verify_changes.json`, and its
  own schedule, `verify_schedule.json`) live under Application Support beside Guardian's manifest, keyed by
  the folder's identity. A CSV you export is refused if you pick a location
  inside the checked folder.
- **Tracking starts from one action.** **Start Tracking This Folder as It Is
  Today** records each photo and video that has no trusted record. A file whose current bytes
  match a completed Organize receipt is recorded from that receipt. A file whose
  bytes no longer match its receipt changed after Chronoframe copied it, so it is
  recorded from the receipt too and every check lists it as changed until you
  mark it as expected; it is never recorded as it is today. Every other
  photo and video is recorded as it is today. It runs only after a complete scan: if some
  folders couldn't be read, nothing is recorded (INV-33, which follows INV-23).
  A partial scan never starts tracking, never advances trust and never reports a
  file missing.
- **Tracking can't see the past.** Recording a file as it is today says nothing
  about whether it was already damaged before tracking started. Only a later
  change can be noticed.
- **Findings are not re-recorded for you.** A file whose bytes changed, or that
  is missing, keeps its old record on every later check. **Mark as Expected…**
  records the current bytes of the changed files you selected and stops expecting
  the missing files you selected, after you confirm, for changes you made on
  purpose. Verify records the bytes it saw in the check you reviewed; a file that changed again afterwards shows up as changed
  at the next check.
- **Restoring is up to you.** When a file changed or is missing, restore it from
  your own backup. Verify offers no restore and no mirror.
- **Scheduled checks** are optional, off by default, run only while Chronoframe
  is open, and send a notification only when something changed or went missing.

## What Happens After An Interruption

Chronoframe records intent before filesystem mutations where possible. On the
next launch—and again when History refreshes—it acquires the destination lock
and reconciles pending organize, deduplicate, and reorganize state.

Recovery distinguishes three situations:

- **Interrupted · Needs Drive** — a required external volume is unavailable or
  inaccessible. Reconnect and unlock the drive, then reopen Chronoframe or
  refresh History.
- **Trash Location Unverified** — macOS Trash cannot currently be inspected well
  enough to prove the recorded item location. Chronoframe preserves the journal
  and does not guess.
- **Manual Recovery Needed** — the filesystem no longer has one unambiguous safe
  interpretation. Chronoframe leaves the remaining evidence in place for manual
  inspection.

A permission denial is never treated as proof that a file is missing. Recovery
is idempotent: retrying it after reconnecting a drive or restoring permission
does not repeat a completed mutation.

### Sidecar companions (`.xmp`, `.aae`)

Organize copies edit sidecars with the photo they belong to. A companion is an
ordinary copy job, so it follows every Organize safeguard: it is queued before
it is copied, copied to a temporary name and verified by content hash, recorded
in the audit receipt, and never overwrites an existing file. Undo removes a
companion alongside its photo only when the companion's own content still
matches the receipt; each file is checked on its own, so a companion you have
edited since the copy is kept even when its photo is removed. Undo removes a
companion in no other way. The source folder is only read.

A companion with no single matching photo, or whose destination name is already
taken, is not copied. The preview lists each one (`Not copied: <file name>
(<reason>)`) and the run is not blocked. Nothing is guessed and nothing is
deleted.

Known gaps, none of which overwrites or deletes a file:

- If an outside program creates a file at a companion's planned name between
  the preview and the copy (Chronoframe itself is locked out by the destination
  lock), the copy takes a `_collision_N` name and the companion can end up apart
  from its photo.
- If a photo fails verification while its companion copies, the companion sits
  alone at the photo's planned name, and a later run may give the photo another
  sequence number.
- A crash in the middle of copying a `photo.jpg.xmp`-style companion leaves a
  temporary file that startup cleanup does not recognize.
- Reorganize does not recognize a `…_007.jpg.xmp` companion, so it stays where
  it is when its photo moves.

These are tracked as follow-ups to the executor and Reorganize code, which this
change leaves untouched.

<!-- takeout:begin -->
### Takeout dates and their `.json` files

A Google Takeout export puts a `.json` file beside each photo. Chronoframe
reads it only to offer a date: the date the photo was taken and the file name
recorded in it, nothing else. The file is opened read-only, links are never
followed, and only a regular file of at most 1 MiB is read. The source folder
is not changed.

The date is a suggestion (INV-38). It is offered in **Preview & Copy**, under
**Conflicting Dates** when it differs by more than a day from the date Chronoframe
found, and it never selects a folder or a file name on its own.

When Chronoframe finds no date inside the photo or in its name, it shows the
file's own date, with low confidence. In a Takeout that file date is usually the
day the export was made or unzipped, so the photo is planned into that day.
Nothing changes until you press **Use Google Takeout Date** on that photo, which
saves an ordinary date choice that you can undo.

The matched `.json` is copied beside its photo as a companion, named after the
photo's new name plus `.json` or `.supplemental-metadata.json`. It is copied
unchanged, verified by content hash, recorded in the receipt like the photo,
and never overwrites an existing file. Undo takes it away with its photo only
when its own content still matches the receipt. A `.json` that names two
photos, or no photo, is left out and listed in the Copy Summary; nothing is
guessed.

Deduplicate and Reorganize treat the copied `.json` as a sidecar of its photo,
in the form Chronoframe writes it (`photo.jpg.json` or
`photo.jpg.supplemental-metadata.json`): Reorganize moves it into the same folder
as the photo, and Deduplicate moves it to the Trash only together with that
photo, never when the photo is kept. Known limit: Deduplicate does not look for
the `.json` of a standalone video.
<!-- takeout:end -->

### Photos import checkpoints

An Apple Photos import first copies the originals you picked into a staging
folder, then sends that folder through the normal preview and verified copy.
If that first stage is interrupted, Chronoframe keeps the items it had finished
so the import can resume.

**Where it lives.** Not in the destination. Each import has its own staging
folder under Application Support (`photos_import_staging/<id>/`), and the
checkpoint, `.chronoframe_photos_checkpoint.json`, sits inside it. It records
the picked items, each completed item's files, the items that failed, and the
destination path chosen when the import started.

**What is kept.** The checkpoint is rewritten after every item completes or
fails. If you press Stop, the drive holding the staging folder runs low on
space, or the app stops unexpectedly, every completely exported item stays in
staging. The item in flight is not kept: Stop rolls it back, and after a crash
resume removes any leftover of it. If a checkpoint write fails, the export
carries on and a resume may offer fewer items than were prepared; the Photos
originals are unaffected.

**Low space.** Before each item, Chronoframe checks the available space on the
drive holding the staging folder and pauses the import below 2 GiB. The check runs
before an item is written, so a single large item can still use more than the
space that was available.

**What resume checks.** Before offering Resume, Chronoframe checks that every
completed file is present, is a regular file, and has the size recorded. An
interrupted import that fails this check is discarded, not resumed. Pressing
Resume repeats the check and also requires that Photos access allows reading and
that the destination path matches the one recorded. If you chose a different
destination, Resume stays unavailable until you choose the original one again,
or you discard the import. Resume does not re-hash the files. The planner
re-hashes every prepared file at preview, and any change to a file, or an extra
or missing file, stops the preview and requires preparing the import again.

**Nothing partial reaches the copy step.** Before exporting anything, resume
removes every file in the staging folder that the checkpoint does not record,
such as half of a Live Photo or a temporary file left by a crash. If one of them
cannot be removed, the resume does not start.

**Failed items are skipped.** An item that could not be read or written is
recorded as failed and skipped; it is not retried automatically. Select it again in a new import.

**One interrupted import.** Only the newest interrupted import is kept. When
Chronoframe next looks (at launch, when you open Photos, or when you start an
import), it removes older staging folders, folders with no valid checkpoint, and
folders whose files failed the check above. It also removes the folder of an
import that had finished preparing but had not been copied yet. If the app quits
or crashes after preparing finished and before the copy completes, that import
is not offered again and you prepare it again; your Photos library is not
affected. Starting a new import, or choosing Discard, deletes the interrupted
import's staging folder.

**What never happens.** Stop never deletes prepared files, and your Photos
library is never modified: the export only reads from it.

## On-Disk Evidence

Chronoframe stores support artifacts inside the selected destination:

- `.organize_cache.db` — validated file identities, copy queue and mutation
  state, review overrides (with the ledger of camera-clock correction batches),
  and incremental photo/video dedupe features.
- `.organize_logs/audit_receipt_*.json` — organize receipts.
- `.organize_logs/run_outcome_*.json` — the Copy Summary: one line per file
  Chronoframe found, what became of it, and the files it left out. Written
  beside the receipt after a copy, best effort; it never decides whether a copy
  succeeded, and Undo does not read it.
- `.organize_logs/dedupe_audit_receipt_*.json` — deduplicate receipts.
- `.organize_logs/dedupe_restore_record_*.json` — which files a restore has put
  back. It only tells History that a cleanup was restored; it never decides what
  a restore moves. Removing a cleanup from History moves it to the Trash with
  its receipt.
- `.organize_logs/dedupe_audit_receipt_*.json.spool` — append-only deduplicate
  recovery journal retained only when needed.
- `.organize_logs/reorganize_audit_receipt_*.json` — reorganize receipts.
- `.organize_logs/.chronoframe-operation.lock` — operation-lock diagnostics;
  the live file descriptor lock, not the JSON text, determines ownership.

Do not remove these artifacts while an operation is running or while History
shows interrupted work. Removing them can discard resume, recovery, history, or
undo information. Completed-run artifacts may be removed if you intentionally
accept losing those capabilities; Chronoframe will rebuild performance caches as
needed.

The Find a Photo list is not stored in the destination either. It is a cache
in Application Support (`lookup/index.db`) that Chronoframe rebuilds from the
Copy Summaries and receipts the next time History loads each destination, so
removing it loses nothing.

Saved Deduplicate reviews are not stored in the destination. They live under
Application Support (see Saved Deduplicate reviews above), and removing one
only discards your saved choices.

The Protected Folders list and Verify's records are also kept in Application
Support, and removing them does matter. Without the list, Deduplicate no longer
knows which folders you protected. Without its records, Verify can't report a
change that happened before you start tracking the folder again.

## Reporting A Safety Problem

Use GitHub's private vulnerability reporting flow for any case where originals
change unexpectedly, an unapproved file moves to Trash, a pair is split, a
receipt omits a mutation, recovery changes an ambiguous file, or concurrent
operations reach the same destination. Use synthetic media and remove personal
paths or metadata from logs before sharing them.

See [SECURITY.md](../SECURITY.md) for the reporting policy and
[Troubleshooting](TROUBLESHOOTING.md) for user-facing recovery steps.
