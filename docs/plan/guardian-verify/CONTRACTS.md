# Verify my archive (B9) — contracts

Status: **refreshed 2026-12-05** (C-08 A and the invariant name were approved 2026-12-05; C-11 is the only item still marked "proposal"; everything else was approved 2026-12-02 and is unchanged). C-01 to C-10 were approved against `origin/main` at d3ad03fe and **built** on local branch `feature/guardian-verify` (commits 05c6fbf8 to d94aa503, never pushed). This refresh re-bases the plan on `main` after PR #315 (find-and-account), adds the pre-plan checks below, one copy amendment (C-08 A), two small contracts (C-11, C-12) and renames the invariant. Guardian engine files were re-read on 2026-12-05 at 58f4f350 (find-and-account head): no `Guardian*.swift` file differs from d3ad03fe, and `git diff --name-only origin/main...feature/find-and-account` lists none.

**Invariant id.** This plan calls the new invariant **INV-GVF-A**; the owner assigns its number at merge. `script/check_agents_invariants_have_tests.sh` accepts only `INV-NN` ids and `// AGENTS-INVARIANT: NN` tags, so the built branch uses **33** as a working id (no local branch other than `feature/guardian-verify` claims it, checked 2026-12-05). Renumbering is mechanical: see C-09 "Working id".

Plan prefix `GVF`. Read `docs/plan/next-half/AGENT_RULES.md` first. Line numbers are from d3ad03fe; if a line moved, search for the quoted declaration.

## Pre-plan checks (`next-half/README.md` "Before each implementation plan is written", B9), done 2026-12-05

**What the Verify workspace reuses, and what it does not.**

| Existing piece | How Verify uses it | Why not more |
|---|---|---|
| `GuardianScheduler` (`ChronoframeAppCore/Support/GuardianScheduler.swift`) | Reused unchanged. `scrubDecision(state:interval:autoScrubEnabled:now:)` and `advance(state:interval:attemptedAt:succeeded:)` drive the in-app schedule, with one catch-up run on launch. `shouldAutoMirror` is never called. | Pure logic, already covered by `GuardianSchedulerTests`. |
| `GuardianScheduleState`, `GuardianSchedulePersisting`, `GuardianFileSchedulePersistence` (`schedule.json` per library identity) | Reused unchanged. Verify and the hidden Guardian share the file by identity; Guardian is inert while `GuardianCapability.isEnabled` is false (D-GVF-121). | Same state, same folder identity. |
| `GuardianCancellationToken` (top of `GuardianStore.swift`) | Reused for Stop. | A second token type would duplicate it. |
| `GuardianStore` | **Pattern only** (configure, summaries, schedule loading, plain status messages). `GuardianVerifyStore` is a new type. | `GuardianStore` owns `runMirror`, `prepareRestore`, `runRestore` and the trust-selection actions. Reusing it would put mirror and restore one call from Verify and defeat the C-10 guard. `GuardianStore.runDueScrubIfNeeded` is never called by the app today. |
| `SwiftGuardianEngine` | **Pipeline copied, type not reused.** `SwiftGuardianVerifyEngine.verify` runs the same steps: `GuardianPaths.ensureStateDirectory` → `GuardianManifestStore.loadKeyed` → `GuardianLibraryProbe.probe` → `GuardianIntegrityClassifier.classify` → `GuardianManifestUpdater.scanUpserts` → `upsert`. | Its initialiser constructs the mirror and restore planners and executors. No existing `Guardian*.swift` engine file is edited (tie-break rule). |
| `GuardianLibraryProbe`, `GuardianIntegrityClassifier`, `GuardianManifestStore`, `GuardianManifestUpdater`, `GuardianPaths`, `GuardianPathNormalization`, `GuardianMultiRootLock.canonicalPath/pathsOverlap` | Called as they are. `GuardianPaths` gains one accessor (C-05). | Core engine untouched. |
| `GuardianUserNotifier` (App) | Gains `GuardianVerifyNotifying` conformance; its own method is unchanged. | |
| `AppState.guardianLibraryIdentity(for:)` | `private` becomes `internal`, body unchanged, so Verify and Guardian share one manifest per folder. | |
| `ReceiptDurability.durablyWrite`, `DestinationMetadataFile.openForReading` | Change-log write; receipt read without following links. | |

**`GuardianManifestUpdater.accept` covers a first baseline of a whole existing folder: confirmed** (read at `GuardianManifestUpdater.swift:77–114`). For each path it looks up the report's finding and requires an `observedIdentity` and a status of `.verified`, `.corrupt`, `.modified` or `.new`; it writes `trustState .trusted`, provenance `.userAccepted` and `lastVerifiedAt = now`. On a folder with no manifest every hashed file is `.new` with an observed identity, so passing all of them baselines the folder in one call. Two limits, both handled by this plan and not by `accept`:
1. `accept` does not refuse a path that is already `trusted` or `changedPendingReview` (a `.modified` finding on a pending-review file would be re-blessed), nor a partial scan. C-02 rules 1 and 2 and the engine's re-check at write time (C-05) do that.
2. The walk is `MediaDiscovery.enumerateMediaFiles`, so "the whole folder" means **photos and videos**. Hidden files, links, packages, `.xmp` and `.aae` sidecars and other non-media files are never hashed. The built copy does not say so; C-08 A (approved) does.

Goal (press lens, `next-half/README.md` "Release 2.1 scope and press lens"): a person points Chronoframe at an archive folder and gets a plain answer to "has anything in my archive changed or gone missing since I last checked?" The answer names each changed or missing file with its path, the date it was last verified and the date the change was found, and exports as CSV. A folder Chronoframe did not build can be tracked from today, with copy that says what that does and does not prove. Mirror and restore stay unreachable.

## Facts this design rests on (verified 2026-12-02 at d3ad03fe; Guardian and receipt facts re-read 2026-12-05)

- **Capability.** `GuardianCapability.isEnabled` is a `static let … = false` (`ChronoframeCore/GuardianCapability.swift:11`). It hides `.guardian` from `SidebarDestination.primaryNavigationCases` (`ProfileModels.swift:121–135`). `NASCapability` (`NASModels.swift:6–19`) is the pattern for a test override (`isEnabledOverride`, DEBUG only).
- **Scan pipeline.** `SwiftGuardianEngine.scan` (`AppCore/Services/SwiftGuardianEngine.swift:37–58`): `GuardianPaths.ensureStateDirectory` → `GuardianManifestStore.loadKeyed` → `GuardianLibraryProbe.probe` → `GuardianIntegrityClassifier.classify` → `GuardianManifestUpdater.scanUpserts` → `store.upsert`. Nothing is written into the library; state is `Application Support/Chronoframe/guardian/<libraryUUID>/` (`GuardianPaths.swift`).
- **Probe.** Walks with `MediaDiscovery.enumerateMediaFiles` (companions are not media), hashes with `FileIdentityHasher` (BLAKE2b), de-duplicates hard links by inode, reports `dataless`, `unreadable`, `changedDuringScan`, and sets `partialScan` on any directory issue (`GuardianLibraryProbe.swift:59–86`).
- **Classifier.** No manifest entry, or an `unprotected`/`retired` entry → `.new` with `trustState .unprotected`. `trusted` + same digest → `.verified`; different digest → `.corrupt` (size and mtime unchanged) or `.modified`, `trustState .changedPendingReview`. `changedPendingReview` stays `changedPendingReview` whatever the bytes are; it reads `.verified` if the bytes match the baseline again. Missing entries are reported only on a complete scan and never for `retired` (`GuardianIntegrityClassifier.swift:9–60, :120–170`).
- **Updater.** `scanUpserts` never produces `trusted`; it records new files as `unprotected`, refreshes `lastVerifiedAt` only on `.verified`, and demotes `trusted` → `changedPendingReview` keeping the baseline digest. So after a change, `entry.lastVerifiedAt` is the last time that file still matched: exactly "date last verified" (`GuardianManifestUpdater.swift:23–80`).
- **`accept` covers a first baseline of a whole folder.** `accept(relativePaths:report:manifest:now:)` promotes any listed path whose finding is `.verified/.corrupt/.modified/.new` and has an `observedIdentity`, with provenance `.userAccepted` and `lastVerifiedAt = now`. On a fresh library every hashed file is `.new` with an observed identity, so passing all of them baselines the whole folder in one call. It does **not** itself refuse a changed trusted file or a partial scan; those refusals are this plan's job (C-02).
- **`seedTrusted`** promotes a path only when its observed identity equals a supplied provenance identity exactly (`GuardianManifestUpdater.swift:119–150`).
- **No "found" date exists.** The manifest has `firstObservedAt` and `lastVerifiedAt` but nothing records when a change was first detected. This plan adds a change log beside the manifest (C-03) instead of changing the manifest schema.
- **Receipts.** `RevertReceipt { schemaVersion?, timestamp?, status?, totalJobs?, transfers: [{source, dest, hash}], runID? }`, `maxSupportedSchemaVersion = 3` (`RevertExecutor.swift:29–80`). `hash` is `FileIdentity.rawValue` = `"<size>_<digest>"` (`EngineDomainModels.swift:4–30`), the same BLAKE2b identity Guardian uses. Organize receipts are `<dest>/.organize_logs/audit_receipt_*.json`. `RevertExecutor.loadReceipt` reads with `Data(contentsOf:)` (follows links); `DestinationMetadataFile.openForReading(at:expecting:)` opens without following links (`DestinationMetadataFile.swift:38`).
- **Scheduling.** `GuardianScheduler` (pure) and `GuardianFileSchedulePersistence` (`schedule.json` per library) exist; `GuardianStore.runDueScrubIfNeeded` is never called from the app today. Preferences `guardianAutoScrubEnabled` etc. exist (`PreferencesStore.swift:144–177`) but belong to the hidden Guardian workspace.
- **App wiring.** `AppState` owns `guardianStore` (`AppState.swift:273`), derives a path-keyed library UUID in `UserDefaults` (`guardianLibraryIdentity(for:)`, `:1300–1311`, private), and holds a destination security scope during a scan (`:1322–1330`). `GuardianView` is reachable only via `.guardian`.
- **No CSV save precedent.** No `NSSavePanel` in `ChronoframeApp`; the dry-run CSV is written by the engine into `.organize_logs`.
- **find-and-account (refreshed 2026-12-05).** PR #315 adds `run_outcome_*.json` Copy Summaries and the lookup index. They are derived from the same receipts, live in the same `.organize_logs` folder, and are named differently from `audit_receipt_*.json`; this plan still reads receipts only (D-GVF-05, D-GVF-153) and C-12 pins that the reader ignores them. Since #299, companions (`.xmp`, `.aae`) are ordinary receipt entries, so `receiptProvenance` can map sidecar paths that the probe never reports; C-12 pins that they are never counted as matches.
- **Verify covers photos and videos only (verified 2026-12-05).** The probe walks `MediaDiscovery.enumerateMediaFiles` (extensions from `MediaLibraryRules`, `MediaDateResolver.swift:5–14`); companions are not media. The built copy never says this (C-08 A).

## Safety-critical in this plan

Every changed line must trace to a contract item; the orchestrator reads the full diff:
- `ChronoframeCore/GuardianVerifyBaseline.swift` (decides what may become trusted).
- `ChronoframeAppCore/Services/SwiftGuardianVerifyEngine.swift` (writes the manifest and change log).
- `ChronoframeAppCore/Stores/GuardianVerifyStore.swift` (the CSV write and its location refusal).
- No existing `Guardian*.swift` file under `ChronoframeCore/` is edited by this plan. `GuardianPaths.swift` gains one accessor only (C-06).

## C-01 Capability and navigation — `ChronoframeCore/GuardianVerifyCapability.swift` (new), `ProfileModels.swift` (WP-01)

```swift
public enum GuardianVerifyCapability {
    #if DEBUG
    public nonisolated(unsafe) static var isEnabledOverride: Bool?
    #endif
    public static var isEnabled: Bool {
        #if DEBUG
        if let isEnabledOverride { return isEnabledOverride }
        #endif
        return true
    }
}
```
- A new flag, **on in release** (owner answer 2026-12-02, reaffirmed 2026-12-05, D-GVF-01). `isEnabledOverride` exists only so tests can hide the workspace. No existing `*Capability` value changes.
- **What ships Verify.** Merging `feature/guardian-verify` to `main` ships it: the release value of `GuardianVerifyCapability.isEnabled` is `true`, so the Verify sidebar item appears in the next build. `GuardianCapability.isEnabled` stays `false` and nothing in this plan edits it, so the hidden Guardian workspace, mirror and restore stay unreachable. The only way to hold Verify back is to change the one `return true` in this file to `false` (or `#if DEBUG`), as NAS does; no agent does that and no agent flips either flag. Owner rows H-GVF-1 to H-GVF-11 are therefore **pre-merge** checks.
- `SidebarDestination` gains `case verify` (raw value `"verify"`). `primaryNavigationCases` appends `.verify` directly after `.deduplicate` when `GuardianVerifyCapability.isEnabled`; NAS and Guardian keep their own gates and order after it. `title` "Verify"; `subtitle` "Check your archive for changed or missing files"; any other per-case property copies `.deduplicate`'s shape.
- `.guardian` stays gated by `GuardianCapability.isEnabled` (unchanged, `false`). Verify never links to it.

## C-02 Baseline planning and receipt provenance — `ChronoframeCore/GuardianVerifyBaseline.swift` (new, pure except the reader) (WP-01)

```swift
public struct GuardianVerifyBaselinePlan: Equatable, Sendable {
    public let isComplete: Bool                 // !report.partialScan
    public let startTrackingPaths: Set<String>  // eligible: see rule 1
    public let alreadyTrustedCount: Int         // findings .verified with trustState .trusted
    public let heldForReviewCount: Int          // findings whose trustState is .changedPendingReview (any status)
    public let couldNotReadCount: Int           // .dataless, .unreadable, .changedDuringScan
    public var hasBaseline: Bool { alreadyTrustedCount + heldForReviewCount > 0 }
}

public enum GuardianVerifyBaseline {
    public static func plan(
        report: GuardianIntegrityReport,
        manifest: [String: GuardianManifestEntry]
    ) -> GuardianVerifyBaselinePlan

    /// Path → identity from completed Organize receipts, keyed like the manifest.
    public static func receiptProvenance(
        receipts: [RevertReceipt],
        libraryRoot: URL
    ) -> [String: FileIdentity]
}

public struct GuardianVerifyReceiptReader: Sendable {
    public struct Result: Equatable, Sendable {
        public let receipts: [RevertReceipt]
        public let skippedCount: Int            // link, unreadable, malformed, newer schema, not COMPLETED
    }
    public init()
    public func loadCompletedOrganizeReceipts(libraryRoot: URL) -> Result
}
```
Rules:
1. A path is in `startTrackingPaths` only when its finding is `.new`, has an `observedIdentity`, and its manifest entry is absent, `unprotected` or `retired`. A path whose entry is `trusted` or `changedPendingReview` is **never** eligible, whatever its status (INV-GVF-A).
2. `isComplete == false` → `startTrackingPaths` is empty (a partial scan never changes trust, INV-23).
3. `receiptProvenance`: only receipts with `status == "COMPLETED"`; each `dest` is mapped with `GuardianPathNormalization.relativeKey(of:underRoot:)`; a `dest` outside the root, a `hash` that does not parse as `FileIdentity`, or a path two receipts map to different identities is dropped (fail closed).
4. The reader lists `<libraryRoot>/.organize_logs/` entries whose name starts with `audit_receipt_` and ends `.json` (so `dedupe_audit_receipt_*` and `reorganize_audit_receipt_*` are excluded), skips anything `lstat` reports as not a regular file, opens with `DestinationMetadataFile.openForReading`, decodes `RevertReceipt`, and skips (counting) a `schemaVersion` above `RevertReceipt.maxSupportedSchemaVersion`. It never creates, writes or renames anything. A missing `.organize_logs` is an empty result, not an error.

## C-03 Change log — `ChronoframeCore/GuardianVerifyReport.swift` (new, pure) (WP-02)

```swift
public struct GuardianVerifyChange: Equatable, Codable, Sendable {
    public let relativePath: String
    public let status: GuardianIntegrityStatus   // .corrupt, .modified or .missing only
    public let firstFoundAt: Date
    public let lastSeenAt: Date
}

public struct GuardianVerifyChangeLog: Equatable, Codable, Sendable {
    public static let currentVersion = 1
    public let version: Int
    public let changes: [String: GuardianVerifyChange]
    public init(version: Int = GuardianVerifyChangeLog.currentVersion, changes: [String: GuardianVerifyChange] = [:])
    public func updated(
        report: GuardianIntegrityReport,
        manifest: [String: GuardianManifestEntry],   // after scanUpserts
        now: Date
    ) -> GuardianVerifyChangeLog
    public func removing(_ relativePaths: Set<String>) -> GuardianVerifyChangeLog
}
```
`updated` rules:
1. A finding with status `.corrupt`, `.modified` or `.missing` and `trustState == .changedPendingReview` is recorded: `firstFoundAt` is kept from an existing record (even if the status moved between corrupt, modified and missing), else `now`; `status` and `lastSeenAt` take this scan's values.
2. A finding `.verified` (bytes match the baseline again) removes its record.
3. A record whose manifest entry is now `trusted` or `retired`, or absent, is removed.
4. A path absent from the report (partial scan, or not reached) and a finding with an ambiguous status keep their record unchanged.
5. Changes to `unprotected` files are never recorded (no baseline to compare).

## C-04 Report rows and CSV — `ChronoframeCore/GuardianVerifyReport.swift` (WP-02)

```swift
public enum GuardianVerifyRowKind: String, Codable, Sendable, CaseIterable {
    case changed, missing, couldNotCheck, notTracked
}

public struct GuardianVerifyRow: Equatable, Sendable {
    public let relativePath: String
    public let kind: GuardianVerifyRowKind
    public let status: GuardianIntegrityStatus   // the finding's own status, for the detail text
    public let lastVerifiedAt: Date?             // manifest entry lastVerifiedAt
    public let foundAt: Date?                    // change log firstFoundAt (changed / missing only)
}

public struct GuardianVerifySummary: Equatable, Sendable {
    public let checkedAt: Date
    public let unchanged: Int        // .verified with trustState .trusted
    public let changed: Int          // rows .changed
    public let missing: Int          // rows .missing
    public let couldNotCheck: Int
    public let notTracked: Int
    public let isComplete: Bool
}

public enum GuardianVerifyReportBuilder {
    public static func build(
        report: GuardianIntegrityReport,
        manifest: [String: GuardianManifestEntry],
        changeLog: GuardianVerifyChangeLog
    ) -> (summary: GuardianVerifySummary, rows: [GuardianVerifyRow])
}

public enum GuardianVerifyCSV {
    public static let header = "path,status,detail,last_verified,change_found"
    public static func render(rows: [GuardianVerifyRow]) -> String
}
```
- Kind mapping: `.corrupt`/`.modified` with `changedPendingReview` → `changed`; `.missing` with `changedPendingReview` → `missing`; `.dataless`/`.unreadable`/`.changedDuringScan` → `couldNotCheck`; `.new` → `notTracked`; `.verified` produces no row (counted in `unchanged` only when `trustState == .trusted`; a `.verified` finding with `changedPendingReview` is also unchanged and its change-log record is gone per C-03 rule 2).
- Row order: `changed`, `missing`, `couldNotCheck`, `notTracked`; within a kind by `relativePath` ascending.
- CSV: UTF-8, `\n` line ends, header row exactly as above, one line per row in row order. `status` is the kind's raw value; `detail` is the `GuardianIntegrityStatus` raw value; dates ISO 8601 UTC with `Z` (`ISO8601DateFormatter` default options), empty when nil. Fields are quoted when they contain `,`, `"`, `\n` or `\r`, with `"` doubled. A field starting with `=`, `+`, `-`, `@`, tab or carriage return is prefixed with `'` before quoting (spreadsheet formula injection). Header and tokens are English and stable for scripts (D-GVF-12).

## C-05 Engine — `ChronoframeAppCore/Services/GuardianVerifyEngine.swift`, `SwiftGuardianVerifyEngine.swift` (new) (WP-03)

```swift
public struct GuardianVerifyOutcome: Equatable, Sendable {
    public let report: GuardianIntegrityReport
    public let summary: GuardianVerifySummary
    public let rows: [GuardianVerifyRow]
    public let baseline: GuardianVerifyBaselinePlan
    public let receiptMatchCount: Int          // startTrackingPaths whose identity equals receipt provenance
}

public struct GuardianVerifyTrackingResult: Equatable, Sendable {
    public let trackedFromReceipts: Int
    public let trackedAsToday: Int
    public let heldForReview: Int
    public let trackedAt: Date
}

public enum GuardianVerifyEngineError: LocalizedError, Equatable {
    case incompleteScan          // tracking refused after a partial scan
    case nothingToTrack
    case failed                  // any I/O or store failure; never raw text
    public var errorDescription: String? { get }  // CoreL10n, C-08
}

public protocol GuardianVerifyEngine: Sendable {
    func verify(libraryURL: URL, libraryIdentity: GuardianLibraryIdentity,
                isCancelled: @escaping @Sendable () -> Bool) async throws -> GuardianVerifyOutcome
    func startTracking(libraryURL: URL, outcome: GuardianVerifyOutcome,
                       libraryIdentity: GuardianLibraryIdentity) async throws -> GuardianVerifyTrackingResult
    func markExpected(relativePaths: Set<String>, outcome: GuardianVerifyOutcome,
                      libraryIdentity: GuardianLibraryIdentity) async throws
}
```
`SwiftGuardianVerifyEngine` (`public init()`; injectable `GuardianLibraryProbe`, receipt reader and clock for tests through an internal init):
- **verify:** exactly `SwiftGuardianEngine.scan`'s pipeline (probe, classify, `scanUpserts`, upsert); then load the change log (missing or undecodable file → empty log), `updated(report:manifest:now:)` against the manifest reloaded after the upsert, write it; read receipts and compute `receiptMatchCount`; build the summary and rows with `GuardianVerifyReportBuilder`; return. A cancelled probe throws `CancellationError` and writes nothing after the probe.
- **startTracking:** throws `.incompleteScan` if `!outcome.baseline.isComplete`, `.nothingToTrack` if `startTrackingPaths` is empty. Reloads the manifest and recomputes `GuardianVerifyBaseline.plan` against it (the eligibility check is repeated at write time, not trusted from the caller). Seeds with `seedTrusted(provenanceDigests:)` restricted to eligible paths, then `accept(relativePaths: eligible − seeded)`. Upserts both in one `upsert` call. Never passes a non-eligible path to either helper (INV-GVF-A).
- **markExpected:** only paths whose row in `outcome.rows` is `.changed` (→ `accept`) or `.missing` (→ `acknowledgeDeletions`); any other path is ignored. Then `changeLog.removing(paths)` and write.
- **Writes:** the manifest through `GuardianManifestStore` and the change log through `ReceiptDurability.durablyWrite` to `GuardianPaths.verifyChangeLogURL(for:)`; both in Application Support. Before any write the engine refuses (`.failed`) when the state directory is inside the library root (`GuardianMultiRootLock.pathsOverlap` on canonical paths). It never opens a library file for writing and never touches `.organize_logs`.
- No mirror or restore type is referenced in either file.

`GuardianPaths` gains only: `public static func verifyChangeLogURL(for identity: GuardianLibraryIdentity) -> URL` → `stateDirectory(for:)/verify_changes.json`.

## C-06 Store — `ChronoframeAppCore/Stores/GuardianVerifyStore.swift` (new), `PreferencesStore.swift` (WP-04)

```swift
public protocol GuardianVerifyNotifying: Sendable {
    func notifyVerifyFindings(folderName: String, changed: Int, missing: Int)
}

@MainActor
public final class GuardianVerifyStore: ObservableObject {
    public enum Phase: Equatable { case noFolder, idle, checking, tracking }
    @Published public private(set) var phase: Phase
    @Published public private(set) var libraryURL: URL?
    @Published public private(set) var libraryIdentity: GuardianLibraryIdentity?
    @Published public private(set) var outcome: GuardianVerifyOutcome?
    @Published public private(set) var trackingResult: GuardianVerifyTrackingResult?
    @Published public private(set) var scheduleState: GuardianScheduleState
    @Published public private(set) var statusMessage: String?     // plain, never raw error text
    @Published public var selectedPaths: Set<String>

    public init(engine: any GuardianVerifyEngine,
                scheduler: GuardianScheduler = GuardianScheduler(),
                schedulePersistence: any GuardianSchedulePersisting = GuardianFileSchedulePersistence(),
                notifier: (any GuardianVerifyNotifying)? = nil,
                writeExport: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) })

    public func configure(libraryIdentity: GuardianLibraryIdentity, libraryURL: URL)
    public func clearFolder()
    public func verify() async
    public func cancel()
    public func startTracking() async
    public func markSelectedExpected() async
    public func exportCSV(to destination: URL) -> Bool
    @discardableResult
    public func runDueCheckIfNeeded(interval: TimeInterval, enabled: Bool, now: Date = Date()) async -> Bool
    public var canStartTracking: Bool    // outcome?.baseline.isComplete && !startTrackingPaths.isEmpty
    public var canMarkExpected: Bool     // selection non-empty and every selected path is a .changed or .missing row
}
```
- `configure` with a different identity clears `outcome`, `trackingResult`, `selectedPaths` and `statusMessage`, then loads that library's schedule state.
- `verify` sets `.checking`, calls the engine off the main actor, stores the outcome, clears selection, sets `.idle`. Partial scan → `statusMessage` = the incomplete text (C-08). Error → the failure text.
- `startTracking` sets `.tracking`; on success stores `trackingResult` and sets `outcome = nil` (the next check compares against the new record). Errors map to `GuardianVerifyEngineError.errorDescription`.
- `markSelectedExpected` passes only the selection; on success re-runs `verify()`.
- `exportCSV` refuses (returns false, sets the "outside the archive folder" message) when `destination`'s canonical parent path equals or is inside the canonical library path (`GuardianMultiRootLock.canonicalPath`); otherwise writes `GuardianVerifyCSV.render(rows:)` as UTF-8 through `writeExport`; a thrown error sets the save-failure text and returns false.
- `runDueCheckIfNeeded` uses `GuardianScheduler.scrubDecision` with `autoScrubEnabled: enabled`; when `.run` and a folder with a baseline is configured, runs `verify()`, then `advance(succeeded: outcome?.summary.isComplete == true)` and persists. If the finished check has `changed + missing > 0`, calls the notifier. Never calls `startTracking` or `markSelectedExpected`.
- `PreferencesStore` gains `verifyAutoCheckEnabled: Bool` (key `verifyAutoCheckEnabled`, default `false`) and `verifyCheckIntervalSeconds: Int` (key `verifyCheckIntervalSeconds`, default 604 800, allowed 604 800 or 2 592 000; any other stored value reads as 604 800). The Guardian preferences are untouched.

## C-07 App — Verify workspace (WP-05)

- **Files:** `ChronoframeApp/Views/Verify/VerifyView.swift` (new), `ChronoframeApp/Views/Verify/VerifyCopy.swift` (new: every user-facing sentence the view builds from data, through `AppLocalization.format` templates), `AppState.swift`, `GuardianAppSupport.swift`, `SidebarView.swift`, `RootSplitView.swift`, `AccessibilityIdentifiers.swift`, `PluralPhrases.swift`.
- **AppState:** owns `verifyStore = GuardianVerifyStore(engine: SwiftGuardianVerifyEngine(), notifier: GuardianUserNotifier())`; bookmark key `verify.library`; `verifyLibraryPath` = that bookmark's path or `""`; `chooseVerifyFolder()` opens `folderAccessService.chooseFolder` starting at `verifyLibraryPath`, else the Organize destination, stores the bookmark, and configures the store with `guardianLibraryIdentity(for:)` (made `internal`, body unchanged), so Verify and the hidden Guardian share one manifest per folder. `runVerify()`, `startVerifyTracking()`, `markVerifyExpected()` and the scheduled tick hold `scopedAccess(forKeys: ["verify.library"])` for the whole call. `exportVerifyReport()` shows an `NSSavePanel` (default name `Chronoframe Verify <yyyy-MM-dd>.csv`, default directory Documents, content type CSV), holds no library scope, and calls `verifyStore.exportCSV(to:)`. On launch, on `NSApplication.didBecomeActiveNotification`, and every hour while the app runs, if `GuardianVerifyCapability.isEnabled` and `preferencesStore.verifyAutoCheckEnabled`, call `runDueCheckIfNeeded(interval:enabled:)`.
- **Navigation:** `.verify` case in `SidebarView` (inkSecondary tint; progress while `phase == .checking`; no status dot) and `RootSplitView` (`VerifyView(appState:)`). Cancelling on navigation away is not required (a check keeps running).
- **VerifyView** sets `.navigationTitle("Verify")` and shows, top to bottom: folder row (path, "Choose Folder…"); the state block (C-08: no folder / not tracked yet / checking / summary); the findings table (columns File, Status, Last verified, Change found; filter control All, Changed, Missing, Couldn't check, Not tracked; multi-select only on changed and missing rows); actions "Check Now" / "Stop", "Start Tracking This Folder as It Is Today", "Mark as Expected…", "Export List…"; the schedule block (toggle and interval picker). Confirmation dialogs before tracking and before marking expected. Native controls; `Motion` helpers only; no "safe" wording; no mention of mirror, restore, repair or fix.
- `GuardianUserNotifier` gains `GuardianVerifyNotifying` conformance; its existing method is unchanged.

## C-08 User-facing copy (English; German in `strings/`)

Core (`CoreL10n.text`, in the store and engine error):
- "Chronoframe couldn't finish checking this folder. Your files were not changed."
- "Some folders couldn't be read, so this check is incomplete. No file was marked missing and nothing was changed."
- "Some folders couldn't be read, so Chronoframe didn't start tracking. Check that Chronoframe can open the whole folder and try again. Nothing was changed."
- "Every file in this folder is already tracked or waiting for your review. Nothing was changed."
- "Chronoframe couldn't record this folder. Your files were not changed."
- "Choose a location outside the archive folder. Chronoframe doesn't write into the folder it checks."
- "Chronoframe couldn't save the list. Your files were not changed."
- "Chronoframe couldn't update its record for these files. Your files were not changed."

App (views, `VerifyCopy`, `PluralPhrases`, notifier):
- Sidebar: "Verify"; "Check your archive for changed or missing files".
- No folder: "Choose the archive folder to check." Button "Choose Folder…".
- Not tracked yet: "Chronoframe hasn't recorded this folder yet." / "To notice changes later, Chronoframe first records what every file looks like today." / "%@ match Chronoframe's copy receipts and will be tracked from them." (count phrase) / button "Start Tracking This Folder as It Is Today" / note "This records today's state of each file. It can't tell whether a file was already damaged before today."
- Tracking confirm: title "Start tracking this folder?"; message "Chronoframe will record %@ as they are today. Nothing in the folder is changed."; buttons "Start Tracking", "Cancel".
- After tracking: "Tracking %1$@ as of %2$@. The next check compares every file against this record."
- Checking: "Checking files…" / "Nothing in this folder is changed while Chronoframe checks it." / button "Stop".
- Summary: "Last checked %@"; count phrases "%@ unchanged", "%@ changed", "%@ missing", "%@ couldn't be checked", "%@ not tracked yet" (each built from a `PluralPhrases` "1 file"/"%lld files" phrase); all clear: "Every tracked file matches its record."
- Advice under findings: "Restore changed or missing files from your backup. Chronoframe doesn't change or replace files in this folder."
- Row details: "Content changed, date unchanged" (corrupt), "Content and modification date changed" (modified), "Missing", "Couldn't be read" (unreadable), "Not downloaded from iCloud" (dataless), "Changed while being checked" (changedDuringScan), "Not tracked yet" (new); "Never" for a nil date.
- Columns and filters: "File", "Status", "Last verified", "Change found", "All", "Changed", "Missing", "Couldn't check", "Not tracked".
- Mark expected: button "Mark as Expected…"; title "Mark these files as expected?"; message "Chronoframe will record the current state of %@ as correct, and stop expecting files that were removed. Use this only for changes you made on purpose."; buttons "Mark as Expected", "Cancel".
- Export: button "Export List…".
- Schedule: "Check automatically while Chronoframe is open", "Every week", "Every month", "Next check %@".
- Notification: title "Verify found changes"; body "%1$@ in %2$@ changed or went missing since the last check. Nothing in the folder was changed." (count phrase over changed + missing).
- Banned anywhere in Verify: "safe", "healthy", "repair", "fix", "restore from mirror", "Guardian". No key may consist only of punctuation.

### C-08 A — Scope wording: photos and videos (approved 2026-12-05; built by WP-07)

Verify hashes photos and videos only (Facts, "Verify covers photos and videos only"). Four built sentences say "file" where the true scope is narrower, and a reviewer who edits a sidecar or drops a text file into the folder would catch the gap. Revised strings, exact:

| Constant in `VerifyCopy.swift` | Built text (approved 2026-12-02) | Proposed text |
|---|---|---|
| `notTrackedBody` | "To notice changes later, Chronoframe first records what every file looks like today." | "To notice changes later, Chronoframe first records what every photo and video looks like today." |
| `trackingNote` | "This records today's state of each file. It can't tell whether a file was already damaged before today." | "This records today's state of each photo and video. It can't tell whether a file was already damaged before today." |
| `trackedTemplate` | "Tracking %1$@ as of %2$@. The next check compares every file against this record." | "Tracking %1$@ as of %2$@. The next check compares every tracked photo and video against this record." |
| `allClear` | "Every tracked file matches its record." | "Every tracked photo and video matches its record." |

One new string, `scopeNote`, shown under the summary line and in the not-tracked block, never in a notification: "Verify checks photos and videos. Other files in the folder, including edit sidecars such as .xmp, aren't checked." Count phrases ("%@ unchanged" and the rest) keep "files" through `PluralPhrases` and are not changed. The Core strings and German for the revised keys are added by WP-07 under `strings/`; the old keys stay in the catalogs (baseline keys are never removed, root `CLAUDE.md`).

## C-09 Invariant INV-GVF-A (added to `AGENTS.md` at G1)

> **INV-GVF-A:** Verify (scrub-only Guardian) never writes the folder it checks and never re-blesses a change. Its only writes are the Guardian manifest, the Verify change log and the schedule under Application Support, and a CSV the user saves outside the checked folder (a location inside it is refused). "Start tracking this folder as it is today" and receipt seeding run only after a complete scan and promote only files that have no trusted baseline (status new, entry absent, unprotected or retired); a changed, missing or pending-review file keeps its baseline digest until the user marks that file as expected. Mirror and restore are not reachable from Verify; `script/check_verify_never_reaches_mirror_or_restore.sh` fails CI if a Verify source file names them.

Tagged tests (`// AGENTS-INVARIANT: 33`): see `IMPLEMENTATION_PLAN.md` WP-01, WP-03, WP-04. INV-23 tags are added where a test proves the scrub read-only (WP-03).

**Working id.** On `feature/guardian-verify` the invariant is written as `INV-33` in `AGENTS.md` (line 80 of the branch), tagged `// AGENTS-INVARIANT: 33` in `ChronoframeCoreGuardianVerifyBaselineTests.swift` (4), `GuardianVerifyStoreTests.swift` (7) and `SwiftGuardianVerifyEngineTests.swift` (8), and named in source comments (`VerifyView.swift`, `SwiftGuardianVerifyEngine.swift`, `GuardianVerifyStore.swift` ×2, `GuardianVerifyBaseline.swift`), in the guard script's message and in `docs/SAFETY_AND_RECOVERY.md` (the Verify subsection). The plan files use INV-GVF-A. **Nobody renumbers during the build.** At merge the owner picks the number N and runs one replacement over exactly those files (`git grep -n "INV-33\|INVARIANT: 33"` lists them), then `script/check_agents_invariants_have_tests.sh`. Ids are permanent once merged and never reused.

## C-10 Guard script — `script/check_verify_never_reaches_mirror_or_restore.sh` (new, G1)

Fails (exit 1, printing file and line) when any of `ui/Sources/**/GuardianVerify*.swift`, `ui/Sources/ChronoframeAppCore/Services/SwiftGuardianVerifyEngine.swift` or `ui/Sources/ChronoframeApp/Views/Verify/*.swift` contains `GuardianMirror`, `GuardianRestore`, `runMirror`, `runRestore`, `planMirror`, `planRestore`, `prepareRestore` or `SidebarDestination.guardian`/`.guardian` as a navigation target. Wired into `.github/workflows/ci.yml` beside `check_guardian_restore_verified` and into `cf_swift.sh guards`.

## C-11 Surface kept stable for B12 (revised proposal 2026-12-05; no code in this plan)

B12 (Shortcuts "Verify Archive", `next-half/README.md`) will call Verify without the workspace in front. This plan builds no intent and adds no public API for it. It only commits to keeping these stable so B12 needs no change to Verify:
- `GuardianVerifyEngine.verify(libraryURL:libraryIdentity:isCancelled:)` returns `GuardianVerifyOutcome` with `summary` (counts, `checkedAt`, `isComplete`) and `rows` (`relativePath`, `kind`, `lastVerifiedAt`, `foundAt`). Everything an intent returns can be built from those.
- `GuardianVerifyCSV.header` and the English status tokens (`changed`, `missing`, `couldNotCheck`, `notTracked`) are script-stable (D-GVF-12). Changing either is a breaking change and needs its own decision.
- A check reached from outside the app must hold the same security-scoped access the app does (`scopedAccess(forKeys: ["verify.library"])`, C-07) and must never call `startTracking` or `markExpected`. B12's plan decides whether an intent may run when the folder bookmark cannot be resolved without the app in front; it must not start a check on a folder the user never chose in the Verify workspace.
- `startTracking` and `markExpected` stay review-gated: only the app's confirmation dialogs call them.

## C-12 Interplay pins with find-and-account (tests only, WP-08)

Production code does not change. Two behaviours that the merge with #315 makes reachable are pinned by tests:
1. The receipt reader (C-02 rule 4) lists only names that start `audit_receipt_` and end `.json`. A `run_outcome_<stem>.json` Copy Summary, a `lookup`-style file or a `.spool` in `.organize_logs` is never opened, and is not counted in `skippedCount`.
2. `receiptProvenance` may contain keys for `.xmp` and `.aae` companions copied by Organize. The probe never reports those paths, so they never reach `startTrackingPaths`; `receiptMatchCount` counts only paths that are in `startTrackingPaths`.
Both are expected to pass the first time they run (they pin existing behaviour). The implementer says so in its report instead of faking a failing run.
