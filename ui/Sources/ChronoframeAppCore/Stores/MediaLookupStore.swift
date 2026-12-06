#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Combine
import Foundation

/// Cross-copy "Find a Photo" (FAA C-06). Owns the lookup index handle, feeds it
/// from History entries, and answers name searches with presence checks. Every
/// file and SQLite operation runs off the main actor; only the destination scope
/// provider, which is main-actor by contract, is called on it.
@MainActor
public final class MediaLookupStore: ObservableObject {
    @Published public private(set) var hits: [MediaLookupHit] = []
    @Published public private(set) var presence: [MediaLookupHit.ID: MediaLookupPresence] = [:]
    @Published public private(set) var isSearching = false
    @Published public private(set) var statusMessage: String?
    /// The name of the last search that ran to an answer; nil before one has,
    /// after a blank name, and after the index failed. A view may say "no match"
    /// only when this equals the name now typed.
    @Published public private(set) var lastCompletedName: String?
    /// True when the last search found more rows than `query.limit`, so the
    /// list is cut off. Cleared whenever the hits are cleared.
    @Published public private(set) var isTruncated = false
    @Published public var query = MediaLookupQuery()

    private static let presenceHitLimit = 200

    private let indexHolder: LazyIndex
    private let presenceChecker: any FilesystemPresenceChecking
    private var destinationScopeProvider: (@MainActor (String) -> SecurityScopedFolderAccess?)?
    private var searchGeneration = 0

    nonisolated public static func defaultIndexURL() -> URL {
        RuntimePaths.applicationSupportDirectory()
            .appendingPathComponent("lookup", isDirectory: true)
            .appendingPathComponent("index.db")
    }

    public init(
        index: @escaping @Sendable () throws -> MediaLookupIndex = { try MediaLookupIndex(url: MediaLookupStore.defaultIndexURL()) },
        presenceChecker: any FilesystemPresenceChecking = POSIXFilesystemPresenceChecker()
    ) {
        self.indexHolder = LazyIndex(factory: index)
        self.presenceChecker = presenceChecker
    }

    public func setDestinationScopeProvider(_ provider: @escaping @MainActor (String) -> SecurityScopedFolderAccess?) {
        destinationScopeProvider = provider
    }

    // MARK: - Search

    /// Looks the name up off-main, publishes the hits, then checks presence for
    /// the first 200 of them, off-main and inside each destination's scope. A
    /// newer search supersedes this one: its results are never published.
    public func search() async {
        searchGeneration += 1
        let generation = searchGeneration
        let lookup = query
        // Ask for one row more than the limit: a surplus row is the only way to
        // tell "exactly limit" from "cut off". The published `query` is untouched.
        let limit = lookup.limit
        var request = lookup
        if limit > 0, limit < Int.max { request.limit = limit + 1 }

        guard !lookup.nameContains.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            hits = []
            presence = [:]
            isTruncated = false
            lastCompletedName = nil
            isSearching = false
            return
        }

        isSearching = true
        let holder = indexHolder
        let result = await Task.detached(priority: .userInitiated) { () -> Result<[MediaLookupHit], Error> in
            Result { try holder.get().search(request) }
        }.value
        guard generation == searchGeneration else { return }

        let found: [MediaLookupHit]
        switch result {
        case let .success(value):
            found = value
        case .failure:
            hits = []
            presence = [:]
            isTruncated = false
            lastCompletedName = nil
            statusMessage = Self.indexFailureMessage
            isSearching = false
            return
        }

        statusMessage = nil
        isTruncated = limit > 0 && found.count > limit
        hits = isTruncated ? Array(found.prefix(limit)) : found
        presence = [:]
        lastCompletedName = lookup.nameContains

        let limited = Array(hits.prefix(Self.presenceHitLimit))
        var roots: [String] = []
        for hit in limited where !roots.contains(hit.destinationRoot) {
            roots.append(hit.destinationRoot)
        }
        let checker = presenceChecker
        for root in roots {
            guard generation == searchGeneration else { return }
            let scope = destinationScopeProvider?(root)
            let group = limited.filter { $0.destinationRoot == root }
            let checked = await Task.detached(priority: .userInitiated) { () -> [(MediaLookupHit.ID, MediaLookupPresence)] in
                group.map { ($0.id, MediaLookupPresenceEvaluator.presence(of: $0, checker: checker)) }
            }.value
            scope?.close()
            guard generation == searchGeneration else { return }
            for (id, value) in checked {
                presence[id] = value
            }
        }
        isSearching = false
    }

    public func refreshPresence(for hit: MediaLookupHit) async {
        let checker = presenceChecker
        let scope = destinationScopeProvider?(hit.destinationRoot)
        let value = await Task.detached(priority: .userInitiated) {
            MediaLookupPresenceEvaluator.presence(of: hit, checker: checker)
        }.value
        scope?.close()
        if hits.contains(where: { $0.id == hit.id }) {
            presence[hit.id] = value
        }
    }

    // MARK: - Ingest

    /// Feeds the lookup index from a History listing. Runs after History has
    /// loaded the destination, so the caller already holds its scope.
    public func ingest(from entries: [RunHistoryEntry], destinationRoot: String) async {
        let holder = indexHolder
        // The engine writes the standardized root into its records; History passes
        // the raw profile string, so a trailing slash must not defeat `isIndexed`.
        let root = URL(fileURLWithPath: destinationRoot).standardizedFileURL.path
        let checker = presenceChecker
        let failed = await Task.detached(priority: .utility) {
            Self.ingestOffMain(entries: entries, destinationRoot: root, holder: holder, checker: checker)
        }.value
        if failed {
            statusMessage = Self.indexFailureMessage
        } else if !query.nameContains.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // A search that finished before ingestion saw an incomplete index.
            // `search()` bumps the generation, so a stale pass is still dropped.
            await search()
        }
    }

    /// Returns true when the index itself failed. A file that cannot be read is
    /// skipped and left unmarked, so the next load tries it again.
    nonisolated private static func ingestOffMain(
        entries: [RunHistoryEntry],
        destinationRoot: String,
        holder: LazyIndex,
        checker: any FilesystemPresenceChecking
    ) -> Bool {
        let index: MediaLookupIndex
        do {
            index = try holder.get()
        } catch {
            return true
        }

        // A record file that was removed (a newer no-copy summary replaced it, or
        // the person deleted it) takes its rows with it. Only a reachable logs
        // folder that confirms the file is missing forgets anything: a drive that
        // dropped off must never empty the index (C-16, D-FAA-256, INV-30).
        let listedPaths = Set(entries.map(\.relativePath))
        let logsFolder = URL(fileURLWithPath: destinationRoot).appendingPathComponent(".organize_logs").path
        var logsFolderIsReachable: Bool?
        for relativePath in index.indexedRecordPaths(destinationRoot: destinationRoot).sorted()
        where !listedPaths.contains(relativePath)
            && URL(fileURLWithPath: relativePath).lastPathComponent.hasPrefix(RunOutcomeRecord.filenamePrefix) {
            if logsFolderIsReachable == nil {
                logsFolderIsReachable = checker.presence(at: logsFolder) == .exists
            }
            guard logsFolderIsReachable == true else { break }
            let path = URL(fileURLWithPath: destinationRoot).appendingPathComponent(relativePath).path
            guard checker.presence(at: path) == .missing else { continue }
            do {
                try index.forgetRecord(destinationRoot: destinationRoot, relativePath: relativePath)
            } catch {
                return true
            }
        }

        // Computed once, from the list itself. Asking `hasRecord` per receipt
        // would also be true after any legacy receipt of that run and would drop
        // the second receipt of a stopped-and-continued copy (D-FAA-170).
        let outcomeEntries = entries
            .filter { $0.kind == .runOutcome }
            .sorted { ($0.createdAt, $0.path) < ($1.createdAt, $1.path) }
        let runIDsWithRecord = Set(outcomeEntries.compactMap { runID(inFileName: $0.path) })

        // Resumed snapshots of one run share a filename timestamp, and a lexical
        // path order puts `_resumed_10` before `_resumed_2`. Replay by the time
        // each record finished so an older snapshot never overwrites a newer one.
        var pendingRecords: [(entry: RunHistoryEntry, size: Int64, record: RunOutcomeRecord)] = []
        for entry in outcomeEntries {
            guard let size = fileSize(of: entry),
                  !index.isIndexed(destinationRoot: destinationRoot, relativePath: entry.relativePath, fileSize: size),
                  let record = try? RunOutcomeRecordIO.read(at: URL(fileURLWithPath: entry.path))
            else { continue }
            pendingRecords.append((entry, size, record))
        }
        pendingRecords.sort { ($0.record.finishedAt, $0.entry.path) < ($1.record.finishedAt, $1.entry.path) }

        for (entry, size, record) in pendingRecords {
            do {
                // A record written for another root (a moved or renamed destination)
                // is stored under this one, so it is marked indexed here too.
                try index.ingest(record: record, relativePath: entry.relativePath, fileSize: size, destinationRoot: destinationRoot)
            } catch {
                return true
            }
        }

        let receiptEntries = entries
            .filter { $0.kind == .auditReceipt }
            .sorted { ($0.createdAt, $0.path) < ($1.createdAt, $1.path) }
        for entry in receiptEntries {
            if let id = runID(inFileName: entry.path), runIDsWithRecord.contains(id) { continue }
            guard let size = fileSize(of: entry),
                  !index.isIndexed(destinationRoot: destinationRoot, relativePath: entry.relativePath, fileSize: size),
                  let receipt = try? RevertExecutor().loadReceipt(at: URL(fileURLWithPath: entry.path))
            else { continue }
            do {
                try index.ingestLegacyReceipt(
                    receipt,
                    destinationRoot: destinationRoot,
                    relativePath: entry.relativePath,
                    fileSize: size,
                    finishedAt: entry.createdAt
                )
            } catch {
                return true
            }
        }
        return false
    }

    nonisolated private static func fileSize(of entry: RunHistoryEntry) -> Int64? {
        if let size = entry.fileSizeBytes { return size }
        let attributes = try? FileManager.default.attributesOfItem(atPath: entry.path)
        return (attributes?[.size] as? NSNumber)?.int64Value
    }

    /// The run's UUID inside `audit_receipt_<ts>_<UUID>[_2].json` or
    /// `run_outcome_<ts>_<UUID>[_resumed[_2]].json`. A UUID has no underscore,
    /// so splitting the stem on "_" isolates it.
    nonisolated private static func runID(inFileName path: String) -> UUID? {
        let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        for part in stem.split(separator: "_") {
            if let id = UUID(uuidString: String(part)) { return id }
        }
        return nil
    }

    private static var indexFailureMessage: String {
        CoreL10n.text("Chronoframe couldn't open its file-name index. Your library and receipts are not affected.")
    }
}

/// Opens the index on first use, off the main actor, and keeps the handle. A
/// failed open is not cached, so a later search can try again.
private final class LazyIndex: @unchecked Sendable {
    private let lock = NSLock()
    private let factory: @Sendable () throws -> MediaLookupIndex
    private var cached: MediaLookupIndex?

    init(factory: @escaping @Sendable () throws -> MediaLookupIndex) {
        self.factory = factory
    }

    func get() throws -> MediaLookupIndex {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let opened = try factory()
        cached = opened
        return opened
    }
}
