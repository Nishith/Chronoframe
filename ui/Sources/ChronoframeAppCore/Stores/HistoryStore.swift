#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import Combine

@MainActor
public final class HistoryStore: ObservableObject {
    @Published public private(set) var entries: [RunHistoryEntry]
    @Published public private(set) var transferredSources: [TransferredSourceRecord]
    @Published public private(set) var destinationRoot: String
    @Published public private(set) var lastRefreshError: String?
    @Published public private(set) var needsFolderAccess = false
    @Published public private(set) var reconnectError: String?
    /// Called with the final entry list and the destination root once a load has
    /// published them, while the destination scope is still open. nil by default.
    public var onEntriesLoaded: (@MainActor ([RunHistoryEntry], String) async -> Void)?
    private var refreshGeneration = 0
    /// The newest disk scan of each folder. The next one of the same folder waits
    /// for it: both take the destination lock, so an overlapping one would be
    /// refused while this one's result is already superseded, and neither would be
    /// shown. A scan of another folder never waits for a slow drive.
    private var lastScans: [String: Task<LoadOutcome, Never>] = [:]
    private var destinationScopeProvider: (@MainActor (String) -> SecurityScopedFolderAccess?)?
    private let indexer: any RunHistoryIndexing
    private let transferredSourcesLog: TransferredSourcesLog
    private let trashItem: (URL) throws -> Void

    private struct LoadOutcome: Sendable {
        var entries: [RunHistoryEntry]?
        var errorMessage: String?
        var needsAccess = false
        var sources: [TransferredSourceRecord] = []
    }

    public init(
        entries: [RunHistoryEntry] = [],
        transferredSources: [TransferredSourceRecord] = [],
        destinationRoot: String = "",
        indexer: any RunHistoryIndexing = RunHistoryIndexer(),
        transferredSourcesLog: TransferredSourcesLog = TransferredSourcesLog(),
        trashItem: @escaping (URL) throws -> Void = { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    ) {
        self.entries = entries
        self.transferredSources = transferredSources
        self.destinationRoot = destinationRoot
        self.lastRefreshError = nil
        self.indexer = indexer
        self.transferredSourcesLog = transferredSourcesLog
        self.trashItem = trashItem
    }

    public func refresh(destinationRoot: String) async {
        setDestinationRoot(destinationRoot)
        await loadEntries()
    }

    public func setDestinationScopeProvider(_ provider: @escaping @MainActor (String) -> SecurityScopedFolderAccess?) {
        destinationScopeProvider = provider
    }

    public func reportReconnectError(_ message: String?) {
        reconnectError = message
    }

    /// Records the active destination and clears the in-memory lists. Cheap
    /// (no disk I/O), so callers that must reflect the new root immediately
    /// can call this synchronously and offload `loadEntries()` to a Task.
    public func setDestinationRoot(_ destinationRoot: String) {
        // Validate the incoming root BEFORE clobbering the prior state.
        // Phase 1 finding #4: calling this with "" (profile-clear /
        // setup-clear flows) must not wipe a previously-loaded valid root that
        // downstream callers rely on as the implicit "where receipts live" handle.
        let trimmed = destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard trimmed != self.destinationRoot else { return }

        refreshGeneration += 1
        self.destinationRoot = trimmed
        self.entries = []
        self.transferredSources = []
        self.lastRefreshError = nil
        self.needsFolderAccess = false
        self.reconnectError = nil
    }

    /// Reads run-history artifacts and the transferred-sources log for the
    /// current `destinationRoot`. The disk scan runs off the main actor so a
    /// slow or network destination can't freeze the UI.
    public func loadEntries() async {
        let trimmed = destinationRoot
        guard !trimmed.isEmpty else { return }
        refreshGeneration += 1
        let generation = refreshGeneration
        let scope = destinationScopeProvider?(trimmed)
        defer { scope?.close() }

        let indexer = self.indexer
        let log = self.transferredSourcesLog
        let previousScan = lastScans[trimmed]
        let scan = Task.detached(priority: .userInitiated) { [weak self] () -> LoadOutcome in
            _ = await previousScan?.value
            // Superseded while it waited: a newer load reads the folder instead.
            guard await self?.refreshGeneration == generation else { return LoadOutcome() }
            var entries: [RunHistoryEntry]?
            var errorMessage: String?
            var needsAccess = false
            do {
                let rootURL = URL(fileURLWithPath: trimmed, isDirectory: true)
                // Taking the lock makes the log directory, and a deleted folder with it. A drive
                // that isn't connected still goes through the lock, which reports it.
                let logs = rootURL.appendingPathComponent(".organize_logs").path
                let wasDeleted = SourceReachability.checkFolder(ofFileAtPath: logs) == .missing(volumeGone: false)
                let lease = wasDeleted ? nil : try DestinationOperationLock.acquire(
                    destinationRoot: rootURL,
                    surface: "run history",
                    operation: "recovery"
                )
                defer { lease?.release() }
                if lease != nil {
                    _ = DestinationRecovery.recoverAndReconcile(destinationRoot: rootURL)
                }
                entries = try indexer.index(destinationRoot: trimmed)
            } catch {
                errorMessage = UserFacingErrorMessage.message(for: error, context: .history)
                needsAccess = Self.isFolderAccessError(error)
            }
            let sources = log.load(destinationRoot: trimmed)
            return LoadOutcome(entries: entries, errorMessage: errorMessage, needsAccess: needsAccess, sources: sources)
        }
        lastScans[trimmed] = scan
        let outcome = await scan.value
        if lastScans[trimmed] == scan { lastScans[trimmed] = nil }

        guard destinationRoot == trimmed, generation == refreshGeneration else { return }

        if let entries = outcome.entries {
            self.entries = entries
            self.lastRefreshError = nil
            self.needsFolderAccess = false
            self.reconnectError = nil
            self.transferredSources = outcome.sources
            #if canImport(CoreSpotlight)
            SpotlightIndexer.indexHistoryEntries(entries)
            #endif
            await onEntriesLoaded?(entries, trimmed)
        }
        if let errorMessage = outcome.errorMessage {
            self.lastRefreshError = errorMessage
            self.needsFolderAccess = outcome.needsAccess
        }
    }

    nonisolated private static func isFolderAccessError(_ error: Error, depth: Int = 0) -> Bool {
        guard depth < 5 else { return false }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain, [Int(EACCES), Int(EPERM)].contains(ns.code) { return true }
        if ns.domain == NSCocoaErrorDomain,
           [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(ns.code) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return isFolderAccessError(underlying, depth: depth + 1)
        }
        return false
    }

    /// Records a successful transfer in the per-destination JSON log and
    /// refreshes the in-memory `transferredSources` list.
    public func recordSuccessfulTransfer(sourcePath: String, destinationRoot: String, copiedCount: Int) {
        let trimmedSource = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDest = destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty, !trimmedDest.isEmpty else { return }

        let scope = destinationScopeProvider?(trimmedDest)
        defer { scope?.close() }
        transferredSources = transferredSourcesLog.recordTransfer(
            sourcePath: trimmedSource,
            destinationRoot: trimmedDest,
            copiedCount: copiedCount
        )
    }

    /// The records that can be used as a source again. `transferredSources`
    /// also counts files that belong to no chosen folder.
    public var reusableSources: [TransferredSourceRecord] {
        transferredSources.filter(\.isReusableFolder)
    }

    /// Records a copy from several folders or dropped items, which were staged
    /// together. The staging folder is never recorded: each chosen folder is,
    /// with the files the Copy Summary lists as copied from inside it, and any
    /// other copied file is counted without a folder.
    public func recordStagedTransfer(
        chosenItems: [String],
        outcomeRecordPath: String?,
        destinationRoot: String,
        copiedCount: Int
    ) async {
        let trimmedDest = destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDest.isEmpty else { return }
        let scope = destinationScopeProvider?(trimmedDest)
        defer { scope?.close() }

        let log = self.transferredSourcesLog
        let records = await Task.detached(priority: .userInitiated) { () -> [TransferredSourceRecord] in
            let counts = Self.stagedCounts(
                chosenItems: chosenItems,
                outcomeRecordPath: outcomeRecordPath,
                copiedCount: copiedCount
            )
            return log.recordTransfers(
                counts.map { (sourcePath: $0.path, copiedCount: $0.count) },
                destinationRoot: trimmedDest
            )
        }.value

        if self.destinationRoot == trimmedDest {
            transferredSources = records
        }
    }

    /// How many copied files each chosen folder holds. The counts add up to
    /// `copiedCount`, so the archived total is right even without a readable
    /// Copy Summary.
    nonisolated private static func stagedCounts(
        chosenItems: [String],
        outcomeRecordPath: String?,
        copiedCount: Int
    ) -> [(path: String, count: Int)] {
        func normalized(_ path: String) -> String {
            URL(fileURLWithPath: path).standardizedFileURL.path.precomposedStringWithCanonicalMapping
        }
        func resolvedNormalized(_ path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path.precomposedStringWithCanonicalMapping
        }

        // Build candidate prefix pairs once for chosenItems (zero per-file disk I/O
        // while scanning outcome items, and still matches folders whose drive
        // disconnected or whose source scope is no longer open).
        let candidatePrefixes: [[String]] = chosenItems.map { path in
            let raw = normalized(path)
            let resolved = resolvedNormalized(path)
            return raw == resolved ? [raw + "/"] : [raw + "/", resolved + "/"]
        }
        var found = [Int](repeating: 0, count: chosenItems.count)
        if let outcomeRecordPath,
           let record = try? RunOutcomeRecordIO.read(at: URL(fileURLWithPath: outcomeRecordPath)) {
            for item in record.items where item.outcome == .copiedVerified {
                let itemPath = normalized(item.sourcePath)
                if let index = candidatePrefixes.firstIndex(where: { prefixes in
                    prefixes.contains(where: { itemPath.hasPrefix($0) })
                }) {
                    found[index] += 1
                }
            }
        }

        var remaining = max(0, copiedCount)
        var counts: [(path: String, count: Int)] = []
        for (index, chosen) in chosenItems.enumerated() {
            let number = found[index]
            let isFolder: Bool
            if number > 0 {
                // At least one copied file lived beneath `chosen/`, so `chosen` is a folder.
                isFolder = true
            } else {
                var isDirectory: ObjCBool = false
                isFolder = FileManager.default.fileExists(atPath: chosen, isDirectory: &isDirectory) && isDirectory.boolValue
            }
            guard isFolder else { continue }
            let count = min(number, remaining)
            remaining -= count
            counts.append((chosen, count))
        }
        if remaining > 0 {
            counts.append((TransferredSourceRecord.unlistedSourcePath, remaining))
        }
        return counts
    }

    /// Removes a source-path record from the per-destination log and updates the list.
    public func removeTransferredSource(_ record: TransferredSourceRecord) {
        let trimmedDest = destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDest.isEmpty else { return }
        let scope = destinationScopeProvider?(trimmedDest)
        defer { scope?.close() }
        transferredSources = transferredSourcesLog.removeRecord(
            sourcePath: record.sourcePath,
            destinationRoot: trimmedDest
        )
    }

    /// Moves the artifact file for `entry` to the Trash and removes it from the in-memory list.
    /// Removes missing entries from the in-memory list because there is nothing left to trash.
    public func remove(entry: RunHistoryEntry) {
        let trimmedDest = destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = trimmedDest.isEmpty ? nil : destinationScopeProvider?(trimmedDest)
        defer { scope?.close() }

        let url = URL(fileURLWithPath: entry.path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            if let index = entries.firstIndex(where: { $0.id == entry.id }) {
                entries.remove(at: index)
                #if canImport(CoreSpotlight)
                SpotlightIndexer.deindexHistoryEntry(path: entry.path)
                #endif
            }
            return
        }

        do {
            try trashItem(url)
            trashRestoreRecord(of: entry)
            if let index = entries.firstIndex(where: { $0.id == entry.id }) {
                entries.remove(at: index)
                #if canImport(CoreSpotlight)
                SpotlightIndexer.deindexHistoryEntry(path: entry.path)
                #endif
            }
        } catch {
            lastRefreshError = UserFacingErrorMessage.withDetails(
                CoreL10n.text("Chronoframe could not move this history item to Trash. Open it in Finder and remove it manually."),
                details: error.localizedDescription
            )
        }
    }

    /// A cleanup's restore record says nothing without its receipt, so it follows
    /// the receipt to the Trash. Call only once the receipt has gone. Best effort:
    /// a record left behind is read by nothing.
    private func trashRestoreRecord(of entry: RunHistoryEntry) {
        guard entry.kind == .dedupeAuditReceipt else { return }
        let record = DeduplicateRestoreRecord.url(for: URL(fileURLWithPath: entry.path))
        guard FileManager.default.fileExists(atPath: record.path) else { return }
        try? trashItem(record)
    }

    /// Moves all artifact files to the Trash and clears the in-memory list.
    public func removeAll() {
        let trimmedDest = destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = trimmedDest.isEmpty ? nil : destinationScopeProvider?(trimmedDest)
        defer { scope?.close() }

        var failedCount = 0
        var removedIDs: Set<UUID> = []
        for entry in entries {
            let url = URL(fileURLWithPath: entry.path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                removedIDs.insert(entry.id)
                continue
            }

            do {
                try trashItem(url)
                trashRestoreRecord(of: entry)
                removedIDs.insert(entry.id)
            } catch {
                failedCount += 1
            }
        }

        entries.removeAll { removedIDs.contains($0.id) }

        if failedCount > 0 {
            lastRefreshError = failedCount == 1
                ? CoreL10n.text("Chronoframe could not move \(failedCount) history item to Trash. Open the destination in Finder and remove them manually.")
                : CoreL10n.text("Chronoframe could not move \(failedCount) history items to Trash. Open the destination in Finder and remove them manually.")
        }
    }
}
