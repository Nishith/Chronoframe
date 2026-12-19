# Chronoframe End-to-End Bug Trawl Report

**Scope:** All shipping targets (`ChronoframeCore`, `ChronoframeAppCore`, `ChronoframeApp`, `ChronoframeCLIKit`, `ChronoframeCLI` — 295 Swift files, ~86,900 LOC at commit `7f790205`). Local dev tools and marketing/site excluded.
**Method:** 8-section parallel fresh-eyes code audit → adversarial devil's-advocate verification against source code, callers, and capability flags → cross-check against `AGENTS.md`, `DECISIONS.md`, `.tmp/BACKLOG.md`, and `docs/plan/*/DECISIONS.md`.
**Result:** **54 confirmed bugs** in shipping code (**6 P0**, **29 P1**, **19 P2**) + **6 confirmed bugs** in dark/feature-gated code (`GuardianCapability.isEnabled == false`, `NASCapability.isEnabled == false`). No edits were made to the workspace.

> [!IMPORTANT]
> Findings are numbered `CF-01`..`CF-54` (shipping) and `G-01`..`G-06` (feature-gated) in priority order so you can accept or reject them one by one. Every P0 and top P1 was re-verified directly against source lines.

---

## Summary Scorecard

| Tier | Count | Highlights |
| --- | ---: | --- |
| **P0 — Shipping Data Loss / Wrongful Trash / Invariant Breach** | 6 | Live Photo `.MOV` trashed (INV-14), shared `.xmp` trashed on APFS (INV-14), protected folders wiped on dest switch (INV-35), active transfer lock/scope torn down (INV-19), Verify silently blessing corrupt files (INV-33), read-only `0444` files failing & aborting copy (INV-02/11) |
| **P1 — Shipping Recovery, Locking, Planning, Dedupe & Sandbox** | 29 | Spool deleted on failed receipt write, crashed Organize undo stuck `PENDING`, Reorganize undo boundary bypass, NAS receipt `F_FULLFSYNC` failure, Dedupe cancel releasing lock mid-Trash, drag-and-drop copying only to `Duplicate/`, preview hang on DB error, overlapping cluster mis-approval, `.heic` Live Photos dropped from clustering, bootstrap bookmarks disabled, Watched Sources 5s settling deadlock, Photos staging deleted on disconnect |
| **P2 — Shipping Edge Cases & Reliability** | 19 | Zero-confirm Undo in `ReceiptDetailSheet`, missing History/Health scopes, sandbox home path bug, `%d` 32-bit sequence truncation, `".."` event escape, CLI `--dest ""` CWD boundary, stale diff inspector, Quick Review empty modal |
| **Feature-Gated (`Guardian` / `NAS` disabled in Release)** | 6 | Must fix before enabling `GuardianCapability` or `NASCapability` (unwired `GuardianRestoreExecutor.recover`, wrong-library restore, scan overwriting trust accept) |

---

## Tier 0 — P0: Shipping Data Loss, Wrongful Trash & Invariant Breaches

### CF-01 — Deduplicate trashes a surviving Live Photo's `.MOV` when two duplicate stills share one video
- **Invariant:** INV-14 (Keep-wins / Live Photo pair-as-unit) | **Status:** Net-New
- **Location:** [DeduplicatePairDetector.swift](../../../ui/Sources/ChronoframeCore/DeduplicatePairDetector.swift#L120-L135), [DeduplicationPlanner.swift](../../../ui/Sources/ChronoframeCore/DeduplicationPlanner.swift#L241-L245) & [DeduplicationPlanner.swift](../../../ui/Sources/ChronoframeCore/DeduplicationPlanner.swift#L395-L407)
- **Trigger & Trace:**
  1. Two duplicate Live Photo stills (`IMG_0001.HEIC`, `IMG_0001 2.HEIC`) share the same Apple Content Identifier with a single `IMG_0001.MOV` in one folder.
  2. `detectPairResult` assigns `pairs[heic] = Pair(heic, movPath, .livePhoto)` to **both** stills (N-to-1).
  3. User keeps `IMG_0001.HEIC` and deletes `IMG_0001 2.HEIC`. Because `.MOV` is never clustered, `effective[movPath] == nil`.
  4. Step 5 calls `clusterKeepsAMemberWithItsOwnPartner`, which checks `planItems[member.path] == nil && member.pairedPath != nil` — **without checking `member.pairedPath != partner`**. Since kept `IMG_0001.HEIC` has `pairedPath == movPath`, it returns `true` and schedules `IMG_0001.MOV` for Trash.
- **Impact:** Deleting a duplicate Live Photo still moves the surviving still's `.MOV` component to Trash.
- **Suggested Fix:** Require `member.pairedPath != partner` in `clusterKeepsAMemberWithItsOwnPartner` (and reject any partner referenced by a surviving member across all clusters/singletons).

### CF-02 — Deduplicate trashes a shared `.xmp` sidecar on case-insensitive APFS when owner stems differ in case
- **Invariant:** INV-14 (shared sidecar survives if any owner is kept) | **Status:** Partially noted as spelling-only in `D-EPR-102` (`docs/plan/edit-preservation/DECISIONS.md:35`); data-loss impact is **Net-New**
- **Location:** [DeduplicatePairDetector.swift](../../../ui/Sources/ChronoframeCore/DeduplicatePairDetector.swift#L226-L236) & [DeduplicatePairDetector.swift](../../../ui/Sources/ChronoframeCore/DeduplicatePairDetector.swift#L288-L296), [DeduplicationPlanner.swift](../../../ui/Sources/ChronoframeCore/DeduplicationPlanner.swift#L281-L316), [DeduplicateExecutor.swift](../../../ui/Sources/ChronoframeCore/DeduplicateExecutor.swift#L873-L893)
- **Trigger & Trace:**
  1. On macOS default case-insensitive APFS, a folder holds `Photo.jpg` (marked Delete), `photo.dng` or `photo.heic` (kept), and `photo.xmp`.
  2. `groupByBasename` is case-sensitive, so `Photo.jpg` and `photo.dng` are not paired.
  3. Unlike `.aae`/`.json` (which call `onDiskSidecarPaths`), `.xmp` builds `stem + ".xmp"` directly, recording `.../Photo.xmp` for `Photo.jpg` and `.../photo.xmp` for `photo.dng`.
  4. `ownersBySidecar` uses case-sensitive keys, so `.../Photo.xmp` has sole owner `{Photo.jpg}` and gets scheduled for Trash.
  5. `DeduplicateExecutor.currentSidecarOwners` also compares `replaced == sidecarURL.path` case-sensitively (and hardcodes `".xmp"`, skipping live multi-owner checks for `.aae`/`.json`). Trashing `.../Photo.xmp` removes the single `photo.xmp` on disk.
- **Impact:** Shared `.xmp` edits/metadata are moved to Trash while a surviving photo still owns them.
- **Suggested Fix:** Resolve `.xmp` via `onDiskSidecarPaths` (matching `.aae`/`.json`), canonicalize `ownersBySidecar` keys, and make `currentSidecarOwners` case-insensitive and extension-complete (`.xmp`, `.aae`, `.json`).

### CF-03 — Protected folders silently cleared on a live Deduplicate review when Organize destination changes
- **Invariant:** INV-35 (protected folders are never a mutation target; fail closed) | **Status:** Net-New (introduced in PR #320)
- **Location:** [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L369-L377), [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L1017-L1093), [DeduplicateSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/DeduplicateSessionStore.swift#L281-L308) & [DeduplicateSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/DeduplicateSessionStore.swift#L474-L476), [DeduplicateView.swift](../../../ui/Sources/ChronoframeApp/Views/Deduplicate/DeduplicateView.swift#L104-L112)
- **Trigger & Trace:**
  1. Using default shared destination (`/FolderA`, which has protected `/FolderA/KeepMe` or an active `protectionBlock`), user scans `/FolderA` in Deduplicate (`status == .readyToReview`, `lastScanConfiguration.destinationPath == "/FolderA"`).
  2. User switches to Organize → Setup and picks `/FolderB` (no protected folders). `SetupCoordinator` never resets `DeduplicateSessionStore`.
  3. Returning to Deduplicate (`DeduplicateView.onAppear`) or reactivating the app (`activationObserver`) runs `AppState.loadDeduplicateFolderRules`, which loads `/FolderB`'s empty rules (`protectedFolders: []`, `problems: []`) and calls `deduplicateSessionStore.applyFolderRules(resolved)`.
  4. `installFolderRules` overwrites `appliedProtectedFolders = []`, `lastScanConfiguration?.protectedFolders = []`, and `protectionBlock = nil` on `/FolderA`'s live review.
  5. Clicking Move to Trash passes `protectedScanConfiguration` (`destinationPath: "/FolderA"`, `protectedFolders: []`) to `NativeDeduplicateEngine.commit`, bypassing INV-35 (and acquires security scope for `/FolderB`).
- **Impact:** Protected-folder safeguards and fail-closed blocks are wiped from an active review, allowing protected files in `/FolderA/KeepMe` to be Trashed.
- **Suggested Fix:** Reset `DeduplicateSessionStore` when `deduplicateDestinationPath` changes (when not committing), bind `applyFolderRules` to a `rootPath` verified against `lastScanConfiguration?.destinationPath`, and resolve rules at commit time for the review's actual `lastScanConfiguration.destinationPath`.

### CF-04 — Starting Preview (or clicking Health cards) during an active transfer tears down its lock and security scope mid-mutation
- **Invariant:** INV-19; Sandbox cancellation contract (`AGENTS.md:146`) | **Status:** Net-New
- **Location:** [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L594-L604) & [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L1248-L1260), [RunCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/RunCoordinator.swift#L116-L129), [RunSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift#L219-L243) & [RunSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift#L599-L636), [HealthDashboardView.swift](../../../ui/Sources/ChronoframeApp/Views/Organize/HealthDashboardView.swift#L201-L208)
- **Trigger & Trace:**
  1. While an Organize transfer, reorganize, or revert is actively running (`runSessionStore.isRunning == true`), user clicks a Library Health card action (`.runPreview`, `.refreshDestinationIndex`, `.reviewUnknownDates` — `HealthCardView` is not disabled while running) or double-clicks Rebuild Preview during `await previewReviewStore.resetAfterPendingWrites()`.
  2. Unlike `startPreview(importContext:)` and `startPreview(photosImportContext:)`, neither `RunCoordinator.startPreview()` nor `RunSessionStore.requestRun` guards `!runSessionStore.isRunning` (`requestRun` only checks `!isCancelling`).
  3. `resetSessionState(mode: .preview)` immediately calls `preparedRun?.lease.release()`, `directOperationLease?.release()`, and `closeSecurityScope()` while background GCD workers in `TransferExecutor`/`ReorganizeExecutor` are still copying files, writing `.organize_cache.db`, and finalizing receipts.
- **Impact:** Breaks mutual exclusion (INV-19) and revokes sandbox access mid-transfer/mid-receipt-finalization while starting a concurrent preview on the same destination.
- **Suggested Fix:** Guard `!isRunning` (and reentrancy) in `RunSessionStore.requestRun`, `RunCoordinator.startPreview()`, `AppState.startPreview()`, and disable `HealthCardView` actions when `runSessionStore.isRunning`.

### CF-05 — Verify "Start Tracking" silently blesses receipt-mismatched/corrupt files as `.trusted` if `.organize_logs` cannot be `lstat`'d
- **Invariant:** INV-33 (Verify never re-blesses a change; receipt mismatches held for review) | **Status:** Net-New (Shipping: `GuardianVerifyCapability.isEnabled == true`)
- **Location:** [GuardianVerifyBaseline.swift](../../../ui/Sources/ChronoframeCore/GuardianVerifyBaseline.swift#L282-L292), [SwiftGuardianVerifyEngine.swift](../../../ui/Sources/ChronoframeAppCore/Services/SwiftGuardianVerifyEngine.swift#L125-L207), [AppState+Verify.swift](../../../ui/Sources/ChronoframeApp/App/AppState+Verify.swift#L162-L167)
- **Trigger & Trace:**
  1. User runs Verify on an organized folder containing `.organize_logs/audit_receipt_*.json` and at least one file whose bytes differ from its Organize receipt.
  2. Before clicking **Start Tracking**, the folder is renamed/moved (`AppState.startVerifyTracking` does not call `restoreVerifyFolder()`, leaving stale `verifyStore.libraryURL`), the external volume disconnects, or `lstat(.organize_logs)` returns `EACCES`/`EPERM`/`EIO`.
  3. `SwiftGuardianVerifyEngine.startTracking` never checks `Self.isDirectory(libraryURL)` (unlike `verify()`).
  4. `GuardianVerifyReceiptReader.loadCompletedOrganizeReceipts` treats **every** `lstat != 0` failure as absent `.organize_logs` (`Result(receipts: [], skippedCount: 0)`), not just `ENOENT`.
  5. `startTracking` sees `skippedCount == 0` and empty provenance, and calls `updater.accept(...)` on all scanned files.
- **Impact:** Corrupted or modified organized photos are permanently recorded as `.trusted` (`userAccepted`) instead of `changedPendingReview`, masking silent corruption on all future checks.
- **Suggested Fix:** Check `Self.isDirectory(libraryURL)` in `startTracking`, and treat any `lstat` error other than `ENOENT` (or `ENOTDIR` when root exists) as unreadable (`skippedCount += 1` / refusal).

### CF-06 — Read-only (`0444`/`0400`) source photos/videos fail `fsyncFile` (`EACCES`) and abort Organize runs after 5 files
- **Invariant:** INV-02, INV-11 | **Status:** Net-New
- **Location:** [TransferExecutor.swift](../../../ui/Sources/ChronoframeCore/TransferExecutor.swift#L68-L95), [TransferExecutor.swift](../../../ui/Sources/ChronoframeCore/TransferExecutor.swift#L982-L996), [TransferExecutor.swift](../../../ui/Sources/ChronoframeCore/TransferExecutor.swift#L1171-L1233)
- **Trigger & Trace:**
  1. Source contains read-only media (`0444`/`0400`, common on SD cards, locked camera cards, and read-only archives).
  2. `prepareAtomicCopy` calls `copyFileContents` (`clonefile` + `COPYFILE_STAT`, `copyfile(COPYFILE_ALL)`, or remote `COPYFILE_DATA` + `COPYFILE_STAT`), copying the read-only mode onto `temporaryDestinationPath`.
  3. Line 989 calls `fsyncFile(atPath: temporaryDestinationPath)`, which calls `open(path, ... O_RDWR)` (line 1200). Opening a `0444`/`0400` file `O_RDWR` as a non-root user fails with `EACCES`.
  4. `EACCES` is in `RetryPolicy.nonRetryableErrnos`, so each read-only file fails immediately; 5 consecutive files trip `FailureThresholds` (INV-11) and abort the run.
- **Impact:** Organizing SD cards or read-only photo archives fails on every read-only file and aborts after 5 files.
- **Suggested Fix:** Open with `O_RDONLY` in `fsyncFile` (macOS `fcntl(fd, F_FULLFSYNC)` and `fsync` work on `O_RDONLY` descriptors — verify on SMB too) or run `fsyncFile` before applying `COPYFILE_STAT` / ensure user-write bit on temp file until after flush.

---

## Tier 1 — P1: Shipping Recovery, Locking, Planning, Dedupe & Sandbox Bugs

### A. Data Integrity, Recovery, Locking & CLI Safety

#### CF-07 — Deduplicate crash recovery deletes `.spool` journal even if `durablyWrite` fails
- **Invariant:** INV-09, INV-20 | **Status:** Net-New
- **Location:** [MutationRecoveryCoordinator.swift](../../../ui/Sources/ChronoframeCore/MutationRecoveryCoordinator.swift#L337-L342)
- **Detail:** `recoverDedupeReceipt` writes `try? ReceiptDurability.durablyWrite(data: encoded, to: receiptURL)` and then unconditionally removes `spoolURL` when `state == nil`. If `durablyWrite` fails (`ENOSPC`, NAS `ENOTSUP` per CF-10), the receipt stays `PENDING` with `trashURL == nil` while the only record of Trash locations is deleted, stranding trashed photos.

#### CF-08 — Crashed Organize runs cannot be reverted from History/CLI until another Organize transfer starts
- **Invariant:** INV-09, INV-30 | **Status:** Net-New
- **Location:** [MutationRecoveryCoordinator.swift](../../../ui/Sources/ChronoframeCore/MutationRecoveryCoordinator.swift#L63-L102), [TransferExecutor.swift](../../../ui/Sources/ChronoframeCore/TransferExecutor.swift#L340-L376)
- **Detail:** `MutationRecoveryCoordinator.recover(destinationRoot:)` consolidates dedupe receipts, reorganize receipts, and `CopyJobs`, but **never calls `TransferExecutor().recoverInterruptedRuns(at:)`** (only `SwiftOrganizerEngine.makeTransferStream` calls it). Opening History or running `chronoframe --revert` on a crashed Organize receipt reads `"transfers": []` ("Nothing to revert"). Separately, lines 71–75 return an empty clean report on any `contentsOfDirectory` failure on `.organize_logs` (including `EACCES`), skipping `recoverTransferJobs` and hiding access errors.

#### CF-09 — `ReorganizeExecutor.revert` trusts `receipt.destinationRoot` with no caller/inferred destination boundary
- **Invariant:** INV-08, INV-28 | **Status:** Net-New
- **Location:** [ReorganizeExecutor.swift](../../../ui/Sources/ChronoframeCore/ReorganizeExecutor.swift#L568-L604), [RunSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift#L401-L485)
- **Detail:** Unlike `RevertExecutor.revert` and `DeduplicateExecutor.revert`, `ReorganizeExecutor.revert` takes no `destinationBoundary` and validates containment and `remotePolicyProvider` solely against `receipt.destinationRoot` decoded from the user-writable `.organize_logs/` JSON. `RunSessionStore.requestReorganizeRevert` checks and locks `destinationRoot` but never passes or compares it against `receipt.destinationRoot`.

#### CF-10 — `ReceiptDurability.durablyWrite` has no `fsync` fallback on NAS shares without `F_FULLFSYNC`; two receipt writers ignore `F_FULLFSYNC` errors
- **Invariant:** INV-02, INV-28 | **Status:** Net-New
- **Location:** [ReceiptDurability.swift](../../../ui/Sources/ChronoframeCore/ReceiptDurability.swift#L13-L56), [TransferExecutor.swift](../../../ui/Sources/ChronoframeCore/TransferExecutor.swift#L1643), [DestinationMetadataFile.swift](../../../ui/Sources/ChronoframeCore/DestinationMetadataFile.swift#L156)
- **Detail:** `durablyWrite` throws unconditionally when `fcntl(fd, F_FULLFSYNC) != 0` with no remote `ENOTSUP`/`EINVAL`/`ENOTTY` → `fsync` fallback (breaking Organize/Reorganize/Deduplicate/Recovery on such NAS shares) and keeps `handle` open across `Darwin.rename` (risking SMB `EBUSY`/`.smbdelete*`). Conversely, `StreamingAuditReceiptWriter.finish` and `DestinationMetadataFile.replaceFile` discard `fcntl(..., F_FULLFSYNC)` return values (`_ = fcntl(...)`), silently ignoring local I/O flush failures.

#### CF-11 — Cancelling an active Deduplicate commit immediately releases `DestinationOperationLock` and `securityScope`
- **Invariant:** INV-19; Sandbox cancellation (`AGENTS.md:146`) | **Status:** Net-New
- **Location:** [DeduplicateSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/DeduplicateSessionStore.swift#L628-L637), [DeduplicateEngine.swift](../../../ui/Sources/ChronoframeAppCore/Services/DeduplicateEngine.swift#L131-L137)
- **Detail:** `DeduplicateSessionStore.cancel()` synchronously calls `engine.cancelCurrentScan()` (which immediately calls `activeLease?.release()`), closes `securityScope`, and sets `status = .idle` before `DeduplicateExecutor.commit`'s detached task finishes its in-flight Trash move / unit rollback and writes the `ABORTED` receipt.

#### CF-12 — Aborted Deduplicate receipts retain unprocessed items and rolled-back unit partners
- **Invariant:** INV-09, INV-20 | **Status:** Net-New
- **Location:** [DeduplicateExecutor.swift](../../../ui/Sources/ChronoframeCore/DeduplicateExecutor.swift#L162-L283), [DeduplicateExecutor.swift](../../../ui/Sources/ChronoframeCore/DeduplicateExecutor.swift#L605-L654), [DeduplicateExecutor.swift](../../../ui/Sources/ChronoframeCore/DeduplicateExecutor.swift#L1096-L1177)
- **Detail:** On cancellation or journal error mid-loop, remaining unprocessed items never enter `staleIndices`, so they stay in `finalItems` of the `ABORTED` receipt (and `consolidatePendingReceipt`), causing Revert to report failures for untouched files. Additionally, unit rollback out of Trash writes no `.restored` spool entry, so `loadSpoolRecords` reports rolled-back files as `.trashed` in recovery and `TrialLedgerReconciler` (overcharging trial allowance).

#### CF-13 — "Start Fresh" swallows queue-clear errors and executes leftover `PENDING` `CopyJobs` without confirmation or trial auth
- **Invariant:** INV-09 | **Status:** Net-New
- **Location:** [RunSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift#L541-L548) & [RunSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift#L642-L652), [OrganizerDatabase.swift](../../../ui/Sources/ChronoframeCore/OrganizerDatabase.swift#L824-L830)
- **Detail:** `RunSessionStore.clearAllJobs` catches and ignores errors from `DestinationRecovery.settleAndDiscardQueue`, then starts a fresh run. Because `enumerateQueuedJobBatches` selects `WHERE status = 'PENDING'` with no `run_id` filter, any leftover rows execute unconfirmed and unmetered under the new run's receipt.

#### CF-14 — CLI `--rebuild-cache` clears `.organize_cache.db` before acquiring lock or checking source/destination overlap
- **Invariant:** INV-19, INV-21 | **Status:** Net-New
- **Location:** [CLI.swift](../../../ui/Sources/ChronoframeCLIKit/CLI.swift#L397-L410) & [CLI.swift](../../../ui/Sources/ChronoframeCLIKit/CLI.swift#L594-L600)
- **Detail:** `clearHashCache` opens `.organize_cache.db` read-write and deletes `FileCache` rows *before* `engine.prepare` acquires `DestinationOperationLock` or checks `SourceDestinationDisjointness`.

#### CF-15 — CLI `withTaskCancellationHandler` releases `DestinationOperationLock` on Task cancellation without stopping engine workers
- **Invariant:** INV-19 | **Status:** Net-New
- **Location:** [CLI.swift](../../../ui/Sources/ChronoframeCLIKit/CLI.swift#L431-L436) & [CLI.swift](../../../ui/Sources/ChronoframeCLIKit/CLI.swift#L508-L513)
- **Detail:** Both `ChronoframeCLI.run` and `runRevert` call `lease.release()` inside `onCancel:` without calling `engine.cancelCurrentRun()` or waiting for detached engine workers to finish.

---

### B. Organize Planning, Deduplicate Review & Verify Correctness

#### CF-16 — Dragging a folder and a file inside it copies that photo *only* into `Duplicate/`, never the date folder
- **Invariant:** INV-30 | **Status:** Net-New
- **Location:** [DroppedItemStager.swift](../../../ui/Sources/ChronoframeAppCore/Services/DroppedItemStager.swift#L171-L182), [MediaDiscovery.swift](../../../ui/Sources/ChronoframeCore/MediaDiscovery.swift#L415-L456), [DryRunPlanner.swift](../../../ui/Sources/ChronoframeCore/DryRunPlanner.swift#L358-L421), [OrganizerDatabase.swift](../../../ui/Sources/ChronoframeCore/OrganizerDatabase.swift#L717-L730)
- **Detail:** Dropping `Trip/` and `Trip/IMG_1.jpg` (common in Finder expanded list view) causes `enumerateManifest` to yield `Trip/IMG_1.jpg` twice. `DryRunPlanner` emits a primary `PlannedTransfer` and a `Duplicate/` `PlannedTransfer` with the same `sourcePath`. `CopyJobs(src_path PRIMARY KEY)` `ON CONFLICT(src_path) DO UPDATE` overwrites the primary job with the `Duplicate/` job, so the photo lands only in `Duplicate/` and `RunAccounting` reports `notCopied = 1`.

#### CF-17 — Async `FileCacheCheckpointWriter` SQLite error during Preview hangs `RunSessionStore` in `.running` forever
- **Invariant:** None | **Status:** Net-New
- **Location:** [DryRunPlanner.swift](../../../ui/Sources/ChronoframeCore/DryRunPlanner.swift#L1451-L1473), [SwiftOrganizerEngine.swift](../../../ui/Sources/ChronoframeAppCore/Services/SwiftOrganizerEngine.swift#L568-L570), [RunSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift#L697-L704) & [RunSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift#L969-L977)
- **Detail:** In `DryRunPlanner.processFiles`, `if checkpoint?.hasError == true { throw CancellationError() }` aborts `withThrowingTaskGroup` before `try checkpoint?.finish()` can throw the real DB error. `makePreviewStream` catches `CancellationError` and finishes silently with no `.complete`; `RunSessionStore.finishCancelledStreamIfNeeded()` guards `isCancelling` (`false`), leaving the UI stuck in `.running` permanently.

#### CF-18 — Overlapping exact + near Deduplicate clusters approve the wrong cluster and overwrite decisions
- **Invariant:** Review-gated deletion | **Status:** Net-New
- **Location:** [DeduplicateSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/DeduplicateSessionStore.swift#L675-L693), [DeduplicateScanner.swift](../../../ui/Sources/ChronoframeCore/DeduplicateScanner.swift#L422-L426), [DeduplicationPlanner.swift](../../../ui/Sources/ChronoframeCore/DeduplicationPlanner.swift#L69-L127) & [DeduplicationPlanner.swift](../../../ui/Sources/ChronoframeCore/DeduplicationPlanner.swift#L347-L380), [ClusterDetailPane.swift](../../../ui/Sources/ChronoframeApp/Views/Deduplicate/ClusterDetailPane.swift#L614-L621)
- **Detail:** When file `A` belongs to both exact cluster `C1 = [A, B]` and near/burst cluster `C2 = [A, B, C]`, toggling `A` inside `C2` calls `setDecision(_:forPath:)` (no `clusterID`), which matches `clusters.first` (`C1`) and silently approves `C1` (queuing `B`'s pre-populated `.delete` for Trash without reviewing `C1`) while leaving `C2` unapproved. In `DeduplicationPlanner`, later clusters also unconditionally overwrite `effective[member.path]`.

#### CF-19 — Lowercase `.heic` Live Photos (paired with `.MOV`) are silently dropped from near-duplicate and burst clustering
- **Invariant:** None | **Status:** Net-New
- **Location:** [DuplicateClusterer.swift](../../../ui/Sources/ChronoframeCore/DuplicateClusterer.swift#L24-L27), [DeduplicateScanner.swift](../../../ui/Sources/ChronoframeCore/DeduplicateScanner.swift#L131-L135) & [DeduplicateScanner.swift](../../../ui/Sources/ChronoframeCore/DeduplicateScanner.swift#L379)
- **Detail:** Live Photo `.MOV` partners are excluded from `candidates`, yet `DuplicateClusterer.cluster` filters primaries by `candidate.path < partner`. Whenever `heicPath > movPath` (e.g., `IMG_1.heic` vs `IMG_1.MOV` since ASCII `'h' > 'M'`, or `IMG_1_2.HEIC` vs `IMG_1.MOV`), neither half enters `primaries`.

#### CF-20 — `BoundedLivePhotoMetadataLoader` leaks timed-out tasks in `active`, disabling Live Photo pairing for remaining and future scans
- **Invariant:** None | **Status:** Net-New
- **Location:** [LivePhotoMetadataLoader.swift](../../../ui/Sources/ChronoframeCore/LivePhotoMetadataLoader.swift#L105-L112) & [LivePhotoMetadataLoader.swift](../../../ui/Sources/ChronoframeCore/LivePhotoMetadataLoader.swift#L174-L219)
- **Detail:** Timed-out AVFoundation loads remain in `active`, so `active.count < workerCount` trips `.circuitOpen` for healthy `.mov` files after even 1–3 timeouts (below threshold 4). On subsequent scans of the singleton `DeduplicateScanner`, `if active.isEmpty` is `false`, so `circuitOpen` stays permanently tripped until restart or cancellation.

#### CF-21 — `DeduplicateFolderRulesFileStore.load` returns `.none` instead of `.unreadable` when root identity lookup fails
- **Invariant:** INV-35 (fail closed) | **Status:** Net-New
- **Location:** [DeduplicateFolderRulesStore.swift](../../../ui/Sources/ChronoframeAppCore/Services/DeduplicateFolderRulesStore.swift#L47-L76), [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L1071-L1093)
- **Detail:** Identity-keyed rules (`id-<sha256>.json`) delete the legacy path-keyed file on save. When `folderIdentityKey(for:)` returns `nil` (unmounted volume, `EACCES`, closed scope), `load` falls back to the deleted legacy file and returns `.none` instead of `.unreadable`, clearing active protection and `protectionBlock` in `DeduplicateSessionStore`.

#### CF-22 — Verify misclassifies iCloud-evicted (`.cloudDataless`) and attribute-unreadable tracked files as `.missing`
- **Invariant:** INV-23, INV-33 (ambiguous readings never report `missing` or demote trust) | **Status:** Net-New (Shipping Verify)
- **Location:** [GuardianLibraryProbe.swift](../../../ui/Sources/ChronoframeCore/GuardianLibraryProbe.swift#L66-L70), [MediaDiscovery.swift](../../../ui/Sources/ChronoframeCore/MediaDiscovery.swift#L294-L313)
- **Detail:** `GuardianLibraryProbe` sets `partialScan = true` only via `onDirectoryIssue`. `MediaDiscovery` skips `.cloudDataless` and `.attributesUnreadable` children via `onExcluded` without invoking `onDirectoryIssue`. `partialScan` stays `false`, so `GuardianIntegrityClassifier` flags those tracked files as `.missing` and `scanUpserts` demotes them to `changedPendingReview`.

#### CF-23 — Camera-clock batch apply/undo wipes `date_conflict_accepted_source`, reopening dismissed Google Takeout conflicts
- **Invariant:** INV-36 | **Status:** Net-New
- **Location:** [OrganizerDatabase+ReviewOverrideBatches.swift](../../../ui/Sources/ChronoframeCore/OrganizerDatabase+ReviewOverrideBatches.swift#L71-L85), [OrganizerDatabase+ReviewOverrideBatches.swift](../../../ui/Sources/ChronoframeCore/OrganizerDatabase+ReviewOverrideBatches.swift#L145-L208) & [OrganizerDatabase+ReviewOverrideBatches.swift](../../../ui/Sources/ChronoframeCore/OrganizerDatabase+ReviewOverrideBatches.swift#L303-L322), [PreviewReviewModels.swift](../../../ui/Sources/ChronoframeCore/PreviewReviewModels.swift#L456-L463)
- **Detail:** `ReviewOverrideBatchItems` lacks `prior_conflict_accepted_source`, and both `applyReviewOverrideBatch` and `undoReviewOverrideBatch` run `REPLACE INTO ReviewOverrides` without `date_conflict_accepted_source` (setting it to `NULL`). Undoing a batch leaves `date_conflict_accepted = 1, source = NULL`, causing `keepsChosenDate` to return `false` for `.takeoutMetadata` and `true` for unrelated sources.

#### CF-24 — Organize destination under any ancestor named `"Duplicate"` resets sequence numbers to `_001` every run (and mis-links `-edited` variants)
- **Invariant:** None | **Status:** Net-New
- **Location:** [DryRunPlanner.swift](../../../ui/Sources/ChronoframeCore/DryRunPlanner.swift#L1581-L1609), [OrganizerDatabase.swift](../../../ui/Sources/ChronoframeCore/OrganizerDatabase.swift#L83-L110)
- **Detail:** `URL(fileURLWithPath: path).pathComponents.contains(namingRules.duplicateDirectoryName)` inspects the entire absolute path above `destinationRoot`, treating every destination file as a duplicate if any ancestor folder is named `Duplicate` (leaving `primaryByDate` empty and forcing `_collision_N` names). Also `pathsByIdentity[identity] = path` overwrites primary paths with `Duplicate/` paths, causing `EditedVariantDestinations.relink` to file `-edited` variants into `Duplicate/`.

---

### C. Sandbox, App State, Watched Sources, Photos Import & App Intents

#### CF-25 — `AppState.convenience init()` hardcodes `restoreBookmarksDuringBootstrap: false`, dropping multi-folder sources and launch scopes
- **Invariant:** Sandbox contract (`AGENTS.md:148`) | **Status:** Net-New
- **Location:** [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L252), [SetupCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/SetupCoordinator.swift#L51-L59) & [SetupCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/SetupCoordinator.swift#L565-L575)
- **Detail:** Production launches skip `restoreManualPaths` and `restoreSourceItems()`. Multi-folder source lists disappear or revert to an older `lastManualSourcePath` on relaunch, moved bookmarked folders are not refreshed, and `restoredPathAccess` stays `nil` (breaking sandboxed contact-sheet / health reads). Profile-mode launches also never call `restoreProfilePaths`.

#### CF-26 — Dedicated Deduplicate bookmark is wiped at sandboxed launch and closed before review previews load
- **Invariant:** Sandbox contract (`AGENTS.md:102, 148`) | **Status:** Net-New
- **Location:** [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L1189-L1223), [DeduplicateSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/DeduplicateSessionStore.swift#L579) & [DeduplicateSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/DeduplicateSessionStore.swift#L983)
- **Detail:** (1) `restoreDeduplicateDestinationBookmark()` calls `validateFolder(url)` without `url.startAccessingSecurityScopedResource()`, so sandbox validation fails and deletes the bookmark/path on launch. (2) `consume(.complete)` closes `securityScope` upon entering `.readyToReview`, before `DedupeThumbnailLoader`, full-res preview, and comparison overlays load images.

#### CF-27 — Choosing a new destination or source while a Profile is active silently runs against the old Profile's folders
- **Invariant:** None | **Status:** `selectSourceFolder` partially noted in `D-CLP-127` (`docs/plan/clear-path/DECISIONS.md:69`); `selectDestinationFolder` is **Net-New**
- **Location:** [SetupCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/SetupCoordinator.swift#L246-L272) & [SetupCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/SetupCoordinator.swift#L515-L540), [SetupStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/SetupStore.swift#L92-L104), [SwiftOrganizerEngine.swift](../../../ui/Sources/ChronoframeAppCore/Services/SwiftOrganizerEngine.swift#L457-L469)
- **Detail:** Both `selectDestinationFolder` and `selectSourceFolderNow` leave `setupStore.selectedProfileName` set when `usingProfile == true`. `SetupStore.makeConfiguration` passes `profileName`, and `SwiftOrganizerEngine.resolvedConfiguration` overwrites the newly chosen paths back to the saved profile's folders.

#### CF-28 — "Reorganize Destination Now" targets `historyStore.destinationRoot` (e.g. dedicated Deduplicate folder) instead of Organize destination
- **Invariant:** None | **Status:** Net-New
- **Location:** [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L973-L984) & [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L1374-L1393), [SettingsView.swift](../../../ui/Sources/ChronoframeApp/Views/SettingsView.swift#L120-L146)
- **Detail:** After clicking "Open Run History" from a dedicated Deduplicate folder, `historyStore.destinationRoot` holds that Deduplicate folder. `reorganizeDestination` prefers `historyStore.destinationRoot` over `setupStore.destinationPath` (opposite of `refreshLibraryHealth`), and Settings' confirmation dialog does not show which folder will be reorganized.

#### CF-29 — `PreviewReviewStore` never clears `undoManager` on reset/load; `⌘Z` writes Destination A's overrides into Destination B's DB
- **Invariant:** INV-36 | **Status:** Net-New
- **Location:** [PreviewReviewStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/PreviewReviewStore.swift#L147-L222), [PreviewReviewStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/PreviewReviewStore.swift#L383-L434) & [PreviewReviewStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/PreviewReviewStore.swift#L760-L790)
- **Detail:** Switching destinations and running a new preview leaves prior row-edit and batch-clock undo registrations on `undoManager`. Pressing `⌘Z` executes `persistOverrideInBackground` using the *new* `self.destinationRoot` (writing Destination A's override into Destination B's `.organize_cache.db`), or mutates Destination A's DB in the background from another workspace.

#### CF-30 — Stale preview execution via async `isStale` race, uninvalidated Setup/Settings changes, and `⌘↩` menu command
- **Invariant:** INV-36 | **Status:** Layout-change staleness tracked in `docs/plan/first-run-experience/DECISIONS.md:43`; async `isStale` race & `⌘↩` bypass are **Net-New**
- **Location:** [PreviewReviewStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/PreviewReviewStore.swift#L296-L357) & [PreviewReviewStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/PreviewReviewStore.swift#L603-L723), [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L606-L616), [AppCommands.swift](../../../ui/Sources/ChronoframeApp/App/AppCommands.swift#L67-L71) & [AppCommands.swift](../../../ui/Sources/ChronoframeApp/App/AppCommands.swift#L126-L128)
- **Detail:** (1) `saveOverride`, `keepCurrentDate`, `performUndo`, `applyBatch`, and `redoBatch` set `isStale = true` only *after* detached SQLite writes complete, so clicking Start Copying mid-write passes `if previewReviewStore.isStale` and races `.organize_cache.db`. (2) Changing layout/settings/source/destination leaves `.dryRunFinished` active. (3) `AppCommands` `⌘↩` omits `status == .dryRunFinished` gating, allowing transfer launch directly from Setup without previewing.

#### CF-31 — Adding or dropping folders during a staged multi-folder run deletes the active staging directory mid-run
- **Invariant:** None | **Status:** Net-New
- **Location:** [SetupCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/SetupCoordinator.swift#L312-L393), [SetupSectionViews.swift](../../../ui/Sources/ChronoframeApp/Views/Setup/SetupSectionViews.swift#L284-L312), [SetupView.swift](../../../ui/Sources/ChronoframeApp/Views/Setup/SetupView.swift#L239-L242), [AppCommands.swift](../../../ui/Sources/ChronoframeApp/App/AppCommands.swift#L37-L40)
- **Detail:** `Add Folders…`, drag-and-drop handlers, and `⌘O` remain enabled while `runSessionStore.isRunning`. `applySourceItems` immediately deletes `previousStagingDirectory` (`.chronoframe_drop_manifest.json`) while the running engine is reading it.

#### CF-32 — Watched Sources miss newly arrived files indefinitely (`settlingWindow` 5s > `debounce` 3s with no follow-up timer)
- **Invariant:** Watched Sources freshness contract (`AGENTS.md:106-111`) | **Status:** Net-New
- **Location:** [WatchedSourceFreshness.swift](../../../ui/Sources/ChronoframeCore/WatchedSourceFreshness.swift#L67) & [WatchedSourceFreshness.swift](../../../ui/Sources/ChronoframeCore/WatchedSourceFreshness.swift#L151-L158), [WatchedScanScheduler.swift](../../../ui/Sources/ChronoframeAppCore/Services/WatchedScanScheduler.swift#L23), [SourceWatchCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/SourceWatchCoordinator.swift#L399-L565)
- **Detail:** `FileSystemMonitor` uses `NoDefer`; `applyIncrementalCheck` runs immediately (0s) and `scheduleScan` runs after 3s — both before `defaultSettlingWindow` (5s) expires. `recomputeEstimate` drops the unsettled files and schedules no timer for when the 5s window elapses, leaving `pendingEstimate == 0` indefinitely until unrelated FS events or manual refresh.

#### CF-33 — Photos Import deletes staged originals when destination disconnects or security scope closes before cleanup check
- **Invariant:** Photos Import resume contract | **Status:** Net-New
- **Location:** [PhotosImportStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/PhotosImportStore.swift#L435-L482), [RunSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift#L953-L961) & [RunSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift#L1309-L1315), [RunCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/RunCoordinator.swift#L85-L113)
- **Detail:** `cleanupStaging(for:)` checks `if reference != .referenced`, deleting staging on **`.undetermined`** (unlike `isStillNeededByUnfinishedCopy`, which retains `.ready` staging on `.undetermined`). Drive disconnects or `handleFailure`/`consume(.complete)` closing `securityScope` before `completionCancellable`'s `Task` runs cause `reference` to return `.undetermined`, destroying staged files and breaking Resume Transfer.

#### CF-34 — Moved or renamed Watched Folder gets stuck `.unavailable` despite a resolving bookmark
- **Invariant:** None | **Status:** Net-New
- **Location:** [SourceWatchCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/SourceWatchCoordinator.swift#L291-L342), [SourceWatchCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/SourceWatchCoordinator.swift#L465-L487) & [SourceWatchCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/SourceWatchCoordinator.swift#L824)
- **Detail:** `activate(sourceID:)` resolves the bookmark to `resolved.url.path` and starts `FileSystemMonitor` there, but never updates `state.source.path` or `repository`. The immediate `performScan` scans the old `state.source.path`, fails, and flips the source to `.unavailable` (or scans a different folder if a new one is created at the old path).

#### CF-35 — `OrganizeFolderIntent` returns success instead of throwing when free trial allowance is refused
- **Invariant:** Trial / App Intent refusal contract | **Status:** Net-New
- **Location:** [OrganizeFolderIntent.swift](../../../ui/Sources/ChronoframeApp/AppIntents/OrganizeFolderIntent.swift#L170-L210), [RunSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift#L1205-L1232)
- **Detail:** `handleRefusal` sets `status = .idle` (not `.failed`), while `OrganizeFolderIntent.perform()` only checks `session.lastRefusal` inside `case .failed:`. Shortcuts/automations hit `default:` and succeed with `"Organize run ended with status: idle"` having copied 0 files.

---

## Tier 2 — P2: Shipping Edge Cases & Reliability Bugs

| ID | Area | Location | Bug & Impact | Backlog Status |
| --- | --- | --- | --- | --- |
| **CF-36** | History UI | [RunHistoryView.swift](../../../ui/Sources/ChronoframeApp/Views/RunHistoryView.swift#L1155-L1158) | `ReceiptDetailSheet` `"Undo…"` immediately invokes `appState.revertHistoryEntry(entry)` with zero confirmation dialog (unlike every other Undo button). | Net-New |
| **CF-37** | Sandbox | [HistoryStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/HistoryStore.swift#L159-L224), [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L1237-L1246) | `HistoryStore.remove`, `removeAll`, `removeTransferredSource`, and `AppState.refreshLibraryHealth()` access the destination without acquiring a security scope. | Net-New |
| **CF-38** | Sandbox | [FolderAccessService.swift](../../../ui/Sources/ChronoframeAppCore/Services/FolderAccessService.swift#L191-L239) | `initialPanelDirectoryURL` and `isProtectedMediaLibraryPath` use `FileManager.default.homeDirectoryForCurrentUser` (the sandbox container) instead of `realHomeDirectoryURL()`, failing to guard `~/Music`/`~/Movies` and opening panels inside the container. | Net-New |
| **CF-39** | Planning | [PlanningPathBuilder.swift](../../../ui/Sources/ChronoframeCore/PlanningPathBuilder.swift#L85-L88), [DryRunPlanner.swift](../../../ui/Sources/ChronoframeCore/DryRunPlanner.swift#L444) | `formatSequence` passes 64-bit `Int` to `%0\(width)d` (32-bit `CInt`), truncating/wrapping sequences `> Int32.max` (e.g. timestamp suffixes) to negative/colliding numbers; `existingMaxSequence + 1` traps on `Int.max`. | Net-New |
| **CF-40** | Planning | [PlanningPathBuilder.swift](../../../ui/Sources/ChronoframeCore/PlanningPathBuilder.swift#L126-L140) | `sanitizedEventName` allows `".."` / `"."`, letting `.yyyyMonEvent` escape `Unknown_Date/` or `YYYY/Mon/` up one directory. | Net-New |
| **CF-41** | CLI | [CLI.swift](../../../ui/Sources/ChronoframeCLIKit/CLI.swift#L262-L282) & [CLI.swift](../../../ui/Sources/ChronoframeCLIKit/CLI.swift#L617-L630) | `chronoframe --revert <r> --dest ""` passes validation and resolves `""` to CWD as the INV-08 revert boundary and lock root. | Net-New |
| **CF-42** | Dedupe Keeper | [DuplicateClusterer.swift](../../../ui/Sources/ChronoframeCore/DuplicateClusterer.swift#L198-L237), [DeduplicateScanner.swift](../../../ui/Sources/ChronoframeCore/DeduplicateScanner.swift#L1199-L1207), [FaceExpressionAnalyzer.swift](../../../ui/Sources/ChronoframeCore/FaceExpressionAnalyzer.swift#L142-L160) | `isPreferredKeeper` ignores `folderPriority` for exact-duplicate photos (only uses it for videos); `regionSharpness` crops an unoriented `CGImage` using EXIF-oriented Vision face bounding boxes on rotated portraits. | Net-New |
| **CF-43** | Verify Probe | [GuardianLibraryProbe.swift](../../../ui/Sources/ChronoframeCore/GuardianLibraryProbe.swift#L63-L104) | Hard-link deduplication keys `firstByInode` on `st_ino` alone without `st_dev`; nested mount points with matching inodes reuse the first file's digest/outcome (INV-23). | Net-New |
| **CF-44** | Verify Scope | [AppState+Verify.swift](../../../ui/Sources/ChronoframeApp/App/AppState+Verify.swift#L79), [AppState+Verify.swift](../../../ui/Sources/ChronoframeApp/App/AppState+Verify.swift#L155-L196) | Calls `restoreVerifyFolder()` (`stat`/`volumeUUIDStringKey`) before acquiring `scopedAccess`, and `verifyFolderKey` falls back to ephemeral `device-\(st_dev)` on UUID-less volumes (baseline mismatch across remounts). | Net-New |
| **CF-45** | Dedupe UI | [ComparisonOverlayView.swift](../../../ui/Sources/ChronoframeApp/Views/Deduplicate/ComparisonOverlayView.swift#L268-L463) | `DifferenceComparisonView` uses `.task` without `id:` (shows previous cluster's diff image under new filenames in live inspector); Slider/Flicker lack `!Task.isCancelled` checks after `loadImage`. | Net-New |
| **CF-46** | Dedupe UI | [RapidTriageView.swift](../../../ui/Sources/ChronoframeApp/Views/Deduplicate/RapidTriageView.swift#L96-L105), [RapidTriageView.swift](../../../ui/Sources/ChronoframeApp/Views/Deduplicate/RapidTriageView.swift#L272-L386) | On the completion screen (`currentCluster == nil`), Space/Compare presents an empty modal sheet with no close button, and Left Arrow/Skip increments `currentIndex` past `count` (`progress > 1.0`). | Net-New |
| **CF-47** | App UI | [RootSplitView.swift](../../../ui/Sources/ChronoframeApp/Views/RootSplitView.swift#L39-L47), [AppCommands.swift](../../../ui/Sources/ChronoframeApp/App/AppCommands.swift#L75-L78), [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L840-L861) | Toolbar Stop and Organize → Stop call `cancelRun()`, which routes by active sidebar tab instead of `runCoordinator.cancelRun()`, so clicking Stop while viewing Deduplicate/Verify does not stop Organize. | Net-New |
| **CF-48** | Reorganize UI | [RunSessionStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/RunSessionStore.swift#L445-L515) | `requestReorganizeRevert` dispatches progress/issue callbacks via unstructured `Task { @MainActor }` without advancing `currentRunEpoch` on `.complete`, allowing late callbacks to overwrite finished UI title/progress/`errorCount`. | Net-New |
| **CF-49** | Trial Metering | [SwiftOrganizerEngine.swift](../../../ui/Sources/ChronoframeAppCore/Services/SwiftOrganizerEngine.swift#L702-L708) & [SwiftOrganizerEngine.swift](../../../ui/Sources/ChronoframeAppCore/Services/SwiftOrganizerEngine.swift#L963-L1040) | If `enqueuePlannedTransfers` or `executeQueuedJobs` throws after `authorizeTransfer`, no `releaseMeteredWork` runs; if the destination stays unreachable, the reserved allowance remains permanently charged. | Net-New |
| **CF-50** | Dates | [MediaDateResolver.swift](../../../ui/Sources/ChronoframeCore/MediaDateResolver.swift#L136-L139) | `DateClassification.isUnknown` uses `Calendar(identifier: .gregorian)` in `TimeZone.current` instead of UTC, filing valid `1900-01-01` UTC dates into `Unknown_Date` in negative-UTC timezones. | Net-New |
| **CF-51** | Edited Variants | [EditedVariantDestinations.swift](../../../ui/Sources/ChronoframeCore/EditedVariantDestinations.swift#L43-L46) & [EditedVariantDestinations.swift](../../../ui/Sources/ChronoframeCore/EditedVariantDestinations.swift#L84-L87), [DryRunPlanner.swift](../../../ui/Sources/ChronoframeCore/DryRunPlanner.swift#L1133-L1138) | Relinking `-edited` onto an `.alreadyInDestination` owner leaves `transfer.dateBucket` stale (mis-bucketing histogram/FreeMonthBatch); relinking onto a planned duplicate diverges `counts.duplicateCount` from `transfers`. | Net-New |
| **CF-52** | Transfer | [TransferExecutor.swift](../../../ui/Sources/ChronoframeCore/TransferExecutor.swift#L1074-L1099) | `collisionResolvedPath` uses `fileExists` (follows symlinks), so a dangling symlink at the destination path causes 10,000 retries of the same path and fails with `EEXIST` instead of advancing to `_collision_1`. | Net-New |
| **CF-53** | Temp Cleanup | [TransferExecutor.swift](../../../ui/Sources/ChronoframeCore/TransferExecutor.swift#L214-L216) | `chronoframeTmpPattern` fails to match orphaned `.supplemental-metadata.json.<UUID>.tmp` and `-edited.<ext>.<UUID>.tmp` temp files in date folders. | Net-New |
| **CF-54** | Staging / UI | [RunCoordinator.swift](../../../ui/Sources/ChronoframeApp/App/Coordinators/RunCoordinator.swift#L152-L168); [PreviewReviewPanel.swift](../../../ui/Sources/ChronoframeApp/Views/Run/PreviewReviewPanel.swift#L302-L307) | (a) `startPreview(photosImportContext:)` doesn't discard a prior unconsumed Photos staging dir (leaking GBs for the session); (b) `PreviewReviewRow.onChange` falls back to stale `eventName` instead of `""`, resurrecting an undone event name on next Save. | Net-New |

---

## Tier 3 — Feature-Gated / Dark Code (Unreachable in Release Today; Fix Before Enabling)

> [!NOTE]
> `GuardianCapability.isEnabled == false` ([GuardianCapability.swift:12](../../../ui/Sources/ChronoframeCore/GuardianCapability.swift#L12)) and `NASCapability.isEnabled == false` ([NASModels.swift:16](../../../ui/Sources/ChronoframeCore/NASModels.swift#L16)) in Release builds. None of these affect shipping users today, **but G-01..G-04 are P0/P1 blockers before enabling full Guardian Mirror/Restore**.

| ID | Gate | Location | Issue |
| --- | --- | --- | --- |
| **G-01** | `GuardianCapability` | [GuardianRestoreExecutor.swift](../../../ui/Sources/ChronoframeCore/GuardianRestoreExecutor.swift#L174-L382), [SwiftGuardianEngine.swift](../../../ui/Sources/ChronoframeAppCore/Services/SwiftGuardianEngine.swift#L135-L144) | `GuardianRestoreExecutor.recover(journalURL:libraryRoot:)` has **zero production callers**; `quarantineOriginal` moves primary out *before* journaling `.originalQuarantined` and *before* copy/verify succeeds; rollback errors are swallowed (`try?`); 1s quarantine timestamp collides; cancelled restore stamps receipt `.completed`; `hashIdentity(at: primaryURL)` follows symlinks (INV-25). |
| **G-02** | `GuardianCapability` | [AppState.swift](../../../ui/Sources/ChronoframeApp/App/AppState.swift#L1657-L1786), [GuardianRestorePlanner.swift](../../../ui/Sources/ChronoframeCore/GuardianRestorePlanner.swift#L13-L79) | Switching Organize destination without re-scanning in Guardian leaves Library A's report in `GuardianStore`; `GuardianRestorePlanner.plan` doesn't check `libraryReport.libraryRoot == libraryRoot`, allowing restore of Library A's files into Library B (INV-23/24/25). |
| **G-03** | `GuardianCapability` | [GuardianStore.swift](../../../ui/Sources/ChronoframeAppCore/Stores/GuardianStore.swift#L114-L362), [GuardianView.swift](../../../ui/Sources/ChronoframeApp/Views/Guardian/GuardianView.swift#L152-L157) | Accepting trust while a scan is in flight lets scan completion overwrite the newly `.trusted` rows back to `.unprotected`/`changedPendingReview` using the pre-accept manifest snapshot; `configure` lacks generation cancellation (INV-23). |
| **G-04** | `GuardianCapability` | [GuardianMirrorExecutor.swift](../../../ui/Sources/ChronoframeCore/GuardianMirrorExecutor.swift#L149-L271) | Quarantines divergent mirror file *before* `verifiedCopy` succeeds (stranding it if copy fails), stamps cancelled mirror `.completed`, uses non-atomic `removeItem`+`moveItem` for receipts, and lacks remote `fsync` fallback (INV-24). |
| **G-05** | `GuardianCapability` | [GuardianMultiRootLock.swift](../../../ui/Sources/ChronoframeCore/GuardianMultiRootLock.swift#L102-L114) | Calls local `DestinationOperationLock.acquire(lockFileURL:)` directly, bypassing the per-share Application Support lease on network volumes (INV-28). |
| **G-06** | `NASCapability` | [NASAssessmentScanner.swift](../../../ui/Sources/ChronoframeCore/NASAssessmentScanner.swift#L244-L294) | `isInside(path:root:)` is case-sensitive on APFS/SMB (unlike `NASPathContainment.isInside`), allowing differing-case custom `stateURL` inside the assessed root (INV-27; in-app `SwiftNASAssessmentEngine` hardcodes Application Support via `NASPaths`). |

---

## Adversarial Triage Notes (What Was Filtered or Downgraded)

- **Feature-gate separation:** Moved 6 Guardian/NAS findings out of shipping P0/P1 into Tier 3 after confirming `GuardianCapability.isEnabled == false` and `NASCapability.isEnabled == false` in Release builds, while keeping the 3 findings that hit **shipping Verify** (`GuardianVerifyCapability.isEnabled == true`: **CF-05**, **CF-22**, **CF-43**, **CF-44**) in the shipping tiers.
- **Deduplicated cross-section hits:** Merged `S1-04` + `S2-06` → **CF-23**, `S3-03` + `S8-04` → **CF-18**, and `S6-05` + `S7-06` → **CF-30**.
- **Downgraded / constrained claims:**
  - `S7-06` sub-claim 3 (`AppCommands` `⌘↩`): Confirmed it bypasses UI preview-required gating, but verified `AppState.startTransfer()` still enforces `if previewReviewStore.isStale` once `isStale` is set (kept under **CF-30** with exact scope).
  - `S1-03` (`formatSequence` `%d` 32-bit truncation): Downgraded P1 → P2 (**CF-39**) because triggering requires an existing destination file with a numeric sequence `> 2,147,483,647`.
  - `GuardianScheduler.shouldAutoMirror`: Dropped from main list because `GuardianMirrorPlanner` blocks `.modified`/`.missing`/`.dataless` per-file downstream AND the feature is disabled.
- **Backlog overlap:** Only **CF-02** (partially noted as `.XMP` spelling in `D-EPR-102`, without identifying the APFS shared-sidecar deletion), **CF-27** (`selectSourceFolder` noted in `D-CLP-127`, not `selectDestinationFolder`), and **CF-30** sub-part 2 (Settings/Setup layout staleness in `first-run-experience/DECISIONS.md`) had any prior mention in repo docs; **all other 51 shipping findings are net-new**.
