# Chronoframe Technical Documentation

This document collects the command-line, architecture, build, and artifact details that are useful for developers and advanced users. The root [README](../README.md) is intentionally focused on everyday app use.

## Command Line

Chronoframe ships a SwiftPM CLI executable under `ui/`:

```bash
# Preview only
swift run --package-path ui ChronoframeCLI --source ~/Photos/Unsorted --dest ~/Photos/Organized --dry-run

# Copy files
swift run --package-path ui ChronoframeCLI --source ~/Photos/Unsorted --dest ~/Photos/Organized

# Revert a previous transfer
swift run --package-path ui ChronoframeCLI --revert ~/Photos/Organized/.organize_logs/audit_receipt_20260417_103000.json
```

CLI flags:

| Flag | Description |
| :--- | :--- |
| `--source PATH` | Source directory to scan |
| `--dest PATH` | Destination root for organized output |
| `--profile NAME` | Load source and destination from `profiles.yaml` |
| `--dry-run` | Build the copy plan and write a CSV without copying |
| `--folder-structure` | Output layout: `YYYY/MM/DD`, `YYYY/MM`, `YYYY`, `YYYY/Mon/Event`, or `Flat` |
| `--skip-verify` | Skip re-hashing each file after copy (verification is on by default) |
| `--revert PATH` | Undo a previous run using its audit receipt JSON |
| `--rebuild-cache` | Force a full rebuild of the destination index |
| `--start-fresh` | Discard any resumable copy queue and start the transfer from scratch instead of resuming |
| `--workers N` | Hashing thread count |
| `--json` | Emit JSON progress events |
| `-y`, `--yes` | Auto-confirm prompts |

The native app is still ahead of the CLI for Review editing, Smart Event acceptance, Library Health, and Deduplicate UI workflows. The CLI covers the important organize, transfer, cache, profile, JSON event, and revert flows through the same Swift engine as the app.

The CLI participates in the same destination-wide operation lock as the app, App Intents, recovery, and reorganize flows. If another process owns the selected destination, it exits immediately with a plain-language busy error and does not scan or mutate media.

## Generated Files

Chronoframe writes shared artifacts inside the destination:

| Path | Purpose |
| :--- | :--- |
| `.organize_cache.db` | SQLite cache, copy queue, dedupe feature cache, review overrides, and the ledger of camera-clock correction batches |
| `.organize_log.txt` | Plain-text run log |
| `.organize_logs/dry_run_report_*.csv` | Dry-run plan export |
| `.organize_logs/preview_review_*.jsonl` | Review data for the app's Review tab, one item per line, including the optional `cameraModel` (the camera make and model read from a photo; absent for videos, for photos with no Make or Model, for dates taken from a file name or the file system, and in files written by older versions) |
| `.organize_logs/audit_receipt_*.json` | Transfer receipt used by revert |
| `.organize_logs/run_outcome_*.json` | Outcome record (v1): one item per file found, with its outcome, and what discovery left out. Written by the engine after a transfer, best effort; History lists it as **Copy Summary**. Revert does not read it |
| `.organize_logs/dedupe_audit_receipt_*.json` | Deduplicate receipt used by dedupe revert |
| `.organize_logs/dedupe_restore_record_*.json` | Which of that receipt's files a restore has put back, and whether all of them are. History reads it to stop offering Restore; the receipt is not rewritten |
| `.organize_logs/dedupe_audit_receipt_*.json.spool` | Versioned newline-delimited dedupe mutation journal, retained only when recovery evidence is needed |
| `.organize_logs/reorganize_audit_receipt_*.json` | Reorganize move receipt used by revert and interruption recovery |
| `.organize_logs/.chronoframe-operation.lock` | Cross-process destination lock plus advisory diagnostic JSON |

Important SQLite tables:

| Table | Purpose |
| :--- | :--- |
| `FileCache` | Source and destination path identity cache |
| `CopyJobs` | Persisted copy queue for resume |
| `DedupeFeatures` | Cached Vision feature prints, dHash, dimensions, dates, and quality scores |
| `DedupeVideoFeatures` | Versioned sampled-frame hashes, decode outcomes, dimensions, and keeper metadata for perceptual video matching |
| `DedupeMutationIdentities` | Path, size, mtime, and content identity recorded for dedupe mutation targets |
| `ReviewOverrides` | User date and event corrections (including `date_conflict_accepted` for conflicting-date review) for future preview and transfer planning |
| `ReviewOverrideBatches` | One row per camera-clock correction batch: `batch_id`, `created_at`, `kind` (`shift` or `assignDay`), `detail` (machine JSON of the correction), `item_count`, `undone_at` |
| `ReviewOverrideBatchItems` | For each batch and each row it wrote, what the batch wrote (`written_capture_date`, `written_bucket_tz_offset`) and what the row held before (`prior_capture_date`, `prior_bucket_tz_offset`, `prior_conflict_accepted`, `prior_conflict_accepted_source`, `prior_date_is_item_specific`, `prior_batch_id`); this is what undo restores from |

`ReviewOverrides` also carries two nullable columns added in schema version 5: `batch_id` (the batch that wrote the row; NULL for every row saved by hand) and `bucket_tz_offset` (the UTC offset in seconds that decides the row's day folder; NULL means the UTC day, as before). The schema version is stored in `Meta` under `schema_version` and is now 8 (2026-12-30). Opening an older cache adds the two columns and creates the two tables in one transaction; existing override rows keep both columns NULL and plan exactly as before. Schema version 6 adds a third nullable column, `date_conflict_accepted_source` (the source of the alternative date a kept decision was made against, so an old Keep never hides a Google Takeout offer); rows saved earlier keep it NULL. Schema version 7 adds `prior_conflict_accepted_source` to `ReviewOverrideBatchItems` so batch undo restores that accepted source. Schema version 8 adds `date_is_item_specific` to `ReviewOverrides` and `prior_date_is_item_specific` to `ReviewOverrideBatchItems` (both `INTEGER NOT NULL DEFAULT 0`) so a path-specific Takeout date choice is never inherited by identical files and batch undo preserves it.

Verify (the read-only folder check) keeps its records outside the folder it checks, under Application Support (`Chronoframe/guardian/<libraryUUID>/`), beside Guardian's `manifest.db`:

| Path | Purpose |
| :--- | :--- |
| `guardian/<libraryUUID>/verify_schedule.json` | Verify's own next-run, last-attempted and last-succeeded dates, apart from the hidden Guardian workspace's `schedule.json`. A folder checked before this file existed reads its dates once from `schedule.json`; an unreadable file reads as never scheduled, which can only cost a catch-up check |
| `guardian/<libraryUUID>/verify_changes.json` | Verify change log: when each changed or missing file was first found and last seen. Versioned JSON; an unreadable log is treated as empty, which can only make a "change found" date later, never lose a finding |

State kept outside the destination: the file-name index for Find a Photo (`lookup/index.db` below), [Saved Deduplicate Reviews](#saved-deduplicate-reviews), NAS assessment ([Application Support Layout](#application-support-layout)), Apple Photos import staging (see [Apple Photos Import](#apple-photos-import)), and Watched Sources, which keep their SQLite store (`WatchedSources` and `Checkpoint` tables) at `watched_sources.db` in Application Support.

### Lookup Index

The Find a Photo index lives outside every library, under the app's Application Support folder (`Chronoframe/lookup/`):

| Path | Purpose |
| :--- | :--- |
| `lookup/index.db` | SQLite cache (`Mappings`, `IndexedRecords`) behind History's Find a Photo. A derived cache: safe to delete, and rebuilt from the destination's outcome records and receipts when History loads |

`Mappings` holds one row per `(destination_root, run_id, source_path)` with the lower-cased source name, role, owner, identity, outcome, destination path, finish time, receipt path and Photos asset identifier. `IndexedRecords` remembers which record and receipt files (by relative path and size) were already read, so a load re-reads only new or changed files. A full or free-batch record replaces every row of its copy; a continued copy's record upserts its rows. A receipt with no outcome record (copies made before the record existed) is indexed as `copiedVerified` rows only, and never over a row that came from an outcome record. Search is a case-insensitive substring match on the original name, with LIKE wildcards escaped; an empty name matches nothing. Rows written by a newer app that this version cannot interpret are left out of results. The index is opened with `FULLMUTEX`, `busy_timeout=30000` and WAL, as the NAS assessment store is; WAL is allowed here because the file is not in a library. Under XCTest or a UI-test scenario the app uses a temporary index instead. When History shows a destination whose root differs from the one a record was written with, `ingest(record:relativePath:fileSize:destinationRoot:)` stores that record's rows and its `IndexedRecords` mark under the shown root, replaces the record's root prefix on each destination path (exact string comparison at a `/` boundary), and in the same transaction deletes the run's rows and the indexed mark under the old root, so Find a Photo follows a renamed or moved destination for copies that have a Copy Summary, and a rename back or a duplicated library folder is read again when History next shows it (each copy of a duplicated folder is indexed again when History next shows it). A legacy receipt that carries a run ID, re-read under another root, removes its own rows and mark from any root that had indexed it as a legacy receipt (same run ID and receipt path) instead of listing its files twice; rows of a root that never indexed that receipt as a legacy one are never removed this way, and a receipt with no run ID stays listed under each root that read it. Receipts older than Copy Summary records keep the paths written in them; presence reports a missing path outside the hit's root as Unavailable, never Missing. Search returns every `copiedVerified` row, and of the other outcomes only the newest row per destination and source file (ties go to the greatest run ID) and only when no `copiedVerified` row of that file finished at the same time or later, all chosen among the rows that pass the filters and before the result limit, so a file seen again by later copies is listed once for those, with its newest date, and is not listed as not copied after a later copy succeeded.

`MediaLookupPresenceEvaluator` answers `present`, `missing`, `unavailable` or `notApplicable` for a hit through `POSIXFilesystemPresenceChecker` (`lstat`, never follows a link, never deletes). `inaccessible` is `unavailable`. `missing` counts only when the hit's destination root itself exists; otherwise it is `unavailable`, because an unmounted drive makes every path under it read as missing. The destination check does not follow links.

### Saved Deduplicate Reviews

Deduplicate review state lives outside the folder being reviewed, under the app's Application Support folder (`Chronoframe/dedupe_reviews/`):

| Path | Purpose |
| :--- | :--- |
| `dedupe_reviews/<key>.json` | Saved review for one dedupe folder: Keep/Delete choices with the content identity of each file, reviewed groups keyed by their members' sorted identities, the focused group, a settings fingerprint, and the save time. `<key>` is the folder's standardized path, base64url-encoded without padding. Sorted-key JSON with ISO-8601 dates, replaced atomically; format version 1 |

A save with no choices and no reviewed groups removes the file instead of writing it. A file that is missing, unreadable, or a different version loads as no saved review. Restore sets review state only: it builds no plan and approves no commit. The file is written after a user change (debounced by half a second), on pause, cancel, reset, rescan and app termination, and removed when a commit for that folder finishes or by **Discard Saved Review**. Restore and drop rules are in [Safety and Recovery](SAFETY_AND_RECOVERY.md#saved-deduplicate-reviews).

### Protected Folders

The folders a person has marked as protected for one dedupe folder live beside the saved reviews, under `Chronoframe/dedupe_folder_rules/`:

| Path | Purpose |
| :--- | :--- |
| `dedupe_folder_rules/<key>.json` | Protected folders for one dedupe folder (INV-35): `version` (1), `folderPath` (the standardized dedupe folder when saved), `protectedRelativePaths` (no leading `/`, no `.` or `..` component, sorted), `preferredRelativePaths` (not used yet, written empty), `savedAt`. `<key>` is `DeduplicateReviewKeys.folderKey`, the same key as `dedupe_reviews/`. Sorted-key JSON with ISO-8601 dates, replaced atomically |

Paths are stored relative to the dedupe folder. The file is named for the folder's identity (a hash of the volume UUID and the folder's inode), so a renamed or remounted dedupe folder keeps its list; a folder whose identity cannot be read (not mounted, no access, a volume without a UUID) falls back to a name made from its standardized path, and a file written by an earlier build under the path name is found by that fallback and moved to the identity name on first load. A folder deleted and recreated, or copied or moved to another drive (a new inode and volume UUID), is a new folder and starts with no list, and nothing blocks removal for it. A volume with no UUID keeps the path-named file, so renaming or moving the folder there, or remounting the share under another path, loses the list the same way. Both gaps are accepted for 2.1 (D-PRF-143, December 2026) and are described to users in the FAQ and in [Safety and Recovery](SAFETY_AND_RECOVERY.md#protected-folders). When the dedupe folder itself cannot be examined (not mounted, no access, closed scope) and the rules directory holds any identity-named file, `load` returns `.rootUnreachable` (the file may belong to another library, so the card offers no Start a New List, only "plug in its drive or choose the folder again"); if the rules directory itself cannot be inspected it returns `.unreadable`. Both block removal until resolved; this check never reads an inaccessible root as "no list". A protected folder inside the dedupe folder that is renamed or missing sets the block. The file is app-side state outside the folder; nothing is written into the folder or into a protected folder. A save with an empty list removes the file. Unlike the saved review, a file that exists but cannot be used (not readable, not valid JSON, or a version other than 1) loads as `.unreadable`, never as "no rules"; only a missing file loads as none. `DeduplicateFolderRulesResolver` turns the list into absolute folders and reports `protectedFolderMissing` or `protectedFolderUnavailable` from an `lstat` check; an inaccessible path is never read as missing. Any problem sets `DeduplicateSessionStore.protectionBlock`, which empties the plan and disables the commit and free-batch paths until the list is fixed.

`DeduplicationProtection` is the one matcher the planner, free batch, session store and engine share. It standardizes the path lexically, applies Unicode NFC, lowercases, and tests equality or a `/`-bounded prefix against each protected folder. It performs no filesystem access and does not resolve links. An entry that is empty or not absolute makes it protect every path. `DeduplicationPlanner.plan` forces Keep on a protected member, a member whose enabled-kind partner or sidecar is protected, and a member that owns a protected sidecar, and ends with a sweep that drops any protected item and its whole mutation unit. `NativeDeduplicateEngine.commit` independently throws `DeduplicateProtectionRefusal` (a count, no paths) before the network check, the lock, the run ID or any write. Organize, Revert, Reorganize and Guardian do not read these files. See [Safety and Recovery](SAFETY_AND_RECOVERY.md#protected-folders).

## Architecture

Chronoframe ships a native macOS app and a SwiftPM CLI.

```text
Chronoframe/
  ui/
    Sources/
      ChronoframeCore/      # Native Swift domain engine
      ChronoframeAppCore/   # Stores and app services
      ChronoframeApp/       # SwiftUI app and views
      ChronoframeCLIKit/    # Swift CLI parser and runner
      ChronoframeCLI/       # Swift CLI executable
      ChronoframePackaging/ChronoframePackagingTool/  # Bundle validation
      ChronoframeIconTool/  # Retired hexagon icon renderer
      ChronoframeVideoCalibrationTool/  # Video dedupe calibration
      ChronoframeNASProbeTool/  # Real-share NAS qualification
      ChronoframeSampleLibraryTool/  # Reviewer sample library (docs/REVIEWER_SAMPLE_LIBRARY.md)
    Tests/
    Chronoframe.xcodeproj
  docs/screenshots/
  script/
```

Native Swift core modules include:

| Module | Responsibility |
| :--- | :--- |
| `MediaDiscovery` | Source and destination media discovery |
| `MediaDateResolver` | Rich date source and confidence resolution |
| `FileIdentityHasher` / `BLAKE2bHasher` | Content identity hashing |
| `DryRunPlanner` | Override-aware preview and transfer planning |
| `CopyPlanBuilder` | Destination routing, sequence allocation, duplicate routing |
| `TransferExecutor` | Atomic copy execution and verification |
| `RevertExecutor` | Hash-verified transfer revert |
| `ReorganizeExecutor` | Destination layout migration |
| `DeduplicateScanner` | Exact and visual duplicate analysis |
| `DeduplicationPlanner` | Keep/delete mutation planning |
| `DeduplicateExecutor` | Trash commit and dedupe revert |
| `DestinationOperationLock` | Non-blocking cross-process destination mutation lease |
| `MutationRecoveryCoordinator` | Idempotent reconciliation of pending organize, dedupe, and reorganize state |
| `LivePhotoMetadataLoader` | Bounded and cancellable Live Photo movie metadata loading |
| `LibraryHealthScanner` | On-demand destination health checks |
| `Guardian*` (probe, classifier, manifest, mirror, restore) | Library Guardian engine; ships behind the disabled `GuardianCapability.isEnabled` flag |
| `GuardianVerify*` (baseline, report, engine, capability) | Verify, the scrub-only use of the Guardian probe, classifier and manifest; on in release builds through `GuardianVerifyCapability`. See [Verify](#verify) |
| `NAS*` | NAS assessment, copy-destination qualification, remote copy policy, volume classification |

The app and CLI use the Swift engine for preview, transfer, revert, and reorganize. The old backend and hybrid adapter have been retired.

## Mutation Safety And Recovery

Every destination-changing surface acquires `.organize_logs/.chronoframe-operation.lock` with `flock(LOCK_EX | LOCK_NB)`. The lease is held across prompts, execution, receipt finalization, and startup recovery. The JSON stored in the lock file is diagnostic only; the open descriptor lock is authoritative and is released automatically if a process exits.

Durable mutation evidence is operation-specific:

- **Organize:** `CopyJobs` stores the run ID, intended/actual destination, and mutation state. A `PENDING` receipt and transfer spool are written before final receipt assembly. Recovery hashes a finalized-but-unrecorded destination before promoting it to copied state.
- **Deduplicate:** a `PENDING` receipt plus schema-v2 JSONL journal records intent, quarantine, expected identity, predicted/actual Trash locations, and bookmark recovery data. Recovery restores a surviving quarantine entry or verifies Trash content before finalizing the receipt.
- **Reorganize:** a `PENDING` receipt contains every planned move and its expected hash before execution. Recovery reconciles source/destination presence and content into moved, intended, or failed states.

`MutationRecoveryCoordinator` runs after bookmark restoration and under the destination lock. Filesystem checks distinguish `missing` from `inaccessible`; permission denial and an unavailable volume never count as absence. Ambiguous records remain in place with `needsVolume`, `trashLocationUnverified`, or `manualActionRequired` state for History to display.

INV-30 extends that rule to reporting. Presence is `exists`, `missing` or `inaccessible` (`FilesystemPresenceChecking`), and revert, the receipt viewer and Find a Photo treat `inaccessible` as "couldn't be checked", never as absent. `RevertExecutor` takes the checker as an init parameter. Before its loop it checks whether the destination root itself exists; when it does not (an unmounted drive), a `missing` answer is handled like `inaccessible`. An entry that cannot be checked is skipped with a warning, counted in `RevertExecutionResult.unavailableCount`, and neither opened nor deleted. The content-hash gate (INV-08) is unchanged. The destination check does not follow links, so a destination that is a link to an unmounted drive reads as reachable.

See [Safety and Recovery](SAFETY_AND_RECOVERY.md) for the user-facing contract and artifact-retention guidance.

## NAS Support

The NAS Library workspace is behind `NASCapability.isEnabled`: not available in release builds yet, and on in DEBUG builds with `CHRONOFRAME_ENABLE_NAS=1`. The remote copy policy, the journal policy, the share lease, and the CLI refusal are not behind the flag. They apply to every network or unclassifiable destination. Deduplicate also refuses any folder that isn't on a local volume (network or unclassifiable) through `NASDeduplicateFolderRefusal`, at the folder picker, the history shortcut, the scan entry, and inside the engine; that refusal is not behind the flag either, and its message mentions NAS Library only when the flag is on. Before an Organize preview or transfer plans anything, `NASCopyDestinationQualifier` (called from `OrganizerEngine.prepare`, after destination recovery, under the destination lock) probes a network or unclassifiable destination with the same `renamex_np(RENAME_EXCL)` call the executor uses, on an empty file created and removed in `.organize_logs`, and throws `NASCopyDestinationRefusal` when the rename is unsupported (ENOTSUP, EINVAL or ENOSYS); local destinations are not probed, and the result is not cached. This gate is not behind the flag either, and the executor's own abort stays as the backstop.

### Application Support Layout

NAS assessment state lives outside the assessed library, under the app's Application Support folder (`Chronoframe/nas/`):

| Path | Purpose |
| :--- | :--- |
| `nas/libraries.json` | Saved NAS libraries (folder bookmark and last observed share identity). Sorted-key JSON with ISO-8601 dates, replaced atomically |
| `nas/libraries/<uuid>/assessment.db` | SQLite assessment store for one library: `Meta`, `Scans`, `Directories`, `Items`, `Issues`, `ReviewChoices`, `ReviewState` |
| `nas/leases/<key>.lock` | Per-share lease file. `<key>` is 32 hex characters derived from file system type, share name (or `fsid:<id>` when the share name is unknown), and the share root's file ID. The server host is left out so DNS and IP aliases of one share are designed to collide. |

A scan keeps its latest two generations; review choices and review state are not pruned. The app points the lease directory at `nas/leases` at launch (`NASStartup.configureForApp()`); the CLI never sets it. If the lease folder can't be created, the app can't take the lease and the change does not start.

### Journal Policy

`OrganizerDatabase` takes a journal policy (`automatic`, `writeAheadLog`, `rollbackDelete`). `automatic` classifies the folder holding `.organize_cache.db`:

- Local volume: write-ahead logging, as before (`busy_timeout=30000`, `journal_mode=WAL`, `synchronous=FULL`, `wal_autocheckpoint=1000`).
- Network or unclassifiable volume: `journal_mode=DELETE` and `synchronous=FULL`, each read back. If SQLite doesn't report `delete` (for example, another connection still holds the WAL, which makes the switch fail), or `synchronous` doesn't read back as `2`, the open is refused with the "copy records on this network folder" message and nothing is copied. `-wal`, `-shm`, and `-journal` files are never deleted.

Read-only opens ignore the policy.

### Probe Tool

`ChronoframeNASProbeTool` is a local-only SwiftPM executable for real-share qualification evidence. CI builds it but never runs it. Run it only against an empty, disposable folder you created on the share. Run from the repo root after `script/swift_local.sh build`:

```bash
ui/.build/debug/ChronoframeNASProbeTool probe --test-dir "/Volumes/<share>/<empty-test-folder>" > probe.json
ui/.build/debug/ChronoframeNASProbeTool make-corpus --dest "/Volumes/<share>/<empty-corpus-folder>" --manifest "$HOME/nas-corpus-manifest.json" --files 10000 --duplicate-percent 20 --seed 42
ui/.build/debug/ChronoframeNASProbeTool assess-parity --root "/Volumes/<share>/<corpus-folder>" --state-dir "$HOME/nas-parity-state" > parity.json
```

`probe` writes inside `.chronoframe-nas-probe-<uuid>/` on the share and removes it. `make-corpus` needs an empty destination. `assess-parity` only reads the corpus and keeps its state on this Mac.

## Organize Details

Supported destination layouts:

| Layout | Example |
| :--- | :--- |
| `YYYY/MM/DD` | `2024/06/15/2024-06-15_001.jpg` |
| `YYYY/MM` | `2024/06/2024-06-15_001.jpg` |
| `YYYY` | `2024/2024-06-15_001.jpg` |
| `YYYY/Mon/Event` | `2024/Jun/Tahoe Trip/2024-06-15_001.jpg` |
| `Flat` | `2024-06-15_001.jpg` |

Files are numbered per day. A RAW file and its JPEG or HEIC partner from the same folder share one number (`2024-06-15_011.DNG` and `2024-06-15_011.JPG`), so Deduplicate still treats them as a pair after Organize (INV-37). `PairedSequenceAllocator` decides this for `CopyPlanBuilder` and both `DryRunPlanner` paths: only primary (non-duplicate) copies are paired, only with a RAW filed on the same day, and a second file with an extension already sharing the number takes a number of its own, so two destinations never differ only by case. The day's sequence width and overflow warning are sized by its distinct numbers, not its file count. Existing library files and receipts are not renumbered.

`YYYY/Mon/Event` uses an accepted event override when one exists. Without an accepted override, it preserves the existing behavior of using the source file's immediate parent folder as the event segment. Files without a date route to `Unknown_Date/`.

Preview scans the source and destination, hashes content, resolves dates, classifies files, writes artifacts, and shows a transfer plan before any copying happens.

The Review tab is built from `.organize_logs/preview_review_*.jsonl` and includes:

- Ready to copy items.
- Already-in-destination items.
- Exact duplicates.
- Unknown dates.
- Low-confidence dates.
- Hash or read errors.
- Planned destination paths.
- Event suggestions when Smart Events are enabled.

Inline edits save durable overrides by content identity plus source path. If the user edits a date or event name, the preview becomes stale and must be rebuilt before transfer.

### Batch camera-clock correction

**Fix Camera Clock…** in the Review panel shifts every selected capture time by one amount, or sets one date, for many items at once. Selection is by folder, camera or day range inside the current preview. The sheet lists the old date, new date, old folder and new folder of every affected item. It does not show the new file names: the number in a file name is assigned per day folder when the preview is rebuilt, so the sheet points to **Rebuild Preview** for final names.

- **What a batch writes.** Review overrides in `.organize_cache.db`, in one transaction (all rows or none), plus a ledger entry. It never writes to a source file or its metadata (it only reads files, to find RAW and JPEG and Live Photo pairs), and never touches a receipt. After a batch the preview is marked out of date, so a copy cannot start until the preview is rebuilt.
- **Which folder an item lands in.** A batch row stores its own `bucket_tz_offset`. For a photo whose date carried an EXIF UTC offset the batch keeps that offset, so a shifted `02:00 +05:00` shot still files under its local day. The planner buckets an override row by that offset when it has one and by the UTC day when it does not. A batch always writes an explicit offset, `0` for a photo that had none: it files under the same UTC day, and the Review list then shows the date on that day instead of in the viewer's zone.
- **Who joins a batch.** RAW and JPEG pairs and Live Photo pairs (found in the same folder, the same way Deduplicate finds them) move together with the item you selected. Every other exact copy of a selected item also joins, so an exact copy never changes folder without being listed. If an identity group cannot be changed as a whole (one member has no date, is outside the valid years, is already in the library, could not be read or would not change), the whole group is skipped and listed with the reason, so identical files never end up in different folders. In the same way, a pair member whose partner is listed but skipped is skipped too ("The file it belongs with cannot be corrected"), and the two rules are applied until neither changes anything. The day filters compare the day each file is filed under, and their defaults are the first and last of those days. The sheet previews folders with the source folder and folder structure the loaded preview was planned with, and reads pair metadata inside that source's security scope.
- **Limits.** A result outside the years 1900 to 2100 is skipped. A shift is limited to 3652 days and 12 hours. One batch can write at most 200,000 rows.
- **Undo.** **Undo Last Batch** undoes the newest batch that has not been undone; there is no way to choose an older one. Each row that the batch still owns goes back to its prior date, offset and kept-decision, or is deleted if it held nothing else. A row the batch created for an exact copy that only inherited its identity's single row (`prior_inherited` in `ReviewOverrideBatchItems`) is deleted while its event name is still the inherited one, so the planner's single-row fallback reaches every copy again. A row whose date was changed by hand since, a row that a later batch wrote, and a missing row are left alone and counted. An event name added after the batch is kept. Chronoframe keeps the ledger of the last 20 batches (`pruneReviewOverrideBatches(keepNewest: 20)` runs after each apply). A preview rebuild waits for every queued override and batch write before planning.
- **Camera model.** `cameraModel` is read from the photo's TIFF `Make` and `Model` while the date is read, with the make put in front of the model unless the model already starts with it (make "Canon" and model "EOS R5" give "Canon EOS R5"; make "Canon" and model "Canon EOS R5" also give "Canon EOS R5"). It is used only to choose which items to select.

### Sidecar companions

Organize copies `.xmp` and `.aae` files (edit metadata written by Lightroom, darktable, Capture One and the iPhone Photos app) beside the photo they belong to. A companion is an ordinary copy job: it goes through the same queue, atomic copy, verification, audit receipt and revert as any photo, and nothing in `TransferExecutor`, `RevertExecutor`, `.organize_cache.db` or the receipt schema is companion-specific. Only discovery and planning know about companions.

- Discovery lists companions separately from media (`MediaDiscovery.discoverMediaAndCompanions`). A companion is never a media entry and is never counted as one. Hidden files are still skipped. Deduplicate, Guardian, Watched Sources and Library Health do not see companions as media.
- `CompanionResolver` pairs a companion with a media file in the same folder when its name is `<media stem>.<ext>` or `<media full name>.<ext>`, compared case-insensitively. An iPhone `IMG_E1234.AAE` also pairs with `IMG_1234.*`. Photos, RAW files and videos are all eligible owners.
- Exactly one owner resolves the companion. Zero owners, or several (a RAW+JPEG pair sharing `photo.xmp`, or a Live Photo's still and video), leave it unresolved.
- The destination is the owner's final destination (after collision naming and duplicate placement) with the companion's own extension: `IMG_1.xmp` becomes `<owner dest stem>.xmp`, and `IMG_1.jpg.xmp` becomes `<owner dest name>.xmp`. It lands in the owner's folder and is never named independently. `.aae` keeps its on-disk spelling. If the owner is skipped, already present or excluded, the companion is skipped with it.
- Unresolved companions are not copied and never block the run. The reasons are: more than one matching photo, no matching photo, the destination name is already taken (on disk, or by another planned file such as `IMG_1234.AAE` and `IMG_E1234.AAE` mapping to one name), and the companion could not be read.
- Counts: planning, progress, free-space estimates and `copiedCount` count companions as files. `RunMetrics.plannedCompanionCount`, `copiedCompanionCount` and `unresolvedCompanionCount` let the summary say `N photos and videos, M sidecar files`. The copied split is read from the run's finalized audit receipt (destinations that are companions); when that receipt cannot be matched, a run with no failed or skipped files counts every planned companion and any other run leaves the split off.
- Preview: `SwiftOrganizerEngine` emits one warning issue per unresolved companion after planning, worded `Not copied: <file name> (matches more than one photo)`, `(no matching photo)`, `(that name is already taken in the destination)` or `(could not be read)`. They appear in the Problems tab, and the preview headline shows `M sidecar files not copied`. Warnings do not turn a finished run into "Copy finished with problems".
- A free test batch keeps each companion with its owner: `DryRunPlanningResult.reduced(to:)` drops a companion whose owner is not in the batch. Companions count as files toward the trial allowance.
- In drag-and-drop manifest mode only companions that were themselves dropped are candidates; siblings of a dropped photo are not probed.
- The source is read-only and nothing is written beside sources.

<!-- takeout:begin -->
### Takeout dates

A Google Takeout export holds a `.json` file beside each photo. Chronoframe reads it for two things only, `title` (the original file name) and `photoTakenTime.timestamp` (Unix seconds, UTC), and offers the date as an alternative in the existing date review. It is always on for folder sources (Organize, the command line, Watched Folders) and has no setting. When a Photos import supplies date hints, Takeout files are not used. Discovery hands each `.json` it would otherwise list as an unsupported type to the planner, which lists the ones it does not use as unsupported types; `.json` is not added to the companion extensions, so Reorganize, Deduplicate, Guardian and Library Health still see only `.xmp` and `.aae`. The code is `TakeoutSidecarResolver`, `TakeoutSidecarReader` and `TakeoutDateReview` in `ChronoframeCore`.

**Matching.** Names are compared in the same folder only, ignoring case and Unicode form. A `.json` pairs with a photo or video in three forms:

- `name.ext.json`
- `name.ext.supplemental-metadata.json`
- a shortened name, such as a photo name or a `.supplemental-metadata` suffix cut short. These forms are observed in real exports, not documented by Google, and no fixed length is assumed. A shortened name matches only when the file name recorded in the `.json` (`title`) names exactly one photo in the same folder and the `.json` name is a shorter beginning of that photo's name plus `.supplemental-metadata`.

On an exact name, a recorded `title` that names a different file rules the pairing out; a missing `title` does not. A `.json` must look like a Google file (a `title` text or a `photoTakenTime` object) to be used. A `.json` that names two photos (possible only on a case-sensitive volume), or no photo, is left out as an unsupported file and never guessed. A photo may have both an exact and a supplemental `.json`, and both are used. Photos with numbered duplicate names (`Photo(1).jpg`, whose `.json` is `Photo.jpg(1).json`) and edited copies (`-edited`) get no sidecar and no Takeout date in this version. A `.json` in another folder than its photo is not used, so every Takeout zip must be extracted into one folder.

**Reading.** The reader opens the `.json` read-only without following links, checks on the open descriptor that it is a regular file, reads it only if it is at most 1 MiB (1,048,576 bytes), and never writes to it. A date of `0`, before 1900, or more than a day after the scan is ignored; the `.json` is still matched and copied. Two `.json` files for one photo that disagree to the second give no date, and both still copy.

**Offering the date.** When Chronoframe found no usable date, the Takeout date is offered and the row stays under **Unknown date**. This is rare: a photo with no date inside it or in its name falls back to the file's own creation or modification date (low confidence), so it is compared like any other dated photo. Otherwise, when the days differ by more than one, the row is flagged **Conflicting dates** and the Takeout date replaces any file-name alternative; within a day, nothing changes. The offer never changes the chosen date, its source, its confidence or any destination path (INV-38). Pressing **Use Google Takeout Date** saves an ordinary review override, which files the photo by the UTC day of the recorded time (the offered date is shown as that UTC day), so the offered day can differ from the day your clock showed.

**Copying the `.json`.** A matched `.json` is an ordinary companion copy job, and its bytes are copied unchanged. Its destination is the photo's final destination file name plus `.supplemental-metadata.json` (for the supplemental form, or a shortened form cut inside the suffix) or `.json` (every other form), beside the photo and following its collision name, so `2019/06/2019-06-03_001.jpg` has `2019/06/2019-06-03_001.jpg.json`. It is verified, recorded in the receipt, never overwrites a file (a taken name is listed as not copied), and undo takes it away with its photo only when its content still matches the receipt. Copied `.json` files count as sidecar files, and Find a Photo and the Copy Summary list them as companions.

**Later tools.** Reorganize moves the copied `.json` with its photo (`ReorganizeExecutor.parseFileBucket` reads `<managed name>.<media ext>.json` and the `.supplemental-metadata.json` form), and Deduplicate detects it as a sidecar of that photo (`DeduplicatePairDetector.detectSidecars`, appended form only), so it goes to the Trash only with the photo it names and stays when the photo is kept (INV-14). **Limit.** Deduplicate does not look for the `.json` of a standalone video, which has no sidecar handling at all.
<!-- takeout:end -->

### Outcome record (v1)

`SwiftOrganizerEngine.startTransfer` and `resumeTransfer` write `<destination>/.organize_logs/run_outcome_<stem>.json` after `TransferExecutor` returns and before the final summary, while the destination lease is still held. `TransferExecutor` is not involved. `<stem>` is the first receipt's stem without `audit_receipt_`, else `<yyyyMMdd_HHmmss>_<RUNID>` in local time. A continued copy's record gets `_resumed` (then `_resumed_2` and so on), so it never replaces the first. The file is written through `DestinationMetadataFile.replaceFile` (INV-26) and decoded with ISO 8601 dates; the decoder tolerates added keys, and a `version` above 1 is refused with `RunOutcomeRecordIOError.unsupportedVersion`. After the engine writes the Copy Summary of an ending that copies nothing, `RunOutcomeRecordIO.removeSupersededNoCopyRecords` removes older no-copy records with the same `sourceRoot`, `scope` and `sourceKind`: a record is skipped, by file name and before it is read, when any `audit_receipt_*` file carries its run ID, and it is removed only when it is a regular file with one link that lists no receipt and no `copiedVerified` or `unresolved` item (INV-26, INV-30); Find a Photo forgets a removed record's rows only when the logs folder is reachable and the file is confirmed missing.

Fields: `version`, `runID`, `scope` (`full`, `freeBatch`, `resumed`), `sourceKind` (`folder`, `applePhotos`), `receiptRelativePaths` (every receipt of the run ID, sorted), `sourceRoot`, `destinationRoot`, `startedAt`, `finishedAt`, `runStatus`, `items` and `exclusions`. An item has `sourcePath`, `sourceName`, `role` (`media`, `companion`, `editedVersion`), `ownerSourcePath`, `identityRawValue`, `outcome`, `destinationPath`, `detail`, `previewStatus` and `photosAssetIdentifier`. `exclusions` has `counts` (complete, keyed by reason), `listed` (the first 5,000 paths with a reason: `hidden`, `unsupportedType`, `skipRule`, `symlinkOrPackage`, `cloudDataless`, `attributesUnreadable`, `outsideRoot`) and `unassessedDirectories` (folders discovery could not read).

`RunOutcomeRecordBuilder.build` is pure. Outcomes are `copiedVerified`, `alreadyPresent`, `skipped`, `unreadable`, `failed`, `waiting`, `companionNotCopied` and `unresolved`. Precedence for one source, first match wins:

1. A receipt entry lists the source: `copiedVerified`, destination and hash from the receipt.
2. Else the `CopyJobs` row: `FAILED` is `failed`; `SKIPPED` is `skipped`; `COPIED` is `unresolved` with detail `copiedNotInReceipt`; `PENDING` is `unresolved` with detail `pending`.
3. Else, with no job row, the preview status: `alreadyInDestination` is `alreadyPresent`; `hashError` is `unreadable`.
4. Else, for a free batch, a source outside the batch is `waiting`.
5. Otherwise `unresolved`.

A sidecar that the planner listed in `unresolvedCompanions` is `companionNotCopied` with the reason as `detail`. `copiedVerified` is never produced without a receipt entry, and no rule infers success from a job row or the preview (INV-30). `isComplete` is true only for a `full` record with no `unresolved` item and no unassessed folder. `RunOutcomeReconciliation.check` compares the record's non-sidecar counts with `RunAccounting` for the same copy (found, copied, already there, unreadable); a `resumed` record is not compared.

The Photos asset identifier comes from `RunConfiguration.sourceAssetIdentifiers`, filled from the import checkpoint; export code is unchanged. `RunArtifactPaths.outcomeRecordPath` carries the record's path (nil when none was written; an older encoded value decodes with nil), and `RunHistoryIndexer` classifies the `run_outcome_` prefix as `RunHistoryEntryKind.runOutcome` ("Copy Summary"). The early endings that never reach the executor (empty free batch, unreadable-only, already up to date) also write one, through the same path, with no job rows and no receipts, under a run ID minted before them, and set `outcomeRecordPath` (`receiptPath` stays nil); a continued copy with nothing pending still writes none. A failure to build or write the record is a warning (`RunIssue`), never a change to the copy's status. A continued copy sets `receiptPath` only when its run ID has exactly one receipt; `outcomeRecordPath` is set whatever the receipt count, and is nil only if the record could not be written.

## Smart Event Suggestions

Smart Events are opt-in from Settings. When enabled, preview suggests event groups using:

- Date buckets.
- Capture-time proximity.
- An 8-hour default split threshold.
- The name of the folder each file is in, when it says something.

Generic names such as `DCIM`, `Camera`, `Photos`, `Imports`, `Downloads`, `100APPLE` and Takeout's `Photos from 2019` are ignored. A file is never offered the name of a folder it is not in, or of a folder you chose as a source, and a file dated only by the file system gets no suggestion. If Chronoframe cannot find a meaningful name, it creates an unnamed group for the user to label. Suggestions are review metadata only until accepted, and accepted suggestions require a preview rebuild before transfer.

## Library Health

The **Organize > Health** tab scans on demand. It does not run background Vision analysis.

Health cards cover:

- Ready to Organize.
- Unknown Dates in `Unknown_Date/`.
- Duplicates in `Duplicate/` and cached exact-duplicate hints.
- Interrupted Work from pending or failed copy jobs.
- History & Revert Safety from audit receipts.
- Structure Drift for destination files that do not match the selected Chronoframe layout.

Recommended actions can jump to Preview, Review Unknown Dates, Deduplicate, History, Reorganize Destination, or Refresh Destination Index.

## Verify

Verify is the scrub-only use of Library Guardian, in its own **Verify** sidebar workspace. `GuardianVerifyCapability.isEnabled` is true in release builds (a DEBUG-only override exists for tests); `GuardianCapability`, which gates Guardian's mirror and restore workspace, stays off. Verify is not metered by the free allowance.

The pipeline reuses Guardian's read-only pieces: `GuardianLibraryProbe` walks the folder with `MediaDiscovery.enumerateMediaFiles` (photos and videos only; `.xmp`, `.aae` and other files are never hashed) and hashes with `FileIdentityHasher`, `GuardianIntegrityClassifier` compares against the trusted manifest, and `GuardianManifestUpdater.scanUpserts` records the result. The engine calls `seedTrusted` and `accept` only for the paths `GuardianVerifyBaseline` lists as eligible, so a scan on its own never re-baselines a changed file. `SwiftGuardianVerifyEngine` copies that pipeline instead of reusing `SwiftGuardianEngine`, so the mirror and restore planners and executors are not constructed anywhere in Verify. `script/check_verify_never_reaches_mirror_or_restore.sh` fails CI if a Verify source file, including `AppState+Verify.swift`, names them (INV-33).

State, all under Application Support (`Chronoframe/guardian/<libraryUUID>/`) and never in the checked folder:

| Path | Purpose |
| :--- | :--- |
| `manifest.db` | Trusted-digest manifest, shared with Guardian for the same library identity (INV-23) |
| `verify_changes.json` | When each changed or missing file was first found (see above) |
| `verify_schedule.json` | Verify's own schedule (see above) |

The library UUID is chosen per folder, not per path: `AppState.verifyFolderKey` combines the volume UUID (or its remount URL) with the folder's inode, so a rename or move on the same volume keeps the folder's records, and a different folder created at the old path gets a fresh UUID and no baseline. A volume with no stable identifier gives no key. There the saved record follows the path: launches and checks reuse the saved UUID for the saved path, so a different folder put at that path inherits the old baseline. Only choosing the folder again in the picker gives it a fresh UUID and no baseline. The chosen folder is remembered as the `verify.library` bookmark. If the bookmark cannot be resolved (a drive not connected), the saved path is kept, and the next check resolves it again; a check the user starts may mount the drive or share, a scheduled one never does.

What may become trusted (`GuardianVerifyBaseline`, INV-33):

- **Start Tracking This Folder as It Is Today** runs only after a complete scan (`partialScan` is false). It promotes only files with no trusted baseline: status new, entry absent, `unprotected` or `retired`. A changed, missing or `changedPendingReview` file keeps its baseline digest.
- A file whose observed identity equals the identity in a completed Organize receipt is recorded as trusted from the receipt. A file whose bytes differ from its completed receipt is recorded from the receipt's identity and held as `changedPendingReview`, never accepted as it is today. Receipts are read from `.organize_logs/audit_receipt_*.json` with `DestinationMetadataFile.openForReading`, without following links; Copy Summaries (`run_outcome_*.json`) are ignored, and a companion's receipt entry is never counted as a photo or video match.
- **Mark as Expected…** applies only to selected files that are still `changedPendingReview`: it records the bytes seen in the check the person reviewed for the changed ones (`accept`), stops expecting the missing ones (`acknowledgeDeletions`), and removes them from the change log. A file that changed again since reads as changed at the next check.

A partial scan (`partialScan`: a directory that could not be listed, an evicted directory, unreadable attributes or a path that could not be mapped) never reports a file missing and never starts tracking; files it did read are still classified, so a changed one is reported and recorded as `changedPendingReview`. A single `dataless`, `unreadable` or `changedDuringScan` file does not make the scan partial: only that file's own record is left unchanged and it is listed as couldn't be checked, while other files can still be reported missing and tracking can still start. No scan advances a file to trusted on its own. Verify takes no destination lock, since it writes nothing into the folder; the change log and schedule are written with `ReceiptDurability.durablyWrite`.

The **Export List…** CSV is written only after the target path is resolved physically (nearest existing ancestor through `realpath`, then `GuardianMultiRootLock.canonicalPath`); a target inside the checked folder, or one that cannot be worked out, is refused. The schedule uses `GuardianScheduler` unchanged (a check every week or month, one catch-up check at launch for a tracked folder, and a retry within a day when a scheduled check did not finish). It runs only while the app is open and posts a notification only when a check found new changed or missing files. Preferences are `verifyAutoCheckEnabled` (off by default) and `verifyCheckIntervalSeconds`.

## Deduplicate Details

The Deduplicate workspace scans the active organize destination by default, or a dedicated dedupe folder if the user chooses one.

It can find:

- Byte-identical duplicates using BLAKE2b identities.
- Near-duplicate photos using Vision feature prints.
- Burst-like groups using capture-time proximity.
- RAW+JPEG pairs.
- Live Photo HEIC+MOV pairs.
- Visually similar video transcodes, re-wraps, and resizes when the off-by-default perceptual video lane is enabled.

The **Settings → Deduplicate** tab exposes a Strict/Balanced/Loose similarity preset, a burst-mode toggle with an adjustable time window, RAW+JPEG and Live Photo "treat as a unit" toggles, and an option to surface exact duplicates as their own group. The same Strict/Balanced/Loose presets are also available inline on the Deduplicate setup screen.

Deduplicate caches photo feature prints, dHash values, dimensions, dates, and quality scores plus versioned video frame features and decode outcomes in `.organize_cache.db` so later scans are incremental. Perceptual video clusters are structurally capped at medium confidence and are never eligible for automatic commit.

The scan summary carries an immutable `DeduplicateScanSnapshot`. `DeduplicationPlanner` resolves every mutation—including pair partners and sidecars—without reading live filesystem identity, and the commit footer and executor consume the same `DeduplicationPlan`. A missing expected hash excludes the path from deletion.

Commit preflights the receipt directory, writes a pending receipt and recovery journal, then handles RAW+JPEG, Live Photo, and sidecar ownership with Keep-wins semantics. Each mutation unit is renamed to a unique same-directory quarantine path, opened with `O_NOFOLLOW`, content-verified through the descriptor, and only then moved to Trash. Unit failures roll back together where the filesystem evidence permits.

Sidecars are `.xmp` and `.aae` files that share a member's basename (replaced or appended form; an iPhone `IMG_E1234.AAE` also belongs to `IMG_1234.*`). They follow the same Keep-wins rule (INV-14).

Edited variants (INV-31): `DeduplicatePairDetector` links `<stem>-edited.<ext>` to `<stem>.<any ext>` in the same folder, comparing stems case-insensitively, through `DetectionResult.editedVariantOriginals`, kept apart from `pairs`. The scanner sets `PhotoCandidate.isProtectedEditedVariant` fresh on every scan from the file name alone, so a variant stays protected after its original is deleted. The planner never selects a flagged variant automatically: not through a cluster suggestion, bulk Delete, pair fanout or sidecar rules. A pair partner outside every cluster is checked by file name instead, so the rule fails closed. Only an explicit user Delete on that exact path makes a variant a target. `DeduplicationPlan.editedVariantsKeptCount` feeds the commit footer's "N edited versions kept". The link is the file name only, so a user-named `*-edited.*` file is protected too.

## Apple Photos Import

The **Photos** sidebar destination imports copies of photos and videos out of the Apple Photos library into the active organize destination. It is read-only, one-directional, and review-gated.

Chronoframe never mutates the Photos library. Authorization, album/asset enumeration, and export all go through read-only PhotoKit APIs; the export seam has no mutating method, and `script/check_photos_import_readonly.sh` fails CI if a mutating PhotoKit symbol (`performChanges`, any change request) appears in a file that imports Photos (INV-22).

Import runs in two stages. First, the selected assets' **original** (unedited) resources are exported with `PHAssetResourceManager` into a per-import staging directory under Application Support (`photos_import_staging/<uuid>/`); a Live Photo's still and paired movie share a basename, and export is transactional per asset (a partial write is rolled back so an incomplete pair never reaches the pipeline). Second, that staging directory is fed to the normal verified-transfer pipeline as the run source, so preview, consent, verification, receipts, and interruption recovery are identical to any other organize run. The destination is captured when the user clicks Import and revalidated before the transfer; a change cancels rather than retargets. Staging is deleted when a transfer run consumes it, when the user discards an interrupted import or starts a new one, or when a prepare produced nothing. A stopped, paused, or crashed prepare keeps its completely exported assets with a versioned checkpoint, `photos_import_staging/<uuid>/.chronoframe_photos_checkpoint.json`, so the import can resume; the planner's `SourceDateHint` check remains the content gate. Low-space pause (2 GiB floor), resume validation, failed-asset handling, and the one-interrupted-import rule are specified in [Safety and Recovery](SAFETY_AND_RECOVERY.md#photos-import-checkpoints).

By default only the originals are imported: edits made in Photos, such as crops and filters, are not included, and the Photos library is never changed. The Photos import screen states this in a caption under its heading. When the user turns on *Include edited versions* for one import, the export also copies each edited still photo's current edited render (`PHAssetResource` type `.fullSizePhoto`, read with `PHAssetResourceManager.writeData`) as a separate file named `<stem>-edited.<ext>` through the same unique-name claim as every other staged file; the original's name and bytes are unchanged, the edited file gets the original's capture-date hint, Organize plans it beside its original as `<original destination stem>-edited.<ext>` (`EditedVariantDestinations`, after owner planning; it keeps its own planned name if that name is taken), and the choice is stored in the checkpoint so Resume repeats it. A render that cannot be fetched is recorded as a per-asset variant failure and the original still imports; edited videos and Live Photos are counted as not included and never exported. The option is off by default. iCloud-only originals are downloaded on demand during export. `.limited` authorization is honored — the browser imports whatever subset the user has granted.

Photos export pins a shared capture date for every resource of an asset before publishing it. Still metadata wins over a paired movie's timestamp (a movie may start before midnight), followed by movie metadata, filename and the catalog asset's creation instant. If none is valid, the asset goes to Unknown_Date; staging filesystem dates never become capture dates. Recorded offsets are retained for local-day bucketing; an asset instant with no recorded offset uses the historical UTC-day convention. `SourceDateHint` binds each staged path's date to its BLAKE2b identity, travels through the pinned import context and run configuration, and is checked in preview and execution planning. A cached size/mtime match cannot bypass content verification of a hint. Changed or extra staging files require preparing the import again. Bytes and Live Photo identifiers are unchanged, and final filenames can differ because downstream pair detection uses the embedded identifiers within the shared date folder.

## Date Resolution

The native app records both the date and how confident Chronoframe is about it.

Sources:

1. Photo metadata or video capture metadata (QuickTime capture timestamp before common creation metadata).
2. Filename patterns.
3. Filesystem creation date.
4. Filesystem modification date.
5. User override.
6. Unknown.

An explicit user override wins over the automatic sources above. Native video metadata reads do not decode frames or follow external media references; four outstanding operations and a ten-second deadline bound the read, with cancellation checked while waiting. Timestamp parsing rejects malformed calendar values and offsets. Photos staging replaces filesystem fallback with the content-bound per-asset capture-date snapshot described above.

Confidence values are high, medium, low, or unknown. Unknown dates still route to `Unknown_Date/` unless the user saves an override in Review.

Photo metadata dates that carry an explicit EXIF UTC offset bucket into the destination day folder using the photographer's **local calendar day** at that offset, via `DateClassification.bucket(for:timeZoneOffsetSeconds:)`; the resolved `ResolvedMediaDate.date` itself stays a true UTC instant, so sorting, capture-time clustering, and dedupe proximity are unaffected. Offset-less EXIF, filename, and filesystem dates keep the historical UTC-day bucket formatter.

## JSON Event Protocol

The Swift CLI can emit one JSON object per line with `--json`. The app normalizes native Swift engine events into the same high-level run model.

| Event type | Key fields |
| :--- | :--- |
| `startup` | `status` |
| `task_start` | `task`, `total` |
| `task_progress` | `task`, `completed`, `total`, `bytes_copied`, `bytes_total`, `copied` (copy task only) |
| `task_complete` | `task`, `found`, `already_in_dst`, `dups`, `errors`, `copied`, `failed`, `reverted`, `skipped`, `unavailable` |
| `copy_plan_ready` | `count` |
| `info` / `warning` / `error` | `message` |
| `prompt` | `message` |
| `complete` | `status`, `dest`, `report` |

`unavailable` counts receipt entries an undo could not check because the drive or folder could not be reached (`0` when none). It appears in `task_complete` only for an undo, and always in the `metrics` object of `complete`. The `complete` event's `artifacts` object carries `receipt` and `outcome_record`, the paths of the copy's audit receipt and outcome record, or JSON `null` when there is none (a continued copy with more than one receipt has no `receipt`). Its other keys are omitted when absent.

Example:

```json
{"type":"task_progress","task":"copy","completed":412,"total":8193,"bytes_copied":1824251904,"bytes_total":35280441344}
```

## Shortcuts

The app provides one App Intent, **Organize Folder with Chronoframe** (`OrganizeFolderIntent`). It takes a source and a destination folder and copies through the same engine, checks, destination lock, receipt and free allowance as the app, using the layout, verification and performance settings saved in the app. It has no preview or confirmation step: running the shortcut starts the copy. It never makes a purchase. Its result text is English only.

## Profiles

Profiles can be saved in the app or provided to the CLI through `profiles.yaml`:

```yaml
default:
  source: "/Volumes/MyDrive/Incoming"
  dest: "/Volumes/MyDrive/Organized_Photos"

mobile_backup:
  source: "/Volumes/MyDrive/Phone_Imports"
  dest: "/Volumes/MyDrive/Organized_Photos"
```

`profiles.yaml` is ignored by Git because it contains machine-specific paths.

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `Cmd+O` | Add folders to organize |
| `Shift+Cmd+O` | Choose destination folder |
| `Shift+Cmd+P` | Refresh profiles |
| `Cmd+R` | Preview (non-destructive dry run) |
| `Cmd+Return` | Start copying in Organize; start the scan or move to Trash in Deduplicate |
| `Cmd+,` | Open Settings |
| `Cmd+?` | Open Chronoframe Help |

In the Deduplicate review, `↑`/`↓` move between groups, `←`/`→` move between photos in a group, `K` marks the focused photo Keep, `D` or `Delete` marks it Delete, `Return` confirms the group, `C` compares candidates, and `Space` previews the focused photo.

## Build From Source

### SwiftPM Tests

`script/swift_local.sh` sets a local home and module cache to avoid system cache noise. CI discovers XCTestCase suites and runs groups of at most five in fresh processes; `suite` does the same through `script/run_swift_test_suites.sh`:

```bash
script/swift_local.sh suite
```

For a direct local run:

```bash
script/swift_local.sh test                  # everything
script/swift_local.sh test SomeTestClass    # one class, or SomeTestClass/testMethod
```

Meaningful Swift coverage gate:

```bash
script/swift_local.sh coverage
```

This gate focuses on deterministic domain logic, planning, hashing, indexing, user-facing formatting, review metadata, and health scanning. It intentionally excludes most SwiftUI view rendering.

### Guards

Every `script/check_*.sh` guard that CI runs:

```bash
script/swift_local.sh guards
```

### Xcode Build

```bash
xcodebuild \
  -project ui/Chronoframe.xcodeproj \
  -scheme Chronoframe \
  -configuration Debug \
  -derivedDataPath .tmp/ChronoframeDerivedData \
  -destination "generic/platform=macOS" \
  CODE_SIGNING_ALLOWED=NO \
  build
```

`script/swift_local.sh xcode` runs an unsigned Xcode build with the isolated caches. The Xcode project is used for app builds and UI tests; CodeQL analyzes a SwiftPM build. It is `objectVersion = 70` and uses a `PBXFileSystemSynchronizedRootGroup` for each of `ChronoframeApp`, `ChronoframeAppCore`, and `ChronoframeCore`, so Swift files added under `ui/Sources/` are compiled without editing `project.pbxproj`. `ui/Package.swift` uses no explicit `sources:` lists, so SwiftPM auto-discovers those sources and the five `ui/Tests/…` test targets too.

The one exception is `ui/Xcode/UITests/`. It is not a SwiftPM target, so `swift test` never sees it, and Xcode compiles only what `project.pbxproj` references — an unregistered UI-test file would be silently never built or run while every other CI lane passed. `script/check_uitest_membership.sh` guards this, resolving the `ChronoframeUITests` target's own Sources build phase and following each build file through its `fileRef` to a path, so a wrong-target registration or a same-basename file in a subdirectory cannot produce a false pass.

(`ui/Tests/ChronoframeAppTests/` files are also listed individually in `project.pbxproj`, but that is vestigial: the shared scheme's only `TestableReference` is `ChronoframeUITests.xctest`, so CI's Xcode lane never runs `ChronoframeAppTests` — SwiftPM does.)

### App Bundle

```bash
cd ui
./build.sh
open "build/Chronoframe.app"
```

Developer ID archive (needs signing and notarization credentials; `--local` makes a non-release archive without them):

```bash
cd ui
./archive.sh
```

Mac App Store package (`--local` only checks the bundle structure):

```bash
cd ui
./archive-mas.sh
```

Validate a bundle:

```bash
swift run --package-path ui ChronoframePackagingTool ui/build/Chronoframe.app
```

### Packaging And Tooling Tests

Packaging validation and build-script coverage live in SwiftPM:

```bash
swift test --package-path ui --filter ChronoframePackagingTests
```

Additional fixture and benchmark suites:

| File | Focus |
| :--- | :--- |
| `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreDryRunPlannerParityTests.swift` | Swift dry-run planning compatibility fixtures |
| `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreTransferExecutorParityTests.swift` | Swift transfer execution compatibility fixtures |

Before committing:

```bash
git diff --check
```

## Notes

- The GUI is macOS-specific.
- The Swift CLI is developed and tested on macOS alongside the app.
- The destination cache is a performance optimization. Use `--rebuild-cache` when you need a guaranteed fresh destination index.
- Cached destination rows are still validated against current size and modification time; stale or missing rows are refreshed or removed.
- Use `--start-fresh` to ignore a resumable copy queue from an interrupted run and start the transfer from scratch.
- Do not remove `.organize_cache.db`, recovery journals, pending receipts, or quarantine paths while interrupted work is unresolved.
- Releases can be packaged with the Release Package GitHub Actions workflow or locally with `ui/archive.sh`, then uploaded to GitHub Releases with a checksum.
