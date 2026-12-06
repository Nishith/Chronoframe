# Find and account — contracts

Status: **plan approved 2026-12-01**, refreshed against `origin/main` at d3ad03fe (after edit preservation #299, first-run #307 to #311, INV-32 #306 and the 2.1 fix branches #312, #313). `git grep` on that commit finds no `RunOutcomeRecord`, `MediaLookupIndex`, `MediaLookupStore` or `AGENTS-INVARIANT: 30`; `AGENTS.md` lists INV-01 to INV-29, INV-31 and INV-32, so INV-30 is free.

Plan prefix `FAA`. Read `docs/plan/next-half/AGENT_RULES.md` first. Line numbers are from d3ad03fe; if a line moved, search for the quoted declaration. UI names: Organize tabs are Choose Folders, Preview & Copy, History, Watched Folders, Health; the copy button is "Start Copying"; the user-facing words are "copy", "preview", "undo", "receipt", "reports and logs", never "run", "revert" or "artifact" (`docs/plan/clear-path/CONTRACTS.md` C-01). Internal identifiers keep `run`.

Goal: two faces on one record. (a) After a copy, every file Chronoframe found has one outcome the customer can inspect, bound to evidence. (b) Across copies, typing an original file name returns where the file is now, which copy put it there, and whether it is still present (press requirement, `next-half/README.md` "Release 2.1 scope and press lens").

## Facts this design rests on (verified 2026-12-01 at d3ad03fe)

- **Receipt.** Each entry is `{source, dest, hash}` only (`StreamingAuditReceiptWriter.appendTransfer`, `TransferExecutor.swift:1589–1604`). File name `audit_receipt_<yyyyMMdd_HHmmss>_<RUNID>.json` (local time), with `_2`…`_99` suffixes on collision (`uniqueReceiptStem`, `:1425`). A resumed copy reuses the run ID and can write a second receipt. Status `PENDING | COMPLETED | ABORTED`.
- **Companions (#299).** `.xmp` and `.aae` are ordinary `PlannedTransfer`s, ordinary `CopyJobs` rows and ordinary receipt entries. They get **no** `PreviewReviewItem`. `DryRunPlanningResult.companionOwners` maps companion source → owner source; `copyPlan.unresolvedCompanions` lists those not planned (`CompanionResolver.swift:4`, reasons `multipleOwners | noOwner | nameTaken | unreadable`). `MediaLibraryRules.isCompanionFile(path:)` is the only test.
- **Edited versions (#299).** `<stem>-edited.<ext>` is an ordinary media file with its own `PreviewReviewItem`; recognised only by name through `DeduplicatePairDetector.editedVariantOriginalKey(forVariantPath:)` / `(forOriginalPath:)`.
- **Exact copies are copied.** A preview item with status `.duplicate` has a transfer (`RunAccounting.new = planned − duplicate − plannedCompanion`), so it normally ends as a receipt entry.
- **Job rows carry no reason.** `CopyJobRecord` (`EngineDomainModels.swift:142`) has `sourcePath, destinationPath, identity, status, runID, intendedDestinationPath, actualDestinationPath, mutationState`; statuses `PENDING | COPIED | FAILED | SKIPPED`. There is no message column.
- **Accounted-for line (#307).** `RunAccounting` (`ChronoframeCore/RunAccounting.swift:10–53`) is computed from `RunMetrics` only; `RunAccountingText` (`ChronoframeApp/Views/Run/RunAccountingText.swift`) renders it as the first line of `RunOutcomeSummaryCard` (`CurrentRunView.swift:165–171`) and of the preview summary. It counts media only (companions excluded).
- **Free batch.** `startTransfer` plans in full (`plan`, `SwiftOrganizerEngine.swift:734`) then narrows (`result = plan.reduced(to:)`, `:767`); `reduced` keeps every `previewReviewItem`; `retainedBatchSourcePaths` (`:774`) is the batch.
- **Resume.** `resumeTransfer` (`:1056–1223`) has no planner result, only the database, and never sets `receiptPath`.
- **Unreadable folders.** `DirectoryIssue { path, message }` (`MediaDiscovery.swift:28`) is turned into a path-less `RunIssue` by the planner (`DryRunPlanner.swift:149`, `:545–547`); nothing stores the path.
- **Discovery skips are silent.** `walk` (`MediaDiscovery.swift:140`: hidden `:158`, skip rule `:162`, non-media `:166–171`), `partitionedChildren` (`:214`: hidden `:240`, symlink/package `:247`, dataless `:250–256`, attributes error `:259–260`), `enumerateManifest` (`:353`: outside root `:366–372`, symlink/package `:384–390`, hidden and dataless `:394–399`).
- **Artifacts.** `RunArtifactPaths` (`RunModels.swift:299–322`) already has `receiptPath` (FRX C-03), set at `SwiftOrganizerEngine.swift:1008–1012` through `receiptURL(runID:logsDirectoryPath:)` (`:1388–1397`). Views read `summary?.artifacts`.
- **Presence.** `FilesystemPresence { exists, missing, inaccessible }`, `FilesystemPresenceChecking.presence(at:)`, `POSIXFilesystemPresenceChecker` (lstat) at `MutationRecoveryCoordinator.swift:4–26`. `RevertExecutor.swift:375` and `RunHistoryView.swift:1224–1252` still use `fileExists`.
- **Photos import.** The organize source root is the staging folder. `PhotosImportCheckpoint.completed: [PhotosCompletedAssetRecord]` (`ChronoframeAppCore/Services/PhotosImportCheckpoint.swift:7, :63`) maps `assetID` → staged `files[].path` and `editedFile?.path` (symlink-resolved paths). The engine never receives asset identifiers. Staging is removed after the copy.
- **Module split.** `RuntimePaths` and `CoreL10n` are in `ChronoframeAppCore`; `ChronoframeCore` has no localisation.

## C-01 Outcome record — `ui/Sources/ChronoframeCore/RunOutcomeRecord.swift` (WP-01, new, Core)

```swift
public enum RunItemOutcome: String, Codable, Sendable, CaseIterable {
    case copiedVerified      // a receipt entry lists this source; destination and hash come from the receipt
    case alreadyPresent      // preview status .alreadyInDestination and no receipt entry; destination = the existing file
    case skipped             // job row SKIPPED: the same file was found in the destination at copy time
    case unreadable          // preview status .hashError
    case failed              // job row FAILED
    case waiting             // free batch only: planned, outside the batch, no job row
    case companionNotCopied  // a sidecar the planner listed in unresolvedCompanions
    case unresolved          // anything else: no receipt entry and no evidence above
}
public enum RunItemRole: String, Codable, Sendable { case media, companion, editedVersion }
public enum RunOutcomeScope: String, Codable, Sendable { case full, freeBatch, resumed }
public enum RunOutcomeSourceKind: String, Codable, Sendable { case folder, applePhotos }

public struct RunOutcomeItem: Equatable, Codable, Sendable {
    public let sourcePath: String
    public let sourceName: String            // last path component
    public let role: RunItemRole
    public let ownerSourcePath: String?      // companion: its photo; editedVersion: its original; media: nil
    public let identityRawValue: String?     // receipt hash, else job identity, else preview identity
    public let outcome: RunItemOutcome
    public let destinationPath: String?      // copiedVerified: receipt dest; alreadyPresent: plannedDestinationPath; skipped: actualDestinationPath ?? destinationPath
    public let detail: String?               // machine reason, never shown raw: "copiedNotInReceipt", "pending", an UnresolvedCompanion reason raw value
    public let previewStatus: String?        // PreviewReviewStatus raw value when the item came from the preview
    public let photosAssetIdentifier: String?
}

public enum RunExclusionReason: String, Codable, Sendable, CaseIterable {
    case hidden, unsupportedType, skipRule, symlinkOrPackage, cloudDataless, attributesUnreadable, outsideRoot
}
public struct RunExcludedItem: Equatable, Codable, Sendable { public let path: String; public let reason: RunExclusionReason }

/// What discovery left out, collected by the planner (C-02). Counts are always complete; the list is capped.
public struct RunDiscoveryExclusions: Equatable, Codable, Sendable {
    public static let maxListed = 5_000
    public var counts: [String: Int]              // keyed by RunExclusionReason.rawValue
    public var listed: [RunExcludedItem]          // first maxListed, discovery order
    public var unassessedDirectories: [String]    // DirectoryIssue paths
    public init()
    public mutating func record(_ item: RunExcludedItem)
    public mutating func recordUnassessed(_ path: String)
    public var total: Int { get }
}

public struct RunOutcomeRecord: Equatable, Codable, Sendable {
    public static let version = 1
    public static let filenamePrefix = "run_outcome_"
    public let version: Int
    public let runID: UUID
    public let scope: RunOutcomeScope
    public let sourceKind: RunOutcomeSourceKind
    public let receiptRelativePaths: [String]     // every receipt joined, ".organize_logs/audit_receipt_…json", sorted
    public let sourceRoot: String
    public let destinationRoot: String
    public let startedAt: Date
    public let finishedAt: Date
    public let runStatus: String                  // RunStatus raw value of the copy's summary
    public let items: [RunOutcomeItem]
    public let exclusions: RunDiscoveryExclusions
    public func count(_ outcome: RunItemOutcome, includingCompanions: Bool) -> Int
    public var mediaItemCount: Int { get }        // role != .companion
    /// True only for a full-scope record with no unresolved item and no unassessed folder.
    public var isComplete: Bool { get }
}
```

Decoding is tolerant of added keys; every optional decodes with `decodeIfPresent`. `version > Self.version` → `RunOutcomeRecordIO.read` throws `unsupportedVersion`.

```swift
public enum RunOutcomeRecordBuilder {
    public struct Input: Sendable {
        public var runID: UUID
        public var scope: RunOutcomeScope
        public var sourceRoot: String, destinationRoot: String
        public var startedAt: Date, finishedAt: Date
        public var runStatus: String
        public var previewItems: [PreviewReviewItem]              // empty for .resumed
        public var companionOwners: [String: String]              // companion source → owner source
        public var unresolvedCompanions: [UnresolvedCompanion]
        public var batchSourcePaths: Set<String>?                 // non-nil ⇒ .freeBatch
        public var jobs: [CopyJobRecord]                          // rows for this run ID only
        public var receiptRelativePaths: [String]
        public var receiptTransfers: [RevertReceiptTransfer]      // union over every receipt of this run ID
        public var exclusions: RunDiscoveryExclusions
        public var photosAssetIdentifiers: [String: String]       // source path → asset identifier; non-empty ⇒ .applePhotos
    }
    public static func build(_ input: Input) -> RunOutcomeRecord   // pure
}
```

Builder rules, in this order (INV-30: evidence-bound, fail closed):

1. **Sources.** One item per `previewItems` entry (role `.media`, or `.editedVersion` per rule 5); one per key of `companionOwners` (role `.companion`, owner from the map); one per `unresolvedCompanions` entry (role `.companion`, outcome `.companionNotCopied`, `detail` = reason raw value, owner nil); for `.resumed`, one per job row instead of preview items (role `.companion` when `MediaLibraryRules.isCompanionFile(path:)`, else `.media`). A receipt entry whose source matches none of these still yields a `.copiedVerified` item (evidence wins; role by `isCompanionFile`). No source path appears twice; the first rule that claims it wins.
2. **Outcome precedence per source** (except `.companionNotCopied`): receipt entry → `.copiedVerified`. Else job `FAILED` → `.failed`. Else job `SKIPPED` → `.skipped`. Else job `COPIED` → `.unresolved`, `detail "copiedNotInReceipt"` (D-FAA-03). Else job `PENDING` → `.unresolved`, `detail "pending"`. Else (no job row) preview `.alreadyInDestination` → `.alreadyPresent`; preview `.hashError` → `.unreadable`; `batchSourcePaths != nil` and the source is not in it → `.waiting`; otherwise `.unresolved`.
3. A `.copiedVerified` item is never produced without a receipt entry. No rule infers success from a job row or from the preview.
4. `scope`: `.resumed` when the input says so; else `.freeBatch` when `batchSourcePaths != nil`; else `.full`. `sourceKind` `.applePhotos` when `photosAssetIdentifiers` is non-empty. Asset identifiers are matched by exact path, then by `URL.standardizedFileURL.path`, then by `resolvingSymlinksInPath().path`.
5. **Edited version.** A preview item is `.editedVersion` with `ownerSourcePath` = the original when `DeduplicatePairDetector.editedVariantOriginalKey(forVariantPath:)` is non-nil and equals `editedVariantOriginalKey(forOriginalPath:)` of exactly one other preview item. Otherwise it stays `.media`.
6. Items are ordered: preview order, each owner followed by its edited version and its companions, then leftovers sorted by path.

```swift
public enum RunOutcomeRecordIO {
    /// <destinationRoot>/.organize_logs/run_outcome_<stem>.json through DestinationMetadataFile.replaceFile (INV-26).
    /// stem = the first receipt's stem without "audit_receipt_" when a receipt exists, else "<yyyyMMdd_HHmmss>_<RUNID>" (local time, like the receipt).
    /// A resumed record appends "_resumed" (and "_resumed_2"… if taken) so it never replaces the first record.
    public static func write(_ record: RunOutcomeRecord, destinationRoot: URL, stem: String) throws -> URL
    public static func read(at url: URL) throws -> RunOutcomeRecord   // ISO 8601 dates
}

/// One source of truth for the headline (approved Q1): the shipped line stays; the record must agree with it.
public enum RunOutcomeReconciliation {
    public struct Result: Equatable, Sendable { public let agrees: Bool; public let difference: Int }
    /// .resumed → agrees (not comparable; the sheet says the list is partial).
    /// Otherwise compares, over items with role != .companion: mediaItemCount == accounting.found,
    /// count(.copiedVerified) == accounting.copiedMedia, count(.alreadyPresent) == accounting.alreadyThere,
    /// count(.unreadable) == accounting.unreadable. difference = the largest absolute gap.
    public static func check(_ record: RunOutcomeRecord, against accounting: RunAccounting) -> Result
}
```

## C-02 Discovery reports what it leaves out — `MediaDiscovery.swift`, `DryRunPlanner.swift` (WP-01)

- `discoverMediaFiles(at:isCancelled:onDirectoryIssue:)` (`:50`) and `discoverMediaAndCompanions` (`:65`) gain a trailing `onExcluded: ((RunExcludedItem) -> Void)? = nil`, forwarded through the private `enumerateMediaFiles` overload (`:98`), `walk`, `partitionedChildren` and `enumerateManifest`. Each skip site listed under "Discovery skips are silent" calls it with the matching reason before continuing. A non-media file that is taken as a companion is **not** an exclusion. No other behaviour changes; existing callers compile unchanged.
- `DryRunPlanningResult` (`DryRunPlanner.swift:3`) gains `public var exclusions: RunDiscoveryExclusions` (defaulted to empty in its initialiser). `plan` (`:127`) and `planAsync` (`:523`) fill it: every `onExcluded` call through `record(_:)`, every `DirectoryIssue` through `recordUnassessed(issue.path)` in the same closures that already emit the `RunIssue` (`:149`, `:545–547`). `reduced(to:)` (`FreeTestBatchPlanner.swift:203`) carries it unchanged.

## C-03 Engine writes the record — `SwiftOrganizerEngine.swift` (WP-02)

- `startTransfer` (`:722–1054`): after `TransferExecutor` returns and before the final `RunSummary` (`:1013`), while the copy's destination lease is still held, build `RunOutcomeRecordBuilder.Input` from `plan.previewReviewItems`, `plan.companionOwners`, `plan.copyPlan.unresolvedCompanions`, `plan.exclusions`, `retainedBatchSourcePaths`, the job rows for `runID` (`database.loadCopyJobs(status: nil)` filtered by `runID`), every receipt of this run ID, and `configuration.sourceAssetIdentifiers` (C-12). Write it, then set `summaryArtifacts.outcomeRecordPath`. If the lease has already been released at that point, the implementer stops and logs a BLOCKED entry instead of writing outside the lease.
- New `nonisolated static func receiptURLs(runID: UUID, logsDirectoryPath: String?) -> [URL]` beside `receiptURL` (`:1388`): every `audit_receipt_*_<RUNID>*.json`, sorted by name. `receiptURL` is unchanged. Receipts are read with `RevertExecutor().loadReceipt(at:)`; one that cannot be read is skipped and makes the write a warning, never a failure.
- `resumeTransfer` (`:1056–1223`): same, with `scope: .resumed`, no preview items, and job rows for the resumed run ID. It sets `outcomeRecordPath` on its summary's artifacts, and `receiptPath` only when the run ID has exactly one receipt (D-FAA-144, which revises D-FAA-109).
- The early summaries that never reach the executor (`:816–879`: empty free batch, unreadable-only, "Already up to date") wrote no record in the first build (D-FAA-108); superseded by C-13 (D-FAA-213), which has them write one.
- Failure: any error building or writing is logged through the run logger and yields `RunIssue(severity: .warning, message: CoreL10n.text("Chronoframe couldn't save the list of every file for this copy. Your copies and the receipt are not affected."))`. It never changes the run status.
- CLI: `JSONLineEmitter`'s `"artifacts"` block (`ChronoframeCLIKit/EventEmitters.swift:95–101`) gains `"receipt"` and `"outcome_record"` keys (null when absent).

## C-04 Artifact path and History kind — `RunModels.swift:299–322`, `ProfileModels.swift:33–83`, `RunHistoryIndexer.swift` (WP-01)

`RunArtifactPaths` gains `public var outcomeRecordPath: String? = nil` (last init parameter, defaulted; an older encoded value decodes with nil). `RunHistoryEntryKind` gains `case runOutcome`, title **"Copy Summary"**, `systemImage "list.bullet.rectangle"`. `RunHistoryIndexer.classifyArtifact(at:)` (`:69–89`) maps the `run_outcome_` prefix to it, checked before the generic `*.json` rule; `timestampFromFilename` (`:131–146`) treats it like `audit_receipt_` (local time zone).

## C-05 Lookup index — `ui/Sources/ChronoframeCore/MediaLookupIndex.swift` (WP-03, new, Core)

SQLite, opened with the `NASAssessmentStore` pattern (`NASAssessmentStore.swift:14–56`: anchor, `FULLMUTEX`, `busy_timeout=30000`, `journal_mode=WAL`, `synchronous=FULL`). The file lives outside any library, so WAL is allowed. The index is a cache: deleting it loses nothing (D-FAA-02).

```sql
CREATE TABLE IF NOT EXISTS Mappings (
    destination_root TEXT NOT NULL, run_id TEXT NOT NULL, source_path TEXT NOT NULL,
    source_name_lower TEXT NOT NULL, role TEXT NOT NULL, owner_source_path TEXT,
    identity TEXT, outcome TEXT NOT NULL, destination_path TEXT,
    run_finished_at REAL NOT NULL, receipt_relative_path TEXT, source_kind TEXT NOT NULL,
    photos_asset_id TEXT,
    PRIMARY KEY (destination_root, run_id, source_path));
CREATE INDEX IF NOT EXISTS idx_mappings_name ON Mappings(source_name_lower);
CREATE INDEX IF NOT EXISTS idx_mappings_finished ON Mappings(run_finished_at);
CREATE INDEX IF NOT EXISTS idx_mappings_asset ON Mappings(photos_asset_id);
CREATE TABLE IF NOT EXISTS IndexedRecords (destination_root TEXT NOT NULL, relative_path TEXT NOT NULL, file_size INTEGER NOT NULL, PRIMARY KEY (destination_root, relative_path));
```
```swift
public struct MediaLookupQuery: Equatable, Sendable {
    public var nameContains: String              // case-insensitive substring; LIKE wildcards in the text are escaped; empty matches nothing
    public var destinationRoot: String?          // nil = every indexed destination
    public var sourceFolderPrefix: String?
    public var finishedAfter: Date?, finishedBefore: Date?
    public var outcomes: Set<RunItemOutcome>     // empty = all
    public var limit: Int                        // default 500
    public init(nameContains: String = "", destinationRoot: String? = nil, sourceFolderPrefix: String? = nil,
                finishedAfter: Date? = nil, finishedBefore: Date? = nil, outcomes: Set<RunItemOutcome> = [], limit: Int = 500)
}
public struct MediaLookupHit: Equatable, Sendable, Identifiable {
    public var id: String { "\(destinationRoot)|\(runID)|\(sourcePath)" }
    public let destinationRoot: String, runID: UUID, sourcePath: String, sourceName: String
    public let role: RunItemRole, ownerSourcePath: String?
    public let identityRawValue: String?, outcome: RunItemOutcome, destinationPath: String?
    public let runFinishedAt: Date, receiptRelativePath: String?
    public let sourceKind: RunOutcomeSourceKind, photosAssetIdentifier: String?
}
public enum MediaLookupPresence: Equatable, Sendable { case present, missing, unavailable, notApplicable }

public final class MediaLookupIndex: @unchecked Sendable {
    public init(url: URL) throws
    /// Idempotent. A .full or .freeBatch record replaces every row of (destination_root, run_id). A .resumed record upserts its rows and leaves the others.
    public func ingest(record: RunOutcomeRecord, relativePath: String, fileSize: Int64) throws
    /// Receipts older than outcome records: every transfer → copiedVerified, identity = hash, role by isCompanionFile(dest).
    public func ingestLegacyReceipt(_ receipt: RevertReceipt, destinationRoot: String, relativePath: String, fileSize: Int64, finishedAt: Date) throws
    public func isIndexed(destinationRoot: String, relativePath: String, fileSize: Int64) -> Bool
    public func hasRecord(destinationRoot: String, runID: UUID) -> Bool
    public func search(_ query: MediaLookupQuery) throws -> [MediaLookupHit]   // run_finished_at DESC, source_name_lower ASC
    public func forget(destinationRoot: String) throws
}

public enum MediaLookupPresenceEvaluator {
    /// nil or empty destinationPath → .notApplicable; exists → .present; inaccessible → .unavailable;
    /// missing → .missing only when the hit's destinationRoot itself exists, otherwise .unavailable (D-FAA-184). Never deletes, never follows a link.
    public static func presence(of hit: MediaLookupHit, checker: any FilesystemPresenceChecking = POSIXFilesystemPresenceChecker()) -> MediaLookupPresence
}
```
Errors thrown are a `MediaLookupIndexError` with no SQLite text in `localizedDescription`.

## C-06 Lookup store and History ingestion — `ChronoframeAppCore/Stores/MediaLookupStore.swift` (WP-04, new), `HistoryStore.swift` (WP-04)

```swift
@MainActor public final class MediaLookupStore: ObservableObject {
    @Published public private(set) var hits: [MediaLookupHit] = []
    @Published public private(set) var presence: [MediaLookupHit.ID: MediaLookupPresence] = [:]
    @Published public private(set) var isSearching = false
    @Published public private(set) var statusMessage: String?     // plain, CoreL10n; never SQLite text
    @Published public var query = MediaLookupQuery()
    public static func defaultIndexURL() -> URL                    // RuntimePaths.applicationSupportDirectory()/lookup/index.db
    public init(index: @escaping @Sendable () throws -> MediaLookupIndex = { try MediaLookupIndex(url: MediaLookupStore.defaultIndexURL()) },
                presenceChecker: any FilesystemPresenceChecking = POSIXFilesystemPresenceChecker())
    public func setDestinationScopeProvider(_ provider: …)        // same provider type HistoryStore.setDestinationScopeProvider takes
    public func search() async              // off-main; empty name → hits = []; then presence for the first 200 hits, off-main, inside the destination's scope
    public func refreshPresence(for hit: MediaLookupHit) async
    public func ingest(from entries: [RunHistoryEntry], destinationRoot: String) async
}
```
- `ingest`: for each `.runOutcome` entry not yet indexed (`isIndexed` by relative path and size) → read and ingest, in `createdAt` order; for each `.auditReceipt` entry that is not yet indexed and whose run ID does not appear in the file name of any `.runOutcome` entry in the same list → `ingestLegacyReceipt` (`finishedAt = entry.createdAt`). The set of run IDs that have a record is computed once from the list before the loop, never by asking `hasRecord` per receipt (D-FAA-170). A file that cannot be read is skipped, never fatal. Failure of the index itself sets `statusMessage` to `CoreL10n.text("Chronoframe couldn't open its file-name index. Your library and receipts are not affected.")`.
- `HistoryStore.loadEntries()` (`HistoryStore.swift:77`) gains `public var onEntriesLoaded: (@MainActor ([RunHistoryEntry], String) async -> Void)?` (nil by default), awaited after `indexer.index` returns and **before** the destination scope is closed. No other HistoryStore change.

## C-07 Revert presence (WP-05, safety-critical: INV-08, INV-30) — `RevertExecutor.swift`

- `RevertExecutor.init` (`:229`) gains `presenceChecker: any FilesystemPresenceChecking = POSIXFilesystemPresenceChecker()` after `hasher`.
- At `:375–380`, `if !fileManager.fileExists(atPath: destinationPath)` becomes a switch on `presenceChecker.presence(at: destinationPath)`: `.missing` → `missingCount += 1; continue` (as today); `.inaccessible` → `unavailableCount += 1`, `observer.onIssue` with a warning "Couldn't be checked (the drive or folder can't be reached): <path>", `continue`, **no open, no deletion attempt**; `.exists` → falls through to `safeRevert` unchanged. (lstat instead of `fileExists`: a dangling link now reaches `safeRevert`, whose `O_NOFOLLOW` open already refuses it. D-FAA-110.)
- **2a (D-FAA-184).** Before the loop, `destinationUnreachable` is computed once: `destinationBoundary` is non-nil and `presenceChecker.presence(at: boundary.path) != .exists`. When it is true, a `.missing` entry is handled exactly like `.inaccessible` (a drive that is not mounted makes every path under it read as missing; none is known to be gone). With no boundary, or a reachable one, `.missing` is unchanged.
- `RevertExecutionResult` (`:140–176`) gains `public let unavailableCount: Int`, last init parameter, default 0. `revertedCount` unchanged.
- Plumbing, nothing else: `RunMetrics` (`RunModels.swift:189–297`) gains `unavailableCount: Int = 0` (tolerant decoder); `makeRevertStream` (`SwiftOrganizerEngine.swift:185–295`) forwards it (`:251`, `:259`) and adds it to the `stoppedEarly` sum (`:272`) so an unreachable drive is not reported as an early stop; `RunPhaseResult` carries it if that is how `missingCount` travels. Log lines `RunSessionStore.swift:853–855` and `EventEmitters.swift:199` append ", N couldn't be checked" only when N > 0; the JSON emitter (`:66–68`, `:120–122`) gains `"unavailable"`.

## C-08 Sheet, Summary card and receipt viewer — `ui/Sources/ChronoframeApp/Views/` (WP-06a)

- **`Views/Run/RunOutcomeCopy.swift`** (new, pure; every string through `AppLocalization`):
  - `outcomeTitle(_:)`: copiedVerified "Copied"; alreadyPresent and skipped "Already There"; unreadable "Could not read file"; failed "Not copied"; waiting "Waiting for the next copy"; companionNotCopied "Sidecar not copied"; unresolved "Not confirmed".
  - `roleLabel(_:)`: companion "Sidecar"; editedVersion "Edited version"; media nil.
  - `exclusionTitle(_:)`: hidden "Hidden file"; unsupportedType "Not a photo or video"; skipRule "System file"; symlinkOrPackage "Link or package"; cloudDataless "Not downloaded from iCloud"; attributesUnreadable "Could not read file"; outsideRoot "Outside the chosen folder".
  - `presenceTitle(_:)`: "Present", "Missing", "Unavailable", "—".
  - `partialNote`: "This list covers only the files handled after the copy was continued."
  - `mismatchNote(difference:)`: "This list and the summary differ by %@. Open History for the full record." (singular: "This list and the summary differ by 1. …").
  - `unresolvedNote(count:)`: "%@ could not be confirmed. Preview again to see what is left to copy." / "1 could not be confirmed. …"
  - `moreLeftOut(count:)`: "and %@ more".
- **`Views/Run/RunOutcomeDetailSheet.swift`** (new), modelled on `ReceiptDetailSheet` (`RunHistoryView.swift:912`): title "Every File in This Copy"; close button; loads `RunOutcomeRecordIO.read` off-main. First line: the shipped accounted-for sentence, passed in verbatim by the caller (nil when opened from History). Under it, when they apply: `partialNote`, `mismatchNote` (from `RunOutcomeReconciliation.check`), `unresolvedNote` with a "Rebuild Preview" button → `appState.startPreview()` (`AppState.swift:471`). Filter picker (segmented, falling back to a menu in `ViewThatFits`, as `PreviewReviewPanel.swift:16–110`): "All", "Copied", "Already There", "Not copied" (failed, unreadable, unresolved, companionNotCopied), "Waiting" (only for a free batch), "Left Out" (exclusions and unreadable folders). Search field over `sourceName`. `LazyVStack` rows: file name, role label, outcome badge (`MeridianStatusBadge`), destination path when present; companions and edited versions indented under their owner; context menu "Reveal in Finder" (destination, else source). "Left Out" rows show path and `exclusionTitle`; when the list was capped, a last row `moreLeftOut`. The sheet shows no presence column (D-FAA-111). Static, testable helpers: `filteredRows(record:filter:search:)`, `revealPath(for:)`.
- **`CurrentRunView.swift:135–273` `RunOutcomeSummaryCard`**: a button **"See Every File…"** (identifier `run.outcome.seeEveryFile`, registered in `AccessibilityIdentifiers.all`) beside "Open History", shown when `model` exposes a non-nil `summary?.artifacts.outcomeRecordPath`; presents the sheet with `model.accountingLine`. The accounted-for line itself, `RunAccounting` and `RunAccountingText` are **not** changed.
- **Undo wording when the drive is unreachable** (`RunWorkspaceModel.swift:472–483`, `:743`): when `metrics.unavailableCount > 0`, the outcome message is "%@ could not be checked because the drive or folder can't be reached. Nothing there was removed. Reconnect it and choose Undo again." ("1 copy" / "%@ copies" through `PluralPhrases`); the hero title, the hero's "Now" row and VoiceOver say "Undo not finished" and the status tile says "Needs attention", whether or not other copies were undone (D-FAA-197).
- **`RunHistoryView.swift`**: `VerificationStatus` (`:931–936`) gains `case unavailable = "Unavailable"`; `verifyStatus(forDestination:expectedHash:fileManager:hasher:)` (`:1224–1252`) gains `presenceChecker: any FilesystemPresenceChecking = POSIXFilesystemPresenceChecker()` and returns `.unavailable` for `.inaccessible`, `.missing` for `.missing`, before any open. `ReceiptVisualItem.sizeBytes` is filled from `FileIdentity(rawValue: hash)?.size` at the two `sizeBytes: nil` sites (`:1178`, `:1193`). Opening a `.runOutcome` History entry presents `RunOutcomeDetailSheet` (accounted-for line nil). `HistoryFilter` puts `.runOutcome` under "Reports".

## C-09 New invariant (G1, orchestrator appends after INV-29; approved 2026-12-01, text unchanged)

```markdown
- **INV-30:** Completion accounting is evidence-bound. A run outcome record marks an item `copiedVerified` only when the audit receipt lists it, reports unreadable subtrees and unresolved items explicitly instead of inferring success, and never reports a path as missing when it is inaccessible: presence is `exists`, `missing` or `inaccessible`, and revert, the receipt viewer and file lookup treat `inaccessible` as "couldn't be checked", not as absent.
```
Tests tagged `// AGENTS-INVARIANT: 30`; the revert test is also tagged `8`.

## C-10 Documentation and strings (WP-07)

`docs/SAFETY_AND_RECOVERY.md` (the record, what "Not confirmed" means, presence states, undo with an unreachable drive), `docs/TECHNICAL.md` (artifact rows: `run_outcome_*.json` in the destination; `lookup/index.db` in Application Support; record schema v1), `docs/FAQ.md` ("Where did IMG_1234 go?"), `docs/PRIVACY.md` or the file that holds the local-data list (the index stores file names and paths on this Mac only), `README.md` "What You Can Do" row "Find where a photo went", root `CLAUDE.md` on-disk table row (orchestrator). Strings: `docs/plan/find-and-account/strings/app.json` and `core.json`, arrays of `{"key","de"}` in the format `docs/plan/first-run-experience/bin/add_translated_keys.py` reads; German in the "du" voice with the word choices in `docs/plan/german-localization/VERIFICATION.md`. The orchestrator applies them at G2.

## C-11 Find a Photo — `ui/Sources/ChronoframeApp/Views/History/MediaLookupView.swift` (WP-06b, new) and `RunHistoryView.swift`

- History gains a segmented control above its content: **"Reports and Logs" | "Find a Photo"** (identifier `history.mode`, accessibility label "History view"). "Reports and Logs" is today's view, unchanged.
- The existing `.searchable` (`RunHistoryView.swift:128`) stays the only search field: in Find a Photo it binds to the lookup query and its prompt is "Original file name, for example IMG_1234"; otherwise it is unchanged ("Search reports and logs"). Typing searches after a short debounce.
- `MediaLookupView` rows (identifier `history.find.row`): original file name and role label; **where it is now** (destination path, or "No copy was made" when nil); **which copy** ("Copied on %@" for copiedVerified, "Already in your library on %@" for alreadyPresent and skipped, otherwise the outcome title and date; the date is the copy's finish time) with an "Open Receipt" action when the receipt is in the current History list; **presence** badge (`presenceTitle`), with help text "Chronoframe can't reach this folder or drive right now." for Unavailable; source shown as "From Apple Photos" for `.applePhotos`, else the source folder. "Reveal in Finder" is enabled only when presence is `.present`. A hit in another destination shows that destination's folder name.
- States: nothing typed → "Type an original file name to see where Chronoframe put it."; no match → "No file with that name is in Chronoframe's records. Chronoframe knows only the files from copies it made."; `statusMessage` when set.
- `AppState` owns `mediaLookupStore`, sets its scope provider (as `:298`) and `historyStore.onEntriesLoaded`. Static, testable helpers on `MediaLookupView`: `whereLine(for:)`, `copyLine(for:)`, `canReveal(_:)`.

## C-12 Photos asset identifier (WP-02b)

- `RunConfiguration` gains `public var sourceAssetIdentifiers: [String: String] = [:]` (staged source path → `PHAsset` local identifier), defaulted so every existing call site and any persisted value still works.
- `PhotosImportContext` (`ChronoframeAppCore/Services/PhotosImportContext.swift:24`) gains `public var assetIdentifiersByStagedPath: [String: String] = [:]`, built where `PhotosImportStore` builds the context (`PhotosImportStore.swift:549`) from `checkpoint.completed`: each `files[].path` and `editedFile?.path` → `assetID`. `RunCoordinator.makeConfiguration(from:mode:)` (`RunCoordinator.swift:231–244`) passes it through.
- No change to `PhotosResourceExportService`, the export executor or the checkpoint format (INV-22 untouched; `script/check_photos_import_readonly.sh` must stay green). The original Photos file name is not stored anywhere today, so search matches the staged name, which is derived from it (D-FAA-106).

## C-13 Copy Summary for endings that copy nothing (WP-08; D-FAA-213) — `SwiftOrganizerEngine.swift`

The three early summaries in `startTransfer` (empty free batch, unreadable-only, "Already up to date") write a record before they yield `.complete`, through the same `writeOutcomeRecord` path as C-03, inside the lease taken in `prepare`. Input: the plan's preview items, companion owners, unresolved companions and exclusions; no job rows; no receipts; `batchSourcePaths` = the (empty) retained batch for the empty-free-batch ending, else nil; stem `<yyyyMMdd_HHmmss>_<RUNID>` with the run ID this copy would have used (hoist or create one; do not change the run ID a real transfer uses). `summary.artifacts.outcomeRecordPath` is set; `receiptPath` stays nil. A failure is the same single warning and never changes status, title or metrics. Nothing else about these endings changes: status, title, metrics, events and their order are identical apart from the optional warning. `resumeTransfer`'s "nothing pending" ending still writes none. The record must reconcile with `RunAccounting.finished(summary.metrics)`.

## C-14 Rows follow the destination History shows (WP-09; D-FAA-214) — `MediaLookupIndex.swift`, `MediaLookupStore.swift`

- `MediaLookupIndex.ingest(record:relativePath:fileSize:)` gains a trailing `destinationRoot: String? = nil`. When given and different from `record.destinationRoot`: rows and the `IndexedRecords` mark are stored under the given root; each `destination_path` equal to the record's root or starting with it plus "/" has that prefix replaced by the given root (other paths are stored unchanged); and, in the same transaction, rows of `(record.destinationRoot, run_id)` are deleted so the old location does not linger. When nil or equal, behaviour is exactly as before. Replace/upsert semantics per scope are unchanged, applied to the effective root.
- `MediaLookupStore.ingest(from:destinationRoot:)` passes its normalised root. The per-session "already attempted" set is removed if it is then unreachable, with its tests updated to the new behaviour (a record whose own root differs is indexed once under the current root and not read again, in this or a later session).
- Legacy receipts are unchanged: they do not record their root, so their paths are stored as written.
- **One "seen again" row per file (D-FAA-223).** Because every re-run of a folder now writes a record (C-13), `search` returns, for each `(destination_root, source_path)`, every `copiedVerified` row but only the newest row among all other outcomes. Implemented in the query, before `LIMIT`. Rows are still all stored.

## C-15 Cut-off note in Find a Photo (WP-10; D-FAA-215) — `MediaLookupStore.swift`, `MediaLookupView.swift`

`MediaLookupStore` gains `@Published public private(set) var isTruncated = false`: a search asks the index for `limit + 1` rows, publishes the first `limit`, and sets `isTruncated` when more came back; cleared with the hits. `MediaLookupView` shows, under the list when `isTruncated`: "Showing the first %@ results. Type more of the name to narrow the list." (count formatted for the locale; identifier `history.find.truncated`). German key added to `strings/app.json`.

## C-16 One no-copy Copy Summary per source folder (WP-11; D-FAA-251) — `RunOutcomeRecord.swift`, `SwiftOrganizerEngine.swift`, `MediaLookupIndex.swift`, `MediaLookupStore.swift`

- **Core.** `RunOutcomeRecordIO.removeSupersededNoCopyRecords(keeping written: URL, record: RunOutcomeRecord, destinationRoot: URL) -> [URL]` returns the files it removed. It never throws; anything it cannot decide is left in place. It does nothing unless `record.receiptRelativePaths` is empty and `record.scope` is not `.resumed`. It lists `<destinationRoot>/.organize_logs` once. A candidate is a `run_outcome_*.json` entry other than `written` whose file name carries a run ID that **no** `audit_receipt_*` file name in that listing carries (decided from names, before any read). A candidate is removed only when all of these hold: `lstat` says regular file with link count 1 (INV-26: never act through a link); it reads with `RunOutcomeRecordIO.read`; its `receiptRelativePaths` is empty; it has no item with outcome `copiedVerified` or `unresolved` (D-FAA-257); its `sourceRoot`, `scope` and `sourceKind` equal the new record's; its `finishedAt` is not later than the new record's. Removal is `unlink` of that one path. A record that fails to read, is a newer version, or fails any test stays.
- **Engine.** `noCopyArtifacts(status:)` calls it right after a successful write, inside the same lease, with the URL the writer returned. A failed write removes nothing. Nothing is yielded to the UI; removed names go to the run log. `startTransfer` endings that reach the executor and `resumeTransfer` never call it.
- **Never removed:** any record of a copy that has a receipt on disk or lists a receipt; any record with a `copiedVerified` or `unresolved` item; receipts, journals, locks, reports, logs.
- **Index.** `MediaLookupIndex.forgetRecord(destinationRoot:relativePath:)` deletes, in one transaction, the `Mappings` rows of that record's run ID under that root and every `IndexedRecords` mark under that root whose relative path carries the same run ID (so a surviving record of the same run is read again). `MediaLookupIndex.indexedRecordPaths(destinationRoot:) -> [String]` lists marks. `MediaLookupStore.ingest` forgets, before ingesting, each marked `run_outcome_` path that is not in `entries`, but only when the presence checker reports the destination's `.organize_logs` as `.exists` and that path as `.missing` (INV-30: an unreachable drive forgets nothing).

## C-17 "See Every File…" after a copy that failed (WP-12; D-FAA-252) — `CurrentRunView.swift`, `RunWorkspaceModel.swift`

When `context.status == .failed` and `showsSeeEveryFile` is true, the Run screen shows the existing "See Every File…" button (same label, same identifier `run.outcome.seeEveryFile`, same sheet with the same arguments) in the failed state's own section. No Summary card is added for failed copies, no new string, and `showsOutcomeSummary` is unchanged. The button is absent when no record was written.
