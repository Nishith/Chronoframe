# Batch camera-clock correction — contracts

Status: **plan written 2026-12-06; owner approved all decisions 2026-12-06; ready to run after PR #315 merges.** Nothing is built. Prefix `BCL`, branch `feature/batch-clock`, base `origin/main` after PR #315 (D-BCL-01). Card B6 in `docs/plan/next-half/README.md`; press addition "B6, the before and after is the screenshot" (accepted 2026-12-01).

Read `docs/plan/next-half/AGENT_RULES.md` first. Line numbers below were read on 2026-12-06 from the checkout at 58f4f350 (`feature/find-and-account`); none of the files named here is touched by that branch, so they should match `main` after #315. If a line moved, search for the quoted declaration. UI vocabulary follows `docs/plan/clear-path/CONTRACTS.md` C-01: "copy", "preview", "undo"; never "run", "revert" or "artifact". Internal identifiers keep their names.

Goal: a camera's clock was wrong for a trip. The customer selects photos (by folder, camera or date range inside the current preview), shifts every selected capture time by one offset or assigns one date, **sees old date, new date, old folder and new folder for every item**, applies, rebuilds the preview, and can undo exactly that batch. Original files and their metadata are never touched.

## Facts this design rests on (verified 2026-12-06)

- **`ReviewOverrides` cannot record which batch wrote a row (pre-plan check from `next-half/README.md`: it fails).** `OrganizerDatabase.initializeSchema` (`OrganizerDatabase.swift:277–287`) creates `identity, source_path, capture_date, event_name, updated_at, date_conflict_accepted`, primary key `(identity, source_path)`. `saveReviewOverride` (`:1031`) is `REPLACE INTO` with those six columns, so a later write silently replaces the earlier value and keeps nothing of it. A batch id cannot be inferred, and the prior value of a replaced row is lost. A schema change and a migration are therefore planned (C-01). `date_conflict_accepted` arrived the same way as migration 4 (`:341–344`), which is the pattern to copy.
- **Migrations run at open.** `OrganizerDatabase.init` calls `runPendingMigrations()` (`:171`, `:188`). `currentSchemaVersion` is `4` (`:310`); `migrations` is a dictionary keyed by target version (`:321`); `runPendingMigrations` (`:379`) applies the missing ones inside one `BEGIN IMMEDIATE` transaction and writes the version. `ALTER TABLE … ADD COLUMN` tolerates "duplicate column name" through `OrganizerDatabaseError.isDuplicateColumnName`. `prepare`, `execute`, `sqliteString` and `sqliteTransient` are internal (`:1213`, `:1223`, `:1246`, `:1253`), so an extension in another file of the same module can use them.
- **How overrides apply.** `DryRunPlanner.plan` (`:201`) and `planAsync` (`:601`) load every override once, match `(identity, source_path)` first and the identity alone only when exactly one override has that identity (`identityOnlyOverride`, `:1014`), then call `ResolvedMediaDate.applying` (`PreviewReviewModels.swift:95`). A row with a `captureDate` replaces the date with `source .userOverride`, `confidence .high` and **no bucket time-zone offset**, so the item buckets by its UTC day (`DateClassification.bucket`, `MediaDateResolver.swift:130`). A row with only `dateConflictAccepted` keeps the date and clears the warning.
- **The folder an item lands in** is `PlanningPathBuilder.buildDestinationPath` (`PlanningPathBuilder.swift:4`, `internal`) from the date bucket, `FolderStructure` (`YYYY/MM/DD`, `YYYY/MM`, `YYYY`, `YYYY/Mon/Event`, `Flat`; `EngineDomainModels.swift:325`), the accepted event name, the source root and, for an exact copy, the duplicate directory. The sequence number only affects the file name. The planner writes the full path back to the preview row at `DryRunPlanner.swift:491` (`item.plannedDestinationPath = transfer.destinationPath`). The engine uses `.chronoframeDefault` naming rules (`SwiftOrganizerEngine.swift:1418`).
- **Time-zone trap.** An EXIF date with an offset carries `bucketTimeZoneOffsetSeconds` so a `02:00 +05:00` shot files under its local day (`MediaDateResolver.swift:138–153`). The override drops it. A batch that shifts such an item by a few hours would move it to the wrong day folder unless the offset is carried (owner decision D-BCL-123; C-01, C-02).
- **No camera model exists in the code.** `grep` for `TIFFModel`, `Make` and `camera` finds nothing in Core except an unrelated word list. `PreviewReviewItem` (`PreviewReviewModels.swift:224`) has no such field. The Organize date path is `NativeMediaMetadataDateReader.photoMetadataResolvedDate` (`MediaDateResolver.swift:211`), which already holds the ImageIO properties dictionary and returns `PhotoMetadataDate { date, bucketTimeZoneOffsetSeconds }` (`:170`). The dedupe scanner has its own precomputed path (`DeduplicateScanner.swift:1098`) and is out of scope.
- **Preview rows are a JSONL file.** `.organize_logs/preview_review_*.jsonl`, one `PreviewReviewItem` per line, decoded by `PreviewReviewStore.decodeItems`. `PreviewReviewItem` is synthesized `Codable`, so a new optional field decodes as nil from older files.
- **The review panel shows 250 rows** (`PreviewReviewPanel.swift`, `store.filteredItems.prefix(250)`). A batch works on the whole preview, not on what is on screen.
- **Per-item edits** go through `PreviewReviewStore.saveOverride` (`PreviewReviewStore.swift:151`), serialized on `persistQueue` and written by a detached task that opens one `OrganizerDatabase` per write (`:386`). Opening two connections at once corrupts the heap (comment at `:56`), so a batch is one connection and one transaction on the same queue. Per-item undo is `applyRestore` (`:274`) → `persistOverrideInBackground` (`:289`), which rebuilds an override from the restored item and so would drop a carried offset (C-04).
- **Review gate.** `AppState.startTransfer` refuses while `previewReviewStore.isStale` (`AppState.swift:501`, message "Rebuild the preview before copying…"). Any batch sets `isStale`.
- **Pairs.** `DeduplicatePairDetector.detectPairResult(in:includeLivePhotos:movieMetadataLoader:)` (`DeduplicatePairDetector.swift:80`, public) finds RAW+JPEG by base name in one directory and Live Photo HEIC+MOV by content identifier, with an injectable `LivePhotoMetadataLoading`. Companions (`.xmp`, `.aae`) are not preview items; they follow their owner's destination, so they follow a batch for free.
- **Undo tests must stay synchronous.** `PreviewReviewUndoTests.swift` documents that creating an `UndoManager` inside an async XCTest method corrupts the task allocator; its tests drive the restore primitive directly. BCL tests do the same.

## C-01 Schema v5 and batch ledger — `OrganizerDatabase.swift`, new `OrganizerDatabase+ReviewOverrideBatches.swift`, `PreviewReviewModels.swift` (`ReviewOverride` only) (WP-01, safety-critical file)

Migration 5 (`currentSchemaVersion` 4 → 5), identical statements in `initializeSchema` for a fresh database and in `migrations[5]` for an existing one:

```sql
ALTER TABLE ReviewOverrides ADD COLUMN batch_id TEXT;            -- nil for every hand-made row
ALTER TABLE ReviewOverrides ADD COLUMN bucket_tz_offset INTEGER; -- nil = bucket by UTC day (today's behaviour)
CREATE TABLE IF NOT EXISTS ReviewOverrideBatches (
    batch_id TEXT PRIMARY KEY, created_at REAL NOT NULL, kind TEXT NOT NULL,   -- 'shift' | 'assignDay'
    detail TEXT NOT NULL,                                                      -- machine JSON of the correction, never shown raw
    item_count INTEGER NOT NULL, undone_at REAL);
CREATE TABLE IF NOT EXISTS ReviewOverrideBatchItems (
    batch_id TEXT NOT NULL, identity TEXT NOT NULL, source_path TEXT NOT NULL,
    written_capture_date REAL NOT NULL, written_bucket_tz_offset INTEGER,       -- what the batch wrote
    prior_capture_date REAL, prior_bucket_tz_offset INTEGER,                    -- what the row held before (all nil = no row)
    prior_conflict_accepted INTEGER NOT NULL DEFAULT 0, prior_batch_id TEXT,
    PRIMARY KEY (batch_id, identity, source_path));
```
The `ALTER`s tolerate `isDuplicateColumnName`, as migration 4 does. Existing rows keep both new columns nil, so every existing override behaves exactly as before. An older app opening a v5 file ignores the new columns (it names its columns) and its `REPLACE` leaves them nil, which only forfeits undo ownership for that row.

`ReviewOverride` gains `public var bucketTimeZoneOffsetSeconds: Int?` and `public var batchID: UUID?`, both last in the memberwise init, defaulted nil; the decoder uses `decodeIfPresent`. `loadReviewOverrides` and `loadReviewOverride` select and fill them. `saveReviewOverride` binds them (nil binds NULL), so **any hand edit through the existing path writes `batch_id` NULL and `bucket_tz_offset` NULL**, which is how "changed since the batch" is recognised. Its guard (`captureDate != nil || eventName != nil || dateConflictAccepted`) is unchanged.

```swift
public struct ReviewOverrideBatchEntry: Equatable, Sendable {
    public let identity: FileIdentity, sourcePath: String
    public let captureDate: Date, bucketTimeZoneOffsetSeconds: Int?
}
public struct ReviewOverrideBatchRecord: Equatable, Sendable, Identifiable {
    public let id: UUID, createdAt: Date, kind: String, detail: String, itemCount: Int, undoneAt: Date?
}
public struct ReviewOverrideBatchUndoResult: Equatable, Sendable {
    public let restored: Int      // rows whose date fields went back to their prior values
    public let removed: Int       // rows the batch created that held nothing else, now deleted
    public let keptBecauseChanged: Int   // rows left alone (C-01 rule 3)
}
extension OrganizerDatabase {
    public func applyReviewOverrideBatch(id: UUID, kind: String, detail: String, createdAt: Date,
                                         entries: [ReviewOverrideBatchEntry]) throws -> ReviewOverrideBatchRecord
    public func undoReviewOverrideBatch(id: UUID, undoneAt: Date) throws -> ReviewOverrideBatchUndoResult
    public func loadReviewOverrideBatches() throws -> [ReviewOverrideBatchRecord]   // not undone, newest first
    public func pruneReviewOverrideBatches(keepNewest: Int) throws                  // deletes older records and their items
}
```
The internal overload `applyReviewOverrideBatch(…, afterEntry: ((Int) throws -> Void)?)` exists only so tests can inject a failure (no public test hook).

**Apply (one `BEGIN IMMEDIATE` transaction, all or nothing).** For each entry: read the current row `(identity, source_path)` (if there is none and exactly one row has that identity, that row is the effective prior state, read before any write: D-BCL-138); insert the `ReviewOverrideBatchItems` row with written and prior values; `REPLACE` the override with `capture_date` = the entry's date, `bucket_tz_offset` = the entry's offset, `event_name` = the prior row's event name (kept), `date_conflict_accepted` = 0 (an entered date replaces a kept decision, as `saveOverride` does), `batch_id` = this batch, `updated_at` = `createdAt`. Then insert the `ReviewOverrideBatches` row. Any error → `ROLLBACK`, nothing changed, the error is rethrown. Entries are capped at 200,000 per batch.

**Undo (one transaction), for the batch with the given id.** The batch must exist and have `undone_at` NULL, else a `ReviewOverrideBatchError.notUndoable` (no SQLite text). For each batch item, read the current row `R`:
1. `R` absent → `keptBecauseChanged += 1`.
2. **Owned** when `R.batch_id` is this batch, or when `R.batch_id` is NULL and `|R.capture_date − written_capture_date| < 0.5 s` and `R.bucket_tz_offset` equals `written_bucket_tz_offset` (a row restored by per-item undo, or one whose event name was edited, keeps its date; D-BCL-101). Otherwise (another date, or another batch's id) → `keptBecauseChanged += 1`, row untouched.
3. Owned: set `capture_date`, `bucket_tz_offset`, `date_conflict_accepted` and `batch_id` back to the prior values; **keep the current `event_name`**. If the row then has no date, no event name and no accepted flag, delete it (`removed += 1`); otherwise `REPLACE` it (`restored += 1`).
Finally set `undone_at`. Prior values come from `ReviewOverrideBatchItems`, never from a guess. Undo never touches a row it does not own, and never changes a source file.

Retention: the engine of the store (C-04) calls `pruneReviewOverrideBatches(keepNewest: 20)` after each apply. A pruned batch's rows keep their `batch_id`, which then names nothing; harmless.

## C-02 Camera model and offset carriage — `MediaDateResolver.swift`, `PreviewReviewModels.swift`, `DryRunPlanner.swift` (WP-02)

- `PhotoMetadataDate` gains `public var cameraModel: String? = nil` (last init parameter, defaulted). `NativeMediaMetadataDateReader.photoMetadataResolvedDate` fills it from the properties dictionary it already holds: `kCGImagePropertyTIFFDictionary` → `kCGImagePropertyTIFFModel`, with `kCGImagePropertyTIFFMake`. Rule `CameraModelName.normalize(make:model:)` (new, `public enum` in `MediaDateResolver.swift`): trim and collapse whitespace; nil when the model is empty; the result is the model alone when it already starts with the make, or its first word is the make's first word (case-insensitive; chronoframe-planning#115), else `"<make> <model>"`; a make with no model is nil. Videos and filename or file-system dates have no camera model. The default `photoMetadataResolvedDate` wrapper (`:194`) leaves it nil.
- `ResolvedMediaDate` gains `public var cameraModel: String?` (last, defaulted nil, synthesized decoding). `MediaDateResolver.resolveResolvedDate` copies it from the metadata into the result in the branch that calls `metadataReader.photoMetadataResolvedDate` (`MediaDateResolver.swift` around `:408–420`); the precomputed-date branch above it (used by the dedupe scanner only) stays nil.
- `PreviewReviewItem` gains `public var cameraModel: String?` (last init parameter, defaulted nil). `DryRunPlanner` sets it from `resolvedDate.cameraModel` at each of its eight item constructions (`:233, :277, :306, :343` and the four async twins from `:639`). Nothing else in planning changes.
- `ResolvedMediaDate.applying(_:)` (`:95`): when the override has a `captureDate`, the result carries `bucketTimeZoneOffsetSeconds: override.bucketTimeZoneOffsetSeconds` (nil for every existing override, so today's behaviour is byte-identical). The `cameraModel` of the underlying date is kept. Nothing else in `applying` changes.
- Old `preview_review_*.jsonl` files and persisted `SourceDateHint` values decode with `cameraModel == nil`.

## C-03 Batch engine (pure) — `ui/Sources/ChronoframeCore/BatchClock.swift` (WP-03, new, Core)

```swift
public struct BatchClockContext: Equatable, Sendable {
    public var sourceRoot: String, destinationRoot: String
    public var folderStructure: FolderStructure, namingRules: PlannerNamingRules
    public init(sourceRoot:destinationRoot:folderStructure:namingRules: = .chronoframeDefault)
}
public enum BatchClockCorrection: Equatable, Codable, Sendable {
    case shift(seconds: Int)                       // |seconds| ≤ 315,576,000 (ten years); negative = earlier
    case assignDay(year: Int, month: Int, day: Int)
    public static let maxShiftSeconds = 315_576_000
    public var isValid: Bool { get }               // shift within bounds; assignDay is a real calendar day, year 1900…2100
    public var kind: String { get }                // "shift" | "assignDay" (the ledger value)
}
public struct BatchClockChoice: Equatable, Identifiable, Sendable { public let id: String; public let title: String; public let itemCount: Int }
public struct BatchClockSelection: Equatable, Sendable {
    public var folders: Set<String>                // absolute source folders; an item matches when its folder is, or is inside, one
    public var cameraModels: Set<String>           // BatchClockSelection.unknownCamera ("") selects items with no model
    public var firstDay: String?, lastDay: String? // "yyyy-MM-dd", inclusive, compared with the item's current date bucket
    public static let unknownCamera = ""
    public var isEmpty: Bool { get }               // empty selection = every eligible item in the preview (D-BCL-102)
}
public enum BatchClockSkipReason: String, Equatable, Sendable { case alreadyInLibrary, unreadable, noDate, outOfRange, identicalCopyBlocks }   // identicalCopyBlocks added by D-BCL-139
public enum BatchClockRowOutcome: Equatable, Sendable { case changes, unchanged, skipped(BatchClockSkipReason) }
public struct BatchClockPreviewRow: Equatable, Identifiable, Sendable {
    public var id: String { sourcePath }
    public let sourcePath: String, fileName: String
    public let pairedWith: String?                 // source path of the selected item this one travels with; nil when selected directly
    public let status: PreviewReviewStatus, identity: FileIdentity?
    public let oldDate: Date?, newDate: Date?, bucketTimeZoneOffsetSeconds: Int?   // the offset that applies to both dates
    public let oldDayBucket: String?, newDayBucket: String?                          // "yyyy-MM-dd" or the unknown-date name
    public let oldFolder: String?, newFolder: String?                                // absolute destination folders
    public let outcome: BatchClockRowOutcome
    public var movesToAnotherFolder: Bool { get }
}
public struct BatchClockPreview: Equatable, Sendable {
    public let rows: [BatchClockPreviewRow]        // every selected item AND every partner, skipped ones included, in source-path order
    public let entries: [ReviewOverrideBatchEntry] // one per row whose outcome is .changes
    public var selectedCount: Int, partnerCount: Int, changeCount: Int, movingCount: Int, skippedCount: Int
    public func skippedCount(_ reason: BatchClockSkipReason) -> Int
}
public enum BatchClockPlanner {
    public static func choices(forFoldersIn items: [PreviewReviewItem], sourceRoot: String, chosenFolders: [String] = []) -> [BatchClockChoice]  // every directory that holds items or is an ancestor of one, below the root, with the count of items beneath it, sorted by path; with chosenFolders (a staged source) each chosen folder and its subfolders instead, titled from the folder's name
    public static func choices(forCamerasIn items: [PreviewReviewItem]) -> [BatchClockChoice]                      // by count desc then name; the unknown-camera choice (id "") is last and has an empty title, the App maps it to `BatchClockCopy.unknownCamera` (D-BCL-140)
    public static func preview(items: [PreviewReviewItem], selection: BatchClockSelection, correction: BatchClockCorrection,
                               partners: [String: [String]], context: BatchClockContext) -> BatchClockPreview     // pure, deterministic
    public static func destinationFolder(sourcePath: String, date: Date?, bucketTimeZoneOffsetSeconds: Int?,
                                         isExactCopy: Bool, eventName: String?, context: BatchClockContext) -> String
}
public enum BatchClockUnits {
    /// path → paths that travel with it (RAW+JPEG by base name in one folder; Live Photo HEIC+MOV by content identifier), both directions.
    public static func partners(for sourcePaths: [String], includeLivePhotos: Bool = true,
                                movieMetadataLoader: any LivePhotoMetadataLoading = BoundedLivePhotoMetadataLoader()) async -> [String: [String]]
}
```

Rules, in this order (INV-BCL-A: the preview is what the planner will do):

1. **Eligible** preview items: `status` is `.ready` or `.duplicate` and `identityRawValue` parses to a `FileIdentity`. `.alreadyInDestination` rows are listed as skipped `alreadyInLibrary` (the file already has its place; a date change would not move it). `.hashError` or no identity: skipped `unreadable`. Skipped rows are still listed so the sheet is complete.
2. **Selection.** The three kinds combine with AND; inside one kind a match is OR. An empty selection selects every item. A folder matches by path prefix on a `/` boundary under `sourceRoot` (under a chosen folder for a staged source, `BatchClockContext.sourceFolders`). The day range compares `DateClassification.bucket(for: item.resolvedDate, timeZoneOffsetSeconds: item.bucketTimeZoneOffsetSeconds, namingRules:)` strings, so what is selected is exactly what the folders show. Items with no date never match a day range.
3. **Partners.** For each directly selected eligible item, every path in `partners[path]` that is also a preview item joins the batch with `pairedWith` set, whether or not the selection would have matched it (units move together; D-BCL-103). Partners are then eligible or skipped by rule 1. **3a (D-BCL-137, D-BCL-139) Identical copies.** Because `DryRunPlanner.identityOnlyOverride` gives a lone override to every file with the same identity, every other preview item with the same `identityRawValue` as a directly selected eligible item or as a partner joins the batch with `pairedWith` set (one level; identity groups are closed). A twin's own RAW or Live Photo partner is not pulled in (the preview still lists exactly what changes). If, after rules 4 to 5, an identity group has at least one `.changes` member and at least one member that is not `.changes` (unchanged, `noDate`, `outOfRange`, or not eligible), the planner would give the unwritten members the written row's date, so the whole group is skipped: no entry is written for it and each of its listed rows is `skipped(.identicalCopyBlocks)`. A group whose members are all `.unchanged` is just `.unchanged`. A partner that is not a preview item is ignored. A path is never listed twice; a directly selected item wins over a partner entry.
4. **New date.** `.shift(seconds)`: `newDate = oldDate + seconds`; an item with no old date is skipped `noDate`. `.assignDay(y, m, d)`: in the calendar of `TimeZone(secondsFromGMT: item offset ?? 0)`, take the item's old time of day (12:00:00 when there is no old date), set the year, month and day, and make the instant; the offset stays. A `newDate` whose year is outside 1900…2100 is skipped `outOfRange`. `newDate == oldDate` is `unchanged` (listed, not written).
5. **Offset.** The row's `bucketTimeZoneOffsetSeconds` is the item's own and is written with the override; for an item that had none it is nil.
6. **Folders.** `oldFolder` and `newFolder` both come from `destinationFolder`, which calls `PlanningPathBuilder.buildDestinationPath` with sequence 1 and returns its parent directory: bucket from `DateClassification.bucket(for:timeZoneOffsetSeconds:namingRules:)`, `isExactCopy` (`status == .duplicate`) adds the duplicate directory, `eventName` is `item.acceptedEventName`. A nil date gives the unknown-date folder. The sheet never reads `plannedDestinationPath` for either column, so both columns come from one function; the planner-parity test (A-BCL-12) proves that function equals the planner's.
7. `movesToAnotherFolder` is `oldFolder != newFolder` and is false for skipped rows. The preview does not claim file names: the sequence number is set when the preview is rebuilt (D-BCL-107).

`BatchClockUnits.partners` reads Live Photo content identifiers only from the folders of the given paths, off-main, through the existing bounded loader; it opens source files read-only (INV-01).

## C-04 Store — `ChronoframeAppCore/Stores/PreviewReviewStore.swift` (WP-04)

```swift
public struct BatchClockApplyResult: Equatable, Sendable { public let batch: ReviewOverrideBatchRecord; public let applied: Int }
// on PreviewReviewStore:
@Published public private(set) var lastBatch: ReviewOverrideBatchRecord?     // newest batch not undone, for this destination
@Published public private(set) var batchMessage: String?                     // plain, CoreL10n, never SQLite text
public func refreshLastBatch() async                                         // reads the ledger; called after load(…) and after apply/undo
public func applyBatch(_ preview: BatchClockPreview, correction: BatchClockCorrection) async -> BatchClockApplyResult?
public func undoLastBatch() async -> ReviewOverrideBatchUndoResult?
func completeApply(_ result: BatchClockApplyResult, snapshots: [String: PreviewReviewItem], rows: [BatchClockPreviewRow])   // internal, synchronous: local items, isStale, UndoManager step
func performUndo(of batch: ReviewOverrideBatchRecord) -> Void                // internal, synchronous in-memory part + enqueued write
```
- `applyBatch` returns nil with a plain `batchMessage` and **changes nothing** when there is no destination, no entries, an invalid correction, or the transaction fails. It writes through the same `persistQueue` as `saveOverride`, on one connection, in one `applyReviewOverrideBatch` call, scope opened with `makeDestinationScope` like `persistOverride`. Then it prunes to 20 and refreshes `lastBatch`.
- `completeApply` updates each changed local item as `saveOverride` does (`resolvedDate`, `dateSource .userOverride`, `dateConfidence .high`, remove `.unknownDate`, `.lowConfidenceDate`, `.conflictingDates`, `alternativeDate` nil, `dateConflictAccepted` nil) **and sets `bucketTimeZoneOffsetSeconds` to the row's offset**; sets `isStale = true`; keeps the pre-batch items as snapshots; registers one undo step named "Fix Camera Clock" whose undo calls `performUndo` and whose redo re-applies the same entries as a new batch.
- `undoLastBatch` is for the newest un-undone batch only (D-BCL-122). After the write it restores local items from the snapshots for rows reported restored or removed (when the snapshots still belong to the loaded preview), sets `isStale = true`, refreshes `lastBatch`, and returns the counts.
- **Per-item edits stay as they are, with one fix.** `persistOverrideInBackground` (`:289`) writes `bucketTimeZoneOffsetSeconds: item.dateSource == .userOverride ? item.bucketTimeZoneOffsetSeconds : nil`. Before this plan a user-override item never carried an offset, so every existing flow writes nil as today; after a batch, undoing a per-item edit puts the batch's date back with its offset instead of silently re-bucketing it (D-BCL-106). `saveOverride` and `keepCurrentDate` are unchanged.
- The store never reads or writes a source file.

## C-05 Sheet, panel and copy — `ChronoframeApp/Views/Run/` (WP-05)

- **`PreviewReviewPanel.swift`** header gains a button **"Fix Camera Clock…"** (symbol `clock.arrow.2.circlepath`, identifier `previewReviewFixClock`) beside "Rebuild Preview", disabled while `store.items` is empty, `store.isLoading`, or no destination is known. It presents `BatchClockSheet`. When `store.lastBatch != nil` a button **"Undo Last Batch"** (identifier `previewReviewUndoBatch`) shows beside it. `headerMessage` is unchanged: after a batch `isStale` already gives "Your changes are saved. Rebuild the preview before copying." `batchMessage`, when set, is shown under the header (`scaledFont(.label)`, `inkSecondary`).
- **`BatchClockSheet.swift`** (new; title "Fix Camera Clock"; closes with Cancel; sized like `ReceiptDetailSheet`):
  1. **Correction.** Segmented control (identifier `batchClockMode`) "Shift Time" | "Set Date". Shift: a direction picker "Later" | "Earlier" and four number fields "Days", "Hours", "Minutes", "Seconds" with steppers (limits from `maxShiftSeconds`; a value that would exceed it is clamped and the field says so). Set Date: one `DatePicker` (`.date` only). A line under it: "Original files and their dates are never changed. Chronoframe saves the corrected dates in its own records."
  2. **Which files.** Three optional filters, each a searchable multi-select list with counts: "Folder", "Camera", and "Dates" (first and last day). Header "Everything in this preview" when none is chosen. A note on pairs: "Photos that belong together (RAW and JPEG, Live Photos) always move together."
  3. **Preview.** A summary line (counts below), then a virtualized `Table` of every row in `BatchClockPreview.rows` with columns "File", "Date Now", "New Date", "Folder Now", "New Folder"; a row that moves has a "Moves" marker and a tint; a partner row shows "With %@"; a skipped row shows its reason in place of the new values; an optional toggle "Only items that move to another folder". Dates are formatted with `PreviewReviewDateText` using the row's offset. Sorted by source path. **No row limit.** Recomputed off-main after a 0.3 s debounce when the correction or selection changes; a `ProgressView` shows while it runs.
  4. **Footer.** "Cancel" and the default button "Apply to %@ Items" (identifier `batchClockApply`; singular "Apply to 1 Item"), disabled when `changeCount == 0`, with the note "Rebuild the preview afterward to see final file names."
- **`BatchClockCopy.swift`** (new, pure; every string through `AppLocalization`): `summaryLine(selected:partners:changing:moving:)` → "%@ selected, %@ more because they belong with them. %@ will change date, %@ will move to another folder." (parts omitted when zero; plural via `PluralPhrases`); `skipReasonTitle(_:)` → alreadyInLibrary "Already in your library", unreadable "Could not be read", noDate "No date to shift", outOfRange "Result is outside a valid date range", identicalCopyBlocks "An identical copy cannot be corrected, so this file is left as it is"; `appliedMessage(count:)` → "Camera clock corrected for %@ items. Rebuild the preview before copying." (singular "1 item"); `undoMessage(restored:removed:kept:)` → "Undid the clock correction for %@ items." plus, when kept > 0, " %@ were changed after the batch and were left as they are." ("1 was changed …"); `unknownCamera` "Unknown camera"; `applyFailed` "Chronoframe couldn't save the clock correction. Nothing was changed."; `undoFailed` "Chronoframe couldn't undo the clock correction. Nothing was changed."; `rowMoves` "Moves"; `pairedWith(_:)` "With %@". None of these strings says "run", "revert", "metadata was changed" or "safe to delete".
- `PreviewReviewDateText.timeZone(for:bucketTimeZoneOffsetSeconds:)` (`PreviewReviewDateText.swift`): the `userOverride → viewer's zone` branch applies only when the offset is nil; a user-override date that carries an offset formats in that offset (`source != .filename`). Existing tests unchanged.
- `AccessibilityIdentifiers.all` gains `previewReviewFixClock`, `previewReviewUndoBatch`, `batchClockSheet`, `batchClockMode`, `batchClockApply`, `batchClockRow`. Rows combine their children into one VoiceOver label: "<file>, now <date> in <folder>, becomes <date> in <folder>".
- The sheet gets its `BatchClockContext` from `appState` (source root, destination root, `preferencesStore.folderStructure`, `.chronoframeDefault` naming rules as the engine passes them). If `AppState` has no accessor for this, add one `var batchClockContext: BatchClockContext?` (WP-05 owns that single addition).

## C-06 New invariant (written here; the owner assigns the number at merge — D-BCL-104)

```markdown
- **INV-BCL-A:** A batch camera-clock correction writes only Chronoframe's own review overrides in the destination's `.organize_cache.db`, never a source file or its metadata, and the dates and folders it previews are the ones the planner then uses. The batch and the prior state of every row it touches are committed in one transaction, all or nothing. Undoing a batch reverts only the date fields of rows that still hold the date that batch wrote, deletes a row only when nothing else remains in it, and leaves any row changed since untouched. After a batch the preview is stale and no copy starts until it is rebuilt.
```
Tests that cover it carry `// AGENTS-INVARIANT-PENDING: BCL-A` on the line above the method. The marker is deliberately **not** `AGENTS-INVARIANT:`: `AGENTS.md` is not edited on this branch, so `script/check_agents_invariants_have_tests.sh` has no entry to match. The owner's merge steps (`EVIDENCE_LEDGER.md`) append the bullet with the next free number N and rewrite the marker to `// AGENTS-INVARIANT: N`. The source-read-only test also carries the existing `// AGENTS-INVARIANT: 1`.

## C-07 Documentation and strings (WP-06)

`docs/TECHNICAL.md` (the `ReviewOverrides` row gains `batch_id` and `bucket_tz_offset`; two new table rows; `preview_review_*.jsonl` gains `cameraModel`; schema version 5), `docs/SAFETY_AND_RECOVERY.md` (what a batch writes, what undo restores and what it leaves alone), `docs/FAQ.md` ("My camera's clock was wrong"), `docs/PRIVACY_POLICY.md` (one sentence: the camera model read from a photo is stored in the destination's preview file and nowhere else), `README.md` "What You Can Do" row "Fix a wrong camera clock". Strings: `docs/plan/batch-clock/strings/app.json` and `core.json`, arrays of `{"key","de"}` read by `docs/plan/first-run-experience/bin/add_translated_keys.py`, German in the "du" voice with the word choices in `docs/plan/german-localization/VERIFICATION.md`. The orchestrator applies them at G2; nobody else edits `.xcstrings`. The root `CLAUDE.md` on-disk table row for `.organize_cache.db` gains the two table names (orchestrator, G2).
