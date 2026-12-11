# Chronoframe Project Memory

This file is project context for future coding agents. Keep it current when architecture, build commands, CI behavior, or workflow assumptions change.

## Project Purpose

Chronoframe is a safe photo/video organizer. It scans an unsorted source folder, resolves each media file's date, and copies files into a date-based destination layout. The central promise is that originals are never modified, moved, or deleted.

Chronoframe is now Swift-first:

- A native macOS SwiftUI app under `ui/`, using Swift package targets and an Xcode project.
- A SwiftPM command-line executable, `ChronoframeCLI`, backed by the same Swift organizing engine.

## Architecture

The macOS app lives in `ui/`.

- `ui/Sources/ChronoframeCore/`: native Swift organizing engine (no AppKit/SwiftUI).
- `ui/Sources/ChronoframeAppCore/`: app state, stores, and user-facing services.
- `ui/Sources/ChronoframeApp/`: SwiftUI views and app entry point.
- `ui/Sources/ChronoframeCLIKit/` and `ChronoframeCLI/`: reusable CLI parser/runners and the SwiftPM CLI executable.
- `ui/Sources/ChronoframePackaging/` and `ChronoframePackagingTool/`: app-bundle validation.
- Local-only tools, never run in CI: `ChronoframeVideoCalibrationTool` (video dedupe calibration), `ChronoframeNASProbeTool` (real-share qualification), `ChronoframeIconTool` (renders a retired icon design; it does not write the shipping icon). `ChronoframeSampleLibraryTool` writes the reviewer sample library from synthetic pictures (`docs/REVIEWER_SAMPLE_LIBRARY.md`). CI runs its tests but never the tool.
- `ui/Tests/`: `ChronoframeAppCoreTests`, `ChronoframeAppTests`, `ChronoframeCLIKitTests`, `ChronoframePackagingTests`, `ChronoframeSampleLibraryToolTests`.
- `ui/Chronoframe.xcodeproj/`: Xcode project used by CodeQL and app builds.

Targets are declared in `ui/Package.swift`; read it rather than trusting a list here.

The app uses `SwiftOrganizerEngine` for preview, transfer, revert, and reorganize. The retired backend, hybrid engine selector, and shell-out flows have been removed.

Shared on-disk artifacts include:

- `.organize_cache.db` (organize source/destination file identity hashes are checkpointed during planning; also hosts `DedupeFeatures` for per-photo Vision/dHash/quality data and `DedupeVideoFeatures` for versioned video frame hashes, decode outcomes, dimensions, and keeper metadata so dedupe re-scans are incremental)
- `.organize_logs/dry_run_report_*.csv`
- `.organize_logs/audit_receipt_*.json` (organize transfer audit receipt; versioned, UUID-suffixed, status-aware)
- `.organize_logs/dedupe_audit_receipt_*.json` (Deduplicate run audit receipt — used by Run History → Revert)
- `.organize_logs/reorganize_audit_receipt_*.json` (Reorganize move audit receipt — used by Run History → Revert)
- `.organize_logs/.chronoframe-operation.lock` (cross-process destination mutation lock; diagnostic JSON is advisory only). The lock is `flock`-based and only guarantees mutual exclusion on a single machine — `flock` is unreliable over SMB/AFP, so concurrent multi-host use of a network destination is unsupported. `DestinationOperationLock.isRemoteVolume` detects network destinations and `NetworkDestinationAdvisory` surfaces a one-time per-destination warning (organize and dedupe entry points); it does not change locking behavior.
- `.organize_log.txt`

State kept **outside** the destination, under Application Support: `dedupe_reviews/*.json` (saved Deduplicate review state, INV-29), `watched_sources.db`, `photos_import_staging/<uuid>/`, `guardian/<libraryID>/` (Library Guardian) and `nas/` (NAS assessment, INV-27).

The macOS app sidebar consolidates the original Setup / Run / Run History flows under a single **Organize** destination (`ui/Sources/ChronoframeApp/Views/Organize/OrganizeContainerView.swift`) and adds a peer **Deduplicate** destination (`ui/Sources/ChronoframeApp/Views/Deduplicate/`). Both share the active organize destination by default; Deduplicate may also point at a user-picked dedicated folder.

## Safety Invariants

Do not weaken these unless the user explicitly asks for a product change.

- **INV-01:** The source folder is read-only from Chronoframe's perspective. Never delete, move, rename, or modify source files.
- **INV-02:** Copies are written to a temporary file, flushed with `F_FULLFSYNC`, then atomically renamed into place. A local disk has no fallback: if the `F_FULLFSYNC` of the file's contents fails, the copy fails. The `F_FULLFSYNC` of the parent directory after the rename is best effort and its result is ignored. Only a network share that reports it unsupported falls back to `fsync`.
- **INV-03:** Copy verification defaults on for new runs and profiles. Skipping verification is an advanced opt-out.
- **INV-04:** Existing destination files are not overwritten. Collisions get a distinct destination name.
- **INV-05:** Deduplication is content-based, using BLAKE2b hashes, not filenames.
- **INV-06:** Dedupe dHash-only similarity is never enough for automatic deletion; non-exact weak matches stay review-only with zero preselected deletions unless explicitly confirmed.
- **INV-07:** Copy verification re-hashes written files and removes a bad copy if verification fails. The Swift CLI and app verify by default; use `--skip-verify` only for the explicit speed/integrity tradeoff.
- **INV-08:** Revert deletes only destination files whose current hash still matches the audit receipt. Organize-receipt revert also requires a destination boundary and refuses any receipt path that resolves outside it, symlinks included; the CLI infers the boundary only from a receipt inside `.organize_logs`, otherwise it needs `--dest`. Dedupe revert is separate: it restores within the destination plus the validated `additionalSourceRoots` its receipt records.
- **INV-09:** Organize, dedupe, and reorganize receipts are written before mutation where possible, carry statuses (`PENDING`, `COMPLETED`, `ABORTED`, `FAILED` as applicable), and use collision-proof names.
- **INV-10:** Aborted runs should make it clear that source files were left untouched.
- **INV-11:** Failure thresholds intentionally stop bad runs: 5 consecutive failures or 20 total failures.
- **INV-12:** Deduplicate moves files to the macOS Trash only. Hard delete is not available in the production UI or executor commit path.
- **INV-13:** The dedupe audit receipt directory (`.organize_logs/`) is preflighted before any deletion. An unwritable destination aborts the commit with `ReceiptPreflightError` and zero files touched.
- **INV-14:** Pair-as-unit conflict resolution is **Keep-wins**: when either half of a RAW+JPEG or Live Photo HEIC+MOV pair has an effective Keep — explicit, automatic (the cluster's auto-suggested keeper), or implicit (default-Keep in an unreviewed low/medium-confidence cluster) — neither half is deleted. Pair-fanout deletes a partner only when that partner is itself a duplicate: marked Delete, or auto-selected for Delete by a high-confidence cluster. A partner outside every cluster stays, because it is the only copy of that content; the one exception is a Live Photo video (never clustered), which goes with its still only when a copy the plan keeps has its own video. Among otherwise identical copies, the one that has a RAW or Live Photo video partner is the suggested keeper, so the lone copy is the one removed. When a plan is built from reviewed groups only, a partner that belongs to a group not yet reviewed is never added by fan-out; its own group decides once it is reviewed. Metadata sidecars (`.xmp`, and `.aae` edit instructions, including the iPhone form where `IMG_<digits>.<ext>` owns `IMG_E<digits>.aae` in the same folder with exactly the same digits) extend this rule: a sidecar travels with its parent photo as a unit and is trashed only when **every** photo that references it is also being deleted (and no surviving pair partner shares its basename). A sidecar shared across a basename unit — `photo.xmp` applies to both `photo.raw` and `photo.jpg` — survives if any owner is kept.
- **INV-15:** Organize and dedupe traversal must not follow symlinks or aliases by default. Skip symlink files/directories, app bundles, photo libraries, packages, hidden system-like containers, and any path that escapes the selected root.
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
- **INV-28:** Network or unclassifiable destinations use the remote copy policy. Copy verification can't be turned off; flushing uses `F_FULLFSYNC` and falls back only to `fsync`, whose failure fails the copy; installation needs native `renamex_np`/`RENAME_EXCL`, an ENOTSUP aborts the run, and the placeholder check-then-rename fallback is never used; a destination volume change aborts before the next copy; `.organize_cache.db` opens with rollback `journal_mode=DELETE` verified by readback; app mutations hold the per-share Application Support lease (a network destination with no lease directory configured is refused, never run without it); Organize preview/transfer and Reorganize/Undo Reorganize prove atomic no-replace before planning or moving, and Reorganize/Undo Reorganize install each move with `renamex_np`/`RENAME_EXCL` (an EEXIST skips the file; an ENOTSUP on a network destination stops the run, while a local destination falls back to the existence check plus `moveItem`); an Organize transfer with verification off is refused in `prepare` before anything is written; and the CLI refuses these destinations before writing anything.
- **INV-29:** Saved Deduplicate review state (`Application Support/Chronoframe/dedupe_reviews/*.json`) is review state only. On restore, a saved Keep/Delete choice applies to a path only when the current scan identity equals the saved identity, and a saved group approval applies only when the group's member identities are unchanged; everything else is dropped and reported. Restoring never builds a plan, never pre-approves a commit, and never bypasses the reviewed-plan confirmation.
- **INV-30:** Completion accounting is evidence-bound. A run outcome record marks an item `copiedVerified` only when the audit receipt lists it, reports unreadable subtrees and unresolved items explicitly instead of inferring success, and never reports a path as missing when it is inaccessible: presence is `exists`, `missing` or `inaccessible`, and revert, the receipt viewer and file lookup treat `inaccessible` as "couldn't be checked", not as absent.
- **INV-31:** An edited variant exported from Apple Photos (`<stem>-edited.<ext>` beside `<stem>.<ext>` in one folder, matched case-insensitively) is never Trashed unless the user explicitly marks that file Delete. It is never selected by a cluster's automatic suggestion, never added by pair, sidecar or fanout rules, and is never a deletion consequence of its original being Deleted. Deleting the original leaves the variant in place.
- **INV-32:** A Deduplicate plan never empties a group. A group whose members are all marked Delete is skipped, and its members then stay whichever route would remove them: neither pair fan-out from another group nor a second group that lists the same files adds them to the plan.
- **INV-33:** Verify (scrub-only Guardian) never writes the folder it checks and never re-blesses a change. Its only writes are the Guardian manifest, the Verify change log and the schedule under Application Support, and a CSV the user saves outside the checked folder (a location inside it is refused). "Start tracking this folder as it is today" and receipt seeding run only after a complete scan and promote only files that have no trusted baseline (status new, entry absent, unprotected or retired); a file whose bytes differ from its completed Organize receipt is recorded from the receipt and held for review, never accepted as it is today; a changed, missing or pending-review file keeps its baseline digest until the user marks that file as expected. Mirror and restore are not reachable from Verify; `script/check_verify_never_reaches_mirror_or_restore.sh` fails CI if a Verify source file (including `AppState+Verify.swift`) names them.
- **INV-35:** Protected folders are never a Deduplicate mutation target. A path inside a protected folder of the dedupe root (matched on standardized, NFC, case-insensitive, component-bounded paths) is never in a `DeduplicationPlan`, whatever its decision, group, confidence or route: not as a cluster member, pair partner, edited variant, sidecar or fan-out target, and a pair or sidecar unit that contains one is left whole. `DeduplicationPlanner.plan` enforces this from `DeduplicateConfiguration.protectedFolders`, ends with a sweep that removes any item and its unit that still names a protected path, and `NativeDeduplicateEngine.commit` independently refuses a plan that names one before any reservation, lock or write. Protection fails closed: a list that cannot be read, or a protected folder that cannot be found or checked, stops every removal until the person fixes or removes it. A protected copy is the keeper of an identical exact-duplicate group; protection never auto-selects anything in a near-duplicate group.
- **INV-36:** A batch camera-clock correction writes only Chronoframe's own review overrides in the destination's `.organize_cache.db`, never a source file or its metadata, and the dates and folders it previews are the ones the planner then uses. The batch and the prior state of every row it touches are committed in one transaction, all or nothing. Undoing a batch reverts only the date fields of rows that still hold the date that batch wrote, deletes a row only when nothing else remains in it, and leaves any row changed since untouched. After a batch the preview is stale and no copy starts until it is rebuilt.
- **INV-37:** Organize gives a RAW file and its JPEG or HEIC partner (same source folder and base name, the pair Deduplicate uses for INV-14) one shared sequence number when both are new copies filed on the same day, so they keep one base name in the organized library. Two files in a pair group with the same extension never share a number, so no two destinations differ only by case. Duplicates and partners filed on different days are numbered on their own.
- **INV-38:** A date read from a Google Takeout sidecar is only ever an offered alternative in the preview review. It never selects a date folder, destination name or sort order, and never reaches a copy job, a receipt or any file's metadata unless the user chooses it on that item, which saves an ordinary review override. Planning a source with and without its Takeout sidecars produces identical destination paths for every item the user has not chosen. A Takeout sidecar is opened read-only without following links, only as a regular file of at most 1 MiB, and is attached to a photo only when exactly one photo in the same folder qualifies by name and, where the name is shortened, by the file name the sidecar records; anything ambiguous or unmatched is left out, never guessed. A matched sidecar is copied unchanged as an ordinary companion job, with the same lock, receipt, verification and hash-checked undo as its photo.

Invariant IDs are permanent: do not renumber or reuse them. Add new invariants with a new unused ID; `// AGENTS-INVARIANT: N` test tags refer to that explicit ID, not list position.

## Deduplicate Workspace

`ui/Sources/ChronoframeCore/DeduplicateScanner.swift` runs the scan; `DeduplicationPlanner.plan` is the single source of truth for "what files will the executor mutate". Both the commit-footer preview and `DeduplicateExecutor.commit` consume the same `DeduplicationPlan` so what the user sees in the footer is exactly what happens.

- Exact hashes and valid Vision feature-print confirmation can produce high-confidence automatic suggestions. dHash-only clusters are intentionally excluded from automatic deletion and must remain review-only.
- Perceptual video matching is an explicit, off-by-default preference. Its cold scan probes duration/dimensions before decoding frames, caches all decode outcomes separately from photo features, and structurally caps every non-exact video cluster at medium confidence so it can never be accepted automatically.
- Per-pair-kind toggles (`treatRawJpegPairsAsUnit`, `treatLivePhotoPairsAsUnit`) are honored independently. Disabling RAW pairing must not affect Live Photo behaviour and vice versa.
- The plan carries owning-cluster metadata for **every** mutation, including pair partners that aren't cluster members on their own (Live Photo MOV halves, mainly), so the audit receipt is exhaustive and Run History → Revert can restore everything the executor touched.
- A Deduplicate review is saved per folder under Application Support and restored after the next scan only where file content is unchanged; it is review state, never execution authority (INV-29).
- `DeduplicateExecutor` preflights `.organize_logs/`, writes a `PENDING` receipt before moving anything to Trash, updates the same receipt as each item moves, and finalizes it to `COMPLETED` or `ABORTED`.
- Dedupe journal v2 is newline-delimited and records intent, quarantine, expected identity, predicted/actual Trash locations, and bookmark recovery data. `MutationRecoveryCoordinator` reconciles it under the destination lock and never treats sandbox denial as absence.
- Organize crash recovery has two independent tracks with slightly different reach. (1) The `CopyJobs` mutation-state track (`MutationRecoveryCoordinator.recoverTransferJobs`) reconciles every job whose file was finalized on disk, so a crashed run is never re-copied. (2) The audit-receipt track (`recoverInterruptedRuns` + the `.transfers.tmp` spool) is what makes a recovered run revertable from Run History. A file renamed into its final destination but crashed *before* its spool append lands is recovered by track 1 (won't re-copy) but is absent from the receipt, so it is not separately revertable — only the last in-flight file per crash, and the originals are always untouched. Don't "fix" this by inferring receipt entries from the DB: the receipt must only ever list transfers whose bytes were confirmed written.
- Thumbnails go through `ui/Sources/ChronoframeApp/Views/Components/ThumbnailRenderer.swift` (single QuickLook entry point shared by ContactSheet and DedupeThumbnailLoader). Full-size still comparison previews currently use a separate ImageIO path in `ClusterDetailPane.loadPreviewCGImage`; there is not yet one shared entry point for all previews. The dedupe loader uses `NSCache<NSString, NSImage>` with `countLimit = 256` for steady-state memory and bumps a `@Published version` so SwiftUI redraws after each insert. `cancelAll()` is called on `.onDisappear` to drop in-flight renders when the user leaves the workspace.
- The dedicated dedupe folder picker stores its bookmark under key `deduplicate.destination`. If the bookmark fails to resolve at bootstrap, both the bookmark and the path are dropped so `deduplicateDestinationPath` falls back to the organize destination instead of silently scanning a dead path.

## Watched Sources

The Organize workspace's **Sources** tab (`ui/Sources/ChronoframeApp/Views/Organize/WatchedSourcesView.swift`) watches registered source folders via FSEvents and shows a standing "About N new items" **estimate** per source. Design rules that must hold:

- **Review-gated only.** Every import goes through the existing preview → consent → verified-transfer pipeline via a `WatchedImportContext` that pins the source bookmark and the destination captured at click time. The run configuration is built from the context — never from Setup and never with a profile name — so a watched import can never be retargeted by profile resolution or manual-path restoration. `RunCoordinator.startTransfer` revalidates the context and cancels (does not retarget) if the active destination changed.
- **The standing freshness path never touches a destination.** `WatchedSourceFreshness.scan` is discovery-only (MediaDiscovery filters, lstat, no hashing); checkpoints live in an app-side SQLite store at Application Support `watched_sources.db` (`WatchedSourceCheckpointDatabase`, quarantined-not-emptied on corruption); the watch path never opens `.organize_cache.db` or takes `DestinationOperationLock`. A locked test pins this (`testWatchCycleNeverTouchesDestination`).
- **Estimates are conservative.** Partial scans (unreadable subtrees) never update counts or checkpoints — the UI says "Couldn't fully check this folder." Checkpoints advance only by merging stamps frozen when a transfer was *requested*, and only on `.finished`/`.nothingToCopy`; mid-run arrivals, failures, aborts, and cancellations stay pending. A free test batch acknowledges only the files the execution re-plan actually retained (`RunSummary.copiedBatchSourcePaths`, carried into `RunCompletionRecord.batchSourcePaths`) — not the originally confirmed selection, since a confirmed path whose identity changed or vanished before execution drops out of `FreeTestBatchSelection.apply` and is never copied — and a run that resumed an interrupted queue acknowledges nothing (`resumedPendingJobs`), because neither planned the rest of what was frozen. Overcounting is acceptable; hiding work is not.
- **Monitor contract.** `FileSystemMonitor` (WatchRoot, dropped-event/MustScanSubDirs/root-change reconcile signals, modification-aware polling fallback with `isDegraded`) must be started BEFORE the catch-up scan, and scans are generation-tagged so a stale scan can never overwrite a newer result. `WatchedScanScheduler` bounds work: per-source debounce, global 2-scan cap, adaptive backoff for churning sources.
- **Overlap guard.** Registration and destination changes run `WatchedSourcesStore.registrationConflict` (destination overlap, watched-folder nesting, duplicates) for early feedback; the engine preflight independently enforces safety invariant #21 at run time.
- **v1.1 auto-import prerequisite:** any future non-review-gated import must add arrival-debounce/batch windows first — the organize pipeline writes one receipt per run, and per-arrival runs would flood `.organize_logs/`.

### Perceptual video matching

Exact (byte-identical) video duplicates are always detected. **Perceptual** video matching — surfacing re-encodes, container re-wraps, and resizes of the same recording — is an opt-in lane.

- Enabled by the `dedupePerceptualVideoMatchingEnabled` preference (Settings → Deduplicate → Video → "Find similar videos"), which `PreferencesStore.makeDeduplicateConfiguration` plumbs into `DeduplicateConfiguration.perceptualVideoMatchingEnabled`. Off by default: when off the scanner does no video decoding at all. Only the Balanced and Similar Shots similarity presets allow it (`allowsPerceptualVideoMatching`); Exact Copies keeps video matching byte-identical, and Balanced uses the calibrated defaults below.
- Live Photo movie metadata uses an async bounded loader (4 outstanding loads, 10-second item deadline, circuit breaker after 4 timeouts). Disabling Live Photo pairing performs no movie metadata work. Metadata and perceptual assets forbid external media references.
- Always **review-only**. Perceptual video clusters are medium-capped by `ClusterConfidenceScorer` and rejected by `DeduplicationPlanner.isAutomaticCommitEligible` (AGENTS-INVARIANT 6) — nothing is ever auto-selected for deletion. A video already in an exact-duplicate cluster is held out of this lane (exact wins) until exacts are cleaned and the user rescans.
- Evidence surfaces in the UI via `VideoMatchEvidence` on the cluster annotation: `MatchReasonFormatter` renders frame-agreement copy ("4 of 5 sample frames matched · 0.8s duration difference") instead of the photo vision-distance percentage. Per-scan `VideoPerceptualAnalysisMetrics` (analyzed / unsupported / decodeFailed / insufficientVisualEvidence) ride on `DeduplicateSummary.videoPerceptualMetrics`; the empty-results view reports how many videos were analyzed or failed to decode.
- **Frame sampling.** Frames are sampled at the requested PTS with a small symmetric generator tolerance, `VideoFeatureExtractionConfiguration.frameTimeToleranceSeconds` (default 0.25s). This value is load-bearing: infinite tolerance snaps to the nearest *keyframe* (whose timestamp differs between codecs, so re-encodes never align), while exactly-zero tolerance makes B-frame HEVC-in-MP4 seeks fail or return the wrong frame. 0.25s is the proven center of the safe band — see the calibration note below. Changing how frames are sampled requires bumping `VideoPerceptualAnalysis.sampleStrategyVersion` to invalidate cached hashes.
- **Calibration (done 2026-06-20).** `ChronoframeVideoCalibrationTool` chose the operating point against a local labeled corpus (5 duplicate groups × 7 variants + 12 hard negatives; local-only, not in the repo). The Balanced defaults in `VideoPerceptualMatchConfiguration` (`durationToleranceSeconds=1.0`, `frameHammingThreshold=8`, `aggregateMedianThreshold=6`, `aspectRatioTolerance=0.10`) and `frameTimeToleranceSeconds=0.25` are those values: candidate and pair recall 100%, pair precision 99.1%, hard-negative false positives 0.1%. The corpus is small for *threshold* confidence. Re-run `script/video_calibration/run_calibration.sh --corpus <dir> --explode-underscore` and record the corpus, commit and metrics in any PR that changes a default, per `docs/video-dedupe-calibration-rubric.md` §6.

## Apple Photos Import

The **Photos** sidebar destination (`ui/Sources/ChronoframeApp/Views/Photos/PhotosImportView.swift`) imports copies of photos and videos out of the user's Apple Photos library into the active organize destination. It is **read-only, one-directional, and review-gated** — the same shape as Watched Sources. Design rules that must hold (safety invariant #22 is the load-bearing one):

- **Strictly read-only (invariant #22).** The whole path only ever reads PhotoKit: authorization (`PhotosLibraryAccessService`), album/asset enumeration (`PhotosCatalogService`, fetch-only), and resource export (`PhotosResourceExportService` via `PHAssetResourceManager`: originals, plus the opt-in edited still render). The export seam `PhotosResourceExporting` has **no** mutating method, so read-only is enforced by construction, and `script/check_photos_import_readonly.sh` (CI) fails if a mutating PhotoKit symbol appears in any file that imports Photos. Never add `performChanges`/`PHAssetChangeRequest`.
- **Export then reuse the pipeline unchanged.** `PhotosExportPlanner` (pure, `ChronoframeCore`) turns the selection into a deterministic, collision-free staging plan; `PhotosExportExecutor` copies each asset's **original** resources (and, with *Include edited versions* on, an edited still's render as a separate `<stem>-edited.<ext>` file) into a per-import staging directory under Application Support (`photos_import_staging/<uuid>/`). That staging directory is then fed to the normal verified-transfer pipeline as the run `sourcePath` — zero surgery to safety-critical Core. Originals are only `.photo`, `.video`, and `.pairedVideo` resources. The opt-in edited render is only `.fullSizePhoto` for a still without a paired video; edited videos and Live Photos are not exported and are counted as not included. A failed render is recorded as a variant failure and the original still imports. Resume repeats the choice stored in the checkpoint.
- **Per-asset transactional export.** A multi-resource asset (Live Photo still + paired movie) is published to staging only after **every** one of its resources writes successfully; a partial failure rolls the asset's files back out, so the transfer pipeline never sees a half-exported Live Photo. Stems are shared across an asset's resources so the pair travels together by basename.
- **Capture dates survive staging.** `PhotosExportPlanner` carries the asset creation instant as a fallback. After exporting all originals, `PhotosExportExecutor` pins one `ResolvedMediaDate` per asset: still metadata, then movie metadata, then filename, then valid Photos asset date, otherwise Unknown. A still's capture date and recorded offset win over a differing paired-movie timestamp, including midnight boundaries. Staging creation/mtime never count as capture dates. Content-bound `SourceDateHint` snapshots pass through `PhotosImportContext` → `RunConfiguration` → both planner lanes and the execution re-plan; changed or newly added staging bytes abort planning. User review overrides still win. Native video date reads use restricted AVFoundation metadata with a four-load cap, ten-second deadline and cancellation polling; explicit QuickTime creation-date offsets steer local-day buckets. Original resource bytes and content identifiers are never rewritten, so final renamed Live Photos still pair by metadata in their shared directory.
- **Review-gated, destination pinned at click time.** `PhotosImportStore.prepareImport` captures the active organize destination and returns a `PhotosImportContext` (mirrors `WatchedImportContext`); `RunCoordinator.startPreview(photosImportContext:)` runs preview → consent → transfer against the pinned staging source and destination, never Setup/profile. The transfer revalidates the destination and cancels (does not retarget) on a mismatch. Staging is deleted when a transfer run consumes it (a failed or cancelled preview counts), when the user discards an interrupted import or starts a new one, or when a prepare produced nothing; a prepare that finished but was never copied is not resumable and its staging is removed at the next launch. A stopped, paused or crashed prepare keeps its completely exported assets with a checkpoint (`.chronoframe_photos_checkpoint.json`) so the import can resume; a partially written asset is rolled back, or, if the app died mid-write, removed before the resume exports anything. The Photos library is never modified regardless of outcome.
- **Limited-library authorization is honored.** macOS has no read-only Photos level, so Chronoframe requests `.readWrite` and simply never writes; `.limited` grants a user-chosen subset, which the browser imports as-is.

## NAS Assessment And Remote Copy

- `NASCapability.isEnabled` gates the NAS Library workspace: false in release builds, and in DEBUG only with `CHRONOFRAME_ENABLE_NAS=1`. The remote copy policy is **not** gated by it (INV-28).
- Assessment (`NASAssessmentScanner`, `NASAssessmentStore`) is read-only on the library and keeps its state under Application Support `nas/` (INV-27).
- Remote copy policy: `NASVolumeClassifier` and `NASRemoteCopyPolicy` decide what a destination is; `NASCopyDestinationQualifier` with `NASCopyDestinationRefusal` / `NASDeduplicateFolderRefusal` produce the plain-language refusals.
- Requirements, gates and ADRs are in `docs/NAS_REQUIREMENTS.md`. `ChronoframeNASProbeTool` is local-only qualification evidence, not a CI dependency.

## Sandbox Status

Run cancellation stays busy ("Stopping…") until the engine finishes and finalizes its receipt. Keep the stream consumer, security scope and destination lease alive; final counts/outcomes come from the execution result, including a successful completion already committed before the cancel click. Undo Reorganize runs directly through `ReorganizeExecutor.revert`, so `RunSessionStore` supplies its own per-operation cancellation flag and reports cancellation only when the executor stops before processing all items. Never publish a cancelled summary from the last progress sample or close import staging while workers are stopping.

`ui/Packaging/Chronoframe.entitlements` enables the App Sandbox with user-selected read/write file access and security-scoped bookmarks for Developer ID distribution. Organize and dedupe rely on stored folder bookmarks; keep scoped access lifecycle changes synchronized across both flows so one mutating path is not sandbox-ready while another is not.

Release packaging defaults to Developer ID signed, hardened-runtime, notarized, stapled artifacts. Local ad hoc archives require the explicit `ui/archive.sh --local` mode and must not be treated as releasable assets.

## Documentation Sources Of Truth

**Release state (approved and live; snapshot 2026-10-22, US listing rechecked 2026-11-21):** 2.0 (511) and Chronoframe Unlock were approved and released, and the US listing shows **Free** with the **$14.99 US** unlock (Family Sharing on). History: App Review rejected 2.0 (507) on 2026-10-19 under 2.1(b) because Chronoframe Unlock could not be found; the fix, Settings → License → Unlock Chronoframe… (PR #251), shipped through 510 and 511. The evidence is in `docs/app-review-*.md` and `docs/release-2.0-*-manual-session.md`; treat those as records, not instructions. Never infer purchase or Restore results from UI fixtures, and never reset a user's allowance or purchase to prepare evidence.

- `README.md`, `docs/QUICK_START.md`, `docs/FAQ.md`, and `docs/TROUBLESHOOTING.md` are the public product guidance.
- `docs/SAFETY_AND_RECOVERY.md` is the shared plain-language and technical contract for locking, content verification, journals, interruption states, and artifact retention.
- `docs/TECHNICAL.md` is the current developer architecture and artifact reference.
- `docs/production-readiness-certification.md` is the release-gate evidence ledger.
- `docs/release-2.0-*-manual-session.md` and `docs/app-review-*.md` are the signed-session and App Review evidence for each build (500 through 511).
- `docs/remaining-work-plan.md` lists only unfinished certification and product-decision work.
- `docs/free-trial-plan.md` is the access-policy source of truth. On October 16, 2026 the owner confirmed no existing customers and approved a direct free V2 launch: 500 organized files and 100 duplicates trashed cumulatively per Apple Account per Mac, $14.99 US non-consumable lifetime unlock with Family Sharing, unlimited scanning/preview/review/history, and ungated revert that refunds allowance. `ChronoframeUnlock.defaultPolicy()` disables live and cached legacy grants; there is no acquisition cutoff or seven-day paid rollout. Keep the historical migration policy opt-in for tests only. Read the plan before entitlement, trial-allowance, or pricing work.

The accessibility audit exercises metered IAP presentation without StoreKit: selected debug
`UITestScenario` cases inject a locked entitlement and partial ledger balance through `AppState`.
Keep that seam deterministic; do not run the audit under `MAS_BUILD` or make CI depend on an App
Store account. `LiveAppTransactionClient` uses `AppTransaction.appTransactionID` when compiled by
Swift 6.1+ and retains the original-purchase-date fallback for the Swift 6.0 CI toolchain.
- `prodsec/Chronoframe/` contains historical review artifacts. Keep their findings for audit traceability, but do not treat old proposed implementations as current architecture.

## Work Tracking

Pending work is tracked as issues in the private repository `Nishith/chronoframe-planning`, with one milestone per release. **Status lives there and nowhere else.** A `docs/plan/<topic>/` folder says how something will be built and `DECISIONS.md` says why; neither says whether it is done.

- Start from an issue. Name it in the first commit on the branch (`Refs Nishith/chronoframe-planning#N`) and close it from the pull request body with `Closes Nishith/chronoframe-planning#N`.
- Run `script/backlog_snapshot.sh` at the start of a session and again after any loss of context. It writes `.tmp/BACKLOG.md` (ignored, never committed): the active issue in full, then the open issues by milestone. Pass an issue number to choose the active issue before the branch has a commit that names one.
- The issue body is the checkpoint. At each checkpoint edit its checklist and its `State` section (branch, what is done, what is next, what blocks). Comments are for discussion, not status. Single-session scratch notes go under `.tmp/`.
- Do not add status tables or "remaining work" lists to this repository, and status for anything outside a plan run (release state, what is pending) lives only in the tracker. One exception stands until `Nishith/chronoframe-planning#63` is decided: a plan run under `docs/plan/next-half/ORCHESTRATOR_KICKOFF.md` keeps its `<PLAN_DIR>/PROGRESS.md` as that run's working log. Do not retire or add such files outside a plan run.
- An issue labelled `proposal` is not accepted; do not start it until the owner removes the label. An `owner-check` issue needs the owner's hands: prepare what you can, but never tick a row you did not watch pass on a real Mac.
- A cloud session reads the tracker only after `Nishith/chronoframe-planning` is attached to it. When the tracker cannot be reached the script says so, removes any old snapshot, and exits 0; carry on and say that status could not be read.

## User-Facing Error Handling

License settings purchases and restores must dismiss pending operation refusals before the shared entitlement store publishes ownership. `UnlockSheet.onBeforeUnlock` handles both actions in the voluntary sheet; the License pane's direct restore follows the same rule. `AppState.retryAfterUnlock` requires a still-active refusal, so a queued callback after dismissal cannot start work. `SettingsUnlockSafetyTests` covers both windows' shared state and preserves normal operation-triggered retries.

History owns a per-load destination security scope, including recovery and indexing. Destination bookmarks are also retained persistently by archive root under `history.destination.<base64 canonical path>` in `PreferencesStore`, independently of the current manual/profile/dedupe destination, so changing Setup during a captured run does not revoke later receipt access. Receipt detail sheets hold a scope while visible and verification holds a separate lease through completion. History refresh failures preserve the same archive's loaded snapshot; permission failures show **Reconnect your archive folder → Choose Folder…**, not empty-history claims. Reconnection must select the same canonical root, preserve Setup/profile selection, save refreshed access and reload automatically. A different root is rejected with an explanation; never silently retarget a recovery action.

Receipt sheets read and decode off the main actor while holding an independent worker security scope. Large receipts render through a bounded-height `LazyVStack`; never instantiate every receipt row eagerly. The DEBUG-only `CHRONOFRAME_UI_TEST_LARGE_RECEIPT=1` history fixture and `testLargeReceiptRendersBoundedRowsAndRemainsDismissible` exercise 10,000 app-owned fixture records without touching user media.

Recent work improved error handling for nontechnical users. Preserve that tone.

- `ui/Sources/ChronoframeAppCore/Support/UserFacingErrorMessage.swift` is the shared formatter for technical errors.
- Error text should be plain, specific, action-oriented, and reassuring when appropriate.
- Avoid surfacing raw `NSError`, POSIX, SQLite, shell output, or Swift decoding language directly in the UI.
- When a run fails, copy should emphasize that originals were left untouched.
- `RunLogStore.append(issue:)` rewrites backend issue strings before showing them.
- `HistoryStore` keeps failed cleanup entries visible and reports manual cleanup guidance when automatic cleanup cannot finish.
- Tests should cover both the user-visible wording and the technical detail retention where useful for diagnostics.

## Build And Test Commands

Use a local cache/home when running SwiftPM tests. It avoids sandbox and module-cache noise.

```bash
/bin/zsh -lc "HOME=$PWD/.tmp/home XDG_CACHE_HOME=$PWD/.tmp/home/Library/Caches CLANG_MODULE_CACHE_PATH=$PWD/.tmp/modulecache SWIFTPM_MODULECACHE_OVERRIDE=$PWD/.tmp/modulecache swift test --package-path ui"
```

Swift coverage:

```bash
/bin/zsh -lc "HOME=$PWD/.tmp/home XDG_CACHE_HOME=$PWD/.tmp/home/Library/Caches CLANG_MODULE_CACHE_PATH=$PWD/.tmp/modulecache SWIFTPM_MODULECACHE_OVERRIDE=$PWD/.tmp/modulecache swift test --enable-code-coverage --package-path ui"
jq '.data[0].totals.lines' ui/.build/arm64-apple-macosx/debug/codecov/ChronoframeUI.json
```

Meaningful Swift coverage gate (excludes SwiftUI view bodies, app entry points, and OS bridge wrappers; fails below 95%):

```bash
script/swift_meaningful_coverage.sh
```

Local Xcode build:

```bash
xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -configuration Debug -derivedDataPath .tmp/ChronoframeDerivedData -destination "generic/platform=macOS" CODE_SIGNING_ALLOWED=NO build
```

Xcode UI tests:

```bash
xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -configuration Debug -derivedDataPath .tmp/ChronoframeXcodeTestDerivedData -destination "platform=macOS" test
```

Do not force `CODE_SIGNING_ALLOWED=NO` for Xcode UI tests. The macOS XCTest runner needs Xcode's local/ad hoc signing path or Gatekeeper can reject the runner before it connects.

The shared Xcode scheme runs the macOS UI-test target only. SwiftPM remains the authoritative lane for unit tests across `ChronoframeCore`, `ChronoframeAppCore`, and `ChronoframeApp`.

CI-like Swift CodeQL build:

```bash
/bin/zsh -lc "HOME=$PWD/.tmp/home XDG_CACHE_HOME=$PWD/.tmp/home/Library/Caches CLANG_MODULE_CACHE_PATH=$PWD/.tmp/modulecache SWIFTPM_MODULECACHE_OVERRIDE=$PWD/.tmp/modulecache swift build --package-path ui --product ChronoframeApp --arch arm64 --disable-index-store"
```

Before committing, also run:

```bash
git diff --check
```

## Coverage Reality

Be precise when discussing coverage.

- `UserFacingErrorMessage.swift` had 98.2% line coverage.
- Raw SwiftPM aggregate coverage was around 62% after the April 2026 meaningful coverage pass because SwiftUI view files are counted but are not all exercised by unit tests.
- `script/swift_meaningful_coverage.sh` enforces 95%+ on deterministic domain algorithms, planning/path building, hashing, indexing, destructive executors, receipt writers, and user-facing formatting. Do not claim project-wide Swift coverage over 95% unless the metric excludes SwiftUI view rendering or includes a broader UI-test coverage story.

## GitHub And CI

- Default branch is `main`, not `master`.
- Use `codex/...` branch names for Codex work unless the user asks otherwise.
- The `app-layer-test-check` CI job (PRs only) runs `script/check_app_layer_changes_have_tests.sh` against the PR base. It fails if the diff touches App-layer source (`ChronoframeApp/**` or `ChronoframeAppCore/Stores/**`) with no test change. This backstops the coverage gate, which only reaches `ChronoframeCore`. Escape hatch for genuinely test-free edits: `[skip-app-test-check]` in a commit message.
- The `detail-view-title-check` CI job runs `script/check_detail_views_set_navigation_title.sh`. It reads the view types `RootSplitView.detailView` switches to and fails if one of them never applies a `.navigationTitle(` modifier, so a new destination cannot ship with its header under the titlebar. It matches the applied modifier rather than the bare identifier, so a view that keeps a `navigationTitle` constant but drops the modifier is still caught. Its parser only recognizes a single-line `TypeName(appState:` call per `case`, so it cross-checks the parsed view count against the switch's `case` count and fails loudly on a mismatch rather than silently skipping a case it can't parse.
- SwiftPM CI and the meaningful coverage script use `script/run_swift_test_suites.sh` to run groups of at most five XCTestCase suites in fresh processes. The sharding was added for Swift 6.0.3 on GitHub's retired `macos-14-arm64` image, whose long-lived XCTest process could stop advancing mid-suite. CI now runs on `macos-15`; keep the sharding until a combined run is verified on the current runner.
- **CI selects the newest installed Xcode with Swift 6 on `macos-15` (Swift 6.1.2 as of December 2026, per the CI log); local toolchains are newer and more lenient.** A test can pass locally and fail to compile in CI, typically on actor isolation (for example reading `@MainActor` view properties inside an `XCTAssert` autoclosure of a non-isolated `XCTestCase`; mark such test classes `@MainActor`). Also guard cross-module imports with `#if canImport(...)` so the single-target Xcode build compiles.
- GitHub authentication is configured for `gh` in this workspace.
- CodeQL workflow is `.github/workflows/codeql.yml`.
- CodeQL analyzes Swift on macOS.
- Swift CodeQL uses manual build mode with SwiftPM. Push CodeQL previously used
  Xcode manual build mode, but the traced Xcode build could hit the 60 minute
  workflow timeout during Swift module emission. The build command currently
  uses:

```bash
mkdir -p "$RUNNER_TEMP/swiftpm-home" "$RUNNER_TEMP/swiftpm-cache" "$RUNNER_TEMP/modulecache"
HOME="$RUNNER_TEMP/swiftpm-home" \
XDG_CACHE_HOME="$RUNNER_TEMP/swiftpm-cache" \
CLANG_MODULE_CACHE_PATH="$RUNNER_TEMP/modulecache" \
SWIFTPM_MODULECACHE_OVERRIDE="$RUNNER_TEMP/modulecache" \
  swift build --package-path ui --product ChronoframeApp --arch arm64 --disable-index-store
```

Swift CodeQL can look stuck for a long time while compiling under tracing. If it
times out, prefer optimizing the full app SwiftPM CodeQL build path before
considering narrower build scope or restoring the slower traced Xcode build on
push.

Xcode project membership is mostly automatic. `ui/Chronoframe.xcodeproj` is
`objectVersion = 70` and declares a `PBXFileSystemSynchronizedRootGroup` for
`ChronoframeApp`, `ChronoframeAppCore`, and `ChronoframeCore`, so a new Swift
file under any of those three source roots is compiled without any project edit.
`ui/Package.swift` likewise uses no explicit `sources:` lists, so SwiftPM
auto-discovers both sources and the four `ui/Tests/…` test targets. Do not
hand-edit `project.pbxproj` for app, library, or SwiftPM test sources.

`ui/Xcode/UITests/` is the one place that still needs manual registration in
`project.pbxproj`. It is not a SwiftPM target, so `swift test` never sees it,
and Xcode compiles only what the project references — so an unregistered UI-test
file would be silently never built or run while every other lane passed.
`script/check_uitest_membership.sh` guards it: it resolves the
`ChronoframeUITests` target's own Sources build phase and follows each build
file through its `fileRef` to a path, so neither a wrong-target registration nor
a same-basename file in a subdirectory can produce a false pass. It also flags
references to files that no longer exist.

Note that `ui/Tests/ChronoframeAppTests/` files are also individually listed in
`project.pbxproj`, but that is vestigial. The shared scheme's only
`TestableReference` is `ChronoframeUITests.xctest`, so CI's Xcode lane never runs
`ChronoframeAppTests`; SwiftPM does. Registering new files there changes nothing.

Past Swift CodeQL failures included Swift 6 sendability issues, especially around `NSImage?` crossing async boundaries. Be careful with non-Sendable AppKit types in async groups and actor/nonisolated contexts.

## Release Scope

Version 2.0 shipped through the Mac App Store only (owner decision 2026-09-28), so the Developer ID, notarization and 1-TB benchmark gates in the June certification are out of scope for 2.0; see `docs/remaining-work-plan.md` and `docs/production-readiness-certification.md`. Verify freshness before relying on release or CI details for a new task.

## Packaging And Launch Notes

- For a manually assigned Mac App Store build number, set `CHRONOFRAME_BUILD_NUMBER` in the build environment. `ui/Packaging/stamp_version.sh` overrides `CURRENT_PROJECT_VERSION` with the Git commit count unless that environment override is present. Check the actual archived and exported `Info.plist` before upload; Xcode command-line settings alone do not prove the final build number.

- `.codex/environments/environment.toml` is autogenerated. Do not edit it manually.
- Codex's configured Run action calls `./script/build_and_run.sh`.
- `ui/archive.sh` defaults to release mode and must fail without Developer ID identity, team ID, notarization credentials, and successful stapling. Use `--local` only for non-release ad hoc archives.
- `ChronoframePackagingTool` validates packaged app bundles.
- `ui/Tests/ChronoframePackagingTests/` uses injectable command runners so signing and Gatekeeper tests stay deterministic.

## UI And Design Notes

Chronoframe is a native macOS SwiftUI app with a restrained, work-focused Meridian visual language. The amber waypoint dot is a key brand motif.

### Localization

- App copy lives in `ChronoframeApp/Resources/Localizable.xcstrings`; AppCore uses `LocalizableCore.xcstrings` through `CoreL10n.text`, which explicitly selects that table and its resource bundle. German is covered in both catalogs, including shared native Core model display keys consumed by App views. Keep user paths, names, persisted identifiers and protocol/diagnostic prefixes verbatim.
- SwiftUI literals localize automatically, but `String` values and AppKit controls do not. Use localized construction for dynamic sentences, complete singular/plural phrases, and explicit app-bundle lookups for model-supplied static keys. Do not assemble English plural suffixes. `AppLocalization.string` resolves app-authored dynamic keys; never apply it to arbitrary user content.
- `LibraryHealthCard.messageDetails` carries typed sizes/counts for its three dynamic messages. `LibraryHealthCopy` formats these in the App; the scanner's original English `message` is retained for CLI/legacy consumers. Do not parse English messages to recover values.
- A count in front of a plural noun needs a complete singular phrase. Use the existing helpers: `TimelinePlurals` and `PluralPhrases.swift` (App), `CorePlurals.swift` (AppCore), and a `count == 1` ternary in the CLI (not localized). German needs case-specific phrases ("1 geplante Datei", "von 1 geplanten Datei", "in 1 Monat"); zero stays plural. `PluralPhraseTests`, `CorePluralTests` and `CLIPluralTests` hold the contract. Problem counts use one definition, `RunWorkspaceModel.problemCount`.
- German Photos permission/copyright text is in `ChronoframeApp/Resources/de.lproj/InfoPlist.strings`. `GermanLocalizationTests` in both App and AppCore check real compiled lookups, interpolation and catalog coverage; `LibraryHealthCopyTests` checks typed German health messages.
- For a localization audit, build with `SWIFT_EMIT_LOC_STRINGS=YES` and compare the emitted arm64 `.stringsdata` keys against the appropriate catalog by source module. Normal builds keep extraction off. Runtime checks remain necessary for model-supplied keys and AppKit controls that extraction cannot discover.

When editing UI:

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
- **Audit gate:** `ChronoframeUITests.testAccessibilityAuditAcrossScenarios` runs Apple's `performAccessibilityAudit` across every scenario and logs each finding with its element identity. It is warn-only until the backlog is cleared, then a hard gate; do not regress it. New top-level surfaces should be added as audited scenarios.

## Files And Directories To Avoid

- `.claude/worktrees/` contains stale generated worktrees. Do not treat it as source of truth.
- `.codex/environments/environment.toml` is autogenerated.
- Ignore generated caches and build outputs unless the task explicitly concerns them:
  - `.coverage`
  - `.tmp/`
  - `ui/.build/`
  - `ui/build/`

## Development Habits That Matter Here

- Prefer `rg` and `rg --files` for searching.
- Use `apply_patch` for manual file edits.
- Preserve user changes in the worktree; do not reset or checkout files unless explicitly asked.
- When debugging CI, inspect the GitHub logs with `gh` if auth is available, then reproduce locally with the closest matching command.
- When adding Swift code, files under `ui/Sources/` and `ui/Tests/` need no project edits (SwiftPM and Xcode both auto-discover); only `ui/Xcode/UITests/` files must be added to `ui/Chronoframe.xcodeproj/project.pbxproj` by hand, and `script/check_uitest_membership.sh` fails CI if you forget.
- When changing user-visible failure behavior, add tests that assert the wording a nontechnical user will see.
- App-layer fixes (views, view-models, coordinators, stores) need a regression test, not just a code change. The `app-layer-test-check` guard enforces this on PRs. If a value is correct but renders stale, suspect observation wiring (a view reading a computed property that crosses into an `ObservableObject` it does not observe) — see `ChronoframeApp/Views/Deduplicate/DeduplicateView.swift`.


## Marketing Website

`site/` is a static GitHub Pages site (no framework/build step). `site/README.md` documents
preview, publishing, and the offer verification checklist. Run `python3 script/check_site.py`
for HTML/link/media checks; use `python3 script/preview_site.py` for a local preview with
MP4 byte-range support. `Check Website` runs on site PRs, including
`python3 script/test_site_release_gate.py`, which exercises the actual Pages validation
command against isolated publication states. `Deploy Site` runs `check_site.py --release`
before artifact upload and deployment. Run that release check immediately before
merging the publishing PR; it accepts verified proof or recorded explicit owner
approval for early website publication. Draft PR checks permit held work.
The owner approved publishing ahead of public V2 on 2026-10-18 (recorded in `site/assets/product-proof.json`). Asset checksums, approval and release observations live in
`site/assets/product-proof.json`. The self-hosted one-minute demo has native controls, WebVTT and
an HTML transcript; optional `site.js` adds chapter shortcuts. Keep playback user-initiated.
Keep visible pricing and JSON-LD in sync. Early website publication does not authorize
changing the submitted app or its storefront. Development requirements and features
can differ from the live App Store.
`site/quick-start.html` is the concise on-site Organize guide; keep its steps aligned
with public product docs. Support topic anchors (including `#purchases`) and the
homepage's linked full-size preview are native keyboard paths; preserve them.
