# Bug Trawl 2.1 — Remediation Progress

Source report: `docs/plan/bug-trawl-2.1/REPORT.md` (baseline commit `7f790205`).
Log any design/spec assumptions in `docs/plan/bug-trawl-2.1/DECISIONS.md` as batches execute.

## Batch 1 — P0 Data-Safety & Safety Invariants (6 items)
- [x] `CF-01` (P0, INV-14): N-to-1 Live Photo stills sharing one `.MOV` trash surviving still's `.MOV`
- [x] `CF-02` (P0, INV-14): Case-insensitive APFS `.xmp` sidecar ownership split trashes shared `.xmp`
- [x] `CF-03` (P0, INV-35): Switching Organize destination wipes `protectedFolders`/`protectionBlock` on live Deduplicate review
- [x] `CF-04` (P0, INV-19): Starting Preview / Health card actions during active transfer releases lock & security scope mid-mutation
- [x] `CF-05` (P0, INV-33): Verify Start Tracking silently blesses corrupt/receipt-mismatched files on `.organize_logs` `lstat` error
- [x] `CF-06` (P0, INV-02/11): Read-only `0444`/`0400` source files fail `open(..., O_RDWR)` in `fsyncFile` and abort transfer after 5 files

## Batch 2 — Core Recovery, Durability, Locking & CLI (12 items)
- [x] `CF-07` (P1, INV-09/20): `recoverDedupeReceipt` swallows `durablyWrite` error (`try?`) and deletes `.spool`
- [x] `CF-08` (P1, INV-09/30): `MutationRecoveryCoordinator.recover` omits `TransferExecutor.recoverInterruptedRuns` & swallows `.organize_logs` listing errors
- [x] `CF-09` (P1, INV-08/28): `ReorganizeExecutor.revert` trusts `receipt.destinationRoot` with no caller/inferred destination boundary
- [x] `CF-10` (P1, INV-02/28): `ReceiptDurability.durablyWrite` lacks remote `fsync` fallback & keeps fd open across `rename`; `finish`/`replaceFile` ignore `F_FULLFSYNC` errors
- [x] `CF-11` (P1, INV-19): `DeduplicateSessionStore.cancel()` synchronously releases `activeLease` & `securityScope` mid-commit
- [x] `CF-12` (P1, INV-09/20): Aborted Deduplicate receipts retain unprocessed items & rolled-back unit partners
- [x] `CF-13` (P1, INV-09): `RunSessionStore.clearAllJobs` swallows errors so "Start Fresh" executes leftover `.pending` `CopyJobs`
- [x] `CF-14` (P1, INV-19/21): CLI `--rebuild-cache` mutates `.organize_cache.db` before lock acquisition & disjointness check
- [x] `CF-15` (P1, INV-19): CLI `withTaskCancellationHandler` releases lock immediately on Task cancel without stopping engine
- [x] `CF-41` (P2, INV-08): CLI `--revert <r> --dest ""` resolves CWD as boundary & lock target
- [x] `CF-52` (P2): `collisionResolvedPath` uses `fileExists`, retrying dangling symlink 10,000 times
- [x] `CF-53` (P2): `chronoframeTmpPattern` misses `.supplemental-metadata.json.<UUID>.tmp` and `-edited.<ext>.<UUID>.tmp`

## Batch 3 — Organize Planning, Batch Clock & Dates (8 items)
- [x] `CF-16` (P1, INV-30): Dropping a folder + a file inside it duplicates `sourcePaths` and copies only into `Duplicate/`
- [x] `CF-17` (P1): Async `FileCacheCheckpointWriter` DB error throws `CancellationError()` and hangs `RunSessionStore` in `.running`
- [x] `CF-23` (P1, INV-36): Camera-clock batch apply/undo wipes `date_conflict_accepted_source`
- [x] `CF-24` (P1): Ancestor folder named `Duplicate` resets primary sequence numbers to `_001`; `pathsByIdentity` prefers `Duplicate/`
- [x] `CF-39` (P2): `formatSequence` truncates 64-bit `Int` via `%d`; `existingMaxSequence + 1` overflows on `Int.max`
- [x] `CF-40` (P2): `sanitizedEventName` allows `".."` / `"."` path escape in `.yyyyMonEvent`
- [x] `CF-50` (P2): `DateClassification.isUnknown` uses `TimeZone.current` instead of UTC (breaks `1900-01-01` in negative UTC)
- [x] `CF-51` (P2): Relinked `-edited` variants leave `dateBucket` stale / diverge `counts.duplicateCount`

## Batch 4 — Deduplicate & Verify Engine/UI (11 items)
- [x] `CF-18` (P1): Overlapping exact + near clusters approve wrong cluster in `setDecision` and overwrite `effective[path]`
- [x] `CF-19` (P1): `DuplicateClusterer` `candidate.path < partner` drops `.heic`+`.MOV` Live Photos from near/burst clustering
- [x] `CF-20` (P1): `BoundedLivePhotoMetadataLoader` leaks timed-out tasks in `active`, permanently tripping circuit breaker
- [x] `CF-21` (P1, INV-35): `DeduplicateFolderRulesFileStore.load` returns `.none` instead of `.unreadable` when `folderIdentityKey` is `nil`
- [x] `CF-22` (P1, INV-23/33): `GuardianLibraryProbe` misses `MediaDiscovery` `onExcluded` (`.cloudDataless`/`.attributesUnreadable`), flagging tracked files `.missing`
- [x] `CF-26` (P1): Dedicated Deduplicate bookmark validated without `startAccessingSecurityScopedResource()` and closed before review previews
- [x] `CF-42` (P2): `isPreferredKeeper` ignores `folderPriority` for photos; `regionSharpness` crops unoriented `CGImage`
- [x] `CF-43` (P2, INV-23): `GuardianLibraryProbe` hard-link dedupe keys on `st_ino` without `st_dev`
- [x] `CF-44` (P2): `AppState+Verify` calls `restoreVerifyFolder()` before acquiring scope; ephemeral `device-\(st_dev)` fallback
- [x] `CF-45` (P2): `DifferenceComparisonView` `.task` lacks `id:`; Slider/Flicker lack `!Task.isCancelled`
- [x] `CF-46` (P2): `RapidTriageView` Space opens empty unclosable sheet & Skip increments out of bounds on completion screen

## Batch 5 — AppState, Sandbox, Watched Sources, Photos Import & Intents (17 items)
- [x] `CF-25` (P1): `AppState.convenience init()` hardcodes `restoreBookmarksDuringBootstrap: false` (+ missing profile scope restore)
- [x] `CF-27` (P1): Choosing new destination/source while profile is active leaves `selectedProfileName` set
- [x] `CF-28` (P1): `reorganizeDestination` prefers `historyStore.destinationRoot` over `setupStore.destinationPath`
- [x] `CF-29` (P1, INV-36): `PreviewReviewStore` never clears `undoManager` on `reset()`/`load()` (cross-destination DB writes)
- [x] `CF-30` (P1, INV-36): Async `isStale` race, uninvalidated Setup/Settings changes, and `⌘↩` bypassing preview gating
- [x] `CF-31` (P1): Adding/dropping folders during a staged multi-folder run deletes active staging directory
- [x] `CF-32` (P1): Watched Sources `defaultSettlingWindow` (5s) > `debounce` (3s) with no follow-up timer leaves new files invisible
- [x] `CF-33` (P1): `PhotosImportStore.cleanupStaging` deletes staging on `.undetermined` (disconnect / scope-close race)
- [x] `CF-34` (P1): Moved/renamed watched folder stuck `.unavailable` because `activate` never updates `state.source.path`/repo
- [x] `CF-35` (P1): `OrganizeFolderIntent` returns success on trial refusal (`status == .idle`)
- [x] `CF-36` (P2): `ReceiptDetailSheet` `"Undo…"` reverts immediately without confirmation dialog
- [x] `CF-37` (P2): Missing security scope in `HistoryStore.remove`/`removeAll`/`removeTransferredSource` and `AppState.refreshLibraryHealth`
- [x] `CF-38` (P2): `FolderAccessService` uses `homeDirectoryForCurrentUser` instead of `realHomeDirectoryURL()`
- [x] `CF-47` (P2): Toolbar/Menu Stop routes by active sidebar tab instead of stopping Organize run
- [x] `CF-48` (P2): `requestReorganizeRevert` unstructured `Task { @MainActor }` callbacks race `.complete`
- [x] `CF-49` (P2): Failed `enqueuePlannedTransfers`/`executeQueuedJobs` leaks open trial reservation
- [x] `CF-54` (P2): `startPreview(photosImportContext:)` leaks prior staging dir; `PreviewReviewRow.onChange` resurrects undone `eventName`

## Batch 6 — Feature-Gated Guardian & NAS Dark Code (6 items)
- [x] `G-01` (INV-25): `GuardianRestoreExecutor` unwired `recover(...)`, move-before-journal window, swallowed rollback, 1s collision, cancelled `.completed`, symlink `hashIdentity`
- [x] `G-02` (INV-23/24/25): `GuardianStore` stale report across destination switch + `GuardianRestorePlanner` missing `libraryRoot` check
- [x] `G-03` (INV-23): `GuardianStore` trust accept during active scan overwritten on scan completion
- [x] `G-04` (INV-24): `GuardianMirrorExecutor` quarantines before copy succeeds, cancelled `.completed`, non-atomic receipt, no remote `fsync` fallback
- [x] `G-05` (INV-28): `GuardianMultiRootLock` bypasses network share companion lease
- [x] `G-06` (INV-27): `NASAssessmentScanner.isInside` case-sensitive on APFS/SMB
