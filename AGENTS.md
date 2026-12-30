# Chronoframe Agent Guide

Project context for coding agents (Claude Code imports this file through `CLAUDE.md`; Codex reads it directly). Keep it current when architecture, commands, CI behavior or workflow assumptions change, and keep it short: area-specific detail belongs in `docs/agents/` (see **Feature Notes**).

## Project Purpose

Chronoframe is a safe photo/video organizer for macOS. It scans an unsorted source folder, resolves each media file's date, and copies files into a date-based destination layout. The central promise is that originals are never modified, moved, or deleted. It is Swift-only: a native SwiftUI app and a SwiftPM CLI (`ChronoframeCLI`) share one engine. The old Python backend is retired.

## Architecture

```
ui/Sources/
  ChronoframeCore/       Pure domain engine — no AppKit/SwiftUI deps
  ChronoframeAppCore/    Stores, services, and the OrganizerEngine protocol
  ChronoframeApp/        SwiftUI views and app entry point
  ChronoframeCLIKit/     CLI parser and runners (shares ChronoframeCore)
  ChronoframeCLI/        CLI executable entry point
  ChronoframePackaging/  App bundle validation helpers (+ ChronoframePackagingTool)
  ChronoframeIconTool/   Procedural renderer for the retired hexagon icon (local-only)
  ChronoframeVideoCalibrationTool/  Video-dedupe threshold calibration (local-only, not CI)
  ChronoframeNASProbeTool/          Real-share NAS qualification evidence (local-only, not CI)
  ChronoframeSampleLibraryTool/     Reviewer sample library generator (local-only; its tests run in CI)
ui/Tests/                Five SwiftPM test targets: AppCore, App, CLIKit, Packaging, SampleLibraryTool
ui/Xcode/UITests/        Xcode-only UI tests (see Project Files)
```

Targets are declared in `ui/Package.swift`; read it rather than trusting this list.

`ChronoframeCore` holds the stateless domain algorithms: `MediaDiscovery`, `MediaDateResolver`, `DryRunPlanner`, `CopyPlanBuilder`, `TransferExecutor`, `RevertExecutor`, `ReorganizeExecutor`, `DeduplicateScanner`, `DeduplicationPlanner`, `DeduplicateExecutor`, `LibraryHealthScanner`, `MutationRecoveryCoordinator` and `DestinationOperationLock`; Watched Sources freshness (`WatchedSourceFreshness`, `FileSystemMonitor`, `WatchedSourceCheckpointDatabase`); Photos export planning (`PhotosExportPlanner`); the NAS classifier and remote copy policy (`NASAssessmentScanner`, `NASVolumeClassifier`, `NASRemoteCopyPolicy`, `NASCopyDestinationQualifier`); and Library Guardian's engine: `GuardianLibraryProbe` (I/O) → `GuardianIntegrityClassifier` (pure) → `GuardianManifestUpdater`, plus `GuardianMirrorPlanner`/`Executor`, `GuardianRestorePlanner`/`Executor`, `GuardianManifestStore` (SQLite) and `GuardianMultiRootLock`. It has no AppKit dependency and is tested entirely with SwiftPM.

`ChronoframeAppCore` wraps the core in `@MainActor` stores (`RunSessionStore`, `SetupStore`, `HistoryStore`, `PreviewReviewStore`, `DeduplicateSessionStore`, `WatchedSourcesStore`, `PhotosImportStore`, `NASWorkspaceStore`, `GuardianStore`, …) and defines the `OrganizerEngine` protocol (`SwiftOrganizerEngine` concrete, `MockOrganizerEngine` in tests). `GuardianEngine` (`SwiftGuardianEngine`) follows the same pattern, with `GuardianBookmarkResolving`/`GuardianNotifying` seams the App target implements.

`ChronoframeApp` holds the SwiftUI views. `AppState` is the root `@MainActor ObservableObject`; it holds all stores and wires `SetupCoordinator`, `RunCoordinator` and `HistoryCoordinator`. The sidebar puts Setup / Run / Run History under one **Organize** destination (`Views/Organize/OrganizeContainerView.swift`) beside **Deduplicate**, **Photos**, **Verify** and the others. Deduplicate shares the active organize destination by default or uses a dedicated folder.

Feature flags:

- **Verify** (scrub-only Guardian) ships on in release builds (`GuardianVerifyCapability.isEnabled`).
- **Library Guardian** (mirror and restore) stays off (`GuardianCapability.isEnabled = false`) until its UI lands.
- **NAS Library** workspace is off in release builds (`NASCapability.isEnabled`; DEBUG with `CHRONOFRAME_ENABLE_NAS=1`). The remote copy policy is always active (INV-28).

### On-disk artifacts (inside the destination folder)

| Path | Purpose |
|------|---------|
| `.organize_cache.db` | SQLite: `FileCache`, `CopyJobs`, `DedupeFeatures`, `DedupeVideoFeatures`, `ReviewOverrides`, `ReviewOverrideBatches`, `ReviewOverrideBatchItems` |
| `.organize_logs/audit_receipt_*.json` | Organize transfer receipt (used by revert) |
| `.organize_logs/dedupe_audit_receipt_*.json` | Deduplicate receipt |
| `.organize_logs/dedupe_restore_record_*.json` | Which of a dedupe receipt's files a restore has put back. History reads it to stop offering Restore; revert never restores or skips a restore because of it |
| `.organize_logs/dedupe_audit_receipt_*.json.spool` | Versioned append-only dedupe recovery journal, retained when needed |
| `.organize_logs/reorganize_audit_receipt_*.json` | Reorganize receipt |
| `.organize_logs/.chronoframe-operation.lock` | Cross-process destination mutation lock and diagnostics |
| `.organize_logs/dry_run_report_*.csv` | Dry-run plan export |
| `.organize_logs/preview_review_*.jsonl` | Review tab data |
| `.organize_logs/run_outcome_*.json` | Copy Summary: one outcome per file found, bound to the receipt (INV-30) |
| `.organize_log.txt` | Plain run log |

The operation lock is `flock`-based (its diagnostic JSON is advisory only) and only guarantees mutual exclusion on one machine; `flock` is unreliable over SMB/AFP, so concurrent multi-host use of a network destination is unsupported. `DestinationOperationLock.isRemoteVolume` detects network destinations, and `NetworkDestinationAdvisory` shows a one-time per-destination warning at the organize and dedupe entry points; it does not change locking.

State kept **outside** the destination, under Application Support: Library Guardian under `guardian/<libraryID>/` (`manifest.db`, mirror/restore receipts and journals, `schedule.json`, `verify_schedule.json`, `verify_changes.json`); NAS assessment under `nas/` (INV-27); `dedupe_reviews/*.json` (review state, never execution authority, INV-29); `dedupe_folder_rules/*.json` (protected folders, INV-35); `watched_sources.db`; `photos_import_staging/<uuid>/`; and `lookup/index.db` (History's Find a Photo, a cache rebuilt from Copy Summary records and receipts). See `docs/SAFETY_AND_RECOVERY.md` for the trust model and crash-recovery states.

## Safety Invariants

Do not weaken these unless the user explicitly asks for a product change.

- **INV-01:** The source folder is read-only from Chronoframe's perspective. Never delete, move, rename, or modify source files. Organize, Reorganize and Undo Reorganize open destination subfolders relative to the selected root without following links. Resume rejects queued paths outside that root.
- **INV-02:** Copies are written to a temporary file, flushed with `F_FULLFSYNC`, then atomically renamed into place. A local disk has no fallback: if the `F_FULLFSYNC` of the file's contents fails, the copy fails. The `F_FULLFSYNC` of the parent directory after the rename is best effort and its result is ignored. Only a network share that reports it unsupported falls back to `fsync`.
- **INV-03:** Copy verification defaults on for new runs and profiles. Skipping verification is an advanced opt-out.
- **INV-04:** Existing destination files are not overwritten. Collisions get a distinct destination name.
- **INV-05:** Deduplication is content-based, using BLAKE2b hashes, not filenames.
- **INV-06:** Dedupe dHash-only similarity is never enough for automatic deletion; non-exact weak matches stay review-only with zero preselected deletions unless explicitly confirmed. Every member of a review-only group starts on Keep, so changing one photo never selects another; accepting the suggestion is an explicit choice.
- **INV-07:** Copy verification re-hashes written files and removes a bad copy if verification fails. The Swift CLI and app verify by default; use `--skip-verify` only for the explicit speed/integrity tradeoff.
- **INV-08:** Revert deletes only destination files whose current hash still matches the audit receipt. Organize-receipt revert also requires a destination boundary and refuses any receipt path that resolves outside it, symlinks included; the CLI infers the boundary only from a receipt inside `.organize_logs`, otherwise it needs `--dest`. Dedupe revert is separate: it restores within the destination plus the validated `additionalSourceRoots` its receipt records.
- **INV-09:** Organize, dedupe, and reorganize receipts are written before mutation where possible, carry statuses (`PENDING`, `COMPLETED`, `ABORTED`, `FAILED` as applicable), and use collision-proof names.
- **INV-10:** Aborted runs should make it clear that source files were left untouched.
- **INV-11:** Failure thresholds intentionally stop bad runs: 5 consecutive failures or 20 total failures. A source file that can't be read while planning is left out of the plan and reported, and counts toward neither. One that was planned but can't be read during the copy is skipped and reported; it counts toward the 5 in a row but never toward the 20, so unreadable files here and there never stop a large copy. A source file that is gone, in a folder that is still there, is skipped and counts toward neither.
- **INV-12:** Deduplicate moves files to the macOS Trash only. Hard delete is not available in the production UI or executor commit path.
- **INV-13:** The dedupe audit receipt directory (`.organize_logs/`) is preflighted before any deletion. An unwritable destination aborts the commit with `ReceiptPreflightError` and zero files touched.
- **INV-14:** Pair-as-unit conflict resolution is **Keep-wins**: when either half of a RAW+JPEG or Live Photo HEIC+MOV pair has an effective Keep — explicit, automatic (the cluster's auto-suggested keeper), or implicit (default-Keep in an unreviewed low/medium-confidence cluster) — neither half is deleted. Pair-fanout deletes a partner only when that partner is itself a duplicate: marked Delete, or auto-selected for Delete by a high-confidence cluster. A partner outside every cluster stays, because it is the only copy of that content; the one exception is a Live Photo video (never clustered), which goes with its still only when a copy the plan keeps has its own video. Among otherwise identical copies, the one that has a RAW or Live Photo video partner is the suggested keeper, so the lone copy is the one removed. When a plan is built from reviewed groups only, a partner that belongs to a group not yet reviewed is never added by fan-out; its own group decides once it is reviewed. Metadata sidecars (`.xmp`, and `.aae` edit instructions, including the iPhone form where `IMG_<digits>.<ext>` owns `IMG_E<digits>.aae` in the same folder with exactly the same digits) extend this rule: a sidecar travels with its parent photo as a unit and is trashed only when **every** photo that references it is also being deleted (and no surviving pair partner shares its basename). A sidecar shared across a basename unit — `photo.xmp` applies to both `photo.raw` and `photo.jpg` — survives if any owner is kept.
- **INV-15:** Organize and dedupe traversal must not follow symlinks or aliases by default. Skip symlink files/directories, pipes and other special files, app bundles, photo libraries, packages, hidden system-like containers, and any path that escapes the selected root.
- **INV-16:** Fast destination scans are validating scans: cached records are trusted only when the file still exists and size/mtime still match; stale cache rows are refreshed or removed.
- **INV-17:** Dedupe mutation plans are immutable content-verified snapshots. The planner never reads live filesystem identity; missing target hashes fail closed and exclude that path from deletion.
- **INV-18:** Every destructive dedupe target is atomically quarantined in its source directory and verified through an `O_NOFOLLOW` file descriptor before Trash. RAW/Live Photo units validate and roll back together.
- **INV-19:** All destination operations acquire the non-blocking cross-process destination lock. Hold its lease through prompts, execution, receipt finalization, and recovery.
- **INV-20:** Deduplicate revert restores a Trash item only when its current contents still hash to the identity recorded in the receipt; an altered or replaced Trash item is left in place and reported as a failure. Legacy receipts (schema ≤5) that carry no recorded identity restore unconditionally for backward compatibility.
- **INV-21:** Organize preview and transfer preflight reject overlapping source/destination roots (source inside destination, destination inside source, or equal, after resolving existing symlinks), including each folder of a multi-folder source. The check runs at every engine entry point — preflight, start, and resume — across app, CLI, and App Intents, so a root that changed after folder selection cannot slip an overlapping pair through.
- **INV-22:** Apple Photos import is strictly read-only. It copies each selected asset's **original** resources, and, only when the user turns on *Include edited versions* for that import, each edited still photo's current edited render (`.fullSizePhoto`), out of the library with read-only PhotoKit APIs (`PHAsset`/`PHAssetCollection` fetches, `PHAssetResource.assetResources`, `PHAssetResourceManager.writeData`) into a Chronoframe-owned staging directory, then feeds that staging directory into the normal verified-transfer pipeline. The import path never calls `PHPhotoLibrary.performChanges`, any `PHAssetChangeRequest`/creation/deletion request, or any other mutating PhotoKit API, so importing can never modify, move, favorite, or delete anything in the user's Photos library. The export seam (`PhotosResourceExporting`) has no mutating method, so read-only is enforced by construction, and `script/check_photos_import_readonly.sh` fails CI if a mutating symbol appears in any file that imports Photos.
- **INV-23:** Library Guardian's integrity scan (scrub) is strictly read-only and never advances trust automatically. It re-hashes each file with `FileIdentityHasher` and compares against a trusted-baseline manifest kept in Application Support keyed by library identity (`GuardianManifestStore`), **never inside the library**, so scrubbing never writes into the protected library and never short-circuits on size/mtime — silent corruption that preserves both is still detected. A digest reaches `trusted` **only** by explicit user acceptance or by matching a verified Chronoframe transfer (`GuardianManifestUpdater.accept`/`seedTrusted`); the scan-driven path (`GuardianManifestUpdater.scanUpserts`) records new files as `unprotected`, refreshes the last-verified time of still-matching trusted files, and **demotes** a changed trusted file to `changedPendingReview` while keeping its good baseline digest — it never re-baselines or blesses the changed bytes. Ambiguous readings (dataless, unreadable, changed-during-scan) and partial scans never change trust or report `missing`.
- **INV-24:** Library Guardian's verified mirror writes only the mirror, never the library, and copies only from a currently-verified primary. `GuardianMirrorPlanner.plan` is the single source of truth for what the executor writes; `GuardianMirrorExecutor` re-hashes each primary immediately before copying and installs a mirror copy only if it still equals the trusted identity the plan recorded (any mismatch/unreadable is blocked and the existing mirror copy is preserved). Copies are verified: temp write → `F_FULLFSYNC` → re-hash against the expected identity → `renamex_np`/`RENAME_EXCL` atomic rename that never overwrites. A divergent mirror copy is moved into the mirror-side `.guardian_quarantine` before its replacement is installed, so a recoverable copy is never erased. Deletions are never propagated — a mirror file with no verified library counterpart (including one whose primary is now missing) is retained. The library root is only read; all mirror mutations happen under the mirror's `DestinationOperationLock`.
- **INV-25:** Library Guardian's verified restore overwrites a library file only from a mirror copy that verifies against the trusted digest, re-verified at commit time, and never erases the file it replaces. `GuardianRestorePlanner` marks a corrupt/missing primary restorable only when the mirror copy hashes to the trusted digest (corrupt-on-both, or a missing/unreadable mirror, is blocked and never restored from bad bytes). `GuardianRestoreExecutor` opens the mirror `O_NOFOLLOW` and hashes the **same descriptor it copies from**, so a symlink swap or content change between plan and commit cannot slip through; it refuses a corrupt primary that changed again since planning and a missing primary that has reappeared; it moves a corrupt original into a **same-directory quarantine before** installing the replacement (never Trash-first) and installs via verified copy + `renamex_np`/`RENAME_EXCL` atomic rename; and it journals every transition (`intentRecorded → originalQuarantined → replacementInstalled → finalized`) so `recover(...)` rolls the original back into place if a run is interrupted after quarantine but before install. Restore is review-gated (only user-selected paths), receipt-backed, and holds both the library and mirror locks via the canonical multi-root helper.
- **INV-26:** Chronoframe never writes a destination record file through a link. The destination is user-selected and may already hold anything, so each record file is refused, with a plain "link or special file … Nothing was changed" error, when it is a symbolic link, a hard link (link count above one) or a non-regular file: the operation lock and its `.organize_logs` parents (`DestinationOperationLock`); the run log, the organize transfer spool and the dedupe spool journal (`DestinationMetadataFile.openForAppending`, opened `O_NOFOLLOW | O_NONBLOCK` and checked with `fstat` on the same descriptor); and `.organize_cache.db` (`OrganizerDatabase` opens an anchor on it with `DestinationMetadataFile.openAnchor`, without following links, and `confirmPathStillRefersToFile()` must still pass after SQLite opens the path; a read-only open is not gated, and SQLite's own `-wal`/`-shm` sidecars are not checked). Records rewritten in whole — receipts (`ReceiptDurability.durablyWrite`), the organize receipt's finalization (`TransferExecutor`), and the dry-run report and preview-review files (`SwiftOrganizerEngine`) — go to a uniquely named temporary file created `O_CREAT | O_EXCL | O_NOFOLLOW` (`DestinationMetadataFile.createTemporary`/`replaceFile`), flushed and atomically renamed, so a link planted at either the temporary or the final name is replaced, never written through; organize receipt recovery rewrites through `durablyWrite` too. The organize transfer spool is read back (receipt finalization and `recoverInterruptedRuns`) with `DestinationMetadataFile.openForReading`, without following links, and finalization additionally requires it to still be the file it opened; recovery that meets a link there leaves the receipt PENDING. The dedupe spool journal is opened before its PENDING receipt is written, so a refused journal leaves no receipt, and a journal that already holds records is never truncated (the run does not start). Temporaries a dead process left behind (`<record>.json|csv|jsonl.<uuid>.tmp`) are swept once an hour old by `DestinationMetadataFile.removeOrphanedTemporaries`, never a spool, journal, receipt, link or folder. The dedupe journal is read back the same way (`loadSpoolRecords`, `loadLatestJournalRecords`, which Run History recovery, trial reconciliation and commit finalization use): a link there, even a dangling one, is refused rather than read as an absent journal, and a commit additionally requires its journal to still be the file it opened, so what a planted journal names never reaches a receipt that revert trusts. New destination record files must use the helpers above.
- **INV-27:** NAS assessment is read-only on the library. `NASAssessmentScanner` keeps all scan, review and lease state under Application Support (`nas/`), refuses a state location inside the assessed root, opens library files only read-only with `O_NOFOLLOW`, never creates, renames or deletes anything in the library, never reads a file whose size is unique in scope, and never reports complete coverage when a folder or file was unreadable, a candidate was unresolved, or the scan was interrupted.
- **INV-28:** Network or unclassifiable destinations use the remote copy policy. Copy verification can't be turned off; flushing uses `F_FULLFSYNC` and falls back only to `fsync`, whose failure fails the copy; installation needs native `RENAME_EXCL` (`renameatx_np` for transfers), an ENOTSUP aborts the run, and the placeholder check-then-rename fallback is never used; a destination volume change aborts before the next copy; `.organize_cache.db` opens with rollback `journal_mode=DELETE` verified by readback; app mutations hold the per-share Application Support lease (a network destination with no lease directory configured is refused, never run without it); Organize preview/transfer and Reorganize/Undo Reorganize prove atomic no-replace before planning or moving, and Reorganize/Undo Reorganize install each move with `renameatx_np`/`RENAME_EXCL` on held directory descriptors (EEXIST skips the file, ENOTSUP stops a network run, and only a local destination can fall back to claiming the name on those descriptors); an Organize transfer with verification off is refused in `prepare` before anything is written; and the CLI refuses these destinations before writing anything.
- **INV-29:** Saved Deduplicate review state (`Application Support/Chronoframe/dedupe_reviews/*.json`) is review state only. On restore, a saved Keep/Delete choice applies to a path only when the current scan identity equals the saved identity, and a saved group approval applies only when the group's member identities are unchanged; everything else is dropped and reported. Restoring never builds a plan, never pre-approves a commit, and never bypasses the reviewed-plan confirmation.
- **INV-30:** Completion accounting is evidence-bound. A run outcome record marks an item `copiedVerified` only when the audit receipt lists it, reports unreadable subtrees and unresolved items explicitly instead of inferring success, and never reports a path as missing when it is inaccessible: presence is `exists`, `missing` or `inaccessible`, and revert, the receipt viewer and file lookup treat `inaccessible` as "couldn't be checked", not as absent.
- **INV-31:** An edited variant exported from Apple Photos (`<stem>-edited.<ext>` beside `<stem>.<ext>` in one folder, matched case-insensitively) is never Trashed unless the user explicitly marks that file Delete. It is never selected by a cluster's automatic suggestion, never added by pair, sidecar or fanout rules, and is never a deletion consequence of its original being Deleted. Deleting the original leaves the variant in place.
- **INV-32:** A Deduplicate plan never empties a group. For exact groups, commit verifies a non-target survivor before quarantine and checks it again before Trash. A group whose members are all marked Delete is skipped, and its members then stay whichever route would remove them: neither pair fan-out from another group nor a second group that lists the same files adds them to the plan.
- **INV-33:** Verify (scrub-only Guardian) never writes the folder it checks and never re-blesses a change. Its only writes are the Guardian manifest, the Verify change log and the schedule under Application Support, and a CSV the user saves outside the checked folder (a location inside it is refused). "Start tracking this folder as it is today" and receipt seeding run only after a complete scan and promote only files that have no trusted baseline (status new, entry absent, unprotected or retired); a file whose bytes differ from its completed Organize receipt is recorded from the receipt and held for review, never accepted as it is today; a changed, missing or pending-review file keeps its baseline digest until the user marks that file as expected. Mirror and restore are not reachable from Verify; `script/check_verify_never_reaches_mirror_or_restore.sh` fails CI if a Verify source file (including `AppState+Verify.swift`) names them.
- **INV-35:** Protected folders are never a Deduplicate mutation target. A path inside a protected folder of the dedupe root (matched on standardized, NFC, case-insensitive, component-bounded paths) is never in a `DeduplicationPlan`, whatever its decision, group, confidence or route: not as a cluster member, pair partner, edited variant, sidecar or fan-out target, and a pair or sidecar unit that contains one is left whole. `DeduplicationPlanner.plan` enforces this from `DeduplicateConfiguration.protectedFolders`, ends with a sweep that removes any item and its unit that still names a protected path, and `NativeDeduplicateEngine.commit` independently refuses a plan that names one before any reservation, lock or write. Protection fails closed: a list that cannot be read, or a protected folder that cannot be found or checked, stops every removal until the person fixes or removes it. A protected copy is the keeper of an identical exact-duplicate group; protection never auto-selects anything in a near-duplicate group.
- **INV-36:** A batch camera-clock correction writes only Chronoframe's own review overrides in the destination's `.organize_cache.db`, never a source file or its metadata, and the dates and folders it previews are the ones the planner then uses. The batch and the prior state of every row it touches are committed in one transaction, all or nothing. Undoing a batch reverts only the date fields of rows that still hold the date that batch wrote, deletes a row only when nothing else remains in it, and leaves any row changed since untouched. After a batch the preview is stale and no copy starts until it is rebuilt. When an undo or redo changes saved dates that the loaded rows cannot follow (after a rebuild or a relaunch), no further correction or row edit is accepted until the preview is rebuilt.
- **INV-37:** Organize gives a RAW file and its JPEG or HEIC partner (same source folder and base name, the pair Deduplicate uses for INV-14) one shared sequence number when both are new copies filed on the same day, so they keep one base name in the organized library. Two files in a pair group with the same extension never share a number, so no two destinations differ only by case. Duplicates and partners filed on different days are numbered on their own. A partial free month keeps a shared sequence and its companions together.
- **INV-38:** A date read from a Google Takeout sidecar is only ever an offered alternative in the preview review. It never selects a date folder, destination name or sort order, and never reaches a copy job, a receipt or any file's metadata unless the user chooses it on that item, which saves a path-specific review override that identical files cannot inherit. Planning a source with and without its Takeout sidecars produces identical destination paths for every item the user has not chosen. A Takeout sidecar is opened read-only without following links, only as a regular file of at most 1 MiB, and is attached to a photo only when exactly one photo in the same folder qualifies by name and, where the name is shortened, by the file name the sidecar records; anything ambiguous or unmatched is left out, never guessed. A matched sidecar is copied unchanged as an ordinary companion job, with the same lock, receipt, verification and hash-checked undo as its photo.

Invariant IDs are permanent: do not renumber or reuse them. Add new invariants with a new unused ID; `// AGENTS-INVARIANT: N` test tags refer to that explicit ID, not list position.

## Change Discipline

- **Surgical changes in safety-critical code.** When editing executor, revert, recovery or deduplication code, every changed line must trace directly to the request. Don't tighten error handling, rename variables, or clean up adjacent logic in the same change; safety-critical diffs are audited, and noise hides what changed. Flag what you notice nearby instead of folding it in.
- **Invariant work is done when the check passes.** For any change to a safety invariant's behavior: identify the `INV-NN` id(s); write or update a test tagged `// AGENTS-INVARIANT: N` that fails before the fix; make the change; confirm `script/check_agents_invariants_have_tests.sh` passes. Weaken an invariant only on an explicit product decision from the owner.
- **Bug fixes start with a failing test** that reproduces the bug.
- **New operation on a chosen folder, or a new way that folder can look:** add it to `HostileFolderMatrixTests`, which runs every operation against every folder state and checks the same rules after each. Check a safety rule at the end of the feature, with the app's own defaults (`SafetyRuleSweepTests`), not only inside the part that implements it.
- **Lock and recovery lifecycle.** Every destination-changing surface acquires `DestinationOperationLock` and holds its lease through prompts, execution, receipt finalization and recovery. Use `MutationRecoveryCoordinator` for pending-state reconciliation. Never infer that an inaccessible path is missing, and never delete pending receipts, journals or quarantine paths as generic cleanup.
- **Dedupe plan integrity.** `DeduplicationPlanner.plan` is the single source of truth for the commit footer and the executor. Plans derive from immutable scan snapshots, and every mutation target needs an expected identity.
- **App-layer changes need a test.** Views, view-models, coordinators and stores (`ChronoframeApp/**`, `ChronoframeAppCore/Stores/**`) are where bugs slip past the coverage gate. If a value is correct but renders stale, suspect observation wiring (a view reading a computed property that crosses into an `ObservableObject` it does not observe; see `Views/Deduplicate/DeduplicateView.swift`). For a genuinely test-free edit (copy, styling, asset, comment), put `[skip-app-test-check]` in the commit message and say why.
- Preserve the owner's uncommitted changes; never reset or check out files you did not change. Small commits with clear messages.

## Needs The Owner's OK

The owner is the only maintainer. Prepare these, then stop and ask; an approval covers that one action, not later ones:

- `git push`, force-push, and anything that rewrites shared history. (Opening a pull request for a branch the owner already approved pushing does not need a second OK.)
- Uploading a build to App Store Connect or TestFlight, submitting for review, and changing the listing, price or in-app purchase.
- Running the **Deploy Site** workflow or merging a publishing PR for `site/`.
- Any real StoreKit purchase or Restore, and resetting a trial allowance or purchase. Never infer purchase or Restore results from UI fixtures.
- Posting anywhere public (Reddit, social, press, forums) and sending email.
- Ticking an `owner-check` row, or setting `pass-hardware` in a plan ledger. Those record what the owner watched pass on a real Mac.
- Driving the real app on the owner's Mac: only in a test window on test folders, with the owner nearby.

## Work Tracking

Pending work is tracked as issues in the private repository `Nishith/chronoframe-planning`, with one milestone per release. **Status lives there and nowhere else.** A `docs/plan/<topic>/` folder says how something will be built and `DECISIONS.md` says why; neither says whether it is done.

- Start from an issue. Name it in the first commit on the branch (`Refs Nishith/chronoframe-planning#N`) and close it from the pull request body with `Closes Nishith/chronoframe-planning#N`.
- Run `script/backlog_snapshot.sh` at the start of a session and again after any loss of context. It writes `.tmp/BACKLOG.md` (ignored, never committed): the active issue in full, then the open issues by milestone. Pass an issue number to choose the active issue before the branch has a commit that names one.
- The issue body is the checkpoint. At each checkpoint edit its checklist and its `State` section (branch, what is done, what is next, what blocks). Comments are for discussion, not status. Single-session scratch notes go under `.tmp/`.
- Do not add status tables or "remaining work" lists to this repository, and status for anything outside a plan run (release state, what is pending) lives only in the tracker. The one exception is a plan run under `docs/plan/next-half/ORCHESTRATOR_KICKOFF.md`: while it runs, it keeps its working log in `<PLAN_DIR>/PROGRESS.md`. When the run ends, its result goes in the plan's tracker issue and the file goes back to a one-line pointer to the tracker (`Nishith/chronoframe-planning#63`). Do not add status to such files outside a plan run.
- An issue labelled `proposal` is not accepted; do not start it until the owner removes the label. An `owner-check` issue needs the owner's hands: prepare what you can, but never tick a row you did not watch pass on a real Mac.
- A cloud session reads the tracker only after `Nishith/chronoframe-planning` is attached to it. When the tracker cannot be reached the script says so, removes any old snapshot, and exits 0; carry on and say that status could not be read.

## Commands

All commands run from the repo root. `script/swift_local.sh` sets the isolated `HOME` and module cache that CI uses; prefer it over hand-written environment prefixes. Its test runs, and the CI scripts, also set `CFFIXED_USER_HOME` to that home, because Foundation ignores `HOME` for Application Support and Caches (`TestHomeIsolationTests` fails otherwise). Preferences ignore both, so tests name `UserDefaults` suites with `temporaryDefaultsSuiteName(_:)`.

```bash
script/swift_local.sh suite                 # authoritative unit-test lane: fresh-process XCTest shards, as CI runs it
script/swift_local.sh test                  # one SwiftPM run, for iterating
script/swift_local.sh test SomeTestClass    # or SomeTestClass/testMethod
script/swift_local.sh build                 # build sources and tests
script/swift_local.sh coverage              # meaningful coverage gate (95%+ on domain logic)
script/swift_local.sh guards [BASE_REF]     # every script/check_*.sh guard CI runs
script/swift_local.sh xcode                 # unsigned Xcode build (CodeQL and the app target)
script/swift_local.sh cli --source ~/Photos/Unsorted --dest ~/Photos/Organized --dry-run
script/build_and_run.sh                     # build then launch the app (cd ui && ./build.sh to build only)
git diff --check                            # before every commit
```

Xcode UI tests (do not force `CODE_SIGNING_ALLOWED=NO`; the XCTest runner needs local signing or Gatekeeper rejects it):

```bash
xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -configuration Debug -derivedDataPath .tmp/ChronoframeXcodeTestDerivedData -destination "platform=macOS" test
```

German localization check:

```bash
xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -configuration Debug -derivedDataPath .tmp/ChronoframeDerivedData -destination "platform=macOS,arch=arm64" CODE_SIGNING_ALLOWED=NO SWIFT_EMIT_LOC_STRINGS=YES build
python3 script/check_german_localization.py --baseline-ref origin/main --stringsdata-directory .tmp/ChronoframeDerivedData/Build/Intermediates.noindex/Chronoframe.build/Debug/ChronoframeApp.build/Objects-normal/arm64
# for an intended English change, add to the line above: --allow-source-change 'KEY'
```

Git pre-commit hook: `git config core.hooksPath script/git-hooks` once per clone. It runs the sub-second guards (staged whitespace, invariant tags, raw animations, `await` in `XCTAssert`, UI-test membership, Photos read-only, test dirs, Verify isolation, recovery helper) on every commit, whichever agent or person makes it. Slow checks stay in CI.

Icon: the source of truth is the committed 1024px master `ui/Resources/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png` (raster artwork). Regenerate smaller sizes with `swift ui/Tools/RestoreIconAlpha.swift <master-1024.png> <output-dir>`; it also repairs artwork flattened onto white and refuses artwork whose corners are already transparent. `ChronoframeIconTool` renders a **retired** hexagon design and refuses to write into `AppIcon.appiconset`.

## Project Files And Targets

SwiftPM and Xcode both discover sources from disk, so most new files need no project edits:

| What you're adding | What to edit |
|---|---|
| A Swift file under `ui/Sources/` (any target) | **Nothing.** No target in `ui/Package.swift` uses a `sources:` list, and `ui/Chronoframe.xcodeproj` (`objectVersion = 70`) uses `PBXFileSystemSynchronizedRootGroup` for `ChronoframeApp`, `ChronoframeAppCore` and `ChronoframeCore`. |
| A Swift test file under `ui/Tests/…` | **Nothing.** All five are SwiftPM test targets with a `path:` and no `sources:` list. |
| A Swift file under **`ui/Xcode/UITests/`** | **`ui/Chronoframe.xcodeproj/project.pbxproj`.** It is not a SwiftPM target and Xcode compiles only what the project references, so an unregistered file is silently never built. `script/check_uitest_membership.sh` fails CI if you forget. |
| A new SwiftPM target, or changed target settings | **`ui/Package.swift`.** |

Do not hand-edit `project.pbxproj` for app or library sources; inventing UUIDs risks corrupting the project. `ui/Tests/ChronoframeAppTests/` files are also listed in `project.pbxproj`, but that is vestigial: the shared scheme's only `TestableReference` is `ChronoframeUITests.xctest`, so SwiftPM runs those tests, not Xcode.

Do not put non-Swift files (Markdown notes, agent files) inside `ui/Sources/**`: the synchronized groups would copy them into the app bundle, and SwiftPM warns about unhandled files.

## CI

- Default branch is `main`. Branch names describe the change (`fix/…`, `docs/…`, `feature/…`).
- **CI selects the newest installed Xcode with Swift 6 on `macos-15` (Swift 6.1.2 as of December 2026, per the job log); local toolchains are newer and more lenient.** A test can pass locally and fail to compile in CI, typically on actor isolation (reading `@MainActor` view properties inside an `XCTAssert` autoclosure of a non-isolated `XCTestCase`: mark such test classes `@MainActor`). Guard cross-module imports with `#if canImport(...)` so the single-target Xcode build compiles. Be careful with non-Sendable AppKit types (for example `NSImage?`) crossing async boundaries.
- **A pull request that only changes documents, `site/` or `marketing/` skips the macOS jobs** (`script/ci_needs_macos.sh`; `codeql.yml` has its own path list). A skipped required check counts as passed, so the script skips only when no file under `ui/` or `tests/` names a changed file or its folder, and runs everything on any doubt. Some tests read documents (`README.md`, `docs/FAQ.md`), so editing those runs everything.
- Use the `Motion` helpers, never raw `withAnimation` (`script/check_no_raw_animations.sh`).
- **Guards** (`script/check_*.sh`, all run in CI, all cheap locally; `script/swift_local.sh guards` runs them): invariant tags, raw animations, Photos import read-only, Guardian restore verification, Verify never reaches mirror or restore, authorizer has no default, no `await` inside `XCTAssert`, App Intents never purchase, recovery goes through the helper, UI-test membership, MAS build lane, StoreKit config matches policy, test dirs are targets, detail views set a navigation title, and (PRs only) app-layer changes have tests: a change under `ChronoframeApp/` needs one under `ChronoframeAppTests/` or `ui/Xcode/UITests/`, and a change under `ChronoframeAppCore/Stores/` one under `ChronoframeAppCoreTests/` or `ChronoframeAppTests/`.
- `check_detail_views_set_navigation_title.sh` reads the view types `RootSplitView.screen(for:appState:)` switches to and fails if one never applies `.navigationTitle(`. Its parser recognizes only a single-line `TypeName(appState:` call per `case` and fails loudly on a count mismatch.
- SwiftPM CI and the coverage script run groups of at most five XCTestCase suites in fresh processes (`script/run_swift_test_suites.sh`). The sharding was added for Swift 6.0.3 on the retired `macos-14-arm64` image, whose long-lived XCTest process could stop advancing; keep it until a combined run is verified on `macos-15`. Before the first group it runs `script/compile_test_string_catalogs.sh`: SwiftPM before Swift 6.4 copies `.xcstrings` uncompiled, so German layout tests would measure English (they skip, through `requireCompiledGermanStrings()`, if the table is missing).
- CodeQL (`.github/workflows/codeql.yml`) analyzes Swift with a manual SwiftPM build (`swift build --package-path ui --product ChronoframeApp --arch arm64 --disable-index-store` under `$RUNNER_TEMP` homes). The build step uses `pwsh` and the toolchain's own `swift`, because tracing `/bin/bash` or `/usr/bin/swift` makes the whole build run under Rosetta. The traced Xcode build used to hit the 60-minute timeout; if CodeQL times out, optimize the SwiftPM build path before narrowing scope or restoring the Xcode build.
- `nightly.yml` (nightly and by hand, never on pull requests) runs the App tests optimized on `macos-15` and `xcode-27`; run `script/swift_local.sh release-tests` before a release. The UI fixtures sit behind `CHRONOFRAME_UI_FIXTURES`, which Debug builds define and `script/check_release_has_no_ui_fixtures.sh` keeps out of shipping builds.
- Debug CI failures from the `gh` logs, then reproduce locally with the closest matching command.

## Coverage

`script/swift_meaningful_coverage.sh` enforces 95%+ on deterministic domain logic only: planning and path building, hashing, indexing, destructive executors, receipt writers and user-facing formatting. Raw SwiftPM aggregate coverage (about 62%) is misleading because SwiftUI view bodies are counted but not unit-tested. Never claim project-wide coverage above 95% without saying which metric.

## User-Facing Text

- `ui/Sources/ChronoframeAppCore/Support/UserFacingErrorMessage.swift` is the shared formatter for technical errors.
- Error text should be plain, specific, action-oriented, and reassuring when appropriate.
- Avoid surfacing raw `NSError`, POSIX, SQLite, shell output, or Swift decoding language directly in the UI.
- When a run fails, copy should emphasize that originals were left untouched.
- `RunLogStore.append(issue:)` rewrites backend issue strings before showing them.
- `HistoryStore` keeps failed cleanup entries visible and reports manual cleanup guidance when automatic cleanup cannot finish.
- Tests should cover both the user-visible wording and the technical detail retention where useful for diagnostics.
- When changing user-visible failure behavior, add tests that assert the wording a nontechnical user will see.

### Localization

German ships in both catalogs. Look up a template with `%@` first (`AppLocalization.format`) and fill it in afterwards; never look up an interpolated sentence. Baseline catalog keys must be preserved (the check script fails if one disappears), so retire a key by leaving it in place. A punctuation-only key (a lone em dash) breaks the SwiftPM build only. The check's baseline mode fails on any change to an existing entry other than German; when an English value or other metadata is meant to change, name each such key with `--allow-source-change KEY` (repeatable) or `--allow-source-change-file PATH` (one key per line). A listed key that did not change fails, and a removed key always fails (`python3 script/test_german_localization_check.py` covers this).

- App copy lives in `ChronoframeApp/Resources/Localizable.xcstrings`; AppCore uses `LocalizableCore.xcstrings` through `CoreL10n.text`, which explicitly selects that table and its resource bundle. German is covered in both catalogs, including shared native Core model display keys consumed by App views. Keep user paths, names, persisted identifiers and protocol/diagnostic prefixes verbatim.
- SwiftUI literals localize automatically, but `String` values and AppKit controls do not. Use localized construction for dynamic sentences, complete singular/plural phrases, and explicit app-bundle lookups for model-supplied static keys. Do not assemble English plural suffixes. `AppLocalization.string` resolves app-authored dynamic keys; never apply it to arbitrary user content.
- `LibraryHealthCard.messageDetails` carries typed sizes/counts for its three dynamic messages. `LibraryHealthCopy` formats these in the App; the scanner's original English `message` is retained for CLI/legacy consumers. Do not parse English messages to recover values.
- A count in front of a plural noun needs a complete singular phrase. Use the existing helpers: `TimelinePlurals` and `PluralPhrases.swift` (App), `CorePlurals.swift` (AppCore), and a `count == 1` ternary in the CLI (not localized). German needs case-specific phrases ("1 geplante Datei", "von 1 geplanten Datei", "in 1 Monat"); zero stays plural. `PluralPhraseTests`, `CorePluralTests` and `CLIPluralTests` hold the contract. Problem counts use one definition, `RunWorkspaceModel.problemCount`.
- German Photos permission/copyright text is in `ChronoframeApp/Resources/de.lproj/InfoPlist.strings`. `GermanLocalizationTests` in both App and AppCore check real compiled lookups, interpolation and catalog coverage; `LibraryHealthCopyTests` checks typed German health messages.
- For a localization audit, build with `SWIFT_EMIT_LOC_STRINGS=YES` and compare the emitted arm64 `.stringsdata` keys against the appropriate catalog by source module. Normal builds keep extraction off. Runtime checks remain necessary for model-supplied keys and AppKit controls that extraction cannot discover.

## UI And Accessibility

Chronoframe is a native macOS SwiftUI app with a restrained, work-focused "Meridian" visual language. The amber waypoint dot is the brand motif.

- Keep it native and practical. This is an operational desktop app, not a marketing page.
- Prefer native controls and predictable macOS workflows.
- Avoid nested cards, decorative gradient/orb backgrounds, and visible instructional text that describes obvious UI mechanics.
- Make error and empty states useful to a nontechnical person.
- **Every sidebar destination's root detail view must apply `.navigationTitle` (or otherwise populate the toolbar) whenever it has no other toolbar content.** On macOS the unified toolbar is what insets the `NavigationSplitView` detail column below the titlebar; without a title or toolbar item the view's header paints under the window title. `script/check_detail_views_set_navigation_title.sh` fails CI on a detail view whose file never applies the modifier but cannot prove it is reached on every path: `DeduplicateView` applies it conditionally (`DeduplicateNavigationTitle`, empty during active cluster review) and is a known, accepted instance.

### Accessibility bar

Chronoframe targets the Apple "sets the standard" bar. Treat these as expectations, not nice-to-haves, when adding or changing UI:

- **VoiceOver:** every interactive control has a non-empty, human-readable accessibility label (not a path, identifier, or SF Symbol name). Use `.help()` for tooltips, but never as a substitute for a label — it only sets AXHelp. Compose non-trivial spoken text in pure helpers (see `DeduplicateAccessibilityText`, `AccessibilityLabels`) so it can be unit-tested. Custom controls expose value + `accessibilityAdjustableAction` (see `ComparisonSlider`). Decorative imagery/canvases are `.accessibilityHidden(true)`.
- **Contrast:** text meets WCAG AA (4.5:1 normal, 3:1 large/non-text). `ColorContrastTests` pins the palette tiers headlessly; extend it when adding a foreground/background pair. Adapt to `ColorSchemeContrast.increased` via `AccessibleDesign`.
- **Reduced-sensory settings:** motion through `Motion`/`.motion(_:value:)` (guarded by `check_no_raw_animations.sh`), plus `accessibilityReduceTransparency` and `accessibilityDifferentiateWithoutColor` where color/translucency carries meaning.
- **Dynamic Type:** size text with `.scaledFont(_:)`, not fixed `Font.system(size:)`.
- **Live announcements:** route VoiceOver announcements through a pure planner that assigns a priority (`RunAnnouncementPlanner`); only terminal outcomes use `.high`. Routine progress must not interrupt.
- **Audit gate:** `ChronoframeUITests.testAccessibilityAuditAcrossScenarios` runs Apple's `performAccessibilityAudit` across every scenario and logs each finding with its element identity. It is a hard gate: the `xcode-accessibility-audit` CI job fails on any issue not in `accessibilityAuditAllowlist` or `A11yBaseline.json`, and on a baseline entry that no finding in a complete run matched (keep the allowlist for verified Apple false positives only). `CHRONOFRAME_A11Y_AUDIT_WARN_ONLY=1` turns failures into log lines for local exploration; never set it in CI. Add new top-level surfaces as audited scenarios.

## Feature Notes

Read the matching note before changing an area; each is short.

| Before you change… | Read |
|---|---|
| Deduplicate: `DeduplicateScanner`, `DeduplicationPlanner`, `DeduplicateExecutor`, dedupe journals, thumbnails, perceptual video matching, `Views/Deduplicate/` | `docs/agents/deduplicate.md` |
| Watched Sources: `WatchedSourceFreshness`, `FileSystemMonitor`, `WatchedSourcesStore`, `WatchedSourcesView` | `docs/agents/watched-sources.md` |
| Apple Photos import: `Photos*` services, `PhotosExportPlanner`/`Executor`, `PhotosImportStore`, `Views/Photos/` | `docs/agents/photos-import.md` |
| NAS assessment or the remote copy policy: `NAS*` types, `Views/NAS/` | `docs/agents/nas.md` (requirements and ADRs: `docs/NAS_REQUIREMENTS.md`) |
| Run cancellation, sandbox and security-scoped access, History, receipt sheets | `docs/agents/run-history-and-access.md` |
| Unlock, trial allowance, StoreKit, License settings, `Views/Purchase/` | `docs/agents/purchases.md` and `docs/free-trial-plan.md` |
| Archiving, signing, build numbers, App Store upload, release history | `docs/agents/release-packaging.md` |
| The marketing website under `site/` | `docs/agents/site.md` |

## Documentation Sources Of Truth

- `README.md`, `docs/QUICK_START.md`, `docs/FAQ.md` and `docs/TROUBLESHOOTING.md` are the public product guidance.
- `docs/SAFETY_AND_RECOVERY.md` is the shared plain-language and technical contract for locking, content verification, journals, interruption states and artifact retention.
- `docs/TECHNICAL.md` is the developer architecture and artifact reference.
- `docs/free-trial-plan.md` is the access-policy source of truth.
- `docs/production-readiness-certification.md`, `docs/release-2.0-*-manual-session.md` and `docs/app-review-*.md` are release evidence: records, not instructions.
- `docs/plan/<topic>/` folders say how something will be built and `DECISIONS.md` says why; neither says whether it is done (that is the tracker).
- `prodsec/Chronoframe/` holds historical review artifacts. Keep their findings for audit traceability, but do not treat old proposed implementations as current architecture.

## Files To Ignore

- `.claude/worktrees/`: agent worktrees; never a source of truth.
- `.codex/environments/environment.toml`: autogenerated; do not edit.
- Generated caches and build outputs: `.tmp/`, `ui/.build/`, `ui/build/`.
