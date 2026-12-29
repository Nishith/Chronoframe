#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

// MARK: - Concrete Verify engine
//
// Verify is the scrub-only slice of Guardian:
//
//   verify         → GuardianLibraryProbe → GuardianIntegrityClassifier
//                    → GuardianManifestUpdater.scanUpserts (persisted)
//                    → GuardianVerifyChangeLog.updated (persisted)
//                    → GuardianVerifyReportBuilder / GuardianVerifyBaseline.plan
//   startTracking  → baseline recomputed against the reloaded manifest, then
//                    seedTrusted (receipt matches) and accept (the rest)
//   markExpected   → accept (changed rows) / acknowledgeDeletions (missing rows)
//
// Every write goes under the Guardian state directory in Application Support: the
// manifest through `GuardianManifestStore`, the change log through
// `ReceiptDurability.durablyWrite`. The checked folder is only ever read, and the
// engine refuses to run when the state directory overlaps it (INV-33).
public struct SwiftGuardianVerifyEngine: GuardianVerifyEngine {
    private let probe: GuardianLibraryProbe
    private let receiptReader: GuardianVerifyReceiptReader
    private let classifier = GuardianIntegrityClassifier()
    private let updater = GuardianManifestUpdater()
    private let clock: @Sendable () -> Date
    private let stateDirectory: @Sendable (GuardianLibraryIdentity) -> URL

    public init() {
        self.init(
            probe: GuardianLibraryProbe(),
            receiptReader: GuardianVerifyReceiptReader(),
            clock: { Date() },
            stateDirectory: { GuardianPaths.defaultStateDirectory(for: $0) }
        )
    }

    init(
        probe: GuardianLibraryProbe,
        receiptReader: GuardianVerifyReceiptReader,
        clock: @escaping @Sendable () -> Date,
        stateDirectory: @escaping @Sendable (GuardianLibraryIdentity) -> URL
    ) {
        self.probe = probe
        self.receiptReader = receiptReader
        self.clock = clock
        self.stateDirectory = stateDirectory
    }

    // MARK: verify

    public func verify(
        libraryURL: URL,
        libraryIdentity: GuardianLibraryIdentity,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> GuardianVerifyOutcome {
        try mapErrors {
            let paths = try resolvePaths(libraryURL: libraryURL, identity: libraryIdentity)
            // A folder that isn't there right now (an unplugged drive) is reported as
            // unavailable; it is never read as "every file went missing".
            guard Self.isDirectory(libraryURL) else { throw GuardianVerifyEngineError.folderUnavailable }

            // The probe is read-only and runs before any state is created, so a
            // cancelled check leaves nothing behind.
            let probed = try probe.probe(libraryRoot: libraryURL, useDropManifest: false, isCancelled: isCancelled)

            if isCancelled() { throw CancellationError() }

            try ensureDirectory(paths.stateDirectory)
            let store = try GuardianManifestStore(url: paths.manifestURL, libraryIdentity: libraryIdentity)
            defer { store.close() }

            let now = clock()
            let manifest = try store.loadKeyed()
            let report = classifier.classify(
                libraryRoot: libraryURL.path,
                manifest: manifest,
                observations: probed.observations,
                partialScan: probed.partialScan,
                now: now
            )
            let upserts = updater.scanUpserts(report: report, manifest: manifest, now: now)
            if !upserts.isEmpty {
                try store.upsert(upserts)
            }

            let reloaded = try store.loadKeyed()
            let changeLog = loadChangeLog(at: paths.changeLogURL)
                .updated(report: report, manifest: reloaded, now: now)
            try writeChangeLog(changeLog, to: paths.changeLogURL)

            let baseline = GuardianVerifyBaseline.plan(report: report, manifest: reloaded)
            let provenance = GuardianVerifyBaseline.resolveReceiptProvenance(
                receipts: receiptReader.loadCompletedOrganizeReceipts(libraryRoot: libraryURL).receipts,
                libraryRoot: libraryURL,
                libraryPaths: Self.relativePaths(of: report)
            ).identities
            var receiptMatchCount = 0
            for finding in report.findings where baseline.startTrackingPaths.contains(finding.relativePath) {
                if let observed = finding.observedIdentity, provenance[finding.relativePath] == observed {
                    receiptMatchCount += 1
                }
            }
            let receiptMismatchCount = GuardianVerifyBaseline.receiptMismatchPaths(
                eligible: baseline.startTrackingPaths,
                provenance: provenance,
                report: report
            ).count

            let built = GuardianVerifyReportBuilder.build(report: report, manifest: reloaded, changeLog: changeLog)
            return GuardianVerifyOutcome(
                report: report,
                summary: built.summary,
                rows: built.rows,
                baseline: baseline,
                receiptMatchCount: receiptMatchCount,
                receiptMismatchCount: receiptMismatchCount
            )
        }
    }

    // MARK: storedCheck

    public func storedCheck(
        libraryURL: URL,
        libraryIdentity: GuardianLibraryIdentity,
        lastSucceededAt: Date?
    ) async throws -> GuardianVerifyStoredCheck? {
        try mapErrors {
            let paths = try resolvePaths(libraryURL: libraryURL, identity: libraryIdentity)
            guard FileManager.default.fileExists(atPath: paths.manifestURL.path) else { return nil }
            let store = try GuardianManifestStore(readingExistingAt: paths.manifestURL)
            defer { store.close() }
            return GuardianVerifyStoredCheck(
                entries: try store.loadAll(),
                changeLog: loadStoredChangeLog(at: paths.changeLogURL),
                lastSucceededAt: lastSucceededAt
            )
        }
    }

    // MARK: startTracking

    public func startTracking(
        libraryURL: URL,
        outcome: GuardianVerifyOutcome,
        libraryIdentity: GuardianLibraryIdentity
    ) async throws -> GuardianVerifyTrackingResult {
        try mapErrors {
            guard outcome.baseline.isComplete else { throw GuardianVerifyEngineError.incompleteScan }
            guard !outcome.baseline.startTrackingPaths.isEmpty else { throw GuardianVerifyEngineError.nothingToTrack }

            let paths = try resolvePaths(libraryURL: libraryURL, identity: libraryIdentity)
            // The outcome must describe the folder being tracked, not another one.
            guard Self.canonicalPath(URL(fileURLWithPath: outcome.report.libraryRoot)) == Self.canonicalPath(libraryURL) else {
                throw GuardianVerifyEngineError.failed
            }
            // A folder that moved, vanished, or disconnected since the scan must
            // fail closed rather than treating `.organize_logs` as absent (INV-33).
            guard Self.isDirectory(libraryURL) else {
                throw GuardianVerifyEngineError.folderUnavailable
            }
            try ensureDirectory(paths.stateDirectory)
            let store = try GuardianManifestStore(url: paths.manifestURL, libraryIdentity: libraryIdentity)
            defer { store.close() }

            // Eligibility is decided again here, against the manifest as it is now.
            let manifest = try store.loadKeyed()
            let plan = GuardianVerifyBaseline.plan(report: outcome.report, manifest: manifest)
            guard plan.isComplete else { throw GuardianVerifyEngineError.incompleteScan }
            let eligible = plan.startTrackingPaths
            guard !eligible.isEmpty else { throw GuardianVerifyEngineError.nothingToTrack }

            let now = clock()
            // A receipt that can't be read is not "no provenance": its files could be
            // ones that changed after Chronoframe copied them, and recording them as
            // they are today would re-bless that change (INV-33). Refuse instead.
            let loadedReceipts = receiptReader.loadCompletedOrganizeReceipts(libraryRoot: libraryURL)
            guard loadedReceipts.skippedCount == 0 else { throw GuardianVerifyEngineError.receiptsUnreadable }
            let resolved = GuardianVerifyBaseline.resolveReceiptProvenance(
                receipts: loadedReceipts.receipts,
                libraryRoot: libraryURL,
                libraryPaths: Self.relativePaths(of: outcome.report)
            )
            // Receipts that exist but can't be placed in this folder (it was renamed or
            // moved and nothing they record is left) are not "no provenance" either.
            if resolved.reason == .conflictingReceipts { throw GuardianVerifyEngineError.receiptsConflict }
            guard !resolved.requiresRefusal else { throw GuardianVerifyEngineError.receiptsDontMatchFolder }
            let provenance = resolved.identities
            let seeded = updater.seedTrusted(
                provenanceDigests: provenance.filter { eligible.contains($0.key) },
                report: outcome.report,
                manifest: manifest,
                now: now
            )
            // A file whose bytes differ from its own receipt changed after Chronoframe
            // copied it. It is recorded against the receipt and held for review, never
            // accepted as it is today (INV-33).
            let mismatched = GuardianVerifyBaseline.receiptMismatchPaths(
                eligible: eligible,
                provenance: provenance,
                report: outcome.report
            )
            let held = GuardianVerifyBaseline.receiptMismatchEntries(
                paths: mismatched,
                provenance: provenance,
                report: outcome.report,
                manifest: manifest,
                now: now
            )
            let accepted = updater.accept(
                relativePaths: eligible
                    .subtracting(seeded.map(\.relativePath))
                    .subtracting(mismatched),
                report: outcome.report,
                manifest: manifest,
                now: now
            )
            let upserts = seeded + held + accepted
            guard !upserts.isEmpty else { throw GuardianVerifyEngineError.nothingToTrack }
            try store.upsert(upserts)

            return GuardianVerifyTrackingResult(
                trackedFromReceipts: seeded.count,
                trackedAsToday: accepted.count,
                heldForReview: plan.heldForReviewCount,
                trackedAt: now,
                alreadyTracked: plan.alreadyTrustedCount,
                receiptMismatches: held.count
            )
        }
    }

    // MARK: markExpected

    public func markExpected(
        relativePaths: Set<String>,
        outcome: GuardianVerifyOutcome,
        libraryIdentity: GuardianLibraryIdentity
    ) async throws {
        try mapErrors {
            var changed = Set<String>()
            var missing = Set<String>()
            for row in outcome.rows where relativePaths.contains(row.relativePath) {
                switch row.kind {
                case .changed: changed.insert(row.relativePath)
                case .missing: missing.insert(row.relativePath)
                case .couldNotCheck, .notTracked: break
                }
            }
            // markExpected has no library URL; the state directory is still checked
            // against the library root the outcome was built from.
            let paths = try resolvePaths(libraryURL: URL(fileURLWithPath: outcome.report.libraryRoot), identity: libraryIdentity)
            guard !changed.isEmpty || !missing.isEmpty else { return }
            try ensureDirectory(paths.stateDirectory)
            let store = try GuardianManifestStore(url: paths.manifestURL, libraryIdentity: libraryIdentity)
            defer { store.close() }

            // Only a file that is still waiting for review can be marked as expected.
            let manifest = try store.loadKeyed()
            func isPendingReview(_ path: String) -> Bool {
                (manifest[path] ?? manifest[GuardianPathNormalization.canonicalKey(path)])?.trustState == .changedPendingReview
            }
            let now = clock()
            let upserts = updater.accept(
                relativePaths: changed.filter(isPendingReview),
                report: outcome.report,
                manifest: manifest,
                now: now
            ) + updater.acknowledgeDeletions(
                relativePaths: missing.filter(isPendingReview),
                report: outcome.report,
                manifest: manifest
            )
            guard !upserts.isEmpty else { return }
            try store.upsert(upserts)

            let changeLog = loadChangeLog(at: paths.changeLogURL).removing(Set(upserts.map(\.relativePath)))
            try writeChangeLog(changeLog, to: paths.changeLogURL)
        }
    }

    // MARK: - State

    /// Canonical relative keys of every file the check saw or expected, for placing
    /// receipts whose recorded folder path is no longer this folder's path.
    private static func relativePaths(of report: GuardianIntegrityReport) -> Set<String> {
        Set(report.findings.map { GuardianPathNormalization.canonicalKey($0.relativePath) })
    }

    private struct StatePaths {
        let stateDirectory: URL
        let manifestURL: URL
        let changeLogURL: URL
    }

    /// Whether a folder would overlap Chronoframe's own Guardian records in
    /// Application Support, so the picker can refuse it before any check runs.
    public static func folderOverlapsAppRecords(_ folder: URL) -> Bool {
        let guardianRoot = RuntimePaths.applicationSupportDirectory()
            .appendingPathComponent("guardian", isDirectory: true)
        return GuardianMultiRootLock.pathsOverlap(canonicalPath(folder), canonicalPath(guardianRoot))
    }

    /// Resolves the state locations and refuses (`.folderContainsAppRecords`) when
    /// they overlap the checked folder, before anything is created.
    private func resolvePaths(libraryURL: URL, identity: GuardianLibraryIdentity) throws -> StatePaths {
        let directory = stateDirectory(identity)
        let libraryPath = Self.canonicalPath(libraryURL)
        let statePath = Self.canonicalPath(directory)
        guard !GuardianMultiRootLock.pathsOverlap(libraryPath, statePath) else {
            throw GuardianVerifyEngineError.folderContainsAppRecords
        }
        return StatePaths(
            stateDirectory: directory,
            manifestURL: directory.appendingPathComponent(GuardianPaths.manifestURL(for: identity).lastPathComponent),
            changeLogURL: directory.appendingPathComponent(GuardianPaths.verifyChangeLogURL(for: identity).lastPathComponent)
        )
    }

    /// `GuardianMultiRootLock.canonicalPath` of the nearest existing ancestor, with the
    /// not-yet-created tail appended, so a state directory that does not exist yet is
    /// still compared by where it would really be created.
    private static func canonicalPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while existing.path != "/", !FileManager.default.fileExists(atPath: existing.path) {
            tail.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var resolved = URL(fileURLWithPath: GuardianMultiRootLock.canonicalPath(existing))
        for component in tail {
            resolved.appendPathComponent(component)
        }
        return resolved.path
    }

    /// `stat` follows a link to the folder itself, as the probe does.
    private static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    private func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func loadChangeLog(at url: URL) -> GuardianVerifyChangeLog {
        loadStoredChangeLog(at: url) ?? GuardianVerifyChangeLog()
    }

    private func loadStoredChangeLog(at url: URL) -> GuardianVerifyChangeLog? {
        guard let data = try? Data(contentsOf: url),
              let log = try? JSONDecoder().decode(GuardianVerifyChangeLog.self, from: data)
        else { return nil }
        return log
    }

    private func writeChangeLog(_ log: GuardianVerifyChangeLog, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try ReceiptDurability.durablyWrite(data: try encoder.encode(log), to: url)
    }

    /// Cancellation and the engine's own errors pass through; anything else is the
    /// plain `.failed` case, so no raw I/O or store text reaches the user.
    private func mapErrors<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as GuardianVerifyEngineError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw GuardianVerifyEngineError.failed
        }
    }
}
